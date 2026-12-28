package content

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"math"
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"strconv"
	"strings"
	"sync"
	"testing"
)

func realSourceRoot(t *testing.T) string {
	t.Helper()
	root, err := filepath.Abs(filepath.Join("..", "..", "content-src"))
	if err != nil {
		t.Fatal(err)
	}
	if info, err := os.Stat(root); err != nil || !info.IsDir() {
		t.Skipf("real content-src not available at %s", root)
	}
	return root
}

var (
	goldenOnce   sync.Once
	goldenOut    *Output
	goldenErr    error
	goldenSrcDir string

	mapsOnce  sync.Once
	mapsCache map[int]*TileMap
	mapsErr   error
)

func goldenOutput(t *testing.T) *Output {
	t.Helper()
	goldenSrcDir = realSourceRoot(t)
	goldenOnce.Do(func() {
		goldenOut, goldenErr = BuildOutputs(goldenSrcDir, DefaultLockSource)
	})
	if goldenErr != nil {
		t.Fatalf("BuildOutputs(real content-src): %v", goldenErr)
	}
	return goldenOut
}

func goldenMaps(t *testing.T) map[int]*TileMap {
	t.Helper()
	root := realSourceRoot(t)
	mapsOnce.Do(func() {
		mapsCache = make(map[int]*TileMap, levelCount)
		for n := 1; n <= levelCount; n++ {
			tm, err := ParseTileMap(filepath.Join(root, "maps", fmt.Sprintf("map_%d.tmx", n)), root)
			if err != nil {
				mapsErr = err
				return
			}
			mapsCache[n] = tm
		}
	})
	if mapsErr != nil {
		t.Fatalf("parse real maps: %v", mapsErr)
	}
	return mapsCache
}

func goldenLevel(t *testing.T, o *Output, number int) Level {
	t.Helper()
	data, ok := o.Levels[fmt.Sprintf("levels/map_%02d.json", number)]
	if !ok {
		t.Fatalf("missing generated level %d", number)
	}
	var lvl Level
	if err := json.Unmarshal(data, &lvl); err != nil {
		t.Fatalf("unmarshal level %d: %v", number, err)
	}
	return lvl
}

func TestManifestGoldenFacts(t *testing.T) {
	o := goldenOutput(t)
	m := o.Manifest
	if len(m.Levels) != 23 {
		t.Fatalf("levels = %d, want 23", len(m.Levels))
	}
	if m.FormatVersion != 1 || m.TileSize != 16 {
		t.Fatalf("format_version=%d tile_size=%d", m.FormatVersion, m.TileSize)
	}
	if m.Source != (ManifestSource{Commit: "cea9def", Branch: "refactor/architecture", Data: "content-src"}) {
		t.Fatalf("manifest source = %+v", m.Source)
	}
	var coins, fruits, hearts, timer float64
	for i, entry := range m.Levels {
		if entry.Number != i+1 {
			t.Fatalf("entry %d has number %d", i, entry.Number)
		}
		wantNext := i + 2
		if i == len(m.Levels)-1 {
			wantNext = 0
		}
		if entry.NextLevel != wantNext {
			t.Fatalf("level %d next_level = %d, want %d", entry.Number, entry.NextLevel, wantNext)
		}
		if entry.File != fmt.Sprintf("res://content/levels/map_%02d.json", entry.Number) {
			t.Fatalf("level %d file = %q", entry.Number, entry.File)
		}
		coins += float64(entry.CoinsTotal)
		fruits += float64(entry.FruitsTotal)
		hearts += float64(entry.HeartsTotal)
		timer += entry.TimerSeconds
		if entry.TimerSeconds <= 0 {
			t.Fatalf("level %d timer = %v", entry.Number, entry.TimerSeconds)
		}
		if len(entry.SourceSHA256) != 64 {
			t.Fatalf("level %d source_sha256 = %q", entry.Number, entry.SourceSHA256)
		}
	}
	if coins != 2294 || fruits != 646 || hearts != 48 || timer != 8720 {
		t.Fatalf("totals coins=%v fruits=%v hearts=%v timer=%v, want 2294/646/48/8720", coins, fruits, hearts, timer)
	}
	first := m.Levels[0]
	if first.Width != 50 || first.Height != 40 || first.TimerSeconds != 300 ||
		first.CoinsTotal != 63 || first.FruitsTotal != 17 || first.HeartsTotal != 1 ||
		!first.HasWall || first.WallCells != 37 || first.NextLevel != 2 {
		t.Fatalf("level 1 manifest entry = %+v", first)
	}
	last := m.Levels[len(m.Levels)-1]
	if last.Number != 23 || last.NextLevel != 0 || last.TimerSeconds != 120 {
		t.Fatalf("level 23 manifest entry = %+v", last)
	}
	// source_sha256 is the hash of the original TMX file.
	root := realSourceRoot(t)
	sum := sha256.Sum256(mustReadFile(t, filepath.Join(root, "maps", "map_1.tmx")))
	if first.SourceSHA256 != hex.EncodeToString(sum[:]) {
		t.Fatalf("source_sha256 mismatch: %s", first.SourceSHA256)
	}
	// The serialized manifest parses back with the same metadata.
	parsed, err := parseManifest(o.ManifestJSON)
	if err != nil {
		t.Fatalf("parseManifest: %v", err)
	}
	if !reflect.DeepEqual(parsed.Levels, o.Manifest.Levels) {
		t.Fatal("manifest JSON round-trip differs")
	}
}

func mustReadFile(t *testing.T, path string) []byte {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read %s: %v", path, err)
	}
	return data
}

func TestGeneratedCounts(t *testing.T) {
	o := goldenOutput(t)
	if len(o.Levels) != 23 {
		t.Fatalf("levels = %d", len(o.Levels))
	}
	if len(o.Layers) != 182 {
		t.Fatalf("layer PNGs = %d, want 182", len(o.Layers))
	}
	if len(o.Minimaps) != 23 {
		t.Fatalf("minimaps = %d", len(o.Minimaps))
	}
	// 81 source assets (48 orange frames, coins, fonts, sounds, tilesets, misc)
	// plus 5 recolored palettes x 48 frames = 240 generated PNGs.
	if len(o.Assets) != 321 {
		t.Fatalf("assets = %d, want 321", len(o.Assets))
	}
	if len(o.ManifestJSON) == 0 || len(o.GameplayJSON) == 0 {
		t.Fatal("manifest/gameplay JSON is empty")
	}
	for rel := range o.Assets {
		if strings.HasSuffix(rel, ".tsx") {
			t.Fatalf("asset %q should not be copied (.tsx)", rel)
		}
		if strings.HasPrefix(rel, "maps/") {
			t.Fatalf("asset %q should not include maps", rel)
		}
	}
}

func expectedSpawn(t *testing.T, tm *TileMap) Point {
	t.Helper()
	raw := tm.Properties["player_default_position"]
	parts := strings.Split(raw, ",")
	gx, err := strconv.Atoi(strings.TrimSpace(parts[0]))
	if err != nil {
		t.Fatal(err)
	}
	gy, err := strconv.Atoi(strings.TrimSpace(parts[1]))
	if err != nil {
		t.Fatal(err)
	}
	return Point{
		X: (float64(gx) + 0.5) * TileSize,
		Y: float64(tm.Height*TileSize) - (float64(gy)+0.5)*TileSize,
	}
}

func expectedPickups(t *testing.T, tm *TileMap, groupName string) []Pickup {
	t.Helper()
	group := tm.groupByName(groupName)
	if group == nil {
		t.Fatalf("group %s missing", groupName)
	}
	out := make([]Pickup, 0, len(group.Objects))
	for _, obj := range group.Objects {
		ts, rg, empty, err := tm.resolveGID(obj.GID)
		if err != nil || empty {
			t.Fatalf("resolveGID(%d): err=%v empty=%v", obj.GID, err, empty)
		}
		out = append(out, Pickup{
			ID:     obj.ID,
			X:      obj.X + obj.Width/2,
			Y:      obj.Y - obj.Height/2,
			Sprite: Sprite{Texture: "res://assets/" + ts.ImageRel, Region: rg.array()},
		})
	}
	return out
}

func expectedMovingPlatforms(t *testing.T, tm *TileMap) []MovingPlatform {
	t.Helper()
	group := tm.groupByName("Moving Sprites")
	out := make([]MovingPlatform, 0, len(group.Objects))
	for _, obj := range group.Objects {
		prop := func(name string) float64 {
			raw := strings.TrimSpace(obj.Properties[name])
			if raw == "" {
				return 0
			}
			v, err := strconv.ParseFloat(raw, 64)
			if err != nil {
				t.Fatalf("object %d property %s: %v", obj.ID, name, err)
			}
			return v
		}
		changeX, changeY := prop("change_x"), prop("change_y")
		ts, rg, empty, err := tm.resolveGID(obj.GID)
		if err != nil || empty {
			t.Fatalf("resolveGID(%d): err=%v empty=%v", obj.GID, err, empty)
		}
		hitbox, err := tileHitBox(tm, obj.GID, map[string]*image.NRGBA{})
		if err != nil || len(hitbox) < 3 {
			t.Fatalf("tileHitBox(%d): err=%v points=%v", obj.GID, err, hitbox)
		}
		vx, vy := changeX*20, -changeY*20
		bounds := Bounds{}
		if v := prop("boundary_left"); v != 0 {
			bounds.Left = &v
		}
		if v := prop("boundary_right"); v != 0 {
			bounds.Right = &v
		}
		if v := prop("boundary_top"); v != 0 {
			v = float64(tm.Height*TileSize) - v
			bounds.Top = &v
		}
		if v := prop("boundary_bottom"); v != 0 {
			v = float64(tm.Height*TileSize) - v
			bounds.Bottom = &v
		}
		out = append(out, MovingPlatform{
			ID:     obj.ID,
			X:      obj.X + obj.Width/2,
			Y:      obj.Y - obj.Height/2,
			W:      obj.Width,
			H:      obj.Height,
			VX:     vx,
			VY:     vy,
			Static: vx == 0 && vy == 0,
			Bounds: bounds,
			Sprite: Sprite{Texture: "res://assets/" + ts.ImageRel, Region: rg.array()},
			Hitbox: hitbox,
		})
	}
	return out
}

func expectedDynamicItems(t *testing.T, tm *TileMap) []DynamicItem {
	t.Helper()
	layer := tm.layerByName("Dynamic Items")
	if layer == nil {
		t.Fatal("Dynamic Items layer missing")
	}
	out := make([]DynamicItem, 0)
	for row := 0; row < tm.Height; row++ {
		for col := 0; col < tm.Width; col++ {
			gid := layer.GIDs[row*tm.Width+col]
			if gid&gidMask == 0 {
				continue
			}
			ts, rg, empty, err := tm.resolveGID(gid)
			if err != nil || empty {
				t.Fatalf("resolveGID(%d): err=%v empty=%v", gid, err, empty)
			}
			hitbox, err := tileHitBox(tm, gid, map[string]*image.NRGBA{})
			if err != nil || len(hitbox) < 3 {
				t.Fatalf("tileHitBox(%d): err=%v points=%v", gid, err, hitbox)
			}
			out = append(out, DynamicItem{
				ID:     row*tm.Width + col,
				X:      float64(col)*TileSize + TileSize/2,
				Y:      float64(row)*TileSize + TileSize/2,
				W:      TileSize,
				H:      TileSize,
				Sprite: Sprite{Texture: "res://assets/" + ts.ImageRel, Region: rg.array()},
				Hitbox: hitbox,
			})
		}
	}
	return out
}

func classCodeFromName(t *testing.T, name string) byte {
	t.Helper()
	switch name {
	case "solid":
		return classSolid
	case "sand":
		return classSand
	case "ice":
		return classIce
	case "edge":
		return classEdge
	case "lvl_wall":
		return classLvlWall
	default:
		t.Fatalf("unknown collision class %q", name)
		return 0
	}
}

// TestRealSourceConversionGolden re-derives every object, layer and collision
// cell of every level directly from the TMX source and compares with the
// generated JSON.
func TestRealSourceConversionGolden(t *testing.T) {
	o := goldenOutput(t)
	maps := goldenMaps(t)
	totalMoving, totalMovingNonzero, totalDynamic := 0, 0, 0
	iceMaps, sandMaps := []int{}, []int{}
	iceClassMaps, sandClassMaps := []int{}, []int{}
	for n := 1; n <= levelCount; n++ {
		tm := maps[n]
		lvl := goldenLevel(t, o, n)
		if lvl.FormatVersion != 1 || lvl.Number != n || lvl.TileSize != 16 {
			t.Fatalf("map %d basic fields: %+v", n, lvl)
		}
		if lvl.Width != tm.Width || lvl.Height != tm.Height || lvl.WidthPx != tm.Width*16 || lvl.HeightPx != tm.Height*16 {
			t.Fatalf("map %d dimensions: %dx%d (%dpx)", n, lvl.Width, lvl.Height, lvl.WidthPx)
		}
		if lvl.EndX != float64(tm.Width*16) {
			t.Fatalf("map %d end_x = %v", n, lvl.EndX)
		}
		wantFall := float64(tm.Height*16) - 16.0/3.0
		if math.Abs(lvl.FallY-wantFall) > 1e-9 {
			t.Fatalf("map %d fall_y = %v, want %v", n, lvl.FallY, wantFall)
		}
		if lvl.MinimapTexture != fmt.Sprintf("res://content/minimap/map_%02d.png", n) {
			t.Fatalf("map %d minimap_texture = %q", n, lvl.MinimapTexture)
		}
		if lvl.Spawn != expectedSpawn(t, tm) {
			t.Fatalf("map %d spawn = %+v, want %+v", n, lvl.Spawn, expectedSpawn(t, tm))
		}
		// Pickups: every object in XML order with tile-object center conversion.
		wantPickups := PickupSet{
			Coins:  expectedPickups(t, tm, "Coins"),
			Fruits: expectedPickups(t, tm, "Fruits"),
			Hearts: expectedPickups(t, tm, "Hearts"),
		}
		if !reflect.DeepEqual(lvl.Pickups, wantPickups) {
			t.Fatalf("map %d pickups differ from source-derived expectation", n)
		}
		if got, want := len(lvl.Pickups.Coins), o.Manifest.Levels[n-1].CoinsTotal; got != want {
			t.Fatalf("map %d coins = %d, manifest %d", n, got, want)
		}
		if got, want := len(lvl.Pickups.Fruits), o.Manifest.Levels[n-1].FruitsTotal; got != want {
			t.Fatalf("map %d fruits = %d, manifest %d", n, got, want)
		}
		if got, want := len(lvl.Pickups.Hearts), o.Manifest.Levels[n-1].HeartsTotal; got != want {
			t.Fatalf("map %d hearts = %d, manifest %d", n, got, want)
		}
		wantMoving := expectedMovingPlatforms(t, tm)
		if !reflect.DeepEqual(lvl.MovingPlatforms, wantMoving) {
			t.Fatalf("map %d moving platforms differ from source-derived expectation:\n got %+v\nwant %+v", n, lvl.MovingPlatforms, wantMoving)
		}
		for _, p := range lvl.MovingPlatforms {
			totalMoving++
			if p.VX != 0 || p.VY != 0 {
				totalMovingNonzero++
			}
			if p.Static != (p.VX == 0 && p.VY == 0) {
				t.Fatalf("map %d platform %d static flag wrong", n, p.ID)
			}
		}
		wantDynamic := expectedDynamicItems(t, tm)
		if !reflect.DeepEqual(lvl.DynamicItems, wantDynamic) {
			t.Fatalf("map %d dynamic items differ from source-derived expectation", n)
		}
		totalDynamic += len(lvl.DynamicItems)
		// Text color.
		wantColor, err := parseColor(tm.Properties["text_color"])
		if err != nil {
			t.Fatal(err)
		}
		if lvl.TextColor != wantColor {
			t.Fatalf("map %d text_color = %v, want %v", n, lvl.TextColor, wantColor)
		}
		// has_wall / wall_cells are derived from Lvl Wall.
		wallLayer := tm.layerByName("Lvl Wall")
		wallCells := 0
		for _, gid := range wallLayer.GIDs {
			if gid&gidMask != 0 {
				wallCells++
			}
		}
		if lvl.HasWall != (wallCells > 0) || o.Manifest.Levels[n-1].WallCells != wallCells {
			t.Fatalf("map %d has_wall=%v wall_cells manifest=%d want %d", n, lvl.HasWall, o.Manifest.Levels[n-1].WallCells, wallCells)
		}
		if o.Manifest.Levels[n-1].HasWall != lvl.HasWall {
			t.Fatalf("map %d manifest/manifest has_wall mismatch", n)
		}
		// Render layers: all <layer> except Dynamic Items, in XML order.
		wantLayers := make([]RenderLayer, 0, len(tm.Layers)-1)
		for i := range tm.Layers {
			layer := &tm.Layers[i]
			if layer.Name == "Dynamic Items" {
				continue
			}
			fileName := fmt.Sprintf("%02d_%s.png", layer.Index+1, stripWhitespace(layer.Name))
			wantLayers = append(wantLayers, RenderLayer{
				Name:    layer.Name,
				Order:   len(wantLayers),
				Texture: fmt.Sprintf("res://content/layers/map_%02d/%s", n, fileName),
				Opacity: layer.Opacity,
				Tint:    layer.Tint,
			})
		}
		if !reflect.DeepEqual(lvl.RenderLayers, wantLayers) {
			t.Fatalf("map %d render layers differ from source-derived expectation", n)
		}
		for _, rl := range lvl.RenderLayers {
			if rl.Name == "Dynamic Items" {
				t.Fatalf("map %d render layers must not include Dynamic Items", n)
			}
			key := fmt.Sprintf("layers/map_%02d/%s", n, filepath.Base(rl.Texture))
			data, ok := o.Layers[key]
			if !ok {
				t.Fatalf("map %d missing layer PNG %s", n, key)
			}
			cfg, err := png.DecodeConfig(strings.NewReader(string(data)))
			if err != nil {
				t.Fatalf("map %d layer PNG %s: %v", n, key, err)
			}
			if cfg.Width != lvl.WidthPx || cfg.Height != lvl.HeightPx {
				t.Fatalf("map %d layer PNG %s is %dx%d, want %dx%d", n, key, cfg.Width, cfg.Height, lvl.WidthPx, lvl.HeightPx)
			}
			if !strings.HasPrefix(rl.Texture, "res://content/layers/") {
				t.Fatalf("map %d layer texture %q", n, rl.Texture)
			}
		}
		// Minimap PNG dimensions: 4 px per tile.
		miniKey := fmt.Sprintf("minimap/map_%02d.png", n)
		miniData, ok := o.Minimaps[miniKey]
		if !ok {
			t.Fatalf("map %d missing minimap", n)
		}
		cfg, err := png.DecodeConfig(strings.NewReader(string(miniData)))
		if err != nil {
			t.Fatalf("map %d minimap: %v", n, err)
		}
		if cfg.Width != tm.Width*4 || cfg.Height != tm.Height*4 {
			t.Fatalf("map %d minimap is %dx%d, want %dx%d", n, cfg.Width, cfg.Height, tm.Width*4, tm.Height*4)
		}

		// Source layer facts: Ice / Sand presence and overlaps. A layer counts
		// as present for these facts only when it has at least one non-empty cell
		// (map 2 has an all-empty Sand layer in addition to its Ice layer).
		nonEmptyLayer := func(name string) bool {
			layer := tm.layerByName(name)
			if layer == nil {
				return false
			}
			for _, gid := range layer.GIDs {
				if gid&gidMask != 0 {
					return true
				}
			}
			return false
		}
		if nonEmptyLayer("Ice") {
			iceMaps = append(iceMaps, n)
		}
		if nonEmptyLayer("Sand") {
			sandMaps = append(sandMaps, n)
		}
		// Collision: one visible-pixel polygon per effective cell (priority
		// solid < sand < ice < edge < lvl_wall), no full-cell rectangles.
		width, height := tm.Width, tm.Height
		layerGIDs := func(name string) []uint32 {
			if l := tm.layerByName(name); l != nil {
				return l.GIDs
			}
			return make([]uint32, width*height)
		}
		cells := buildCollisionCells(width, height, []collisionLayer{
			{classSolid, layerGIDs("Platforms")},
			{classSand, layerGIDs("Sand")},
			{classIce, layerGIDs("Ice")},
			{classEdge, layerGIDs("Edge")},
			{classLvlWall, layerGIDs("Lvl Wall")},
		})
		hitCache := map[string]*image.NRGBA{}
		wantShapes := make([]CollisionShape, 0)
		for row := 0; row < height; row++ {
			for col := 0; col < width; col++ {
				cell := cells[row*width+col]
				if cell.class == classNone {
					continue
				}
				pts, err := tileHitBox(tm, cell.gid, hitCache)
				if err != nil {
					t.Fatalf("map %d cell (%d,%d) hit box: %v", n, col, row, err)
				}
				if len(pts) < 3 {
					continue // transparent tile: no collider
				}
				name, material, _ := classAttributes(cell.class)
				cx := (float64(col) + 0.5) * TileSize
				cy := (float64(row) + 0.5) * TileSize
				abs := make([][2]float64, len(pts))
				minX, minY, maxX, maxY := math.Inf(1), math.Inf(1), math.Inf(-1), math.Inf(-1)
				for i, p := range pts {
					x, y := cx+p[0], cy+p[1]
					abs[i] = [2]float64{x, y}
					minX, maxX = math.Min(minX, x), math.Max(maxX, x)
					minY, maxY = math.Min(minY, y), math.Max(maxY, y)
				}
				wantShapes = append(wantShapes, CollisionShape{
					Class: name, Material: material,
					X: minX, Y: minY, W: maxX - minX, H: maxY - minY, Points: abs,
				})
			}
		}
		if !reflect.DeepEqual(lvl.Collision, wantShapes) {
			t.Fatalf("map %d collision shapes differ from the visible-tile polygons (got %d shapes, want %d)",
				n, len(lvl.Collision), len(wantShapes))
		}
		for _, sh := range lvl.Collision {
			if len(sh.Points) < 3 || sh.W <= 0 || sh.H <= 0 {
				t.Fatalf("map %d collision shape has no valid polygon: %+v", n, sh)
			}
			// A tile polygon lies inside its own 16x16 cell (edge coordinates may
			// touch the right/bottom cell border, hence the inclusive bound).
			cellCol := int(math.Floor(sh.X / TileSize))
			cellRow := int(math.Floor(sh.Y / TileSize))
			for _, p := range sh.Points {
				if p[0] < sh.X-1e-9 || p[0] > sh.X+sh.W+1e-9 || p[1] < sh.Y-1e-9 || p[1] > sh.Y+sh.H+1e-9 {
					t.Fatalf("map %d point %v outside its AABB %+v", n, p, sh)
				}
				if p[0] < 0 || p[0] > float64(lvl.WidthPx) || p[1] < 0 || p[1] > float64(lvl.HeightPx) {
					t.Fatalf("map %d point %v outside the level", n, p)
				}
				minX, maxX := float64(cellCol)*TileSize, float64(cellCol+1)*TileSize
				minY, maxY := float64(cellRow)*TileSize, float64(cellRow+1)*TileSize
				if p[0] < minX-1e-9 || p[0] > maxX+1e-9 || p[1] < minY-1e-9 || p[1] > maxY+1e-9 {
					t.Fatalf("map %d polygon spans more than one tile cell: %+v", n, sh)
				}
			}
			wantMaterial := map[string]string{"ice": "ice", "sand": "sand"}[sh.Class]
			if wantMaterial == "" {
				wantMaterial = "normal"
			}
			if sh.Material != wantMaterial {
				t.Fatalf("map %d shape %+v material = %q, want %q", n, sh, sh.Material, wantMaterial)
			}
		}
		hasIce, hasSand := false, false
		for _, sh := range lvl.Collision {
			if sh.Class == "ice" {
				hasIce = true
			}
			if sh.Class == "sand" {
				hasSand = true
			}
		}
		if hasIce {
			iceClassMaps = append(iceClassMaps, n)
		}
		if hasSand {
			sandClassMaps = append(sandClassMaps, n)
		}
	}
	if totalMoving != 37 || totalMovingNonzero != 14 {
		t.Fatalf("moving platforms total=%d nonzero=%d, want 37/14", totalMoving, totalMovingNonzero)
	}
	if totalDynamic != 280 {
		t.Fatalf("dynamic cells = %d, want 280", totalDynamic)
	}
	if !reflect.DeepEqual(iceMaps, []int{2, 9, 16}) {
		t.Fatalf("Ice maps = %v, want [2 9 16]", iceMaps)
	}
	if !reflect.DeepEqual(sandMaps, []int{6, 15, 17}) {
		t.Fatalf("Sand maps = %v, want [6 15 17]", sandMaps)
	}
	if !reflect.DeepEqual(iceClassMaps, []int{2, 9, 16}) || !reflect.DeepEqual(sandClassMaps, []int{6, 15, 17}) {
		t.Fatalf("collision material maps ice=%v sand=%v", iceClassMaps, sandClassMaps)
	}
}

func TestCollisionOverlapCounts(t *testing.T) {
	maps := goldenMaps(t)
	countOverlap := func(n int, layerName string) int {
		tm := maps[n]
		platforms := tm.layerByName("Platforms")
		other := tm.layerByName(layerName)
		if platforms == nil || other == nil {
			return 0
		}
		count := 0
		for i := range platforms.GIDs {
			if platforms.GIDs[i]&gidMask != 0 && other.GIDs[i]&gidMask != 0 {
				count++
			}
		}
		return count
	}
	if got := countOverlap(2, "Ice"); got != 5 {
		t.Fatalf("map 2 Ice∩Platforms = %d, want 5", got)
	}
	if got := countOverlap(6, "Sand"); got != 6 {
		t.Fatalf("map 6 Sand∩Platforms = %d, want 6", got)
	}
	if got := countOverlap(15, "Sand"); got != 1 {
		t.Fatalf("map 15 Sand∩Platforms = %d, want 1", got)
	}
	if got := countOverlap(1, "Ice"); got != 0 {
		t.Fatalf("map 1 should have no Ice layer, got %d", got)
	}
}

func TestSpawnBoundsConversionGolden(t *testing.T) {
	o := goldenOutput(t)
	wantSpawns := map[int]Point{
		1:  {X: 24, Y: 584},
		7:  {X: 24, Y: 872},
		13: {X: 24, Y: 568},
		23: {X: 24, Y: 408},
	}
	for n, want := range wantSpawns {
		lvl := goldenLevel(t, o, n)
		if lvl.Spawn != want {
			t.Fatalf("map %d spawn = %+v, want %+v", n, lvl.Spawn, want)
		}
	}
	lvl1 := goldenLevel(t, o, 1)
	if lvl1.EndX != 800 || math.Abs(lvl1.FallY-634.6666666666666) > 1e-12 {
		t.Fatalf("map 1 end_x=%v fall_y=%v", lvl1.EndX, lvl1.FallY)
	}
	if lvl1.TextColor != [4]int{0, 0, 0, 255} {
		t.Fatalf("map 1 text_color = %v", lvl1.TextColor)
	}
	lvl5 := goldenLevel(t, o, 5)
	if lvl5.TextColor != [4]int{255, 255, 255, 255} {
		t.Fatalf("map 5 text_color = %v", lvl5.TextColor)
	}
}

func TestMap2MovingPlatformGolden(t *testing.T) {
	o := goldenOutput(t)
	lvl := goldenLevel(t, o, 2)
	if len(lvl.MovingPlatforms) != 1 {
		t.Fatalf("map 2 moving platforms = %d, want 1", len(lvl.MovingPlatforms))
	}
	p := lvl.MovingPlatforms[0]
	if p.ID != 2 || p.X != 232 || p.Y != 376 || p.W != 16 || p.H != 16 {
		t.Fatalf("map 2 platform geometry = %+v", p)
	}
	if p.VX != 0 || p.VY != -40 || p.Static {
		t.Fatalf("map 2 platform velocity = %+v", p)
	}
	if p.Bounds.Left != nil || p.Bounds.Right != nil {
		t.Fatalf("map 2 platform x bounds = %+v", p.Bounds)
	}
	if p.Bounds.Top == nil || *p.Bounds.Top != 368 {
		t.Fatalf("map 2 platform top = %+v, want 368", p.Bounds.Top)
	}
	if p.Bounds.Bottom == nil || *p.Bounds.Bottom != 456 {
		t.Fatalf("map 2 platform bottom = %+v, want 456", p.Bounds.Bottom)
	}
	if p.Sprite.Texture != "res://assets/tilesets/platforms.png" {
		t.Fatalf("map 2 platform texture = %q", p.Sprite.Texture)
	}
	// gid 261 with platforms.tsx firstgid 257 -> local tile 4 -> col 0, row 1.
	if p.Sprite.Region != [4]int{0, 16, 16, 16} {
		t.Fatalf("map 2 platform region = %v", p.Sprite.Region)
	}
}

func TestMap13MovingObjects(t *testing.T) {
	o := goldenOutput(t)
	lvl := goldenLevel(t, o, 13)
	if len(lvl.MovingPlatforms) != 10 {
		t.Fatalf("map 13 moving platforms = %d, want 10", len(lvl.MovingPlatforms))
	}
	nonzero := 0
	for _, p := range lvl.MovingPlatforms {
		if p.VX != 0 || p.VY != 0 {
			nonzero++
		}
	}
	if nonzero != 9 {
		t.Fatalf("map 13 nonzero moving platforms = %d, want 9", nonzero)
	}
	// Object 24 has zero velocity but non-zero boundaries: still static, bounds kept.
	for _, p := range lvl.MovingPlatforms {
		if p.ID == 24 {
			if !p.Static || p.VX != 0 || p.VY != 0 {
				t.Fatalf("map 13 platform 24 = %+v", p)
			}
			if p.Bounds.Top == nil || *p.Bounds.Top != 640-496 || p.Bounds.Bottom == nil || *p.Bounds.Bottom != 640-408 {
				t.Fatalf("map 13 platform 24 bounds = %+v", p.Bounds)
			}
		}
	}
}

func TestMap23EmbeddedTilesets(t *testing.T) {
	maps := goldenMaps(t)
	tm := maps[23]
	if len(tm.Tilesets) != 8 {
		t.Fatalf("map 23 tilesets = %d, want 8", len(tm.Tilesets))
	}
	wantFirstGID := []int{1, 257, 273, 289, 305, 306, 322, 578}
	wantExternal := []bool{false, false, false, true, true, true, true, true}
	wantName := []string{"world_tileset", "platforms", "fruit", "platforms", "coin", "fruit", "world_tileset", "hearts"}
	for i, ts := range tm.Tilesets {
		if ts.FirstGID != wantFirstGID[i] || ts.External != wantExternal[i] || ts.Name != wantName[i] {
			t.Fatalf("map 23 tileset[%d] = {firstgid:%d external:%v name:%s}", i, ts.FirstGID, ts.External, ts.Name)
		}
	}
	embedded := 0
	for _, ts := range tm.Tilesets {
		if !ts.External {
			embedded++
		}
	}
	if embedded != 3 {
		t.Fatalf("map 23 embedded tilesets = %d, want 3", embedded)
	}
	// Embedded firstgids are actually exercised by objects: 20 fruits use
	// the embedded fruit tileset (273..288), and both moving sprites use the
	// embedded platforms tileset (257..272).
	fruitsGroup := tm.groupByName("Fruits")
	embeddedFruit := 0
	for _, obj := range fruitsGroup.Objects {
		local := (obj.GID & gidMask) - 273
		if local >= 0 && local < 16 {
			embeddedFruit++
		}
	}
	if embeddedFruit != 21 {
		t.Fatalf("map 23 fruits using embedded tileset = %d, want 21", embeddedFruit)
	}
	for _, obj := range tm.groupByName("Moving Sprites").Objects {
		local := (obj.GID & gidMask) - 257
		if local < 0 || local >= 16 {
			t.Fatalf("map 23 moving sprite gid %d does not resolve to embedded platforms firstgid 257", obj.GID)
		}
	}
	o := goldenOutput(t)
	lvl := goldenLevel(t, o, 23)
	if len(lvl.MovingPlatforms) != 2 {
		t.Fatalf("map 23 moving platforms = %d, want 2", len(lvl.MovingPlatforms))
	}
	p := lvl.MovingPlatforms[0]
	if p.ID != 1 || p.X != 248.02 || p.Y != 440.026 || p.VX != 40 || p.VY != 0 || p.Static {
		t.Fatalf("map 23 platform 1 = %+v", p)
	}
	if p.Bounds.Left == nil || *p.Bounds.Left != 240 || p.Bounds.Right == nil || *p.Bounds.Right != 320 || p.Bounds.Top != nil || p.Bounds.Bottom != nil {
		t.Fatalf("map 23 platform 1 bounds = %+v", p.Bounds)
	}
}

func TestPickupRegionExamples(t *testing.T) {
	o := goldenOutput(t)
	lvl := goldenLevel(t, o, 1)
	var coin, fruit, heart *Pickup
	for i := range lvl.Pickups.Coins {
		if lvl.Pickups.Coins[i].ID == 17 {
			coin = &lvl.Pickups.Coins[i]
		}
	}
	for i := range lvl.Pickups.Fruits {
		if lvl.Pickups.Fruits[i].ID == 1 {
			fruit = &lvl.Pickups.Fruits[i]
		}
	}
	for i := range lvl.Pickups.Hearts {
		if lvl.Pickups.Hearts[i].ID == 89 {
			heart = &lvl.Pickups.Hearts[i]
		}
	}
	if coin == nil || fruit == nil || heart == nil {
		t.Fatalf("expected pickup ids missing: coin=%v fruit=%v heart=%v", coin, fruit, heart)
	}
	if coin.X != 312 || coin.Y != 120 || coin.Sprite.Texture != "res://assets/tilesets/coins/coin_0.png" || coin.Sprite.Region != [4]int{0, 0, 16, 16} {
		t.Fatalf("coin 17 = %+v", *coin)
	}
	if fruit.X != 345 || fruit.Y != 599 || fruit.Sprite.Texture != "res://assets/tilesets/fruit.png" || fruit.Sprite.Region != [4]int{0, 48, 16, 16} {
		t.Fatalf("fruit 1 = %+v", *fruit)
	}
	if heart.X != 391.5 || heart.Y != 119 || heart.Sprite.Texture != "res://assets/tilesets/heart_16x16.png" || heart.Sprite.Region != [4]int{0, 0, 16, 16} {
		t.Fatalf("heart 89 = %+v", *heart)
	}
	// Some heart objects are 12x12 in Tiled; their centers use the object's
	// width/height (x+w/2, y-h/2), not the tile size. Map 2 heart 40 is the
	// first of the six such objects in the snapshot.
	maps := goldenMaps(t)
	found := 0
	for n := 1; n <= levelCount; n++ {
		hearts := maps[n].groupByName("Hearts")
		if hearts == nil {
			continue
		}
		for _, obj := range hearts.Objects {
			if obj.Width != 12 || obj.Height != 12 {
				continue
			}
			lvl := goldenLevel(t, o, n)
			var got *Pickup
			for i := range lvl.Pickups.Hearts {
				if lvl.Pickups.Hearts[i].ID == obj.ID {
					got = &lvl.Pickups.Hearts[i]
				}
			}
			if got == nil {
				t.Fatalf("map %d missing 12x12 heart %d", n, obj.ID)
			}
			if got.X != obj.X+6 || got.Y != obj.Y-6 {
				t.Fatalf("map %d heart %d center = (%v,%v), want (%v,%v)", n, obj.ID, got.X, got.Y, obj.X+6, obj.Y-6)
			}
			found++
		}
	}
	if found != 6 {
		t.Fatalf("12x12 hearts found = %d, want 6", found)
	}
	lvl2 := goldenLevel(t, o, 2)
	var heart40 *Pickup
	for i := range lvl2.Pickups.Hearts {
		if lvl2.Pickups.Hearts[i].ID == 40 {
			heart40 = &lvl2.Pickups.Hearts[i]
		}
	}
	if heart40 == nil || heart40.X != 290.25+6 || heart40.Y != 62.125-6 {
		t.Fatalf("map 2 heart 40 = %+v", heart40)
	}
}

func TestBakedLayerPixelsRealMap(t *testing.T) {
	o := goldenOutput(t)
	tm := goldenMaps(t)[1]
	background := tm.layerByName("Background")
	if background == nil {
		t.Fatal("map 1 Background missing")
	}
	data := o.Layers["layers/map_01/01_Background.png"]
	if len(data) == 0 {
		t.Fatal("map 1 Background PNG missing")
	}
	layerImg, err := png.Decode(strings.NewReader(string(data)))
	if err != nil {
		t.Fatal(err)
	}
	cache := map[string]*image.NRGBA{}
	checked := 0
	for row := 0; row < tm.Height && checked < 5; row++ {
		for col := 0; col < tm.Width && checked < 5; col++ {
			gid := background.GIDs[row*tm.Width+col]
			if gid == 0 {
				continue
			}
			ts, rg, empty, err := tm.resolveGID(gid)
			if err != nil || empty {
				t.Fatalf("resolveGID(%d): %v", gid, err)
			}
			src, err := loadNRGBA(ts.ImagePath, cache)
			if err != nil {
				t.Fatal(err)
			}
			for _, sample := range [][2]int{{0, 0}, {5, 7}, {15, 15}} {
				dx, dy := sample[0], sample[1]
				sx, sy := dx, dy
				if gid&gidFlipDiagonal != 0 {
					sx, sy = sy, sx
				}
				if gid&gidFlipHorizontal != 0 {
					sx = rg.W - 1 - sx
				}
				if gid&gidFlipVertical != 0 {
					sy = rg.H - 1 - sy
				}
				want := src.NRGBAAt(rg.X+sx, rg.Y+sy)
				got := color.NRGBAModel.Convert(layerImg.At(col*16+dx, row*16+dy)).(color.NRGBA)
				if got != want {
					t.Fatalf("map 1 Background cell (%d,%d) pixel (%d,%d) = %v, want %v", col, row, dx, dy, got, want)
				}
			}
			checked++
		}
	}
	// An empty cell remains fully transparent. Map 1's Background is fully
	// covered, so use its Foreground layer (73 of 2000 cells non-empty).
	foreground := tm.layerByName("Foreground")
	if foreground == nil {
		t.Fatal("map 1 Foreground missing")
	}
	fgKey := fmt.Sprintf("layers/map_01/%02d_%s.png", foreground.Index+1, stripWhitespace(foreground.Name))
	fgImg, err := png.Decode(strings.NewReader(string(o.Layers[fgKey])))
	if err != nil {
		t.Fatal(err)
	}
	emptyFound := false
	for row := 0; row < tm.Height && !emptyFound; row++ {
		for col := 0; col < tm.Width; col++ {
			if foreground.GIDs[row*tm.Width+col] == 0 {
				got := color.NRGBAModel.Convert(fgImg.At(col*16+8, row*16+8)).(color.NRGBA)
				if got.A != 0 {
					t.Fatalf("empty Foreground cell (%d,%d) is not transparent: %v", col, row, got)
				}
				emptyFound = true
				break
			}
		}
	}
	if checked == 0 || !emptyFound {
		t.Fatalf("pixel check insufficient: checked=%d emptyFound=%v", checked, emptyFound)
	}
}

func TestMinimapOpaqueAndSized(t *testing.T) {
	o := goldenOutput(t)
	for n := 1; n <= levelCount; n++ {
		data := o.Minimaps[fmt.Sprintf("minimap/map_%02d.png", n)]
		img, err := png.Decode(strings.NewReader(string(data)))
		if err != nil {
			t.Fatalf("minimap %d: %v", n, err)
		}
		b := img.Bounds()
		if b.Dx()%4 != 0 || b.Dy()%4 != 0 {
			t.Fatalf("minimap %d size %dx%d not a multiple of 4", n, b.Dx(), b.Dy())
		}
		for _, pt := range [][2]int{{0, 0}, {b.Dx() - 1, b.Dy() - 1}, {b.Dx() / 2, b.Dy() / 2}} {
			_, _, _, a := img.At(pt[0], pt[1]).RGBA()
			if a != 0xffff {
				t.Fatalf("minimap %d pixel %v alpha = %d, want opaque", n, pt, a)
			}
		}
	}
}

func TestGameplayJSONGolden(t *testing.T) {
	o := goldenOutput(t)
	want, err := os.ReadFile(filepath.Join("testdata", "gameplay.golden.json"))
	if err != nil {
		t.Fatalf("read gameplay golden: %v", err)
	}
	if string(o.GameplayJSON) != string(want) {
		t.Fatalf("gameplay.json does not match testdata/gameplay.golden.json\n--- got ---\n%s", o.GameplayJSON)
	}
	// Spot-check the fixed documented values.
	var gp Gameplay
	if err := json.Unmarshal(o.GameplayJSON, &gp); err != nil {
		t.Fatal(err)
	}
	if gp.Rules.CoinScore != 50 || gp.Rules.FruitScore != 100 || gp.Rules.StartLives != 5 ||
		gp.Rules.MaxLives != 7 || gp.Rules.StartLevel != 1 || gp.Rules.DefaultTimerEnabled {
		t.Fatalf("rules = %+v", gp.Rules)
	}
	if gp.Tick.Hz != 60 || gp.Tick.MaxFrameTime != 0.25 || gp.Tick.MaxSteps != 8 {
		t.Fatalf("tick = %+v", gp.Tick)
	}
	if gp.Viewport.Width != 1440 || gp.Viewport.Height != 960 || gp.Viewport.CameraZoom != 3.0 {
		t.Fatalf("viewport = %+v", gp.Viewport)
	}
	if gp.TileSize != 16 || gp.FallMargin != 5.333333333333333 {
		t.Fatalf("tile_size=%d fall_margin=%v", gp.TileSize, gp.FallMargin)
	}
	ph := gp.Physics
	if ph.Gravity != 500 || ph.MaxHorizontalSpeed != 71.93333333333334 || ph.MaxVerticalSpeed != 150 ||
		ph.MoveAccelGround != 1250 || ph.MoveAccelAir != 150 || ph.JumpImpulseStrong != 900 ||
		ph.JumpImpulseShort != 128.57142857142858 || ph.FrictionWall != 0.7 || ph.FrictionIce != 0.07 ||
		ph.FrictionSand != 0.17 || ph.FrictionItem != 0.6 || ph.PushImpulse != 30 {
		t.Fatalf("physics = %+v", ph)
	}
	if gp.Player.SpritePrefix != "res://assets/tilesets/cat/cat" || gp.Player.WalkFrames != 32 || gp.Player.IdleFrames != 16 ||
		gp.Player.IdleFrameSeconds != 0.8333333333333334 || gp.Player.WalkDistance != 7 ||
		gp.Player.DeadZone != 0.1 || gp.Player.VisualScale != 0.8666666666666667 || gp.Player.BodySize != 13.866666666666667 {
		t.Fatalf("player = %+v", gp.Player)
	}
	if gp.Coins.Frames != 12 || gp.Coins.FrameSeconds != 0.3333333333333333 ||
		gp.Coins.TexturePattern != "res://assets/tilesets/coins/coin_%d.png" {
		t.Fatalf("coins = %+v", gp.Coins)
	}
	if gp.UI.Title != "Приключения кошки Сони" || gp.UI.MenuFontSize != 20 ||
		gp.UI.FontHUD != "res://assets/fonts/PixelOperator8.ttf" || gp.UI.FontMenu != "res://assets/fonts/Roboto/Roboto-Bold.ttf" ||
		gp.UI.Minimap.WidthPart != 0.3 || !gp.UI.Minimap.PosRight || !gp.UI.Minimap.PosTop ||
		!reflect.DeepEqual(gp.UI.Minimap.Layers, []string{"Background", "Platforms", "Water", "Foreground", "Sand", "Ice"}) {
		t.Fatalf("ui = %+v", gp.UI)
	}
	if gp.Audio.Music != "res://assets/sounds/time_for_adventure.mp3" || gp.Audio.Jump != "res://assets/sounds/jump.wav" ||
		gp.Audio.MusicVolume != 1 || gp.Audio.SoundVolume != 1 {
		t.Fatalf("audio = %+v", gp.Audio)
	}
}

func TestAllReferencedTexturesExist(t *testing.T) {
	o := goldenOutput(t)
	for n := 1; n <= levelCount; n++ {
		lvl := goldenLevel(t, o, n)
		checkSprite := func(sprite Sprite, where string) {
			if !strings.HasPrefix(sprite.Texture, "res://assets/") {
				t.Fatalf("map %d %s texture %q is not under res://assets/", n, where, sprite.Texture)
			}
			rel := strings.TrimPrefix(sprite.Texture, "res://assets/")
			if _, ok := o.Assets[rel]; !ok {
				t.Fatalf("map %d %s texture %q has no copied asset", n, where, sprite.Texture)
			}
			if sprite.Region[2] != 16 || sprite.Region[3] != 16 || sprite.Region[0] < 0 || sprite.Region[1] < 0 {
				t.Fatalf("map %d %s region %v", n, where, sprite.Region)
			}
		}
		for _, p := range lvl.Pickups.Coins {
			checkSprite(p.Sprite, "coin")
		}
		for _, p := range lvl.Pickups.Fruits {
			checkSprite(p.Sprite, "fruit")
		}
		for _, p := range lvl.Pickups.Hearts {
			checkSprite(p.Sprite, "heart")
		}
		for _, p := range lvl.MovingPlatforms {
			checkSprite(p.Sprite, "moving platform")
		}
		for _, item := range lvl.DynamicItems {
			checkSprite(item.Sprite, "dynamic item")
		}
		for _, rl := range lvl.RenderLayers {
			if !strings.HasPrefix(rl.Texture, fmt.Sprintf("res://content/layers/map_%02d/", n)) {
				t.Fatalf("map %d render layer texture %q has unexpected prefix", n, rl.Texture)
			}
			rel := strings.TrimPrefix(rl.Texture, "res://content/")
			if _, ok := o.Layers[rel]; !ok {
				t.Fatalf("map %d render layer texture %q has no generated PNG", n, rl.Texture)
			}
		}
		miniRel := strings.TrimPrefix(lvl.MinimapTexture, "res://content/")
		if _, ok := o.Minimaps[miniRel]; !ok {
			t.Fatalf("map %d minimap texture %q has no generated PNG", n, lvl.MinimapTexture)
		}
	}
	// Embedded/gameplay-referenced assets are present.
	for _, rel := range []string{
		"fonts/PixelOperator8.ttf", "fonts/Roboto/Roboto-Bold.ttf",
		"sounds/time_for_adventure.mp3", "sounds/jump.wav",
		"tilesets/cat/cat_walk31.png", "tilesets/cat/cat_idle15.png",
		"tilesets/coins/coin_11.png", "tilesets/coins/coin_0.png",
	} {
		if _, ok := o.Assets[rel]; !ok {
			t.Fatalf("asset %q missing", rel)
		}
	}
}

func TestManifestSortedAndHashCoverage(t *testing.T) {
	o := goldenOutput(t)
	root := realSourceRoot(t)
	entries := append([]ManifestLevel(nil), o.Manifest.Levels...)
	sort.Slice(entries, func(i, j int) bool { return entries[i].Number < entries[j].Number })
	if !reflect.DeepEqual(entries, o.Manifest.Levels) {
		t.Fatal("manifest levels are not sorted by number")
	}
	for _, entry := range o.Manifest.Levels {
		data := mustReadFile(t, filepath.Join(root, "maps", fmt.Sprintf("map_%d.tmx", entry.Number)))
		sum := sha256.Sum256(data)
		if entry.SourceSHA256 != hex.EncodeToString(sum[:]) {
			t.Fatalf("level %d source_sha256 mismatch", entry.Number)
		}
	}
}

func TestVisibleTileCollisionGolden(t *testing.T) {
	out := goldenOutput(t)
	totalShapes, thin, narrow := 0, 0, 0
	for n := 1; n <= 23; n++ {
		var lv Level
		rel := fmt.Sprintf("levels/map_%02d.json", n)
		data, ok := out.Levels[rel]
		if !ok {
			t.Fatalf("missing %s", rel)
		}
		if err := json.Unmarshal(data, &lv); err != nil {
			t.Fatalf("decode %s: %v", rel, err)
		}
		for _, sh := range lv.Collision {
			totalShapes++
			if sh.H < TileSize-1e-9 {
				thin++
			}
			if sh.W < TileSize-1e-9 {
				narrow++
			}
			// Convex polygon with a positive area (shoelace in either winding).
			area := 0.0
			for i := range sh.Points {
				a := sh.Points[i]
				b := sh.Points[(i+1)%len(sh.Points)]
				area += a[0]*b[1] - b[0]*a[1]
			}
			if math.Abs(area) < 1.0 {
				t.Fatalf("map %d shape has near-zero area: %+v", n, sh)
			}
		}
	}
	// Pinned against the real content-src: visible-pixel collision differs from
	// full 16x16 cells for the thin 16x9 platforms (950 solid + 1 edge) and the
	// 2 narrow 8x14 tiles; one fully transparent Platforms tile emits no collider.
	if totalShapes != 9775 || thin != 957 || narrow != 2 {
		t.Fatalf("collision shapes: total=%d thin=%d narrow=%d, want 9775/957/2", totalShapes, thin, narrow)
	}
	// Explicit regression sample: map 1 cell (38,7) uses a thin platform tile with
	// a 16x9 visible hit box; the transparent lower 7 px used to be a full-cell collider.
	var lv Level
	if err := json.Unmarshal(out.Levels["levels/map_01.json"], &lv); err != nil {
		t.Fatalf("decode map 1: %v", err)
	}
	wantPoints := [][2]float64{{610, 119}, {622, 119}, {624, 121}, {624, 126}, {622, 128}, {610, 128}, {608, 126}, {608, 121}}
	found := false
	for _, sh := range lv.Collision {
		if sh.Class == "solid" && sh.X == 608 && sh.Y == 119 && sh.W == 16 && sh.H == 9 {
			found = true
			if !reflect.DeepEqual(sh.Points, wantPoints) {
				t.Fatalf("map 1 thin platform polygon = %v, want %v", sh.Points, wantPoints)
			}
		}
	}
	if !found {
		t.Fatalf("map 1 thin platform collider (16x9 at 608,119) not found: collision may have regressed to full cells")
	}
	// Moving platforms and dynamic items carry the visible tile polygon too.
	lvl2 := func() Level {
		var l Level
		if err := json.Unmarshal(out.Levels["levels/map_02.json"], &l); err != nil {
			t.Fatalf("decode map 2: %v", err)
		}
		return l
	}()
	if len(lvl2.MovingPlatforms) == 0 || len(lvl2.MovingPlatforms[0].Hitbox) < 3 {
		t.Fatalf("map 2 moving platform has no visible hitbox: %+v", lvl2.MovingPlatforms)
	}
	if len(lvl2.DynamicItems) == 0 || len(lvl2.DynamicItems[0].Hitbox) < 3 {
		t.Fatalf("map 2 dynamic item has no visible hitbox: %+v", lvl2.DynamicItems)
	}
}

func TestPlayerFrameHitboxesGolden(t *testing.T) {
	out := goldenOutput(t)
	var gp Gameplay
	if err := json.Unmarshal(out.GameplayJSON, &gp); err != nil {
		t.Fatalf("decode gameplay: %v", err)
	}
	if gp.Player.Hitboxes == nil {
		t.Fatal("gameplay.player.hitboxes is missing")
	}
	if len(gp.Player.Hitboxes.Idle) != gp.Player.IdleFrames || len(gp.Player.Hitboxes.Walk) != gp.Player.WalkFrames {
		t.Fatalf("hitbox frames: idle=%d walk=%d, want %d/%d",
			len(gp.Player.Hitboxes.Idle), len(gp.Player.Hitboxes.Walk), gp.Player.IdleFrames, gp.Player.WalkFrames)
	}
	wantIdle0 := [][2]float64{{1, 0}, {4, 0}, {8, 4}, {8, 15}, {7, 16}, {-7, 16}, {-9, 14}, {-9, 10}}
	if !reflect.DeepEqual(gp.Player.Hitboxes.Idle[0], wantIdle0) {
		t.Fatalf("idle0 hit box = %v, want %v", gp.Player.Hitboxes.Idle[0], wantIdle0)
	}
	wantWalk0 := [][2]float64{{-4, 4}, {6, 4}, {9, 7}, {9, 12}, {5, 16}, {-7, 16}, {-11, 12}, {-11, 11}}
	if !reflect.DeepEqual(gp.Player.Hitboxes.Walk[0], wantWalk0) {
		t.Fatalf("walk0 (jump) hit box = %v, want %v", gp.Player.Hitboxes.Walk[0], wantWalk0)
	}
	top := func(poly [][2]float64) float64 {
		m := math.Inf(1)
		for _, p := range poly {
			m = math.Min(m, p[1])
		}
		return m
	}
	bottom := func(poly [][2]float64) float64 {
		m := math.Inf(-1)
		for _, p := range poly {
			m = math.Max(m, p[1])
		}
		return m
	}
	// The visible jump pose is shorter than the idle pose: its hit box must not
	// extend above the visible cat (this was an "invisible ceiling" during jumps).
	if !(top(gp.Player.Hitboxes.Walk[0]) > top(wantIdle0)) {
		t.Fatalf("jump frame hit box top %v is not below the idle frame top %v", top(gp.Player.Hitboxes.Walk[0]), top(wantIdle0))
	}
	// Feet (bottom edge) stay on the same line for every frame.
	for i, poly := range gp.Player.Hitboxes.Walk {
		if bottom(poly) != 16 {
			t.Fatalf("walk frame %d hit box bottom = %v, want 16 (frame bottom)", i, bottom(poly))
		}
	}
	for i, poly := range gp.Player.Hitboxes.Idle {
		if bottom(poly) != 16 {
			t.Fatalf("idle frame %d hit box bottom = %v, want 16 (frame bottom)", i, bottom(poly))
		}
	}
}
