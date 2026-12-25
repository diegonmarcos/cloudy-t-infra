// Package shedder is the decision core of load-shedder (protection/load-shedder.nix): the
// memory-PSI state machine, without side effects. It returns the events the shell logs and
// notifies, in the shell's order, and the caller decides whether to act (live) or only to
// record (shadow). Memory PSI is the only shed trigger; cpu/io are logged, never acted on.
package shedder

import "vm-pilotd/internal/psi"

// Config holds the data-driven thresholds (consolidated protection block).
type Config struct {
	Warn, Crit, Page int // memory PSI avg10 integer thresholds
	Need             int // consecutive breaches before a shed
	WarnNeed         int // consecutive samples at/above Warn before the WARN notify, and below it before re-arming
	DockerGraceSecs  int // pressure inside this window after docker.service started is not counted
}

// Level is the shed level: 0 normal, 1 shed at crit, 2 shed at page. Docker is never stopped.
type Level int

// Input is one sample. MemRaw is the raw avg10 string (as the shell reads it).
type Input struct {
	MemRaw       string
	DockerAge    int  // seconds since docker.service entered active (huge if never)
	HasNonTier1  bool // would shed_non_tier1 find a container to stop
	DockerActive bool
}

// Event names mirror the first word of the shell's logger lines, plus NTFY with the
// severity argument of ntfy_send, so the two implementations can be compared line by line.
type Event string

// State is the machine's memory between ticks.
type State struct {
	BreachesCrit, BreachesPage int
	Shed                       Level
	Warned                     bool
	NothingAlerted             bool // the "nothing left to shed" alert of this episode
	WarnSamples, CalmSamples   int
}

// Step advances one tick and returns the events in the order the shell emits them.
func (s *State) Step(c Config, in Input) []Event {
	var ev []Event
	mem := psi.IntPart(in.MemRaw)

	if mem >= c.Warn {
		s.WarnSamples, s.CalmSamples = s.WarnSamples+1, 0
	} else {
		s.WarnSamples, s.CalmSamples = 0, s.CalmSamples+1
	}
	if s.CalmSamples >= c.WarnNeed {
		s.Warned = false
	}

	// warn band: no action, notify once per episode of sustained pressure
	if mem >= c.Warn && mem < c.Crit && s.Shed == 0 {
		ev = append(ev, "WARN")
		if !s.Warned && s.WarnSamples >= c.WarnNeed {
			s.Warned = true
			ev = append(ev, "NTFY warn")
		}
	}

	switch {
	case mem >= c.Crit && in.DockerAge < c.DockerGraceSecs:
		s.BreachesCrit, s.BreachesPage = 0, 0
		ev = append(ev, "GRACE")
	case mem >= c.Crit && mem < c.Page:
		s.BreachesCrit++
		s.BreachesPage = 0
		ev = append(ev, "CRIT")
	case mem >= c.Page:
		s.BreachesPage++
		s.BreachesCrit = 0
		ev = append(ev, "PAGE")
	default:
		if s.Shed > 0 {
			ev = append(ev, "RECOVERY")
			// docker active and nothing recorded as shed: the shell only notifies
			ev = append(ev, "NTFY info")
			s.Shed = 0
			s.NothingAlerted = false
		}
		s.BreachesCrit, s.BreachesPage = 0, 0
	}

	if s.BreachesPage >= c.Need || s.BreachesCrit >= c.Need {
		level, tag, sev := Level(1), Event("SHED-CRIT"), Event("NTFY crit")
		if s.BreachesPage >= c.Need {
			level, tag, sev = 2, "SHED-PAGE", "NTFY page"
		}
		ev = append(ev, tag)
		if in.HasNonTier1 {
			ev = append(ev, sev)
			s.NothingAlerted = false
			if s.Shed < level {
				s.Shed = level
			}
		} else {
			if s.Shed == 0 {
				s.Shed = 1
			}
			if !s.NothingAlerted {
				s.NothingAlerted = true
				ev = append(ev, "SHED-NONE", "NTFY page")
			}
		}
		s.BreachesCrit, s.BreachesPage = 0, 0
	}
	return ev
}
