package content

import (
	"bytes"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"regexp"
	"strings"
)

// Cat recolor pipeline (plan-multiplayer.md §6).
//
// The source pixel art uses six colors: transparent, an outline, cream patches
// and three fur tones (shadow, main, light). A palette swaps only the three fur
// tones by role; outline, cream, the alpha mask and the silhouette are kept
// pixel-for-pixel. This is an index replacement, never a modulate/hue shift.

// PaletteOrange is the built-in palette whose frames are the original source
// assets (content-src/tilesets/cat/cat_*.png). It is not duplicated on output.
const PaletteOrange = "orange"

// RGB is a 24-bit color without alpha.
type RGB [3]uint8

// Hex renders the color as #RRGGBB.
func (c RGB) Hex() string { return fmt.Sprintf("#%02X%02X%02X", c[0], c[1], c[2]) }

// Colors shared by every palette.
var (
	catOutline = RGB{0x22, 0x20, 0x34}
	catCream   = RGB{0xD8, 0xBB, 0xA7}
)

// The three fur tones of the original orange cat. They are the only colors a
// palette is allowed to replace.
var (
	catFurSourceShadow = RGB{0xBE, 0x5D, 0x1B}
	catFurSourceMain   = RGB{0xCF, 0x65, 0x1D}
	catFurSourceLight  = RGB{0xDF, 0x71, 0x26}
)

// Output palette indices. The order is part of the emitted PNG: transparent is
// index 0, then outline, cream and the three fur roles.
const (
	paletteIndexTransparent = 0
	paletteIndexOutline     = 1
	paletteIndexCream       = 2
	paletteIndexShadow      = 3
	paletteIndexMain        = 4
	paletteIndexLight       = 5
	paletteColorCount       = 6
)

// CatPalette describes one selectable cat color. ID is the stable ASCII
// identifier used by gameplay.json, preferences and the network protocol.
type CatPalette struct {
	ID     string
	Title  string
	Shadow RGB
	Main   RGB
	Light  RGB
}

// DefaultPalettes returns the six v1 palettes in their fixed order. The first
// one is the default orange cat.
func DefaultPalettes() []CatPalette {
	return []CatPalette{
		{ID: PaletteOrange, Title: "Рыжая", Shadow: catFurSourceShadow, Main: catFurSourceMain, Light: catFurSourceLight},
		{ID: "blue", Title: "Синяя", Shadow: RGB{0x2D, 0x5C, 0xA8}, Main: RGB{0x3E, 0x7B, 0xD6}, Light: RGB{0x62, 0xA0, 0xF2}},
		{ID: "violet", Title: "Фиолетовая", Shadow: RGB{0x68, 0x40, 0xAC}, Main: RGB{0x8A, 0x5C, 0xD6}, Light: RGB{0xAA, 0x7E, 0xF2}},
		{ID: "green", Title: "Зелёная", Shadow: RGB{0x34, 0x7E, 0x46}, Main: RGB{0x4F, 0xAE, 0x62}, Light: RGB{0x75, 0xD0, 0x88}},
		{ID: "pink", Title: "Розовая", Shadow: RGB{0xB5, 0x4C, 0x77}, Main: RGB{0xE2, 0x6C, 0x9B}, Light: RGB{0xF5, 0x8D, 0xB8}},
		{ID: "gold", Title: "Золотая", Shadow: RGB{0xB5, 0x8A, 0x21}, Main: RGB{0xE0, 0xB2, 0x3A}, Light: RGB{0xF4, 0xCF, 0x65}},
	}
}

var paletteIDPattern = regexp.MustCompile(`^[a-z][a-z0-9_]*$`)

func validateCatPalettes(palettes []CatPalette) error {
	if len(palettes) == 0 {
		return fmt.Errorf("palettes: at least one palette is required")
	}
	if len(palettes) > 6 {
		return fmt.Errorf("palettes: v1 supports at most 6 palettes, got %d", len(palettes))
	}
	seen := make(map[string]bool, len(palettes))
	hasOrange := false
	for i, p := range palettes {
		if !paletteIDPattern.MatchString(p.ID) {
			return fmt.Errorf("palettes[%d]: invalid id %q (want lower-case ASCII [a-z][a-z0-9_]*)", i, p.ID)
		}
		if seen[p.ID] {
			return fmt.Errorf("palettes: duplicate id %q", p.ID)
		}
		seen[p.ID] = true
		if strings.TrimSpace(p.Title) == "" {
			return fmt.Errorf("palettes[%d] (%s): title is empty", i, p.ID)
		}
		if p.ID == PaletteOrange {
			hasOrange = true
		}
	}
	if !hasOrange {
		return fmt.Errorf("palettes: the default %q palette is required", PaletteOrange)
	}
	return nil
}

// paletteSpritePrefix returns the res:// prefix of the 48 frames of a palette.
// The orange palette keeps using the original source frame names.
func paletteSpritePrefix(p CatPalette) string {
	if p.ID == PaletteOrange {
		return "res://assets/tilesets/cat/cat"
	}
	return "res://assets/tilesets/cat/" + p.ID + "/cat"
}

func paletteFramePath(prefix, kind string, index int) string {
	return fmt.Sprintf("%s_%s%d.png", prefix, kind, index)
}

func paletteColors(p CatPalette) GameplayPaletteColors {
	return GameplayPaletteColors{
		Shadow: [3]int{int(p.Shadow[0]), int(p.Shadow[1]), int(p.Shadow[2])},
		Main:   [3]int{int(p.Main[0]), int(p.Main[1]), int(p.Main[2])},
		Light:  [3]int{int(p.Light[0]), int(p.Light[1]), int(p.Light[2])},
	}
}

func gameplayPalettes(palettes []CatPalette) []GameplayPalette {
	out := make([]GameplayPalette, 0, len(palettes))
	for _, p := range palettes {
		out = append(out, GameplayPalette{
			ID:           p.ID,
			Title:        p.Title,
			SpritePrefix: paletteSpritePrefix(p),
			Colors:       paletteColors(p),
		})
	}
	return out
}

// recolorOutputPalette is the fixed six-entry palette of every generated frame.
func recolorOutputPalette(p CatPalette) color.Palette {
	opaque := func(c RGB) color.NRGBA { return color.NRGBA{R: c[0], G: c[1], B: c[2], A: 255} }
	return color.Palette{
		color.NRGBA{},
		opaque(catOutline),
		opaque(catCream),
		opaque(p.Shadow),
		opaque(p.Main),
		opaque(p.Light),
	}
}

// mapFurColor maps one opaque source pixel to an output palette index. Colors
// outside the known source set are rejected: silently guessing would hide
// drift in the source art and could produce a frame with wrong colors.
func mapFurColor(c RGB, p CatPalette) (int, error) {
	switch c {
	case catOutline:
		return paletteIndexOutline, nil
	case catCream:
		return paletteIndexCream, nil
	case catFurSourceShadow:
		return paletteIndexShadow, nil
	case catFurSourceMain:
		return paletteIndexMain, nil
	case catFurSourceLight:
		return paletteIndexLight, nil
	default:
		return 0, fmt.Errorf("unknown opaque color %s (palette %s)", c.Hex(), p.ID)
	}
}

// recolorFrame produces an indexed (*image.Paletted) copy of a source frame.
// The alpha channel must be binary (0 or 255) because the output palette has a
// single transparent entry; the real content-src satisfies this and the
// pipeline fails loudly if the source ever gains semi-transparent pixels.
func recolorFrame(src image.Image, p CatPalette) (*image.Paletted, error) {
	b := src.Bounds()
	out := image.NewPaletted(image.Rect(0, 0, b.Dx(), b.Dy()), recolorOutputPalette(p))
	for y := 0; y < b.Dy(); y++ {
		for x := 0; x < b.Dx(); x++ {
			r, g, bl, a := src.At(b.Min.X+x, b.Min.Y+y).RGBA()
			if a == 0 {
				out.SetColorIndex(x, y, paletteIndexTransparent)
				continue
			}
			if a != 0xffff {
				return nil, fmt.Errorf("semi-transparent pixel at (%d,%d) alpha=%d (palette %s): indexed output keeps only alpha 0/255", x, y, a>>8, p.ID)
			}
			idx, err := mapFurColor(RGB{uint8(r >> 8), uint8(g >> 8), uint8(bl >> 8)}, p)
			if err != nil {
				return nil, fmt.Errorf("frame pixel (%d,%d): %w", x, y, err)
			}
			out.SetColorIndex(x, y, uint8(idx))
		}
	}
	return out, nil
}

func encodePalettedPNG(img *image.Paletted) ([]byte, error) {
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}

// generatePaletteAssets fills assets with the 48 recolored frames of every
// palette except orange. Source frames are read from the already copied asset
// set; the generated frames use the same 16 idle + 32 walk naming scheme.
func generatePaletteAssets(assets map[string][]byte, palettes []CatPalette, idleFrames, walkFrames int) error {
	if idleFrames <= 0 || walkFrames <= 0 {
		return fmt.Errorf("palettes: frame counts must be positive (idle %d, walk %d)", idleFrames, walkFrames)
	}
	decoded := make(map[string]image.Image)
	decodeSource := func(rel string) (image.Image, error) {
		if img, ok := decoded[rel]; ok {
			return img, nil
		}
		data, ok := assets[rel]
		if !ok {
			return nil, fmt.Errorf("palettes: missing source frame asset %q", rel)
		}
		img, err := png.Decode(bytes.NewReader(data))
		if err != nil {
			return nil, fmt.Errorf("palettes: decode source frame %q: %w", rel, err)
		}
		decoded[rel] = img
		return img, nil
	}
	for _, p := range palettes {
		if p.ID == PaletteOrange {
			continue // orange reuses the original cat_* frames
		}
		prefixRel := strings.TrimPrefix(paletteSpritePrefix(p), "res://assets/")
		for _, kind := range []struct {
			name  string
			count int
		}{{"idle", idleFrames}, {"walk", walkFrames}} {
			for i := 0; i < kind.count; i++ {
				sourceRel := fmt.Sprintf("tilesets/cat/cat_%s%d.png", kind.name, i)
				src, err := decodeSource(sourceRel)
				if err != nil {
					return err
				}
				img, err := recolorFrame(src, p)
				if err != nil {
					return fmt.Errorf("palettes: %s %s%d: %w", p.ID, kind.name, i, err)
				}
				data, err := encodePalettedPNG(img)
				if err != nil {
					return fmt.Errorf("palettes: encode %s %s%d: %w", p.ID, kind.name, i, err)
				}
				// prefixRel looks like "tilesets/cat/<id>/cat"; frame names are
				// cat_<kind><i>.png.
				key := fmt.Sprintf("%s_%s%d.png", prefixRel, kind.name, i)
				assets[key] = data
			}
		}
	}
	return nil
}

// validatePaletteAssets checks that every palette listed in gameplay has all
// of its frames in the output asset set (orange included, from the source).
func validatePaletteAssets(gp Gameplay, assets map[string][]byte) error {
	if len(gp.Player.Palettes) == 0 {
		return fmt.Errorf("gameplay.player.palettes is empty")
	}
	for _, p := range gp.Player.Palettes {
		if p.ID == "" || p.Title == "" || p.SpritePrefix == "" {
			return fmt.Errorf("gameplay.player.palettes entry is incomplete: %+v", p)
		}
		prefixRel := strings.TrimPrefix(p.SpritePrefix, "res://assets/")
		if prefixRel == p.SpritePrefix {
			return fmt.Errorf("palette %q sprite_prefix %q is not under res://assets/", p.ID, p.SpritePrefix)
		}
		for _, kind := range []struct {
			name  string
			count int
		}{{"idle", gp.Player.IdleFrames}, {"walk", gp.Player.WalkFrames}} {
			for i := 0; i < kind.count; i++ {
				rel := fmt.Sprintf("%s_%s%d.png", prefixRel, kind.name, i)
				if _, ok := assets[rel]; !ok {
					return fmt.Errorf("palette %q frame asset missing: %s", p.ID, rel)
				}
			}
		}
	}
	return nil
}
