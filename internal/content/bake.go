package content

import (
	"bytes"
	"fmt"
	"image"
	"image/draw"
	"image/png"
	"os"
)

// minimapPixelsPerTile is the fixed minimap scale (content-format §4.6).
const minimapPixelsPerTile = 4

// loadNRGBA decodes a PNG and converts it to non-premultiplied RGBA. Decoded
// images are cached by absolute path because tilesets are shared by maps.
func loadNRGBA(path string, cache map[string]*image.NRGBA) (*image.NRGBA, error) {
	if img, ok := cache[path]; ok {
		return img, nil
	}
	file, err := os.Open(path)
	if err != nil {
		return nil, fmt.Errorf("open image %s: %w", path, err)
	}
	src, err := png.Decode(file)
	_ = file.Close()
	if err != nil {
		return nil, fmt.Errorf("decode image %s: %w", path, err)
	}
	dst := image.NewNRGBA(src.Bounds())
	draw.Draw(dst, dst.Bounds(), src, src.Bounds().Min, draw.Src)
	cache[path] = dst
	return dst, nil
}

func encodePNG(img image.Image) ([]byte, error) {
	var buf bytes.Buffer
	enc := png.Encoder{CompressionLevel: png.DefaultCompression}
	if err := enc.Encode(&buf, img); err != nil {
		return nil, fmt.Errorf("encode PNG: %w", err)
	}
	return buf.Bytes(), nil
}

// sampleTile maps a destination pixel inside a (possibly flipped/transposed)
// tile to the source pixel inside the tile's region.
func sampleTile(dx, dy int, tileSize int, hFlip, vFlip, dFlip bool) (int, int) {
	x, y := dx, dy
	if dFlip {
		x, y = y, x
	}
	if hFlip {
		x = tileSize - 1 - x
	}
	if vFlip {
		y = tileSize - 1 - y
	}
	return x, y
}

// bakeLayer renders one tile layer into an RGBA image of the map size.
func bakeLayer(m *TileMap, layer *MapLayer, cache map[string]*image.NRGBA) (*image.NRGBA, error) {
	width := m.Width * TileSize
	height := m.Height * TileSize
	out := image.NewNRGBA(image.Rect(0, 0, width, height))
	for row := 0; row < m.Height; row++ {
		for col := 0; col < m.Width; col++ {
			raw := layer.GIDs[row*m.Width+col]
			if raw == 0 {
				continue
			}
			ts, rg, empty, err := m.resolveGID(raw)
			if err != nil {
				return nil, fmt.Errorf("layer %q cell (%d,%d): %w", layer.Name, col, row, err)
			}
			if empty {
				continue
			}
			img, err := loadNRGBA(ts.ImagePath, cache)
			if err != nil {
				return nil, fmt.Errorf("layer %q cell (%d,%d): %w", layer.Name, col, row, err)
			}
			hFlip := raw&gidFlipHorizontal != 0
			vFlip := raw&gidFlipVertical != 0
			dFlip := raw&gidFlipDiagonal != 0
			for dy := 0; dy < rg.H; dy++ {
				for dx := 0; dx < rg.W; dx++ {
					sx, sy := sampleTile(dx, dy, rg.W, hFlip, vFlip, dFlip)
					if sx < 0 || sx >= rg.W || sy < 0 || sy >= rg.H {
						return nil, fmt.Errorf("layer %q cell (%d,%d): tile transformation out of range", layer.Name, col, row)
					}
					c := img.NRGBAAt(rg.X+sx, rg.Y+sy)
					out.SetNRGBA(col*TileSize+dx, row*TileSize+dy, c)
				}
			}
		}
	}
	return out, nil
}

// minimapTile is the downscaled 4x4 representation of one tile.
type minimapTile [minimapPixelsPerTile][minimapPixelsPerTile][4]uint8

type minimapKey struct {
	imagePath string
	gid       uint32
}

// downscaleTile averages each tile's 4x4 block (alpha-weighted) into a
// minimap pixel: {r, g, b, a} where a is coverage.
func downscaleTile(img *image.NRGBA, rg region, raw uint32) minimapTile {
	var tile minimapTile
	hFlip := raw&gidFlipHorizontal != 0
	vFlip := raw&gidFlipVertical != 0
	dFlip := raw&gidFlipDiagonal != 0
	const block = TileSize / minimapPixelsPerTile // 4 source pixels per minimap pixel
	for my := 0; my < minimapPixelsPerTile; my++ {
		for mx := 0; mx < minimapPixelsPerTile; mx++ {
			var sumR, sumG, sumB, sumA uint64
			for j := 0; j < block; j++ {
				for i := 0; i < block; i++ {
					dx := mx*block + i
					dy := my*block + j
					sx, sy := sampleTile(dx, dy, rg.W, hFlip, vFlip, dFlip)
					c := img.NRGBAAt(rg.X+sx, rg.Y+sy)
					a := uint64(c.A)
					sumR += uint64(c.R) * a
					sumG += uint64(c.G) * a
					sumB += uint64(c.B) * a
					sumA += a
				}
			}
			if sumA == 0 {
				continue
			}
			coverage := sumA / (block * block)
			tile[my][mx] = [4]uint8{
				uint8(sumR / sumA),
				uint8(sumG / sumA),
				uint8(sumB / sumA),
				uint8(coverage),
			}
		}
	}
	return tile
}

// bakeMinimap composites the configured layers (in order) onto the minimap
// background. Missing layers are skipped. Layer opacity/tint are not applied,
// matching the source minimap which draws plain sprite lists.
func bakeMinimap(m *TileMap, layerNames []string, bg [4]int, cache map[string]*image.NRGBA) (*image.NRGBA, error) {
	width := m.Width * minimapPixelsPerTile
	height := m.Height * minimapPixelsPerTile
	out := image.NewNRGBA(image.Rect(0, 0, width, height))
	fill := [4]uint8{uint8(bg[0]), uint8(bg[1]), uint8(bg[2]), uint8(bg[3])}
	for i := 0; i < len(out.Pix); i += 4 {
		copy(out.Pix[i:i+4], fill[:])
	}
	tileCache := make(map[minimapKey]minimapTile)
	for _, name := range layerNames {
		layer := m.layerByName(name)
		if layer == nil {
			continue
		}
		for row := 0; row < m.Height; row++ {
			for col := 0; col < m.Width; col++ {
				raw := layer.GIDs[row*m.Width+col]
				if raw == 0 {
					continue
				}
				ts, rg, empty, err := m.resolveGID(raw)
				if err != nil {
					return nil, fmt.Errorf("minimap layer %q cell (%d,%d): %w", name, col, row, err)
				}
				if empty {
					continue
				}
				key := minimapKey{imagePath: ts.ImagePath, gid: raw}
				tile, ok := tileCache[key]
				if !ok {
					img, err := loadNRGBA(ts.ImagePath, cache)
					if err != nil {
						return nil, fmt.Errorf("minimap layer %q cell (%d,%d): %w", name, col, row, err)
					}
					tile = downscaleTile(img, rg, raw)
					tileCache[key] = tile
				}
				for my := 0; my < minimapPixelsPerTile; my++ {
					for mx := 0; mx < minimapPixelsPerTile; mx++ {
						src := tile[my][mx]
						if src[3] == 0 {
							continue
						}
						x := col*minimapPixelsPerTile + mx
						y := row*minimapPixelsPerTile + my
						off := out.PixOffset(x, y)
						a := int(src[3])
						inv := 255 - a
						for ch := 0; ch < 3; ch++ {
							out.Pix[off+ch] = uint8((int(src[ch])*a + int(out.Pix[off+ch])*inv + 127) / 255)
						}
						out.Pix[off+3] = 255
					}
				}
			}
		}
	}
	return out, nil
}
