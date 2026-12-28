extends Control
## Preferences: two columns. Left — volumes and toggles (as before); right —
## cat colour (six palettes with a preview) and the network section. Changes
## apply immediately and live in memory only.

const UiKit := preload("res://screens/ui_kit.gd")
const Tex = preload("res://world/texture_util.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const SLIDER_WIDTH := 1440.0 / 4.2
const BUTTON_SIZE := Vector2(360, 64)
const COLUMN_WIDTH := 520.0
const LEFT_COLUMN_X := 120.0
const RIGHT_COLUMN_X := 800.0
const COLUMNS_TOP := 250.0
const ROW_SEPARATION := 22
const GROUP_INNER_SEPARATION := 8
const PALETTE_BUTTON_SIZE := Vector2(232, 48)
const PALETTE_GRID_COLUMNS := 2
const PREVIEW_SIZE := 128.0
const NETWORK_BUTTON_SIZE := Vector2(232, 56)
const TITLE_CENTER_Y := 150.0

var app = null

var _sound_slider: HSlider = null
var _music_slider: HSlider = null
var _timer_toggle: CheckButton = null
var _fullscreen_toggle: CheckButton = null
var _vsync_toggle: CheckButton = null
var _back_button: Button = null
var _focusables: Array = []
var _title_label: Label = null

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

	_title_label = UiKit.make_label("Приключения кошки Сони", UiKit.TITLE_FONT_SIZE)
	_title_label.position = Vector2(0, TITLE_CENTER_Y - 40.0)
	_title_label.size = Vector2(LOGICAL_WIDTH, 80)
	add_child(_title_label)

	var prefs: Dictionary = app.preferences if app != null else {}
	var left := VBoxContainer.new()
	left.name = "PreferencesColumn"
	left.add_theme_constant_override("separation", ROW_SEPARATION)
	left.position = Vector2(LEFT_COLUMN_X, COLUMNS_TOP)
	left.custom_minimum_size = Vector2(COLUMN_WIDTH, 0)
	add_child(left)

	# --- volume sliders -------------------------------------------------
	var sound_group := _build_slider_group(
		"Громкость эффектов", float(prefs.get("sound_volume", 1.0)), gameplay
	)
	left.add_child(sound_group["group"])
	_sound_slider = sound_group["slider"]

	var music_group := _build_slider_group(
		"Громкость музыки", float(prefs.get("music_volume", 1.0)), gameplay
	)
	left.add_child(music_group["group"])
	_music_slider = music_group["slider"]

	# --- toggles ---------------------------------------------------------
	var timer_group := _build_toggle_group("Игра с таймером", bool(prefs.get("timer_enabled", false)), gameplay)
	left.add_child(timer_group["group"])
	_timer_toggle = timer_group["toggle"]

	var fullscreen_group := _build_toggle_group("Полный экран", bool(prefs.get("fullscreen", true)), gameplay)
	left.add_child(fullscreen_group["group"])
	_fullscreen_toggle = fullscreen_group["toggle"]

	var vsync_group := _build_toggle_group("Вертикальная синхронизация", bool(prefs.get("vsync", true)), gameplay)
	left.add_child(vsync_group["group"])
	_vsync_toggle = vsync_group["toggle"]

	# --- back button -----------------------------------------------------
	var back_holder := HBoxContainer.new()
	back_holder.alignment = BoxContainer.ALIGNMENT_CENTER
	_back_button = UiKit.make_button("Назад", gameplay, BUTTON_SIZE)
	back_holder.add_child(_back_button)
	left.add_child(back_holder)

	# --- right column: cat colour ---------------------------------------
	var right := VBoxContainer.new()
	right.name = "PreferencesRightColumn"
	right.add_theme_constant_override("separation", 14)
	right.position = Vector2(RIGHT_COLUMN_X, COLUMNS_TOP)
	right.custom_minimum_size = Vector2(COLUMN_WIDTH, 0)
	add_child(right)

	_palette_label = UiKit.make_label("Цвет кошки", UiKit.menu_font_size(gameplay) + 6)
	_palette_label.name = "PaletteLabel"
	_palette_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	right.add_child(_palette_label)

	_palette_entries = _load_palette_entries(gameplay)
	_selected_palette = _initial_palette(prefs)

	var palette_row := HBoxContainer.new()
	palette_row.name = "PaletteRow"
	palette_row.add_theme_constant_override("separation", 16)
	right.add_child(palette_row)

	var preview_holder := Control.new()
	preview_holder.custom_minimum_size = Vector2(PREVIEW_SIZE + 16.0, PREVIEW_SIZE + 16.0)
	palette_row.add_child(preview_holder)
	_palette_preview = TextureRect.new()
	_palette_preview.name = "PalettePreview"
	_palette_preview.position = Vector2(8, 8)
	_palette_preview.size = Vector2(PREVIEW_SIZE, PREVIEW_SIZE)
	_palette_preview.custom_minimum_size = Vector2(PREVIEW_SIZE, PREVIEW_SIZE)
	_palette_preview.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_palette_preview.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_palette_preview.mouse_filter = Control.MOUSE_FILTER_IGNORE
	preview_holder.add_child(_palette_preview)

	_palette_grid = GridContainer.new()
	_palette_grid.name = "PaletteGrid"
	_palette_grid.columns = PALETTE_GRID_COLUMNS
	_palette_grid.add_theme_constant_override("h_separation", 10)
	_palette_grid.add_theme_constant_override("v_separation", 8)
	palette_row.add_child(_palette_grid)
	_build_palette_buttons(gameplay)

	# --- right column: network ------------------------------------------
	_network_label = UiKit.make_label("Сетевая игра", UiKit.menu_font_size(gameplay) + 6)
	_network_label.name = "NetworkLabel"
	_network_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	right.add_child(_network_label)

	var network_row := HBoxContainer.new()
	network_row.name = "NetworkButtons"
	network_row.add_theme_constant_override("separation", 12)
	right.add_child(network_row)
	_network_create_button = UiKit.make_button("Создать игру", gameplay, NETWORK_BUTTON_SIZE)
	_network_create_button.name = "CreateGameButton"
	_network_join_button = UiKit.make_button("Подключиться", gameplay, NETWORK_BUTTON_SIZE)
	_network_join_button.name = "JoinGameButton"
	network_row.add_child(_network_create_button)
	network_row.add_child(_network_join_button)

	var port_row := HBoxContainer.new()
	port_row.name = "NetworkPortRow"
	port_row.add_theme_constant_override("separation", 10)
	var port_label := UiKit.make_label("Порт для создания игры", UiKit.menu_font_size(gameplay))
	port_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	port_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	port_row.add_child(port_label)
	_network_port_field = LineEdit.new()
	_network_port_field.name = "NetworkPortField"
	_network_port_field.text = str(int(prefs.get("network_port", 45454)))
	_network_port_field.max_length = 5
	_network_port_field.custom_minimum_size = Vector2(110, 44)
	_network_port_field.focus_mode = Control.FOCUS_ALL
	_network_port_field.add_theme_font_size_override("font_size", UiKit.menu_font_size(gameplay) + 2)
	port_row.add_child(_network_port_field)
	right.add_child(port_row)

	_network_hint = UiKit.make_label(
		"Локальная сеть (LAN): 2–4 игрока, порт 45454", UiKit.menu_font_size(gameplay) - 4
	)
	_network_hint.name = "NetworkHint"
	_network_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_network_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_network_hint.custom_minimum_size = Vector2(COLUMN_WIDTH, 0)
	right.add_child(_network_hint)

	_focusables = [_sound_slider, _music_slider, _timer_toggle, _fullscreen_toggle, _vsync_toggle, _back_button]
	_wire_focus()
	_refresh_palette_ui()

	# Connect only after the initial values are in place, so building the
	# screen never fires application callbacks.
	_sound_slider.value_changed.connect(func(value: float) -> void: app.set_sound_volume(value))
	_music_slider.value_changed.connect(func(value: float) -> void: app.set_music_volume(value))
	_timer_toggle.toggled.connect(func(pressed: bool) -> void: app.set_timer_enabled(pressed))
	_fullscreen_toggle.toggled.connect(func(pressed: bool) -> void: app.apply_fullscreen(pressed))
	_vsync_toggle.toggled.connect(func(pressed: bool) -> void: app.apply_vsync(pressed))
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
		var button := UiKit.make_button(str(entry.get("title", id)), gameplay, PALETTE_BUTTON_SIZE)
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
	for id in _palette_order:
		var button: Button = _palette_buttons.get(id, null)
		if button == null:
			continue
		var selected: bool = id == _selected_palette
		button.text = ("✓ " if selected else "") + _palette_title(id)
		var style := StyleBoxFlat.new()
		style.bg_color = Color(0.30, 0.47, 0.47, 1.0) if selected else Color(0.184314, 0.309804, 0.309804, 1.0)
		style.border_color = Color(1, 1, 1, 1) if selected else Color(1, 1, 1, 0.0)
		style.set_border_width_all(2 if selected else 0)
		style.set_corner_radius_all(0)
		style.content_margin_left = 12.0
		style.content_margin_right = 12.0
		style.content_margin_top = 6.0
		style.content_margin_bottom = 6.0
		button.add_theme_stylebox_override("normal", style)
	if _palette_preview != null and is_instance_valid(_palette_preview):
		var prefix := _palette_prefix(_selected_palette)
		var tex: Texture2D = null
		if prefix != "":
			tex = Tex.load_texture("%s_idle0.png" % prefix)
		_palette_preview.texture = tex


func _build_slider_group(label_text: String, value: float, gameplay: Dictionary) -> Dictionary:
	var group := VBoxContainer.new()
	group.add_theme_constant_override("separation", GROUP_INNER_SEPARATION)
	var label := UiKit.make_label(label_text, UiKit.menu_font_size(gameplay))
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	group.add_child(label)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	row.alignment = BoxContainer.ALIGNMENT_BEGIN
	var min_label := UiKit.make_label("0", UiKit.menu_font_size(gameplay))
	var max_label := UiKit.make_label("10", UiKit.menu_font_size(gameplay))
	var slider := HSlider.new()
	slider.min_value = 0.0
	slider.max_value = 1.0
	slider.step = 0.1
	slider.value = clampf(value, 0.0, 1.0)
	slider.custom_minimum_size = Vector2(SLIDER_WIDTH, 32)
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slider.focus_mode = Control.FOCUS_ALL
	slider.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	row.add_child(min_label)
	row.add_child(slider)
	row.add_child(max_label)
	group.add_child(row)
	return {"group": group, "slider": slider}


func _build_toggle_group(label_text: String, value: bool, gameplay: Dictionary) -> Dictionary:
	var group := HBoxContainer.new()
	group.add_theme_constant_override("separation", 10)
	group.alignment = BoxContainer.ALIGNMENT_BEGIN
	var label := UiKit.make_label(label_text, UiKit.menu_font_size(gameplay))
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	var toggle := CheckButton.new()
	toggle.button_pressed = value
	toggle.focus_mode = Control.FOCUS_ALL
	toggle.custom_minimum_size = Vector2(48, 32)
	toggle.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	group.add_child(label)
	group.add_child(toggle)
	return {"group": group, "toggle": toggle}


func _wire_focus() -> void:
	# Left column keeps the original wrapping up/down chain: sliders keep
	# left/right for value changes. The right column is a second wrapping
	# chain (palette buttons, then the network buttons); left/right crosses
	# between the columns.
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
