package content

import (
	"bytes"
	"compress/gzip"
	"compress/zlib"
	"encoding/base64"
	"encoding/binary"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func parseDataMap(t *testing.T, dataXML string) (*TileMap, error) {
	t.Helper()
	xml := fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<map version="1.11" orientation="orthogonal" renderorder="right-down" width="2" height="2" tilewidth="16" tileheight="16" infinite="0">
 <layer id="1" name="L" width="2" height="2">%s</layer>
</map>`, dataXML)
	root := t.TempDir()
	path := filepath.Join(root, "m.tmx")
	writeTestFile(t, path, []byte(xml))
	return ParseTileMap(path, root)
}

func packGIDs(gids ...uint32) []byte {
	raw := make([]byte, len(gids)*4)
	for i, gid := range gids {
		binary.LittleEndian.PutUint32(raw[i*4:], gid)
	}
	return raw
}

func zlibBytes(t *testing.T, raw []byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zlib.NewWriter(&buf)
	if _, err := zw.Write(raw); err != nil {
		t.Fatal(err)
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func gzipBytes(t *testing.T, raw []byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	gw := gzip.NewWriter(&buf)
	if _, err := gw.Write(raw); err != nil {
		t.Fatal(err)
	}
	if err := gw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestParseLayerDataEncodings(t *testing.T) {
	want := []uint32{1, 0, 2, 3}
	raw := packGIDs(want...)
	tests := []struct {
		name    string
		dataXML string
	}{
		{"csv", `<data encoding="csv">1,0,2,3</data>`},
		{"csv whitespace and trailing commas", "<data encoding=\"csv\"> 1, 0,\n2, 3,\n</data>"},
		{"xml tiles", `<data><tile gid="1"/><tile gid="0"/><tile gid="2"/><tile gid="3"/></data>`},
		{"base64", `<data encoding="base64">` + base64.StdEncoding.EncodeToString(raw) + `</data>`},
		{"base64 zlib", `<data encoding="base64" compression="zlib">` + base64.StdEncoding.EncodeToString(zlibBytes(t, raw)) + `</data>`},
		{"base64 gzip", `<data encoding="base64" compression="gzip">` + base64.StdEncoding.EncodeToString(gzipBytes(t, raw)) + `</data>`},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			m, err := parseDataMap(t, tt.dataXML)
			if err != nil {
				t.Fatalf("ParseTileMap: %v", err)
			}
			if len(m.Layers) != 1 {
				t.Fatalf("layers = %d, want 1", len(m.Layers))
			}
			got := m.Layers[0].GIDs
			if len(got) != len(want) {
				t.Fatalf("gids = %v, want %v", got, want)
			}
			for i := range want {
				if got[i] != want[i] {
					t.Fatalf("gids = %v, want %v", got, want)
				}
			}
			if m.Layers[0].Opacity != 1 {
				t.Fatalf("default opacity = %v, want 1", m.Layers[0].Opacity)
			}
			if m.Layers[0].Tint != [4]int{255, 255, 255, 255} {
				t.Fatalf("default tint = %v", m.Layers[0].Tint)
			}
		})
	}
}

func TestParseLayerDataErrors(t *testing.T) {
	raw := packGIDs(1, 2, 3)
	tests := []struct {
		name    string
		dataXML string
		wantErr string
	}{
		{"unsupported encoding", `<data encoding="base32">AAAA</data>`, "unsupported layer data encoding"},
		{"unsupported compression", `<data encoding="base64" compression="zstd">` + base64.StdEncoding.EncodeToString(raw) + `</data>`, "unsupported layer data compression"},
		{"wrong CSV count", `<data encoding="csv">1,2,3</data>`, "expected 4"},
		{"wrong binary count", `<data encoding="base64">` + base64.StdEncoding.EncodeToString(raw) + `</data>`, "expected 16"},
		{"invalid base64", `<data encoding="base64">!!!notbase64!!!</data>`, "invalid base64"},
		{"empty data", `<data></data>`, "no tiles"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, err := parseDataMap(t, tt.dataXML)
			if err == nil {
				t.Fatalf("expected error containing %q, got nil", tt.wantErr)
			}
			if !strings.Contains(err.Error(), tt.wantErr) {
				t.Fatalf("error = %v, want substring %q", err, tt.wantErr)
			}
		})
	}
}

func TestParseMapRejectsUnsupportedShapes(t *testing.T) {
	base := buildMiniMapXML(defaultMiniSpec())
	tests := []struct {
		name    string
		mutate  func(string) string
		wantErr string
	}{
		{"infinite", func(s string) string {
			return strings.Replace(s, `infinite="0"`, `infinite="1"`, 1)
		}, "infinite maps are not supported"},
		{"orientation", func(s string) string {
			return strings.Replace(s, `orientation="orthogonal"`, `orientation="isometric"`, 1)
		}, "unsupported orientation"},
		{"tile size", func(s string) string {
			return strings.Replace(s, `tilewidth="16" tileheight="16"`, `tilewidth="32" tileheight="32"`, 1)
		}, "tile size 32x32 is not supported"},
		{"missing tsx", func(s string) string {
			return strings.Replace(s, "../tilesets/mini.tsx", "../tilesets/missing.tsx", 1)
		}, "missing.tsx"},
		{"duplicate layer", func(s string) string {
			return strings.Replace(s, `name="Platforms"`, `name="Background"`, 1)
		}, "duplicate layer"},
		{"duplicate object group", func(s string) string {
			return strings.Replace(s, `name="Coins"`, `name="Fruits"`, 1)
		}, "duplicate object group"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			root := t.TempDir()
			writeMiniTileset(t, root)
			path := filepath.Join(root, "maps", "map_1.tmx")
			writeTestFile(t, path, []byte(tt.mutate(base)))
			_, err := ParseTileMap(path, root)
			if err == nil {
				t.Fatalf("expected error containing %q, got nil", tt.wantErr)
			}
			if !strings.Contains(err.Error(), tt.wantErr) {
				t.Fatalf("error = %v, want substring %q", err, tt.wantErr)
			}
		})
	}
}

func TestTilesetResolutionExternalAndEmbedded(t *testing.T) {
	t.Run("external firstgid offsets", func(t *testing.T) {
		spec := defaultMiniSpec()
		spec.tilesetXML = `<tileset firstgid="1" source="../tilesets/mini.tsx"/><tileset firstgid="10" source="../tilesets/mini.tsx"/>`
		// Use gid 10 (the second tileset) for the background cell.
		spec.background = "10,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0"
		root := t.TempDir()
		path := writeMiniMap(t, root, "map_1.tmx", spec)
		tm, err := ParseTileMap(path, root)
		if err != nil {
			t.Fatalf("ParseTileMap: %v", err)
		}
		if len(tm.Tilesets) != 2 {
			t.Fatalf("tilesets = %d, want 2", len(tm.Tilesets))
		}
		ts, rg, empty, err := tm.resolveGID(10)
		if err != nil || empty {
			t.Fatalf("resolveGID(10): err=%v empty=%v", err, empty)
		}
		if ts.FirstGID != 10 || ts.ImageRel != "tilesets/mini.png" {
			t.Fatalf("resolved tileset = firstgid %d image %q", ts.FirstGID, ts.ImageRel)
		}
		if rg != (region{0, 0, 16, 16}) {
			t.Fatalf("region = %+v", rg)
		}
		if _, _, _, err := tm.resolveGID(11); err == nil {
			t.Fatal("resolveGID(11) should be out of range")
		}
		if _, _, _, err := tm.resolveGID(9); err == nil {
			t.Fatal("resolveGID(9) should not belong to any tileset")
		}
	})

	t.Run("embedded tileset with firstgid 5", func(t *testing.T) {
		spec := defaultMiniSpec()
		spec.tilesetXML = `<tileset firstgid="5" name="inline" tilewidth="16" tileheight="16" tilecount="4" columns="2">` +
			`<image source="../tilesets/mini4.png" width="32" height="32"/></tileset>`
		for _, cells := range []*string{&spec.background, &spec.platforms, &spec.ice, &spec.sand, &spec.edge, &spec.lvlWall, &spec.dynamic} {
			*cells = strings.ReplaceAll(*cells, "1", "5")
		}
		spec.movingGID, spec.coinGID, spec.fruitGID, spec.heartGID = "5", "6", "7", "8"
		root := t.TempDir()
		writeMiniTileset(t, root)
		writeTestPNG(t, filepath.Join(root, "tilesets", "mini4.png"), 32, 32)
		path := filepath.Join(root, "maps", "map_1.tmx")
		writeTestFile(t, path, []byte(buildMiniMapXML(spec)))
		tm, err := ParseTileMap(path, root)
		if err != nil {
			t.Fatalf("ParseTileMap: %v", err)
		}
		if len(tm.Tilesets) != 1 {
			t.Fatalf("tilesets = %d, want 1", len(tm.Tilesets))
		}
		ts := tm.Tilesets[0]
		if ts.External || ts.FirstGID != 5 || ts.Name != "inline" || ts.TileCount != 4 || ts.Columns != 2 {
			t.Fatalf("embedded tileset = %+v", ts)
		}
		if ts.ImageRel != "tilesets/mini4.png" {
			t.Fatalf("image rel = %q", ts.ImageRel)
		}
		regions := map[uint32]region{
			5: {0, 0, 16, 16},
			6: {16, 0, 16, 16},
			7: {0, 16, 16, 16},
			8: {16, 16, 16, 16},
		}
		for gid, want := range regions {
			_, rg, empty, err := tm.resolveGID(gid)
			if err != nil || empty {
				t.Fatalf("resolveGID(%d): err=%v empty=%v", gid, err, empty)
			}
			if rg != want {
				t.Fatalf("resolveGID(%d) region = %+v, want %+v", gid, rg, want)
			}
		}
		mb, err := buildMap(tm, 1, defaultGameplay(), map[string]*image.NRGBA{})
		if err != nil {
			t.Fatalf("buildMap: %v", err)
		}
		// Coins use embedded gid 6 -> region [16,0,16,16], fruit gid 7 -> [0,16,...],
		// hearts gid 8 -> [16,16,...].
		if got := mb.level.Pickups.Coins[0].Sprite.Region; got != [4]int{16, 0, 16, 16} {
			t.Fatalf("coin region = %v", got)
		}
		if got := mb.level.Pickups.Fruits[0].Sprite.Region; got != [4]int{0, 16, 16, 16} {
			t.Fatalf("fruit region = %v", got)
		}
		if got := mb.level.Pickups.Hearts[0].Sprite.Region; got != [4]int{16, 16, 16, 16} {
			t.Fatalf("heart region = %v", got)
		}
	})

	t.Run("overlapping tilesets are rejected", func(t *testing.T) {
		spec := defaultMiniSpec()
		spec.tilesetXML = `<tileset firstgid="1" source="../tilesets/mini.tsx"/><tileset firstgid="1" source="../tilesets/mini.tsx"/>`
		root := t.TempDir()
		path := writeMiniMap(t, root, "map_1.tmx", spec)
		if _, err := ParseTileMap(path, root); err == nil || !strings.Contains(err.Error(), "overlaps") {
			t.Fatalf("error = %v, want overlap error", err)
		}
	})

	t.Run("image outside source root is rejected", func(t *testing.T) {
		root := t.TempDir()
		src := filepath.Join(root, "content")
		writeMiniTileset(t, src)
		writeTestPNG(t, filepath.Join(root, "outside.png"), 16, 16)
		writeTestFile(t, filepath.Join(src, "tilesets", "bad.tsx"),
			[]byte(strings.Replace(miniTSX, `source="mini.png"`, `source="../../outside.png"`, 1)))
		spec := defaultMiniSpec()
		spec.tilesetXML = `<tileset firstgid="1" source="../tilesets/bad.tsx"/>`
		path := filepath.Join(src, "maps", "map_1.tmx")
		writeTestFile(t, path, []byte(buildMiniMapXML(spec)))
		_, err := ParseTileMap(path, src)
		if err == nil || !strings.Contains(err.Error(), "outside the content source root") {
			t.Fatalf("error = %v, want outside-root error", err)
		}
	})
}

func decodeLayerPNG(t *testing.T, mb *mapBuild, name string) *image.NRGBA {
	t.Helper()
	data, ok := mb.layerPNGs[name]
	if !ok {
		t.Fatalf("layer PNG %q not generated; have %v", name, sortedKeys(mb.layerPNGs))
	}
	img, err := png.Decode(bytes.NewReader(data))
	if err != nil {
		t.Fatalf("decode %s: %v", name, err)
	}
	nrgba, ok := img.(*image.NRGBA)
	if !ok {
		t.Fatalf("%s decoded as %T, want *image.NRGBA", name, img)
	}
	return nrgba
}

func TestBakedLayerGIDFlags(t *testing.T) {
	// mini.png pixel (x,y) has color (20+10x, 30+10y, 200, 255).
	tests := []struct {
		name       string
		gid        uint32
		checkDestX int
		checkDestY int
		wantSrcX   int
		wantSrcY   int
	}{
		{"horizontal", gidFlipHorizontal | 1, 0, 0, 15, 0},
		{"vertical", gidFlipVertical | 1, 0, 0, 0, 15},
		{"diagonal", gidFlipDiagonal | 1, 1, 2, 2, 1},
		{"horizontal+vertical", gidFlipHorizontal | gidFlipVertical | 1, 0, 0, 15, 15},
		{"diagonal+horizontal", gidFlipDiagonal | gidFlipHorizontal | 1, 1, 2, 13, 1},
		{"all three", gidFlipHorizontal | gidFlipVertical | gidFlipDiagonal | 1, 0, 0, 15, 15},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			mb := mustBuildMini(t, func(spec *miniSpec) {
				spec.background = fmt.Sprintf("%d,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0", tt.gid)
			})
			img := decodeLayerPNG(t, mb, "01_Background.png")
			got := img.NRGBAAt(tt.checkDestX, tt.checkDestY)
			want := color.NRGBA{
				R: uint8(20 + tt.wantSrcX*10),
				G: uint8(30 + tt.wantSrcY*10),
				B: 200,
				A: 255,
			}
			if got != want {
				t.Fatalf("pixel (%d,%d) = %v, want %v", tt.checkDestX, tt.checkDestY, got, want)
			}
		})
	}

	t.Run("hexagonal flag is an error", func(t *testing.T) {
		_, _, err := buildMini(t, func(spec *miniSpec) {
			spec.background = fmt.Sprintf("%d,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0", gidHexRotate|1)
		})
		if err == nil || !strings.Contains(err.Error(), "hexagonal") {
			t.Fatalf("error = %v, want hexagonal flag error", err)
		}
	})
}

func TestBuildMapValidationFailures(t *testing.T) {
	tests := []struct {
		name    string
		mutate  func(*miniSpec)
		wantErr string
	}{
		{"missing Platforms layer", func(s *miniSpec) { s.omitLayers["Platforms"] = true }, `missing required layer "Platforms"`},
		{"missing Edge layer", func(s *miniSpec) { s.omitLayers["Edge"] = true }, `missing required layer "Edge"`},
		{"missing Lvl Wall layer", func(s *miniSpec) { s.omitLayers["Lvl Wall"] = true }, `missing required layer "Lvl Wall"`},
		{"missing Dynamic Items layer", func(s *miniSpec) { s.omitLayers["Dynamic Items"] = true }, `missing required layer "Dynamic Items"`},
		{"missing Moving Sprites group", func(s *miniSpec) { s.omitGroups["Moving Sprites"] = true }, `missing required object group "Moving Sprites"`},
		{"missing Coins group", func(s *miniSpec) { s.omitGroups["Coins"] = true }, `missing required object group "Coins"`},
		{"missing Fruits group", func(s *miniSpec) { s.omitGroups["Fruits"] = true }, `missing required object group "Fruits"`},
		{"missing Hearts group", func(s *miniSpec) { s.omitGroups["Hearts"] = true }, `missing required object group "Hearts"`},
		{"missing spawn property", func(s *miniSpec) { s.omitProperties["player_default_position"] = true }, `missing required property "player_default_position"`},
		{"missing seconds property", func(s *miniSpec) { s.omitProperties["seconds"] = true }, `missing required property "seconds"`},
		{"missing text_color property", func(s *miniSpec) { s.omitProperties["text_color"] = true }, `missing required property "text_color"`},
		{"malformed spawn", func(s *miniSpec) { s.spawn = "1" }, "must have the form 'x,y'"},
		{"non-numeric spawn", func(s *miniSpec) { s.spawn = "a,b" }, "invalid x"},
		{"spawn outside map", func(s *miniSpec) { s.spawn = "9,1" }, "outside the map"},
		{"zero seconds", func(s *miniSpec) { s.seconds = "0" }, "positive number"},
		{"negative seconds", func(s *miniSpec) { s.seconds = "-5" }, "positive number"},
		{"non-numeric seconds", func(s *miniSpec) { s.seconds = "abc" }, "positive number"},
		{"invalid text color", func(s *miniSpec) { s.textColor = "red" }, "must start with '#'"},
		{"pickup gid out of range", func(s *miniSpec) { s.coinGID = "2" }, "outside tileset"},
		{"pickup empty gid", func(s *miniSpec) { s.fruitGID = "0" }, "empty gid"},
		{"tile gid out of range", func(s *miniSpec) { s.platforms = "3,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0" }, "outside tileset"},
		{"tile gid with no tileset", func(s *miniSpec) { s.tilesetXML = "" }, "does not belong to any tileset"},
		{"moving gid without gid", func(s *miniSpec) { s.movingGID = "0" }, "empty gid"},
		{"moving negative width", func(s *miniSpec) { s.movingW = 0 }, "non-positive size"},
		{"nonzero x velocity without bounds", func(s *miniSpec) {
			s.movingProps = movingPropsXML(2, 0, 0, 0, 0, 0)
		}, "nonzero change_x"},
		{"nonzero y velocity without bounds", func(s *miniSpec) {
			s.movingProps = movingPropsXML(0, 2, 0, 0, 0, 0)
		}, "nonzero change_y"},
		{"x bounds reversed", func(s *miniSpec) {
			s.movingProps = movingPropsXML(2, 0, 48, 16, 0, 0)
		}, "nonzero change_x"},
		{"negative boundary", func(s *miniSpec) {
			s.movingProps = movingPropsXML(0, 0, -1, 0, 0, 0)
		}, "boundaries must not be negative"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, _, err := buildMini(t, tt.mutate)
			if err == nil {
				t.Fatalf("expected error containing %q, got nil", tt.wantErr)
			}
			if !strings.Contains(err.Error(), tt.wantErr) {
				t.Fatalf("error = %v, want substring %q", err, tt.wantErr)
			}
		})
	}
}

func TestBuildMapOptionalIceSandAndPriority(t *testing.T) {
	base := mustBuildMini(t, nil)
	if len(base.level.Collision) == 0 {
		t.Fatal("expected collision rectangles")
	}

	mb := mustBuildMini(t, func(s *miniSpec) {
		s.includeIce = true
		s.includeSand = true
	})
	// Cell (1,1) is both Platforms (solid) and Ice -> ice wins.
	// Cell (2,1) is both Platforms (solid) and Sand -> sand wins.
	classAt := func(level Level, px, py float64) string {
		for _, rect := range level.Collision {
			if px >= rect.X && px < rect.X+rect.W && py >= rect.Y && py < rect.Y+rect.H {
				return rect.Class
			}
		}
		return ""
	}
	if got := classAt(mb.level, 1*16+8, 1*16+8); got != "ice" {
		t.Fatalf("cell (1,1) class = %q, want ice", got)
	}
	if got := classAt(mb.level, 2*16+8, 1*16+8); got != "sand" {
		t.Fatalf("cell (2,1) class = %q, want sand", got)
	}
	if got := classAt(mb.level, 3*16+8, 3*16+8); got != "solid" {
		t.Fatalf("cell (3,3) class = %q, want solid", got)
	}
	// Lvl Wall at (3,0) overrides solid/edge etc.
	if got := classAt(mb.level, 3*16+8, 0*16+8); got != "lvl_wall" {
		t.Fatalf("cell (3,0) class = %q, want lvl_wall", got)
	}
	// Materials follow the class.
	for _, rect := range mb.level.Collision {
		switch rect.Class {
		case "ice":
			if rect.Material != "ice" {
				t.Fatalf("ice material = %q", rect.Material)
			}
		case "sand":
			if rect.Material != "sand" {
				t.Fatalf("sand material = %q", rect.Material)
			}
		case "solid", "edge", "lvl_wall":
			if rect.Material != "normal" {
				t.Fatalf("%s material = %q", rect.Class, rect.Material)
			}
		default:
			t.Fatalf("unexpected collision class %q", rect.Class)
		}
	}
}

func TestBuildCollisionCellsPriority(t *testing.T) {
	width, height := 4, 3
	solid := make([]uint32, width*height)
	sand := make([]uint32, width*height)
	ice := make([]uint32, width*height)
	// Cell index 5 = (1,1): all three layers present -> ice, with the ice GID.
	solid[5], sand[5], ice[5] = 11, 22, 33
	// Cell index 6 = (2,1): solid+sand -> sand.
	solid[6], sand[6] = 11, 22
	// Cell index 9 = (1,2): solid only -> solid.
	solid[9] = 11
	cells := buildCollisionCells(width, height, []collisionLayer{
		{classSolid, solid},
		{classSand, sand},
		{classIce, ice},
	})
	if cells[5].class != classIce || cells[5].gid != 33 {
		t.Fatalf("cell (1,1) = %+v, want ice gid 33", cells[5])
	}
	if cells[6].class != classSand || cells[6].gid != 22 {
		t.Fatalf("cell (2,1) = %+v, want sand gid 22", cells[6])
	}
	if cells[9].class != classSolid || cells[9].gid != 11 {
		t.Fatalf("cell (1,2) = %+v, want solid gid 11", cells[9])
	}
	if cells[0].class != classNone || cells[0].gid != 0 {
		t.Fatalf("empty cell (0,0) = %+v, want classNone", cells[0])
	}
	// Edge and Lvl Wall beat everything below them; the winning GID is kept.
	edge := make([]uint32, width*height)
	wall := make([]uint32, width*height)
	edge[5] = 44
	wall[5] = 55
	layers := []collisionLayer{
		{classSolid, solid}, {classSand, sand}, {classIce, ice}, {classEdge, edge}, {classLvlWall, wall},
	}
	cells = buildCollisionCells(width, height, layers)
	if cells[5].class != classLvlWall || cells[5].gid != 55 {
		t.Fatalf("cell (1,1) = %+v, want lvl_wall gid 55 (wall overrides edge)", cells[5])
	}
	wall[5] = 0
	cells = buildCollisionCells(width, height, layers)
	if cells[5].class != classEdge || cells[5].gid != 44 {
		t.Fatalf("cell (1,1) = %+v, want edge gid 44", cells[5])
	}
	// A GID with only flag bits is empty and does not override a lower layer.
	edge[5] = gidFlipHorizontal
	cells = buildCollisionCells(width, height, layers)
	if cells[5].class != classIce || cells[5].gid != 33 {
		t.Fatalf("cell (1,1) = %+v, want ice gid 33 when the edge cell is empty", cells[5])
	}
}

func TestSimpleHitBoxPort(t *testing.T) {
	// Fully opaque 16x16 tile -> the whole square (consecutive duplicates removed).
	full := func(x, y int) bool { return x >= 0 && x < 16 && y >= 0 && y < 16 }
	pts := simpleHitBox(full, 16, 16)
	want := [][2]float64{{0, 0}, {16, 0}, {16, 16}, {0, 16}}
	if !reflect.DeepEqual(pts, want) {
		t.Fatalf("full tile hit box = %v, want %v", pts, want)
	}
	// A fully transparent tile has no hit box (no collider must be emitted).
	if p := simpleHitBox(func(x, y int) bool { return false }, 16, 16); p != nil {
		t.Fatalf("transparent tile hit box = %v, want nil", p)
	}
	// Same alpha shape as platforms.png tile 0: visible only in rows 0..8, rounded ends.
	rows := []string{
		"..############..",
		".##############.",
		"################",
		"################",
		"################",
		"################",
		"################",
		".##############.",
		"..############..",
	}
	alpha := func(x, y int) bool { return y >= 0 && y < len(rows) && x >= 0 && x < 16 && rows[y][x] == '#' }
	pixel := simpleHitBox(alpha, 16, 16)
	wantPixel := [][2]float64{{2, 0}, {14, 0}, {16, 2}, {16, 7}, {14, 9}, {2, 9}, {0, 7}, {0, 2}}
	if !reflect.DeepEqual(pixel, wantPixel) {
		t.Fatalf("thin platform hit box = %v, want %v", pixel, wantPixel)
	}
	local := centeredPoints(pixel, 16, 16)
	wantLocal := [][2]float64{{-6, -8}, {6, -8}, {8, -6}, {8, -1}, {6, 1}, {-6, 1}, {-8, -1}, {-8, -6}}
	if !reflect.DeepEqual(local, wantLocal) {
		t.Fatalf("centered thin platform hit box = %v, want %v", local, wantLocal)
	}
	// Bounding box of that polygon is 16x9, not the full 16x16 cell: the lower 7 px
	// of the tile are transparent and must not produce collision.
	minY, maxY := local[0][1], local[0][1]
	for _, p := range local {
		if p[1] < minY {
			minY = p[1]
		}
		if p[1] > maxY {
			maxY = p[1]
		}
	}
	if maxY-minY != 9 {
		t.Fatalf("thin platform hit box height = %v, want 9", maxY-minY)
	}
	// A single visible pixel gives a 1x1 box (pixel-exact visible bounds).
	if p := simpleHitBox(func(x, y int) bool { return x == 4 && y == 3 }, 16, 16); !reflect.DeepEqual(p, [][2]float64{{4, 3}, {5, 3}, {5, 4}, {4, 4}}) {
		t.Fatalf("single-pixel hit box = %v", p)
	}
}

func TestParseColor(t *testing.T) {
	tests := []struct {
		raw     string
		want    [4]int
		wantErr bool
	}{
		{"#ff000000", [4]int{0, 0, 0, 255}, false},
		{"#ffffffff", [4]int{255, 255, 255, 255}, false},
		{"#6473ff", [4]int{100, 115, 255, 255}, false},
		{"#806473ff", [4]int{100, 115, 255, 128}, false},
		{"red", [4]int{}, true},
		{"#12345", [4]int{}, true},
		{"#zzzzzz", [4]int{}, true},
	}
	for _, tt := range tests {
		got, err := parseColor(tt.raw)
		if (err != nil) != tt.wantErr {
			t.Fatalf("parseColor(%q) err = %v, wantErr %v", tt.raw, err, tt.wantErr)
		}
		if !tt.wantErr && got != tt.want {
			t.Fatalf("parseColor(%q) = %v, want %v", tt.raw, got, tt.want)
		}
	}
}

func TestLayerOptionalAttributes(t *testing.T) {
	// The mini map defaults exercise absent opacity/tintcolor/visible. Add a
	// layer with explicit values to ensure they are parsed.
	spec := defaultMiniSpec()
	raw := `<layer id="50" name="Air" width="4" height="4" opacity="0.13" tintcolor="#6473ff" visible="0"><data encoding="csv">0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0</data></layer>`
	spec.rawBeforeGroups = raw
	mb := mustBuildMini(t, func(s *miniSpec) { *s = spec })
	var air *RenderLayer
	for i := range mb.level.RenderLayers {
		if mb.level.RenderLayers[i].Name == "Air" {
			air = &mb.level.RenderLayers[i]
		}
	}
	if air == nil {
		t.Fatal("Air layer missing from render layers")
	}
	if air.Opacity != 0.13 || air.Tint != [4]int{100, 115, 255, 255} {
		t.Fatalf("Air layer = %+v", *air)
	}
	// Air is the 6th <layer> (1-based) in this XML (Background, Platforms, Edge,
	// Lvl Wall, Dynamic Items, Air) -> "06_Air.png"; Dynamic Items is not baked.
	if air.Texture != "res://content/layers/map_01/06_Air.png" {
		t.Fatalf("Air texture = %q", air.Texture)
	}
	if _, ok := mb.layerPNGs["06_Air.png"]; !ok {
		t.Fatalf("missing 06_Air.png in %v", sortedKeys(mb.layerPNGs))
	}
}

func TestWriteTestPNGIsNotTruncated(t *testing.T) {
	// Guard against helper regressions: the gradient must be unique per pixel
	// so the flip tests are meaningful.
	root := t.TempDir()
	writeMiniTileset(t, root)
	f, err := os.Open(filepath.Join(root, "tilesets", "mini.png"))
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	img, err := png.Decode(f)
	if err != nil {
		t.Fatal(err)
	}
	if img.At(0, 0) == img.At(1, 0) || img.At(0, 0) == img.At(0, 1) {
		t.Fatal("test PNG gradient must distinguish x and y")
	}
}
