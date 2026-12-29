package game

import (
	"errors"
	"math/rand"
	"reflect"
	"testing"
)

// --- helpers ---------------------------------------------------------------

func newCoopForTest(t *testing.T, manifest Manifest, timerEnabled bool, ids []int, changes ...func(*Rules)) *CoopSession {
	t.Helper()
	rules := testRules()
	for _, change := range changes {
		change(&rules)
	}
	s, err := NewCoopSession("coop-1", manifest, rules, timerEnabled, ids)
	if err != nil {
		t.Fatalf("NewCoopSession() error = %v", err)
	}
	return s
}

func coopManifest() *testManifest {
	return &testManifest{levels: threeLevels()}
}

func coopOK(t *testing.T, res CoopResult, err error) CoopResult {
	t.Helper()
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if res.Events == nil {
		t.Fatalf("CoopResult.Events must be a non-nil slice")
	}
	return res
}

func coopRun(t *testing.T, call func() (CoopResult, error)) CoopResult {
	t.Helper()
	res, err := call()
	return coopOK(t, res, err)
}

func coopReady(t *testing.T, s *CoopSession) CoopResult {
	t.Helper()
	return coopRun(t, s.LevelReady)
}

func coopPickups(t *testing.T, s *CoopSession, player int, p Pickups) CoopResult {
	t.Helper()
	return coopRun(t, func() (CoopResult, error) { return s.Pickups(player, p) })
}

// coopAdvanceSteps feeds exactly steps fixed simulation steps (1/60 s each),
// in chunks of at most MaxSteps so the clock clamps/drops nothing.
func coopAdvanceSteps(s *CoopSession, steps int) {
	for steps > 0 {
		n := steps
		if n > 8 {
			n = 8
		}
		s.Tick(float64(n) / 60.0)
		steps -= n
	}
}

func playerByID(t *testing.T, s *CoopSession, id int) CoopPlayerView {
	t.Helper()
	for _, p := range s.View().Players {
		if p.ID == id {
			return p
		}
	}
	t.Fatalf("player %d not found in view %+v", id, s.View().Players)
	return CoopPlayerView{}
}

func eventTypes(events []Event) []string {
	out := make([]string, 0, len(events))
	for _, ev := range events {
		out = append(out, ev.Type)
	}
	return out
}

func hasEvent(events []Event, typ string, player int) bool {
	for _, ev := range events {
		if ev.Type == typ && (player == 0 || ev.Player == player) {
			return true
		}
	}
	return false
}

// mustFailRejected checks that the command fails with the given sentinel and
// leaves the observable state (including revision) untouched.
func coopMustFail(t *testing.T, s *CoopSession, sentinel error, call func() (CoopResult, error)) {
	t.Helper()
	before := s.View()
	res, err := call()
	if err == nil {
		t.Fatalf("expected error %v, got success %+v", sentinel, res)
	}
	if !errors.Is(err, sentinel) {
		t.Fatalf("expected error wrapping %v, got %v", sentinel, err)
	}
	after := s.View()
	if !reflect.DeepEqual(before, after) {
		t.Fatalf("failed command mutated the session:\n before %+v\n after  %+v", before, after)
	}
}

// --- construction ----------------------------------------------------------

func TestNewCoopSessionValidation(t *testing.T) {
	manifest := coopManifest()
	valid := testRules()
	cases := []struct {
		name   string
		ids    []int
		rules  Rules
		mutate func(*Rules, []int) (Manifest, Rules, []int)
	}{
		{name: "nil manifest", ids: []int{1, 2}},
		{name: "no players", ids: []int{}},
		{name: "too many players", ids: []int{1, 2, 3, 4, 5}},
		{name: "duplicate id", ids: []int{1, 2, 2}},
		{name: "id zero", ids: []int{0, 1}},
		{name: "id five", ids: []int{1, 5}},
		{name: "negative id", ids: []int{1, -2}},
		{name: "no host", ids: []int{2, 3}},
		{name: "bad coin score", ids: []int{1, 2}, mutate: func(_ *Rules, _ []int) (Manifest, Rules, []int) {
			r := valid
			r.CoinScore = 0
			return manifest, r, []int{1, 2}
		}},
		{name: "bad lives", ids: []int{1, 2}, mutate: func(_ *Rules, _ []int) (Manifest, Rules, []int) {
			r := valid
			r.StartLives = 0
			return manifest, r, []int{1, 2}
		}},
		{name: "lives above max", ids: []int{1, 2}, mutate: func(_ *Rules, _ []int) (Manifest, Rules, []int) {
			r := valid
			r.StartLives = 8
			return manifest, r, []int{1, 2}
		}},
		{name: "zero tick hz", ids: []int{1, 2}, mutate: func(_ *Rules, _ []int) (Manifest, Rules, []int) {
			r := valid
			r.TickHz = 0
			return manifest, r, []int{1, 2}
		}},
		{name: "bad frame time", ids: []int{1, 2}, mutate: func(_ *Rules, _ []int) (Manifest, Rules, []int) {
			r := valid
			r.MaxFrameTime = 0
			return manifest, r, []int{1, 2}
		}},
		{name: "bad max steps", ids: []int{1, 2}, mutate: func(_ *Rules, _ []int) (Manifest, Rules, []int) {
			r := valid
			r.MaxSteps = 0
			return manifest, r, []int{1, 2}
		}},
		{name: "missing start level", ids: []int{1, 2}, mutate: func(_ *Rules, _ []int) (Manifest, Rules, []int) {
			r := valid
			r.StartLevel = 99
			return manifest, r, []int{1, 2}
		}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			m := Manifest(manifest)
			ids := tc.ids
			rules := valid
			if tc.name == "nil manifest" {
				m = nil
			}
			if tc.mutate != nil {
				m, rules, ids = tc.mutate(&rules, ids)
			}
			s, err := NewCoopSession("coop-1", m, rules, false, ids)
			if err == nil {
				t.Fatalf("expected error, got session %+v", s)
			}
			if !errors.Is(err, ErrInvalidParams) {
				t.Fatalf("expected ErrInvalidParams, got %v", err)
			}
		})
	}
}

func TestNewCoopSessionInitialView(t *testing.T) {
	s := newCoopForTest(t, coopManifest(), true, []int{3, 1, 2})
	v := s.View()
	if v.SessionID != "coop-1" || v.Status != StatusWaitingLevel || v.Reason != "" {
		t.Fatalf("unexpected identity/status: %+v", v)
	}
	if v.Level != 1 || v.NextLevel != 2 {
		t.Fatalf("unexpected level fields: level=%d next=%d", v.Level, v.NextLevel)
	}
	if v.Revision != 0 {
		t.Fatalf("new session revision = %d, want 0", v.Revision)
	}
	if v.Coins != (CounterView{Collected: 0, Total: 3}) || v.Fruits != (CounterView{Collected: 0, Total: 2}) {
		t.Fatalf("unexpected counters: %+v %+v", v.Coins, v.Fruits)
	}
	if !v.Timer.Enabled || v.Timer.RemainingMS != 300000 || v.Timer.Display != "05:00" {
		t.Fatalf("unexpected timer: %+v", v.Timer)
	}
	if len(v.Players) != 3 {
		t.Fatalf("roster size = %d, want 3", len(v.Players))
	}
	for i, wantID := range []int{1, 2, 3} {
		p := v.Players[i]
		if p.ID != wantID {
			t.Fatalf("players must be sorted ascending: index %d has id %d, want %d", i, p.ID, wantID)
		}
		if p.Lives != 5 || p.MaxLives != 7 || p.Score != 0 || p.AtExit || p.Eliminated || !p.Connected {
			t.Fatalf("unexpected initial player %+v", p)
		}
	}
	// View must be an immutable copy: mutating it does not affect the session.
	v.Players[0].Lives = 99
	if got := playerByID(t, s, 1).Lives; got != 5 {
		t.Fatalf("View leaked internal state: lives = %d, want 5", got)
	}
}

func TestCoopViewJSONShape(t *testing.T) {
	s := newCoopForTest(t, coopManifest(), false, []int{1, 2})
	coopReady(t, s)
	v := s.View()
	assertJSONEqual(t, v, `{
		"session_id":"coop-1","revision":1,"status":"running","reason":"",
		"level":1,"next_level":2,
		"coins":{"collected":0,"total":3},"fruits":{"collected":0,"total":2},
		"timer":{"enabled":false,"remaining_ms":300000,"display":"--:--"},
		"wall_unlocked":false,
		"players":[
			{"id":1,"lives":5,"max_lives":7,"score":0,"at_exit":false,"eliminated":false,"connected":true},
			{"id":2,"lives":5,"max_lives":7,"score":0,"at_exit":false,"eliminated":false,"connected":true}
		]
	}`)
}

// --- start, pause, resume --------------------------------------------------

func TestCoopLevelReadyAndPauseResume(t *testing.T) {
	s := newCoopForTest(t, coopManifest(), true, []int{1, 2})
	res := coopReady(t, s)
	if s.View().Status != StatusRunning || res.View.Status != StatusRunning {
		t.Fatalf("level.ready must switch to running, got %q", res.View.Status)
	}
	if res.View.Revision != 1 {
		t.Fatalf("revision after level.ready = %d, want 1", res.View.Revision)
	}
	// Wall-less level 1 has no unlock on start.
	if hasEvent(res.Events, EventUnlockWall, 0) {
		t.Fatalf("level 1 has no wall, unexpected unlock_wall: %+v", res.Events)
	}
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.LevelReady() })

	// The timer advances while running.
	s.Tick(1.0)
	remaining := s.View().Timer.RemainingMS
	if remaining >= 300000 || remaining <= 0 {
		t.Fatalf("timer did not advance: remaining_ms=%d", remaining)
	}

	pauseRes := coopRun(t, s.Pause)
	if pauseRes.View.Status != StatusPaused {
		t.Fatalf("pause status = %q", pauseRes.View.Status)
	}
	pausedRemaining := s.View().Timer.RemainingMS
	s.Tick(5.0)
	if got := s.View().Timer.RemainingMS; got != pausedRemaining {
		t.Fatalf("timer moved while paused: %d -> %d", pausedRemaining, got)
	}
	// No mutations other than player.left are allowed while paused.
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.Pickups(1, Pickups{Coins: 1}) })
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.PlayerFell(1) })
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.ExitReached(1) })
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.Pause() })
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.LevelReady() })

	resumeRes := coopRun(t, s.Resume)
	if resumeRes.View.Status != StatusRunning {
		t.Fatalf("resume status = %q", resumeRes.View.Status)
	}
	if got := s.View().Timer.RemainingMS; got != pausedRemaining {
		t.Fatalf("resume changed remaining time: %d -> %d", pausedRemaining, got)
	}
	s.Tick(1.0)
	if got := s.View().Timer.RemainingMS; got >= pausedRemaining {
		t.Fatalf("timer did not resume: %d -> %d", pausedRemaining, got)
	}
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.Resume() })
}

func TestCoopAutoUnlockWhenNoFruits(t *testing.T) {
	s := newCoopForTest(t, coopManifest(), false, []int{1, 2})
	coopReady(t, s)
	res, err := s.ExitReached(1)
	coopOK(t, res, err)
	res, err = s.ExitReached(2)
	res = coopOK(t, res, err)
	if res.View.Level != 2 || res.View.Status != StatusWaitingLevel {
		t.Fatalf("transition failed: %+v", res.View)
	}
	// Level 2 has a fruit and a wall: no unlock on start.
	res = coopReady(t, s)
	if hasEvent(res.Events, EventUnlockWall, 0) {
		t.Fatalf("level 2 still has fruit: unexpected unlock_wall")
	}
	// Move to level 3 (no fruit, wall): level.ready unlocks immediately.
	if _, err := s.ExitReached(1); err != nil {
		t.Fatal(err)
	}
	if _, err := s.ExitReached(2); err != nil {
		t.Fatal(err)
	}
	if s.View().Level != 3 {
		t.Fatalf("expected level 3, got %d", s.View().Level)
	}
	res = coopReady(t, s)
	if !hasEvent(res.Events, EventUnlockWall, 0) || !res.View.WallUnlocked {
		t.Fatalf("level 3 (no fruits, wall) must unlock on start: %+v %+v", res.Events, res.View)
	}
}

// --- pickups: personal score, shared counters, atomicity, hearts -----------

func TestCoopPickupsPersonalScoreAndSharedCounters(t *testing.T) {
	s := newCoopForTest(t, coopManifest(), false, []int{1, 2})
	coopReady(t, s)
	res := coopPickups(t, s, 1, Pickups{Coins: 2, Fruits: 1})
	if res.Accepted == nil || *res.Accepted != (Pickups{Coins: 2, Fruits: 1}) {
		t.Fatalf("unexpected accepted: %+v", res.Accepted)
	}
	if got := res.View.Coins; got != (CounterView{Collected: 2, Total: 3}) {
		t.Fatalf("coins = %+v", got)
	}
	if got := res.View.Fruits; got != (CounterView{Collected: 1, Total: 2}) {
		t.Fatalf("fruits = %+v", got)
	}
	p1 := playerByID(t, s, 1)
	p2 := playerByID(t, s, 2)
	if p1.Score != 2*50+100 {
		t.Fatalf("player 1 score = %d, want 200", p1.Score)
	}
	if p2.Score != 0 || p2.Lives != 5 {
		t.Fatalf("player 2 must not change from player 1's actions: %+v", p2)
	}
	// Player 2 collects the rest; shared counters accumulate; scores are personal.
	res = coopPickups(t, s, 2, Pickups{Coins: 1, Fruits: 1})
	if playerByID(t, s, 1).Score != 200 || playerByID(t, s, 2).Score != 150 {
		t.Fatalf("scores after p2 pickup: p1=%d p2=%d", playerByID(t, s, 1).Score, playerByID(t, s, 2).Score)
	}
	if res.View.Coins.Collected != 3 || res.View.Fruits.Collected != 2 {
		t.Fatalf("shared counters = %+v %+v", res.View.Coins, res.View.Fruits)
	}
	// No more coins/fruits remain: an over-limit command fails atomically.
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) {
		return s.Pickups(1, Pickups{Coins: 1})
	})
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) {
		return s.Pickups(2, Pickups{Fruits: 1})
	})
	// A command that mixes valid hearts with excessive coins must apply nothing.
	before := s.View()
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) {
		return s.Pickups(2, Pickups{Coins: 1, Hearts: 1})
	})
	if !reflect.DeepEqual(before, s.View()) {
		t.Fatalf("mixed invalid pickups mutated state")
	}
}

func TestCoopPickupsValidation(t *testing.T) {
	s := newCoopForTest(t, coopManifest(), false, []int{1, 2})
	coopReady(t, s)
	coopMustFail(t, s, ErrInvalidParams, func() (CoopResult, error) {
		return s.Pickups(1, Pickups{Coins: -1})
	})
	coopMustFail(t, s, ErrInvalidParams, func() (CoopResult, error) {
		return s.Pickups(1, Pickups{Fruits: -1})
	})
	coopMustFail(t, s, ErrInvalidParams, func() (CoopResult, error) {
		return s.Pickups(1, Pickups{Hearts: -1})
	})
	// Unknown player id: parameter error, no mutation.
	coopMustFail(t, s, ErrInvalidParams, func() (CoopResult, error) {
		return s.Pickups(3, Pickups{Coins: 1})
	})
	coopMustFail(t, s, ErrInvalidParams, func() (CoopResult, error) {
		return s.Pickups(0, Pickups{Coins: 1})
	})
}

func TestCoopPickupsHeartsRespectMaxLives(t *testing.T) {
	s := newCoopForTest(t, coopManifest(), false, []int{1, 2})
	coopReady(t, s)
	// Player 1 falls twice: 5 -> 3 lives.
	for i := 0; i < 2; i++ {
		res, err := s.PlayerFell(1)
		coopOK(t, res, err)
	}
	if got := playerByID(t, s, 1).Lives; got != 3 {
		t.Fatalf("lives after two falls = %d, want 3", got)
	}
	// Two hearts requested with room 4: both accepted, lives = 5.
	res := coopPickups(t, s, 1, Pickups{Hearts: 2})
	if res.Accepted == nil || res.Accepted.Hearts != 2 {
		t.Fatalf("accepted hearts = %+v, want 2", res.Accepted)
	}
	if got := playerByID(t, s, 1).Lives; got != 5 {
		t.Fatalf("lives = %d, want 5", got)
	}
	// Room is now 2. Request 3 hearts: only 2 are consumed and applied; the
	// player is at max, score/counters elsewhere are unaffected.
	res = coopPickups(t, s, 1, Pickups{Hearts: 3})
	if res.Accepted == nil || res.Accepted.Hearts != 2 {
		t.Fatalf("accepted hearts = %+v, want 2", res.Accepted)
	}
	if got := playerByID(t, s, 1).Lives; got != 7 {
		t.Fatalf("lives = %d, want 7 (max)", got)
	}
	// At full health a heart is not consumed at all.
	res = coopPickups(t, s, 1, Pickups{Hearts: 1})
	if res.Accepted == nil || res.Accepted.Hearts != 0 {
		t.Fatalf("accepted hearts at full health = %+v, want 0", res.Accepted)
	}
	if got := playerByID(t, s, 1).Lives; got != 7 {
		t.Fatalf("lives = %d, want 7", got)
	}
	// The other player's health is untouched.
	if got := playerByID(t, s, 2).Lives; got != 5 {
		t.Fatalf("player 2 lives = %d, want 5", got)
	}
	// Coins and fruits are still applied together with trimmed hearts.
	res = coopPickups(t, s, 1, Pickups{Coins: 1, Fruits: 1, Hearts: 1})
	if res.Accepted == nil || *res.Accepted != (Pickups{Coins: 1, Fruits: 1, Hearts: 0}) {
		t.Fatalf("accepted = %+v", res.Accepted)
	}
	if res.View.Coins.Collected != 1 || res.View.Fruits.Collected != 1 {
		t.Fatalf("counters = %+v %+v", res.View.Coins, res.View.Fruits)
	}
	// Healing can never go above max_lives, even over many commands.
	for i := 0; i < 20; i++ {
		_, _ = s.Pickups(1, Pickups{Hearts: 1})
		if lives := playerByID(t, s, 1).Lives; lives < 0 || lives > 7 {
			t.Fatalf("lives out of range: %d", lives)
		}
	}
}

func TestCoopWallUnlocksOnceWhenFruitsCollected(t *testing.T) {
	manifest := &testManifest{levels: map[int]LevelMeta{
		1: {Number: 1, TimerSeconds: 300, CoinsTotal: 1, FruitsTotal: 0, HasWall: false, NextLevel: 2},
		2: {Number: 2, TimerSeconds: 300, CoinsTotal: 3, FruitsTotal: 2, HasWall: true, NextLevel: 0},
	}}
	s := newCoopForTest(t, manifest, false, []int{1, 2})
	coopReady(t, s)
	// Reach level 2 (2 fruits, wall).
	if _, err := s.ExitReached(1); err != nil {
		t.Fatal(err)
	}
	if _, err := s.ExitReached(2); err != nil {
		t.Fatal(err)
	}
	coopReady(t, s)
	res := coopPickups(t, s, 1, Pickups{Fruits: 1})
	if hasEvent(res.Events, EventUnlockWall, 0) || res.View.WallUnlocked {
		t.Fatalf("wall unlocked with fruit still remaining: %+v", res)
	}
	res = coopPickups(t, s, 2, Pickups{Fruits: 1})
	if !hasEvent(res.Events, EventUnlockWall, 0) || !res.View.WallUnlocked {
		t.Fatalf("wall must unlock when the last fruit is collected: %+v", res)
	}
	if got := countEvents(res.Events, EventUnlockWall); got != 1 {
		t.Fatalf("unlock_wall emitted %d times, want 1", got)
	}
	// Later pickups (coins) do not repeat the event.
	res = coopPickups(t, s, 1, Pickups{Coins: 1})
	if hasEvent(res.Events, EventUnlockWall, 0) {
		t.Fatalf("unlock_wall repeated: %+v", res.Events)
	}
}

func countEvents(events []Event, typ string) int {
	n := 0
	for _, ev := range events {
		if ev.Type == typ {
			n++
		}
	}
	return n
}

// --- falls, elimination, defeat --------------------------------------------

func TestCoopFallRespawnAndElimination(t *testing.T) {
	s := newCoopForTest(t, coopManifest(), false, []int{1, 2}, func(r *Rules) {
		r.StartLives = 2
		r.MaxLives = 3
	})
	coopReady(t, s)
	res, err := s.PlayerFell(1)
	res = coopOK(t, res, err)
	if !hasEvent(res.Events, EventRespawn, 1) || hasEvent(res.Events, EventGameOver, 0) {
		t.Fatalf("first fall must respawn: %+v", res.Events)
	}
	if got := playerByID(t, s, 1).Lives; got != 1 {
		t.Fatalf("lives after first fall = %d, want 1", got)
	}
	if s.View().Status != StatusRunning {
		t.Fatalf("status after first fall = %q", s.View().Status)
	}
	// Second fall: eliminated, but player 2 is still active, so the run goes on.
	res, err = s.PlayerFell(1)
	res = coopOK(t, res, err)
	if !hasEvent(res.Events, EventPlayerEliminated, 1) {
		t.Fatalf("second fall must emit player_eliminated(1): %+v", res.Events)
	}
	if hasEvent(res.Events, EventGameOver, 0) || res.View.Status != StatusRunning {
		t.Fatalf("run must continue while another player is active: %+v", res.View)
	}
	p1 := playerByID(t, s, 1)
	if !p1.Eliminated || p1.Lives != 0 {
		t.Fatalf("player 1 must be eliminated with 0 lives: %+v", p1)
	}
	// A confirmed elimination cannot be applied again; no extra life is lost.
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.PlayerFell(1) })
	// An eliminated player cannot collect or leave through the exit.
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) {
		return s.Pickups(1, Pickups{Coins: 1})
	})
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.ExitReached(1) })
	// The surviving player can finish the level alone; the eliminated player
	// returns next level with full lives, keeping the score (score earned here).
	coopPickups(t, s, 2, Pickups{Coins: 2})
	res, err = s.ExitReached(2)
	res = coopOK(t, res, err)
	if res.View.Status != StatusWaitingLevel || res.View.Level != 2 {
		t.Fatalf("single active player must complete the level: %+v", res.View)
	}
	if !hasEvent(res.Events, EventLoadLevel, 0) {
		t.Fatalf("expected load_level event: %+v", res.Events)
	}
	p1 = playerByID(t, s, 1)
	p2 := playerByID(t, s, 2)
	if p1.Eliminated || p1.Lives != 2 || !p1.Connected {
		t.Fatalf("eliminated player must be restored on the next level: %+v", p1)
	}
	if p2.Lives != 2 || p2.Score != 100 {
		t.Fatalf("surviving player state after transition: %+v", p2)
	}
	if res.View.Coins.Collected != 0 || res.View.Fruits.Collected != 0 {
		t.Fatalf("shared counters must reset on transition: %+v %+v", res.View.Coins, res.View.Fruits)
	}
	if s.View().Status != StatusWaitingLevel {
		t.Fatalf("new level must wait for level.ready")
	}
}

func TestCoopDefeatWhenLastActivePlayerFalls(t *testing.T) {
	s := newCoopForTest(t, coopManifest(), true, []int{1, 2, 3}, func(r *Rules) {
		r.StartLives = 1
		r.MaxLives = 2
	})
	coopReady(t, s)
	for _, id := range []int{1, 2} {
		res, err := s.PlayerFell(id)
		coopOK(t, res, err)
		if s.View().Status != StatusRunning {
			t.Fatalf("run ended too early after player %d fell: %q", id, s.View().Status)
		}
	}
	res, err := s.PlayerFell(3)
	res = coopOK(t, res, err)
	if res.View.Status != StatusGameOver || res.View.Reason != ReasonNoLives {
		t.Fatalf("last active fall must end the run: %+v", res.View)
	}
	if !hasEvent(res.Events, EventGameOver, 0) {
		t.Fatalf("expected game_over event: %+v", res.Events)
	}
	// game_over event reason is no_lives.
	for _, ev := range res.Events {
		if ev.Type == EventGameOver && ev.Reason != string(ReasonNoLives) {
			t.Fatalf("game_over reason = %q", ev.Reason)
		}
	}
	if !hasEvent(res.Events, EventPlayerEliminated, 3) {
		t.Fatalf("expected player_eliminated(3): %+v", res.Events)
	}
	// Terminal state is absorbing for mutations.
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.PlayerFell(1) })
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.Pickups(1, Pickups{Coins: 1}) })
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.ExitReached(1) })
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.Pause() })
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.Resume() })
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.LevelReady() })
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.PlayerLeft(1) })
	// Tick does not change the terminal state or the timer.
	before := s.View()
	s.Tick(1.0)
	if !reflect.DeepEqual(before, s.View()) {
		t.Fatalf("Tick changed a terminal session")
	}
}

func TestCoopPauseBlocksTimeOut(t *testing.T) {
	s := newCoopForTest(t, &testManifest{levels: map[int]LevelMeta{
		1: {Number: 1, TimerSeconds: 1, CoinsTotal: 1, FruitsTotal: 0, NextLevel: 0},
	}}, true, []int{1, 2})
	coopReady(t, s)
	coopRun(t, func() (CoopResult, error) { return s.Pause() })
	s.Tick(10.0)
	if s.View().Status != StatusPaused || s.View().Reason != "" {
		t.Fatalf("timer expired while paused: %+v", s.View())
	}
	coopRun(t, func() (CoopResult, error) { return s.Resume() })
	coopAdvanceSteps(s, 59)
	if s.View().Status != StatusRunning {
		t.Fatalf("timer expired too early after resume: %+v", s.View())
	}
	coopAdvanceSteps(s, 1)
	v := s.View()
	if v.Status != StatusGameOver || v.Reason != ReasonTimeUp {
		t.Fatalf("timer must expire after the remaining half second: %+v", v)
	}
	if v.Timer.RemainingMS != 0 {
		t.Fatalf("remaining_ms after expiry = %d", v.Timer.RemainingMS)
	}
	if lives := playerByID(t, s, 1).Lives; lives != 5 {
		t.Fatalf("time_up must not remove lives: %d", lives)
	}
}

func TestCoopTimerExpiresBetweenCommands(t *testing.T) {
	s := newCoopForTest(t, &testManifest{levels: map[int]LevelMeta{
		1: {Number: 1, TimerSeconds: 0.5, CoinsTotal: 2, FruitsTotal: 1, NextLevel: 0},
	}}, true, []int{1, 2})
	coopReady(t, s)
	// Tick crossing the whole remaining time between two commands.
	coopAdvanceSteps(s, 30)
	if s.View().Status != StatusGameOver || s.View().Reason != ReasonTimeUp {
		t.Fatalf("expected time_up, got %+v", s.View())
	}
	// A fact that was queued before the expiry arrives after it: rejected
	// without mutation and without retry.
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) {
		return s.Pickups(1, Pickups{Coins: 1})
	})
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.Pause() })
	rev := s.View().Revision
	s.Tick(1.0)
	if s.View().Revision != rev {
		t.Fatalf("Tick after terminal changed revision")
	}
}

// --- exit quorum, leave, deferred quorum ----------------------------------

func TestCoopExitQuorum(t *testing.T) {
	s := newCoopForTest(t, coopManifest(), false, []int{1, 2, 3})
	coopReady(t, s)
	coopPickups(t, s, 1, Pickups{Coins: 1, Fruits: 1})
	res, err := s.ExitReached(2)
	res = coopOK(t, res, err)
	if !hasEvent(res.Events, EventPlayerAtExit, 2) {
		t.Fatalf("expected player_at_exit(2): %+v", res.Events)
	}
	if res.View.Status != StatusRunning || !playerByID(t, s, 2).AtExit {
		t.Fatalf("quorum must not be reached with 1 of 3 at exit: %+v", res.View)
	}
	// A player at the exit is blocked and cannot repeat or be targeted by facts.
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.ExitReached(2) })
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.PlayerFell(2) })
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) {
		return s.Pickups(2, Pickups{Coins: 1})
	})
	// Others keep playing; the world is not blocked by one player waiting.
	res = coopPickups(t, s, 1, Pickups{Coins: 1})
	if res.View.Coins.Collected != 2 {
		t.Fatalf("other players must keep collecting: %+v", res.View.Coins)
	}
	coopRun(t, func() (CoopResult, error) { return s.ExitReached(1) })
	if s.View().Status != StatusRunning {
		t.Fatalf("transition with 2 of 3 at exit")
	}
	res, err = s.ExitReached(3)
	res = coopOK(t, res, err)
	if res.View.Status != StatusWaitingLevel || res.View.Level != 2 {
		t.Fatalf("all at exit must load the next level: %+v", res.View)
	}
	if !hasEvent(res.Events, EventLoadLevel, 0) {
		t.Fatalf("expected load_level: %+v", res.Events)
	}
	for _, p := range res.View.Players {
		if p.AtExit || p.Eliminated || !p.Connected || p.Lives != 5 {
			t.Fatalf("players must be reset at the new level: %+v", p)
		}
	}
	// Scores survive the transition.
	if res.View.Players[0].Score != 200 || res.View.Players[1].Score != 0 || res.View.Players[2].Score != 0 {
		t.Fatalf("scores must survive transition: %+v", res.View.Players)
	}
	if res.View.Level != 2 || res.View.NextLevel != 3 {
		t.Fatalf("level fields after transition: %+v", res.View)
	}
	// Shared counters reset to the new level totals.
	if res.View.Coins.Collected != 0 || res.View.Fruits.Collected != 0 || res.View.Coins.Total != 4 || res.View.Fruits.Total != 1 {
		t.Fatalf("counters after transition: %+v %+v", res.View.Coins, res.View.Fruits)
	}
	// level.ready is needed again before facts are accepted.
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.ExitReached(1) })
	coopReady(t, s)
}

func TestCoopExitQuorumSurvivesSingleActivePlayer(t *testing.T) {
	s := newCoopForTest(t, coopManifest(), false, []int{1, 2, 3}, func(r *Rules) {
		r.StartLives = 1
		r.MaxLives = 2
	})
	coopReady(t, s)
	coopRun(t, func() (CoopResult, error) { return s.PlayerFell(2) })
	coopRun(t, func() (CoopResult, error) { return s.PlayerFell(3) })
	if s.View().Status != StatusRunning {
		t.Fatalf("one active player must be enough: %q", s.View().Status)
	}
	// Player 2 is eliminated; leaving is still allowed and changes the roster.
	res, err := s.PlayerLeft(2)
	res = coopOK(t, res, err)
	if res.View.Status != StatusRunning {
		t.Fatalf("leaving an eliminated player must not end the run: %q", res.View.Status)
	}
	if playerByID(t, s, 2).Connected {
		t.Fatalf("player 2 must be marked disconnected")
	}
	// Player 1 completes the level alone.
	res, err = s.ExitReached(1)
	res = coopOK(t, res, err)
	if res.View.Status != StatusWaitingLevel || res.View.Level != 2 {
		t.Fatalf("single active player at exit must transition: %+v", res.View)
	}
	if playerByID(t, s, 2).Connected {
		t.Fatalf("disconnected player must stay disconnected after transition")
	}
	if playerByID(t, s, 3).Eliminated || playerByID(t, s, 3).Lives != 1 {
		t.Fatalf("connected eliminated player must revive on next level: %+v", playerByID(t, s, 3))
	}
}

func TestCoopPlayerLeftRecalculatesQuorumImmediately(t *testing.T) {
	s := newCoopForTest(t, coopManifest(), false, []int{1, 2, 3})
	coopReady(t, s)
	coopRun(t, func() (CoopResult, error) { return s.ExitReached(1) })
	coopRun(t, func() (CoopResult, error) { return s.ExitReached(2) })
	// Players 1 and 2 are at the exit; player 3 is still playing.
	if s.View().Status != StatusRunning {
		t.Fatalf("status = %q", s.View().Status)
	}
	// Player 3 leaves: the remaining active players are already at the exit, so
	// the level must transition without getting stuck.
	res, err := s.PlayerLeft(3)
	res = coopOK(t, res, err)
	if !hasEvent(res.Events, EventPlayerLeft, 3) {
		t.Fatalf("expected player_left(3): %+v", res.Events)
	}
	if res.View.Status != StatusWaitingLevel || res.View.Level != 2 {
		t.Fatalf("leaving must apply the exit quorum immediately: %+v", res.View)
	}
	if !hasEvent(res.Events, EventLoadLevel, 0) {
		t.Fatalf("expected load_level: %+v", res.Events)
	}
	if playerByID(t, s, 3).Connected {
		t.Fatalf("player 3 must be disconnected")
	}
	// Leaving twice is rejected without mutation.
	coopReady(t, s)
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.PlayerLeft(3) })
	coopMustFail(t, s, ErrInvalidParams, func() (CoopResult, error) { return s.PlayerLeft(9) })
}

func TestCoopPlayerLeftDuringPauseDefersQuorum(t *testing.T) {
	s := newCoopForTest(t, coopManifest(), false, []int{1, 2, 3})
	coopReady(t, s)
	coopRun(t, func() (CoopResult, error) { return s.ExitReached(1) })
	coopRun(t, func() (CoopResult, error) { return s.ExitReached(2) })
	coopRun(t, func() (CoopResult, error) { return s.Pause() })
	// Player 3 leaves while paused: roster changes, but the transition waits.
	res, err := s.PlayerLeft(3)
	res = coopOK(t, res, err)
	if res.View.Status != StatusPaused || res.View.Level != 1 {
		t.Fatalf("leave in paused must not transition yet: %+v", res.View)
	}
	if playerByID(t, s, 3).Connected {
		t.Fatalf("player 3 must be disconnected immediately")
	}
	// Facts are still rejected while paused.
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.Pickups(1, Pickups{Coins: 1}) })
	// Resume applies the deferred quorum.
	res, err = s.Resume()
	res = coopOK(t, res, err)
	if res.View.Status != StatusWaitingLevel || res.View.Level != 2 {
		t.Fatalf("resume must apply the deferred quorum: %+v", res.View)
	}
	if !hasEvent(res.Events, EventLoadLevel, 0) {
		t.Fatalf("expected load_level on resume: %+v", res.Events)
	}
}

func TestCoopPlayerLeftDuringPauseEndsWhenNobodyActive(t *testing.T) {
	s := newCoopForTest(t, coopManifest(), false, []int{1, 2})
	coopReady(t, s)
	coopRun(t, func() (CoopResult, error) { return s.Pause() })
	coopRun(t, func() (CoopResult, error) { return s.PlayerLeft(2) })
	res, err := s.PlayerLeft(1)
	res = coopOK(t, res, err)
	if res.View.Status != StatusPaused {
		t.Fatalf("leaving the last player while paused must defer: %+v", res.View)
	}
	res, err = s.Resume()
	res = coopOK(t, res, err)
	if res.View.Status != StatusGameOver || res.View.Reason != ReasonNoLives {
		t.Fatalf("resume with no active players must end the run: %+v", res.View)
	}
	if !hasEvent(res.Events, EventGameOver, 0) {
		t.Fatalf("expected game_over: %+v", res.Events)
	}
}

func TestCoopPlayerLeftInWaitingLevelUpdatesRosterOnly(t *testing.T) {
	s := newCoopForTest(t, coopManifest(), false, []int{1, 2, 3})
	res, err := s.PlayerLeft(3)
	res = coopOK(t, res, err)
	if res.View.Status != StatusWaitingLevel || res.View.Level != 1 {
		t.Fatalf("leave in waiting_level must only update the roster: %+v", res.View)
	}
	if playerByID(t, s, 3).Connected {
		t.Fatalf("player 3 must be disconnected")
	}
	if !hasEvent(res.Events, EventPlayerLeft, 3) {
		t.Fatalf("expected player_left: %+v", res.Events)
	}
	// Starting after a leave works; the remaining players play normally.
	coopReady(t, s)
	coopPickups(t, s, 1, Pickups{Coins: 1})
	// The disconnected player cannot act.
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.ExitReached(3) })
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.PlayerFell(3) })
	// Two remaining players at exit -> transition.
	res, err = s.ExitReached(1)
	res = coopOK(t, res, err)
	coopRun(t, func() (CoopResult, error) { return s.ExitReached(2) })
	if res.View.Status != StatusRunning {
		t.Fatalf("unexpected transition with one of two at exit")
	}
	if s.View().Status != StatusWaitingLevel || s.View().Level != 2 {
		t.Fatalf("expected transition after both connected players reach the exit")
	}
}

func TestCoopPlayerLeftWhenAllLeaveRunning(t *testing.T) {
	s := newCoopForTest(t, coopManifest(), false, []int{1, 2})
	coopReady(t, s)
	coopRun(t, func() (CoopResult, error) { return s.PlayerLeft(2) })
	if s.View().Status != StatusRunning {
		t.Fatalf("one active player must remain running: %q", s.View().Status)
	}
	res, err := s.PlayerLeft(1)
	res = coopOK(t, res, err)
	if res.View.Status != StatusGameOver || res.View.Reason != ReasonNoLives {
		t.Fatalf("all players left in running must end the run: %+v", res.View)
	}
}

// --- all levels, victory ---------------------------------------------------

func TestCoopAllLevelsAndVictory(t *testing.T) {
	manifest := &testManifest{levels: map[int]LevelMeta{}}
	const n = 23
	for i := 1; i <= n; i++ {
		next := i + 1
		if i == n {
			next = 0
		}
		manifest.levels[i] = LevelMeta{Number: i, TimerSeconds: 100, CoinsTotal: 2, FruitsTotal: 1, HasWall: i%2 == 0, NextLevel: next}
	}
	s := newCoopForTest(t, manifest, false, []int{1, 2, 3, 4})
	for level := 1; level <= n; level++ {
		if s.View().Level != level || s.View().Status != StatusWaitingLevel {
			t.Fatalf("expected waiting_level on level %d, got %+v", level, s.View())
		}
		coopReady(t, s)
		// Each player earns personal score on every level.
		for _, id := range []int{1, 2, 3, 4} {
			res := coopPickups(t, s, id, Pickups{})
			_ = res
		}
		coopPickups(t, s, 1, Pickups{Coins: 1, Fruits: 1})
		coopPickups(t, s, 2, Pickups{Coins: 1})
		// Players fall a little; lives reset on the next level.
		for _, id := range []int{1, 2, 3, 4} {
			if _, err := s.PlayerFell(id); err != nil {
				t.Fatalf("level %d player %d fall: %v", level, id, err)
			}
		}
		var last CoopResult
		var err error
		for _, id := range []int{1, 2, 3, 4} {
			last, err = s.ExitReached(id)
			if err != nil {
				t.Fatalf("level %d exit %d: %v", level, id, err)
			}
			if id < 4 && last.View.Status != StatusRunning {
				t.Fatalf("level %d transitioned early at player %d: %+v", level, id, last.View)
			}
		}
		if level < n {
			if last.View.Status != StatusWaitingLevel || last.View.Level != level+1 {
				t.Fatalf("level %d transition: %+v", level, last.View)
			}
			if s.View().Status != StatusWaitingLevel {
				t.Fatalf("still accepting facts after transition on level %d", level)
			}
			for _, p := range s.View().Players {
				if p.Lives != 5 || p.Eliminated || p.AtExit {
					t.Fatalf("level %d: players must be reset: %+v", level, p)
				}
			}
			// Counters are per-level.
			if s.View().Coins.Collected != 0 || s.View().Fruits.Collected != 0 {
				t.Fatalf("level %d: counters not reset", level)
			}
		} else {
			if last.View.Status != StatusVictory {
				t.Fatalf("last level must end in victory: %+v", last.View)
			}
			if !hasEvent(last.Events, EventVictory, 0) {
				t.Fatalf("expected victory event: %+v", last.Events)
			}
		}
	}
	v := s.View()
	if v.Level != n {
		t.Fatalf("victory level = %d, want %d", v.Level, n)
	}
	// Scores persist across all levels: player 1 collected coin+fruit (150) on
	// each of 23 levels.
	if got := playerByID(t, s, 1).Score; got != 23*150 {
		t.Fatalf("player 1 final score = %d, want %d", got, 23*150)
	}
	if got := playerByID(t, s, 2).Score; got != 23*50 {
		t.Fatalf("player 2 final score = %d, want %d", got, 23*50)
	}
	// Terminal state rejects further mutations.
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.ExitReached(1) })
	coopMustFail(t, s, ErrInvalidState, func() (CoopResult, error) { return s.Pause() })
}

// --- state/command matrix --------------------------------------------------

func TestCoopStateCommandMatrix(t *testing.T) {
	builders := []struct {
		name  string
		build func(t *testing.T) *CoopSession
	}{
		{"waiting_level", func(t *testing.T) *CoopSession {
			return newCoopForTest(t, coopManifest(), true, []int{1, 2})
		}},
		{"running", func(t *testing.T) *CoopSession {
			s := newCoopForTest(t, coopManifest(), true, []int{1, 2})
			coopReady(t, s)
			return s
		}},
		{"paused", func(t *testing.T) *CoopSession {
			s := newCoopForTest(t, coopManifest(), true, []int{1, 2})
			coopReady(t, s)
			coopRun(t, func() (CoopResult, error) { return s.Pause() })
			return s
		}},
		{"game_over", func(t *testing.T) *CoopSession {
			s := newCoopForTest(t, coopManifest(), false, []int{1, 2}, func(r *Rules) {
				r.StartLives = 1
				r.MaxLives = 2
			})
			coopReady(t, s)
			coopRun(t, func() (CoopResult, error) { return s.PlayerFell(1) })
			coopRun(t, func() (CoopResult, error) { return s.PlayerFell(2) })
			return s
		}},
		{"victory", func(t *testing.T) *CoopSession {
			s := newCoopForTest(t, coopManifest(), false, []int{1, 2})
			for {
				coopReady(t, s)
				coopRun(t, func() (CoopResult, error) { return s.ExitReached(1) })
				res, err := s.ExitReached(2)
				res = coopOK(t, res, err)
				if res.View.Status == StatusVictory {
					return s
				}
				if res.View.Status != StatusWaitingLevel {
					t.Fatalf("unexpected status %q", res.View.Status)
				}
			}
		}},
	}
	commands := []struct {
		name     string
		execute  func(*CoopSession) (CoopResult, error)
		okStates map[string]bool
	}{
		{"level.ready", func(s *CoopSession) (CoopResult, error) { return s.LevelReady() }, map[string]bool{"waiting_level": true}},
		{"pause", func(s *CoopSession) (CoopResult, error) { return s.Pause() }, map[string]bool{"running": true}},
		{"resume", func(s *CoopSession) (CoopResult, error) { return s.Resume() }, map[string]bool{"paused": true}},
		{"pickups", func(s *CoopSession) (CoopResult, error) { return s.Pickups(1, Pickups{Coins: 1}) }, map[string]bool{"running": true}},
		{"player.fell", func(s *CoopSession) (CoopResult, error) { return s.PlayerFell(1) }, map[string]bool{"running": true}},
		{"exit.reached", func(s *CoopSession) (CoopResult, error) { return s.ExitReached(1) }, map[string]bool{"running": true}},
		{"player.left", func(s *CoopSession) (CoopResult, error) { return s.PlayerLeft(1) }, map[string]bool{"waiting_level": true, "running": true, "paused": true}},
	}
	for _, st := range builders {
		for _, cmd := range commands {
			t.Run(st.name+"/"+cmd.name, func(t *testing.T) {
				s := st.build(t)
				if got := string(s.View().Status); got != st.name {
					t.Fatalf("state setup produced %q, want %q", got, st.name)
				}
				before := s.View()
				res, err := cmd.execute(s)
				if cmd.okStates[st.name] {
					coopOK(t, res, err)
					if s.View().Revision != before.Revision+1 {
						t.Fatalf("revision after success = %d, want %d", s.View().Revision, before.Revision+1)
					}
					return
				}
				if err == nil {
					t.Fatalf("command succeeded in state %q: %+v", st.name, res)
				}
				if !errors.Is(err, ErrInvalidState) {
					t.Fatalf("expected ErrInvalidState, got %v", err)
				}
				if !reflect.DeepEqual(before, s.View()) {
					t.Fatalf("rejected command mutated state:\n before %+v\n after  %+v", before, s.View())
				}
			})
		}
	}
}

// --- randomized invariant sequence (property-style) ------------------------

func TestCoopRandomSequenceInvariants(t *testing.T) {
	rng := rand.New(rand.NewSource(20261228))
	ids := []int{1, 2, 3, 4}
	s := newCoopForTest(t, &testManifest{levels: map[int]LevelMeta{
		1: {Number: 1, TimerSeconds: 30, CoinsTotal: 10, FruitsTotal: 6, HasWall: true, NextLevel: 2},
		2: {Number: 2, TimerSeconds: 20, CoinsTotal: 8, FruitsTotal: 4, HasWall: true, NextLevel: 3},
		3: {Number: 3, TimerSeconds: 10, CoinsTotal: 5, FruitsTotal: 2, HasWall: false, NextLevel: 0},
	}}, true, ids)
	prev := s.View()
	prevScores := map[int]int{1: 0, 2: 0, 3: 0, 4: 0}
	for step := 0; step < 20000; step++ {
		v := s.View()
		// level-scoped invariants from before this step
		if v.Status == StatusWaitingLevel || v.Status == StatusRunning || v.Status == StatusPaused {
			if v.Coins.Collected < 0 || v.Coins.Collected > v.Coins.Total || v.Fruits.Collected < 0 || v.Fruits.Collected > v.Fruits.Total {
				t.Fatalf("step %d: shared counters out of range: %+v %+v", step, v.Coins, v.Fruits)
			}
		}
		for _, p := range v.Players {
			if p.Lives < 0 || p.Lives > p.MaxLives {
				t.Fatalf("step %d: lives out of range: %+v", step, p)
			}
			if p.Score < prevScores[p.ID] {
				t.Fatalf("step %d: score decreased for player %d: %d -> %d", step, p.ID, prevScores[p.ID], p.Score)
			}
		}
		if v.Revision < prev.Revision {
			t.Fatalf("step %d: revision went backwards", step)
		}
		if (prev.Status == StatusGameOver || prev.Status == StatusVictory) && v.Status != prev.Status {
			t.Fatalf("step %d: terminal status %q changed to %q", step, prev.Status, v.Status)
		}
		// counters only reset (never grow) within the same level, and only on
		// a level change; shared counters never decrease within a level.
		if v.Level == prev.Level && (v.Coins.Collected < prev.Coins.Collected || v.Fruits.Collected < prev.Fruits.Collected) {
			t.Fatalf("step %d: shared counters decreased within level %d", step, v.Level)
		}
		if v.Level != prev.Level {
			if v.Coins.Collected != 0 || v.Fruits.Collected != 0 {
				t.Fatalf("step %d: counters did not reset on transition", step)
			}
			for _, p := range v.Players {
				if p.Connected && (p.Lives != 5 || p.Eliminated || p.AtExit) {
					t.Fatalf("step %d: connected player not reset on transition: %+v", step, p)
				}
			}
		}
		prev = v
		for _, p := range v.Players {
			prevScores[p.ID] = p.Score
		}
		if v.Status == StatusGameOver || v.Status == StatusVictory {
			// Terminal: keep poking for a while to make sure nothing leaves it.
			if step%1000 == 0 {
				continue
			}
			if rng.Intn(4) == 0 {
				s.Tick(0.1)
			}
			continue
		}

		action := rng.Intn(100)
		switch {
		case action < 6:
			s.Tick(float64(rng.Intn(300)) / 100.0)
		case action < 16:
			_, _ = s.LevelReady()
		case action < 24:
			_, _ = s.Pause()
		case action < 32:
			_, _ = s.Resume()
		case action < 62:
			player := ids[rng.Intn(len(ids))]
			p := Pickups{
				Coins:  rng.Intn(4),
				Fruits: rng.Intn(3),
				Hearts: rng.Intn(2),
			}
			if rng.Intn(10) == 0 {
				p.Coins = -1
			}
			_, _ = s.Pickups(player, p)
		case action < 76:
			player := ids[rng.Intn(len(ids))]
			_, _ = s.PlayerFell(player)
		case action < 90:
			player := ids[rng.Intn(len(ids))]
			_, _ = s.ExitReached(player)
		default:
			player := ids[rng.Intn(len(ids))]
			_, _ = s.PlayerLeft(player)
		}
	}
}

// --- events JSON stays backwards compatible for solo ------------------------

func TestSoloEventJSONUnchangedByCoopPlayerField(t *testing.T) {
	assertJSONEqual(t, Event{Type: EventRespawn}, `{"type":"respawn"}`)
	assertJSONEqual(t, Event{Type: EventGameOver, Reason: string(ReasonNoLives)}, `{"type":"game_over","reason":"no_lives"}`)
	assertJSONEqual(t, Event{Type: EventRespawn, Player: 2}, `{"type":"respawn","player":2}`)
}
