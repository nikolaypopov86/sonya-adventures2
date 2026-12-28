package content

import (
	"fmt"
	"image"
	"path/filepath"
	"strings"
)

// Hitbox polygons are convex polygons in pixel coordinates with Y pointing down
// (the Godot convention). Points are pairs [x, y].

// simpleHitBox computes the Arcade/Pymunk "simple" hit box of an alpha mask:
// the bounding box of the non-transparent pixels with transparent corners cut
// off diagonally. It is a port of arcade/hitbox/simple.py (the default hit box
// algorithm of Arcade 4.0.0.dev5, used for both tile sprites and the player
// sprite by PymunkPhysicsEngine). Returns points in image pixel coordinates
// (origin at the top-left of the image, Y down), or nil for an empty image.
func simpleHitBox(alpha func(x, y int) bool, w, h int) [][2]float64 {
	left, top, right, bottom := w, h, -1, -1
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			if !alpha(x, y) {
				continue
			}
			if x < left {
				left = x
			}
			if x > right {
				right = x
			}
			if y < top {
				top = y
			}
			if y > bottom {
				bottom = y
			}
		}
	}
	if right < 0 {
		return nil
	}
	// Number of fully transparent diagonals in one corner before an opaque pixel.
	cornerOffset := func(startX, startY, xDir, yDir int) int {
		offset := 0
		for {
			bad := false
			y := startY + offset*yDir
			x := startX
			for i := 0; i <= offset; i++ {
				if x >= 0 && x < w && y >= 0 && y < h && alpha(x, y) {
					bad = true
					break
				}
				y -= yDir
				x += xDir
			}
			if !bad {
				offset++
			} else {
				return offset
			}
		}
	}
	tl := cornerOffset(left, top, 1, 1)
	tr := cornerOffset(right, top, -1, 1)
	bl := cornerOffset(left, bottom, 1, -1)
	br := cornerOffset(right, bottom, -1, -1)
	// Image pixel coordinates (Y down). right+1/bottom+1 are the exclusive edges.
	raw := [][2]float64{
		{float64(left + tl), float64(top)},
		{float64(right + 1 - tr), float64(top)},
		{float64(right + 1), float64(top + tr)},
		{float64(right + 1), float64(bottom + 1 - br)},
		{float64(right + 1 - br), float64(bottom + 1)},
		{float64(left + bl), float64(bottom + 1)},
		{float64(left), float64(bottom + 1 - bl)},
		{float64(left), float64(top + tl)},
	}
	points := make([][2]float64, 0, len(raw))
	for _, p := range raw {
		if len(points) > 0 && points[len(points)-1] == p {
			continue
		}
		points = append(points, p)
	}
	for len(points) > 1 && points[0] == points[len(points)-1] {
		points = points[:len(points)-1]
	}
	if len(points) < 3 {
		return nil // degenerate: a line or a point
	}
	return points
}

// centeredPoints shifts pixel-space points so that the image centre
// (w/2, h/2) becomes the origin.
func centeredPoints(points [][2]float64, w, h int) [][2]float64 {
	out := make([][2]float64, len(points))
	for i, p := range points {
		out[i] = [2]float64{p[0] - float64(w)/2, p[1] - float64(h)/2}
	}
	return out
}

// tileAlphaMask builds the alpha mask of a tile exactly as it is rendered in
// the baked layer (the same diagonal -> horizontal -> vertical transform as
// bakeLayer), so the collider always matches the visible tile image.
func tileAlphaMask(m *TileMap, raw uint32, cache map[string]*image.NRGBA) (mask [][]bool, w, h int, empty bool, err error) {
	ts, rg, isEmpty, err := m.resolveGID(raw)
	if err != nil {
		return nil, 0, 0, false, err
	}
	if isEmpty {
		return nil, 0, 0, true, nil
	}
	img, err := loadNRGBA(ts.ImagePath, cache)
	if err != nil {
		return nil, 0, 0, false, err
	}
	w, h = rg.W, rg.H
	mask = make([][]bool, h)
	for y := range mask {
		mask[y] = make([]bool, w)
	}
	hFlip := raw&gidFlipHorizontal != 0
	vFlip := raw&gidFlipVertical != 0
	dFlip := raw&gidFlipDiagonal != 0
	for dy := 0; dy < h; dy++ {
		for dx := 0; dx < w; dx++ {
			sx, sy := sampleTile(dx, dy, w, hFlip, vFlip, dFlip)
			if sx < 0 || sx >= w || sy < 0 || sy >= h {
				continue
			}
			mask[dy][dx] = img.NRGBAAt(rg.X+sx, rg.Y+sy).A != 0
		}
	}
	return mask, w, h, false, nil
}

// tileHitBox returns the visible-pixel polygon of a tile relative to the
// tile centre (Godot coordinates, Y down), or nil when the tile is fully
// transparent. The polygon is the Arcade "simple" hit box of the rendered tile.
func tileHitBox(m *TileMap, raw uint32, cache map[string]*image.NRGBA) ([][2]float64, error) {
	mask, w, h, empty, err := tileAlphaMask(m, raw, cache)
	if err != nil {
		return nil, err
	}
	if empty {
		return nil, nil
	}
	points := simpleHitBox(func(x, y int) bool { return mask[y][x] }, w, h)
	if points == nil {
		return nil, nil
	}
	return centeredPoints(points, w, h), nil
}

// frameHitBox returns the visible-pixel polygon of a standalone sprite frame
// (e.g. a cat animation PNG) relative to the frame centre, or an error when
// the frame has no visible pixels.
func frameHitBox(path string, cache map[string]*image.NRGBA) ([][2]float64, error) {
	img, err := loadNRGBA(path, cache)
	if err != nil {
		return nil, err
	}
	w, h := img.Bounds().Dx(), img.Bounds().Dy()
	points := simpleHitBox(func(x, y int) bool { return img.NRGBAAt(x, y).A != 0 }, w, h)
	if points == nil {
		return nil, fmt.Errorf("sprite frame has no visible pixels: %s", path)
	}
	return centeredPoints(points, w, h), nil
}

// buildPlayerHitboxes computes the per-frame visible hit boxes of the cat
// animations (texture pixels relative to the 32x32 frame centre, Y down) and
// stores them in gameplay.json so the Godot player collider can follow the
// currently displayed frame without reading raw PNGs from the pack.
func buildPlayerHitboxes(srcRoot string, pl GameplayPlayer, cache map[string]*image.NRGBA) (*GameplayPlayerHitboxes, error) {
	rel, err := assetPath(pl.SpritePrefix + "_idle0.png")
	if err != nil {
		return nil, err
	}
	prefix := strings.TrimSuffix(filepath.ToSlash(rel), "_idle0.png")
	hitboxes := &GameplayPlayerHitboxes{}
	for i := 0; i < pl.IdleFrames; i++ {
		path := filepath.Join(srcRoot, filepath.FromSlash(fmt.Sprintf("%s_idle%d.png", prefix, i)))
		points, err := frameHitBox(path, cache)
		if err != nil {
			return nil, fmt.Errorf("player idle frame %d: %w", i, err)
		}
		hitboxes.Idle = append(hitboxes.Idle, points)
	}
	for i := 0; i < pl.WalkFrames; i++ {
		path := filepath.Join(srcRoot, filepath.FromSlash(fmt.Sprintf("%s_walk%d.png", prefix, i)))
		points, err := frameHitBox(path, cache)
		if err != nil {
			return nil, fmt.Errorf("player walk frame %d: %w", i, err)
		}
		hitboxes.Walk = append(hitboxes.Walk, points)
	}
	return hitboxes, nil
}
