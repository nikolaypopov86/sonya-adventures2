package content

import (
	"bytes"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

// --- palette definitions (plan-multiplayer.md §6.1) -------------------------

func TestDefaultPalettesMatchPlanTable(t *testing.T) {
	pals := DefaultPalettes()
	want := []struct {
		id, title           string
		shadow, main, light RGB
	}{
		{"orange", "Рыжая", RGB{0xBE, 0x5D, 0x1B}, RGB{0xCF, 0x65, 0x1D}, RGB{0xDF, 0x71, 0x26}},
		{"blue", "Синяя", RGB{0x2D, 0x5C, 0xA8}, RGB{0x3E, 0x7B, 0xD6}, RGB{0x62, 0xA0, 0xF2}},
		{"violet", "Фиолетовая", RGB{0x68, 0x40, 0xAC}, RGB{0x8A, 0x5C, 0xD6}, RGB{0xAA, 0x7E, 0xF2}},
		{"green", "Зелёная", RGB{0x34, 0x7E, 0x46}, RGB{0x4F, 0xAE, 0x62}, RGB{0x75, 0xD0, 0x88}},
		{"pink", "Розовая", RGB{0xB5, 0x4C, 0x77}, RGB{0xE2, 0x6C, 0x9B}, RGB{0xF5, 0x8D, 0xB8}},
		{"gold", "Золотая", RGB{0xB5, 0x8A, 0x21}, RGB{0xE0, 0xB2, 0x3A}, RGB{0xF4, 0xCF, 0x65}},
	}
	if len(pals) != len(want) {
		t.Fatalf("palettes = %d, want %d", len(pals), len(want))
	}
	for i, w := range want {
		p := pals[i]
		if p.ID != w.id || p.Title != w.title || p.Shadow != w.shadow || p.Main != w.main || p.Light != w.light {
			t.Fatalf("palette[%d] = %+v, want id=%s title=%s %s/%s/%s", i, p, w.id, w.title, w.shadow.Hex(), w.main.Hex(), w.light.Hex())
		}
	}
	if pals[0].ID != PaletteOrange {
		t.Fatalf("first palette must be orange, got %q", pals[0].ID)
	}
}

func TestValidateCatPalettesRejectsBadInput(t *testing.T) {
	tests := []struct {
		name string
		mut  func([]CatPalette) []CatPalette
	}{
		{"empty", func([]CatPalette) []CatPalette { return nil }},
		{"missing orange", func(p []CatPalette) []CatPalette { return p[1:] }},
		{"duplicate id", func(p []CatPalette) []CatPalette { p[1].ID = PaletteOrange; return p }},
		{"bad id", func(p []CatPalette) []CatPalette { p[1].ID = "Blue Cat"; return p }},
		{"empty title", func(p []CatPalette) []CatPalette { p[1].Title = "  "; return p }},
		{"too many", func(p []CatPalette) []CatPalette {
			for i := 0; i < 2; i++ {
				p = append(p, CatPalette{ID: "extra" + string(rune('a'+i)), Title: "x", Shadow: p[2].Shadow, Main: p[2].Main, Light: p[2].Light})
			}
			return p
		}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			pals := DefaultPalettes()
			if err := validateCatPalettes(tt.mut(pals)); err == nil {
				t.Fatal("expected validation error")
			}
		})
	}
	if err := validateCatPalettes(DefaultPalettes()); err != nil {
		t.Fatalf("default palettes rejected: %v", err)
	}
}

// --- source assets & generated frame layout ---------------------------------

func sourceCatFrame(t *testing.T, root, kind string, i int) image.Image {
	t.Helper()
	path := filepath.Join(root, "tilesets", "cat", "cat_"+kind+itoaTest(i)+".png")
	f, err := os.Open(path)
	if err != nil {
		t.Fatalf("open source frame %s: %v", path, err)
	}
	defer f.Close()
	img, err := png.Decode(f)
	if err != nil {
		t.Fatalf("decode source frame %s: %v", path, err)
	}
	return img
}

func itoaTest(i int) string {
	if i >= 10 {
		return string(rune('0'+i/10)) + string(rune('0'+i%10))
	}
	return string(rune('0' + i))
}

func rgbOf(c color.Color) RGB {
	r, g, b, _ := c.RGBA()
	return RGB{uint8(r >> 8), uint8(g >> 8), uint8(b >> 8)}
}

func alphaOf(c color.Color) uint8 {
	_, _, _, a := c.RGBA()
	return uint8(a >> 8)
}

func expectedFrameColors(p CatPalette) []RGB {
	return []RGB{catOutline, catCream, p.Shadow, p.Main, p.Light}
}

// TestSourcePaletteOnlyContainsDocumentedColors pins the assumption the
// pipeline relies on: the real source art is 32x32 indexed art with binary
// alpha and exactly the five opaque colors. If upstream art changes, this test
// and the pipeline fail together instead of silently producing wrong frames.
func TestSourcePaletteOnlyContainsDocumentedColors(t *testing.T) {
	root := realSourceRoot(t)
	totalSeen := map[RGB]int{}
	for _, kind := range []struct {
		name  string
		count int
	}{{"idle", 16}, {"walk", 32}} {
		for i := 0; i < kind.count; i++ {
			img := sourceCatFrame(t, root, kind.name, i)
			b := img.Bounds()
			if b.Dx() != 32 || b.Dy() != 32 {
				t.Fatalf("source %s%d size %dx%d, want 32x32", kind.name, i, b.Dx(), b.Dy())
			}
			seen := map[RGB]int{}
			for y := 0; y < b.Dy(); y++ {
				for x := 0; x < b.Dx(); x++ {
					a := alphaOf(img.At(x, y))
					switch a {
					case 0:
						continue
					case 255:
						seen[rgbOf(img.At(x, y))]++
					default:
						t.Fatalf("source %s%d pixel (%d,%d) has alpha %d; expected binary alpha", kind.name, i, x, y, a)
					}
				}
			}
			// A single frame may omit a tone (e.g. walk0 has no light fur);
			// every opaque pixel must still be one of the five documented colors.
			for c := range seen {
				documented := false
				for _, d := range []RGB{catOutline, catCream, catFurSourceShadow, catFurSourceMain, catFurSourceLight} {
					if c == d {
						documented = true
						break
					}
				}
				if !documented {
					t.Fatalf("source %s%d uses undocumented color %s", kind.name, i, c.Hex())
				}
				totalSeen[c]++
			}
		}
	}
	for _, c := range []RGB{catOutline, catCream, catFurSourceShadow, catFurSourceMain, catFurSourceLight} {
		if totalSeen[c] == 0 {
			t.Fatalf("source art never uses documented color %s", c.Hex())
		}
	}
}

// generatedPNGInspector decodes raw PNG bytes and checks the on-disk format
// requirements: color type 3 (indexed), bit depth <= 8, 32x32, 6 palette
// entries in the fixed order, binary alpha and only the expected colors.
func assertGeneratedFrame(t *testing.T, data []byte, p CatPalette, where string) *image.Paletted {
	t.Helper()
	if len(data) < 33 || string(data[:8]) != "\x89PNG\r\n\x1a\n" {
		t.Fatalf("%s: not a PNG", where)
	}
	// IHDR data starts at byte 16: width(4), height(4), bit depth, color type.
	if w := int(data[16])<<24 | int(data[17])<<16 | int(data[18])<<8 | int(data[19]); w != 32 {
		t.Fatalf("%s: PNG width %d, want 32", where, w)
	}
	if h := int(data[20])<<24 | int(data[21])<<16 | int(data[22])<<8 | int(data[23]); h != 32 {
		t.Fatalf("%s: PNG height %d, want 32", where, h)
	}
	if bitDepth, colorType := data[24], data[25]; colorType != 3 || bitDepth == 0 || bitDepth > 8 {
		t.Fatalf("%s: IHDR bit depth %d color type %d, want indexed PNG (color type 3, bit depth <= 8)", where, bitDepth, colorType)
	}
	cfg, err := png.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		t.Fatalf("%s: decode config: %v", where, err)
	}
	if _, ok := cfg.ColorModel.(color.Palette); !ok {
		t.Fatalf("%s: color model %T, want color.Palette", where, cfg.ColorModel)
	}
	if cfg.Width != 32 || cfg.Height != 32 {
		t.Fatalf("%s: config size %dx%d, want 32x32", where, cfg.Width, cfg.Height)
	}
	img, err := png.Decode(bytes.NewReader(data))
	if err != nil {
		t.Fatalf("%s: decode: %v", where, err)
	}
	paletted, ok := img.(*image.Paletted)
	if !ok {
		t.Fatalf("%s: decoded type %T, want *image.Paletted", where, img)
	}
	if len(paletted.Palette) != paletteColorCount {
		t.Fatalf("%s: palette has %d entries, want %d", where, len(paletted.Palette), paletteColorCount)
	}
	wantPalette := recolorOutputPalette(p)
	for i := range wantPalette {
		got := color.NRGBAModel.Convert(paletted.Palette[i]).(color.NRGBA)
		want := color.NRGBAModel.Convert(wantPalette[i]).(color.NRGBA)
		if got != want {
			t.Fatalf("%s: palette[%d] = %+v, want %+v", where, i, got, want)
		}
	}
	// Every pixel color is one of the six palette entries with binary alpha.
	for y := 0; y < 32; y++ {
		for x := 0; x < 32; x++ {
			c := paletted.Palette[paletted.ColorIndexAt(x, y)]
			n := color.NRGBAModel.Convert(c).(color.NRGBA)
			if n.A != 0 && n.A != 255 {
				t.Fatalf("%s: pixel (%d,%d) has semi-transparent alpha %d", where, x, y, n.A)
			}
		}
	}
	return paletted
}

func assetKeyFor(p CatPalette, kind string, i int) string {
	return strings.TrimPrefix(paletteFramePath(paletteSpritePrefix(p), kind, i), "res://assets/")
}

// TestGeneratedPalettesPixelsAndFormat checks every frame of every generated
// palette against the source frame: silhouette/alpha, outline, cream and fur
// role mapping are all preserved exactly, and the PNG format is indexed.
func TestGeneratedPalettesPixelsAndFormat(t *testing.T) {
	o := goldenOutput(t)
	root := realSourceRoot(t)
	pals := DefaultPalettes()
	for _, p := range pals {
		if p.ID == PaletteOrange {
			continue
		}
		for _, kind := range []struct {
			name  string
			count int
		}{{"idle", 16}, {"walk", 32}} {
			for i := 0; i < kind.count; i++ {
				where := p.ID + " " + kind.name + itoaTest(i)
				key := assetKeyFor(p, kind.name, i)
				data, ok := o.Assets[key]
				if !ok {
					t.Fatalf("%s: missing asset %q", where, key)
				}
				out := assertGeneratedFrame(t, data, p, where)
				src := sourceCatFrame(t, root, kind.name, i)
				b := src.Bounds()
				fur := 0
				for y := 0; y < b.Dy(); y++ {
					for x := 0; x < b.Dx(); x++ {
						srcColor := src.At(x, y)
						sa := alphaOf(srcColor)
						idx := out.ColorIndexAt(x, y)
						if sa == 0 {
							if idx != paletteIndexTransparent {
								t.Fatalf("%s: source pixel (%d,%d) transparent, output idx %d", where, x, y, idx)
							}
							continue
						}
						if idx == paletteIndexTransparent {
							t.Fatalf("%s: source pixel (%d,%d) opaque, output transparent (alpha mask changed)", where, x, y)
						}
						srcRGB := rgbOf(srcColor)
						switch srcRGB {
						case catOutline:
							if rgbOf(out.Palette[idx]) != catOutline {
								t.Fatalf("%s: outline pixel (%d,%d) changed to %s", where, x, y, rgbOf(out.Palette[idx]).Hex())
							}
						case catCream:
							if rgbOf(out.Palette[idx]) != catCream {
								t.Fatalf("%s: cream pixel (%d,%d) changed to %s", where, x, y, rgbOf(out.Palette[idx]).Hex())
							}
						case catFurSourceShadow:
							if idx != paletteIndexShadow || rgbOf(out.Palette[idx]) != p.Shadow {
								t.Fatalf("%s: fur shadow pixel (%d,%d) -> idx %d %s, want shadow %s", where, x, y, idx, rgbOf(out.Palette[idx]).Hex(), p.Shadow.Hex())
							}
							fur++
						case catFurSourceMain:
							if idx != paletteIndexMain || rgbOf(out.Palette[idx]) != p.Main {
								t.Fatalf("%s: fur main pixel (%d,%d) -> idx %d %s, want main %s", where, x, y, idx, rgbOf(out.Palette[idx]).Hex(), p.Main.Hex())
							}
							fur++
						case catFurSourceLight:
							if idx != paletteIndexLight || rgbOf(out.Palette[idx]) != p.Light {
								t.Fatalf("%s: fur light pixel (%d,%d) -> idx %d %s, want light %s", where, x, y, idx, rgbOf(out.Palette[idx]).Hex(), p.Light.Hex())
							}
							fur++
						default:
							t.Fatalf("%s: source pixel (%d,%d) uses undocumented color %s", where, x, y, srcRGB.Hex())
						}
					}
				}
				if fur == 0 {
					t.Fatalf("%s: frame has no fur pixels; source art drifted", where)
				}
				// All opaque output colors must belong to the expected set.
				allowed := map[RGB]bool{}
				for _, c := range expectedFrameColors(p) {
					allowed[c] = true
				}
				for y := 0; y < 32; y++ {
					for x := 0; x < 32; x++ {
						c := color.NRGBAModel.Convert(out.Palette[out.ColorIndexAt(x, y)]).(color.NRGBA)
						if c.A == 0 {
							continue
						}
						if !allowed[RGB{c.R, c.G, c.B}] {
							t.Fatalf("%s: pixel (%d,%d) has unexpected color %s", where, x, y, RGB{c.R, c.G, c.B}.Hex())
						}
					}
				}
			}
		}
	}
}

// TestOrangeKeepsSourceArtAndBlueSwapsOnlyFur verifies that orange is still
// the original source art and that, relative to orange, a recolor changes
// exactly the fur pixels and nothing else.
func TestOrangeKeepsSourceArtAndBlueSwapsOnlyFur(t *testing.T) {
	o := goldenOutput(t)
	root := realSourceRoot(t)
	orange := DefaultPalettes()[0]
	blue := DefaultPalettes()[1]
	for _, kind := range []struct {
		name  string
		count int
	}{{"idle", 16}, {"walk", 32}} {
		for i := 0; i < kind.count; i++ {
			orangeKey := assetKeyFor(orange, kind.name, i)
			orangeData, ok := o.Assets[orangeKey]
			if !ok {
				t.Fatalf("orange asset %q missing", orangeKey)
			}
			sourceBytes, err := os.ReadFile(filepath.Join(root, "tilesets", "cat", "cat_"+kind.name+itoaTest(i)+".png"))
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Equal(orangeData, sourceBytes) {
				t.Fatalf("orange asset %q is not the original source bytes", orangeKey)
			}
			// Orange source frames are decodable as paletted with binary alpha.
			if _, ok := decodePNG(t, orangeData).(*image.Paletted); !ok {
				t.Fatalf("orange asset %q is not paletted", orangeKey)
			}
			src := sourceCatFrame(t, root, kind.name, i)
			blueData := o.Assets[assetKeyFor(blue, kind.name, i)]
			blueImg := assertGeneratedFrame(t, blueData, blue, "blue "+kind.name+itoaTest(i))
			differing, nonFurDiff := 0, 0
			for y := 0; y < 32; y++ {
				for x := 0; x < 32; x++ {
					srcRGB := rgbOf(src.At(x, y))
					srcAlpha := alphaOf(src.At(x, y))
					blueIdx := blueImg.ColorIndexAt(x, y)
					blueColor := color.NRGBAModel.Convert(blueImg.Palette[blueIdx]).(color.NRGBA)
					if srcAlpha == 0 {
						if blueColor.A != 0 {
							nonFurDiff++
						}
						continue
					}
					if blueColor.A != 255 {
						nonFurDiff++
						continue
					}
					isFur := srcRGB == catFurSourceShadow || srcRGB == catFurSourceMain || srcRGB == catFurSourceLight
					if isFur {
						if (RGB{blueColor.R, blueColor.G, blueColor.B}) != srcRGB {
							differing++
						}
					} else if (RGB{blueColor.R, blueColor.G, blueColor.B}) != srcRGB {
						nonFurDiff++
					}
				}
			}
			if nonFurDiff != 0 {
				t.Fatalf("blue %s%d changed %d non-fur pixels", kind.name, i, nonFurDiff)
			}
			if differing == 0 {
				t.Fatalf("blue %s%d did not change any fur pixels", kind.name, i)
			}
		}
	}
}

func decodePNG(t *testing.T, data []byte) image.Image {
	t.Helper()
	img, err := png.Decode(bytes.NewReader(data))
	if err != nil {
		t.Fatalf("decode PNG: %v", err)
	}
	return img
}

// --- gameplay.json wiring & asset inventory ---------------------------------

func TestPaletteAssetsInventoryAndGameplayEntries(t *testing.T) {
	o := goldenOutput(t)
	root := realSourceRoot(t)

	// Counts: 240 generated files over the five non-orange palettes.
	generated := 0
	for _, p := range DefaultPalettes() {
		if p.ID == PaletteOrange {
			continue
		}
		for _, kind := range []struct {
			name  string
			count int
		}{{"idle", 16}, {"walk", 32}} {
			for i := 0; i < kind.count; i++ {
				if _, ok := o.Assets[assetKeyFor(p, kind.name, i)]; ok {
					generated++
				}
			}
		}
	}
	if generated != 240 {
		t.Fatalf("generated palette frames in Output.Assets = %d, want 240", generated)
	}

	var gp Gameplay
	if err := json.Unmarshal(o.GameplayJSON, &gp); err != nil {
		t.Fatalf("decode gameplay JSON: %v", err)
	}
	pals := DefaultPalettes()
	if len(gp.Player.Palettes) != len(pals) {
		t.Fatalf("gameplay.player.palettes = %d, want %d", len(gp.Player.Palettes), len(pals))
	}
	if gp.Player.SpritePrefix != "res://assets/tilesets/cat/cat" {
		t.Fatalf("legacy player.sprite_prefix changed: %q", gp.Player.SpritePrefix)
	}
	for i, p := range pals {
		entry := gp.Player.Palettes[i]
		if entry.ID != p.ID || entry.Title != p.Title {
			t.Fatalf("palette entry %d = {%s %s}, want {%s %s}", i, entry.ID, entry.Title, p.ID, p.Title)
		}
		if entry.SpritePrefix != paletteSpritePrefix(p) {
			t.Fatalf("palette %s sprite_prefix = %q, want %q", p.ID, entry.SpritePrefix, paletteSpritePrefix(p))
		}
		if entry.Colors.Shadow != [3]int{int(p.Shadow[0]), int(p.Shadow[1]), int(p.Shadow[2])} ||
			entry.Colors.Main != [3]int{int(p.Main[0]), int(p.Main[1]), int(p.Main[2])} ||
			entry.Colors.Light != [3]int{int(p.Light[0]), int(p.Light[1]), int(p.Light[2])} {
			t.Fatalf("palette %s colors = %+v, want %s/%s/%s", p.ID, entry.Colors, p.Shadow.Hex(), p.Main.Hex(), p.Light.Hex())
		}
		// Every referenced frame exists in the output assets and in the
		// committed godot/assets tree.
		prefixRel := strings.TrimPrefix(entry.SpritePrefix, "res://assets/")
		for kindName, count := range map[string]int{"idle": gp.Player.IdleFrames, "walk": gp.Player.WalkFrames} {
			for j := 0; j < count; j++ {
				rel := prefixRel + "_" + kindName + itoaTest(j) + ".png"
				if _, ok := o.Assets[rel]; !ok {
					t.Fatalf("palette %s frame %s missing from Output.Assets", p.ID, rel)
				}
				if _, err := os.Stat(filepath.Join(root, "..", "godot", "assets", filepath.FromSlash(rel))); err != nil {
					// Test cwd is internal/content: godot/ is ../../godot.
					t.Fatalf("palette %s frame %s missing on disk: %v", p.ID, rel, err)
				}
			}
		}
	}

	// Hitbox table is identical to the stored golden: recoloring must not touch
	// collision data.
	goldenBytes, err := os.ReadFile(filepath.Join("testdata", "gameplay.golden.json"))
	if err != nil {
		t.Fatal(err)
	}
	var golden Gameplay
	if err := json.Unmarshal(goldenBytes, &golden); err != nil {
		t.Fatal(err)
	}
	if gp.Player.Hitboxes == nil || golden.Player.Hitboxes == nil {
		t.Fatal("hitboxes missing")
	}
	if !reflect.DeepEqual(gp.Player.Hitboxes, golden.Player.Hitboxes) {
		t.Fatal("player hitboxes changed")
	}
	if string(o.GameplayJSON) != string(goldenBytes) {
		t.Fatal("gameplay.json differs from testdata/gameplay.golden.json")
	}
	if len(gp.Player.Hitboxes.Idle) != gp.Player.IdleFrames || len(gp.Player.Hitboxes.Walk) != gp.Player.WalkFrames {
		t.Fatalf("hitbox frame counts idle=%d walk=%d, want %d/%d",
			len(gp.Player.Hitboxes.Idle), len(gp.Player.Hitboxes.Walk), gp.Player.IdleFrames, gp.Player.WalkFrames)
	}
}

// --- determinism and fingerprint --------------------------------------------

func TestPaletteBuildDeterministicAndPathIndependent(t *testing.T) {
	src := writeFakeSource(t) // synthetic content is fast and complete
	first, err := BuildOutputs(src, DefaultLockSource)
	if err != nil {
		t.Fatal(err)
	}
	second, err := BuildOutputs(src, DefaultLockSource)
	if err != nil {
		t.Fatal(err)
	}
	if first.ContentFingerprint != second.ContentFingerprint {
		t.Fatalf("fingerprint differs between two builds: %s vs %s", first.ContentFingerprint, second.ContentFingerprint)
	}
	if string(first.BuildInfoJSON) != string(second.BuildInfoJSON) {
		t.Fatal("build_info.json is not deterministic")
	}
	for _, p := range DefaultPalettes() {
		if p.ID == PaletteOrange {
			continue
		}
		for _, kind := range []struct {
			name  string
			count int
		}{{"idle", 16}, {"walk", 32}} {
			for i := 0; i < kind.count; i++ {
				key := assetKeyFor(p, kind.name, i)
				if !bytes.Equal(first.Assets[key], second.Assets[key]) {
					t.Fatalf("generated PNG %s is not byte-deterministic", key)
				}
			}
		}
	}
	// The same source copied to a differently named absolute directory must
	// yield the same fingerprint: no OS paths leak into the hash.
	copyRoot := filepath.Join(t.TempDir(), "other name", "content-src-copy")
	copySourceTree(t, src, copyRoot)
	third, err := BuildOutputs(copyRoot, DefaultLockSource)
	if err != nil {
		t.Fatal(err)
	}
	if third.ContentFingerprint != first.ContentFingerprint {
		t.Fatalf("fingerprint depends on the source path: %s vs %s", third.ContentFingerprint, first.ContentFingerprint)
	}
	if string(third.GameplayJSON) != string(first.GameplayJSON) {
		t.Fatal("gameplay.json depends on the source path")
	}
}

func TestFingerprintChangesWithPaletteAndCoversInputs(t *testing.T) {
	src := writeFakeSource(t)
	base, err := BuildOutputs(src, DefaultLockSource)
	if err != nil {
		t.Fatal(err)
	}
	// Changing one fur tone of one palette changes the generated PNGs and the
	// fingerprint, but must not affect any other palette's frames.
	modified := DefaultPalettes()
	modified[1].Main = RGB{0x12, 0x34, 0x56}
	changed, err := buildOutputsWithPalettes(src, DefaultLockSource, modified)
	if err != nil {
		t.Fatal(err)
	}
	if changed.ContentFingerprint == base.ContentFingerprint {
		t.Fatal("changing a palette color did not change content_fingerprint")
	}
	if _, ok := changed.Assets[assetKeyFor(modified[1], "idle", 0)]; !ok {
		t.Fatal("modified palette frame missing")
	}
	if bytes.Equal(changed.Assets[assetKeyFor(modified[1], "idle", 0)], base.Assets[assetKeyFor(modified[1], "idle", 0)]) {
		t.Fatal("changed palette color did not change the generated PNG bytes")
	}
	if !bytes.Equal(changed.Assets[assetKeyFor(modified[2], "idle", 0)], base.Assets[assetKeyFor(modified[2], "idle", 0)]) {
		t.Fatal("changing blue altered violet frames")
	}
	// Titles are user-visible content too.
	renamed := DefaultPalettes()
	renamed[2].Title = "Другая"
	byTitle, err := buildOutputsWithPalettes(src, DefaultLockSource, renamed)
	if err != nil {
		t.Fatal(err)
	}
	if byTitle.ContentFingerprint == base.ContentFingerprint {
		t.Fatal("changing a palette title did not change content_fingerprint")
	}
	// Removing a palette is rejected.
	if _, err := buildOutputsWithPalettes(src, DefaultLockSource, DefaultPalettes()[1:]); err == nil {
		t.Fatal("palettes without orange must be rejected")
	}

	fp := base.ContentFingerprint
	if len(fp) != 64 {
		t.Fatalf("fingerprint length %d, want 64", len(fp))
	}
	// Pinned coverage: every category contributes to the hash.
	if got := contentFingerprint(base.GameplayJSON, base.ManifestJSON, base.Levels, base.Assets); got != fp {
		t.Fatal("contentFingerprint disagrees with Output.ContentFingerprint")
	}
	if got := contentFingerprint(append(append([]byte{}, base.GameplayJSON...), ' '), base.ManifestJSON, base.Levels, base.Assets); got == fp {
		t.Fatal("gameplay.json is not covered by the fingerprint")
	}
	if got := contentFingerprint(base.GameplayJSON, append(append([]byte{}, base.ManifestJSON...), ' '), base.Levels, base.Assets); got == fp {
		t.Fatal("manifest.json is not covered by the fingerprint")
	}
	levelsCopy := map[string][]byte{}
	for k, v := range base.Levels {
		levelsCopy[k] = v
	}
	levelsCopy["levels/map_01.json"] = append(append([]byte{}, base.Levels["levels/map_01.json"]...), ' ')
	if got := contentFingerprint(base.GameplayJSON, base.ManifestJSON, levelsCopy, base.Assets); got == fp {
		t.Fatal("level JSON is not covered by the fingerprint")
	}
	assetsCopy := map[string][]byte{}
	for k, v := range base.Assets {
		assetsCopy[k] = v
	}
	assetsCopy["fonts/PixelOperator8.ttf"] = append(append([]byte{}, base.Assets["fonts/PixelOperator8.ttf"]...), ' ')
	if got := contentFingerprint(base.GameplayJSON, base.ManifestJSON, base.Levels, assetsCopy); got == fp {
		t.Fatal("runtime assets are not covered by the fingerprint")
	}
	// Layers and minimaps are intentionally outside the fingerprint contract.
	if len(base.Layers) == 0 || len(base.Minimaps) == 0 {
		t.Fatal("test fixture lost layers/minimaps")
	}
}

func TestBuildInfoFilesAndCheckOutputsOnRepository(t *testing.T) {
	o := goldenOutput(t)
	if err := ValidateBuildInfo(o.BuildInfo); err != nil {
		t.Fatalf("generated build_info invalid: %v", err)
	}
	if o.BuildInfo.ContentFingerprint != o.ContentFingerprint {
		t.Fatal("build_info fingerprint differs from Output.ContentFingerprint")
	}
	wantAppID := AppBuildID(DefaultLockSource)
	if o.BuildInfo.AppBuildID != wantAppID {
		t.Fatalf("app_build_id = %q, want %q", o.BuildInfo.AppBuildID, wantAppID)
	}
	// app_build_id is independent of the source path and of the host OS; it is
	// built only from release constants and the content source label.
	if strings.Contains(wantAppID, string(os.PathSeparator)) || !strings.HasPrefix(wantAppID, "0.7.0+protocol.3") {
		t.Fatalf("app_build_id %q is not the release identity", wantAppID)
	}
	// Serialized file parses back to the same value.
	var parsed BuildInfo
	if err := json.Unmarshal(o.BuildInfoJSON, &parsed); err != nil {
		t.Fatal(err)
	}
	if parsed != o.BuildInfo {
		t.Fatalf("build_info.json round-trip = %+v, want %+v", parsed, o.BuildInfo)
	}
	// Embedded Go copy (the bytes compiled into the sidecar).
	embeddedInfo, err := EmbeddedBuildInfo()
	if err != nil {
		t.Fatalf("EmbeddedBuildInfo: %v", err)
	}
	if embeddedInfo != o.BuildInfo {
		t.Fatalf("embedded build info = %+v, want %+v", embeddedInfo, o.BuildInfo)
	}
	if o.Assets == nil || len(o.Assets) != 321 {
		t.Fatalf("real output assets = %d, want 321", len(o.Assets))
	}
	// The repository outputs (godot/ and internal/content/embedded/) are clean.
	diffs := CheckOutputs(filepath.Join("..", "..", "godot"), "embedded", o)
	if len(diffs) != 0 {
		t.Fatalf("CheckOutputs reported %d differences:\n%s", len(diffs), strings.Join(diffs, "\n"))
	}
	// build_info.json exists in both places and matches the built bytes.
	for _, rel := range []string{
		filepath.Join("..", "..", "godot", "content", "build_info.json"),
		filepath.Join("embedded", "build_info.json"),
	} {
		got, err := os.ReadFile(rel)
		if err != nil {
			t.Fatalf("read %s: %v", rel, err)
		}
		if !bytes.Equal(got, o.BuildInfoJSON) {
			t.Fatalf("%s does not match the generated build_info.json", rel)
		}
	}
	// The embedded gameplay.json carries the palettes, too.
	embGameplay, err := os.ReadFile(filepath.Join("embedded", "gameplay.json"))
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(embGameplay, o.GameplayJSON) {
		t.Fatal("embedded gameplay.json differs from the built gameplay.json")
	}
}

// copySourceTree copies a test content source (regular files) to a new root.
func copySourceTree(t *testing.T, src, dst string) {
	t.Helper()
	err := filepath.WalkDir(src, func(path string, d os.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		rel, err := filepath.Rel(src, path)
		if err != nil {
			return err
		}
		target := filepath.Join(dst, rel)
		if d.IsDir() {
			return os.MkdirAll(target, 0o755)
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
			return err
		}
		return os.WriteFile(target, data, 0o644)
	})
	if err != nil {
		t.Fatalf("copy source tree: %v", err)
	}
}
