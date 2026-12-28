package game

import (
	"errors"
	"reflect"
	"testing"
)

func matrixManifest() *testManifest {
	return &testManifest{levels: map[int]LevelMeta{
		1: {Number: 1, TimerSeconds: 300, CoinsTotal: 3, FruitsTotal: 2, HasWall: false, NextLevel: 2},
		2: {Number: 2, TimerSeconds: 120, CoinsTotal: 1, FruitsTotal: 1, HasWall: false, NextLevel: 0},
	}}
}

// TestStateCommandMatrix runs every mutating command in every reachable
// state and checks: allowed cells succeed and bump revision by exactly one;
// forbidden cells return ErrInvalidState (wrapping) and leave the view
// (state and revision) untouched.
func TestStateCommandMatrix(t *testing.T) {
	states := []struct {
		name  string
		build func(t *testing.T) *Session
	}{
		{"waiting_level", func(t *testing.T) *Session {
			return newSessionForTest(t, matrixManifest(), true)
		}},
		{"running", func(t *testing.T) *Session {
			s := newSessionForTest(t, matrixManifest(), true)
			readySession(t, s)
			return s
		}},
		{"paused", func(t *testing.T) *Session {
			s := newSessionForTest(t, matrixManifest(), true)
			readySession(t, s)
			runOK(t, s.Pause)
			return s
		}},
		{"game_over", func(t *testing.T) *Session {
			s := newSessionForTest(t, matrixManifest(), true, func(r *Rules) {
				r.StartLives = 1
				r.MaxLives = 3
			})
			readySession(t, s)
			runOK(t, s.PlayerFell)
			return s
		}},
		{"victory", func(t *testing.T) *Session {
			s := newSessionForTest(t, matrixManifest(), true)
			readySession(t, s)
			runOK(t, s.ExitReached) // level 1 -> waiting_level on level 2
			readySession(t, s)
			runOK(t, s.ExitReached) // last level -> victory
			return s
		}},
	}

	commands := []struct {
		name     string
		execute  func(*Session) (Result, error)
		okStates map[string]bool
	}{
		{"level.ready", func(s *Session) (Result, error) { return s.LevelReady() }, map[string]bool{"waiting_level": true}},
		{"pause", func(s *Session) (Result, error) { return s.Pause() }, map[string]bool{"running": true}},
		{"resume", func(s *Session) (Result, error) { return s.Resume() }, map[string]bool{"paused": true}},
		{"set_timer_enabled", func(s *Session) (Result, error) { return s.SetTimerEnabled(true) }, map[string]bool{
			"waiting_level": true, "running": true, "paused": true,
		}},
		{"pickups", func(s *Session) (Result, error) { return s.Pickups(Pickups{Coins: 1}) }, map[string]bool{"running": true}},
		{"player.fell", func(s *Session) (Result, error) { return s.PlayerFell() }, map[string]bool{"running": true}},
		{"exit.reached", func(s *Session) (Result, error) { return s.ExitReached() }, map[string]bool{"running": true}},
	}

	for _, st := range states {
		for _, cmd := range commands {
			t.Run(st.name+"/"+cmd.name, func(t *testing.T) {
				s := st.build(t)
				if got := string(s.View().Status); got != st.name {
					t.Fatalf("state setup produced status %q, want %q", got, st.name)
				}
				before := s.View()
				res, err := cmd.execute(s)
				after := s.View()

				if cmd.okStates[st.name] {
					if err != nil {
						t.Fatalf("command %s in %s: unexpected error %v", cmd.name, st.name, err)
					}
					if res.Events == nil {
						t.Fatalf("command %s in %s: Events is nil, want non-nil", cmd.name, st.name)
					}
					if after.Revision != before.Revision+1 {
						t.Fatalf("command %s in %s: revision %d -> %d, want +1", cmd.name, st.name, before.Revision, after.Revision)
					}
					if res.View != after {
						t.Fatalf("command %s in %s: Result.View differs from Session.View()", cmd.name, st.name)
					}
					if cmd.name == "pickups" {
						if res.Accepted == nil {
							t.Fatalf("pickups result has no accepted field")
						}
					} else if res.Accepted != nil {
						t.Fatalf("command %s returned accepted=%+v, want none", cmd.name, *res.Accepted)
					}
					return
				}

				if !errors.Is(err, ErrInvalidState) {
					t.Fatalf("command %s in %s: error = %v, want ErrInvalidState", cmd.name, st.name, err)
				}
				if after != before {
					t.Fatalf("command %s in %s changed the view: %+v -> %+v", cmd.name, st.name, before, after)
				}
				if !reflect.DeepEqual(res, Result{}) {
					t.Fatalf("command %s in %s: failed command returned non-zero Result: %+v", cmd.name, st.name, res)
				}
			})
		}
	}
}

// TestTickMatrix checks that Tick only consumes time in running with the
// timer enabled and time remaining; every other state is a strict no-op.
func TestTickMatrix(t *testing.T) {
	build := func(t *testing.T, state string, enabled bool) *Session {
		t.Helper()
		var s *Session
		switch state {
		case "waiting_level":
			s = newSessionForTest(t, matrixManifest(), enabled)
		case "running":
			s = newSessionForTest(t, matrixManifest(), enabled)
			readySession(t, s)
		case "paused":
			s = newSessionForTest(t, matrixManifest(), enabled)
			readySession(t, s)
			runOK(t, s.Pause)
		case "game_over":
			s = newSessionForTest(t, matrixManifest(), enabled)
			readySession(t, s)
			for i := 0; i < 5; i++ {
				runOK(t, s.PlayerFell)
			}
		case "victory":
			s = newSessionForTest(t, matrixManifest(), enabled)
			readySession(t, s)
			runOK(t, s.ExitReached)
			readySession(t, s)
			runOK(t, s.ExitReached)
		default:
			t.Fatalf("unknown state %q", state)
		}
		if got := string(s.View().Status); got != state {
			t.Fatalf("state setup for %s produced status %q", state, got)
		}
		return s
	}

	states := []string{"waiting_level", "running", "paused", "game_over", "victory"}
	for _, state := range states {
		for _, enabled := range []bool{true, false} {
			name := state + "/timer_enabled=" + map[bool]string{true: "true", false: "false"}[enabled]
			t.Run(name, func(t *testing.T) {
				s := build(t, state, enabled)
				before := s.View()
				s.Tick(0.25)
				after := s.View()
				wantSteps := state == "running" && enabled
				if !wantSteps {
					if after != before {
						t.Fatalf("Tick changed the view in %s (timer enabled=%v): %+v -> %+v", state, enabled, before, after)
					}
					return
				}
				// 0.25 s -> 15 due steps, capped at MaxSteps=8.
				if after.Revision != before.Revision+8 {
					t.Fatalf("Tick in running consumed %d steps, want 8", after.Revision-before.Revision)
				}
				if after.Timer.RemainingMS != 299867 {
					t.Fatalf("Timer.RemainingMS after 8 steps = %d, want 299867", after.Timer.RemainingMS)
				}
				if after.Status != StatusRunning {
					t.Fatalf("status after Tick = %q, want running", after.Status)
				}
			})
		}
	}
}
