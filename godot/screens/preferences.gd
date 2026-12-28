extends Control
## Preferences (Night Forest): two dark panels.
## Left  — "Звук и экран": volumes, HUD opacity, timer/fullscreen/VSync.
## Right — "Соня и сеть": cat palette with preview and the LAN block.
## Changes apply immediately and live in memory only. Every slider shows its
## current value as a number on the right (ui.md §5.4).

const UiKit := preload("res://screens/ui_kit.gd")
const Tex = preload("res://world/texture_util.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const SAFE_MARGIN := 96.0
const TITLE_POS := Vector2(96, 60)
const LEFT_PANEL_POS := Vector2(96, 164)
const LEFT_PANEL_SIZE := Vector2(560, 624)
const RIGHT_PANEL_POS := Vector2(688, 164)
const RIGHT_PANEL_SIZE := Vector2(656, 624)
const BACK_BUTTON_SIZE := Vector2(240, 56)
const BACK_BUTTON_POS := Vector2(96, 824)
const COLUMN_WIDTH := 504.0
const PALETTE_BUTTON_SIZE := Vector2(220, 48)
const PALETTE_GRID_COLUMNS := 2
const PREVIEW_SIZE := 128.0
const NETWORK_BUTTON_SIZE := Vector2(280, 56)
const ROW_SEPARATION := 12
const GROUP_INNER_SEPARATION := 6

var app = null

var _sound_slider: HSlider = null
var _music_slider: HSlider = null
var _hud_opacity_slider: HSlider = null
var _sound_value: Label = null
var _music_value: Label = null
var _hud_opacity_value: Label = null
var _timer_toggle: CheckButton = null
var _fullscreen_toggle: CheckButton = null
var _vsync_toggle: CheckButton = null
var _timer_state: Label = null
var _fullscreen_state: Label = null
var _vsync_state: Label = null
var _back_button: Button = null
var _focusables: Array = []
var _title_label: Label = null
var _left_panel: PanelContainer = null
var _right_panel: PanelContainer = null

var _palette_label: Label = null
var _palette_preview: TextureRect = null
var _palette_grid: GridContainer = null
var _palette_buttons: Dictionary = {}      # palette id -> Button
var _palette_order: Array = []             # ids in visual order
var _palette_entries: Array = []
var _selected_palette := "orange"
var _network_label: Label = null
var _network_create_button: Button = null
var _network_join_button: Button = null
var _network_hint: Label = null
var _network_port_field: LineEdit = null


func _ready() -> void:
	_build()


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	var gameplay: Dictionary = app.catalog.load_gameplay() if app != null else {}
	theme = UiKit.make_theme(gameplay)
	UiKit.add_background(self, gameplay)

	_title_label = UiKit.make_heading("Настройки", UiKit.H1_FONT_SIZE)
	_title_label.name = "Title"
	_title_label.position = TITLE_POS
	_title_label.size = Vector2(600.0, 56.0)
	add_child(_title_label)

	var prefs: Dictionary = app.preferences if app != null else {}

	# --- left panel: sound & display ------------------------------------
	_left_panel = UiKit.make_panel("card", 24.0, 22.0)
	_left_panel.name = "SoundDisplayPanel"
	_left_panel.position = LEFT_PANEL_POS
	_left_panel.size = LEFT_PANEL_SIZE
	_left_panel.custom_minimum_size = LEFT_PANEL_SIZE
	add_child(_left_panel)
	var left := VBoxContainer.new()
	left.name = "LeftContent"
	left.add_theme_constant_override("separation", ROW_SEPARATION)
	_left_panel.add_child(left)

	var left_heading := UiKit.make_label("Звук и экран", UiKit.H2_FONT_SIZE, UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT, "bold")
	left.add_child(left_heading)
	left.add_child(UiKit.make_divider())

	var sound_group := _build_slider_group(
		"Громкость эффектов", float(prefs.get("sound_volume", 1.0)), 0.0, 1.0, 0.1, gameplay
	)
	sound_group["group"].name = "SoundGroup"
	left.add_child(sound_group["group"])
	_sound_slider = sound_group["slider"]
	_sound_value = sound_group["value_label"]

	var music_group := _build_slider_group(
		"Громкость музыки", float(prefs.get("music_volume", 1.0)), 0.0, 1.0, 0.1, gameplay
	)
	music_group["group"].name = "MusicGroup"
	left.add_child(music_group["group"])
	_music_slider = music_group["slider"]
	_music_value = music_group["value_label"]

	var opacity_group := _build_slider_group(
		"Прозрачность HUD",
		float(prefs.get("hud_opacity", UiKit.HUD_OPACITY_DEFAULT)),
		UiKit.HUD_OPACITY_MIN, UiKit.HUD_OPACITY_MAX, UiKit.HUD_OPACITY_STEP, gameplay
	)
	opacity_group["group"].name = "HudOpacityGroup"
	left.add_child(opacity_group["group"])
	_hud_opacity_slider = opacity_group["slider"]
	_hud_opacity_slider.name = "HudOpacitySlider"
	_hud_opacity_value = opacity_group["value_label"]
	_hud_opacity_value.name = "HudOpacityValue"

	left.add_child(UiKit.make_divider())

	var timer_group := _build_toggle_group("Игра с таймером", bool(prefs.get("timer_enabled", false)), gameplay)
	left.add_child(timer_group["group"])
	_timer_toggle = timer_group["toggle"]
	_timer_state = timer_group["state_label"]

	var fullscreen_group := _build_toggle_group("Полный экран", bool(prefs.get("fullscreen", true)), gameplay)
	left.add_child(fullscreen_group["group"])
	_fullscreen_toggle = fullscreen_group["toggle"]
	_fullscreen_state = fullscreen_group["state_label"]

	var vsync_group := _build_toggle_group("Вертикальная синхронизация", bool(prefs.get("vsync", true)), gameplay)
	left.add_child(vsync_group["group"])
	_vsync_toggle = vsync_group["toggle"]
	_vsync_state = vsync_group["state_label"]

	var spacer := Control.new()
	spacer.name = "LeftSpacer"
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	left.add_child(spacer)

	var footer := UiKit.make_label(
		"Настройки действуют до выхода из игры",
		UiKit.CAPTION_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT, "regular"
	)
	footer.name = "SettingsNote"
	footer.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	left.add_child(footer)

	# --- right panel: cat & network -------------------------------------
	_right_panel = UiKit.make_panel("card", 24.0, 22.0)
	_right_panel.name = "CatNetworkPanel"
	_right_panel.position = RIGHT_PANEL_POS
	_right_panel.size = RIGHT_PANEL_SIZE
	_right_panel.custom_minimum_size = RIGHT_PANEL_SIZE
	add_child(_right_panel)
	var right := VBoxContainer.new()
	right.name = "PreferencesRightColumn"
	right.add_theme_constant_override("separation", 12)
	_right_panel.add_child(right)

	var right_heading := UiKit.make_label("Соня и сеть", UiKit.H2_FONT_SIZE, UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT, "bold")
	right.add_child(right_heading)
	right.add_child(UiKit.make_divider())

	_palette_label = UiKit.make_label("Цвет кошки", UiKit.BODY_FONT_SIZE, UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT, "semibold")
	_palette_label.name = "PaletteLabel"
	right.add_child(_palette_label)

	_palette_entries = _load_palette_entries(gameplay)
	_selected_palette = _initial_palette(prefs)

	var palette_row := HBoxContainer.new()
	palette_row.name = "PaletteRow"
	palette_row.add_theme_constant_override("separation", 16)
	right.add_child(palette_row)

	var preview_frame := UiKit.make_panel("inset", 6.0, 6.0)
	preview_frame.name = "PalettePreviewFrame"
	preview_frame.custom_minimum_size = Vector2(PREVIEW_SIZE, PREVIEW_SIZE)
	preview_frame.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	palette_row.add_child(preview_frame)
	_palette_preview = TextureRect.new()
	_palette_preview.name = "PalettePreview"
	_palette_preview.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_palette_preview.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_palette_preview.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_palette_preview.mouse_filter = Control.MOUSE_FILTER_IGNORE
	preview_frame.add_child(_palette_preview)

	_palette_grid = GridContainer.new()
	_palette_grid.name = "PaletteGrid"
	_palette_grid.columns = PALETTE_GRID_COLUMNS
	_palette_grid.add_theme_constant_override("h_separation", 10)
	_palette_grid.add_theme_constant_override("v_separation", 8)
	palette_row.add_child(_palette_grid)
	_build_palette_buttons(gameplay)

	right.add_child(UiKit.make_divider())

	_network_label = UiKit.make_label("Сетевая игра", UiKit.BODY_FONT_SIZE, UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT, "semibold")
	_network_label.name = "NetworkLabel"
	right.add_child(_network_label)

	var network_row := HBoxContainer.new()
	network_row.name = "NetworkButtons"
	network_row.add_theme_constant_override("separation", 12)
	right.add_child(network_row)
	_network_create_button = UiKit.make_button("Создать игру", gameplay, NETWORK_BUTTON_SIZE, "primary")
	_network_create_button.name = "CreateGameButton"
	_network_join_button = UiKit.make_button("Подключиться", gameplay, NETWORK_BUTTON_SIZE, "secondary")
	_network_join_button.name = "JoinGameButton"
	network_row.add_child(_network_create_button)
	network_row.add_child(_network_join_button)

	var port_row := HBoxContainer.new()
	port_row.name = "NetworkPortRow"
	port_row.add_theme_constant_override("separation", 10)
	var port_label := UiKit.make_label("Порт для создания игры", UiKit.CAPTION_FONT_SIZE + 2, UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT, "regular")
	port_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	port_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	port_row.add_child(port_label)
	_network_port_field = LineEdit.new()
	_network_port_field.name = "NetworkPortField"
	_network_port_field.text = str(int(prefs.get("network_port", 45454)))
	_network_port_field.max_length = 5
	UiKit.style_field(_network_port_field, UiKit.menu_font_size(gameplay) + 2, Vector2(110, 44))
	port_row.add_child(_network_port_field)
	right.add_child(port_row)

	_network_hint = UiKit.make_label(
		"Локальная сеть (LAN): 2–4 игрока, порт 45454",
		UiKit.CAPTION_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT, "regular"
	)
	_network_hint.name = "NetworkHint"
	_network_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_network_hint.custom_minimum_size = Vector2(COLUMN_WIDTH, 0)
	right.add_child(_network_hint)

	var right_spacer := Control.new()
	right_spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	right.add_child(right_spacer)

	# --- back button -----------------------------------------------------
	_back_button = UiKit.make_button("Назад", gameplay, BACK_BUTTON_SIZE, "secondary")
	_back_button.name = "BackButton"
	_back_button.position = BACK_BUTTON_POS
	_back_button.size = BACK_BUTTON_SIZE
	add_child(_back_button)

	_focusables = [
		_sound_slider, _music_slider, _hud_opacity_slider,
		_timer_toggle, _fullscreen_toggle, _vsync_toggle, _back_button,
	]
	_wire_focus()
	_refresh_palette_ui()
	_refresh_value_labels()
	_refresh_toggle_labels()

	# Connect only after the initial values are in place, so building the
	# screen never fires application callbacks.
	_sound_slider.value_changed.connect(func(value: float) -> void:
		_refresh_value_labels()
		app.set_sound_volume(value))
	_music_slider.value_changed.connect(func(value: float) -> void:
		_refresh_value_labels()
		app.set_music_volume(value))
	_hud_opacity_slider.value_changed.connect(func(value: float) -> void:
		_refresh_value_labels()
		if app != null and app.has_method("set_hud_opacity"):
			app.set_hud_opacity(value))
	_timer_toggle.toggled.connect(func(pressed: bool) -> void:
		_refresh_toggle_labels()
		app.set_timer_enabled(pressed))
	_fullscreen_toggle.toggled.connect(func(pressed: bool) -> void:
		_refresh_toggle_labels()
		app.apply_fullscreen(pressed))
	_vsync_toggle.toggled.connect(func(pressed: bool) -> void:
		_refresh_toggle_labels()
		app.apply_vsync(pressed))
	_back_button.pressed.connect(func() -> void: app.open_main_menu())
	_network_create_button.pressed.connect(_on_create_game_pressed)
	_network_join_button.pressed.connect(_on_join_game_pressed)
	_network_port_field.text_changed.connect(_on_network_port_changed)

	if not _focusables.is_empty():
		call_deferred("_safe_grab_focus", _focusables[0])


func _load_palette_entries(gameplay: Dictionary) -> Array:
	var pl = gameplay.get("player", {})
	if typeof(pl) == TYPE_DICTIONARY:
		var palettes = pl.get("palettes", [])
		if typeof(palettes) == TYPE_ARRAY and not palettes.is_empty():
			var out: Array = []
			for entry in palettes:
				if typeof(entry) == TYPE_DICTIONARY and str(entry.get("id", "")) != "":
					out.append(entry)
			if not out.is_empty():
				return out
		var prefix := str(pl.get("sprite_prefix", "res://assets/tilesets/cat/cat"))
		return [{
			"id": "orange", "title": "Рыжая", "sprite_prefix": prefix,
			"colors": {"shadow": [190, 93, 27], "main": [207, 101, 29], "light": [223, 113, 38]},
		}]
	return []


func _initial_palette(prefs: Dictionary) -> String:
	var wanted := str(prefs.get("cat_palette", "orange"))
	for entry in _palette_entries:
		if str(entry.get("id", "")) == wanted:
			return wanted
	return str(_palette_entries[0].get("id", "orange")) if not _palette_entries.is_empty() else "orange"


func _build_palette_buttons(gameplay: Dictionary) -> void:
	for entry in _palette_entries:
		var id := str(entry.get("id", ""))
		var button := UiKit.make_button(str(entry.get("title", id)), gameplay, PALETTE_BUTTON_SIZE, "secondary")
		button.name = "Palette_%s" % id
		button.icon = _palette_swatch(id)
		button.add_theme_font_size_override("font_size", UiKit.menu_font_size(gameplay) - 2)
		button.pressed.connect(func() -> void: _select_palette(id))
		_palette_grid.add_child(button)
		_palette_buttons[id] = button
		_palette_order.append(id)


func _palette_swatch(id: String) -> Texture2D:
	var color := _palette_color(id, "main")
	var img := Image.create(12, 12, false, Image.FORMAT_RGBA8)
	img.fill(color)
	return ImageTexture.create_from_image(img)


func _palette_color(id: String, role: String) -> Color:
	for entry in _palette_entries:
		if str(entry.get("id", "")) != id:
			continue
		var colors = entry.get("colors", {})
		if typeof(colors) == TYPE_DICTIONARY:
			var rgb = colors.get(role, null)
			if typeof(rgb) == TYPE_ARRAY and rgb.size() >= 3:
				return Color(float(rgb[0]) / 255.0, float(rgb[1]) / 255.0, float(rgb[2]) / 255.0, 1.0)
	return Color(0.81, 0.39, 0.11, 1.0)


func _palette_prefix(id: String) -> String:
	for entry in _palette_entries:
		if str(entry.get("id", "")) == id:
			return str(entry.get("sprite_prefix", ""))
	return ""


func _palette_title(id: String) -> String:
	for entry in _palette_entries:
		if str(entry.get("id", "")) == id:
			return str(entry.get("title", id))
	return id


func _select_palette(id: String) -> void:
	if not _palette_buttons.has(id):
		return
	if app != null and app.has_method("set_cat_palette"):
		app.set_cat_palette(id)
	_selected_palette = id
	_refresh_palette_ui()


func _refresh_palette_ui() -> void:
	# The selected palette is marked by a text sign as well as by the preview,
	# so the state is readable without relying on colour.
	var button_font_size: int = UiKit.menu_font_size(app.catalog.load_gameplay() if app != null else {}) - 2
	for id in _palette_order:
		var button: Button = _palette_buttons.get(id, null)
		if button == null:
			continue
		var selected: bool = id == _selected_palette
		button.text = ("✓ " if selected else "") + _palette_title(id)
		UiKit.apply_button_role(button, "secondary", button_font_size)
		if selected:
			# Selected: teal-tinted raised surface with a 2 px amber border.
			button.add_theme_stylebox_override("normal", UiKit.make_card_style(
				UiKit.BUTTON_PAD_H, UiKit.BUTTON_PAD_V, UiKit.CHIP, UiKit.PRIMARY, UiKit.RADIUS, 2))
			button.add_theme_stylebox_override("hover", UiKit.make_card_style(
				UiKit.BUTTON_PAD_H, UiKit.BUTTON_PAD_V, UiKit.CHIP, UiKit.FOCUS, UiKit.RADIUS, 2))
			button.add_theme_stylebox_override("pressed", UiKit.make_card_style(
				UiKit.BUTTON_PAD_H, UiKit.BUTTON_PAD_V, UiKit.SURFACE, UiKit.PRIMARY, UiKit.RADIUS, 2))
			button.add_theme_color_override("font_color", UiKit.TEXT)
			button.add_theme_color_override("font_hover_color", UiKit.TEXT)
			button.add_theme_color_override("font_pressed_color", UiKit.TEXT)
			button.add_theme_color_override("font_focus_color", UiKit.TEXT)
	if _palette_preview != null and is_instance_valid(_palette_preview):
		var prefix := _palette_prefix(_selected_palette)
		var tex: Texture2D = null
		if prefix != "":
			tex = Tex.load_texture("%s_idle0.png" % prefix)
		_palette_preview.texture = tex


func _build_slider_group(label_text: String, value: float, min_value: float, max_value: float, step: float, gameplay: Dictionary) -> Dictionary:
	var group := VBoxContainer.new()
	group.add_theme_constant_override("separation", GROUP_INNER_SEPARATION)
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 12)
	var label := UiKit.make_label(label_text, UiKit.menu_font_size(gameplay), UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT, "regular")
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(label)
	var value_label := UiKit.make_label(UiKit.format_slider_value(value), UiKit.menu_font_size(gameplay), UiKit.TEXT, HORIZONTAL_ALIGNMENT_RIGHT, "semibold")
	value_label.custom_minimum_size = Vector2(64.0, 0.0)
	value_label.size_flags_horizontal = Control.SIZE_SHRINK_END
	head.add_child(value_label)
	group.add_child(head)

	var slider := UiKit.make_slider(min_value, max_value, step, value)
	slider.custom_minimum_size = Vector2(COLUMN_WIDTH, 32.0)
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	group.add_child(slider)
	return {"group": group, "slider": slider, "value_label": value_label}


func _build_toggle_group(label_text: String, value: bool, gameplay: Dictionary) -> Dictionary:
	var group := HBoxContainer.new()
	group.add_theme_constant_override("separation", 10)
	group.alignment = BoxContainer.ALIGNMENT_BEGIN
	group.custom_minimum_size = Vector2(0.0, 40.0)
	var label := UiKit.make_label(label_text, UiKit.menu_font_size(gameplay), UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT, "regular")
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var state_label := UiKit.make_label("Вкл" if value else "Выкл", UiKit.CAPTION_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_RIGHT, "regular")
	state_label.custom_minimum_size = Vector2(52.0, 0.0)
	state_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var toggle := CheckButton.new()
	toggle.button_pressed = value
	toggle.focus_mode = Control.FOCUS_ALL
	toggle.custom_minimum_size = Vector2(56, 36)
	toggle.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	group.add_child(label)
	group.add_child(state_label)
	group.add_child(toggle)
	return {"group": group, "toggle": toggle, "state_label": state_label}


func _refresh_value_labels() -> void:
	if _sound_value != null and _sound_slider != null:
		_sound_value.text = UiKit.format_slider_value(_sound_slider.value)
	if _music_value != null and _music_slider != null:
		_music_value.text = UiKit.format_slider_value(_music_slider.value)
	if _hud_opacity_value != null and _hud_opacity_slider != null:
		_hud_opacity_value.text = UiKit.format_slider_value(_hud_opacity_slider.value)


func _refresh_toggle_labels() -> void:
	if _timer_state != null and _timer_toggle != null:
		_timer_state.text = "Вкл" if _timer_toggle.button_pressed else "Выкл"
	if _fullscreen_state != null and _fullscreen_toggle != null:
		_fullscreen_state.text = "Вкл" if _fullscreen_toggle.button_pressed else "Выкл"
	if _vsync_state != null and _vsync_toggle != null:
		_vsync_state.text = "Вкл" if _vsync_toggle.button_pressed else "Выкл"


func _wire_focus() -> void:
	# Left column: wrapping up/down chain (sliders keep left/right for value
	# changes). Right column: second wrapping chain; left/right crosses columns.
	var count := _focusables.size()
	for i in count:
		var node: Control = _focusables[i]
		var prev_node: Control = _focusables[(i - 1 + count) % count]
		var next_node: Control = _focusables[(i + 1) % count]
		node.set_focus_neighbor(SIDE_TOP, node.get_path_to(prev_node))
		node.set_focus_neighbor(SIDE_BOTTOM, node.get_path_to(next_node))
	var right_chain: Array = []
	for id in _palette_order:
		right_chain.append(_palette_buttons[id])
	right_chain.append(_network_create_button)
	right_chain.append(_network_join_button)
	right_chain.append(_network_port_field)
	var rcount := right_chain.size()
	if rcount > 0:
		for i in rcount:
			var node: Control = right_chain[i]
			var prev_node: Control = right_chain[(i - 1 + rcount) % rcount]
			var next_node: Control = right_chain[(i + 1) % rcount]
			node.set_focus_neighbor(SIDE_TOP, node.get_path_to(prev_node))
			node.set_focus_neighbor(SIDE_BOTTOM, node.get_path_to(next_node))
			node.set_focus_neighbor(SIDE_LEFT, node.get_path_to(_sound_slider))
		for node in _focusables:
			(node as Control).set_focus_neighbor(SIDE_RIGHT, (node as Control).get_path_to(right_chain[0]))


func _on_network_port_changed(text: String) -> void:
	var trimmed := text.strip_edges()
	if not trimmed.is_valid_int():
		return
	var port := int(trimmed)
	if port < 1 or port > 65535:
		return
	if app != null:
		app.preferences["network_port"] = port


func _on_create_game_pressed() -> void:
	if app != null and app.has_method("request_network_create"):
		app.request_network_create()


func _on_join_game_pressed() -> void:
	if app != null and app.has_method("request_network_join"):
		app.request_network_join()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		if app != null:
			app.open_main_menu()


func get_sound_slider() -> HSlider:
	return _sound_slider


func get_music_slider() -> HSlider:
	return _music_slider


func get_hud_opacity_slider() -> HSlider:
	return _hud_opacity_slider


func get_hud_opacity_label() -> Label:
	return _hud_opacity_value


func get_sound_value_label() -> Label:
	return _sound_value


func get_music_value_label() -> Label:
	return _music_value


func get_timer_toggle() -> CheckButton:
	return _timer_toggle


func get_fullscreen_toggle() -> CheckButton:
	return _fullscreen_toggle


func get_vsync_toggle() -> CheckButton:
	return _vsync_toggle


func get_back_button() -> Button:
	return _back_button


func get_focusables() -> Array:
	return _focusables.duplicate()


func get_palette_label() -> Label:
	return _palette_label


func get_palette_preview() -> TextureRect:
	return _palette_preview


func get_palette_buttons() -> Array:
	var out: Array = []
	for id in _palette_order:
		out.append(_palette_buttons[id])
	return out


func get_palette_ids() -> Array:
	return _palette_order.duplicate()


func get_palette_button(id: String) -> Button:
	return _palette_buttons.get(id, null)


func get_selected_palette() -> String:
	return _selected_palette


func get_network_label() -> Label:
	return _network_label


func get_network_create_button() -> Button:
	return _network_create_button


func get_network_join_button() -> Button:
	return _network_join_button


func get_network_port_field() -> LineEdit:
	return _network_port_field


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree():
		control.grab_focus()
