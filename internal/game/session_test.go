package game

import (
	"errors"
	"fmt"
	"math"
	"reflect"
	"testing"
)

func TestNewSessionInitialState(t *testing.T) {
	manifest := &testManifest{levels: threeLevels()}
	s := newSessionForTest(t, manifest, true)

	want := View{
		SessionID: "test-1",
		Revision:  0,
		Status:    StatusWaitingLevel,
		Reason:    "",
		Level:     1,
		NextLevel: 2,
		Score:     0,
		Lives:     5,
		MaxLives:  7,
		Coins:     CounterView{Collected: 0, Total: 3},
		Fruits:    CounterView{Collected: 0, Total: 2},
		Timer:     TimerView{Enabled: true, RemainingMS: 300000, Display: "05:00"},
	}
	if got := s.View(); got != want {
		t.Fatalf("initial View = %+v, want %+v", got, want)
	}
	if s.ID() != "test-1" {
		t.Fatalf("ID() = %q, want test-1", s.ID())
	}
	// The timer does not run before level.ready.
	s.Tick(1.0)
	s.Tick(0.25)
	if got := s.View(); got != want {
		t.Fatalf("Tick before level.ready changed the view: %+v", got)
	}

	disabled := newSessionForTest(t, &testManifest{levels: threeLevels()}, false)
	want.Timer = TimerView{Enabled: false, RemainingMS: 300000, Display: "--:--"}
	if got := disabled.View(); got != want {
		t.Fatalf("initial View with disabled timer = %+v, want %+v", got, want)
	}
	disabled.Tick(1.0)
	if got := disabled.View(); got != want {
		t.Fatalf("Tick before level.ready (disabled timer) changed the view: %+v", got)
	}
}

func TestNewSessionValidation(t *testing.T) {
	manifest := &testManifest{levels: threeLevels()}
	cases := []struct {
		name     string
		manifest Manifest
		mutate   func(*Rules)
	}{
		{"nil manifest", nil, func(*Rules) {}},
		{"coin score zero", manifest, func(r *Rules) { r.CoinScore = 0 }},
		{"coin score negative", manifest, func(r *Rules) { r.CoinScore = -50 }},
		{"fruit score zero", manifest, func(r *Rules) { r.FruitScore = 0 }},
		{"fruit score negative", manifest, func(r *Rules) { r.FruitScore = -100 }},
		{"start lives zero", manifest, func(r *Rules) { r.StartLives = 0 }},
		{"start lives negative", manifest, func(r *Rules) { r.StartLives = -1 }},
		{"start lives above max", manifest, func(r *Rules) { r.StartLives = 8 }},
		{"max lives zero", manifest, func(r *Rules) { r.StartLives = 1; r.MaxLives = 0 }},
		{"tick hz zero", manifest, func(r *Rules) { r.TickHz = 0 }},
		{"tick hz negative", manifest, func(r *Rules) { r.TickHz = -60 }},
		{"max frame time zero", manifest, func(r *Rules) { r.MaxFrameTime = 0 }},
		{"max frame time negative", manifest, func(r *Rules) { r.MaxFrameTime = -0.25 }},
		{"max steps zero", manifest, func(r *Rules) { r.MaxSteps = 0 }},
		{"max steps negative", manifest, func(r *Rules) { r.MaxSteps = -8 }},
		{"missing start level", &testManifest{levels: map[int]LevelMeta{2: {Number: 2}}}, func(*Rules) {}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			rules := testRules()
			tc.mutate(&rules)
			s, err := NewSession("id", tc.manifest, rules, true)
			if !errors.Is(err, ErrInvalidParams) {
				t.Fatalf("NewSession() error = %v, want ErrInvalidParams", err)
			}
			if s != nil {
				t.Fatalf("NewSession() returned a session on error")
			}
		})
	}

	// Sanity check the unmodified base is accepted.
	if _, err := NewSession("ok", manifest, testRules(), false); err != nil {
		t.Fatalf("NewSession() with valid rules error = %v", err)
	}
}

func TestNewSessionAtCheckpoint(t *testing.T) {
	manifest := &testManifest{levels: threeLevels()}
	s, err := NewSessionAt("restored-1", manifest, testRules(), true, 2, 1250, 4)
	if err != nil {
		t.Fatalf("NewSessionAt() error = %v", err)
	}
	want := View{
		SessionID: "restored-1",
		Revision:  0,
		Status:    StatusWaitingLevel,
		Level:     2,
		NextLevel: 3,
		Score:     1250,
		Lives:     4,
		MaxLives:  7,
		Coins:     CounterView{Collected: 0, Total: 4},
		Fruits:    CounterView{Collected: 0, Total: 1},
		Timer:     TimerView{Enabled: true, RemainingMS: 120000, Display: "02:00"},
	}
	if got := s.View(); got != want {
		t.Fatalf("checkpoint initial View = %+v, want %+v", got, want)
	}
	// The restored level is a fresh attempt: the timer does not run yet.
	s.Tick(1.0)
	if got := s.View(); got != want {
		t.Fatalf("Tick before level.ready changed restored view: %+v", got)
	}

	ready := readySession(t, s)
	if ready.View.Status != StatusRunning || ready.View.Level != 2 ||
		ready.View.Score != 1250 || ready.View.Lives != 4 || ready.View.WallUnlocked {
		t.Fatalf("restored level.ready view = %+v", ready.View)
	}
	if ready.View.Timer != (TimerView{Enabled: true, RemainingMS: 120000, Display: "02:00"}) {
		t.Fatalf("restored timer after level.ready = %+v", ready.View.Timer)
	}

	next, err := s.ExitReached()
	if err != nil {
		t.Fatalf("ExitReached() error = %v", err)
	}
	if next.View.Status != StatusWaitingLevel || next.View.Level != 3 || next.View.NextLevel != 0 ||
		next.View.Score != 1250 || next.View.Lives != 4 {
		t.Fatalf("view after restored level exit = %+v", next.View)
	}
	if next.View.Coins != (CounterView{Collected: 0, Total: 1}) ||
		next.View.Fruits != (CounterView{Collected: 0, Total: 0}) ||
		next.View.Timer != (TimerView{Enabled: true, RemainingMS: 90000, Display: "01:30"}) {
		t.Fatalf("next level counters/timer were not reset: %+v", next.View)
	}
}

func TestNewSessionAtValidation(t *testing.T) {
	manifest := &testManifest{levels: threeLevels()}
	cases := []struct {
		name  string
		level int
		score int
		lives int
	}{
		{"level zero", 0, 0, 5},
		{"level negative", -1, 0, 5},
		{"missing level", 4, 0, 5},
		{"negative score", 1, -1, 5},
		{"zero lives", 1, 0, 0},
		{"negative lives", 1, 0, -1},
		{"lives above max", 1, 0, 8},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			s, err := NewSessionAt("id", manifest, testRules(), false, tc.level, tc.score, tc.lives)
			if !errors.Is(err, ErrInvalidParams) {
				t.Fatalf("NewSessionAt() error = %v, want ErrInvalidParams", err)
			}
			if s != nil {
				t.Fatalf("NewSessionAt() returned a session on error")
			}
		})
	}
	for _, lives := range []int{1, 7} {
		if _, err := NewSessionAt("id", manifest, testRules(), false, 1, 0, lives); err != nil {
			t.Fatalf("NewSessionAt() with lives=%d error = %v", lives, err)
		}
	}
	// Configuration errors remain errors, not restored state.
	if _, err := NewSessionAt("id", nil, testRules(), false, 1, 0, 5); !errors.Is(err, ErrInvalidParams) {
		t.Fatalf("NewSessionAt() with nil manifest error = %v", err)
	}
}

func TestLevelReadyStartsRunningAndTimer(t *testing.T) {
	s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true)
	res := readySession(t, s)
	if res.View.Status != StatusRunning || res.View.Revision != 1 {
		t.Fatalf("after level.ready: status=%q revision=%d, want running/1", res.View.Status, res.View.Revision)
	}
	if res.Accepted != nil {
		t.Fatalf("level.ready returned accepted=%+v", *res.Accepted)
	}
	if len(res.Events) != 0 {
		t.Fatalf("level.ready events = %+v, want none", res.Events)
	}
	if res.View.Timer != (TimerView{Enabled: true, RemainingMS: 300000, Display: "05:00"}) {
		t.Fatalf("timer after level.ready = %+v", res.View.Timer)
	}

	// level.ready twice is an invalid transition and changes nothing.
	before := s.View()
	if _, err := s.LevelReady(); !errors.Is(err, ErrInvalidState) {
		t.Fatalf("second level.ready error = %v, want ErrInvalidState", err)
	}
	if s.View() != before {
		t.Fatalf("failed level.ready changed the view")
	}

	// A full 1.0 s Tick is clamped to MaxSteps=8 steps (8/60 s).
	s.Tick(1.0)
	got := s.View()
	if got.Revision != 9 {
		t.Fatalf("revision after Tick(1.0) = %d, want 9", got.Revision)
	}
	if got.Timer.RemainingMS != 299867 || got.Timer.Display != "05:00" {
		t.Fatalf("timer after Tick(1.0) = %+v, want 299867ms/05:00", got.Timer)
	}
	if got.Status != StatusRunning {
		t.Fatalf("status after Tick(1.0) = %q, want running", got.Status)
	}

	// 52 more steps make one full second of game time consumed.
	advanceSteps(t, s, 52)
	got = s.View()
	if got.Revision != 61 || got.Timer.RemainingMS != 299000 || got.Timer.Display != "04:59" {
		t.Fatalf("after 60 steps: revision=%d timer=%+v, want 61 / 299000ms / 04:59", got.Revision, got.Timer)
	}

	// With the timer disabled level.ready still starts the run, but time does
	// not move.
	disabled := newSessionForTest(t, &testManifest{levels: threeLevels()}, false)
	readySession(t, disabled)
	before = disabled.View()
	advanceSteps(t, disabled, 60)
	if disabled.View() != before {
		t.Fatalf("Tick with disabled timer changed the view: %+v", disabled.View())
	}
}

// Port of test_coins_and_fruits_change_score_and_counters_once.
func TestPickupsScoreAndCountersOnce(t *testing.T) {
	s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true)
	readySession(t, s)

	res := pickupsOK(t, s, Pickups{Coins: 2, Fruits: 1})
	if res.Accepted == nil || *res.Accepted != (Pickups{Coins: 2, Fruits: 1, Hearts: 0}) {
		t.Fatalf("accepted = %+v, want {2 1 0}", res.Accepted)
	}
	if len(res.Events) != 0 {
		t.Fatalf("events = %+v, want none", res.Events)
	}
	v := res.View
	if v.Score != 200 || v.Coins != (CounterView{Collected: 2, Total: 3}) || v.Fruits != (CounterView{Collected: 1, Total: 2}) {
		t.Fatalf("view after pickups = score %d coins %+v fruits %+v, want 200 / {2 3} / {1 2}", v.Score, v.Coins, v.Fruits)
	}
	if v.Revision != 2 || v.Lives != 5 || v.Status != StatusRunning {
		t.Fatalf("view after pickups = revision %d lives %d status %q", v.Revision, v.Lives, v.Status)
	}

	// A zero pickups command is a successful no-op that still bumps revision.
	empty := pickupsOK(t, s, Pickups{})
	if empty.Accepted == nil || *empty.Accepted != (Pickups{}) {
		t.Fatalf("accepted for zero pickups = %+v, want zero", empty.Accepted)
	}
	if empty.View.Score != 200 || empty.View.Revision != 3 {
		t.Fatalf("view after zero pickups = score %d revision %d, want 200/3", empty.View.Score, empty.View.Revision)
	}
	if empty.View.Coins != (CounterView{2, 3}) || empty.View.Fruits != (CounterView{1, 2}) {
		t.Fatalf("counters after zero pickups = %+v / %+v", empty.View.Coins, empty.View.Fruits)
	}
}

// Port of test_heart_heals_up_to_max_lives and
// test_heart_at_full_health_does_not_exceed_maximum.
func TestPickupsHeartsCap(t *testing.T) {
	s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true, func(r *Rules) {
		r.StartLives = 2
		r.MaxLives = 5
	})
	readySession(t, s)

	cases := []struct {
		hearts       int
		wantAccepted int
		wantLives    int
	}{
		{2, 2, 4},
		{3, 1, 5},
		{1, 0, 5},
		{0, 0, 5},
		{100, 0, 5},
	}
	revision := int64(2) // after level.ready
	for _, tc := range cases {
		res := pickupsOK(t, s, Pickups{Hearts: tc.hearts})
		if res.Accepted == nil || res.Accepted.Hearts != tc.wantAccepted || res.Accepted.Coins != 0 || res.Accepted.Fruits != 0 {
			t.Fatalf("pickups hearts=%d accepted = %+v, want hearts %d", tc.hearts, res.Accepted, tc.wantAccepted)
		}
		if res.View.Lives != tc.wantLives {
			t.Fatalf("pickups hearts=%d lives = %d, want %d", tc.hearts, res.View.Lives, tc.wantLives)
		}
		if res.View.Score != 0 {
			t.Fatalf("hearts changed score to %d", res.View.Score)
		}
		if res.View.Revision != revision {
			t.Fatalf("revision = %d, want %d", res.View.Revision, revision)
		}
		revision++
	}
}

func TestPickupsRejectsInvalidAtomically(t *testing.T) {
	cases := []struct {
		name    string
		pickups Pickups
		wantErr error
	}{
		{"negative coins", Pickups{Coins: -1}, ErrInvalidParams},
		{"negative fruits", Pickups{Fruits: -1}, ErrInvalidParams},
		{"negative hearts", Pickups{Hearts: -1}, ErrInvalidParams},
		{"coins exceed remaining", Pickups{Coins: 4}, ErrInvalidState},
		{"fruits exceed remaining", Pickups{Fruits: 3}, ErrInvalidState},
		{"both exceed remaining", Pickups{Coins: 2, Fruits: 3}, ErrInvalidState},
		{"negative wins over excess", Pickups{Coins: -1, Fruits: 100}, ErrInvalidParams},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true)
			readySession(t, s)
			pickupsOK(t, s, Pickups{Coins: 1}) // some state to protect
			before := s.View()
			res, err := s.Pickups(tc.pickups)
			if !errors.Is(err, tc.wantErr) {
				t.Fatalf("Pickups(%+v) error = %v, want %v", tc.pickups, err, tc.wantErr)
			}
			if s.View() != before {
				t.Fatalf("failed Pickups changed the view:\n got %+v\nwant %+v", s.View(), before)
			}
			if res.Events != nil || res.Accepted != nil || res.View != (View{}) {
				t.Fatalf("failed Pickups returned non-zero Result: %+v", res)
			}
		})
	}
}

func TestPickupsUnlockWallExactlyOnce(t *testing.T) {
	levels := map[int]LevelMeta{
		1: {Number: 1, TimerSeconds: 300, CoinsTotal: 5, FruitsTotal: 2, HasWall: true, NextLevel: 0},
	}
	s := newSessionForTest(t, &testManifest{levels: levels}, true)
	readySession(t, s)
	if s.View().WallUnlocked {
		t.Fatalf("wall unlocked before any fruit was collected")
	}

	first := pickupsOK(t, s, Pickups{Fruits: 1})
	if first.View.WallUnlocked || len(first.Events) != 0 {
		t.Fatalf("wall unlocked after only 1 of 2 fruits: events=%+v wall=%v", first.Events, first.View.WallUnlocked)
	}
	second := pickupsOK(t, s, Pickups{Fruits: 1})
	if !second.View.WallUnlocked {
		t.Fatalf("wall not unlocked after collecting all fruits")
	}
	if !reflect.DeepEqual(second.Events, []Event{{Type: EventUnlockWall}}) {
		t.Fatalf("events on unlocking = %+v, want [unlock_wall]", second.Events)
	}
	// Nothing left to collect, and no event may repeat.
	for _, p := range []Pickups{{Coins: 1}, {}, {Hearts: 1}} {
		res := pickupsOK(t, s, p)
		if len(res.Events) != 0 {
			t.Fatalf("pickups %+v after unlock returned events %+v, want none", p, res.Events)
		}
		if !res.View.WallUnlocked {
			t.Fatalf("pickups %+v re-locked the wall", p)
		}
	}

	// A level with a wall and zero fruits unlocks on level.ready.
	zeroFruits := map[int]LevelMeta{
		1: {Number: 1, TimerSeconds: 60, CoinsTotal: 2, FruitsTotal: 0, HasWall: true, NextLevel: 0},
	}
	z := newSessionForTest(t, &testManifest{levels: zeroFruits}, true)
	ready := readySession(t, z)
	if !ready.View.WallUnlocked {
		t.Fatalf("wall with zero fruits was not unlocked by level.ready")
	}
	if !reflect.DeepEqual(ready.Events, []Event{{Type: EventUnlockWall}}) {
		t.Fatalf("level.ready events = %+v, want [unlock_wall]", ready.Events)
	}
	coins := pickupsOK(t, z, Pickups{Coins: 1})
	if len(coins.Events) != 0 {
		t.Fatalf("pickups after instant unlock returned events %+v, want none", coins.Events)
	}

	// Without a wall there is never an unlock event, even with zero fruits.
	noWall := map[int]LevelMeta{
		1: {Number: 1, TimerSeconds: 60, CoinsTotal: 2, FruitsTotal: 0, HasWall: false, NextLevel: 0},
	}
	n := newSessionForTest(t, &testManifest{levels: noWall}, true)
	ready = readySession(t, n)
	if ready.View.WallUnlocked || len(ready.Events) != 0 {
		t.Fatalf("level without a wall unlocked something: %+v", ready)
	}
}

func TestWallUnlockResetsOnNextLevel(t *testing.T) {
	levels := map[int]LevelMeta{
		1: {Number: 1, TimerSeconds: 300, CoinsTotal: 2, FruitsTotal: 2, HasWall: true, NextLevel: 2},
		2: {Number: 2, TimerSeconds: 200, CoinsTotal: 2, FruitsTotal: 1, HasWall: true, NextLevel: 0},
	}
	s := newSessionForTest(t, &testManifest{levels: levels}, true)
	readySession(t, s)
	res := pickupsOK(t, s, Pickups{Fruits: 2})
	if !res.View.WallUnlocked || !reflect.DeepEqual(res.Events, []Event{{Type: EventUnlockWall}}) {
		t.Fatalf("level 1 unlock failed: %+v", res)
	}
	exited := runOK(t, s.ExitReached)
	if exited.View.WallUnlocked {
		t.Fatalf("wall_unlocked was not reset for level 2")
	}
	if exited.View.Level != 2 || exited.View.Status != StatusWaitingLevel {
		t.Fatalf("after exit = level %d status %q", exited.View.Level, exited.View.Status)
	}
	ready := readySession(t, s)
	if ready.View.WallUnlocked || len(ready.Events) != 0 {
		t.Fatalf("wall of level 2 unlocked before its fruits were collected: %+v", ready)
	}
	res = pickupsOK(t, s, Pickups{Fruits: 1})
	if !res.View.WallUnlocked || !reflect.DeepEqual(res.Events, []Event{{Type: EventUnlockWall}}) {
		t.Fatalf("level 2 unlock failed: %+v", res)
	}
}

// Port of test_lose_life... and test_last_life_ends_run_without_respawn.
func TestPlayerFellRespawnAndGameOver(t *testing.T) {
	cases := []struct {
		name       string
		startLives int
		wantLives  int
		wantStatus Status
		wantReason GameOverReason
		wantEvents []Event
	}{
		{"non-lethal fall", 3, 2, StatusRunning, "", []Event{{Type: EventRespawn}}},
		{"two lives left", 2, 1, StatusRunning, "", []Event{{Type: EventRespawn}}},
		{"last life", 1, 0, StatusGameOver, ReasonNoLives, []Event{{Type: EventGameOver, Reason: string(ReasonNoLives)}}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true, func(r *Rules) {
				r.StartLives = tc.startLives
			})
			readySession(t, s)
			before := s.View()
			res := runOK(t, s.PlayerFell)
			if res.View.Lives != tc.wantLives {
				t.Fatalf("lives = %d, want %d", res.View.Lives, tc.wantLives)
			}
			if res.View.Status != tc.wantStatus || res.View.Reason != tc.wantReason {
				t.Fatalf("status/reason = %q/%q, want %q/%q", res.View.Status, res.View.Reason, tc.wantStatus, tc.wantReason)
			}
			if !reflect.DeepEqual(res.Events, tc.wantEvents) {
				t.Fatalf("events = %+v, want %+v", res.Events, tc.wantEvents)
			}
			if res.View.Revision != before.Revision+1 {
				t.Fatalf("revision = %d, want %d", res.View.Revision, before.Revision+1)
			}
			if res.Accepted != nil {
				t.Fatalf("player.fell returned accepted")
			}
			if tc.wantStatus == StatusRunning {
				// A non-lethal fall does not touch the timer.
				if res.View.Timer != before.Timer {
					t.Fatalf("respawn changed the timer: %+v -> %+v", before.Timer, res.View.Timer)
				}
			} else {
				// A lethal fall stops the timer: ticks change nothing.
				after := s.View()
				s.Tick(1.0)
				advanceSteps(t, s, 8)
				if s.View() != after {
					t.Fatalf("timer ticked after game over: %+v", s.View())
				}
				if after.Reason != ReasonNoLives || after.Timer.Enabled != true || after.Timer.RemainingMS != 300000 {
					t.Fatalf("game over view = %+v", after)
				}
			}
		})
	}
}

func TestPlayerFellAtZeroLivesIsIdempotentlyRejected(t *testing.T) {
	s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true, func(r *Rules) {
		r.StartLives = 3
	})
	readySession(t, s)
	for i := 0; i < 3; i++ {
		res := runOK(t, s.PlayerFell)
		wantLives := 2 - i
		if res.View.Lives != wantLives {
			t.Fatalf("fall %d: lives = %d, want %d", i+1, res.View.Lives, wantLives)
		}
		if i < 2 {
			if res.View.Status != StatusRunning || !reflect.DeepEqual(res.Events, []Event{{Type: EventRespawn}}) {
				t.Fatalf("fall %d: status=%q events=%+v", i+1, res.View.Status, res.Events)
			}
		} else {
			if res.View.Status != StatusGameOver || res.View.Reason != ReasonNoLives {
				t.Fatalf("last fall: status=%q reason=%q", res.View.Status, res.View.Reason)
			}
		}
	}
	before := s.View()
	res, err := s.PlayerFell()
	if !errors.Is(err, ErrInvalidState) {
		t.Fatalf("player.fell after game over error = %v, want ErrInvalidState", err)
	}
	if s.View() != before {
		t.Fatalf("player.fell after game over changed the view")
	}
	if before.Lives != 0 || res.Events != nil {
		t.Fatalf("lives = %d after game over, want 0", before.Lives)
	}
	// No other mutating command is allowed either; the state stays identical.
	for _, cmd := range []func() (Result, error){
		s.LevelReady, s.Pause, s.Resume, s.ExitReached, s.PlayerFell,
		func() (Result, error) { return s.Pickups(Pickups{Coins: 1}) },
		func() (Result, error) { return s.SetTimerEnabled(false) },
	} {
		if _, err := cmd(); !errors.Is(err, ErrInvalidState) {
			t.Fatalf("terminal command error = %v, want ErrInvalidState", err)
		}
	}
	if s.View() != before {
		t.Fatalf("terminal commands changed the view: %+v", s.View())
	}
}

func TestExitReachedLoadsNextLevel(t *testing.T) {
	s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true)
	readySession(t, s)
	pickupsOK(t, s, Pickups{Coins: 2, Fruits: 1})
	before := s.View()

	res := runOK(t, s.ExitReached)
	if !reflect.DeepEqual(res.Events, []Event{{Type: EventLoadLevel, Level: 2}}) {
		t.Fatalf("events = %+v, want [load_level 2]", res.Events)
	}
	want := View{
		SessionID: "test-1",
		Revision:  before.Revision + 1,
		Status:    StatusWaitingLevel,
		Reason:    "",
		Level:     2,
		NextLevel: 3,
		Score:     200,
		Lives:     5,
		MaxLives:  7,
		Coins:     CounterView{Collected: 0, Total: 4},
		Fruits:    CounterView{Collected: 0, Total: 1},
		Timer:     TimerView{Enabled: true, RemainingMS: 120000, Display: "02:00"},
	}
	if res.View != want {
		t.Fatalf("view after exit = %+v, want %+v", res.View, want)
	}
	if s.View() != want {
		t.Fatalf("stored view after exit = %+v, want %+v", s.View(), want)
	}
	if res.Accepted != nil {
		t.Fatalf("exit.reached returned accepted")
	}

	// The timer must not run while waiting for the client to build the level,
	// and exit.reached is not allowed again until level.ready.
	s.Tick(1.0)
	advanceSteps(t, s, 8)
	if s.View() != want {
		t.Fatalf("Tick while waiting_level changed the view: %+v", s.View())
	}
	if _, err := s.ExitReached(); !errors.Is(err, ErrInvalidState) {
		t.Fatalf("exit.reached in waiting_level error = %v, want ErrInvalidState", err)
	}
	if s.View() != want {
		t.Fatalf("failed exit.reached changed the view")
	}

	// level.ready for the new level starts the new timer and counters.
	ready := readySession(t, s)
	if ready.View.Status != StatusRunning || ready.View.Level != 2 || ready.View.Revision != want.Revision+1 {
		t.Fatalf("after level.ready for level 2: %+v", ready.View)
	}
	if len(ready.Events) != 0 {
		t.Fatalf("level 2 ready events = %+v, want none", ready.Events)
	}
	if ready.View.Timer != (TimerView{Enabled: true, RemainingMS: 120000, Display: "02:00"}) {
		t.Fatalf("level 2 timer = %+v", ready.View.Timer)
	}
}

func TestExitReachedLastLevelIsVictory(t *testing.T) {
	levels := map[int]LevelMeta{
		1: {Number: 1, TimerSeconds: 300, CoinsTotal: 2, FruitsTotal: 2, HasWall: true, NextLevel: 2},
		2: {Number: 2, TimerSeconds: 90, CoinsTotal: 1, FruitsTotal: 0, HasWall: true, NextLevel: 0},
	}
	s := newSessionForTest(t, &testManifest{levels: levels}, true)
	readySession(t, s)
	pickupsOK(t, s, Pickups{Fruits: 2}) // unlock wall on level 1
	exited := runOK(t, s.ExitReached)
	if exited.View.Level != 2 || exited.View.Status != StatusWaitingLevel || exited.View.WallUnlocked {
		t.Fatalf("after exit: %+v", exited.View)
	}
	if exited.View.Timer != (TimerView{Enabled: true, RemainingMS: 90000, Display: "01:30"}) {
		t.Fatalf("level 2 timer = %+v", exited.View.Timer)
	}
	ready := readySession(t, s)
	if !ready.View.WallUnlocked || !reflect.DeepEqual(ready.Events, []Event{{Type: EventUnlockWall}}) {
		t.Fatalf("level 2 ready: wall=%v events=%+v, want unlocked with unlock_wall", ready.View.WallUnlocked, ready.Events)
	}
	// Let the level 2 timer run for a few steps so victory visibly stops it.
	advanceSteps(t, s, 10)
	before := s.View()
	if before.Timer.RemainingMS >= 90000 {
		t.Fatalf("timer did not run before victory: %+v", before.Timer)
	}

	victory := runOK(t, s.ExitReached)
	if !reflect.DeepEqual(victory.Events, []Event{{Type: EventVictory}}) {
		t.Fatalf("victory events = %+v, want [victory]", victory.Events)
	}
	want := before
	want.Status = StatusVictory
	want.Reason = ""
	want.Revision = before.Revision + 1
	want.NextLevel = 0
	if victory.View != want {
		t.Fatalf("victory view = %+v, want %+v", victory.View, want)
	}
	if victory.Accepted != nil {
		t.Fatalf("exit.reached returned accepted")
	}
	// Victory is terminal: no ticking or further commands change anything.
	s.Tick(1.0)
	advanceSteps(t, s, 8)
	if s.View() != want {
		t.Fatalf("Tick after victory changed the view: %+v", s.View())
	}
	for _, cmd := range []func() (Result, error){
		s.LevelReady, s.Pause, s.Resume, s.ExitReached, s.PlayerFell,
		func() (Result, error) { return s.Pickups(Pickups{Coins: 1}) },
		func() (Result, error) { return s.SetTimerEnabled(false) },
	} {
		if _, err := cmd(); !errors.Is(err, ErrInvalidState) {
			t.Fatalf("terminal command error = %v, want ErrInvalidState", err)
		}
	}
	if s.View() != want {
		t.Fatalf("terminal commands changed the victory view: %+v", s.View())
	}
}

func TestExitReachedMissingNextLevelMetadata(t *testing.T) {
	levels := map[int]LevelMeta{
		1: {Number: 1, TimerSeconds: 300, CoinsTotal: 2, FruitsTotal: 2, HasWall: false, NextLevel: 5},
	}
	manifest := &testManifest{levels: levels, next: map[int]int{1: 5}}
	s := newSessionForTest(t, manifest, true)
	if s.View().NextLevel != 5 {
		t.Fatalf("NextLevel = %d, want 5 (from manifest.NextLevel)", s.View().NextLevel)
	}
	readySession(t, s)
	before := s.View()
	_, err := s.ExitReached()
	if err == nil {
		t.Fatalf("exit.reached with a missing next-level metadata succeeded")
	}
	if errors.Is(err, ErrInvalidState) || errors.Is(err, ErrInvalidParams) {
		t.Fatalf("missing next-level metadata error = %v, want an internal (non-sentinel) error", err)
	}
	if s.View() != before {
		t.Fatalf("failed exit.reached changed the view: %+v", s.View())
	}
}

func TestPauseResumeControlsTimerAndAccumulation(t *testing.T) {
	s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true)
	readySession(t, s) // revision 1
	s.Tick(1.0 / 60.0)
	if got := s.View(); got.Revision != 2 || got.Timer.RemainingMS != 299983 {
		t.Fatalf("after one step: revision=%d timer=%+v, want 2 / 299983ms", got.Revision, got.Timer)
	}
	paused := runOK(t, s.Pause)
	if paused.View.Status != StatusPaused || paused.View.Revision != 3 {
		t.Fatalf("after pause: status=%q revision=%d", paused.View.Status, paused.View.Revision)
	}
	if paused.View.Timer != (TimerView{Enabled: true, RemainingMS: 299983, Display: "05:00"}) {
		t.Fatalf("timer after pause = %+v", paused.View.Timer)
	}
	// Paused: neither timer nor accumulator may move.
	before := s.View()
	s.Tick(1.0)
	s.Tick(0.25)
	advanceSteps(t, s, 8)
	if s.View() != before {
		t.Fatalf("Tick while paused changed the view: %+v", s.View())
	}
	if _, err := s.Pause(); !errors.Is(err, ErrInvalidState) {
		t.Fatalf("pause while paused error = %v, want ErrInvalidState", err)
	}
	resumed := runOK(t, s.Resume)
	if resumed.View.Status != StatusRunning || resumed.View.Revision != 4 {
		t.Fatalf("after resume: status=%q revision=%d", resumed.View.Status, resumed.View.Revision)
	}
	if _, err := s.Resume(); !errors.Is(err, ErrInvalidState) {
		t.Fatalf("resume while running error = %v, want ErrInvalidState", err)
	}
	s.Tick(1.0 / 60.0)
	if got := s.View(); got.Revision != 5 || got.Timer.RemainingMS != 299967 {
		t.Fatalf("after resume + one step: revision=%d timer=%+v, want 5 / 299967ms", got.Revision, got.Timer)
	}

	// With the timer disabled pause/resume still work and time stays put.
	disabled := newSessionForTest(t, &testManifest{levels: threeLevels()}, false)
	readySession(t, disabled)
	runOK(t, disabled.Pause)
	before = disabled.View()
	runOK(t, disabled.Resume)
	disabled.Tick(1.0)
	if disabled.View().Timer != before.Timer {
		t.Fatalf("disabled timer moved across pause/resume: %+v", disabled.View().Timer)
	}
}

func TestPauseResetsAccumulatorResumeResetsAccumulator(t *testing.T) {
	s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true)
	readySession(t, s) // revision 1

	// Two 10 ms frames accumulate into exactly one 1/60 s step.
	s.Tick(0.01)
	if got := s.View(); got.Revision != 1 {
		t.Fatalf("revision after first 10ms tick = %d, want 1 (no step yet)", got.Revision)
	}
	s.Tick(0.01)
	if got := s.View(); got.Revision != 2 || got.Timer.RemainingMS != 299983 {
		t.Fatalf("after 20ms: revision=%d timer=%+v, want 2 / 299983ms", got.Revision, got.Timer)
	}

	// Pause and resume drop the partial pending time: 0.01 + 0.01 after
	// resume yields one step again, not two.
	runOK(t, s.Pause)  // revision 3
	runOK(t, s.Resume) // revision 4
	before := s.View()
	if before.Revision != 4 {
		t.Fatalf("revision after pause/resume = %d, want 4", before.Revision)
	}
	s.Tick(0.01)
	if s.View() != before {
		t.Fatalf("pending time survived pause/resume: %+v", s.View())
	}
	s.Tick(0.01)
	if got := s.View(); got.Revision != before.Revision+1 || got.Timer.RemainingMS != 299967 {
		t.Fatalf("after resume + 20ms: revision=%d timer=%+v, want %d / 299967ms", got.Revision, got.Timer, before.Revision+1)
	}
}

func TestSetTimerEnabledKeepsRemainingTime(t *testing.T) {
	s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true)
	readySession(t, s) // revision 1
	advanceSteps(t, s, 60)
	got := s.View()
	if got.Revision != 61 || got.Timer.RemainingMS != 299000 || got.Timer.Display != "04:59" {
		t.Fatalf("after 60 steps: revision=%d timer=%+v", got.Revision, got.Timer)
	}

	disabled := setTimerOK(t, s, false)
	if disabled.View.Timer != (TimerView{Enabled: false, RemainingMS: 299000, Display: "--:--"}) {
		t.Fatalf("timer after disabling = %+v", disabled.View.Timer)
	}
	if disabled.View.Revision != 62 || disabled.View.Score != 0 || disabled.View.Lives != 5 {
		t.Fatalf("unexpected view after disabling: %+v", disabled.View)
	}
	// Disabled: time stands still, including any partial accumulation.
	before := s.View()
	s.Tick(1.0)
	advanceSteps(t, s, 8)
	if s.View() != before {
		t.Fatalf("Tick with disabled timer changed the view: %+v", s.View())
	}

	enabled := setTimerOK(t, s, true)
	if enabled.View.Timer != (TimerView{Enabled: true, RemainingMS: 299000, Display: "04:59"}) {
		t.Fatalf("timer after re-enabling = %+v", enabled.View.Timer)
	}
	if enabled.View.Revision != 63 {
		t.Fatalf("revision after re-enabling = %d, want 63", enabled.View.Revision)
	}
	s.Tick(1.0 / 60.0)
	if got := s.View(); got.Revision != 64 || got.Timer.RemainingMS != 298983 || got.Timer.Display != "04:59" {
		t.Fatalf("after re-enable + one step: revision=%d timer=%+v", got.Revision, got.Timer)
	}
}

func TestSetTimerEnabledStateRules(t *testing.T) {
	// Same value still counts as a successful command and bumps revision.
	s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true)
	readySession(t, s) // revision 1
	res := setTimerOK(t, s, true)
	if res.View.Revision != 2 || res.View.Timer != (TimerView{Enabled: true, RemainingMS: 300000, Display: "05:00"}) {
		t.Fatalf("SetTimerEnabled(true) when already enabled: %+v", res.View)
	}

	// waiting_level: allowed, but it must not start the clock early.
	w := newSessionForTest(t, &testManifest{levels: threeLevels()}, false)
	enabled := setTimerOK(t, w, true)
	if !enabled.View.Timer.Enabled || enabled.View.Timer.Display != "05:00" || enabled.View.Revision != 1 {
		t.Fatalf("SetTimerEnabled(true) in waiting_level: %+v", enabled.View)
	}
	w.Tick(1.0)
	if w.View().Revision != 1 || w.View().Timer.RemainingMS != 300000 {
		t.Fatalf("timer ran in waiting_level after enabling it: %+v", w.View())
	}
	readySession(t, w)
	advanceSteps(t, w, 60)
	if got := w.View(); got.Timer.RemainingMS != 299000 || got.Timer.Display != "04:59" {
		t.Fatalf("timer enabled in waiting_level did not run after level.ready: %+v", got.Timer)
	}

	// paused: allowed, keeps remaining, and resume respects the flag.
	p := newSessionForTest(t, &testManifest{levels: threeLevels()}, true)
	readySession(t, p)
	advanceSteps(t, p, 30)
	runOK(t, p.Pause)
	off := setTimerOK(t, p, false)
	if off.View.Status != StatusPaused || off.View.Timer != (TimerView{Enabled: false, RemainingMS: 299500, Display: "--:--"}) {
		t.Fatalf("SetTimerEnabled(false) while paused: %+v", off.View)
	}
	runOK(t, p.Resume)
	before := p.View()
	advanceSteps(t, p, 8)
	if p.View() != before {
		t.Fatalf("timer ran after resume while disabled: %+v", p.View())
	}
	on := setTimerOK(t, p, true)
	if on.View.Timer != (TimerView{Enabled: true, RemainingMS: 299500, Display: "05:00"}) {
		t.Fatalf("SetTimerEnabled(true) while running: %+v", on.View.Timer)
	}
	p.Tick(1.0 / 60.0)
	if got := p.View(); got.Timer.RemainingMS != 299483 {
		t.Fatalf("timer did not start after enabling in running: %+v", got.Timer)
	}
}

// Port of test_session_uses_fixed_step_independent_of_frame_rate.
func TestTickFixedStepEquivalenceAtDifferentFrameRates(t *testing.T) {
	for _, fps := range []int{30, 60, 120} {
		t.Run(fmt.Sprintf("%dfps", fps), func(t *testing.T) {
			s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true)
			readySession(t, s)
			for i := 0; i < fps; i++ {
				s.Tick(1.0 / float64(fps))
			}
			got := s.View()
			if got.Revision != 61 {
				t.Fatalf("revision after 1s at %d fps = %d, want 61 (1 + 60 steps)", fps, got.Revision)
			}
			if got.Timer.RemainingMS != 299000 || got.Timer.Display != "04:59" {
				t.Fatalf("timer after 1s at %d fps = %+v, want 299000ms/04:59", fps, got.Timer)
			}
			if got.Status != StatusRunning {
				t.Fatalf("status after 1s at %d fps = %q, want running", fps, got.Status)
			}
		})
	}
}

func TestTickLongFrameIsClampedAndBacklogDropped(t *testing.T) {
	s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true)
	readySession(t, s) // revision 1

	s.Tick(5.0) // clamped to 0.25 s, at most 8 steps, backlog dropped
	got := s.View()
	if got.Revision != 9 {
		t.Fatalf("revision after Tick(5.0) = %d, want 9 (8 steps)", got.Revision)
	}
	if got.Timer.RemainingMS != 299867 || got.Timer.Display != "05:00" || got.Status != StatusRunning {
		t.Fatalf("after Tick(5.0): timer=%+v status=%q", got.Timer, got.Status)
	}
	// The dropped backlog must not turn into extra steps later: a sub-step
	// frame yields no step at all.
	s.Tick(0.016)
	if s.View() != got {
		t.Fatalf("dropped backlog came back: %+v", s.View())
	}
	// Every call is capped at MaxSteps, even with a huge delta.
	s.Tick(5.0)
	got2 := s.View()
	if got2.Revision != 17 || got2.Timer.RemainingMS != 299733 {
		t.Fatalf("after second Tick(5.0): revision=%d timer=%+v, want 17 / 299733ms", got2.Revision, got2.Timer)
	}
}

func TestTickIgnoresNonPositiveAndNonFiniteDelta(t *testing.T) {
	s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true)
	readySession(t, s)
	before := s.View()
	for _, dt := range []float64{0, -1, -0.25, math.NaN(), math.Inf(-1)} {
		s.Tick(dt)
		if s.View() != before {
			t.Fatalf("Tick(%v) changed the view: %+v", dt, s.View())
		}
	}
	// +Inf is a valid "very long frame": it clamps like any other long frame.
	s.Tick(math.Inf(1))
	got := s.View()
	if got.Revision != 9 || got.Timer.RemainingMS != 299867 {
		t.Fatalf("after Tick(+Inf): revision=%d timer=%+v, want 9 / 299867ms", got.Revision, got.Timer)
	}
}

func TestTimerExpiryExactlyOnce(t *testing.T) {
	eightsOfQuarter := []float64{0.25, 0.25, 0.25, 0.25, 0.25, 0.25, 0.25, 0.25}
	cases := []struct {
		name         string
		timerSeconds float64
		ticks        []float64
		wantRevision int64
	}{
		{"one second consumed as quarter-second frames", 1.0, eightsOfQuarter, 61},
		{"expires mid-frame and stops further steps", 0.05, []float64{0.25}, 4},
		{"expires on exactly one step", 1.0 / 60.0, []float64{1.0 / 60.0}, 2},
		{"partial frames accumulate to expiry", 0.03, []float64{0.01, 0.01, 0.01, 0.01}, 3},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			levels := map[int]LevelMeta{
				1: {Number: 1, TimerSeconds: tc.timerSeconds, CoinsTotal: 3, FruitsTotal: 2, HasWall: false, NextLevel: 0},
			}
			s := newSessionForTest(t, &testManifest{levels: levels}, true)
			readySession(t, s) // revision 1
			for _, dt := range tc.ticks {
				s.Tick(dt)
			}
			got := s.View()
			if got.Status != StatusGameOver || got.Reason != ReasonTimeUp {
				t.Fatalf("status/reason = %q/%q, want game_over/time_up", got.Status, got.Reason)
			}
			if got.Timer != (TimerView{Enabled: true, RemainingMS: 0, Display: "00:00"}) {
				t.Fatalf("timer after expiry = %+v, want 0ms/00:00", got.Timer)
			}
			if got.Revision != tc.wantRevision {
				t.Fatalf("revision after expiry = %d, want %d", got.Revision, tc.wantRevision)
			}
			if got.Lives != 5 || got.Score != 0 {
				t.Fatalf("expiry changed lives/score: %d/%d", got.Lives, got.Score)
			}
			if got.Level != 1 || got.NextLevel != 0 {
				t.Fatalf("expiry changed level info: %d/%d", got.Level, got.NextLevel)
			}

			// Time never expires twice and nothing moves after time_up.
			for i := 0; i < 3; i++ {
				s.Tick(0.25)
				s.Tick(1.0)
			}
			if s.View() != got {
				t.Fatalf("ticks after time_up changed the view: %+v", s.View())
			}
			for _, cmd := range []func() (Result, error){
				s.LevelReady, s.Pause, s.Resume, s.ExitReached, s.PlayerFell,
				func() (Result, error) { return s.Pickups(Pickups{Coins: 1}) },
				func() (Result, error) { return s.SetTimerEnabled(false) },
				func() (Result, error) { return s.SetTimerEnabled(true) },
			} {
				if _, err := cmd(); !errors.Is(err, ErrInvalidState) {
					t.Fatalf("command after time_up error = %v, want ErrInvalidState", err)
				}
			}
			if s.View() != got {
				t.Fatalf("commands after time_up changed the view: %+v", s.View())
			}
		})
	}
}

// Port of test_disabled_timer_does_not_decrease_or_end_run.
func TestDisabledTimerNeverExpires(t *testing.T) {
	levels := map[int]LevelMeta{
		1: {Number: 1, TimerSeconds: 0.01, CoinsTotal: 3, FruitsTotal: 2, HasWall: false, NextLevel: 0},
	}
	s := newSessionForTest(t, &testManifest{levels: levels}, false)
	ready := readySession(t, s)
	wantTimer := TimerView{Enabled: false, RemainingMS: 10, Display: "--:--"}
	if ready.View.Timer != wantTimer || ready.View.Status != StatusRunning {
		t.Fatalf("after level.ready: timer=%+v status=%q", ready.View.Timer, ready.View.Status)
	}
	before := s.View()
	for i := 0; i < 10; i++ {
		s.Tick(1.0)
	}
	if s.View() != before {
		t.Fatalf("disabled timer moved or expired: %+v", s.View())
	}

	// Enabling it while running restarts the countdown (remaining > 0).
	on := setTimerOK(t, s, true)
	if on.View.Timer != (TimerView{Enabled: true, RemainingMS: 10, Display: "00:01"}) || on.View.Revision != 2 {
		t.Fatalf("after enabling: %+v", on.View)
	}
	s.Tick(1.0)
	expired := s.View()
	if expired.Status != StatusGameOver || expired.Reason != ReasonTimeUp || expired.Revision != 3 {
		t.Fatalf("after enabling + tick: status=%q reason=%q revision=%d", expired.Status, expired.Reason, expired.Revision)
	}
	if expired.Timer != (TimerView{Enabled: true, RemainingMS: 0, Display: "00:00"}) {
		t.Fatalf("timer after expiry = %+v", expired.Timer)
	}
}

func TestNextLevelFromManifestAndMetadataFallback(t *testing.T) {
	// Fallback: Manifest.NextLevel always says "none", but LevelMeta.NextLevel
	// still names level 2, so the view and exit.reached use the metadata.
	fallback := &testManifest{levels: threeLevels(), noNext: true}
	s := newSessionForTest(t, fallback, true)
	if s.View().NextLevel != 2 {
		t.Fatalf("NextLevel with metadata fallback = %d, want 2", s.View().NextLevel)
	}
	readySession(t, s)
	res := runOK(t, s.ExitReached)
	if res.View.Level != 2 || res.View.NextLevel != 3 || !reflect.DeepEqual(res.Events, []Event{{Type: EventLoadLevel, Level: 2}}) {
		t.Fatalf("exit with metadata fallback: %+v events=%+v", res.View, res.Events)
	}

	// Manifest.NextLevel is authoritative when it disagrees with metadata.
	override := &testManifest{levels: threeLevels(), next: map[int]int{1: 3}}
	o := newSessionForTest(t, override, true)
	if o.View().NextLevel != 3 {
		t.Fatalf("NextLevel from manifest.NextLevel = %d, want 3", o.View().NextLevel)
	}
	readySession(t, o)
	res = runOK(t, o.ExitReached)
	if res.View.Level != 3 || res.View.NextLevel != 0 || res.View.Timer.RemainingMS != 90000 {
		t.Fatalf("exit via manifest.NextLevel: %+v", res.View)
	}
	if !reflect.DeepEqual(res.Events, []Event{{Type: EventLoadLevel, Level: 3}}) {
		t.Fatalf("events = %+v, want [load_level 3]", res.Events)
	}
}

func TestLevelTimerValuesAndDisplay(t *testing.T) {
	cases := []struct {
		name         string
		timerSeconds float64
		enabled      bool
		wantMS       int64
		wantDisplay  string
	}{
		{"five minutes enabled", 300, true, 300000, "05:00"},
		{"five minutes disabled", 300, false, 300000, "--:--"},
		{"one minute", 60, true, 60000, "01:00"},
		{"one minute disabled", 60, false, 60000, "--:--"},
		{"50 ms rounds display up", 0.05, true, 50, "00:01"},
		{"half millisecond rounds to even? no: away from zero", 5.0625, true, 5063, "00:06"},
		{"15.625 ms rounds to 16", 1.0 / 64.0, true, 16, "00:01"},
		{"59 seconds", 59, true, 59000, "00:59"},
		{"zero seconds", 0, true, 0, "00:00"},
		{"zero seconds disabled", 0, false, 0, "--:--"},
		{"negative seconds clamp to zero", -5, true, 0, "00:00"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			levels := map[int]LevelMeta{
				1: {Number: 1, TimerSeconds: tc.timerSeconds, CoinsTotal: 1, FruitsTotal: 1, HasWall: false, NextLevel: 0},
			}
			s := newSessionForTest(t, &testManifest{levels: levels}, tc.enabled)
			want := TimerView{Enabled: tc.enabled, RemainingMS: tc.wantMS, Display: tc.wantDisplay}
			if got := s.View().Timer; got != want {
				t.Fatalf("initial timer = %+v, want %+v", got, want)
			}
			// The same values must hold after level.ready.
			ready := readySession(t, s)
			if ready.View.Timer != want {
				t.Fatalf("timer after level.ready = %+v, want %+v", ready.View.Timer, want)
			}
		})
	}
}
