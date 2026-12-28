package content

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nikolaypopov86/sonya-adventures2/internal/game"
)

var _ game.Manifest = (*Manifest)(nil)

func TestEmbeddedManifest(t *testing.T) {
	m, err := EmbeddedManifest()
	if err != nil {
		t.Fatalf("EmbeddedManifest: %v", err)
	}
	if len(m.Levels) != 23 {
		t.Fatalf("levels = %d, want 23", len(m.Levels))
	}
	var iface game.Manifest = m
	meta, ok := iface.Level(1)
	if !ok {
		t.Fatal("Level(1) not found")
	}
	want := game.LevelMeta{
		Number: 1, TimerSeconds: 300, CoinsTotal: 63, FruitsTotal: 17, HeartsTotal: 1,
		HasWall: true, NextLevel: 2,
	}
	if meta != want {
		t.Fatalf("Level(1) = %+v, want %+v", meta, want)
	}
	meta13, ok := m.Level(13)
	if !ok {
		t.Fatal("Level(13) not found")
	}
	want13 := game.LevelMeta{
		Number: 13, TimerSeconds: 300, CoinsTotal: 64, FruitsTotal: 18, HeartsTotal: 2,
		HasWall: true, NextLevel: 14,
	}
	if meta13 != want13 {
		t.Fatalf("Level(13) = %+v, want %+v", meta13, want13)
	}
	coins, fruits, hearts, timer := 0, 0, 0, 0.0
	for n := 1; n <= 23; n++ {
		level, ok := iface.Level(n)
		if !ok {
			t.Fatalf("Level(%d) not found", n)
		}
		if level.Number != n {
			t.Fatalf("Level(%d).Number = %d", n, level.Number)
		}
		coins += level.CoinsTotal
		fruits += level.FruitsTotal
		hearts += level.HeartsTotal
		timer += level.TimerSeconds
		next, ok := iface.NextLevel(n)
		if n < 23 {
			if !ok || next != n+1 {
				t.Fatalf("NextLevel(%d) = (%d,%v), want (%d,true)", n, next, ok, n+1)
			}
		} else if ok || next != 0 {
			t.Fatalf("NextLevel(23) = (%d,%v), want (0,false)", next, ok)
		}
	}
	if coins != 2294 || fruits != 646 || hearts != 48 || timer != 8720 {
		t.Fatalf("totals = %d/%d/%d/%.0f", coins, fruits, hearts, timer)
	}
	for _, n := range []int{-1, 0, 24, 99} {
		if _, ok := iface.Level(n); ok {
			t.Fatalf("Level(%d) should not exist", n)
		}
		if next, ok := iface.NextLevel(n); ok || next != 0 {
			t.Fatalf("NextLevel(%d) = (%d,%v), want (0,false)", n, next, ok)
		}
	}
	// Last level metadata: NextLevel 0, HasWall matches manifest.
	last, _ := iface.Level(23)
	if last.NextLevel != 0 || last.TimerSeconds != 120 {
		t.Fatalf("Level(23) = %+v", last)
	}
	// NextLevel on an unknown level and a terminal level both return false.
	if _, ok := iface.NextLevel(23); ok {
		t.Fatal("last level should have no next level")
	}
}

func TestEmbeddedRules(t *testing.T) {
	rules, err := EmbeddedRules()
	if err != nil {
		t.Fatalf("EmbeddedRules: %v", err)
	}
	want := game.Rules{
		CoinScore: 50, FruitScore: 100, StartLives: 5, MaxLives: 7, StartLevel: 1,
		TickHz: 60, MaxFrameTime: 0.25, MaxSteps: 8,
	}
	if rules != want {
		t.Fatalf("EmbeddedRules = %+v, want %+v", rules, want)
	}
}

func twoLevels() []ManifestLevel {
	return []ManifestLevel{
		{
			Number: 1, File: "res://content/levels/map_01.json", Width: 50, Height: 40,
			TimerSeconds: 60, CoinsTotal: 1, FruitsTotal: 2, HeartsTotal: 3,
			HasWall: true, NextLevel: 2, WallCells: 4,
			SourceSHA256: "0752c58636b50dd7c2564cb521bfc210b531dfc006ebeebe70fdb25f21408900",
		},
		{
			Number: 2, File: "res://content/levels/map_02.json", Width: 40, Height: 30,
			TimerSeconds: 120, CoinsTotal: 0, FruitsTotal: 0, HeartsTotal: 0,
			HasWall: false, NextLevel: 0, WallCells: 0,
			SourceSHA256: "a88d222095e0487b5528b6d26c565905ebae920edfbbf9853b614c0bd493ae99",
		},
	}
}

func writeManifestFile(t *testing.T, levels []ManifestLevel, formatVersion, tileSize int) string {
	t.Helper()
	data, err := marshalJSON(Manifest{
		FormatVersion: formatVersion,
		Source:        ManifestSource{Commit: "cea9def", Branch: "refactor/architecture", Data: "content-src"},
		TileSize:      tileSize,
		Levels:        levels,
	})
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), "manifest.json")
	writeTestFile(t, path, data)
	return path
}

func TestLoadManifest(t *testing.T) {
	path := writeManifestFile(t, twoLevels(), 1, 16)
	m, err := LoadManifest(path)
	if err != nil {
		t.Fatalf("LoadManifest: %v", err)
	}
	if len(m.Levels) != 2 {
		t.Fatalf("levels = %d", len(m.Levels))
	}
	meta, ok := m.Level(1)
	if !ok || meta != (game.LevelMeta{Number: 1, TimerSeconds: 60, CoinsTotal: 1, FruitsTotal: 2, HeartsTotal: 3, HasWall: true, NextLevel: 2}) {
		t.Fatalf("Level(1) = %+v, %v", meta, ok)
	}
	if next, ok := m.NextLevel(1); !ok || next != 2 {
		t.Fatalf("NextLevel(1) = (%d,%v)", next, ok)
	}
	if next, ok := m.NextLevel(2); ok || next != 0 {
		t.Fatalf("NextLevel(2) = (%d,%v)", next, ok)
	}
	if _, ok := m.Level(3); ok {
		t.Fatal("Level(3) should not exist")
	}

	// A LoadManifest result is independent of the original file.
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if _, ok := m.Level(1); !ok {
		t.Fatal("manifest should stay usable after its file is removed")
	}
}

func TestLoadManifestValidationFailures(t *testing.T) {
	levels := twoLevels()
	tests := []struct {
		name    string
		levels  []ManifestLevel
		format  int
		tile    int
		wantErr string
	}{
		{"format version 2", levels, 2, 16, "unsupported format_version"},
		{"tile size 32", levels, 1, 32, "unsupported tile_size"},
		{"no levels", []ManifestLevel{}, 1, 16, "no levels"},
		{"gap in numbering", []ManifestLevel{levels[0], {Number: 3, Width: 40, Height: 30, TimerSeconds: 60, NextLevel: 0}}, 1, 16, "contiguous"},
		{"unsorted levels", []ManifestLevel{levels[1], levels[0]}, 1, 16, "contiguous"},
		{"duplicate levels", []ManifestLevel{levels[0], levels[0]}, 1, 16, "contiguous"},
		{"invalid size", []ManifestLevel{{Number: 1, Width: 0, Height: 30, TimerSeconds: 60}}, 1, 16, "invalid size"},
		{"non-positive timer", []ManifestLevel{{Number: 1, Width: 40, Height: 30, TimerSeconds: 0}}, 1, 16, "non-positive timer_seconds"},
		{"negative counter", []ManifestLevel{{Number: 1, Width: 40, Height: 30, TimerSeconds: 60, CoinsTotal: -1}}, 1, 16, "negative"},
		{"unknown next level", []ManifestLevel{{Number: 1, Width: 40, Height: 30, TimerSeconds: 60, NextLevel: 7}}, 1, 16, "unknown next_level"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			path := writeManifestFile(t, tt.levels, tt.format, tt.tile)
			_, err := LoadManifest(path)
			if err == nil {
				t.Fatalf("expected error containing %q", tt.wantErr)
			}
			if !strings.Contains(err.Error(), tt.wantErr) {
				t.Fatalf("error = %v, want substring %q", err, tt.wantErr)
			}
		})
	}
	t.Run("invalid JSON", func(t *testing.T) {
		path := filepath.Join(t.TempDir(), "manifest.json")
		writeTestFile(t, path, []byte("{not json"))
		if _, err := LoadManifest(path); err == nil || !strings.Contains(err.Error(), "invalid JSON") {
			t.Fatalf("error = %v", err)
		}
	})
	t.Run("missing file", func(t *testing.T) {
		if _, err := LoadManifest(filepath.Join(t.TempDir(), "nope.json")); err == nil {
			t.Fatal("expected error for missing file")
		}
	})
}

func TestEmbeddedManifestMatchesRealGeneratedManifest(t *testing.T) {
	root := realSourceRoot(t)
	generated, err := os.ReadFile(filepath.Join(root, "..", "internal", "content", "embedded", "manifest.json"))
	if err != nil {
		t.Skipf("embedded manifest not found: %v", err)
	}
	godotManifest, err := os.ReadFile(filepath.Join(root, "..", "godot", "content", "manifest.json"))
	if err != nil {
		t.Skipf("godot manifest not found: %v", err)
	}
	embedded, err := os.ReadFile(filepath.Join(root, "..", "internal", "content", "embedded", "gameplay.json"))
	if err != nil {
		t.Fatal(err)
	}
	godotGameplay, err := os.ReadFile(filepath.Join(root, "..", "godot", "content", "gameplay.json"))
	if err != nil {
		t.Fatal(err)
	}
	if string(generated) != string(godotManifest) {
		t.Fatal("embedded manifest.json differs from godot/content/manifest.json")
	}
	if string(embedded) != string(godotGameplay) {
		t.Fatal("embedded gameplay.json differs from godot/content/gameplay.json")
	}
	var probe map[string]any
	if err := json.Unmarshal(generated, &probe); err != nil {
		t.Fatal(err)
	}
}
