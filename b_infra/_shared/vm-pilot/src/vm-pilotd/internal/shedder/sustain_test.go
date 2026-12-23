package shedder

import "testing"

func notifies(c Config, mems []string) int {
	var st State
	n := 0
	for _, m := range mems {
		for _, e := range st.Step(c, Input{MemRaw: m, DockerAge: 5000, HasNonTier1: true}) {
			if e == "NTFY warn" {
				n++
			}
		}
	}
	return n
}

// Only sustained pressure is posted: a spike is silent, a long episode posts once, hovering at the threshold does not repost.
func TestWarnNeedsSustainedPressure(t *testing.T) {
	c := Config{Warn: 35, Crit: 50, Page: 65, Need: 3, WarnNeed: 4, DockerGraceSecs: 180}
	rep := func(v string, k int) (out []string) {
		for i := 0; i < k; i++ {
			out = append(out, v)
		}
		return
	}
	cat := func(parts ...[]string) (out []string) {
		for _, p := range parts {
			out = append(out, p...)
		}
		return
	}
	for name, tc := range map[string]struct {
		mems []string
		want int
	}{
		"single spikes":            {cat(rep("40", 3), rep("1", 1), rep("40", 3), rep("1", 9)), 0},
		"sustained":                {rep("40", 30), 1},
		"hovering after a warn":    {cat(rep("40", 4), rep("1", 1), rep("40", 4), rep("1", 2), rep("40", 4)), 1},
		"new episode after a calm": {cat(rep("40", 4), rep("1", 4), rep("40", 4)), 2},
	} {
		if got := notifies(c, tc.mems); got != tc.want {
			t.Errorf("%s: %d warn posts, want %d", name, got, tc.want)
		}
	}
	// mutant: without the sample requirement a single spike posts
	m := c
	m.WarnNeed = 1
	if notifies(m, []string{"40"}) != 1 {
		t.Error("WarnNeed=1 must post on the first sample, or the spike case proves nothing")
	}
}
