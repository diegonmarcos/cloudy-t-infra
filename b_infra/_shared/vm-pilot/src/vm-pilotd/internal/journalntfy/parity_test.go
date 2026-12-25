package journalntfy

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// The contract is the shell script itself: these tests EXECUTE scripts/journal-ntfy.sh (or
// functions cut out of it) and compare against the Go port. A mutation of the shell text
// must make the comparison fail, which proves the harness really reads that file.

const scriptRel = "../../../modules/scripts/journal-ntfy.sh"

func script(t *testing.T) string {
	t.Helper()
	b, err := os.ReadFile(scriptRel)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func between(t *testing.T, s, from, to string) string {
	t.Helper()
	i := strings.Index(s, from)
	if i < 0 {
		t.Fatalf("marker %q not found", from)
	}
	j := strings.Index(s[i:], to)
	if j < 0 {
		t.Fatalf("end marker %q not found", to)
	}
	return s[i : i+j+len(to)]
}

func sh(t *testing.T, prog string, args ...string) string {
	t.Helper()
	out, err := exec.Command("sh", append([]string{"-c", prog, "sh"}, args...)...).Output()
	if err != nil {
		t.Fatalf("sh: %v\n%s", err, prog)
	}
	return strings.TrimRight(string(out), "\n")
}

var units = []string{"load-shedder", "tier1-watchdog", "wg-quick@wg0", "wireguard-x", "wireguard", "docker", "docker-compose", "containerd",
	"sshd", "dropbear", "ssh-agent", "ssh", "maddy", "stalwart", "mail-puller-gmail", "mail-pull", "caddy", "caddy-l4", "introspect-proxy",
	"authelia", "crowdsec", "fail2ban", "fluent-bit", "log-shipper", "health-agent", "evidence-collector", "evidence-collect", "dagu",
	"dagu-worker", "unknown", "random-unit", "systemd-logind", "x"}
var sevs = []string{"emerg", "alert", "crit", "err", "warning"}

func routeFn(s string) string { return between2(s, "route() {\n", "\n}\n") }

func between2(s, from, to string) string {
	i := strings.Index(s, from)
	j := strings.Index(s[i:], to)
	return s[i : i+j+len(to)]
}

func shellRouteMismatches(t *testing.T, scriptText string) int {
	fn := routeFn(scriptText)
	bad := 0
	for _, u := range units {
		for _, sv := range sevs {
			got := sh(t, fn+`route "$1" "$2"`, u, sv)
			p, topic := Route(u, sv)
			if want := fmt.Sprintf("%d %s", p, topic); got != want {
				bad++
				if bad < 5 {
					t.Logf("route(%q,%q): shell %q go %q", u, sv, got, want)
				}
			}
		}
	}
	return bad
}

func TestRouteParity(t *testing.T) {
	if n := shellRouteMismatches(t, script(t)); n != 0 {
		t.Fatalf("%d route mismatches vs the shell", n)
	}
}

func TestRouteParityMutantCaught(t *testing.T) {
	s := script(t)
	for name, mut := range map[string]string{
		"prio":    strings.Replace(s, `echo "4 health_containers"`, `echo "3 health_containers"`, 1),
		"topic":   strings.Replace(s, `echo "4 sec_audit"`, `echo "4 sec_audit2"`, 1),
		"pattern": strings.Replace(s, `wg-quick*|wireguard*)`, `wg-quick*)`, 1),
		"default": strings.Replace(s, `err)              echo "4 health_resources"`, `err)              echo "3 health_resources"`, 1),
	} {
		if mut == s {
			t.Fatalf("mutation %s did not change the script", name)
		}
		if shellRouteMismatches(t, mut) == 0 {
			t.Errorf("mutation %s survived", name)
		}
	}
}

var lines = []string{
	"Nov 24 12:00:00.000001 systemd[1]: Failed unit caddy.service err happened",
	"Nov 24 12:00:00.000001 systemd[1]: unit sshd.service crit now",
	"Nov 24 12:00:00.000001 kernel: nothing here at all",
	"Nov 24 12:00:00.000001 x[1]: Foo.service err",
	"Nov 24 12:00:00.000001 x[1]: a wg-quick@wg0.service warning dropped",
	"Nov 24 12:00:00.000001 x[1]: 9bad.service err",
	"Nov 24 12:00:00.000001 x[1]: first a.service then b.service emerg",
	"Nov 24 12:00:00.000001 x[1]: caddy.service: with colon err",
	"Nov 24 12:00:00.000001 x[1]: <3> something .service",
	"Nov 24 12:00:00.000001 x[1]: alert from docker.service",
	"Nov 24 12:00:00.000001 x[1]: <4> m.service",
	"Nov 24 12:00:00.000001 x[1]: plain text only",
}

func TestUnitAndSeverityExtractionParity(t *testing.T) {
	s := script(t)
	awk := between(t, s, "  unit=$(printf", "}')")
	sevBlock := between(t, s, `  sev="err"`, "  esac")
	for _, l := range lines {
		gotUnit := sh(t, `line="$1"; `+awk+`; [ -z "$unit" ] && unit=unknown; printf '%s' "$unit"`, l)
		if want := ExtractUnit(l); gotUnit != want {
			t.Errorf("unit of %q: shell %q go %q", l, gotUnit, want)
		}
		gotSev := sh(t, `line="$1"; `+sevBlock+`; printf '%s' "$sev"`, l)
		if want := SevFromLine(l); gotSev != want {
			t.Errorf("sev of %q: shell %q go %q", l, gotSev, want)
		}
	}
}

type ev struct {
	unit string
	prio int
	msg  string
}

func lineFor(e ev) string {
	word := SevName(e.prio)
	if e.unit == "unknown" {
		return "Nov 24 12:00:00.000000 systemd[1]: some unit " + word + " happened"
	}
	return "Nov 24 12:00:00.000000 systemd[1]: Unit " + e.unit + ".service " + word + " happened"
}

// End to end: the real script runs with a fake journalctl (cats a fixture) and a fake curl
// (records the request); the Go pipeline gets the same events. Same messages, same order.
// Returns what the shell published and what Go would publish.
func endToEnd(t *testing.T, scriptText string) (got, want []string, events []ev) {
	events = []ev{
		{"caddy", 3, ""}, {"caddy", 3, ""}, {"caddy", 4, ""}, {"sshd", 2, ""}, {"foo", 4, ""}, {"foo", 3, ""}, {"foo2", 3, ""},
		{"unknown", 4, ""}, {"unknown", 3, ""}, {"docker", 3, ""}, {"load-shedder", 0, ""}, {"wg-quick@wg0", 4, ""},
		{"crowdsec", 3, ""}, {"dagu", 4, ""}, {"health-agent", 3, ""}, {"health-agent", 4, ""}, {"mail-puller-x", 2, ""}, {"x-y", 1, ""},
	}
	for i := range events {
		events[i].msg = strings.SplitN(lineFor(events[i]), "systemd[1]: ", 2)[1]
	}
	// Unit failures that systemd only logs as warnings: posted as errors, under the failed unit.
	for _, m := range []string{
		"lynis.service: Failed with result 'exit-code'.",
		"slow.service: start operation timed out. Terminating.",
		"Dependency failed for bar.service - Bar.",
		"Assertion failed for baz.service - Baz.",
	} {
		events = append(events, ev{prio: 4, msg: m})
	}
	dir := t.TempDir()
	errFix, warnFix := filepath.Join(dir, "err"), filepath.Join(dir, "warn")
	var errs, warns strings.Builder
	for _, e := range events {
		sb := &errs
		if e.prio == 4 {
			sb = &warns
		}
		sb.WriteString("Nov 24 12:00:00.000000 systemd[1]: " + e.msg + "\n")
	}
	os.WriteFile(errFix, []byte(errs.String()), 0o644)
	os.WriteFile(warnFix, []byte(warns.String()), 0o644)
	bin := filepath.Join(dir, "bin")
	os.Mkdir(bin, 0o755)
	// The shell follows two streams (#2111): -p 0..3 (errors) and -p 4..4 (warnings). The fake
	// honours -p; the warning stream starts after the error stream, so the order is fixed.
	os.WriteFile(filepath.Join(bin, "journalctl"), []byte("#!/bin/sh\ncase \"$*\" in *4..4*) sleep 1; cat \""+warnFix+"\" ;; *) cat \""+errFix+"\" ;; esac\n"), 0o755)
	rec := filepath.Join(dir, "curl.log")
	os.WriteFile(filepath.Join(bin, "curl"), []byte(`#!/bin/sh
url=""; title=""; prio=""
while [ $# -gt 0 ]; do
  case "$1" in
    -H) case "$2" in Title:*) title="${2#Title: }";; Priority:*) prio="${2#Priority: }";; esac; shift ;;
    http*) url="$1" ;;
  esac
  shift
done
printf '%s|%s|%s\n' "${url##*/}" "$prio" "$title" >> "`+rec+`"
`), 0o755)
	script := strings.Replace(scriptText, `RATE_DIR="/tmp/journal-ntfy-rate"`, `RATE_DIR="`+filepath.Join(dir, "rate")+`"`, 1)
	if !strings.Contains(script, dir) {
		t.Fatal("RATE_DIR override failed")
	}
	sp := filepath.Join(dir, "j.sh")
	os.WriteFile(sp, []byte(script), 0o755)
	cmd := exec.Command("sh", sp)
	cmd.Env = append(os.Environ(), "PATH="+bin+":"+os.Getenv("PATH"), "RATE_SECONDS=300", "NTFY_WG_BASE=http://wg.test", "NTFY_BASE=http://pub.test")
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("script: %v %s", err, out)
	}
	b, _ := os.ReadFile(rec)
	vm := strings.TrimSpace(sh(t, `hostname -s 2>/dev/null || echo unknown`))
	p := &Pipeline{VM: vm, Limiter: NewLimiter(300 * time.Second)}
	now := time.Unix(1_800_000_000, 0)
	p.Limiter.Now = func() time.Time { return now }
	ordered := []ev{}
	for _, e := range events {
		if e.prio <= 3 {
			ordered = append(ordered, e)
		}
	}
	for _, e := range events {
		if e.prio == 4 {
			ordered = append(ordered, e)
		}
	}
	for _, e := range ordered {
		// The message carries the same text the shell sees on its rendered line.
		entry := Entry{Unit: e.unit + ".service", Ident: "systemd", Priority: e.prio, Message: e.msg, PID: "1", TS: now}
		if e.unit == "unknown" || e.unit == "" {
			entry.Unit = ""
		}
		if d, ok := p.Handle(entry); ok {
			want = append(want, fmt.Sprintf("%s|%d|%s", d.Topic, d.Prio, d.Title))
		}
	}
	got = strings.Split(strings.TrimSpace(string(b)), "\n")
	return got, want, events
}

func TestEndToEndAgainstShellScript(t *testing.T) {
	got, want, events := endToEnd(t, script(t))
	if strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Fatalf("shell published:\n%s\ngo would publish:\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
	if len(want) < 8 || len(want) >= len(events) {
		t.Fatalf("fixture must exercise both rate-limited and published events: %d of %d", len(want), len(events))
	}
	all := strings.Join(got, "\n")
	for _, u := range []string{"lynis", "slow", "bar", "baz"} {
		if !strings.Contains(all, " "+u+" (err)") {
			t.Errorf("failed unit %s (warning level) was not posted as an error:\n%s", u, all)
		}
	}
	if strings.Contains(all, "(warning)") {
		t.Errorf("a warning was posted:\n%s", all)
	}
}

// Errors only: a shell that posts plain warnings, or that loses a failure pattern, must differ.
func TestWarningPolicyMutantCaught(t *testing.T) {
	s := script(t)
	for name, mut := range map[string]string{
		"warnings-posted": strings.Replace(s, "*) continue ;;", "*) : ;;", 1),
		"failed-result":   strings.Replace(s, `*"Failed with result "*|*"start operation`, `*"start operation`, 1),
		"dependency":      strings.Replace(s, `|*"Dependency failed for "*`, "", 1),
	} {
		if mut == s {
			t.Fatalf("mutation %s did not change the script", name)
		}
		if got, want, _ := endToEnd(t, mut); strings.Join(got, "\n") == strings.Join(want, "\n") {
			t.Errorf("mutation %s survived", name)
		}
	}
}

func TestLimiterWindow(t *testing.T) {
	now := time.Unix(1000, 0)
	l := NewLimiter(300 * time.Second)
	l.Now = func() time.Time { return now }
	if !l.Allow("a", "t") || l.Allow("a", "t") {
		t.Fatal("second call inside the window must be suppressed")
	}
	if !l.Allow("a", "other") || !l.Allow("b", "t") {
		t.Fatal("different key must pass")
	}
	now = now.Add(299 * time.Second)
	if l.Allow("a", "t") {
		t.Fatal("299 s is still inside the window")
	}
	now = now.Add(1 * time.Second)
	if !l.Allow("a", "t") {
		t.Fatal("300 s reopens the window")
	}
}

func TestParseEntry(t *testing.T) {
	e, err := ParseEntry([]byte(`{"_SYSTEMD_UNIT":"caddy.service","PRIORITY":"3","MESSAGE":"boom","__REALTIME_TIMESTAMP":"1700000000000000","_PID":"42","SYSLOG_IDENTIFIER":"caddy"}`))
	if err != nil || e.UnitName() != "unknown" || e.JournalUnit() != "caddy" || e.Priority != 3 || e.Message != "boom" || e.PID != "42" {
		t.Fatalf("%+v %v", e, err)
	}
	m, _ := ParseEntry([]byte(`{"_SYSTEMD_UNIT":"caddy.service","PRIORITY":"3","MESSAGE":"Unit caddy.service failed","SYSLOG_IDENTIFIER":"systemd","_PID":"1"}`))
	if m.UnitName() != "caddy" {
		t.Fatalf("a .service word in the message names the unit like the shell awk: %+v", m)
	}
	b, _ := ParseEntry([]byte(`{"PRIORITY":"4","MESSAGE":[104,105]}`))
	if b.Message != "hi" || b.UnitName() != "unknown" {
		t.Fatalf("binary message: %+v", b)
	}
	if _, err := ParseEntry([]byte(`{nope`)); err == nil {
		t.Fatal("garbage must error")
	}
}

// The noise found by the oci-apps soak: sshd "Broken pipe" lines (journald unit ssh.service) and
// PID-1 warnings (init.scope) must route exactly as the shell routes the same rendered line:
// unit "unknown", the severity fallback topic, never health_mesh "ssh" nor "init.scope".
func TestSshAndInitScopeNoiseRoutesLikeShell(t *testing.T) {
	s := script(t)
	awk := between(t, s, "  unit=$(printf", "}')")
	now := time.Unix(1_800_000_000, 0)
	for name, raw := range map[string]string{
		"ssh":        `{"_SYSTEMD_UNIT":"ssh.service","SYSLOG_IDENTIFIER":"sshd","PRIORITY":"3","MESSAGE":"error: send_error: write: Broken pipe","__REALTIME_TIMESTAMP":"1800000000000000","_PID":"812"}`,
		"sshd-unit":  `{"_SYSTEMD_UNIT":"sshd.service","SYSLOG_IDENTIFIER":"sshd","PRIORITY":"3","MESSAGE":"Connection reset by peer","__REALTIME_TIMESTAMP":"1800000000000000","_PID":"813"}`,
		"init.scope": `{"_SYSTEMD_UNIT":"init.scope","SYSLOG_IDENTIFIER":"systemd","PRIORITY":"3","MESSAGE":"Failed to open /run/user/0/systemd: No such file","__REALTIME_TIMESTAMP":"1800000000000000","_PID":"1"}`,
	} {
		e, err := ParseEntry([]byte(raw))
		if err != nil {
			t.Fatal(name, err)
		}
		e.TS = now
		line := e.Line()
		shellUnit := sh(t, `line="$1"; `+awk+`; [ -z "$unit" ] && unit=unknown; printf '%s' "$unit"`, line)
		if got := e.UnitName(); got != shellUnit || got != "unknown" {
			t.Errorf("%s: go unit %q shell unit %q, want unknown", name, got, shellUnit)
		}
		p := &Pipeline{VM: "vm", Limiter: NewLimiter(300 * time.Second)}
		p.Limiter.Now = func() time.Time { return now }
		d, ok := p.Handle(e)
		if !ok {
			t.Fatalf("%s: first event must pass the limiter", name)
		}
		if d.Topic == "health_mesh" || d.Unit == "ssh" || d.Unit == "init.scope" || d.Unit == "sshd" {
			t.Errorf("%s: noise attributed like journald would: %+v", name, d)
		}
		if _, ok := p.Handle(e); ok {
			t.Errorf("%s: a repeat inside the window must be suppressed", name)
		}
	}
}

// #2111 noise policy: policy() and normalise() are cut out of the shell and compared.
func TestPolicyAndNormaliseParity(t *testing.T) {
	s := script(t)
	pol := between(t, s, "policy() {\n", "\n}\n")
	norm := between(t, s, "normalise() {\n", "\n}\n")
	lines := []string{
		"Dec 14 04:00:00.000000 systemd[1]: Configuration file /etc/systemd/system/idle-shutdown.service is marked world-inaccessible. Proceeding anyway.",
		"Dec 14 04:00:00.000000 systemd[1]: /etc/systemd/system/workload.slice:2: Unknown key name 'Description' in section 'Slice', ignoring.",
		"Dec 14 04:00:00.000000 systemd[1]: /etc/systemd/system/kernel.slice:2: Unknown key 'Description' in section [Slice], ignoring.",
		"Dec 14 04:00:00.000000 systemd[1]: disk-watchdog.service: Failed with result 'timeout'.",
		"Dec  4 14:05:09.123456 sshd[812]: error: send_error: write: Broken pipe",
		"Dec 25 05:00:07.767855 sshd[193776]: error: kex_exchange_identification: read: Connection reset by peer",
		"Dec 25 05:00:07.767855 sshd-session[19]: error: kex_protocol_error: type 20 seq 2 [preauth]",
		"Dec 25 05:00:07.767855 sshd[19]: error: maximum authentication attempts exceeded for root from 203.0.113.7 port 1 ssh2 [preauth]",
		"Dec 25 03:47:04.946337 sshd[198627]: error: beginning MaxStartups throttling",
		"Dec 25 03:47:04.946337 sshd[198627]: error: AuthorizedKeysCommand /usr/bin/x failed, status 1",
	}
	cases := []struct {
		prio  int
		topic string
	}{{4, "health_resources"}, {3, "health_resources"}, {2, "health_resources"}, {5, "health_resources"}, {4, "health_mesh"}, {3, "deploy_ship"}}
	for _, l := range lines {
		for _, c := range cases {
			got := sh(t, "LOW_PRIO=2; LOW_TOPIC=alert_resolve; "+pol+`policy "$1" "$2" "$3"`, fmt.Sprint(c.prio), c.topic, l)
			p, tp := Policy(c.prio, c.topic, l)
			if want := fmt.Sprintf("%d %s", p, tp); got != want {
				t.Errorf("policy(%d,%s,%q): shell %q go %q", c.prio, c.topic, l, got, want)
			}
		}
		if got, want := sh(t, norm+`normalise "$1"`, l), Normalise(l); got != want {
			t.Errorf("normalise(%q): shell %q go %q", l, got, want)
		}
	}
}

// A planted storm: 1000 identical lines give one decision; the next one after the window
// carries the repeat count; lint is not posted as a warning and goes to the logs topic as an error; the hourly cap holds all but
// priority 5 and reports the held count in the next hour.
func TestStormDedupCapAndLowTopic(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	p := &Pipeline{VM: "vm", Limiter: NewLimiter(0)}
	p.Limiter.Now = func() time.Time { return now }
	e := Entry{Ident: "systemd", PID: "1", Priority: 3, Message: "Failed to start foo.service - Foo.", TS: now}
	n := 0
	for i := 0; i < 1000; i++ {
		if _, ok := p.Handle(e); ok {
			n++
		}
	}
	if n != 1 {
		t.Fatalf("1000 identical lines: %d decisions, want 1", n)
	}
	now = now.Add(6*time.Hour + time.Second)
	d, ok := p.Handle(e)
	if !ok || !strings.Contains(d.Body, "repeated 999 more times") {
		t.Fatalf("after the window: %v %q", ok, d.Body)
	}
	lint := Entry{Ident: "systemd", PID: "1", Priority: 4, TS: now,
		Message: "Configuration file /etc/systemd/system/x.service is marked executable. Please remove executable permission bits."}
	if d, ok := p.Handle(lint); ok {
		t.Fatalf("a warning must not be posted: %+v", d)
	}
	lint.Priority = 3
	if d, ok := p.Handle(lint); !ok || d.Topic != LowTopic || d.Prio != LowPrio {
		t.Fatalf("lint: %+v %v", d, ok)
	}
	c := &Pipeline{VM: "vm", Limiter: NewLimiter(0), CapPerHour: 3}
	c.Limiter.Now = func() time.Time { return now }
	got := 0
	for i := 0; i < 10; i++ {
		if _, ok := c.Handle(Entry{Ident: "systemd", PID: "1", Priority: 3, TS: now, Message: fmt.Sprintf("Failed to start u%c.service - U.", 'a'+i)}); ok {
			got++
		}
	}
	if d, ok := c.Handle(Entry{Ident: "load-shedder", PID: "9", Priority: 0, TS: now, Message: "Unit load-shedder.service emerg shedding"}); !ok || d.Prio != 5 {
		t.Fatalf("priority 5 must pass the cap: %+v %v", d, ok)
	}
	if got != 3 {
		t.Fatalf("cap 3: %d decisions", got)
	}
	now = now.Add(time.Hour)
	if _, ok := c.Handle(Entry{Ident: "systemd", PID: "1", Priority: 3, TS: now, Message: "Failed to start z.service - Z."}); !ok || len(c.Held) != 1 || !strings.Contains(c.Held[0].Body, "7 journal events") {
		t.Fatalf("held notice: %v %+v", ok, c.Held)
	}
}
