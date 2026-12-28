package content

import (
	"bytes"
	"compress/gzip"
	"compress/zlib"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/xml"
	"fmt"
	"image"
	_ "image/png"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"unicode"
)

// TileSize is the fixed logical tile size of content format v1.
const TileSize = 16

// GID flag bits defined by the TMX format. The lower 28 bits hold the tile id.
const (
	gidMask           uint32 = 0x0FFFFFFF
	gidFlipHorizontal uint32 = 0x80000000
	gidFlipVertical   uint32 = 0x40000000
	gidFlipDiagonal   uint32 = 0x20000000
	gidHexRotate      uint32 = 0x10000000
)

// region is a tile rectangle in tileset image pixels.
type region struct {
	X, Y, W, H int
}

func (r region) array() [4]int { return [4]int{r.X, r.Y, r.W, r.H} }

// Tileset is a resolved (external or embedded) tileset with a file image.
type Tileset struct {
	FirstGID       int
	Name           string
	TileWidth      int
	TileHeight     int
	TileCount      int
	Columns        int
	Margin         int
	Spacing        int
	ImagePath      string // absolute filesystem path
	ImageRel       string // slash-separated path relative to the source root
	DefinitionPath string // absolute path of the TSX or TMX that declared it
	External       bool
}

// MapLayer is one <layer> of a map, with decoded GIDs.
type MapLayer struct {
	Index   int // position among all <layer> elements in XML order (0-based)
	ID      int
	Name    string
	Width   int
	Height  int
	Opacity float64
	Tint    [4]int
	Visible bool
	GIDs    []uint32
}

// MapObject is one <object> from an <objectgroup>.
type MapObject struct {
	ID         int
	Name       string
	GID        uint32
	HasGID     bool
	X, Y       float64
	Width      float64
	Height     float64
	Properties map[string]string
}

// ObjectGroup is one <objectgroup> of a map, preserving XML order.
type ObjectGroup struct {
	Name    string
	Objects []MapObject
}

// TileMap is a fully parsed TMX map.
type TileMap struct {
	Path        string // absolute path
	Name        string // file name, e.g. map_1.tmx
	SHA256      string
	Width       int
	Height      int
	TileWidth   int
	TileHeight  int
	Properties  map[string]string
	Tilesets    []Tileset // sorted by FirstGID
	Layers      []MapLayer
	ObjectGroup []ObjectGroup
}

func (m *TileMap) layerByName(name string) *MapLayer {
	for i := range m.Layers {
		if m.Layers[i].Name == name {
			return &m.Layers[i]
		}
	}
	return nil
}

func (m *TileMap) groupByName(name string) *ObjectGroup {
	for i := range m.ObjectGroup {
		if m.ObjectGroup[i].Name == name {
			return &m.ObjectGroup[i]
		}
	}
	return nil
}

// resolveGID maps a raw GID (possibly carrying flip flags) to its tileset and
// image region. The second result is true for an empty tile (gid 0).
func (m *TileMap) resolveGID(gid uint32) (Tileset, region, bool, error) {
	if gid&gidHexRotate != 0 {
		return Tileset{}, region{}, false, fmt.Errorf("unsupported hexagonal rotation flag in gid %d", gid)
	}
	local := gid & gidMask
	if local == 0 {
		return Tileset{}, region{}, true, nil
	}
	// Tilesets are sorted by FirstGID; find the last one whose first id fits.
	i := sort.Search(len(m.Tilesets), func(i int) bool {
		return uint32(m.Tilesets[i].FirstGID) > local
	}) - 1
	if i < 0 {
		return Tileset{}, region{}, false, fmt.Errorf("gid %d does not belong to any tileset", local)
	}
	ts := m.Tilesets[i]
	index := int(local) - ts.FirstGID
	if index < 0 || index >= ts.TileCount {
		return Tileset{}, region{}, false, fmt.Errorf(
			"gid %d is outside tileset %q (firstgid %d, tilecount %d)",
			local, ts.Name, ts.FirstGID, ts.TileCount)
	}
	col := index % ts.Columns
	row := index / ts.Columns
	r := region{
		X: ts.Margin + col*(ts.TileWidth+ts.Spacing),
		Y: ts.Margin + row*(ts.TileHeight+ts.Spacing),
		W: ts.TileWidth,
		H: ts.TileHeight,
	}
	return ts, r, false, nil
}

// --- XML shapes -------------------------------------------------------------

type xmlProperty struct {
	Name  string `xml:"name,attr"`
	Type  string `xml:"type,attr"`
	Value string `xml:"value,attr"`
	Text  string `xml:",chardata"`
}

type xmlImage struct {
	Source string `xml:"source,attr"`
	Width  int    `xml:"width,attr"`
	Height int    `xml:"height,attr"`
}

type xmlTileset struct {
	XMLName    xml.Name      `xml:"tileset"`
	FirstGID   int           `xml:"firstgid,attr"`
	Source     string        `xml:"source,attr"`
	Name       string        `xml:"name,attr"`
	TileWidth  int           `xml:"tilewidth,attr"`
	TileHeight int           `xml:"tileheight,attr"`
	TileCount  int           `xml:"tilecount,attr"`
	Columns    int           `xml:"columns,attr"`
	Margin     int           `xml:"margin,attr"`
	Spacing    int           `xml:"spacing,attr"`
	Image      *xmlImage     `xml:"image"`
	Properties []xmlProperty `xml:"properties>property"`
}

type xmlLayerData struct {
	Encoding    string        `xml:"encoding,attr"`
	Compression string        `xml:"compression,attr"`
	Text        string        `xml:",chardata"`
	Tiles       []xmlDataTile `xml:"tile"`
}

type xmlDataTile struct {
	GID string `xml:"gid,attr"`
}

type xmlLayer struct {
	ID        int          `xml:"id,attr"`
	Name      string       `xml:"name,attr"`
	Width     int          `xml:"width,attr"`
	Height    int          `xml:"height,attr"`
	Opacity   string       `xml:"opacity,attr"`
	TintColor string       `xml:"tintcolor,attr"`
	Visible   string       `xml:"visible,attr"`
	Data      xmlLayerData `xml:"data"`
}

type xmlObject struct {
	ID         int           `xml:"id,attr"`
	Name       string        `xml:"name,attr"`
	GID        string        `xml:"gid,attr"`
	X          float64       `xml:"x,attr"`
	Y          float64       `xml:"y,attr"`
	Width      float64       `xml:"width,attr"`
	Height     float64       `xml:"height,attr"`
	Properties []xmlProperty `xml:"properties>property"`
}

type xmlObjectGroup struct {
	ID      int         `xml:"id,attr"`
	Name    string      `xml:"name,attr"`
	Objects []xmlObject `xml:"object"`
}

type xmlMap struct {
	XMLName      xml.Name         `xml:"map"`
	Orientation  string           `xml:"orientation,attr"`
	RenderOrder  string           `xml:"renderorder,attr"`
	Width        int              `xml:"width,attr"`
	Height       int              `xml:"height,attr"`
	TileWidth    int              `xml:"tilewidth,attr"`
	TileHeight   int              `xml:"tileheight,attr"`
	Infinite     int              `xml:"infinite,attr"`
	Properties   []xmlProperty    `xml:"properties>property"`
	Tilesets     []xmlTileset     `xml:"tileset"`
	Layers       []xmlLayer       `xml:"layer"`
	ObjectGroups []xmlObjectGroup `xml:"objectgroup"`
}

func xmlProperties(props []xmlProperty) map[string]string {
	out := make(map[string]string, len(props))
	for _, p := range props {
		value := p.Value
		if value == "" && p.Type != "color" {
			if text := strings.TrimSpace(p.Text); text != "" {
				value = text
			}
		}
		out[p.Name] = value
	}
	return out
}

func decodeXMLFile(path string, target any) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	if err := xml.Unmarshal(data, target); err != nil {
		return fmt.Errorf("parse XML: %w", err)
	}
	return nil
}

// ParseTileMap loads a TMX map and all of its tilesets. Paths inside the TMX
// and its TSX files are resolved relative to the file that declares them.
func ParseTileMap(path, sourceRoot string) (*TileMap, error) {
	absPath, err := filepath.Abs(path)
	if err != nil {
		return nil, err
	}
	absRoot, err := filepath.Abs(sourceRoot)
	if err != nil {
		return nil, err
	}
	data, err := os.ReadFile(absPath)
	if err != nil {
		return nil, fmt.Errorf("map %s: %w", filepath.Base(absPath), err)
	}
	name := filepath.Base(absPath)
	var xm xmlMap
	if err := xml.Unmarshal(data, &xm); err != nil {
		return nil, fmt.Errorf("map %s: parse XML: %w", name, err)
	}
	if xm.Orientation != "orthogonal" {
		return nil, fmt.Errorf("map %s: unsupported orientation %q (only orthogonal)", name, xm.Orientation)
	}
	if xm.Infinite != 0 {
		return nil, fmt.Errorf("map %s: infinite maps are not supported", name)
	}
	if xm.Width <= 0 || xm.Height <= 0 {
		return nil, fmt.Errorf("map %s: invalid size %dx%d", name, xm.Width, xm.Height)
	}
	if xm.TileWidth != TileSize || xm.TileHeight != TileSize {
		return nil, fmt.Errorf("map %s: tile size %dx%d is not supported (expected %dx%d)",
			name, xm.TileWidth, xm.TileHeight, TileSize, TileSize)
	}
	sum := sha256.Sum256(data)
	m := &TileMap{
		Path:       absPath,
		Name:       name,
		SHA256:     hex.EncodeToString(sum[:]),
		Width:      xm.Width,
		Height:     xm.Height,
		TileWidth:  xm.TileWidth,
		TileHeight: xm.TileHeight,
		Properties: xmlProperties(xm.Properties),
	}

	// Tilesets: external (`source`) or embedded.
	for i, te := range xm.Tilesets {
		ts, err := loadTileset(te, absPath, absRoot)
		if err != nil {
			return nil, fmt.Errorf("map %s: tileset #%d: %w", name, i, err)
		}
		m.Tilesets = append(m.Tilesets, ts)
	}
	sort.SliceStable(m.Tilesets, func(i, j int) bool {
		return m.Tilesets[i].FirstGID < m.Tilesets[j].FirstGID
	})
	for i := 1; i < len(m.Tilesets); i++ {
		prev := m.Tilesets[i-1]
		cur := m.Tilesets[i]
		if cur.FirstGID < prev.FirstGID+prev.TileCount {
			return nil, fmt.Errorf("map %s: tileset %q (firstgid %d, tilecount %d) overlaps tileset %q (firstgid %d)",
				name, prev.Name, prev.FirstGID, prev.TileCount, cur.Name, cur.FirstGID)
		}
	}

	// Tile layers.
	seenLayers := make(map[string]bool, len(xm.Layers))
	for idx, xl := range xm.Layers {
		if xl.Name == "" {
			return nil, fmt.Errorf("map %s: layer #%d has no name", name, idx)
		}
		if seenLayers[xl.Name] {
			return nil, fmt.Errorf("map %s: duplicate layer %q", name, xl.Name)
		}
		seenLayers[xl.Name] = true
		w, h := xl.Width, xl.Height
		if w == 0 {
			w = xm.Width
		}
		if h == 0 {
			h = xm.Height
		}
		if w != xm.Width || h != xm.Height {
			return nil, fmt.Errorf("map %s: layer %q has size %dx%d, expected %dx%d",
				name, xl.Name, w, h, xm.Width, xm.Height)
		}
		opacity := 1.0
		if strings.TrimSpace(xl.Opacity) != "" {
			opacity, err = strconv.ParseFloat(strings.TrimSpace(xl.Opacity), 64)
			if err != nil || opacity < 0 || opacity > 1 {
				return nil, fmt.Errorf("map %s: layer %q has invalid opacity %q", name, xl.Name, xl.Opacity)
			}
		}
		tint := [4]int{255, 255, 255, 255}
		if strings.TrimSpace(xl.TintColor) != "" {
			tint, err = parseColor(xl.TintColor)
			if err != nil {
				return nil, fmt.Errorf("map %s: layer %q has invalid tintcolor: %w", name, xl.Name, err)
			}
		}
		visible := true
		if strings.TrimSpace(xl.Visible) != "" {
			visible = strings.TrimSpace(xl.Visible) != "0"
		}
		gids, err := decodeLayerData(xl.Data, w, h)
		if err != nil {
			return nil, fmt.Errorf("map %s: layer %q: %w", name, xl.Name, err)
		}
		m.Layers = append(m.Layers, MapLayer{
			Index:   idx,
			ID:      xl.ID,
			Name:    xl.Name,
			Width:   w,
			Height:  h,
			Opacity: opacity,
			Tint:    tint,
			Visible: visible,
			GIDs:    gids,
		})
	}

	// Object groups (order of objects inside each group is preserved).
	seenGroups := make(map[string]bool, len(xm.ObjectGroups))
	for _, xg := range xm.ObjectGroups {
		if xg.Name == "" {
			return nil, fmt.Errorf("map %s: object group has no name", name)
		}
		if seenGroups[xg.Name] {
			return nil, fmt.Errorf("map %s: duplicate object group %q", name, xg.Name)
		}
		seenGroups[xg.Name] = true
		group := ObjectGroup{Name: xg.Name, Objects: make([]MapObject, 0, len(xg.Objects))}
		for _, xo := range xg.Objects {
			obj := MapObject{
				ID:         xo.ID,
				Name:       xo.Name,
				X:          xo.X,
				Y:          xo.Y,
				Width:      xo.Width,
				Height:     xo.Height,
				Properties: xmlProperties(xo.Properties),
			}
			if strings.TrimSpace(xo.GID) != "" {
				v, err := strconv.ParseUint(strings.TrimSpace(xo.GID), 10, 32)
				if err != nil {
					return nil, fmt.Errorf("map %s: object %d in %q has invalid gid %q", name, xo.ID, xg.Name, xo.GID)
				}
				obj.GID = uint32(v)
				obj.HasGID = true
			}
			group.Objects = append(group.Objects, obj)
		}
		m.ObjectGroup = append(m.ObjectGroup, group)
	}
	return m, nil
}

func loadTileset(te xmlTileset, declaringFile, absRoot string) (Tileset, error) {
	firstGID := te.FirstGID
	if firstGID < 1 {
		return Tileset{}, fmt.Errorf("missing or invalid firstgid %d for tileset %q", firstGID, te.Name)
	}
	ts := Tileset{FirstGID: firstGID, External: te.Source != ""}
	definitionPath := declaringFile
	if ts.External {
		definitionPath = resolveRelative(declaringFile, te.Source)
		var ext xmlTileset
		if err := decodeXMLFile(definitionPath, &ext); err != nil {
			return Tileset{}, fmt.Errorf("tileset %q: %w", te.Source, err)
		}
		te = ext
	}
	ts.Name = te.Name
	if ts.Name == "" {
		return Tileset{}, fmt.Errorf("tileset at firstgid %d has no name", ts.FirstGID)
	}
	if te.TileWidth != TileSize || te.TileHeight != TileSize {
		return Tileset{}, fmt.Errorf("tileset %q: tile size %dx%d is not supported (expected %dx%d)",
			ts.Name, te.TileWidth, te.TileHeight, TileSize, TileSize)
	}
	ts.TileWidth = te.TileWidth
	ts.TileHeight = te.TileHeight
	ts.Margin = te.Margin
	ts.Spacing = te.Spacing
	ts.DefinitionPath = definitionPath
	if te.Image == nil || strings.TrimSpace(te.Image.Source) == "" {
		return Tileset{}, fmt.Errorf("tileset %q: missing <image> (image collections are not supported)", ts.Name)
	}
	imgPath := resolveRelative(definitionPath, te.Image.Source)
	absImage, err := filepath.Abs(imgPath)
	if err != nil {
		return Tileset{}, fmt.Errorf("tileset %q: image %q: %w", ts.Name, te.Image.Source, err)
	}
	rel, err := filepath.Rel(absRoot, absImage)
	if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return Tileset{}, fmt.Errorf("tileset %q: image %q lies outside the content source root", ts.Name, te.Image.Source)
	}
	file, err := os.Open(absImage)
	if err != nil {
		return Tileset{}, fmt.Errorf("tileset %q: image %q: %w", ts.Name, te.Image.Source, err)
	}
	cfg, _, err := image.DecodeConfig(file)
	_ = file.Close()
	if err != nil {
		return Tileset{}, fmt.Errorf("tileset %q: image %q: %w", ts.Name, te.Image.Source, err)
	}
	if cfg.Width <= 0 || cfg.Height <= 0 {
		return Tileset{}, fmt.Errorf("tileset %q: image %q has invalid dimensions", ts.Name, te.Image.Source)
	}
	ts.ImagePath = absImage
	ts.ImageRel = filepath.ToSlash(rel)
	cols := te.Columns
	if cols <= 0 {
		cols = (cfg.Width - 2*ts.Margin + ts.Spacing) / (ts.TileWidth + ts.Spacing)
	}
	if cols <= 0 {
		return Tileset{}, fmt.Errorf("tileset %q: cannot determine columns for image %dx%d", ts.Name, cfg.Width, cfg.Height)
	}
	ts.Columns = cols
	count := te.TileCount
	if count <= 0 {
		rows := (cfg.Height - 2*ts.Margin + ts.Spacing) / (ts.TileHeight + ts.Spacing)
		count = cols * rows
	}
	if count <= 0 {
		return Tileset{}, fmt.Errorf("tileset %q: tilecount is not positive", ts.Name)
	}
	ts.TileCount = count
	if ts.TileCount > 0x0FFFFFFF {
		return Tileset{}, fmt.Errorf("tileset %q: tilecount %d is too large", ts.Name, ts.TileCount)
	}
	return ts, nil
}

func resolveRelative(declaringFile, ref string) string {
	ref = filepath.FromSlash(ref)
	if filepath.IsAbs(ref) {
		return filepath.Clean(ref)
	}
	return filepath.Clean(filepath.Join(filepath.Dir(declaringFile), ref))
}

func decodeLayerData(d xmlLayerData, width, height int) ([]uint32, error) {
	want := width * height
	encoding := strings.ToLower(strings.TrimSpace(d.Encoding))
	compression := strings.ToLower(strings.TrimSpace(d.Compression))
	if encoding == "" {
		if len(d.Tiles) == 0 {
			return nil, fmt.Errorf("layer data has no tiles")
		}
		gids := make([]uint32, 0, len(d.Tiles))
		for _, t := range d.Tiles {
			var gid uint32
			if strings.TrimSpace(t.GID) != "" {
				v, err := strconv.ParseUint(strings.TrimSpace(t.GID), 10, 32)
				if err != nil {
					return nil, fmt.Errorf("invalid tile gid %q", t.GID)
				}
				gid = uint32(v)
			}
			gids = append(gids, gid)
		}
		if len(gids) != want {
			return nil, fmt.Errorf("layer data has %d tiles, expected %d", len(gids), want)
		}
		return gids, nil
	}
	if encoding == "csv" {
		if compression != "" {
			return nil, fmt.Errorf("unsupported CSV compression %q", d.Compression)
		}
		gids := make([]uint32, 0, want)
		for _, field := range strings.Split(d.Text, ",") {
			field = strings.TrimSpace(field)
			if field == "" {
				continue
			}
			v, err := strconv.ParseUint(field, 10, 32)
			if err != nil {
				return nil, fmt.Errorf("invalid CSV tile id %q", field)
			}
			gids = append(gids, uint32(v))
		}
		if len(gids) != want {
			return nil, fmt.Errorf("CSV layer data has %d tiles, expected %d", len(gids), want)
		}
		return gids, nil
	}
	if encoding != "base64" {
		return nil, fmt.Errorf("unsupported layer data encoding %q", d.Encoding)
	}
	clean := strings.Map(func(r rune) rune {
		if unicode.IsSpace(r) {
			return -1
		}
		return r
	}, d.Text)
	raw, err := base64.StdEncoding.DecodeString(clean)
	if err != nil {
		return nil, fmt.Errorf("invalid base64 layer data: %w", err)
	}
	switch compression {
	case "":
	case "zlib":
		zr, err := zlib.NewReader(bytes.NewReader(raw))
		if err != nil {
			return nil, fmt.Errorf("invalid zlib layer data: %w", err)
		}
		raw, err = io.ReadAll(zr)
		closeErr := zr.Close()
		if err != nil {
			return nil, fmt.Errorf("invalid zlib layer data: %w", err)
		}
		if closeErr != nil {
			return nil, fmt.Errorf("invalid zlib layer data: %w", closeErr)
		}
	case "gzip":
		gr, err := gzip.NewReader(bytes.NewReader(raw))
		if err != nil {
			return nil, fmt.Errorf("invalid gzip layer data: %w", err)
		}
		raw, err = io.ReadAll(gr)
		closeErr := gr.Close()
		if err != nil {
			return nil, fmt.Errorf("invalid gzip layer data: %w", err)
		}
		if closeErr != nil {
			return nil, fmt.Errorf("invalid gzip layer data: %w", closeErr)
		}
	default:
		return nil, fmt.Errorf("unsupported layer data compression %q", d.Compression)
	}
	if len(raw) != want*4 {
		return nil, fmt.Errorf("layer data has %d bytes, expected %d", len(raw), want*4)
	}
	gids := make([]uint32, want)
	for i := range gids {
		gids[i] = binary.LittleEndian.Uint32(raw[i*4:])
	}
	return gids, nil
}

// parseColor parses a Tiled color string. Tiled writes #RRGGBB or #AARRGGBB.
func parseColor(raw string) ([4]int, error) {
	var out [4]int
	s := strings.TrimSpace(raw)
	if !strings.HasPrefix(s, "#") {
		return out, fmt.Errorf("color %q must start with '#'", raw)
	}
	hexPart := s[1:]
	switch len(hexPart) {
	case 6:
		v, err := strconv.ParseUint(hexPart, 16, 32)
		if err != nil {
			return out, fmt.Errorf("invalid color %q", raw)
		}
		return [4]int{int(v >> 16 & 0xff), int(v >> 8 & 0xff), int(v & 0xff), 255}, nil
	case 8:
		v, err := strconv.ParseUint(hexPart, 16, 32)
		if err != nil {
			return out, fmt.Errorf("invalid color %q", raw)
		}
		// #AARRGGBB
		return [4]int{int(v >> 16 & 0xff), int(v >> 8 & 0xff), int(v & 0xff), int(v >> 24 & 0xff)}, nil
	default:
		return out, fmt.Errorf("invalid color %q", raw)
	}
}
