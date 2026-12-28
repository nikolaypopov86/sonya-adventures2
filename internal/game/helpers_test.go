package game

import (
	"encoding/json"
	"reflect"
	"testing"
)

// testManifest is an in-memory Manifest used by the domain tests.
type testManifest struct {
	levels map[int]LevelMeta
	// next, when non-nil, overrides NextLevel without checking that the
	// target level exists in levels (used for inconsistency tests).
	next map[int]int
	// noNext makes NextLevel always report "no next level", so the
	// LevelMeta.NextLevel fallback can be exercised.
	noNext bool
}

func (m *testManifest) Level(number int) (LevelMeta, bool) {
	meta, ok := m.levels[number]
	return meta, ok
}

func (m *testManifest) NextLevel(number int) (int, bool) {
	if m.noNext {
		return 0, false
	}
	if m.next != nil {
		next, ok := m.next[number]
		if !ok || next <= 0 {
			return 0, false
		}
		return next, true
	}
	meta, ok := m.levels[number]
	if !ok || meta.NextLevel <= 0 {
		return 0, false
	}
	if _, ok := m.levels[meta.NextLevel]; !ok {
		return 0, false
	}
	return meta.NextLevel, true
}

// threeLevels returns the default test manifest: level 1 (300 s, 3 coins,
// 2 fruits), level 2 (120 s, 4 coins, 1 fruit, wall) and level 3 (90 s,
// 1 coin, 0 fruits, wall).
func threeLevels() map[int]LevelMeta {
	return map[int]LevelMeta{
		1: {Number: 1, TimerSeconds: 300, CoinsTotal: 3, FruitsTotal: 2, HasWall: false, NextLevel: 2},
		2: {Number: 2, TimerSeconds: 120, CoinsTotal: 4, FruitsTotal: 1, HasWall: true, NextLevel: 3},
		3: {Number: 3, TimerSeconds: 90, CoinsTotal: 1, FruitsTotal: 0, HasWall: true, NextLevel: 0},
	}
}

// testRules mirrors the values loaded from the real content.
func testRules() Rules {
	return Rules{
		CoinScore:    50,
		FruitScore:   100,
		StartLives:   5,
		MaxLives:     7,
		StartLevel:   1,
		TickHz:       60,
		MaxFrameTime: 0.25,
		MaxSteps:     8,
	}
}

func newSessionForTest(t *testing.T, manifest Manifest, timerEnabled bool, changes ...func(*Rules)) *Session {
	t.Helper()
	rules := testRules()
	for _, change := range changes {
		change(&rules)
	}
	session, err := NewSession("test-1", manifest, rules, timerEnabled)
	if err != nil {
		t.Fatalf("NewSession() error = %v", err)
	}
	return session
}

func mustOK(t *testing.T, res Result, err error) Result {
	t.Helper()
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if res.Events == nil {
		t.Fatalf("Result.Events must be a non-nil slice")
	}
	return res
}

func readySession(t *testing.T, s *Session) Result {
	t.Helper()
	res, err := s.LevelReady()
	return mustOK(t, res, err)
}

// runOK runs one command closure and fails the test on error.
func runOK(t *testing.T, call func() (Result, error)) Result {
	t.Helper()
	res, err := call()
	return mustOK(t, res, err)
}

func pickupsOK(t *testing.T, s *Session, p Pickups) Result {
	t.Helper()
	res, err := s.Pickups(p)
	return mustOK(t, res, err)
}

func setTimerOK(t *testing.T, s *Session, enabled bool) Result {
	t.Helper()
	res, err := s.SetTimerEnabled(enabled)
	return mustOK(t, res, err)
}

// advanceSteps feeds exactly steps fixed simulation steps (1/60 s each) to the
// session, in chunks of at most MaxSteps so that nothing is clamped or dropped.
func advanceSteps(t *testing.T, s *Session, steps int) {
	t.Helper()
	const stepSeconds = 1.0 / 60.0
	for steps > 0 {
		n := steps
		if n > 8 {
			n = 8
		}
		s.Tick(float64(n) * stepSeconds)
		steps -= n
	}
}

// assertJSONEqual compares the JSON encoding of got with want semantically
// (object key order and whitespace are ignored).
func assertJSONEqual(t *testing.T, got any, want string) {
	t.Helper()
	gotRaw, err := json.Marshal(got)
	if err != nil {
		t.Fatalf("json.Marshal(got) error = %v", err)
	}
	var gotValue, wantValue any
	if err := json.Unmarshal(gotRaw, &gotValue); err != nil {
		t.Fatalf("json.Unmarshal(got) error = %v (raw %s)", err, gotRaw)
	}
	if err := json.Unmarshal([]byte(want), &wantValue); err != nil {
		t.Fatalf("bad want JSON %q: %v", want, err)
	}
	if !reflect.DeepEqual(gotValue, wantValue) {
		t.Fatalf("JSON mismatch:\n got: %s\nwant: %s", gotRaw, want)
	}
}
