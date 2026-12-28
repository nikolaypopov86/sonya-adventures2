package content

import (
	"encoding/json"
	"fmt"
	"image"
	"io/fs"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"unicode"
)

const (
	formatVersion = 1
	levelCount    = 23
)

// --- Output JSON model (content-format §2-§4) --------------------------------

type Point struct {
	X float64 `json:"x"`
	Y float64 `json:"y"`
}

type Sprite struct {
	Texture string `json:"texture"`
	Region  [4]int `json:"region"`
}

type RenderLayer struct {
	Name    string  `json:"name"`
	Order   int     `json:"order"`
	Texture string  `json:"texture"`
	Opacity float64 `json:"opacity"`
	Tint    [4]int  `json:"tint"`
}

// CollisionShape is one visible-pixel tile collider: a convex polygon in
// absolute level pixels (Godot Y down) plus its axis-aligned bounding box.
// Collision is built per tile cell from the Arcade "simple" alpha hit box of
// the rendered tile (see hitbox.go), so transparent tile pixels never block
// the player. Cells with a fully transparent tile are omitted.
type CollisionShape struct {
	Class    string       `json:"class"`
	Material string       `json:"material"`
	X        float64      `json:"x"`
	Y        float64      `json:"y"`
	W        float64      `json:"w"`
	H        float64      `json:"h"`
	Points   [][2]float64 `json:"points"`
}

type Pickup struct {
	ID     int     `json:"id"`
	X      float64 `json:"x"`
	Y      float64 `json:"y"`
	Sprite Sprite  `json:"sprite"`
}

type PickupSet struct {
	Coins  []Pickup `json:"coins"`
	Fruits []Pickup `json:"fruits"`
	Hearts []Pickup `json:"hearts"`
}

type Bounds struct {
	Left   *float64 `json:"left"`
	Right  *float64 `json:"right"`
	Top    *float64 `json:"top"`
	Bottom *float64 `json:"bottom"`
}

type MovingPlatform struct {
	ID     int          `json:"id"`
	X      float64      `json:"x"`
	Y      float64      `json:"y"`
	W      float64      `json:"w"`
	H      float64      `json:"h"`
	VX     float64      `json:"vx"`
	VY     float64      `json:"vy"`
	Static bool         `json:"static"`
	Bounds Bounds       `json:"bounds"`
	Sprite Sprite       `json:"sprite"`
	Hitbox [][2]float64 `json:"hitbox"` // visible tile polygon relative to the sprite centre
}

type DynamicItem struct {
	ID     int          `json:"id"`
	X      float64      `json:"x"`
	Y      float64      `json:"y"`
	W      float64      `json:"w"`
	H      float64      `json:"h"`
	Sprite Sprite       `json:"sprite"`
	Hitbox [][2]float64 `json:"hitbox"` // visible tile polygon relative to the item centre
}

type Level struct {
	FormatVersion   int              `json:"format_version"`
	Number          int              `json:"number"`
	Width           int              `json:"width"`
	Height          int              `json:"height"`
	TileSize        int              `json:"tile_size"`
	WidthPx         int              `json:"width_px"`
	HeightPx        int              `json:"height_px"`
	TimerSeconds    float64          `json:"timer_seconds"`
	TextColor       [4]int           `json:"text_color"`
	HasWall         bool             `json:"has_wall"`
	Spawn           Point            `json:"spawn"`
	EndX            float64          `json:"end_x"`
	FallY           float64          `json:"fall_y"`
	MinimapTexture  string           `json:"minimap_texture"`
	RenderLayers    []RenderLayer    `json:"render_layers"`
	Collision       []CollisionShape `json:"collision"`
	Pickups         PickupSet        `json:"pickups"`
	MovingPlatforms []MovingPlatform `json:"moving_platforms"`
	DynamicItems    []DynamicItem    `json:"dynamic_items"`
}

type ManifestSource struct {
	Commit string `json:"commit"`
	Branch string `json:"branch"`
	Data   string `json:"data"`
}

type ManifestLevel struct {
	Number       int     `json:"number"`
	File         string  `json:"file"`
	Width        int     `json:"width"`
	Height       int     `json:"height"`
	TimerSeconds float64 `json:"timer_seconds"`
	CoinsTotal   int     `json:"coins_total"`
	FruitsTotal  int     `json:"fruits_total"`
	HeartsTotal  int     `json:"hearts_total"`
	HasWall      bool    `json:"has_wall"`
	NextLevel    int     `json:"next_level"`
	WallCells    int     `json:"wall_cells"`
	SourceSHA256 string  `json:"source_sha256"`
}

// Manifest is godot/content/manifest.json and also the runtime manifest
// returned by LoadManifest / EmbeddedManifest (it implements game.Manifest).
type Manifest struct {
	FormatVersion int             `json:"format_version"`
	Source        ManifestSource  `json:"source"`
	TileSize      int             `json:"tile_size"`
	Levels        []ManifestLevel `json:"levels"`
}

// --- Collision classes -------------------------------------------------------

const (
	classNone byte = iota
	classSolid
	classSand
	classIce
	classEdge
	classLvlWall
)

type collisionLayer struct {
	class byte
	gids  []uint32
}

func classAttributes(class byte) (name, material string, ok bool) {
	switch class {
	case classSolid:
		return "solid", "normal", true
	case classSand:
		return "sand", "sand", true
	case classIce:
		return "ice", "ice", true
	case classEdge:
		return "edge", "normal", true
	case classLvlWall:
		return "lvl_wall", "normal", true
	default:
		return "", "", false
	}
}

// collisionCell is the effective collision tile of one map cell: the class
// that wins the layer priority and the raw GID of the tile that provides it.
type collisionCell struct {
	class byte
	gid   uint32
}

// buildCollisionCells writes one class and GID per cell, applying layers in
// increasing priority order (solid < sand < ice < edge < lvl_wall). Later
// layers override earlier ones exactly as required by content-format §4.2.
func buildCollisionCells(width, height int, layers []collisionLayer) []collisionCell {
	cells := make([]collisionCell, width*height)
	for _, layer := range layers {
		if layer.class == classNone {
			continue
		}
		for i := 0; i < len(cells) && i < len(layer.gids); i++ {
			if layer.gids[i]&gidMask != 0 {
				cells[i] = collisionCell{class: layer.class, gid: layer.gids[i]}
			}
		}
	}
	return cells
}

// buildCollisionShapes emits one convex polygon per cell with a visible tile:
// the Arcade "simple" alpha hit box of that tile (transparent margins and
// corners are excluded), placed in absolute level coordinates. Fully
// transparent tiles produce no collider. Output is deterministic (row-major).
func buildCollisionShapes(m *TileMap, cells []collisionCell, cache map[string]*image.NRGBA) ([]CollisionShape, error) {
	shapes := make([]CollisionShape, 0)
	for row := 0; row < m.Height; row++ {
		for col := 0; col < m.Width; col++ {
			cell := cells[row*m.Width+col]
			if cell.class == classNone {
				continue
			}
			name, material, ok := classAttributes(cell.class)
			if !ok {
				continue
			}
			points, err := tileHitBox(m, cell.gid, cache)
			if err != nil {
				return nil, fmt.Errorf("map %s: collision cell (%d,%d): %w", m.Name, col, row, err)
			}
			if len(points) < 3 {
				continue // the tile image is fully transparent: no collision
			}
			cx := (float64(col) + 0.5) * TileSize
			cy := (float64(row) + 0.5) * TileSize
			abs := make([][2]float64, len(points))
			minX, minY := math.Inf(1), math.Inf(1)
			maxX, maxY := math.Inf(-1), math.Inf(-1)
			for i, p := range points {
				x, y := cx+p[0], cy+p[1]
				abs[i] = [2]float64{x, y}
				minX = math.Min(minX, x)
				minY = math.Min(minY, y)
				maxX = math.Max(maxX, x)
				maxY = math.Max(maxY, y)
			}
			shapes = append(shapes, CollisionShape{
				Class:    name,
				Material: material,
				X:        minX,
				Y:        minY,
				W:        maxX - minX,
				H:        maxY - minY,
				Points:   abs,
			})
		}
	}
	return shapes, nil
}

// --- Validation helpers ------------------------------------------------------

func requireLayer(m *TileMap, name string) (*MapLayer, error) {
	if layer := m.layerByName(name); layer != nil {
		return layer, nil
	}
	if m.groupByName(name) != nil {
		return nil, fmt.Errorf("map %s: %q must be a tile layer, found object group", m.Name, name)
	}
	return nil, fmt.Errorf("map %s: missing required layer %q", m.Name, name)
}

func requireGroup(m *TileMap, name string) (*ObjectGroup, error) {
	if group := m.groupByName(name); group != nil {
		return group, nil
	}
	if m.layerByName(name) != nil {
		return nil, fmt.Errorf("map %s: %q must be an object group, found tile layer", m.Name, name)
	}
	return nil, fmt.Errorf("map %s: missing required object group %q", m.Name, name)
}

func parseSpawn(m *TileMap) (Point, error) {
	raw, ok := m.Properties["player_default_position"]
	if !ok || strings.TrimSpace(raw) == "" {
		return Point{}, fmt.Errorf("map %s: missing required property %q", m.Name, "player_default_position")
	}
	parts := strings.Split(raw, ",")
	if len(parts) != 2 {
		return Point{}, fmt.Errorf("map %s: property %q must have the form 'x,y', got %q", m.Name, "player_default_position", raw)
	}
	gx, err := strconv.Atoi(strings.TrimSpace(parts[0]))
	if err != nil {
		return Point{}, fmt.Errorf("map %s: property %q has invalid x in %q", m.Name, "player_default_position", raw)
	}
	gy, err := strconv.Atoi(strings.TrimSpace(parts[1]))
	if err != nil {
		return Point{}, fmt.Errorf("map %s: property %q has invalid y in %q", m.Name, "player_default_position", raw)
	}
	if gx < 0 || gx >= m.Width || gy < 0 || gy >= m.Height {
		return Point{}, fmt.Errorf("map %s: spawn cell (%d,%d) is outside the map %dx%d", m.Name, gx, gy, m.Width, m.Height)
	}
	heightPx := float64(m.Height * TileSize)
	return Point{
		X: (float64(gx) + 0.5) * TileSize,
		Y: heightPx - (float64(gy)+0.5)*TileSize,
	}, nil
}

func parseSeconds(m *TileMap) (float64, error) {
	raw, ok := m.Properties["seconds"]
	if !ok || strings.TrimSpace(raw) == "" {
		return 0, fmt.Errorf("map %s: missing required property %q", m.Name, "seconds")
	}
	value, err := strconv.ParseFloat(strings.TrimSpace(raw), 64)
	if err != nil || math.IsNaN(value) || math.IsInf(value, 0) || value <= 0 {
		return 0, fmt.Errorf("map %s: property %q must be a positive number, got %q", m.Name, "seconds", raw)
	}
	return value, nil
}

func parseTextColor(m *TileMap) ([4]int, error) {
	raw, ok := m.Properties["text_color"]
	if !ok || strings.TrimSpace(raw) == "" {
		return [4]int{}, fmt.Errorf("map %s: missing required property %q", m.Name, "text_color")
	}
	color, err := parseColor(raw)
	if err != nil {
		return [4]int{}, fmt.Errorf("map %s: property %q: %w", m.Name, "text_color", err)
	}
	return color, nil
}

func stripWhitespace(s string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsSpace(r) {
			return -1
		}
		return r
	}, s)
}

func assetURI(rel string) string {
	return "res://assets/" + rel
}

func spriteForObject(m *TileMap, obj MapObject, where string) (Sprite, error) {
	if !obj.HasGID {
		return Sprite{}, fmt.Errorf("%s: object %d has no gid", where, obj.ID)
	}
	ts, rg, empty, err := m.resolveGID(obj.GID)
	if err != nil {
		return Sprite{}, fmt.Errorf("%s: object %d: %w", where, obj.ID, err)
	}
	if empty {
		return Sprite{}, fmt.Errorf("%s: object %d has an empty gid", where, obj.ID)
	}
	return Sprite{Texture: assetURI(ts.ImageRel), Region: rg.array()}, nil
}

// --- Level building ----------------------------------------------------------

type mapBuild struct {
	level      Level
	layerPNGs  map[string][]byte
	minimapPNG []byte
	wallCells  int
}

// buildMap validates and converts one parsed TMX map.
func buildMap(m *TileMap, number int, gp Gameplay, cache map[string]*image.NRGBA) (*mapBuild, error) {
	platforms, err := requireLayer(m, "Platforms")
	if err != nil {
		return nil, err
	}
	edge, err := requireLayer(m, "Edge")
	if err != nil {
		return nil, err
	}
	lvlWall, err := requireLayer(m, "Lvl Wall")
	if err != nil {
		return nil, err
	}
	dynamicLayer, err := requireLayer(m, "Dynamic Items")
	if err != nil {
		return nil, err
	}
	for _, optional := range []string{"Ice", "Sand"} {
		if m.groupByName(optional) != nil {
			return nil, fmt.Errorf("map %s: %q must be a tile layer, found object group", m.Name, optional)
		}
	}
	iceLayer := m.layerByName("Ice")
	sandLayer := m.layerByName("Sand")
	movingGroup, err := requireGroup(m, "Moving Sprites")
	if err != nil {
		return nil, err
	}
	coinsGroup, err := requireGroup(m, "Coins")
	if err != nil {
		return nil, err
	}
	fruitsGroup, err := requireGroup(m, "Fruits")
	if err != nil {
		return nil, err
	}
	heartsGroup, err := requireGroup(m, "Hearts")
	if err != nil {
		return nil, err
	}
	for _, ts := range m.Tilesets {
		if !strings.HasPrefix(ts.ImageRel, "tilesets/") {
			return nil, fmt.Errorf("map %s: tileset %q image %q is outside the asset tilesets directory", m.Name, ts.Name, ts.ImageRel)
		}
	}
	spawn, err := parseSpawn(m)
	if err != nil {
		return nil, err
	}
	timer, err := parseSeconds(m)
	if err != nil {
		return nil, err
	}
	textColor, err := parseTextColor(m)
	if err != nil {
		return nil, err
	}

	widthPx := m.Width * TileSize
	heightPx := m.Height * TileSize

	// Render layers: every <layer> except Dynamic Items, in XML order.
	renderLayers := make([]RenderLayer, 0, len(m.Layers))
	layerPNGs := make(map[string][]byte, len(m.Layers))
	for i := range m.Layers {
		layer := &m.Layers[i]
		if layer.Name == "Dynamic Items" {
			continue
		}
		img, err := bakeLayer(m, layer, cache)
		if err != nil {
			return nil, fmt.Errorf("map %s: %w", m.Name, err)
		}
		data, err := encodePNG(img)
		if err != nil {
			return nil, fmt.Errorf("map %s: layer %q: %w", m.Name, layer.Name, err)
		}
		fileName := fmt.Sprintf("%02d_%s.png", layer.Index+1, stripWhitespace(layer.Name))
		layerPNGs[fileName] = data
		renderLayers = append(renderLayers, RenderLayer{
			Name:    layer.Name,
			Order:   len(renderLayers),
			Texture: fmt.Sprintf("res://content/layers/map_%02d/%s", number, fileName),
			Opacity: layer.Opacity,
			Tint:    layer.Tint,
		})
	}

	// Collision: effective class per cell by the priority from §4.2, then one
	// visible-pixel polygon per tile (Arcade simple hit box) instead of full
	// 16x16 cells: transparent tile pixels (e.g. the thin 16x9 platforms) must
	// not block the player.
	inputs := make([]collisionLayer, 0, 5)
	inputs = append(inputs, collisionLayer{class: classSolid, gids: platforms.GIDs})
	if sandLayer != nil {
		inputs = append(inputs, collisionLayer{class: classSand, gids: sandLayer.GIDs})
	}
	if iceLayer != nil {
		inputs = append(inputs, collisionLayer{class: classIce, gids: iceLayer.GIDs})
	}
	inputs = append(inputs, collisionLayer{class: classEdge, gids: edge.GIDs})
	inputs = append(inputs, collisionLayer{class: classLvlWall, gids: lvlWall.GIDs})
	cells := buildCollisionCells(m.Width, m.Height, inputs)
	collision, err := buildCollisionShapes(m, cells, cache)
	if err != nil {
		return nil, err
	}

	coins, err := buildPickups(m, coinsGroup, "Coins")
	if err != nil {
		return nil, err
	}
	fruits, err := buildPickups(m, fruitsGroup, "Fruits")
	if err != nil {
		return nil, err
	}
	hearts, err := buildPickups(m, heartsGroup, "Hearts")
	if err != nil {
		return nil, err
	}
	moving, err := buildMovingPlatforms(m, movingGroup, heightPx, cache)
	if err != nil {
		return nil, err
	}
	dynamicItems, err := buildDynamicItems(m, dynamicLayer, cache)
	if err != nil {
		return nil, err
	}

	wallCells := 0
	for _, gid := range lvlWall.GIDs {
		if gid&gidMask != 0 {
			wallCells++
		}
	}

	minimap, err := bakeMinimap(m, gp.UI.Minimap.Layers, gp.UI.Minimap.BackgroundColor, cache)
	if err != nil {
		return nil, fmt.Errorf("map %s: %w", m.Name, err)
	}
	minimapPNG, err := encodePNG(minimap)
	if err != nil {
		return nil, fmt.Errorf("map %s: minimap: %w", m.Name, err)
	}

	level := Level{
		FormatVersion:   formatVersion,
		Number:          number,
		Width:           m.Width,
		Height:          m.Height,
		TileSize:        TileSize,
		WidthPx:         widthPx,
		HeightPx:        heightPx,
		TimerSeconds:    timer,
		TextColor:       textColor,
		HasWall:         wallCells > 0,
		Spawn:           spawn,
		EndX:            float64(widthPx),
		FallY:           float64(heightPx) - float64(TileSize)/3.0,
		MinimapTexture:  fmt.Sprintf("res://content/minimap/map_%02d.png", number),
		RenderLayers:    renderLayers,
		Collision:       collision,
		Pickups:         PickupSet{Coins: coins, Fruits: fruits, Hearts: hearts},
		MovingPlatforms: moving,
		DynamicItems:    dynamicItems,
	}
	return &mapBuild{level: level, layerPNGs: layerPNGs, minimapPNG: minimapPNG, wallCells: wallCells}, nil
}

func buildPickups(m *TileMap, group *ObjectGroup, where string) ([]Pickup, error) {
	out := make([]Pickup, 0, len(group.Objects))
	for _, obj := range group.Objects {
		sprite, err := spriteForObject(m, obj, "map "+m.Name+" group "+where)
		if err != nil {
			return nil, err
		}
		out = append(out, Pickup{
			ID:     obj.ID,
			X:      obj.X + obj.Width/2,
			Y:      obj.Y - obj.Height/2,
			Sprite: sprite,
		})
	}
	return out, nil
}

func floatProperty(obj MapObject, name string) (float64, error) {
	raw, ok := obj.Properties[name]
	if !ok || strings.TrimSpace(raw) == "" {
		return 0, nil
	}
	value, err := strconv.ParseFloat(strings.TrimSpace(raw), 64)
	if err != nil || math.IsNaN(value) || math.IsInf(value, 0) {
		return 0, fmt.Errorf("property %q has invalid number %q", name, raw)
	}
	return value, nil
}

func optionalBound(value float64) *float64 {
	if value == 0 {
		return nil
	}
	v := value
	return &v
}

func buildMovingPlatforms(m *TileMap, group *ObjectGroup, heightPx int, cache map[string]*image.NRGBA) ([]MovingPlatform, error) {
	out := make([]MovingPlatform, 0, len(group.Objects))
	for _, obj := range group.Objects {
		where := fmt.Sprintf("map %s: Moving Sprites object %d", m.Name, obj.ID)
		sprite, err := spriteForObject(m, obj, "map "+m.Name+" group Moving Sprites")
		if err != nil {
			return nil, err
		}
		if obj.Width <= 0 || obj.Height <= 0 {
			return nil, fmt.Errorf("%s: non-positive size %gx%g", where, obj.Width, obj.Height)
		}
		if obj.Width != TileSize || obj.Height != TileSize {
			return nil, fmt.Errorf("%s: tile object size %gx%g must equal the %dx%d tile size",
				where, obj.Width, obj.Height, TileSize, TileSize)
		}
		hitbox, err := tileHitBox(m, obj.GID, cache)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", where, err)
		}
		if len(hitbox) < 3 {
			return nil, fmt.Errorf("%s: sprite tile has no visible pixels", where)
		}
		changeX, err := floatProperty(obj, "change_x")
		if err != nil {
			return nil, fmt.Errorf("%s: %w", where, err)
		}
		changeY, err := floatProperty(obj, "change_y")
		if err != nil {
			return nil, fmt.Errorf("%s: %w", where, err)
		}
		boundaryLeft, err := floatProperty(obj, "boundary_left")
		if err != nil {
			return nil, fmt.Errorf("%s: %w", where, err)
		}
		boundaryRight, err := floatProperty(obj, "boundary_right")
		if err != nil {
			return nil, fmt.Errorf("%s: %w", where, err)
		}
		boundaryTop, err := floatProperty(obj, "boundary_top")
		if err != nil {
			return nil, fmt.Errorf("%s: %w", where, err)
		}
		boundaryBottom, err := floatProperty(obj, "boundary_bottom")
		if err != nil {
			return nil, fmt.Errorf("%s: %w", where, err)
		}
		if boundaryLeft < 0 || boundaryRight < 0 || boundaryTop < 0 || boundaryBottom < 0 {
			return nil, fmt.Errorf("%s: boundaries must not be negative", where)
		}
		if changeX != 0 && !(boundaryRight > boundaryLeft && boundaryLeft >= 0) {
			return nil, fmt.Errorf("%s: nonzero change_x=%g requires boundary_right > boundary_left >= 0 (got left=%g right=%g)",
				where, changeX, boundaryLeft, boundaryRight)
		}
		if changeY != 0 && !(boundaryTop > boundaryBottom && boundaryBottom >= 0) {
			return nil, fmt.Errorf("%s: nonzero change_y=%g requires boundary_top > boundary_bottom >= 0 (got bottom=%g top=%g)",
				where, changeY, boundaryBottom, boundaryTop)
		}
		vx := changeX * 20
		vy := -changeY * 20
		if changeX == 0 {
			vx = 0
		}
		if changeY == 0 {
			vy = 0
		}
		var top, bottom *float64
		if boundaryTop != 0 {
			v := float64(heightPx) - boundaryTop
			top = &v
		}
		if boundaryBottom != 0 {
			v := float64(heightPx) - boundaryBottom
			bottom = &v
		}
		bounds := Bounds{
			Left:   optionalBound(boundaryLeft),
			Right:  optionalBound(boundaryRight),
			Top:    top,
			Bottom: bottom,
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
			Sprite: sprite,
			Hitbox: hitbox,
		})
	}
	return out, nil
}

func buildDynamicItems(m *TileMap, layer *MapLayer, cache map[string]*image.NRGBA) ([]DynamicItem, error) {
	items := make([]DynamicItem, 0)
	for row := 0; row < m.Height; row++ {
		for col := 0; col < m.Width; col++ {
			raw := layer.GIDs[row*m.Width+col]
			if raw == 0 {
				continue
			}
			ts, rg, empty, err := m.resolveGID(raw)
			if err != nil {
				return nil, fmt.Errorf("map %s: layer %q cell (%d,%d): %w", m.Name, layer.Name, col, row, err)
			}
			if empty {
				continue
			}
			hitbox, err := tileHitBox(m, raw, cache)
			if err != nil {
				return nil, fmt.Errorf("map %s: layer %q cell (%d,%d): %w", m.Name, layer.Name, col, row, err)
			}
			if len(hitbox) < 3 {
				return nil, fmt.Errorf("map %s: layer %q cell (%d,%d): tile has no visible pixels", m.Name, layer.Name, col, row)
			}
			items = append(items, DynamicItem{
				ID:     row*m.Width + col,
				X:      (float64(col) + 0.5) * TileSize,
				Y:      (float64(row) + 0.5) * TileSize,
				W:      TileSize,
				H:      TileSize,
				Sprite: Sprite{Texture: assetURI(ts.ImageRel), Region: rg.array()},
				Hitbox: hitbox,
			})
		}
	}
	return items, nil
}

// --- Whole-content build -----------------------------------------------------

// Output is the complete set of generated content, built in memory before
// anything is written to disk.
type Output struct {
	Levels        map[string][]byte // "levels/map_01.json" -> bytes
	Layers        map[string][]byte // "layers/map_01/01_Background.png" -> PNG
	Minimaps      map[string][]byte // "minimap/map_01.png" -> PNG
	ManifestJSON  []byte
	GameplayJSON  []byte
	BuildInfoJSON []byte // content/build_info.json (+ embedded copy)
	BuildInfo     BuildInfo
	// ContentFingerprint is the canonical sha256 over gameplay/manifest/levels
	// and managed runtime assets (see buildinfo.go).
	ContentFingerprint string
	Assets             map[string][]byte // "tilesets/fruit.png" -> bytes
	Manifest           Manifest
}

var mapFilePattern = regexp.MustCompile(`^map_([0-9]+)\.tmx$`)

func marshalJSON(v any) ([]byte, error) {
	data, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return nil, err
	}
	return append(data, '\n'), nil
}

func discoverMaps(srcRoot string) ([]int, []string, error) {
	dir := filepath.Join(srcRoot, "maps")
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, nil, fmt.Errorf("read maps directory: %w", err)
	}
	byNumber := make(map[int]string)
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		name := entry.Name()
		if strings.HasPrefix(name, "_") {
			continue // Tiled templates, e.g. _map_.tmx / _template*.tmx
		}
		match := mapFilePattern.FindStringSubmatch(name)
		if match == nil {
			continue
		}
		number, err := strconv.Atoi(match[1])
		if err != nil || number < 1 {
			return nil, nil, fmt.Errorf("maps: invalid map file name %q", name)
		}
		if _, duplicate := byNumber[number]; duplicate {
			return nil, nil, fmt.Errorf("maps: duplicate map number %d", number)
		}
		byNumber[number] = filepath.Join(dir, name)
	}
	numbers := make([]int, 0, len(byNumber))
	for number := range byNumber {
		numbers = append(numbers, number)
	}
	sort.Ints(numbers)
	if len(numbers) != levelCount {
		return nil, nil, fmt.Errorf("maps: expected %d maps (map_1..map_%d), found %d: %s",
			levelCount, levelCount, len(numbers), formatNumbers(numbers))
	}
	for i, number := range numbers {
		if number != i+1 {
			return nil, nil, fmt.Errorf("maps: level numbers must be contiguous 1..%d, found: %s",
				levelCount, formatNumbers(numbers))
		}
	}
	files := make([]string, len(numbers))
	for i, number := range numbers {
		files[i] = byNumber[number]
	}
	return numbers, files, nil
}

func formatNumbers(numbers []int) string {
	parts := make([]string, len(numbers))
	for i, n := range numbers {
		parts[i] = strconv.Itoa(n)
	}
	return strings.Join(parts, ",")
}

func collectAssetRels(srcRoot string) ([]string, error) {
	var rels []string
	for _, dir := range []string{"tilesets", "fonts", "sounds", "misc"} {
		root := filepath.Join(srcRoot, dir)
		info, err := os.Stat(root)
		if err != nil || !info.IsDir() {
			return nil, fmt.Errorf("assets: missing directory %q in the content source", dir)
		}
		err = filepath.WalkDir(root, func(path string, d fs.DirEntry, walkErr error) error {
			if walkErr != nil {
				return walkErr
			}
			if d.IsDir() || !d.Type().IsRegular() {
				return nil
			}
			rel, err := filepath.Rel(srcRoot, path)
			if err != nil {
				return err
			}
			rel = filepath.ToSlash(rel)
			if dir == "tilesets" && strings.HasSuffix(strings.ToLower(rel), ".tsx") {
				return nil // TSX files are source-only, never copied to assets
			}
			rels = append(rels, rel)
			return nil
		})
		if err != nil {
			return nil, fmt.Errorf("assets: walk %q: %w", dir, err)
		}
	}
	sort.Strings(rels)
	return rels, nil
}

func assetPath(uri string) (string, error) {
	const prefix = "res://assets/"
	if !strings.HasPrefix(uri, prefix) {
		return "", fmt.Errorf("asset URI %q does not start with %q", uri, prefix)
	}
	return strings.TrimPrefix(uri, prefix), nil
}

// requiredAssets lists every asset path referenced by the gameplay config.
func requiredAssets(gp Gameplay) ([]string, error) {
	var need []string
	for _, uri := range []string{gp.UI.FontHUD, gp.UI.FontMenu, gp.Audio.Music, gp.Audio.Jump} {
		rel, err := assetPath(uri)
		if err != nil {
			return nil, err
		}
		need = append(need, rel)
	}
	prefix, err := assetPath(gp.Player.SpritePrefix + "_walk0.png")
	if err != nil {
		return nil, err
	}
	prefix = strings.TrimSuffix(prefix, "_walk0.png")
	for i := 0; i < gp.Player.WalkFrames; i++ {
		need = append(need, fmt.Sprintf("%s_walk%d.png", prefix, i))
	}
	for i := 0; i < gp.Player.IdleFrames; i++ {
		need = append(need, fmt.Sprintf("%s_idle%d.png", prefix, i))
	}
	for i := 0; i < gp.Coins.Frames; i++ {
		uri := fmt.Sprintf(gp.Coins.TexturePattern, i)
		rel, err := assetPath(uri)
		if err != nil {
			return nil, err
		}
		need = append(need, rel)
	}
	sort.Strings(need)
	return need, nil
}

// BuildOutputs parses and validates the whole content source and returns all
// generated files in memory. It never writes to disk. The cat palettes are the
// default six from palette.go.
func BuildOutputs(srcDir string, source LockSource) (*Output, error) {
	return buildOutputsWithPalettes(srcDir, source, DefaultPalettes())
}

// buildOutputsWithPalettes is BuildOutputs with an explicit palette list. Tests
// use it to prove that changing a palette changes the content fingerprint.
func buildOutputsWithPalettes(srcDir string, source LockSource, palettes []CatPalette) (*Output, error) {
	if err := validateCatPalettes(palettes); err != nil {
		return nil, err
	}
	srcRoot, err := filepath.Abs(srcDir)
	if err != nil {
		return nil, err
	}
	info, err := os.Stat(srcRoot)
	if err != nil || !info.IsDir() {
		return nil, fmt.Errorf("content source directory %q is not accessible", srcDir)
	}
	gp := defaultGameplay()
	gp.Player.Palettes = gameplayPalettes(palettes)
	assetRels, err := collectAssetRels(srcRoot)
	if err != nil {
		return nil, err
	}
	assetSet := make(map[string]bool, len(assetRels))
	for _, rel := range assetRels {
		assetSet[rel] = true
	}
	need, err := requiredAssets(gp)
	if err != nil {
		return nil, err
	}
	var missing []string
	for _, rel := range need {
		if !assetSet[rel] {
			missing = append(missing, rel)
		}
	}
	if len(missing) > 0 {
		return nil, fmt.Errorf("content source is missing required asset files: %s", strings.Join(missing, ", "))
	}

	numbers, files, err := discoverMaps(srcRoot)
	if err != nil {
		return nil, err
	}
	out := &Output{
		Levels:   make(map[string][]byte, levelCount),
		Layers:   make(map[string][]byte),
		Minimaps: make(map[string][]byte, levelCount),
		Assets:   make(map[string][]byte, len(assetRels)),
	}
	for _, rel := range assetRels {
		data, err := os.ReadFile(filepath.Join(srcRoot, filepath.FromSlash(rel)))
		if err != nil {
			return nil, fmt.Errorf("asset %s: %w", rel, err)
		}
		out.Assets[rel] = data
	}
	// Recolored palettes are derived assets: generated in every palette except
	// orange (which keeps the source frames) and merged into Output.Assets so
	// WriteOutputs/syncAssets/-check manage them like every other asset.
	if err := generatePaletteAssets(out.Assets, palettes, gp.Player.IdleFrames, gp.Player.WalkFrames); err != nil {
		return nil, err
	}
	if err := validatePaletteAssets(gp, out.Assets); err != nil {
		return nil, err
	}
	cache := make(map[string]*image.NRGBA)
	playerHitboxes, err := buildPlayerHitboxes(srcRoot, gp.Player, cache)
	if err != nil {
		return nil, err
	}
	gp.Player.Hitboxes = playerHitboxes
	manifestLevels := make([]ManifestLevel, 0, len(numbers))
	for i, number := range numbers {
		tm, err := ParseTileMap(files[i], srcRoot)
		if err != nil {
			return nil, err
		}
		mb, err := buildMap(tm, number, gp, cache)
		if err != nil {
			return nil, err
		}
		levelJSON, err := marshalJSON(mb.level)
		if err != nil {
			return nil, fmt.Errorf("map %s: encode level JSON: %w", tm.Name, err)
		}
		out.Levels[fmt.Sprintf("levels/map_%02d.json", number)] = levelJSON
		for fileName, data := range mb.layerPNGs {
			out.Layers[fmt.Sprintf("layers/map_%02d/%s", number, fileName)] = data
		}
		out.Minimaps[fmt.Sprintf("minimap/map_%02d.png", number)] = mb.minimapPNG
		next := 0
		if i+1 < len(numbers) {
			next = numbers[i+1]
		}
		manifestLevels = append(manifestLevels, ManifestLevel{
			Number:       number,
			File:         fmt.Sprintf("res://content/levels/map_%02d.json", number),
			Width:        mb.level.Width,
			Height:       mb.level.Height,
			TimerSeconds: mb.level.TimerSeconds,
			CoinsTotal:   len(mb.level.Pickups.Coins),
			FruitsTotal:  len(mb.level.Pickups.Fruits),
			HeartsTotal:  len(mb.level.Pickups.Hearts),
			HasWall:      mb.level.HasWall,
			NextLevel:    next,
			WallCells:    mb.wallCells,
			SourceSHA256: tm.SHA256,
		})
	}
	manifest := Manifest{
		FormatVersion: formatVersion,
		Source: ManifestSource{
			Commit: source.Commit,
			Branch: source.Branch,
			Data:   "content-src",
		},
		TileSize: TileSize,
		Levels:   manifestLevels,
	}
	out.Manifest = manifest
	if out.ManifestJSON, err = marshalJSON(manifest); err != nil {
		return nil, fmt.Errorf("encode manifest JSON: %w", err)
	}
	if out.GameplayJSON, err = marshalJSON(gp); err != nil {
		return nil, fmt.Errorf("encode gameplay JSON: %w", err)
	}
	out.ContentFingerprint = contentFingerprint(out.GameplayJSON, out.ManifestJSON, out.Levels, out.Assets)
	out.BuildInfo = NewBuildInfo(out.ContentFingerprint, source)
	if out.BuildInfoJSON, err = marshalJSON(out.BuildInfo); err != nil {
		return nil, fmt.Errorf("encode build_info JSON: %w", err)
	}
	return out, nil
}
