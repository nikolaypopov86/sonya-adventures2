extends RefCounted
## Shared look & feel for the menu-style screens (built from gameplay.ui).

const DEFAULT_MENU_BG := Color(135.0 / 255.0, 206.0 / 255.0, 235.0 / 255.0, 1.0)
const DEFAULT_MENU_FONT_SIZE := 20
const TITLE_FONT_SIZE := 48  # window height 960 // 20, like the Arcade title

const BUTTON_NORMAL_BG := Color(0.184314, 0.309804, 0.309804)   # dark slate gray
const BUTTON_HOVER_BG := Color(0.254902, 0.411765, 0.411765)
const BUTTON_PRESSED_BG := Color(0.309804, 0.490196, 0.490196)
const BUTTON_DISABLED_BG := Color(0.25, 0.25, 0.25)
const BUTTON_FOCUS_BORDER := Color(1, 1, 1, 1)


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


static func menu_bg_color(gameplay: Dictionary) -> Color:
	return color_from_rgba(ui_config(gameplay).get("menu_background_color", null), DEFAULT_MENU_BG)


static func menu_font_size(gameplay: Dictionary) -> int:
	var size := int(ui_config(gameplay).get("menu_font_size", DEFAULT_MENU_FONT_SIZE))
	if size <= 0:
		size = DEFAULT_MENU_FONT_SIZE
	return size


static func make_theme(gameplay: Dictionary) -> Theme:
	var theme := Theme.new()
	var ui := ui_config(gameplay)
	theme.default_font_size = menu_font_size(gameplay)
	var font_path := str(ui.get("font_menu", ""))
	if font_path != "" and ResourceLoader.exists(font_path):
		var font = load(font_path)
		if font is Font:
			theme.default_font = font as Font
	# Labels: white by default (titles, button captions, slider labels).
	theme.set_color("font_color", "Label", Color.WHITE)
	# Buttons: flat, dark, white text, white focus outline.
	theme.set_stylebox("normal", "Button", _button_style(BUTTON_NORMAL_BG, Color(1, 1, 1, 0), 0))
	theme.set_stylebox("hover", "Button", _button_style(BUTTON_HOVER_BG, Color(1, 1, 1, 0), 0))
	theme.set_stylebox("pressed", "Button", _button_style(BUTTON_PRESSED_BG, Color(1, 1, 1, 0), 0))
	theme.set_stylebox("disabled", "Button", _button_style(BUTTON_DISABLED_BG, Color(1, 1, 1, 0), 0))
	var focus_style := _button_style(Color(1, 1, 1, 0), BUTTON_FOCUS_BORDER, 2)
	focus_style.draw_center = false
	theme.set_stylebox("focus", "Button", focus_style)
	theme.set_color("font_color", "Button", Color.WHITE)
	theme.set_color("font_hover_color", "Button", Color.WHITE)
	theme.set_color("font_pressed_color", "Button", Color.WHITE)
	theme.set_color("font_focus_color", "Button", Color.WHITE)
	theme.set_color("font_hover_pressed_color", "Button", Color.WHITE)
	theme.set_color("font_disabled_color", "Button", Color(1, 1, 1, 0.5))
	# Sliders / toggles: same white focus outline.
	theme.set_stylebox("focus", "HSlider", focus_style)
	theme.set_stylebox("focus", "CheckButton", focus_style)
	theme.set_stylebox("focus", "CheckBox", focus_style)
	return theme


static func _button_style(bg: Color, border: Color, border_width: int) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(border_width)
	sb.set_corner_radius_all(0)
	sb.content_margin_left = 12.0
	sb.content_margin_right = 12.0
	sb.content_margin_top = 6.0
	sb.content_margin_bottom = 6.0
	return sb


static func make_button(text: String, gameplay: Dictionary, min_size: Vector2) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = min_size
	b.focus_mode = Control.FOCUS_ALL
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.add_theme_font_size_override("font_size", menu_font_size(gameplay))
	return b


static func make_label(text: String, font_size: int) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", Color.WHITE)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


## Makes a Control cover the whole 1440x960 logical screen, in the background.
static func add_background(screen: Control, gameplay: Dictionary) -> ColorRect:
	var bg := ColorRect.new()
	bg.name = "Background"
	bg.color = menu_bg_color(gameplay)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	screen.add_child(bg)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	return bg
