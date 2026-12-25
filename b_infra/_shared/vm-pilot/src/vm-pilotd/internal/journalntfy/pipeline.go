package journalntfy

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// Entry is the part of `journalctl -o json` the pipeline needs.
type Entry struct {
	Unit     string
	Ident    string
	Priority int
	Message  string
	TS       time.Time
	PID      string
}

type rawEntry struct {
	Unit     string          `json:"_SYSTEMD_UNIT"`
	Ident    string          `json:"SYSLOG_IDENTIFIER"`
	Priority string          `json:"PRIORITY"`
	Message  json.RawMessage `json:"MESSAGE"`
	RealTS   string          `json:"__REALTIME_TIMESTAMP"`
	PID      string          `json:"_PID"`
}

// ParseEntry decodes one JSON line. MESSAGE may be a string or, for binary data, a byte array.
func ParseEntry(line []byte) (Entry, error) {
	var r rawEntry
	if err := json.Unmarshal(line, &r); err != nil {
		return Entry{}, err
	}
	e := Entry{Unit: r.Unit, Ident: r.Ident, PID: r.PID, Priority: 6}
	if p, err := strconv.Atoi(r.Priority); err == nil {
		e.Priority = p
	}
	var s string
	if json.Unmarshal(r.Message, &s) == nil {
		e.Message = s
	} else {
		var b []byte
		if json.Unmarshal(r.Message, &b) == nil {
			e.Message = string(b)
		} else {
			var arr []int
			if json.Unmarshal(r.Message, &arr) == nil {
				bs := make([]byte, len(arr))
				for i, v := range arr {
					bs[i] = byte(v)
				}
				e.Message = string(bs)
			}
		}
	}
	if us, err := strconv.ParseInt(r.RealTS, 10, 64); err == nil {
		e.TS = time.UnixMicro(us)
	}
	return e, nil
}

// Line renders the entry like `journalctl -o short-precise --no-hostname`.
func (e Entry) Line() string {
	id := e.Ident
	if id == "" {
		id = strings.TrimSuffix(e.Unit, ".service")
	}
	pid := ""
	if e.PID != "" {
		pid = "[" + e.PID + "]"
	}
	return fmt.Sprintf("%s %s%s: %s", e.TS.Format("Jan 02 15:04:05.000000"), id, pid, e.Message)
}

// UnitName is the unit the shell derives: the awk scan of the rendered line (the first
// field ending in ".service"), "unknown" when none. journald's own _SYSTEMD_UNIT is NOT used
// for routing: the shell never saw it, so sshd "Broken pipe" lines (ssh.service) and PID-1
// warnings (init.scope) are "unknown" there, and attributing them to "ssh" or "init.scope"
// made the daemon post alerts the shell never posts (#1876 soak on oci-apps: 125 of 132
// would-post decisions had no shell counterpart). Use JournalUnit for diagnostics.
func (e Entry) UnitName() string {
	return ExtractUnit(e.Line())
}

// JournalUnit is journald's own unit name for the entry (informational only; see UnitName).
func (e Entry) JournalUnit() string {
	return strings.TrimSuffix(e.Unit, ".service")
}

// Decision is one message that would be (or was) published.
type Decision struct {
	Unit, Sev, Topic string
	Prio             int
	Title, Body      string
}

// Noise policy (#2111), the shell's policy(): systemd unit-file lint and every
// sub-threshold health_resources event go to the low-priority logs topic.
const (
	LowTopic = "alert_resolve"
	LowPrio  = 2
)

// sshdClientNoise: errors sshd logs about one client's own pre-auth connection (scanner or
// peer noise). The same list as the shell's policy().
var sshdClientNoise = []string{
	"kex_exchange_identification: ",
	"kex_protocol_error: ",
	"maximum authentication attempts exceeded ",
}

// Policy mirrors policy() in journal-ntfy.sh. line is the rendered short-precise line.
func Policy(prio int, topic, line string) (int, string) {
	if inOrder(line, "Configuration file ", " is marked ") ||
		inOrder(line, "Unknown key ", " in section ") ||
		inOrder(line, "Unknown key name ", " in section ") {
		return LowPrio, LowTopic
	}
	for _, m := range sshdClientNoise {
		if inOrder(line, " sshd", "]: error: "+m) {
			return LowPrio, LowTopic
		}
	}
	if topic == "health_resources" && prio < 4 {
		return LowPrio, LowTopic
	}
	return prio, topic
}

// inOrder is the shell pattern *a*b*: a occurs, and b occurs after it.
func inOrder(s, a, b string) bool {
	i := strings.Index(s, a)
	return i >= 0 && strings.Contains(s[i+len(a):], b)
}

var (
	normTS  = regexp.MustCompile(`^[A-Z][a-z]{2} [ 0-9]{2} [0-9:.]+ `)
	normPID = regexp.MustCompile(`\[[0-9]+\]`)
	normNum = regexp.MustCompile(`[0-9]+`)
)

// Normalise is the shell's normalise(): no timestamp, PIDs and numbers masked.
func Normalise(line string) string {
	line = normTS.ReplaceAllString(line, "")
	line = normPID.ReplaceAllString(line, "")
	return normNum.ReplaceAllString(line, "N")
}

type fpState struct {
	first time.Time
	count int
}

// Pipeline turns entries into de-duplicated, rate-limited, capped decisions.
type Pipeline struct {
	VM      string
	Limiter *Limiter
	// Dedup is the fingerprint window (default 6 h); CapPerHour the per-VM ceiling (default 20).
	Dedup      time.Duration
	CapPerHour int
	// Held collects the "hourly cap" notices due before the next decision (shell posts them first).
	Held []Decision

	fp                     map[string]*fpState
	capHour, capN, capHeld int64
}

func (p *Pipeline) dedup() time.Duration {
	if p.Dedup > 0 {
		return p.Dedup
	}
	return 6 * time.Hour
}

func (p *Pipeline) capPerHour() int64 {
	if p.CapPerHour > 0 {
		return int64(p.CapPerHour)
	}
	return 20
}

// Errors only: a warning is not posted, except a failed unit, which systemd logs at warning
// level only; those are routed as errors. The shell's `case` on the warning stream.
var (
	failedWarning = regexp.MustCompile(`Failed with result |start operation timed out|Dependency failed for |Assertion failed for `)
	failedUnit    = regexp.MustCompile(`[A-Za-z0-9@._-]+[.]service`)
)

// Handle returns the decision for the entry, ok=false when it is a plain warning, de-duplicated, rate limited or capped.
// Order as the shell: fingerprint window, then the (unit, topic) limiter, then the hourly cap.
func (p *Pipeline) Handle(e Entry) (Decision, bool) {
	unit := e.UnitName()
	sev := SevName(e.Priority)
	line := e.Line()
	if e.Priority > 3 {
		if !failedWarning.MatchString(line) {
			return Decision{}, false
		}
		sev = "err"
		if u := failedUnit.FindString(line); u != "" {
			unit = strings.TrimSuffix(u, ".service")
		}
	}
	// #2340: a failed docker start is posted once, by the unit's OnFailure.
	if strings.Contains(line, "docker.service: Failed with result") || strings.Contains(line, "Failed to start docker.service") {
		return Decision{}, false
	}
	prio, topic := Route(unit, sev)
	prio, topic = Policy(prio, topic, line)
	now := p.Limiter.Now()
	if p.fp == nil {
		p.fp = map[string]*fpState{}
	}
	key := unit + "|" + topic + "|" + Normalise(line)
	repeats := 0
	if st, ok := p.fp[key]; ok {
		if now.Unix()-st.first.Unix() < int64(p.dedup()/time.Second) {
			st.count++
			return Decision{}, false
		}
		repeats = st.count
	}
	if !p.Limiter.Allow(unit, topic) {
		return Decision{}, false
	}
	hour := now.Unix() / 3600
	held := int64(0)
	if hour != p.capHour {
		held, p.capHour, p.capN, p.capHeld = p.capHeld, hour, 0, 0
	}
	if p.capN >= p.capPerHour() && prio < 5 {
		p.capHeld++
		return Decision{}, false
	}
	p.capN++
	if held > 0 {
		p.Held = append(p.Held, Decision{Unit: "journal-ntfy", Sev: "info", Topic: LowTopic, Prio: LowPrio,
			Title: fmt.Sprintf("[%s] journal-ntfy hourly cap", p.VM),
			Body:  fmt.Sprintf("%d journal events were held by the hourly cap (%d per hour) in the previous hour; see journalctl -p warning on %s.", held, p.capPerHour(), p.VM)})
	}
	p.fp[key] = &fpState{first: now}
	body := line
	if repeats > 0 {
		body += fmt.Sprintf("\n(repeated %d more times in the previous %d h)", repeats, int(p.dedup()/time.Hour))
	}
	return Decision{Unit: unit, Sev: sev, Topic: topic, Prio: prio,
		Title: fmt.Sprintf("[%s] %s (%s)", p.VM, unit, sev), Body: body}, true
}

// Poster publishes to ntfy: WG-direct base first, public edge second, 5 s each (as the shell).
type Poster struct {
	WGBase, PublicBase, VM string
	Client                 *http.Client
}

func (p *Poster) Post(ctx context.Context, d Decision) error {
	var last error
	for _, base := range []string{p.WGBase, p.PublicBase} {
		if base == "" {
			continue
		}
		cctx, cancel := context.WithTimeout(ctx, 5*time.Second)
		req, _ := http.NewRequestWithContext(cctx, "POST", base+"/"+d.Topic, strings.NewReader(d.Body))
		req.Header.Set("Title", d.Title)
		req.Header.Set("Priority", strconv.Itoa(d.Prio))
		req.Header.Set("Tags", "journal,"+p.VM)
		resp, err := p.Client.Do(req)
		cancel()
		if err == nil {
			io.Copy(io.Discard, resp.Body)
			resp.Body.Close()
			if resp.StatusCode >= 200 && resp.StatusCode < 300 {
				return nil
			}
			err = fmt.Errorf("%s: HTTP %d", base, resp.StatusCode)
		}
		last = err
	}
	return last
}

// Follow runs ONE long-lived `journalctl -p warning -f -o json` child and sends every entry
// on out until ctx ends. The shell forked a pipeline with awk/cut/date/curl per line.
func Follow(ctx context.Context, bin string, out chan<- Entry, logf func(string, ...any)) error {
	cmd := exec.CommandContext(ctx, bin, "-p", "warning", "-f", "-n", "0", "--no-hostname", "-o", "json")
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	sc := bufio.NewScanner(stdout)
	sc.Buffer(make([]byte, 1<<20), 8<<20)
	for sc.Scan() {
		e, err := ParseEntry(sc.Bytes())
		if err != nil {
			logf("journal-ntfy: skip unparsable entry: %v", err)
			continue
		}
		select {
		case out <- e:
		case <-ctx.Done():
		}
	}
	return cmd.Wait()
}
