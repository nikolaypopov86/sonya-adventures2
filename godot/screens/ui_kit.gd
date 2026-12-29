extends RefCounted
## Shared Stickerbook look & feel (ui.md, variant B "Стикербук Сони").
##
## One palette, one typography scale and one set of sticker components live
## here. Gameplay colours/fonts from gameplay.json stay readable for
## compatibility, but every redesigned screen paints from these tokens.

const StickerButtonScript := preload("res://screens/sticker_button.gd")
const StickerPanelScript := preload("res://screens/sticker_panel.gd")
const StickerGlyphScript := preload("res://screens/sticker_glyph.gd")
const StickerFocusRingScript := preload("res://screens/sticker_focus_ring.gd")
const StickerBackdropScript := preload("res://screens/sticker_backdrop.gd")

# --- palette: variant B (§4.2) ------------------------------------------------
const SKY := Color(0.470588, 0.839216, 0.901961, 1.0)          # #78D6E6
const CARD := Color(1.0, 0.972549, 0.905882, 1.0)             # #FFF8E7
const CARD_ALT := Color(1.0, 0.941176, 0.803922, 1.0)         # #FFF0CD
const FIELD := Color(1.0, 0.996078, 0.972549, 1.0)            # #FFFEF8
const INK := Color(0.086275, 0.196078, 0.309804, 1.0)         # #16324F
const INK_SOFT := Color(0.211765, 0.325490, 0.411765, 1.0)    # #365368
const CORAL := Color(0.788235, 0.250980, 0.196078, 1.0)       # #C94032
const CORAL_HOVER := Color(0.725490, 0.223529, 0.172549, 1.0)
const CORAL_PRESSED := Color(0.635294, 0.184314, 0.137255, 1.0)
const DANGER := Color(0.658824, 0.196078, 0.152941, 1.0)      # #A83227
const DANGER_HOVER := Color(0.568627, 0.160784, 0.121569, 1.0)
const DANGER_PRESSED := Color(0.478431, 0.125490, 0.094118, 1.0)
const MINT := Color(0.274510, 0.721569, 0.541176, 1.0)        # #46B88A
const MINT_HOVER := Color(0.329412, 0.784314, 0.603922, 1.0)
const MINT_PRESSED := Color(0.231373, 0.647059, 0.486275, 1.0)
const SUN := Color(1.0, 0.788235, 0.301961, 1.0)              # #FFC94D
const SUN_HOVER := Color(1.0, 0.831373, 0.419608, 1.0)
const SUN_PRESSED := Color(0.929412, 0.725490, 0.243137, 1.0)
const SUN_PALE := Color(1.0, 0.941176, 0.776471, 1.0)
const VIOLET := Color(0.462745, 0.337255, 0.788235, 1.0)      # #7656C9
const VIOLET_HOVER := Color(0.513726, 0.392157, 0.839216, 1.0)
const VIOLET_PRESSED := Color(0.403922, 0.278431, 0.717647, 1.0)
const VIOLET_LIGHT := Color(0.721569, 0.654902, 0.909804, 1.0)
const VIOLET_PALE := Color(0.933333, 0.905882, 0.980392, 1.0)
const MINT_PALE := Color(0.839216, 0.956863, 0.909804, 1.0)
const CORAL_PALE := Color(1.0, 0.882353, 0.854902, 1.0)
const DISABLED_BG := Color(0.760784, 0.815686, 0.803922, 1.0)  # #C2D0CD
const DISABLED_INK := Color(0.168627, 0.258824, 0.321569, 1.0) # #2B4252
const WHITE := Color(1.0, 1.0, 1.0, 1.0)
const SCRIM := Color(0.043137, 0.121569, 0.168627, 0.78)
const NAVY_SHADOW := Color(0.086275, 0.196078, 0.309804, 0.30)
const NAVY_SOFT := Color(0.086275, 0.196078, 0.309804, 0.16)
const HUD_INK := Color(1.0, 0.972549, 0.905882, 1.0)

# Legacy aliases kept so old helper callers/tests still build.
const DEFAULT_MENU_BG := SKY
const DEFAULT_MENU_FONT_SIZE := 22
const TITLE_FONT_SIZE := 64
const BUTTON_NORMAL_BG := MINT
const BUTTON_HOVER_BG := MINT_HOVER
const BUTTON_PRESSED_BG := MINT_PRESSED
const BUTTON_DISABLED_BG := DISABLED_BG
const BUTTON_FOCUS_BORDER := SUN

const FONT_PATHS := {
	"display": "res://assets/fonts/PixelOperator8-Bold.ttf",
	"pixel": "res://assets/fonts/PixelOperator8.ttf",
	"bold": "res://assets/fonts/Roboto/Roboto-Bold.ttf",
	"semi": "res://assets/fonts/Roboto/Roboto-SemiBold.ttf",
	"regular": "res://assets/fonts/Roboto/Roboto-Regular.ttf",
}

static var _fonts: Dictionary = {}
static var _textures: Dictionary = {}


# ---------------------------------------------------------------------------
# Compatibility helpers for gameplay UI config
# ---------------------------------------------------------------------------

static func ui_config(gameplay: Dictionary) -> Dictionary:
	var ui = gameplay.get("ui", {})
	if typeof(ui) == TYPE_DICTIONARY:
		return ui
	return {}


static func color_from_rgba(values, fallback: Color) -> Color:
	if typeof(values) != TYPE_ARRAY or values.size() < 3:
		return fallback
	var r := clampf(float(values[0]) / 255.0, 0.0, 1.0)
	var g := clampf(float(values[1]) / 255.0, 0.0, 1.0)
	var b := clampf(float(values[2]) / 255.0, 0.0, 1.0)
	var a := 1.0
	if values.size() >= 4:
		a = clampf(float(values[3]) / 255.0, 0.0, 1.0)
	return Color(r, g, b, a)


static func menu_bg_color(_gameplay: Dictionary) -> Color:
	# Stickerbook ignores the legacy flat sky value while keeping the getter.
	return SKY


static func menu_font_size(_gameplay: Dictionary) -> int:
	return 22


# ---------------------------------------------------------------------------
# Fonts and palette data
# ---------------------------------------------------------------------------

static func font(kind: String) -> Font:
	if _fonts.has(kind) and _fonts[kind] != null:
		return _fonts[kind] as Font
	var path: String = str(FONT_PATHS.get(kind, FONT_PATHS["regular"]))
	var loaded: Font = null
	if ResourceLoader.exists(path):
		var res = load(path)
		if res is Font:
			loaded = res as Font
	if loaded == null:
		loaded = ThemeDB.fallback_font
	_fonts[kind] = loaded
	return loaded


static func apply_font(control: Control, kind: String) -> void:
	control.add_theme_font_override("font", font(kind))


static func add_outline(label: Label, width: int, color: Color = CARD) -> void:
	label.add_theme_color_override("font_outline_color", color)
	label.add_theme_constant_override("outline_size", width)


static func add_shadow(label: Label, offset: Vector2 = Vector2(4.0, 5.0), color: Color = Color(0.086275, 0.196078, 0.309804, 0.26)) -> void:
	label.add_theme_color_override("font_shadow_color", color)
	label.add_theme_constant_override("shadow_offset_x", int(offset.x))
	label.add_theme_constant_override("shadow_offset_y", int(offset.y))
	label.add_theme_constant_override("shadow_outline_size", 2)


static func palette_entries(gameplay: Dictionary) -> Array:
	var pl = gameplay.get("player", {})
	if typeof(pl) != TYPE_DICTIONARY:
		return []
	var palettes = pl.get("palettes", [])
	if typeof(palettes) != TYPE_ARRAY:
		return []
	var out: Array = []
	for entry in palettes:
		if typeof(entry) == TYPE_DICTIONARY and str(entry.get("id", "")) != "":
			out.append(entry)
	return out


static func palette_entry(gameplay: Dictionary, palette_id: String) -> Dictionary:
	for entry in palette_entries(gameplay):
		if str(entry.get("id", "")) == palette_id:
			return entry
	if palette_id != "orange":
		return palette_entry(gameplay, "orange")
	return {}


static func palette_title(gameplay: Dictionary, palette_id: String) -> String:
	var entry := palette_entry(gameplay, palette_id)
	return str(entry.get("title", palette_id))


static func palette_color(gameplay: Dictionary, palette_id: String, role: String = "main") -> Color:
	var entry := palette_entry(gameplay, palette_id)
	var colors = entry.get("colors", {})
	if typeof(colors) == TYPE_DICTIONARY:
		var rgb = colors.get(role, null)
		if typeof(rgb) == TYPE_ARRAY and rgb.size() >= 3:
			return Color(float(rgb[0]) / 255.0, float(rgb[1]) / 255.0, float(rgb[2]) / 255.0, 1.0)
	return Color(0.811765, 0.396078, 0.113725, 1.0)


static func cat_texture(gameplay: Dictionary, palette_id: String, frame: String = "idle0") -> Texture2D:
	var entry := palette_entry(gameplay, palette_id)
	var prefix := str(entry.get("sprite_prefix", "res://assets/tilesets/cat/cat"))
	if prefix == "":
		prefix = "res://assets/tilesets/cat/cat"
	var path := "%s_%s.png" % [prefix, frame]
	if not ResourceLoader.exists(path):
		return null
	var res = load(path)
	return res as Texture2D if res is Texture2D else null


static func cat_sticker_texture(gameplay: Dictionary, palette_id: String, frame: String = "idle0") -> Texture2D:
	## Crops the transparent margin of a 32x32 sprite and returns an AtlasTexture
	## so the same cat art fills its hero sticker without external files.
	var base := cat_texture(gameplay, palette_id, frame)
	if base == null:
		return null
	var key := "cat:%s:%s" % [palette_id, frame]
	if _textures.has(key):
		return _textures[key] as Texture2D
	var result: Texture2D = base
	var img: Image = base.get_image()
	if img != null and not img.is_empty():
		var used := img.get_used_rect()
		if used.size.x > 0 and used.size.y > 0:
			var atlas := AtlasTexture.new()
			atlas.atlas = base
			var margin := 1 if used.size.x < base.get_width() and used.size.y < base.get_height() else 0
			atlas.region = Rect2(
				maxi(0, used.position.x - margin), maxi(0, used.position.y - margin),
				mini(base.get_width() - maxi(0, used.position.x - margin), used.size.x + margin * 2),
				mini(base.get_height() - maxi(0, used.position.y - margin), used.size.y + margin * 2)
			)
			atlas.filter_clip = true
			result = atlas
	_textures[key] = result
	return result


# ---------------------------------------------------------------------------
# Procedural icon textures (no files, pixel-crisp)
# ---------------------------------------------------------------------------

static func circle_texture(fill: Color, diameter: int = 24, border: Color = INK, border_width: int = 3) -> ImageTexture:
	var key := "circle:%s:%d:%s:%d" % [fill.to_html(true), diameter, border.to_html(true), border_width]
	if _textures.has(key):
		return _textures[key] as ImageTexture
	var img := Image.create(diameter, diameter, false, Image.FORMAT_RGBA8)
	var center := (float(diameter) - 1.0) * 0.5
	var outer := float(diameter) * 0.5 - 0.6
	for y in diameter:
		for x in diameter:
			var d := Vector2(float(x) - center, float(y) - center).length()
			var col := Color(0.0, 0.0, 0.0, 0.0)
			if d <= outer:
				col = border if d > outer - float(border_width) else fill
				if d < outer * 0.42 and x < center - outer * 0.18 and y < center - outer * 0.18:
					col = fill.lerp(WHITE, 0.42)
			img.set_pixel(x, y, col)
	var tex := ImageTexture.create_from_image(img)
	_textures[key] = tex
	return tex


static func make_swatch_texture(fill: Color, diameter: int = 24, border: Color = INK) -> ImageTexture:
	return circle_texture(fill, diameter, border, 3)


static func palette_swatch(gameplay: Dictionary, palette_id: String, diameter: int = 24) -> Texture2D:
	return make_swatch_texture(palette_color(gameplay, palette_id, "main"), diameter, INK)


static func _switch_texture(checked: bool) -> ImageTexture:
	var key := "switch:%s" % ("on" if checked else "off")
	if _textures.has(key):
		return _textures[key] as ImageTexture
	var w := 68
	var h := 38
	var radius := 19.0
	var border := 3
	var knob_x := 49.0 if checked else 19.0
	var knob_y := 19.0
	var knob_radius := 12.5
	var track_fill := MINT if checked else Color(0.843137, 0.913725, 0.925490, 1.0)
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	for y in h:
		for x in w:
			var px := float(x) + 0.5
			var py := float(y) + 0.5
			var qx := maxf(absf(px - float(w) * 0.5) - (float(w) * 0.5 - radius - 1.5), 0.0)
			var qy := maxf(absf(py - float(h) * 0.5) - (float(h) * 0.5 - radius - 1.5), 0.0)
			var dist := sqrt(qx * qx + qy * qy) - radius
			var col := Color(0.0, 0.0, 0.0, 0.0)
			if dist <= 0.0:
				col = INK if dist > -float(border) else track_fill
			var kd := Vector2(px - knob_x, py - knob_y).length()
			if kd <= knob_radius + 1.5:
				if kd <= knob_radius:
					col = WHITE
					if kd > knob_radius - float(border):
						col = INK
				elif dist <= 0.0:
					col = INK
			img.set_pixel(x, y, col)
	var tex := ImageTexture.create_from_image(img)
	_textures[key] = tex
	return tex


static func _grabber_texture(highlight: bool = false) -> ImageTexture:
	var key := "grabber:%s" % ("hover" if highlight else "normal")
	if _textures.has(key):
		return _textures[key] as ImageTexture
	var d := 34
	var img := Image.create(d, d, false, Image.FORMAT_RGBA8)
	var c := (float(d) - 1.0) * 0.5
	var r := float(d) * 0.5 - 1.0
	var fill := SUN_HOVER if highlight else SUN
	for y in d:
		for x in d:
			var dv := Vector2(float(x) - c, float(y) - c)
			var length := dv.length()
			var col := Color(0.0, 0.0, 0.0, 0.0)
			if length <= r:
				col = INK if length > r - 3.0 else fill
				if length < r * 0.42 and dv.x < 0.0 and dv.y < 0.0:
					col = fill.lerp(WHITE, 0.55)
			img.set_pixel(x, y, col)
	var tex := ImageTexture.create_from_image(img)
	_textures[key] = tex
	return tex


# ---------------------------------------------------------------------------
# Theme
# ---------------------------------------------------------------------------

static func button_role(role: String) -> Dictionary:
	match role:
		"primary":
			return {"bg": CORAL, "hover": CORAL_HOVER, "pressed": CORAL_PRESSED, "fg": WHITE, "border": INK}
		"danger":
			return {"bg": DANGER, "hover": DANGER_HOVER, "pressed": DANGER_PRESSED, "fg": WHITE, "border": INK}
		"mint":
			return {"bg": MINT, "hover": MINT_HOVER, "pressed": MINT_PRESSED, "fg": INK, "border": INK}
		"sun":
			return {"bg": SUN, "hover": SUN_HOVER, "pressed": SUN_PRESSED, "fg": INK, "border": INK}
		"violet":
			return {"bg": VIOLET, "hover": VIOLET_HOVER, "pressed": VIOLET_PRESSED, "fg": WHITE, "border": INK}
		"dark":
			return {"bg": INK, "hover": Color(0.133333, 0.258824, 0.380392, 1.0), "pressed": Color(0.062745, 0.152941, 0.243137, 1.0), "fg": WHITE, "border": INK}
		"quiet":
			return {"bg": Color(1.0, 1.0, 1.0, 0.0), "hover": CARD_ALT, "pressed": SUN_PALE, "fg": INK, "border": Color(0.0, 0.0, 0.0, 0.0), "no_shadow": true}
		"ghost_white":
			return {"bg": Color(1.0, 1.0, 1.0, 0.0), "hover": Color(1.0, 1.0, 1.0, 0.18), "pressed": Color(1.0, 1.0, 1.0, 0.26), "fg": WHITE, "border": Color(0.0, 0.0, 0.0, 0.0), "no_shadow": true}
		"palette":
			return {"bg": CARD_ALT, "hover": SUN_PALE, "pressed": SUN, "fg": INK, "border": INK, "compact": true}
		"palette_selected":
			return {"bg": SUN, "hover": SUN_HOVER, "pressed": SUN_PRESSED, "fg": INK, "border": INK, "compact": true, "selected": true}
		_:
			return {"bg": CARD, "hover": SUN_PALE, "pressed": SUN, "fg": INK, "border": INK}


static func _stylebox(
		fill: Color, border: Color, border_width: int, radius: int,
		pad_h: float, pad_top: float, pad_bottom: float,
		with_shadow: bool, shadow_offset: Vector2 = Vector2(2.0, 4.0), shadow_size: int = 4
) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = fill
	sb.border_color = border
	sb.set_border_width_all(border_width)
	sb.set_corner_radius_all(radius)
	sb.content_margin_left = pad_h
	sb.content_margin_right = pad_h
	sb.content_margin_top = pad_top
	sb.content_margin_bottom = pad_bottom
	if with_shadow:
		sb.shadow_color = NAVY_SHADOW
		sb.shadow_size = shadow_size
		sb.shadow_offset = shadow_offset
	return sb


static func _button_boxes(role: String, glyph: bool, icon: bool) -> Dictionary:
	var pal: Dictionary = button_role(role)
	var compact := bool(pal.get("compact", false))
	var radius := 14 if compact else 16
	var left_margin := 16.0
	if glyph:
		left_margin = 62.0
	elif icon:
		left_margin = 14.0
	var right_margin := 14.0 if (glyph or icon) else 22.0
	var grey_border := Color(0.309804, 0.431373, 0.450980, 0.58)
	var normal := _stylebox(pal["bg"], pal["border"], 3, radius, left_margin, 8.0, 12.0, not bool(pal.get("no_shadow", false)))
	# Uniform left/right margins (the helper takes one horizontal value).
	normal.content_margin_right = right_margin
	var hover := _stylebox(pal["hover"], pal["border"], 3, radius, left_margin, 7.0, 13.0, not bool(pal.get("no_shadow", false)), Vector2(2.0, 5.0))
	hover.content_margin_right = right_margin
	var pressed := _stylebox(pal["pressed"], pal["border"], 3, radius, left_margin, 11.0, 9.0, not bool(pal.get("no_shadow", false)), Vector2(1.0, 1.0), 1)
	pressed.content_margin_right = right_margin
	var disabled := _stylebox(DISABLED_BG, grey_border, 3, radius, left_margin, 8.0, 12.0, false)
	disabled.content_margin_right = right_margin
	var focus := StyleBoxFlat.new()
	focus.bg_color = Color(0.0, 0.0, 0.0, 0.0)
	focus.set_border_width_all(0)
	focus.set_corner_radius_all(radius)
	return {"normal": normal, "hover": hover, "pressed": pressed, "disabled": disabled, "focus": focus}


static func _install_button_theme(theme: Theme, role: String) -> void:
	var pal: Dictionary = button_role(role)
	var boxes: Dictionary = _button_boxes(role, false, false)
	for key in ["normal", "hover", "pressed", "disabled", "focus"]:
		theme.set_stylebox(str(key), "Button", boxes[key] as StyleBox)
	theme.set_font("font", "Button", font("semi"))
	theme.set_font_size("font_size", "Button", 23)
	theme.set_color("font_color", "Button", pal["fg"])
	theme.set_color("font_hover_color", "Button", pal["fg"])
	theme.set_color("font_pressed_color", "Button", pal["fg"])
	theme.set_color("font_focus_color", "Button", pal["fg"])
	theme.set_color("font_hover_pressed_color", "Button", pal["fg"])
	theme.set_color("font_disabled_color", "Button", DISABLED_INK)
	theme.set_color("icon_normal_color", "Button", WHITE)
	theme.set_color("icon_hover_color", "Button", WHITE)
	theme.set_color("icon_pressed_color", "Button", WHITE)
	theme.set_color("icon_hover_pressed_color", "Button", WHITE)
	theme.set_color("icon_focus_color", "Button", WHITE)
	theme.set_color("icon_disabled_color", "Button", WHITE)


static func make_theme(_gameplay: Dictionary = {}) -> Theme:
	var theme := Theme.new()
	theme.default_font = font("regular")
	theme.default_font_size = 22
	theme.set_color("font_color", "Label", INK)
	theme.set_font("font", "Label", font("regular"))
	_install_button_theme(theme, "secondary")

	# Text inputs
	var field_normal := _field_style(FIELD, INK, 3)
	var field_focus := _field_style(WHITE, CORAL, 4)
	theme.set_stylebox("normal", "LineEdit", field_normal)
	theme.set_stylebox("focus", "LineEdit", _field_style(Color(0, 0, 0, 0), CORAL, 4))
	theme.set_stylebox("read_only", "LineEdit", field_normal)
	theme.set_font("font", "LineEdit", font("semi"))
	theme.set_font_size("font_size", "LineEdit", 22)
	theme.set_color("font_color", "LineEdit", INK)
	theme.set_color("font_placeholder_color", "LineEdit", Color(INK_SOFT.r, INK_SOFT.g, INK_SOFT.b, 0.66))
	theme.set_color("font_selected_color", "LineEdit", WHITE)
	theme.set_color("selection_color", "LineEdit", VIOLET)
	theme.set_color("caret_color", "LineEdit", CORAL)
	theme.set_color("font_uneditable_color", "LineEdit", DISABLED_INK)
	theme.set_stylebox("normal", "TextEdit", field_normal)

	# Sliders: chunky track, sun grabber.
	var track := _stylebox(Color(0.815686, 0.890196, 0.901961, 1.0), INK, 2, 7, 0.0, 5.0, 5.0, false)
	track.shadow_size = 0
	var fill_track := StyleBoxFlat.new()
	fill_track.bg_color = MINT
	fill_track.set_border_width_all(0)
	fill_track.set_corner_radius_all(7)
	fill_track.content_margin_top = 5.0
	fill_track.content_margin_bottom = 5.0
	theme.set_stylebox("slider", "HSlider", track)
	theme.set_stylebox("grabber_area", "HSlider", fill_track)
	theme.set_stylebox("grabber_area_highlight", "HSlider", fill_track)
	theme.set_icon("grabber", "HSlider", _grabber_texture(false))
	theme.set_icon("grabber_highlight", "HSlider", _grabber_texture(true))
	theme.set_icon("grabber_disabled", "HSlider", _grabber_texture(false))

	# Toggle switches.
	theme.set_icon("checked", "CheckButton", _switch_texture(true))
	theme.set_icon("unchecked", "CheckButton", _switch_texture(false))
	theme.set_icon("checked_disabled", "CheckButton", _switch_texture(true))
	theme.set_icon("unchecked_disabled", "CheckButton", _switch_texture(false))
	theme.set_stylebox("normal", "CheckButton", StyleBoxEmpty.new())
	theme.set_stylebox("hover", "CheckButton", StyleBoxEmpty.new())
	theme.set_stylebox("pressed", "CheckButton", StyleBoxEmpty.new())
	theme.set_stylebox("disabled", "CheckButton", StyleBoxEmpty.new())
	theme.set_stylebox("focus", "CheckButton", StyleBoxEmpty.new())
	theme.set_stylebox("hover_pressed", "CheckButton", StyleBoxEmpty.new())
	theme.set_stylebox("normal", "CheckBox", StyleBoxEmpty.new())
	theme.set_stylebox("hover", "CheckBox", StyleBoxEmpty.new())
	theme.set_stylebox("pressed", "CheckBox", StyleBoxEmpty.new())
	theme.set_stylebox("focus", "CheckBox", StyleBoxEmpty.new())
	theme.set_color("font_color", "CheckButton", INK)
	theme.set_color("font_color", "CheckBox", INK)
	theme.set_font("font", "CheckButton", font("semi"))
	theme.set_font_size("font_size", "CheckButton", 20)

	# Tooltips (if a future control asks for one).
	theme.set_stylebox("panel", "TooltipPanel", _field_style(INK, INK, 0))
	theme.set_color("font_color", "TooltipLabel", CARD)
	theme.set_font("font", "TooltipLabel", font("regular"))
	theme.set_font_size("font_size", "TooltipLabel", 18)
	return theme


static func _field_style(fill: Color, border: Color, border_width: int) -> StyleBoxFlat:
	return _stylebox(fill, border, border_width, 16, 18.0, 10.0, 12.0, false)


# ---------------------------------------------------------------------------
# Buttons, labels, badges and cards
# ---------------------------------------------------------------------------

static func add_focus_ring(control: Control) -> void:
	if control == null or control.has_node("StickerFocusRing"):
		return
	var ring: Control = StickerFocusRingScript.new()
	ring.name = "StickerFocusRing"
	control.add_child(ring)


static func style_button(button: Button, role: String = "secondary", font_size: int = 23) -> void:
	var pal: Dictionary = button_role(role)
	var glyph_kind := str(button.get("glyph_kind")) if button.get("glyph_kind") != null else ""
	var has_icon := button.icon != null
	var boxes: Dictionary = _button_boxes(role, glyph_kind != "", has_icon)
	for key in ["normal", "hover", "pressed", "disabled", "focus"]:
		button.add_theme_stylebox_override(str(key), boxes[key] as StyleBox)
	button.add_theme_font_override("font", font("semi"))
	button.add_theme_font_size_override("font_size", font_size)
	button.add_theme_color_override("font_color", pal["fg"])
	button.add_theme_color_override("font_hover_color", pal["fg"])
	button.add_theme_color_override("font_pressed_color", pal["fg"])
	button.add_theme_color_override("font_focus_color", pal["fg"])
	button.add_theme_color_override("font_hover_pressed_color", pal["fg"])
	button.add_theme_color_override("font_disabled_color", DISABLED_INK)
	# Swatches keep their colour when disabled; they are informative, not decoration.
	for color_name in ["icon_normal_color", "icon_hover_color", "icon_pressed_color",
			"icon_hover_pressed_color", "icon_focus_color", "icon_disabled_color"]:
		button.add_theme_color_override(color_name, WHITE)
	button.add_theme_constant_override("icon_max_width", 22)
	button.add_theme_constant_override("h_separation", 8)
	if glyph_kind != "":
		button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button.glyph_tint = pal["fg"] as Color
		button.glyph_disabled_tint = DISABLED_INK
		button.add_theme_constant_override("outline_size", 0)
		button.queue_redraw()
	else:
		button.alignment = HORIZONTAL_ALIGNMENT_CENTER


static func style_palette_button(button: Button, selected: bool) -> void:
	style_button(button, "palette_selected" if selected else "palette", 18)


static func make_button(
		text: String, _gameplay: Dictionary, min_size: Vector2,
		role: String = "secondary", glyph_kind: String = "", font_size: int = 23
) -> Button:
	var button: Button = StickerButtonScript.new()
	button.text = text
	button.custom_minimum_size = min_size
	button.focus_mode = Control.FOCUS_ALL
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	button.glyph_kind = glyph_kind
	button.glyph_tint = INK
	button.glyph_disabled_tint = DISABLED_INK
	style_button(button, role, font_size)
	add_focus_ring(button)
	return button


static func make_label(
		text: String, font_size: int, color: Color = INK,
		kind: String = "regular", alignment: int = HORIZONTAL_ALIGNMENT_CENTER
) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_override("font", font(kind))
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.horizontal_alignment = alignment
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


static func make_pixel_label(
		text: String, font_size: int, color: Color = INK,
		alignment: int = HORIZONTAL_ALIGNMENT_CENTER
) -> Label:
	return make_label(text, font_size, color, "display", alignment)


static func make_glyph(kind: String, tint: Color = INK, glyph_size: float = 28.0) -> Control:
	var glyph: Control = StickerGlyphScript.new()
	glyph.configure(kind, tint, glyph_size)
	return glyph


static func tone_palette(tone: String) -> Dictionary:
	match tone:
		"coral", "primary":
			return {"bg": CORAL, "fg": WHITE}
		"mint", "success":
			return {"bg": MINT, "fg": INK}
		"sun", "warning":
			return {"bg": SUN, "fg": INK}
		"violet":
			return {"bg": VIOLET, "fg": WHITE}
		"violet_light":
			return {"bg": VIOLET_LIGHT, "fg": INK}
		"ink", "dark":
			return {"bg": INK, "fg": WHITE}
		"light":
			return {"bg": CARD_ALT, "fg": INK}
		_:
			return {"bg": SUN, "fg": INK}


static func banner_palette(tone: String) -> Dictionary:
	match tone:
		"error", "danger":
			return {"bg": CORAL_PALE, "fg": Color(0.545098, 0.164706, 0.129412, 1.0), "glyph": "warning"}
		"success":
			return {"bg": MINT_PALE, "fg": INK, "glyph": "check"}
		"warning":
			return {"bg": SUN_PALE, "fg": INK, "glyph": "warning"}
		_:
			return {"bg": VIOLET_PALE, "fg": INK, "glyph": "info"}


static func make_pill(
		text: String, glyph_kind: String, fill: Color, foreground: Color,
		font_size: int = 20, radius: int = 16, padding_h: float = 16.0,
		padding_v: float = 8.0, with_shadow: bool = true
) -> PanelContainer:
	var panel: PanelContainer = StickerPanelScript.new()
	panel.configure(fill, INK, 3, radius, padding_h, padding_v,
		Vector2(4.0, 4.0) if with_shadow else Vector2.ZERO)
	panel.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var row := HBoxContainer.new()
	row.name = "PillRow"
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 8)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_child(row)
	if glyph_kind != "":
		var glyph := make_glyph(glyph_kind, foreground, float(font_size) + 6.0)
		glyph.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(glyph)
	var label := make_label(text, font_size, foreground, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	label.name = "BadgeLabel"
	label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	label.add_theme_constant_override("line_spacing", 2)
	row.add_child(label)
	return panel


static func make_badge(text: String, tone: String = "sun", glyph_kind: String = "", font_size: int = 18) -> PanelContainer:
	var pal: Dictionary = tone_palette(tone)
	return make_pill(text, glyph_kind, pal["bg"] as Color, pal["fg"] as Color, font_size, 14, 13.0, 6.0, true)


static func make_icon_tile(kind: String, fill: Color = SUN, tint: Color = INK, side: float = 58.0, radius: int = 18) -> PanelContainer:
	var panel: PanelContainer = StickerPanelScript.new()
	panel.configure(fill, INK, 3, radius, 11.0, 11.0, Vector2(4.0, 4.0))
	panel.custom_minimum_size = Vector2(side, side)
	panel.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var glyph := make_glyph(kind, tint, side - 28.0)
	glyph.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	glyph.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	panel.add_child(glyph)
	return panel


static func make_card(
		radius: int = 26, fill: Color = CARD, border: Color = INK,
		border_width: int = 4, padding_h: float = 32.0, padding_v: float = 28.0,
		shadow: Vector2 = Vector2(7.0, 7.0), shadow_color: Color = NAVY_SHADOW
) -> PanelContainer:
	var panel: PanelContainer = StickerPanelScript.new()
	panel.configure(fill, border, border_width, radius, padding_h, padding_v, shadow, shadow_color)
	return panel


static func make_banner(text: String, tone: String = "info", glyph_kind: String = "") -> PanelContainer:
	var pal: Dictionary = banner_palette(tone)
	var actual_glyph := glyph_kind if glyph_kind != "" else str(pal["glyph"])
	var panel: PanelContainer = StickerPanelScript.new()
	panel.configure(pal["bg"] as Color, INK, 3, 18, 16.0, 10.0, Vector2(3.0, 3.0))
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var row := HBoxContainer.new()
	row.name = "BannerRow"
	row.add_theme_constant_override("separation", 10)
	row.alignment = BoxContainer.ALIGNMENT_BEGIN
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_child(row)
	var glyph := make_glyph(actual_glyph, pal["fg"] as Color, 26.0)
	glyph.name = "BannerGlyph"
	glyph.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(glyph)
	var label := make_label(text, 20, pal["fg"] as Color, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	label.name = "BannerLabel"
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	row.add_child(label)
	return panel


static func apply_banner(banner: Control, banner_text: String, tone: String = "info") -> void:
	if banner == null or not is_instance_valid(banner):
		return
	var pal: Dictionary = banner_palette(tone)
	if banner.has_method("set_fill"):
		banner.call("set_fill", pal["bg"] as Color)
	var label = banner.find_child("BannerLabel", true, false)
	if label is Label:
		(label as Label).text = banner_text
		(label as Label).add_theme_color_override("font_color", pal["fg"] as Color)
	var glyph = banner.find_child("BannerGlyph", true, false)
	if glyph != null and glyph.has_method("configure"):
		glyph.call("configure", str(pal["glyph"]), pal["fg"] as Color, 26.0)
	banner.visible = banner_text != ""


static func make_divider(height: float = 2.0, color: Color = NAVY_SOFT) -> ColorRect:
	var line := ColorRect.new()
	line.color = color
	line.custom_minimum_size = Vector2(0.0, height)
	line.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return line


static func make_scrim() -> ColorRect:
	var dim := ColorRect.new()
	dim.name = "Dim"
	dim.color = SCRIM
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	return dim


static func add_background(screen: Control, _gameplay: Dictionary, variant: String = "cards") -> Control:
	var bg: Control = StickerBackdropScript.new()
	bg.name = "Background"
	bg.configure(variant)
	bg.z_index = -100
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	screen.add_child(bg)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	return bg


static func muted(color: Color, alpha: float = 0.16) -> Color:
	return Color(color.r, color.g, color.b, alpha)
