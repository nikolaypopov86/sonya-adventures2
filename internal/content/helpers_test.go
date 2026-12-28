package content

import (
	"bytes"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const miniTSX = `<?xml version="1.0" encoding="UTF-8"?>
<tileset version="1.11" name="mini" tilewidth="16" tileheight="16" tilecount="1" columns="1">
 <image source="mini.png" width="16" height="16"/>
</tileset>
`

func writeTestFile(t *testing.T, path string, data []byte) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatalf("mkdir %s: %v", path, err)
	}
	if err := os.WriteFile(path, data, 0o644); err != nil {
		t.Fatalf("write %s: %v", path, err)
	}
}

// writeTestPNG writes an asymmetric gradient PNG (colors identify x,y).
func writeTestPNG(t *testing.T, path string, w, h int) {
	t.Helper()
	img := image.NewNRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			img.SetNRGBA(x, y, color.NRGBA{R: uint8(20 + x*10), G: uint8(30 + y*10), B: 200, A: 255})
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatalf("encode test png: %v", err)
	}
	writeTestFile(t, path, buf.Bytes())
}

// writeCatSourcePNG writes a valid opaque cat source frame: the recolor
// pipeline only accepts the five documented source colors, so synthetic
// content uses the main fur tone. Being fully opaque it yields a full-frame
// square hit box, which is what the synthetic-source tests rely on.
func writeCatSourcePNG(t *testing.T, path string) {
	t.Helper()
	img := image.NewPaletted(image.Rect(0, 0, 32, 32), color.Palette{
		color.NRGBA{}, color.NRGBA{R: 0xCF, G: 0x65, B: 0x1D, A: 255},
	})
	for i := 1; i < len(img.Pix); i++ {
		img.Pix[i] = 1
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatalf("encode cat test png: %v", err)
	}
	writeTestFile(t, path, buf.Bytes())
}

func writeMiniTileset(t *testing.T, root string) {
	t.Helper()
	writeTestFile(t, filepath.Join(root, "tilesets", "mini.tsx"), []byte(miniTSX))
	writeTestPNG(t, filepath.Join(root, "tilesets", "mini.png"), 16, 16)
}

type miniSpec struct {
	width, height             int
	spawn, seconds, textColor string
	omitProperties            map[string]bool
	tilesetXML                string
	background, platforms     string
	ice, sand, edge, lvlWall  string
	dynamic                   string
	includeBackground         bool
	includeIce, includeSand   bool
	omitLayers, omitGroups    map[string]bool
	movingProps               string
	movingGID, coinGID        string
	fruitGID, heartGID        string
	movingX, movingY          float64
	movingW, movingH          float64
	rawBeforeGroups           string
}

func movingPropsXML(changeX, changeY, left, right, top, bottom float64) string {
	return fmt.Sprintf(`<property name="boundary_bottom" type="float" value="%g"/><property name="boundary_left" type="float" value="%g"/><property name="boundary_right" type="float" value="%g"/><property name="boundary_top" type="float" value="%g"/><property name="change_x" type="float" value="%g"/><property name="change_y" type="float" value="%g"/>`,
		bottom, left, right, top, changeX, changeY)
}

func defaultMiniSpec() miniSpec {
	return miniSpec{
		width: 4, height: 4,
		spawn: "1,1", seconds: "60", textColor: "#ff000000",
		tilesetXML:        `<tileset firstgid="1" source="../tilesets/mini.tsx"/>`,
		background:        "1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0",
		platforms:         "0,1,0,0,0,1,1,0,0,0,0,0,0,0,0,1",
		ice:               "0,0,0,0,0,1,0,0,0,0,0,0,0,0,0,0",
		sand:              "0,0,0,0,0,0,1,0,0,0,0,0,0,0,0,0",
		edge:              "1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0",
		lvlWall:           "0,0,0,1,0,0,0,0,0,0,0,0,0,0,0,0",
		dynamic:           "0,0,0,0,0,1,0,0,0,0,0,0,0,0,0,0",
		includeBackground: true,
		movingProps:       movingPropsXML(0, 0, 0, 0, 0, 0),
		movingGID:         "1", coinGID: "1", fruitGID: "1", heartGID: "1",
		movingX: 32, movingY: 32, movingW: 16, movingH: 16,
		omitProperties: map[string]bool{},
		omitLayers:     map[string]bool{},
		omitGroups:     map[string]bool{},
	}
}

// buildMiniMapXML renders a complete 4x4 (by default) TMX map that satisfies
// all converter requirements unless the caller mutates the spec.
func buildMiniMapXML(spec miniSpec) string {
	var b strings.Builder
	fmt.Fprintf(&b, `<?xml version="1.0" encoding="UTF-8"?>`+"\n")
	fmt.Fprintf(&b, `<map version="1.11" orientation="orthogonal" renderorder="right-down" width="%d" height="%d" tilewidth="16" tileheight="16" infinite="0">`+"\n", spec.width, spec.height)
	b.WriteString(" <properties>\n")
	writeProp := func(name, typ, value string) {
		if spec.omitProperties[name] {
			return
		}
		if typ != "" {
			fmt.Fprintf(&b, "  <property name=%q type=%q value=%q/>\n", name, typ, value)
		} else {
			fmt.Fprintf(&b, "  <property name=%q value=%q/>\n", name, value)
		}
	}
	writeProp("player_default_position", "", spec.spawn)
	writeProp("seconds", "int", spec.seconds)
	writeProp("text_color", "color", spec.textColor)
	b.WriteString(" </properties>\n")
	if spec.tilesetXML != "" {
		fmt.Fprintf(&b, " %s\n", spec.tilesetXML)
	}
	layerID := 0
	writeLayer := func(name, cells string) {
		if spec.omitLayers[name] {
			return
		}
		layerID++
		fmt.Fprintf(&b, ` <layer id="%d" name=%q width="%d" height="%d"><data encoding="csv">%s</data></layer>`+"\n",
			layerID, name, spec.width, spec.height, cells)
	}
	if spec.includeBackground {
		writeLayer("Background", spec.background)
	}
	writeLayer("Platforms", spec.platforms)
	if spec.includeIce {
		writeLayer("Ice", spec.ice)
	}
	if spec.includeSand {
		writeLayer("Sand", spec.sand)
	}
	writeLayer("Edge", spec.edge)
	writeLayer("Lvl Wall", spec.lvlWall)
	writeLayer("Dynamic Items", spec.dynamic)
	if spec.rawBeforeGroups != "" {
		b.WriteString(spec.rawBeforeGroups)
		b.WriteString("\n")
	}
	groupID := 100
	if !spec.omitGroups["Moving Sprites"] {
		groupID++
		fmt.Fprintf(&b, ` <objectgroup id="%d" name="Moving Sprites">`+"\n", groupID)
		fmt.Fprintf(&b, `  <object id="1" gid="%s" x="%g" y="%g" width="%g" height="%g">`+"\n",
			spec.movingGID, spec.movingX, spec.movingY, spec.movingW, spec.movingH)
		fmt.Fprintf(&b, "   <properties>%s</properties>\n", spec.movingProps)
		b.WriteString("  </object>\n </objectgroup>\n")
	}
	pickupGroup := func(name, gid string, id int, x, y float64) {
		if spec.omitGroups[name] {
			return
		}
		groupID++
		fmt.Fprintf(&b, ` <objectgroup id="%d" name=%q>`+"\n", groupID, name)
		fmt.Fprintf(&b, `  <object id="%d" gid="%s" x="%g" y="%g" width="16" height="16"/>`+"\n", id, gid, x, y)
		b.WriteString(" </objectgroup>\n")
	}
	pickupGroup("Coins", spec.coinGID, 2, 0, 16)
	pickupGroup("Fruits", spec.fruitGID, 3, 0, 32)
	pickupGroup("Hearts", spec.heartGID, 4, 0, 48)
	b.WriteString("</map>\n")
	return b.String()
}

// writeMiniMap writes a mini map to root/maps/<name> and returns its path.
func writeMiniMap(t *testing.T, root, name string, spec miniSpec) string {
	t.Helper()
	writeMiniTileset(t, root)
	path := filepath.Join(root, "maps", name)
	writeTestFile(t, path, []byte(buildMiniMapXML(spec)))
	return path
}

// buildMini converts a mutated mini map from a fresh temp source root.
func buildMini(t *testing.T, mutate func(*miniSpec)) (*mapBuild, *TileMap, error) {
	t.Helper()
	spec := defaultMiniSpec()
	if mutate != nil {
		mutate(&spec)
	}
	root := t.TempDir()
	path := writeMiniMap(t, root, "map_1.tmx", spec)
	tm, err := ParseTileMap(path, root)
	if err != nil {
		return nil, nil, err
	}
	mb, err := buildMap(tm, 1, defaultGameplay(), map[string]*image.NRGBA{})
	return mb, tm, err
}

func mustBuildMini(t *testing.T, mutate func(*miniSpec)) *mapBuild {
	t.Helper()
	mb, _, err := buildMini(t, mutate)
	if err != nil {
		t.Fatalf("buildMini: %v", err)
	}
	return mb
}

// writeFakeSource creates a complete synthetic content-src with 23 mini maps
// and every asset referenced by gameplay config.
func writeFakeSource(t *testing.T) string {
	t.Helper()
	root := t.TempDir()
	writeMiniTileset(t, root)
	for n := 1; n <= levelCount; n++ {
		writeTestFile(t, filepath.Join(root, "maps", fmt.Sprintf("map_%d.tmx", n)),
			[]byte(buildMiniMapXML(defaultMiniSpec())))
	}
	for _, rel := range []string{
		"fonts/PixelOperator8.ttf",
		"fonts/Roboto/Roboto-Bold.ttf",
		"sounds/time_for_adventure.mp3",
		"sounds/jump.wav",
	} {
		writeTestFile(t, filepath.Join(root, filepath.FromSlash(rel)), []byte("dummy "+rel))
	}
	// Cat frames are decoded for their visible-pixel hit boxes, so they must
	// be real 32x32 PNGs (fully opaque here -> a full-frame square hit box).
	for i := 0; i < 32; i++ {
		writeCatSourcePNG(t, filepath.Join(root, "tilesets", "cat", fmt.Sprintf("cat_walk%d.png", i)))
	}
	for i := 0; i < 16; i++ {
		writeCatSourcePNG(t, filepath.Join(root, "tilesets", "cat", fmt.Sprintf("cat_idle%d.png", i)))
	}
	for i := 0; i < 12; i++ {
		writeTestFile(t, filepath.Join(root, "tilesets", "coins", fmt.Sprintf("coin_%d.png", i)), []byte("coin"))
	}
	writeTestFile(t, filepath.Join(root, "misc", "empty.png"), []byte("misc"))
	return root
}
