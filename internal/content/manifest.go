package content

import (
	"encoding/json"
	"fmt"
	"os"

	"github.com/nikolaypopov86/sonya-adventures2/internal/game"
)

// Level implements game.Manifest. It returns the metadata of one level.
func (m *Manifest) Level(number int) (game.LevelMeta, bool) {
	for i := range m.Levels {
		entry := &m.Levels[i]
		if entry.Number != number {
			continue
		}
		return game.LevelMeta{
			Number:       entry.Number,
			TimerSeconds: entry.TimerSeconds,
			CoinsTotal:   entry.CoinsTotal,
			FruitsTotal:  entry.FruitsTotal,
			HeartsTotal:  entry.HeartsTotal,
			HasWall:      entry.HasWall,
			NextLevel:    entry.NextLevel,
		}, true
	}
	return game.LevelMeta{}, false
}

// NextLevel implements game.Manifest. ok is false when the level is unknown
// or is the last level (no next level).
func (m *Manifest) NextLevel(number int) (int, bool) {
	for i := range m.Levels {
		entry := &m.Levels[i]
		if entry.Number != number {
			continue
		}
		if entry.NextLevel <= 0 {
			return 0, false
		}
		return entry.NextLevel, true
	}
	return 0, false
}

func parseManifest(data []byte) (*Manifest, error) {
	var m Manifest
	if err := json.Unmarshal(data, &m); err != nil {
		return nil, fmt.Errorf("manifest: invalid JSON: %w", err)
	}
	if m.FormatVersion != formatVersion {
		return nil, fmt.Errorf("manifest: unsupported format_version %d (expected %d)", m.FormatVersion, formatVersion)
	}
	if m.TileSize != TileSize {
		return nil, fmt.Errorf("manifest: unsupported tile_size %d (expected %d)", m.TileSize, TileSize)
	}
	if len(m.Levels) == 0 {
		return nil, fmt.Errorf("manifest: no levels")
	}
	known := make(map[int]bool, len(m.Levels))
	for i := range m.Levels {
		entry := &m.Levels[i]
		if entry.Number != i+1 {
			return nil, fmt.Errorf("manifest: levels must be sorted and contiguous from 1; entry %d has number %d", i, entry.Number)
		}
		if entry.Width <= 0 || entry.Height <= 0 {
			return nil, fmt.Errorf("manifest: level %d has invalid size %dx%d", entry.Number, entry.Width, entry.Height)
		}
		if entry.TimerSeconds <= 0 {
			return nil, fmt.Errorf("manifest: level %d has non-positive timer_seconds %v", entry.Number, entry.TimerSeconds)
		}
		if entry.CoinsTotal < 0 || entry.FruitsTotal < 0 || entry.HeartsTotal < 0 || entry.NextLevel < 0 {
			return nil, fmt.Errorf("manifest: level %d has a negative counter or next_level", entry.Number)
		}
		known[entry.Number] = true
	}
	for i := range m.Levels {
		entry := &m.Levels[i]
		if entry.NextLevel > 0 && !known[entry.NextLevel] {
			return nil, fmt.Errorf("manifest: level %d points to unknown next_level %d", entry.Number, entry.NextLevel)
		}
	}
	return &m, nil
}

// LoadManifest reads and validates a manifest.json file.
func LoadManifest(path string) (*Manifest, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("manifest: %w", err)
	}
	return parseManifest(data)
}

// parseRules converts gameplay.json into game.Rules, validating the format.
func parseRules(data []byte) (game.Rules, error) {
	var gp Gameplay
	if err := json.Unmarshal(data, &gp); err != nil {
		return game.Rules{}, fmt.Errorf("gameplay: invalid JSON: %w", err)
	}
	if gp.FormatVersion != formatVersion {
		return game.Rules{}, fmt.Errorf("gameplay: unsupported format_version %d (expected %d)", gp.FormatVersion, formatVersion)
	}
	if gp.Rules.CoinScore <= 0 || gp.Rules.FruitScore <= 0 {
		return game.Rules{}, fmt.Errorf("gameplay: score values must be positive")
	}
	if gp.Rules.StartLives <= 0 || gp.Rules.MaxLives < gp.Rules.StartLives {
		return game.Rules{}, fmt.Errorf("gameplay: invalid lives configuration %d/%d", gp.Rules.StartLives, gp.Rules.MaxLives)
	}
	if gp.Tick.Hz <= 0 || gp.Tick.MaxFrameTime <= 0 || gp.Tick.MaxSteps <= 0 {
		return game.Rules{}, fmt.Errorf("gameplay: invalid tick configuration")
	}
	return game.Rules{
		CoinScore:    gp.Rules.CoinScore,
		FruitScore:   gp.Rules.FruitScore,
		StartLives:   gp.Rules.StartLives,
		MaxLives:     gp.Rules.MaxLives,
		StartLevel:   gp.Rules.StartLevel,
		TickHz:       gp.Tick.Hz,
		MaxFrameTime: gp.Tick.MaxFrameTime,
		MaxSteps:     gp.Tick.MaxSteps,
	}, nil
}
