package game_test

import (
	"testing"

	"github.com/nikolaypopov86/sonya-adventures2/internal/content"
	"github.com/nikolaypopov86/sonya-adventures2/internal/game"
)

// TestCoopRealManifestAll23Levels runs the cooperative rules over the real
// embedded manifest/rules for all 23 shipped levels: level transitions by exit
// quorum, per-level totals, personal score accumulation, lives reset and the
// final victory. Position/physics are irrelevant to the rules, so every level
// is completed by submitting the real fact sequence through the real totals.
func TestCoopRealManifestAll23Levels(t *testing.T) {
	manifest, err := content.EmbeddedManifest()
	if err != nil {
		t.Fatalf("EmbeddedManifest: %v", err)
	}
	rules, err := content.EmbeddedRules()
	if err != nil {
		t.Fatalf("EmbeddedRules: %v", err)
	}
	const lastLevel = 23
	const roster = 4
	s, err := game.NewCoopSession("coop-real", manifest, rules, true, []int{1, 2, 3, 4})
	if err != nil {
		t.Fatalf("NewCoopSession: %v", err)
	}
	expectedCoinsScore := 0
	expectedFruitsScore := 0
	for level := 1; level <= lastLevel; level++ {
		meta, ok := manifest.Level(level)
		if !ok {
			t.Fatalf("manifest has no level %d", level)
		}
		v := s.View()
		if v.Status != game.StatusWaitingLevel {
			t.Fatalf("level %d: status = %q, want waiting_level", level, v.Status)
		}
		if v.Level != level {
			t.Fatalf("level %d: view.level = %d", level, v.Level)
		}
		wantNext := level + 1
		if level == lastLevel {
			wantNext = 0
		}
		if v.NextLevel != wantNext {
			t.Fatalf("level %d: next_level = %d, want %d", level, v.NextLevel, wantNext)
		}
		if v.Coins != (game.CounterView{Collected: 0, Total: meta.CoinsTotal}) || v.Fruits != (game.CounterView{Collected: 0, Total: meta.FruitsTotal}) {
			t.Fatalf("level %d: counters %+v %+v, want totals %d/%d", level, v.Coins, v.Fruits, meta.CoinsTotal, meta.FruitsTotal)
		}
		if v.Timer.RemainingMS != int64(meta.TimerSeconds*1000) {
			t.Fatalf("level %d: remaining_ms = %d, want %d", level, v.Timer.RemainingMS, int64(meta.TimerSeconds*1000))
		}
		for _, p := range v.Players {
			if p.Lives != rules.StartLives || p.Eliminated || p.AtExit || !p.Connected {
				t.Fatalf("level %d: player %+v must start with full lives and be playing", level, p)
			}
		}
		res, err := s.LevelReady()
		if err != nil {
			t.Fatalf("level %d: level.ready: %v", level, err)
		}
		if res.View.Status != game.StatusRunning {
			t.Fatalf("level %d: status after level.ready = %q", level, res.View.Status)
		}
		if meta.HasWall && meta.FruitsTotal == 0 && !res.View.WallUnlocked {
			t.Fatalf("level %d: wall must unlock on start without fruits", level)
		}

		// Player 3 loses one life, then tries to heal with every heart of the
		// level. Only hearts within max_lives - lives fit; surplus hearts are
		// not consumed.
		if _, err := s.PlayerFell(3); err != nil {
			t.Fatalf("level %d: player.fell: %v", level, err)
		}
		if res, err = s.Pickups(3, game.Pickups{Hearts: meta.HeartsTotal}); err != nil {
			t.Fatalf("level %d: hearts pickups: %v", level, err)
		}
		room := rules.MaxLives - (rules.StartLives - 1)
		wantHearts := meta.HeartsTotal
		if wantHearts > room {
			wantHearts = room
		}
		if res.Accepted == nil || res.Accepted.Hearts != wantHearts {
			t.Fatalf("level %d: accepted hearts = %+v, want %d", level, res.Accepted, wantHearts)
		}
		wantLives := rules.StartLives - 1 + wantHearts
		if got := playerLives(t, res.View, 3); got != wantLives {
			t.Fatalf("level %d: player 3 lives = %d, want %d", level, got, wantLives)
		}

		// Player 1 collects all coins, player 2 all fruits.
		res, err = s.Pickups(1, game.Pickups{Coins: meta.CoinsTotal})
		if err != nil {
			t.Fatalf("level %d: coin pickups: %v", level, err)
		}
		if res.View.Coins.Collected != meta.CoinsTotal {
			t.Fatalf("level %d: coins collected = %d, want %d", level, res.View.Coins.Collected, meta.CoinsTotal)
		}
		res, err = s.Pickups(2, game.Pickups{Fruits: meta.FruitsTotal})
		if err != nil {
			t.Fatalf("level %d: fruit pickups: %v", level, err)
		}
		if res.View.Fruits.Collected != meta.FruitsTotal {
			t.Fatalf("level %d: fruits collected = %d, want %d", level, res.View.Fruits.Collected, meta.FruitsTotal)
		}
		expectedCoinsScore += meta.CoinsTotal * rules.CoinScore
		expectedFruitsScore += meta.FruitsTotal * rules.FruitScore
		if got := playerScore(t, res.View, 1); got != expectedCoinsScore {
			t.Fatalf("level %d: player 1 score = %d, want %d", level, got, expectedCoinsScore)
		}
		if got := playerScore(t, res.View, 2); got != expectedFruitsScore {
			t.Fatalf("level %d: player 2 score = %d, want %d", level, got, expectedFruitsScore)
		}
		if got := playerScore(t, res.View, 3); got != 0 {
			t.Fatalf("level %d: player 3 score = %d, want 0", level, got)
		}
		if meta.HasWall && !res.View.WallUnlocked {
			t.Fatalf("level %d: wall must be unlocked after all fruits", level)
		}
		if !meta.HasWall && res.View.WallUnlocked {
			t.Fatalf("level %d: wall unlocked on a level without wall", level)
		}
		// No more items exist on this level.
		if _, err := s.Pickups(4, game.Pickups{Coins: 1}); err == nil {
			t.Fatalf("level %d: collected more coins than the level has", level)
		}

		// All four players reach the exit: 1..3 must not transition early.
		for _, id := range []int{1, 2, 3, 4} {
			res, err = s.ExitReached(id)
			if err != nil {
				t.Fatalf("level %d: exit.reached(%d): %v", level, id, err)
			}
			if id < roster && res.View.Status != game.StatusRunning {
				t.Fatalf("level %d: transitioned early at player %d: %+v", level, id, res.View)
			}
			// The player whose exit completes the quorum may already have
			// been reset for the next level (or stay at_exit after victory).
			if id < roster && !playerAtExit(t, res.View, id) {
				t.Fatalf("level %d: player %d not marked at_exit", level, id)
			}
		}
		if level < lastLevel {
			if res.View.Status != game.StatusWaitingLevel || res.View.Level != level+1 {
				t.Fatalf("level %d: expected waiting_level on %d, got %+v", level, level+1, res.View)
			}
			if !hasEventType(res.Events, game.EventLoadLevel) {
				t.Fatalf("level %d: expected load_level event: %+v", level, res.Events)
			}
			for _, p := range res.View.Players {
				if p.Lives != rules.StartLives || p.Eliminated || p.AtExit || !p.Connected {
					t.Fatalf("level %d: player %+v must be reset for the next level", level, p)
				}
			}
			// Scores persist into the next level.
			if got := playerScore(t, res.View, 1); got != expectedCoinsScore {
				t.Fatalf("level %d: player 1 score lost after transition: %d, want %d", level, got, expectedCoinsScore)
			}
		} else {
			if res.View.Status != game.StatusVictory {
				t.Fatalf("last level: status = %q, want victory", res.View.Status)
			}
			if !hasEventType(res.Events, game.EventVictory) {
				t.Fatalf("last level: expected victory event: %+v", res.Events)
			}
		}
	}
	// Victory is absorbing.
	if _, err := s.LevelReady(); err == nil {
		t.Fatal("level.ready after victory must be rejected")
	}
	if got := playerScore(t, s.View(), 1); got != expectedCoinsScore {
		t.Fatalf("final player 1 score = %d, want %d", got, expectedCoinsScore)
	}
	if got := playerScore(t, s.View(), 2); got != expectedFruitsScore {
		t.Fatalf("final player 2 score = %d, want %d", got, expectedFruitsScore)
	}
}

func playerScore(t *testing.T, v game.CoopView, id int) int {
	t.Helper()
	for _, p := range v.Players {
		if p.ID == id {
			return p.Score
		}
	}
	t.Fatalf("player %d missing from view", id)
	return 0
}

func playerLives(t *testing.T, v game.CoopView, id int) int {
	t.Helper()
	for _, p := range v.Players {
		if p.ID == id {
			return p.Lives
		}
	}
	t.Fatalf("player %d missing from view", id)
	return 0
}

func playerAtExit(t *testing.T, v game.CoopView, id int) bool {
	t.Helper()
	for _, p := range v.Players {
		if p.ID == id {
			return p.AtExit
		}
	}
	t.Fatalf("player %d missing from view", id)
	return false
}

func hasEventType(events []game.Event, typ string) bool {
	for _, ev := range events {
		if ev.Type == typ {
			return true
		}
	}
	return false
}
