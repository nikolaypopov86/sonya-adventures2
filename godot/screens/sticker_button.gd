extends Button
## Button that paints a StickerGlyph into its left padding. Text, focus,
## keyboard/gamepad activation and all Button signals stay native.

const Glyph := preload("res://screens/sticker_glyph.gd")

var glyph_kind := ""
var glyph_tint := Color(0.086275, 0.196078, 0.309804, 1.0)
var glyph_disabled_tint := Color(0.168627, 0.258824, 0.321569, 1.0)
var glyph_inset := 22.0
var glyph_size := 28.0


func _draw() -> void:
	if glyph_kind == "":
		return
	var color: Color = glyph_disabled_tint if disabled else glyph_tint
	var y: float = (size.y - glyph_size) * 0.5
	if not disabled and get_draw_mode() == DRAW_PRESSED:
		y += 2.0
	Glyph.draw_glyph(self, glyph_kind, Rect2(glyph_inset, y, glyph_size, glyph_size), color)
