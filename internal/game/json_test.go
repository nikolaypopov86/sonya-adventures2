package game

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestViewJSONShape(t *testing.T) {
	s := newSessionForTest(t, &testManifest{levels: threeLevels()}, false)
	assertJSONEqual(t, s.View(), `{
		"session_id": "test-1",
		"revision": 0,
		"status": "waiting_level",
		"reason": "",
		"level": 1,
		"next_level": 2,
		"score": 0,
		"lives": 5,
		"max_lives": 7,
		"coins": {"collected": 0, "total": 3},
		"fruits": {"collected": 0, "total": 2},
		"timer": {"enabled": false, "remaining_ms": 300000, "display": "--:--"},
		"wall_unlocked": false
	}`)
}

func TestResultJSONShapes(t *testing.T) {
	s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true)

	ready := readySession(t, s)
	assertJSONEqual(t, ready, `{
		"view": {
			"session_id": "test-1", "revision": 1, "status": "running", "reason": "",
			"level": 1, "next_level": 2, "score": 0, "lives": 5, "max_lives": 7,
			"coins": {"collected": 0, "total": 3}, "fruits": {"collected": 0, "total": 2},
			"timer": {"enabled": true, "remaining_ms": 300000, "display": "05:00"},
			"wall_unlocked": false
		},
		"events": []
	}`)
	raw, err := json.Marshal(ready)
	if err != nil {
		t.Fatalf("json.Marshal(ready) error = %v", err)
	}
	if strings.Contains(string(raw), `"events":null`) || !strings.Contains(string(raw), `"events":[]`) {
		t.Fatalf("level.ready JSON must contain events as [], got %s", raw)
	}
	if strings.Contains(string(raw), `"accepted"`) {
		t.Fatalf("level.ready JSON must omit accepted, got %s", raw)
	}

	pick := pickupsOK(t, s, Pickups{Coins: 1})
	assertJSONEqual(t, pick, `{
		"view": {
			"session_id": "test-1", "revision": 2, "status": "running", "reason": "",
			"level": 1, "next_level": 2, "score": 50, "lives": 5, "max_lives": 7,
			"coins": {"collected": 1, "total": 3}, "fruits": {"collected": 0, "total": 2},
			"timer": {"enabled": true, "remaining_ms": 300000, "display": "05:00"},
			"wall_unlocked": false
		},
		"events": [],
		"accepted": {"coins": 1, "fruits": 0, "hearts": 0}
	}`)

	zero := pickupsOK(t, s, Pickups{})
	assertJSONEqual(t, zero, `{
		"view": {
			"session_id": "test-1", "revision": 3, "status": "running", "reason": "",
			"level": 1, "next_level": 2, "score": 50, "lives": 5, "max_lives": 7,
			"coins": {"collected": 1, "total": 3}, "fruits": {"collected": 0, "total": 2},
			"timer": {"enabled": true, "remaining_ms": 300000, "display": "05:00"},
			"wall_unlocked": false
		},
		"events": [],
		"accepted": {"coins": 0, "fruits": 0, "hearts": 0}
	}`)
}

func TestEventJSONShapes(t *testing.T) {
	cases := []struct {
		name  string
		event Event
		want  string
	}{
		{"unlock_wall", Event{Type: EventUnlockWall}, `{"type":"unlock_wall"}`},
		{"respawn", Event{Type: EventRespawn}, `{"type":"respawn"}`},
		{"load_level", Event{Type: EventLoadLevel, Level: 2}, `{"type":"load_level","level":2}`},
		{"game_over", Event{Type: EventGameOver, Reason: string(ReasonNoLives)}, `{"type":"game_over","reason":"no_lives"}`},
		{"victory", Event{Type: EventVictory}, `{"type":"victory"}`},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			assertJSONEqual(t, tc.event, tc.want)
			raw, err := json.Marshal(tc.event)
			if err != nil {
				t.Fatalf("json.Marshal(event) error = %v", err)
			}
			if strings.Contains(string(raw), `"level":0`) || strings.Contains(string(raw), `"reason":""`) {
				t.Fatalf("event JSON leaks zero-valued optional fields: %s", raw)
			}
		})
	}
}

// TestCommandEventsJSON checks the event arrays actually produced by the
// commands that emit each event type.
func TestCommandEventsJSON(t *testing.T) {
	t.Run("respawn", func(t *testing.T) {
		s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true, func(r *Rules) {
			r.StartLives = 2
		})
		readySession(t, s)
		res := runOK(t, s.PlayerFell)
		assertJSONEqual(t, res.Events, `[{"type":"respawn"}]`)
	})
	t.Run("game_over no_lives", func(t *testing.T) {
		s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true, func(r *Rules) {
			r.StartLives = 1
		})
		readySession(t, s)
		res := runOK(t, s.PlayerFell)
		assertJSONEqual(t, res.Events, `[{"type":"game_over","reason":"no_lives"}]`)
	})
	t.Run("unlock_wall from pickups", func(t *testing.T) {
		levels := map[int]LevelMeta{
			1: {Number: 1, TimerSeconds: 60, CoinsTotal: 1, FruitsTotal: 1, HasWall: true, NextLevel: 0},
		}
		s := newSessionForTest(t, &testManifest{levels: levels}, true)
		readySession(t, s)
		res := pickupsOK(t, s, Pickups{Fruits: 1})
		assertJSONEqual(t, res.Events, `[{"type":"unlock_wall"}]`)
	})
	t.Run("unlock_wall from level.ready", func(t *testing.T) {
		levels := map[int]LevelMeta{
			1: {Number: 1, TimerSeconds: 60, CoinsTotal: 1, FruitsTotal: 0, HasWall: true, NextLevel: 0},
		}
		s := newSessionForTest(t, &testManifest{levels: levels}, true)
		res := readySession(t, s)
		assertJSONEqual(t, res.Events, `[{"type":"unlock_wall"}]`)
	})
	t.Run("load_level", func(t *testing.T) {
		s := newSessionForTest(t, &testManifest{levels: threeLevels()}, true)
		readySession(t, s)
		res := runOK(t, s.ExitReached)
		assertJSONEqual(t, res.Events, `[{"type":"load_level","level":2}]`)
	})
	t.Run("victory", func(t *testing.T) {
		levels := map[int]LevelMeta{
			1: {Number: 1, TimerSeconds: 60, CoinsTotal: 1, FruitsTotal: 1, HasWall: false, NextLevel: 0},
		}
		s := newSessionForTest(t, &testManifest{levels: levels}, true)
		readySession(t, s)
		res := runOK(t, s.ExitReached)
		assertJSONEqual(t, res.Events, `[{"type":"victory"}]`)
	})
}
