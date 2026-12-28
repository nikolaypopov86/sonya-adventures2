extends RefCounted
## Shared look & feel for the "Night Forest" visual language (ui.md, variant C).
##
## One palette, one typography and one set of surfaces for every menu-style
## screen. Values live only here; screens ask for roles (primary/secondary/
## danger/quiet buttons, cards, fields, headings) instead of raw colours.
## `menu_background_color` from gameplay.ui is kept for compatibility but the
## dark theme intentionally ignores it.

# --- palette (ui.md §4.3) ----------------------------------------------------
const BG_DEEP := Color("0d1a21")
const SURFACE := Color("17313a")
const SURFACE_RAISED := Color("203d46")
const CHIP := Color("2a4c56")
const LINE := Color("34535c")
const LINE_SOFT := Color(0.204, 0.325, 0.361, 0.55)
const TEXT := Color("f4f1e8")
const MUTED := Color("a6babd")
const PRIMARY := Color("ffc857")
const PRIMARY_HOVER := Color("ffd67a")
const PRIMARY_PRESSED := Color("e5b348")
const PRIMARY_INK := Color("15120c")
const SECONDARY := Color("67d5c5")
const SECONDARY_HOVER := Color("86e1d5")
const SECONDARY_PRESSED := Color("55b8aa")
const SUCCESS := Color("7ddc9c")
const DANGER := Color("ff8a7a")
const DANGER_HOVER := Color("3a2527")
const DANGER_PRESSED := Color("2b1b1d")
const FOCUS := Color("ffe08a")
const DISABLED_BG := Color("12262d")
const DISABLED_INK := Color("7b9196")
const SCRIM := Color(0.018, 0.036, 0.046, 0.74)
const HUD_SURFACE_RGB := Color(10.0 / 255.0, 26.0 / 255.0, 28.0 / 255.0)
const HUD_INK := Color("f6f1e5")
const HUD_GOLD := Color("ffc857")

const HUD_OPACITY_MIN := 0.2
const HUD_OPACITY_MAX := 1.0
const HUD_OPACITY_DEFAULT := 0.86
const HUD_OPACITY_STEP := 0.01

# --- shape and typography ----------------------------------------------------
const RADIUS := 4
const FOCUS_WIDTH := 3
const BUTTON_PAD_H := 20.0
const BUTTON_PAD_V := 10.0
const TITLE_FONT_SIZE := 56
const H1_FONT_SIZE := 40
const H2_FONT_SIZE := 28
const BODY_FONT_SIZE := 22
const CAPTION_FONT_SIZE := 18

const FONT_DISPLAY_PATH := "res://assets/fonts/PixelOperator8-Bold.ttf"
const FONT_REGULAR_PATH := "res://assets/fonts/Roboto/Roboto-Regular.ttf"
const FONT_SEMIBOLD_PATH := "res://assets/fonts/Roboto/Roboto-SemiBold.ttf"
const FONT_BOLD_PATH := "res://assets/fonts/Roboto/Roboto-Bold.ttf"

# Kept for backwards compatibility with the old ui_kit API.
const DEFAULT_MENU_BG := BG_DEEP
const DEFAULT_MENU_FONT_SIZE := 20

const BACKGROUND_ART := [
	["res://content/layers/map_18/06_Platforms.png", Color(0.40, 0.52, 0.52, 1.0)],
	["res://content/layers/map_01/08_Clouds.png", Color(0.26, 0.44, 0.50, 1.0)],
]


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


## The menu background token is part of the dark "Night Forest" theme.
static func menu_bg_color(_gameplay: Dictionary) -> Color:
	return BG_DEEP


static func menu_font_size(gameplay: Dictionary) -> int:
	var size := int(ui_config(gameplay).get("menu_font_size", DEFAULT_MENU_FONT_SIZE))
	if size <= 0:
		size = DEFAULT_MENU_FONT_SIZE
	return size


static func display_font() -> Font:
	return _load_font(FONT_DISPLAY_PATH)


static func regular_font() -> Font:
	return _load_font(FONT_REGULAR_PATH)


static func semibold_font() -> Font:
	return _load_font(FONT_SEMIBOLD_PATH)


static func bold_font() -> Font:
	return _load_font(FONT_BOLD_PATH)


static func _load_font(path: String) -> Font:
	if path != "" and ResourceLoader.exists(path):
		var res = load(path)
		if res is Font:
			return res as Font
	return null


static func format_slider_value(value: float) -> String:
	return "%.2f" % value


# ---------------------------------------------------------------------------
# Theme
# ---------------------------------------------------------------------------

static func make_theme(gameplay: Dictionary) -> Theme:
	var theme := Theme.new()
	theme.default_font_size = menu_font_size(gameplay)
	var regular := regular_font()
	if regular != null:
		theme.default_font = regular

	# Labels: warm white ink by default.
	theme.set_color("font_color", "Label", TEXT)

	# Buttons: flat dark "secondary" surface; roles override fonts/styles.
	var semibold := semibold_font()
	if semibold != null:
		theme.set_font("font", "Button", semibold)
	theme.set_font_size("font_size", "Button", menu_font_size(gameplay))
	for role_style in _role_styles("secondary"):
		theme.set_stylebox(role_style[0], "Button", role_style[1])
	for role_color in _role_colors("secondary"):
		theme.set_color(role_color[0], "Button", role_color[1])
	theme.set_stylebox("focus", "Button", _focus_style())

	# Inputs.
	var field := make_field_style()
	theme.set_stylebox("normal", "LineEdit", field)
	theme.set_stylebox("focus", "LineEdit", make_field_focus_style())
	theme.set_stylebox("read_only", "LineEdit", field)
	if semibold != null:
		theme.set_font("font", "LineEdit", semibold)
	theme.set_font_size("font_size", "LineEdit", menu_font_size(gameplay) + 2)
	theme.set_color("font_color", "LineEdit", TEXT)
	theme.set_color("font_placeholder_color", "LineEdit", Color(MUTED.r, MUTED.g, MUTED.b, 0.65))
	theme.set_color("caret_color", "LineEdit", FOCUS)
	theme.set_color("selection_color", "LineEdit", Color(SECONDARY.r, SECONDARY.g, SECONDARY.b, 0.35))

	# Panels.
	theme.set_stylebox("panel", "PanelContainer", make_card_style())

	# Sliders: 8 px track, teal filled part, amber focus frame.
	theme.set_stylebox("slider", "HSlider", _slider_track_style())
	theme.set_stylebox("grabber_area", "HSlider", _slider_fill_style())
	theme.set_stylebox("grabber_area_highlight", "HSlider", _slider_fill_style(true))
	theme.set_stylebox("focus", "HSlider", _focus_style())

	# Toggles keep the engine's icons but use the theme ink/focus.
	theme.set_color("font_color", "CheckButton", TEXT)
	theme.set_color("font_hover_color", "CheckButton", TEXT)
	theme.set_color("font_pressed_color", "CheckButton", TEXT)
	theme.set_color("font_focus_color", "CheckButton", TEXT)
	theme.set_color("font_hover_pressed_color", "CheckButton", TEXT)
	theme.set_color("font_disabled_color", "CheckButton", DISABLED_INK)
	theme.set_stylebox("focus", "CheckButton", _focus_style())
	theme.set_stylebox("focus", "CheckBox", _focus_style())

	# Tooltips and popups on dark surfaces.
	theme.set_stylebox("panel", "PopupMenu", make_card_style(8.0, 8.0, SURFACE, LINE))
	theme.set_stylebox("panel", "TooltipPanel", make_card_style(8.0, 6.0, SURFACE_RAISED, LINE))
	theme.set_color("font_color", "TooltipLabel", TEXT)
	theme.set_color("font_color", "PopupMenu", TEXT)
	theme.set_color("font_hover_color", "PopupMenu", PRIMARY)

	# Dialogs (ConfirmationDialog used for "close the paused solo run?").
	theme.set_stylebox("panel", "AcceptDialog", make_card_style(24.0, 24.0, SURFACE, LINE))
	theme.set_stylebox("panel", "Window", make_card_style(24.0, 24.0, SURFACE, LINE))
	theme.set_color("title_color", "Window", TEXT)
	return theme


static func _focus_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, 0)
	sb.draw_center = false
	sb.border_color = FOCUS
	sb.set_border_width_all(FOCUS_WIDTH)
	sb.set_corner_radius_all(RADIUS)
	return sb


static func _button_style(bg: Color, border: Color, border_width: int = 1, pad_h: float = BUTTON_PAD_H, pad_v: float = BUTTON_PAD_V) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(border_width)
	sb.set_corner_radius_all(RADIUS)
	sb.content_margin_left = pad_h
	sb.content_margin_right = pad_h
	sb.content_margin_top = pad_v
	sb.content_margin_bottom = pad_v
	return sb


## Returns [stylebox_name, StyleBox] pairs for a button role.
static func _role_styles(role: String) -> Array:
	var out: Array = []
	match role:
		"primary":
			out.append(["normal", _button_style(PRIMARY, PRIMARY_PRESSED, 1)])
			out.append(["hover", _button_style(PRIMARY_HOVER, PRIMARY, 1)])
			out.append(["pressed", _button_style(PRIMARY_PRESSED, PRIMARY_PRESSED, 1)])
			out.append(["disabled", _button_style(DISABLED_BG, Color(LINE.r, LINE.g, LINE.b, 0.5), 1)])
		"danger":
			out.append(["normal", _button_style(SURFACE, Color(DANGER.r, DANGER.g, DANGER.b, 0.75), 1)])
			out.append(["hover", _button_style(DANGER_HOVER, DANGER, 1)])
			out.append(["pressed", _button_style(DANGER_PRESSED, DANGER, 1)])
			out.append(["disabled", _button_style(DISABLED_BG, Color(LINE.r, LINE.g, LINE.b, 0.5), 1)])
		"quiet":
			out.append(["normal", _button_style(Color(0, 0, 0, 0), Color(0, 0, 0, 0), 0)])
			out.append(["hover", _button_style(SURFACE_RAISED, LINE_SOFT, 1)])
			out.append(["pressed", _button_style(SURFACE, LINE_SOFT, 1)])
			out.append(["disabled", _button_style(Color(0, 0, 0, 0), Color(0, 0, 0, 0), 0)])
		_:
			out.append(["normal", _button_style(SURFACE_RAISED, LINE, 1)])
			out.append(["hover", _button_style(CHIP, SECONDARY, 1)])
			out.append(["pressed", _button_style(SURFACE, SECONDARY, 1)])
			out.append(["disabled", _button_style(DISABLED_BG, Color(LINE.r, LINE.g, LINE.b, 0.5), 1)])
	return out


## Returns [color_name, Color] pairs for a button role's text states.
static func _role_colors(role: String) -> Array:
	match role:
		"primary":
			return [
				["font_color", PRIMARY_INK], ["font_hover_color", PRIMARY_INK],
				["font_pressed_color", PRIMARY_INK], ["font_focus_color", PRIMARY_INK],
				["font_hover_pressed_color", PRIMARY_INK], ["font_disabled_color", DISABLED_INK],
			]
		"danger":
			return [
				["font_color", DANGER], ["font_hover_color", DANGER],
				["font_pressed_color", DANGER], ["font_focus_color", DANGER],
				["font_hover_pressed_color", DANGER], ["font_disabled_color", DISABLED_INK],
			]
		"quiet":
			return [
				["font_color", MUTED], ["font_hover_color", TEXT],
				["font_pressed_color", TEXT], ["font_focus_color", TEXT],
				["font_hover_pressed_color", TEXT], ["font_disabled_color", DISABLED_INK],
			]
		_:
			return [
				["font_color", TEXT], ["font_hover_color", TEXT],
				["font_pressed_color", TEXT], ["font_focus_color", TEXT],
				["font_hover_pressed_color", TEXT], ["font_disabled_color", DISABLED_INK],
			]


static func apply_button_role(button: Button, role: String, font_size: int = -1) -> void:
	for pair in _role_styles(role):
		button.add_theme_stylebox_override(str(pair[0]), pair[1])
	for pair in _role_colors(role):
		button.add_theme_color_override(str(pair[0]), pair[1])
	if font_size > 0:
		button.add_theme_font_size_override("font_size", font_size)
	var semibold := semibold_font()
	if semibold != null:
		button.add_theme_font_override("font", semibold)


static func make_button(text: String, gameplay: Dictionary, min_size: Vector2, role: String = "secondary") -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = min_size
	b.focus_mode = Control.FOCUS_ALL
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	apply_button_role(b, role, menu_font_size(gameplay))
	return b


static func make_label(text: String, font_size: int, color: Color = TEXT, align: int = HORIZONTAL_ALIGNMENT_CENTER, font_kind: String = "") -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", color)
	var font := _font_for_kind(font_kind)
	if font != null:
		l.add_theme_font_override("font", font)
	l.horizontal_alignment = align
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


## Pixel-font heading (display / H1 / H2), left-aligned warm white by default.
static func make_heading(text: String, font_size: int = H1_FONT_SIZE, color: Color = TEXT, align: int = HORIZONTAL_ALIGNMENT_LEFT) -> Label:
	return make_label(text, font_size, color, align, "display")


static func _font_for_kind(kind: String) -> Font:
	match kind:
		"display":
			return display_font()
		"regular":
			return regular_font()
		"semibold":
			return semibold_font()
		"bold":
			return bold_font()
	return null


static func make_divider(color: Color = LINE_SOFT, height: float = 1.0) -> ColorRect:
	var line := ColorRect.new()
	line.color = color
	line.custom_minimum_size = Vector2(0.0, height)
	line.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return line


# ---------------------------------------------------------------------------
# Surfaces
# ---------------------------------------------------------------------------

static func make_card_style(pad_h: float = 24.0, pad_v: float = 24.0, bg: Color = SURFACE, border: Color = LINE, radius: int = RADIUS, border_width: int = 1) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(border_width)
	sb.set_corner_radius_all(radius)
	sb.content_margin_left = pad_h
	sb.content_margin_right = pad_h
	sb.content_margin_top = pad_v
	sb.content_margin_bottom = pad_v
	return sb


static func make_panel(style_kind: String = "card", pad_h: float = 28.0, pad_v: float = 24.0) -> PanelContainer:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", panel_style(style_kind, pad_h, pad_v))
	return panel


static func panel_style(style_kind: String, pad_h: float = 28.0, pad_v: float = 24.0) -> StyleBoxFlat:
	match style_kind:
		"raised":
			return make_card_style(pad_h, pad_v, SURFACE_RAISED, LINE)
		"inset":
			return make_card_style(pad_h, pad_v, BG_DEEP, LINE)
		"focus":
			return make_card_style(pad_h, pad_v, SURFACE, FOCUS, RADIUS, 2)
		"chip":
			return make_card_style(pad_h, pad_v, CHIP, LINE)
	return make_card_style(pad_h, pad_v, SURFACE, LINE)


static func make_scrim(parent: Control, node_name: String = "Dim") -> ColorRect:
	var dim := ColorRect.new()
	dim.name = node_name
	dim.color = SCRIM
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	parent.add_child(dim)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	return dim


# ---------------------------------------------------------------------------
# Fields and sliders
# ---------------------------------------------------------------------------

static func make_field_style(pad_h: float = 14.0, pad_v: float = 10.0) -> StyleBoxFlat:
	return make_card_style(pad_h, pad_v, BG_DEEP, LINE)


static func make_field_focus_style(pad_h: float = 14.0, pad_v: float = 10.0) -> StyleBoxFlat:
	return make_card_style(pad_h, pad_v, BG_DEEP, FOCUS, RADIUS, 2)


static func style_field(field: LineEdit, font_size: int, min_size: Vector2 = Vector2.ZERO) -> void:
	field.focus_mode = Control.FOCUS_ALL
	field.mouse_default_cursor_shape = Control.CURSOR_IBEAM
	field.custom_minimum_size = min_size
	field.add_theme_font_size_override("font_size", font_size)
	var semibold := semibold_font()
	if semibold != null:
		field.add_theme_font_override("font", semibold)
	field.add_theme_color_override("font_color", TEXT)
	field.add_theme_color_override("font_placeholder_color", Color(MUTED.r, MUTED.g, MUTED.b, 0.65))
	field.add_theme_color_override("caret_color", FOCUS)
	field.add_theme_color_override("selection_color", Color(SECONDARY.r, SECONDARY.g, SECONDARY.b, 0.35))
	field.add_theme_stylebox_override("normal", make_field_style())
	field.add_theme_stylebox_override("focus", make_field_focus_style())
	field.add_theme_stylebox_override("read_only", make_field_style())


static func make_field(placeholder: String, font_size: int, min_height: float = 52.0) -> LineEdit:
	var field := LineEdit.new()
	field.placeholder_text = placeholder
	style_field(field, font_size, Vector2(0.0, min_height))
	return field


static func make_slider(min_value: float, max_value: float, step: float, value: float) -> HSlider:
	var slider := HSlider.new()
	slider.min_value = min_value
	slider.max_value = max_value
	slider.step = step
	slider.value = clampf(value, min_value, max_value)
	slider.custom_minimum_size = Vector2(180.0, 32.0)
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slider.focus_mode = Control.FOCUS_ALL
	slider.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	slider.add_theme_stylebox_override("focus", _focus_style())
	return slider


static func _slider_track_style() -> StyleBoxFlat:
	var sb := make_card_style(0.0, 0.0, SURFACE_RAISED, LINE, 4, 1)
	sb.content_margin_top = 4.0
	sb.content_margin_bottom = 4.0
	return sb


static func _slider_fill_style(highlight: bool = false) -> StyleBoxFlat:
	var fill_color := SECONDARY_HOVER if highlight else SECONDARY
	var sb := make_card_style(0.0, 0.0, fill_color, fill_color, 4, 0)
	sb.content_margin_top = 4.0
	sb.content_margin_bottom = 4.0
	return sb


# ---------------------------------------------------------------------------
# Background
# ---------------------------------------------------------------------------

## Adds the opaque "Background" node (BG_DEEP) with a darkened baked level
## frame under a veil, so menu screens share the game's pixel art without
## competing with the text. Art is never blurred (nearest filter).
static func add_background(screen: Control, gameplay: Dictionary) -> ColorRect:
	var bg := ColorRect.new()
	bg.name = "Background"
	bg.color = menu_bg_color(gameplay)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	screen.add_child(bg)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for entry in BACKGROUND_ART:
		_add_cover_art(bg, str(entry[0]), entry[1])
	var veil := ColorRect.new()
	veil.name = "Veil"
	veil.color = Color(BG_DEEP.r, BG_DEEP.g, BG_DEEP.b, 0.5)
	veil.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bg.add_child(veil)
	veil.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	return bg


static func _add_cover_art(parent: Control, path: String, tint: Color) -> void:
	if not ResourceLoader.exists(path):
		return
	var res = load(path)
	if not (res is Texture2D):
		return
	var rect := TextureRect.new()
	rect.name = "Art_%s" % path.get_file().get_basename()
	rect.texture = res as Texture2D
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	rect.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	rect.modulate = tint
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(rect)
	rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


## Large pixel cat sprite (nearest-neighbour) for decorative use on the menu.
static func make_cat_sprite(prefix: String, scale: float = 6.0) -> TextureRect:
	var rect := TextureRect.new()
	rect.name = "CatSprite"
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	rect.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if prefix != "":
		var path := "%s_idle0.png" % prefix
		if ResourceLoader.exists(path):
			var res = load(path)
			if res is Texture2D:
				rect.texture = res as Texture2D
	rect.custom_minimum_size = Vector2(32.0 * scale, 32.0 * scale)
	rect.size = Vector2(32.0 * scale, 32.0 * scale)
	return rect


## Palette sprite prefix for the currently selected cat, if available.
static func selected_cat_prefix(app, gameplay: Dictionary) -> String:
	var wanted := "orange"
	if app != null and app.has_method("palette_id"):
		wanted = str(app.palette_id())
	elif app != null and typeof(app.get("preferences")) == TYPE_DICTIONARY:
		wanted = str(app.preferences.get("cat_palette", "orange"))
	var pl = gameplay.get("player", {})
	if typeof(pl) == TYPE_DICTIONARY:
		var palettes = pl.get("palettes", [])
		if typeof(palettes) == TYPE_ARRAY:
			for entry in palettes:
				if typeof(entry) == TYPE_DICTIONARY and str(entry.get("id", "")) == wanted:
					return str(entry.get("sprite_prefix", ""))
		return str(pl.get("sprite_prefix", "res://assets/tilesets/cat/cat"))
	return ""
