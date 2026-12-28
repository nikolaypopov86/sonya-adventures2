extends RefCounted
## Shared "Travel Diary" look & feel for menu-style screens.
##
## One source of truth for colour, type, surfaces, controls and status tones.
## Screens compose these components instead of defining local colours. The
## legacy gameplay.ui keys are still accepted for compatibility, but they only
## influence optional data (e.g. menu_font_size); the paper theme itself is
## intentionally explicit.

# --- palette ---------------------------------------------------------------
const PAPER := Color("f3e5c8")
const PATTERN := Color("e7d4b2")
const ROUTE := Color("d3b888")
const LEAF := Color("b8c1a0")
const CARD := Color("fbf2dd")
const FIELD := Color("fff9ec")
const INK := Color("2b2118")
const MUTED := Color("6b5845")
const LINE := Color("3d2e20")
const PRIMARY := Color("b84a24")
const PRIMARY_HOVER := Color("9e3e1f")
const PRIMARY_PRESSED := Color("833018")
const SECONDARY := Color("2f6660")
const SECONDARY_HOVER := Color("25524d")
const SECONDARY_PRESSED := Color("1c403c")
const GOLD := Color("f2c14e")
const GOLD_PRESSED := Color("d8a83e")
const SUCCESS := Color("3e7b4f")
const DANGER := Color("a3322a")
const DANGER_HOVER := Color("872920")
const DANGER_PRESSED := Color("6c1f19")
const ON_ACCENT := Color("fffaf0")
const SCRIM := Color("241a12a8")
const HUD_SURFACE := Color("0a1a1cdb")
const HUD_INK := Color("f6f1e5")
const HUD_GOLD := Color("f2c14e")
const HUD_DANGER := Color("ff9b8a")
const DISABLED_BG := Color("d8c8aa")
const DISABLED_INK := Color("5d5043")
const SHADOW := Color("2b21182e")

const INFO_BG := Color("e2efec")
const SUCCESS_BG := Color("e0efe2")
const SUCCESS_INK := Color("234b31")
const WARNING_BG := Color("fbf0cf")
const ERROR_BG := Color("f9e2db")
const ERROR_INK := Color("74231b")

# --- typography ------------------------------------------------------------
const FONT_DISPLAY := "res://assets/fonts/PixelOperator8-Bold.ttf"
const FONT_BOLD := "res://assets/fonts/Roboto/Roboto-Bold.ttf"
const FONT_SEMIBOLD := "res://assets/fonts/Roboto/Roboto-SemiBold.ttf"
const FONT_REGULAR := "res://assets/fonts/Roboto/Roboto-Regular.ttf"
const HUD_FONT := "res://assets/fonts/PixelOperator8-Bold.ttf"

const DISPLAY_SIZE := 56
const H1_SIZE := 40
const H2_SIZE := 28
const BODY_SIZE := 22
const LABEL_SIZE := 22
const CAPTION_SIZE := 18
const HUD_SIZE := 20
const BADGE_SIZE := 16

# --- spacing, shape, motion ------------------------------------------------
const SPACE_XS := 4
const SPACE_S := 8
const SPACE_M := 12
const SPACE_L := 16
const SPACE_XL := 24
const SPACE_2XL := 32
const SPACE_3XL := 48
const SPACE_4XL := 64
const RADIUS_CARD := 12
const RADIUS_CONTROL := 8
const RADIUS_BADGE := 6
const RADIUS_HUD := 10

const PAW_TEXTURE := "res://assets/misc/paw.png"
const PAPER_BACKDROP := "res://screens/paper_backdrop.gd"

# Legacy constants kept for callers that still reference them.
const DEFAULT_MENU_BG := PAPER
const DEFAULT_MENU_FONT_SIZE := 20
const TITLE_FONT_SIZE := 56
const BUTTON_NORMAL_BG := PRIMARY
const BUTTON_HOVER_BG := PRIMARY_HOVER
const BUTTON_PRESSED_BG := PRIMARY_PRESSED
const BUTTON_DISABLED_BG := DISABLED_BG
const BUTTON_FOCUS_BORDER := GOLD


# --- compatibility with gameplay.ui ---------------------------------------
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
	return PAPER


static func menu_font_size(gameplay: Dictionary) -> int:
	var size := int(ui_config(gameplay).get("menu_font_size", DEFAULT_MENU_FONT_SIZE))
	if size <= 0:
		size = DEFAULT_MENU_FONT_SIZE
	return size


# --- fonts and text --------------------------------------------------------
static func _font(path: String) -> Font:
	if ResourceLoader.exists(path):
		var res = load(path)
		if res is Font:
			return res as Font
	return ThemeDB.fallback_font


static func text_style(style: String) -> Dictionary:
	match style:
		"display":
			return {"font": FONT_DISPLAY, "size": DISPLAY_SIZE}
		"h1":
			return {"font": FONT_BOLD, "size": H1_SIZE}
		"h2":
			return {"font": FONT_BOLD, "size": H2_SIZE}
		"body":
			return {"font": FONT_REGULAR, "size": BODY_SIZE}
		"label":
			return {"font": FONT_SEMIBOLD, "size": LABEL_SIZE}
		"caption":
			return {"font": FONT_REGULAR, "size": CAPTION_SIZE}
		"caption_label":
			return {"font": FONT_SEMIBOLD, "size": CAPTION_SIZE}
		"hud":
			return {"font": FONT_DISPLAY, "size": HUD_SIZE}
		_:
			return {"font": FONT_REGULAR, "size": BODY_SIZE}


## Paper-style text label. `style` is one of: display, h1, h2, body, label,
## caption, caption_label, hud.
static func make_text(text: String, style: String = "body", color: Color = INK,
		align: int = HORIZONTAL_ALIGNMENT_LEFT) -> Label:
	var spec := text_style(style)
	var label := Label.new()
	label.text = text
	label.add_theme_font_override("font", _font(str(spec["font"])))
	label.add_theme_font_size_override("font_size", int(spec["size"]))
	label.add_theme_color_override("font_color", color)
	label.horizontal_alignment = align
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


## Low-level compatibility helper for callers that only need a plain label.
static func make_label(text: String, font_size: int) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_override("font", _font(FONT_REGULAR))
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", INK)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


static func make_title(text: String, color: Color = INK) -> Label:
	var label := make_text(text, "display", color)
	label.name = "Title"
	return label


# --- surfaces --------------------------------------------------------------
static func panel_style(bg: Color, border: Color, border_width: int = 2,
		radius: int = RADIUS_CONTROL, margins: float = 16.0, shadow: bool = false) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(border_width)
	sb.set_corner_radius_all(radius)
	sb.content_margin_left = margins
	sb.content_margin_right = margins
	sb.content_margin_top = margins
	sb.content_margin_bottom = margins
	sb.anti_aliasing = true
	if shadow:
		sb.shadow_color = SHADOW
		sb.shadow_size = 1
		sb.shadow_offset = Vector2(0, 3)
	return sb


static func card_style(margins: float = 28.0, bg: Color = CARD) -> StyleBoxFlat:
	return panel_style(bg, LINE, 2, RADIUS_CARD, margins, true)


static func inset_style(margins: float = 16.0, bg: Color = FIELD,
		border: Color = LINE, radius: int = RADIUS_CONTROL) -> StyleBoxFlat:
	return panel_style(bg, border, 2, radius, margins, false)


static func make_panel(style: StyleBoxFlat, node_name: String = "") -> PanelContainer:
	var panel := PanelContainer.new()
	if node_name != "":
		panel.name = node_name
	panel.add_theme_stylebox_override("panel", style)
	panel.mouse_filter = Control.MOUSE_FILTER_PASS
	return panel


static func make_card(margins: float = 28.0, node_name: String = "Card") -> PanelContainer:
	return make_panel(card_style(margins), node_name)


static func make_inset(margins: float = 16.0, node_name: String = "") -> PanelContainer:
	return make_panel(inset_style(margins), node_name)


static func make_divider(top_margin: float = 8.0, bottom_margin: float = 8.0,
		color: Color = Color(LINE, 0.22)) -> MarginContainer:
	var holder := MarginContainer.new()
	holder.add_theme_constant_override("margin_top", int(top_margin))
	holder.add_theme_constant_override("margin_bottom", int(bottom_margin))
	var line := HSeparator.new()
	var style := StyleBoxLine.new()
	style.color = color
	style.thickness = 2
	line.add_theme_stylebox_override("separator", style)
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(line)
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return holder


static func make_space(height: float) -> Control:
	var space := Control.new()
	space.custom_minimum_size = Vector2(0.0, height)
	space.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return space


# --- backgrounds -----------------------------------------------------------
## Makes a Control cover the whole 1440x960 logical screen, in the background.
static func add_background(screen: Control, _gameplay: Dictionary) -> Control:
	var bg: Control = load(PAPER_BACKDROP).new()
	bg.name = "Background"
	bg.set("paper_color", PAPER)
	bg.set("pattern_color", PATTERN)
	bg.set("route_color", ROUTE)
	bg.set("leaf_color", LEAF)
	if ResourceLoader.exists(PAW_TEXTURE):
		bg.set("paw_texture", load(PAW_TEXTURE))
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	screen.add_child(bg)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	return bg


static func make_modal(layer_name: String = "Dimmer") -> Control:
	var scrim := ColorRect.new()
	scrim.name = layer_name
	scrim.color = SCRIM
	scrim.mouse_filter = Control.MOUSE_FILTER_STOP
	scrim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	return scrim


# --- buttons ---------------------------------------------------------------
static func _button_style(role: String, state: String) -> StyleBoxFlat:
	var bg := FIELD
	var border := LINE
	var top_border := 2
	var bottom_border := 2
	match role:
		"primary":
			bg = PRIMARY
			if state == "hover":
				bg = PRIMARY_HOVER
			elif state == "pressed":
				bg = PRIMARY_PRESSED
			top_border = 2
			bottom_border = 3
			if state == "pressed":
				top_border = 3
				bottom_border = 2
		"danger":
			bg = DANGER
			if state == "hover":
				bg = DANGER_HOVER
			elif state == "pressed":
				bg = DANGER_PRESSED
			top_border = 2
			bottom_border = 3
			if state == "pressed":
				top_border = 3
				bottom_border = 2
		"quiet":
			bg = Color(0, 0, 0, 0)
			border = Color(LINE, 0)
			if state == "hover":
				bg = Color(GOLD, 0.42)
			elif state == "pressed":
				bg = Color(GOLD_PRESSED, 0.55)
		"row":
			bg = FIELD
			if state == "hover":
				bg = Color("f5dfac")
			elif state == "pressed":
				bg = GOLD_PRESSED
			top_border = 2
			bottom_border = 3
			if state == "pressed":
				top_border = 3
				bottom_border = 2
		_:
			bg = FIELD
			if state == "hover":
				bg = GOLD
			elif state == "pressed":
				bg = GOLD_PRESSED
			top_border = 2
			bottom_border = 3
			if state == "pressed":
				top_border = 3
				bottom_border = 2
	if state == "disabled":
		bg = DISABLED_BG
		border = LINE
		top_border = 2
		bottom_border = 2
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.border_width_top = top_border
	sb.border_width_bottom = bottom_border
	sb.border_width_left = 2
	sb.border_width_right = 2
	sb.set_corner_radius_all(RADIUS_CONTROL)
	sb.content_margin_left = 18.0
	sb.content_margin_right = 18.0
	sb.content_margin_top = 10.0
	sb.content_margin_bottom = 10.0
	sb.anti_aliasing = true
	return sb


static func _focus_style(radius: int = RADIUS_CONTROL + 2) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, 0)
	sb.draw_center = false
	sb.border_color = GOLD
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(radius)
	sb.expand_margin_left = 3.0
	sb.expand_margin_right = 3.0
	sb.expand_margin_top = 3.0
	sb.expand_margin_bottom = 3.0
	sb.shadow_color = LINE
	sb.shadow_size = 2
	sb.shadow_offset = Vector2.ZERO
	sb.anti_aliasing = true
	return sb


## Toggle focus hugs the 64x48 control as a capsule: no rectangular "frame"
## appears around the 56x32 switch. The ink shadow keeps the outer ring visible.
static func _toggle_focus_style() -> StyleBoxFlat:
	var sb := _focus_style(24)
	sb.expand_margin_left = 0.0
	sb.expand_margin_right = 0.0
	sb.expand_margin_top = 0.0
	sb.expand_margin_bottom = 0.0
	return sb


static func make_button(text: String, _gameplay: Dictionary, min_size: Vector2,
		role: String = "secondary", align: int = HORIZONTAL_ALIGNMENT_CENTER) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size = min_size
	button.focus_mode = Control.FOCUS_ALL
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	button.alignment = align
	button.clip_text = true
	button.add_theme_constant_override("h_separation", 10)
	button.add_theme_constant_override("icon_max_width", 18)
	apply_button_role(button, role)
	return button


static func apply_button_role(button: Button, role: String) -> void:
	button.add_theme_stylebox_override("normal", _button_style(role, "normal"))
	button.add_theme_stylebox_override("hover", _button_style(role, "hover"))
	button.add_theme_stylebox_override("pressed", _button_style(role, "pressed"))
	button.add_theme_stylebox_override("disabled", _button_style(role, "disabled"))
	button.add_theme_stylebox_override("focus", _focus_style())
	button.add_theme_font_override("font", _font(FONT_SEMIBOLD))
	button.add_theme_font_size_override("font_size", LABEL_SIZE)
	var text_color := INK
	if role == "primary" or role == "danger":
		text_color = ON_ACCENT
	button.add_theme_color_override("font_color", text_color)
	button.add_theme_color_override("font_hover_color", text_color)
	button.add_theme_color_override("font_pressed_color", text_color)
	button.add_theme_color_override("font_focus_color", text_color)
	button.add_theme_color_override("font_hover_pressed_color", text_color)
	button.add_theme_color_override("font_disabled_color", DISABLED_INK)


## Palette tiles keep the global secondary style, but the selected one turns
## gold and carries a "✓" prefix (set by the screen, not by colour alone).
## `compact` tightens horizontal padding for the narrow lobby grid so titles
## and the "(занят)" state stay visible without clipping.
static func apply_palette_button(button: Button, selected: bool, compact: bool = false,
		font_size: int = LABEL_SIZE) -> void:
	apply_button_role(button, "secondary")
	for state in ["normal", "hover", "pressed", "disabled"]:
		var sb := _button_style("secondary", state)
		if selected and state != "disabled":
			if state == "normal":
				sb.bg_color = GOLD
			elif state == "hover":
				sb.bg_color = GOLD.lightened(0.12)
			elif state == "pressed":
				sb.bg_color = GOLD_PRESSED
		if compact:
			sb.content_margin_left = 10.0
			sb.content_margin_right = 10.0
		button.add_theme_stylebox_override(state, sb)
	if compact:
		button.add_theme_constant_override("h_separation", 6)
	button.add_theme_font_size_override("font_size", font_size)
	if selected:
		for key in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color",
				"font_hover_pressed_color"]:
			button.add_theme_color_override(key, INK)


# --- badges and banners ----------------------------------------------------
static func badge_style(tone: String) -> StyleBoxFlat:
	var bg := FIELD
	var border := Color(LINE, 0.35)
	var text := INK
	match tone:
		"gold":
			bg = GOLD
			border = LINE
		"info":
			bg = SECONDARY
			border = LINE
			text = ON_ACCENT
		"success":
			bg = SUCCESS
			border = LINE
			text = ON_ACCENT
		"danger":
			bg = DANGER
			border = LINE
			text = ON_ACCENT
		"muted":
			bg = DISABLED_BG
			border = LINE
			text = DISABLED_INK
		_:
			bg = FIELD
			border = Color(LINE, 0.35)
			text = INK
	var sb := panel_style(bg, border, 1, RADIUS_BADGE, 0.0)
	sb.content_margin_left = 10.0
	sb.content_margin_right = 10.0
	sb.content_margin_top = 4.0
	sb.content_margin_bottom = 4.0
	return sb


static func badge_text_color(tone: String) -> Color:
	match tone:
		"info", "success", "danger":
			return ON_ACCENT
		"muted":
			return DISABLED_INK
		_:
			return INK


static func make_badge(text: String, tone: String = "neutral") -> PanelContainer:
	var badge := make_panel(badge_style(tone), "Badge")
	badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	badge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var label := make_text(text, "caption_label", badge_text_color(tone), HORIZONTAL_ALIGNMENT_CENTER)
	label.name = "BadgeLabel"
	label.add_theme_font_size_override("font_size", BADGE_SIZE)
	badge.add_child(label)
	return badge


static func set_badge(badge: PanelContainer, text: String, tone: String) -> void:
	if badge == null or not is_instance_valid(badge):
		return
	badge.add_theme_stylebox_override("panel", badge_style(tone))
	var label := badge.get_node_or_null("BadgeLabel") as Label
	if label != null:
		label.text = text
		label.add_theme_color_override("font_color", badge_text_color(tone))


static func banner_style(tone: String) -> StyleBoxFlat:
	var bg := INFO_BG
	var border := SECONDARY
	match tone:
		"success":
			bg = SUCCESS_BG
			border = SUCCESS
		"warning":
			bg = WARNING_BG
			border = GOLD_PRESSED
		"error":
			bg = ERROR_BG
			border = DANGER
		_:
			bg = INFO_BG
			border = SECONDARY
	var sb := panel_style(bg, border, 2, RADIUS_CONTROL, 0.0)
	sb.content_margin_left = 14.0
	sb.content_margin_right = 14.0
	sb.content_margin_top = 10.0
	sb.content_margin_bottom = 10.0
	return sb


static func banner_text_color(tone: String) -> Color:
	return ERROR_INK if tone == "error" else INK


static func banner_icon(tone: String) -> String:
	match tone:
		"success":
			return "✓"
		"warning", "error":
			return "!"
		_:
			return "i"


## Banner anatomy: PanelContainer -> HBox "Content" -> Label "Icon" + Label
## "Message". Callers may keep the Message label to update text and tone.
static func make_banner(text: String, tone: String = "info", node_name: String = "Banner") -> PanelContainer:
	var banner := make_panel(banner_style(tone), node_name)
	banner.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var row := HBoxContainer.new()
	row.name = "Content"
	row.add_theme_constant_override("separation", 10)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	banner.add_child(row)
	var icon := make_text(banner_icon(tone), "label", wrapper_icon_color(tone), HORIZONTAL_ALIGNMENT_CENTER)
	icon.name = "Icon"
	icon.custom_minimum_size = Vector2(22.0, 0.0)
	icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(icon)
	var message := make_text(text, "body", banner_text_color(tone))
	message.name = "Message"
	message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	message.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	message.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(message)
	return banner


static func wrapper_icon_color(tone: String) -> Color:
	match tone:
		"success":
			return SUCCESS_INK
		"warning":
			return Color("7b5a12")
		"error":
			return ERROR_INK
		_:
			return SECONDARY


static func update_banner(banner: PanelContainer, text: String, tone: String) -> void:
	if banner == null or not is_instance_valid(banner):
		return
	banner.add_theme_stylebox_override("panel", banner_style(tone))
	var icon := banner.get_node_or_null("Content/Icon") as Label
	var message := banner.get_node_or_null("Content/Message") as Label
	if icon != null:
		icon.text = banner_icon(tone)
		icon.add_theme_color_override("font_color", wrapper_icon_color(tone))
	if message != null:
		message.text = text
		message.add_theme_color_override("font_color", banner_text_color(tone))


# --- fields, sliders and switches -----------------------------------------
static func make_field_theme_ready(field: LineEdit, font_size: int = BODY_SIZE) -> void:
	field.add_theme_font_override("font", _font(FONT_REGULAR))
	field.add_theme_font_size_override("font_size", font_size)
	field.add_theme_color_override("font_color", INK)
	field.add_theme_color_override("font_placeholder_color", Color(MUTED, 0.8))
	field.add_theme_color_override("caret_color", PRIMARY)
	field.add_theme_color_override("selection_color", Color(GOLD, 0.65))
	field.add_theme_color_override("font_selected_color", INK)


static func make_knob_texture(size: int = 24) -> ImageTexture:
	var image := Image.create(size, size, false, Image.FORMAT_RGBA8)
	image.fill(Color(0, 0, 0, 0))
	var center := Vector2(float(size - 1) * 0.5, float(size - 1) * 0.5)
	var outer := float(size) * 0.5 - 1.0
	var inner := outer - 3.0
	for y in size:
		for x in size:
			var d := Vector2(float(x), float(y)).distance_to(center)
			if d <= outer:
				var color := LINE
				if d <= inner:
					color = GOLD
				if d <= inner - 4.0:
					color = FIELD
				if d <= 2.5:
					color = PRIMARY
				image.set_pixel(x, y, color)
	return ImageTexture.create_from_image(image)


static func _round_rect_contains_f(px: float, py: float, x0: float, y0: float,
		x1: float, y1: float, radius: float) -> bool:
	if px < x0 or px > x1 or py < y0 or py > y1:
		return false
	var r := maxf(0.0, minf(radius, minf((x1 - x0) * 0.5, (y1 - y0) * 0.5)))
	var cx := clampf(px, x0 + r, x1 - r)
	var cy := clampf(py, y0 + r, y1 - r)
	return Vector2(px - cx, py - cy).length() <= r


static func _sample_switch_color(px: float, py: float, on: bool, disabled: bool) -> Color:
	var track := SUCCESS if on else DISABLED_BG
	if disabled:
		track = Color(track, 0.5)
	var knob := FIELD if not disabled else Color(FIELD, 0.62)
	var knob_border := LINE if not disabled else Color(LINE, 0.45)
	if not _round_rect_contains_f(px, py, 0.0, 0.0, 56.0, 32.0, 16.0):
		return Color(0, 0, 0, 0)
	var color := LINE
	if _round_rect_contains_f(px, py, 2.0, 2.0, 54.0, 30.0, 14.0):
		color = track
	var knob_left := 26.0 if on else 4.0
	if _round_rect_contains_f(px, py, knob_left, 4.0, knob_left + 26.0, 28.0, 12.0):
		color = knob_border
		if _round_rect_contains_f(px, py, knob_left + 2.0, 6.0,
				knob_left + 24.0, 26.0, 10.0):
			color = knob
	return color


static func make_switch_texture(on: bool, disabled: bool = false) -> ImageTexture:
	var w := 56
	var h := 32
	var samples := 4
	var image := Image.create(w, h, false, Image.FORMAT_RGBA8)
	image.fill(Color(0, 0, 0, 0))
	var total := float(samples * samples)
	for y in h:
		for x in w:
			var r := 0.0
			var g := 0.0
			var b := 0.0
			var a := 0.0
			for sy in samples:
				for sx in samples:
					var sample := _sample_switch_color(
						float(x) + (float(sx) + 0.5) / float(samples),
						float(y) + (float(sy) + 0.5) / float(samples),
						on, disabled)
					r += sample.r * sample.a
					g += sample.g * sample.a
					b += sample.b * sample.a
					a += sample.a
			a /= total
			if a > 0.0001:
				image.set_pixel(x, y, Color(r / total / a, g / total / a, b / total / a, a))
	return ImageTexture.create_from_image(image)


static func make_toggle(on: bool) -> CheckButton:
	var toggle := CheckButton.new()
	toggle.button_pressed = on
	toggle.focus_mode = Control.FOCUS_ALL
	toggle.custom_minimum_size = Vector2(64.0, 48.0)
	toggle.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	toggle.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return toggle


static func make_slider() -> HSlider:
	var slider := HSlider.new()
	slider.min_value = 0.0
	slider.max_value = 1.0
	slider.step = 0.1
	slider.custom_minimum_size = Vector2(0.0, 40.0)
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slider.focus_mode = Control.FOCUS_ALL
	slider.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	return slider


static func make_swatch_texture(color: Color, size: int = 18) -> ImageTexture:
	var samples := 4
	var image := Image.create(size, size, false, Image.FORMAT_RGBA8)
	image.fill(Color(0, 0, 0, 0))
	var total := float(samples * samples)
	var center := Vector2(float(size) * 0.5, float(size) * 0.5)
	var outer_radius := float(size) * 0.5
	var inner_radius := maxf(0.0, outer_radius - 2.0)
	for y in size:
		for x in size:
			var r := 0.0
			var g := 0.0
			var b := 0.0
			var a := 0.0
			for sy in samples:
				for sx in samples:
					var point := Vector2(
						float(x) + (float(sx) + 0.5) / float(samples),
						float(y) + (float(sy) + 0.5) / float(samples))
					var distance := point.distance_to(center)
					if distance <= outer_radius:
						var sample := LINE if distance > inner_radius else color
						r += sample.r
						g += sample.g
						b += sample.b
						a += 1.0
			if a > 0.0:
				image.set_pixel(x, y, Color(r / a, g / a, b / a, a / total))
	return ImageTexture.create_from_image(image)


static func make_swatch(color: Color, size: int = 20) -> PanelContainer:
	var swatch := make_panel(panel_style(color, LINE, 2, 4, 0.0), "Swatch")
	swatch.custom_minimum_size = Vector2(size, size)
	swatch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	swatch.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return swatch


static func make_paw(size: int = 24) -> TextureRect:
	var icon := TextureRect.new()
	icon.name = "Paw"
	icon.custom_minimum_size = Vector2(size, size)
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if ResourceLoader.exists(PAW_TEXTURE):
		icon.texture = load(PAW_TEXTURE)
	return icon


# --- HUD tokens ------------------------------------------------------------
static func hud_panel_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = HUD_SURFACE
	sb.border_color = Color(HUD_INK, 0.15)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(RADIUS_HUD)
	sb.anti_aliasing = true
	return sb


# --- theme -----------------------------------------------------------------
static func make_theme(_gameplay: Dictionary) -> Theme:
	var theme := Theme.new()
	theme.default_font = _font(FONT_REGULAR)
	theme.default_font_size = BODY_SIZE
	theme.set_color("font_color", "Label", INK)

	# Buttons default to the secondary paper role; specific actions override it
	# via apply_button_role / make_button.
	for state in ["normal", "hover", "pressed", "disabled"]:
		theme.set_stylebox(state, "Button", _button_style("secondary", state))
	theme.set_stylebox("focus", "Button", _focus_style())
	theme.set_font("font", "Button", _font(FONT_SEMIBOLD))
	theme.set_font_size("font_size", "Button", LABEL_SIZE)
	theme.set_color("font_color", "Button", INK)
	theme.set_color("font_hover_color", "Button", INK)
	theme.set_color("font_pressed_color", "Button", INK)
	theme.set_color("font_focus_color", "Button", INK)
	theme.set_color("font_hover_pressed_color", "Button", INK)
	theme.set_color("font_disabled_color", "Button", DISABLED_INK)

	# Inset text fields: warm paper, double focus ring.
	var field_normal := inset_style(14.0, FIELD, LINE, RADIUS_CONTROL)
	field_normal.content_margin_left = 16.0
	field_normal.content_margin_right = 16.0
	field_normal.content_margin_top = 12.0
	field_normal.content_margin_bottom = 12.0
	theme.set_stylebox("normal", "LineEdit", field_normal)
	theme.set_stylebox("read_only", "LineEdit", field_normal)
	theme.set_stylebox("focus", "LineEdit", _focus_style())
	theme.set_font("font", "LineEdit", _font(FONT_REGULAR))
	theme.set_font_size("font_size", "LineEdit", BODY_SIZE)
	theme.set_color("font_color", "LineEdit", INK)
	theme.set_color("font_placeholder_color", "LineEdit", Color(MUTED, 0.8))
	theme.set_color("caret_color", "LineEdit", PRIMARY)
	theme.set_color("selection_color", "LineEdit", Color(GOLD, 0.65))
	theme.set_color("font_selected_color", "LineEdit", INK)

	# Slider: 8 px rounded track, 24 px knob with its value shown by the screen.
	var track := StyleBoxFlat.new()
	track.bg_color = DISABLED_BG
	track.set_corner_radius_all(4)
	track.content_margin_top = 4.0
	track.content_margin_bottom = 4.0
	var fill := StyleBoxFlat.new()
	fill.bg_color = PRIMARY
	fill.set_corner_radius_all(4)
	fill.content_margin_top = 4.0
	fill.content_margin_bottom = 4.0
	var fill_hi := StyleBoxFlat.new()
	fill_hi.bg_color = PRIMARY_HOVER
	fill_hi.set_corner_radius_all(4)
	fill_hi.content_margin_top = 4.0
	fill_hi.content_margin_bottom = 4.0
	theme.set_stylebox("slider", "HSlider", track)
	theme.set_stylebox("grabber_area", "HSlider", fill)
	theme.set_stylebox("grabber_area_highlight", "HSlider", fill_hi)
	theme.set_stylebox("focus", "HSlider", _focus_style())
	var knob := make_knob_texture(24)
	theme.set_icon("grabber", "HSlider", knob)
	theme.set_icon("grabber_highlight", "HSlider", knob)
	theme.set_icon("grabber_disabled", "HSlider", knob)

	# Switches: anti-aliased 56x32 capsule icons with a round knob. State is
	# also written out with a "Вкл"/"Выкл" label next to each toggle.
	var empty: StyleBoxEmpty = StyleBoxEmpty.new()
	for state in ["normal", "hover", "pressed", "disabled", "hover_pressed"]:
		theme.set_stylebox(state, "CheckButton", empty)
		theme.set_stylebox(state, "CheckBox", empty)
	theme.set_stylebox("focus", "CheckButton", _toggle_focus_style())
	theme.set_stylebox("focus", "CheckBox", _focus_style(8))
	theme.set_icon("checked", "CheckButton", make_switch_texture(true, false))
	theme.set_icon("unchecked", "CheckButton", make_switch_texture(false, false))
	theme.set_icon("checked_disabled", "CheckButton", make_switch_texture(true, true))
	theme.set_icon("unchecked_disabled", "CheckButton", make_switch_texture(false, true))
	return theme


# --- WCAG helpers (used by UI checks) -------------------------------------
static func relative_luminance(color: Color) -> float:
	var channels: Array = [color.r, color.g, color.b]
	var linear: Array = []
	for value in channels:
		var c := float(value)
		if c <= 0.03928:
			linear.append(c / 12.92)
		else:
			linear.append(pow((c + 0.055) / 1.055, 2.4))
	return 0.2126 * float(linear[0]) + 0.7152 * float(linear[1]) + 0.0722 * float(linear[2])


static func contrast_ratio(foreground: Color, background: Color) -> float:
	var l1 := relative_luminance(foreground)
	var l2 := relative_luminance(background)
	var lighter := maxf(l1, l2)
	var darker := minf(l1, l2)
	return (lighter + 0.05) / (darker + 0.05)
