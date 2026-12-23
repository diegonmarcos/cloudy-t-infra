// Package tier1 is the decision core of tier1-watchdog (protection/tier1-apps.nix): restart a
// stopped tier-1 container after GraceChecks consecutive down checks, with a per-service circuit
// breaker (MaxRestarts, then one page per incident, re-paged only after RepageSecs, restarts again
// once ResetWindow has passed since the last failure). A deploy hold skips the pass, a declared but
// absent container is one warning a day, and a paged service that is running again is resolved once
// (#2184). No side effects: it returns the log lines, restarts and notifications in the shell's
// order. The compose-aware restart procedure (restart_tier1) is performed by the caller and is
// deliberately not part of this port's shadow stage.
package tier1

import "fmt"

type Config struct {
	VM          string
	Services    []string
	MaxRestarts int
	ResetWindow int // seconds
	GraceChecks int // consecutive down checks before the first restart
	RepageSecs  int // minimum seconds between two pages of one service
}

type Input struct {
	Running      map[string]bool
	Absent       map[string]bool // declared tier-1 but no such container on this host
	Hold         bool            // the deploy marker is fresh
	DockerActive bool
	Now          int64
}

type State struct {
	restarts, miss              map[string]int
	lastFail, pagedAt, absentAt map[string]int64
}

// Step runs one pass over the services.
func (s *State) Step(c Config, in Input) []string {
	if s.restarts == nil {
		s.restarts, s.miss = map[string]int{}, map[string]int{}
		s.lastFail, s.pagedAt, s.absentAt = map[string]int64{}, map[string]int64{}, map[string]int64{}
	}
	var ev []string
	for _, svc := range c.Services {
		if in.Hold {
			s.miss[svc] = 0
			continue
		}
		if in.Running[svc] {
			if s.pagedAt[svc] > 0 {
				ev = append(ev, fmt.Sprintf("NTFY 2 Tier-1 resolved: %s", svc))
			}
			s.restarts[svc], s.miss[svc], s.pagedAt[svc] = 0, 0, 0
			continue
		}
		if !in.DockerActive {
			continue
		}
		s.miss[svc]++
		if s.miss[svc] < c.GraceChecks {
			continue
		}
		if in.Absent[svc] {
			if in.Now-s.absentAt[svc] >= 86400 {
				s.absentAt[svc] = in.Now
				ev = append(ev, fmt.Sprintf("LOG [%s] declared tier-1 on %s but no such container exists here", svc, c.VM),
					fmt.Sprintf("NTFY 3 Tier-1 config: %s not deployed here", svc))
			}
			continue
		}
		if s.restarts[svc] >= c.MaxRestarts {
			if in.Now-s.lastFail[svc] >= int64(c.ResetWindow) {
				s.restarts[svc] = 0
				ev = append(ev, fmt.Sprintf("LOG [%s] circuit reset after %ds clean window", svc, c.ResetWindow))
			} else {
				continue
			}
		}
		s.restarts[svc]++
		s.lastFail[svc] = in.Now
		ev = append(ev, fmt.Sprintf("LOG [%s] not running for %d checks - restart attempt %d/%d", svc, s.miss[svc], s.restarts[svc], c.MaxRestarts),
			"RESTART "+svc)
		if s.restarts[svc] >= c.MaxRestarts {
			ev = append(ev, fmt.Sprintf("LOG [%s] CIRCUIT OPEN - %d restarts exhausted", svc, c.MaxRestarts))
			if in.Now-s.pagedAt[svc] >= int64(c.RepageSecs) || s.pagedAt[svc] == 0 {
				s.pagedAt[svc] = in.Now
				ev = append(ev, fmt.Sprintf("NTFY 5 Tier-1 CIRCUIT OPEN: %s", svc))
			}
		}
	}
	return ev
}
