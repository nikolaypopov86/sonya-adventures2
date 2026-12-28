extends Control
## Preferences: two paper cards. Left — sound and display; right — Sonya's
## palette and the LAN section. Changes still apply immediately and live in
## memory only. Public getters and focus chains stay compatible.

const UiKit := preload("res://screens/ui_kit.gd")
const Tex = preload("res://world/texture_util.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const LEFT_CARD_POS := Vector2(96.0, 202.0)
const RIGHT_CARD_POS := Vector2(744.0, 202.0)
const LEFT_CARD_SIZE := Vector2(620.0, 668.0)
const RIGHT_CARD_SIZE := Vector2(600.0, 668.0)
const CARD_MARGIN := 28.0
const BUTTON_SIZE := Vector2(240, 56)
const PALETTE_BUTTON_SIZE := Vector2(184, 50)
const PALETTE_GRID_COLUMNS := 2
const PREVIEW_SIZE := 128.0
const NETWORK_BUTTON_SIZE := Vector2(264, 56)
## Kept as a compatibility constant for tests/older callers.
const COLUMN_WIDTH := 544.0

var app = null

var _sound_slider: HSlider = null
var _music_slider: HSlider = null
var _timer_toggle: CheckButton = null
var _fullscreen_toggle: CheckButton = null
var _vsync_toggle: CheckButton = null
var _back_button: Button = null
var _focusables: Array = []
var _title_label: Label = null
var _sound_value_label: Label = null
var _music_value_label: Label = null
var _timer_state_label: Label = null
var _fullscreen_state_label: Label = null
var _vsync_state_label: Label = null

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
	_build_header()

	var prefs: Dictionary = app.preferences if app != null else {}
	_build_left_card(prefs, gameplay)
	_build_right_card(prefs, gameplay)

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


func _build_header() -> void:
	var eyebrow := UiKit.make_text("ДНЕВНИК ПУТЕШЕСТВЕННИЦЫ", "caption_label", UiKit.SECONDARY)
	eyebrow.position = Vector2(100.0, 50.0)
	eyebrow.size = Vector2(700.0, 26.0)
	add_child(eyebrow)

	_title_label = UiKit.make_text("Настройки", "display", UiKit.INK)
	_title_label.name = "Title"
	_title_label.position = Vector2(92.0, 78.0)
	_title_label.size = Vector2(760.0, 76.0)
	add_child(_title_label)

	var subtitle := UiKit.make_text("Звук, экран, Соня и локальная сеть", "body", UiKit.MUTED)
	subtitle.position = Vector2(100.0, 156.0)
	subtitle.size = Vector2(760.0, 30.0)
	add_child(subtitle)


func _build_left_card(prefs: Dictionary, gameplay: Dictionary) -> void:
	var card := UiKit.make_card(CARD_MARGIN, "PreferencesColumn")
	card.position = LEFT_CARD_POS
	card.size = LEFT_CARD_SIZE
	add_child(card)

	var column := VBoxContainer.new()
	column.name = "SoundAndDisplay"
	column.add_theme_constant_override("separation", 0)
	card.add_child(column)

	var heading := UiKit.make_text("Звук и экран", "h2", UiKit.INK)
	heading.custom_minimum_size = Vector2(0.0, 36.0)
	column.add_child(heading)
	column.add_child(UiKit.make_space(8.0))

	var sound_group := _build_slider_group(
		"Громкость эффектов", float(prefs.get("sound_volume", 1.0)), gameplay
	)
	column.add_child(sound_group["group"])
	_sound_slider = sound_group["slider"]
	_sound_value_label = sound_group["value_label"]
	column.add_child(UiKit.make_divider(6.0, 6.0))

	var music_group := _build_slider_group(
		"Громкость музыки", float(prefs.get("music_volume", 1.0)), gameplay
	)
	column.add_child(music_group["group"])
	_music_slider = music_group["slider"]
	_music_value_label = music_group["value_label"]
	column.add_child(UiKit.make_divider(6.0, 6.0))

	var timer_group := _build_toggle_group("Игра с таймером", bool(prefs.get("timer_enabled", false)), gameplay)
	column.add_child(timer_group["group"])
	_timer_toggle = timer_group["toggle"]
	_timer_state_label = timer_group["state_label"]

	var fullscreen_group := _build_toggle_group("Полный экран", bool(prefs.get("fullscreen", true)), gameplay)
	column.add_child(fullscreen_group["group"])
	_fullscreen_toggle = fullscreen_group["toggle"]
	_fullscreen_state_label = fullscreen_group["state_label"]

	var vsync_group := _build_toggle_group("Вертикальная синхронизация", bool(prefs.get("vsync", true)), gameplay)
	column.add_child(vsync_group["group"])
	_vsync_toggle = vsync_group["toggle"]
	_vsync_state_label = vsync_group["state_label"]

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(spacer)

	var note := UiKit.make_text("Настройки действуют до выхода из игры", "caption", UiKit.MUTED)
	note.name = "SettingsScopeNote"
	note.custom_minimum_size = Vector2(0.0, 24.0)
	column.add_child(note)
	column.add_child(UiKit.make_space(8.0))

	var back_row := HBoxContainer.new()
	back_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	_back_button = UiKit.make_button("Назад", gameplay, BUTTON_SIZE, "secondary")
	_back_button.name = "BackButton"
	back_row.add_child(_back_button)
	column.add_child(back_row)


func _build_right_card(prefs: Dictionary, gameplay: Dictionary) -> void:
	var card := UiKit.make_card(CARD_MARGIN, "PreferencesRightColumn")
	card.position = RIGHT_CARD_POS
	card.size = RIGHT_CARD_SIZE
	add_child(card)

	var column := VBoxContainer.new()
	column.name = "CatAndNetwork"
	column.add_theme_constant_override("separation", 0)
	card.add_child(column)

	var heading := UiKit.make_text("Соня и сеть", "h2", UiKit.INK)
	heading.custom_minimum_size = Vector2(0.0, 36.0)
	column.add_child(heading)
	column.add_child(UiKit.make_space(14.0))

	_palette_label = UiKit.make_text("Цвет кошки", "label", UiKit.INK)
	_palette_label.name = "PaletteLabel"
	_palette_label.custom_minimum_size = Vector2(0.0, 28.0)
	column.add_child(_palette_label)
	column.add_child(UiKit.make_space(10.0))

	_palette_entries = _load_palette_entries(gameplay)
	_selected_palette = _initial_palette(prefs)

	var palette_row := HBoxContainer.new()
	palette_row.name = "PaletteRow"
	palette_row.add_theme_constant_override("separation", 16)
	palette_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(palette_row)

	var preview_holder := UiKit.make_panel(UiKit.inset_style(8.0, UiKit.FIELD,
		Color(UiKit.LINE, 0.35), 8), "PalettePreviewHolder")
	preview_holder.custom_minimum_size = Vector2(148.0, 148.0)
	preview_holder.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	palette_row.add_child(preview_holder)
	var preview_center := CenterContainer.new()
	preview_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	preview_holder.add_child(preview_center)
	_palette_preview = TextureRect.new()
	_palette_preview.name = "PalettePreview"
	_palette_preview.custom_minimum_size = Vector2(PREVIEW_SIZE, PREVIEW_SIZE)
	_palette_preview.size = Vector2(PREVIEW_SIZE, PREVIEW_SIZE)
	_palette_preview.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_palette_preview.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_palette_preview.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_palette_preview.mouse_filter = Control.MOUSE_FILTER_IGNORE
	preview_center.add_child(_palette_preview)

	_palette_grid = GridContainer.new()
	_palette_grid.name = "PaletteGrid"
	_palette_grid.columns = PALETTE_GRID_COLUMNS
	_palette_grid.add_theme_constant_override("h_separation", 10)
	_palette_grid.add_theme_constant_override("v_separation", 8)
	_palette_grid.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	palette_row.add_child(_palette_grid)
	_build_palette_buttons(gameplay)

	column.add_child(UiKit.make_divider(8.0, 8.0))

	_network_label = UiKit.make_text("Сетевая игра", "label", UiKit.INK)
	_network_label.name = "NetworkLabel"
	_network_label.custom_minimum_size = Vector2(0.0, 28.0)
	column.add_child(_network_label)
	column.add_child(UiKit.make_space(10.0))

	var network_row := HBoxContainer.new()
	network_row.name = "NetworkButtons"
	network_row.add_theme_constant_override("separation", 12)
	column.add_child(network_row)
	_network_create_button = UiKit.make_button("Создать игру", gameplay, NETWORK_BUTTON_SIZE, "primary")
	_network_create_button.name = "CreateGameButton"
	_network_join_button = UiKit.make_button("Подключиться", gameplay, NETWORK_BUTTON_SIZE, "secondary")
	_network_join_button.name = "JoinGameButton"
	network_row.add_child(_network_create_button)
	network_row.add_child(_network_join_button)

	column.add_child(UiKit.make_space(12.0))

	var port_row := HBoxContainer.new()
	port_row.name = "NetworkPortRow"
	port_row.add_theme_constant_override("separation", 12)
	port_row.custom_minimum_size = Vector2(0.0, 52.0)
	var port_label := UiKit.make_text("Порт для создания игры", "body", UiKit.INK)
	port_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	port_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	port_row.add_child(port_label)
	_network_port_field = LineEdit.new()
	_network_port_field.name = "NetworkPortField"
	_network_port_field.text = str(int(prefs.get("network_port", 45454)))
	_network_port_field.max_length = 5
	_network_port_field.custom_minimum_size = Vector2(132.0, 52.0)
	_network_port_field.focus_mode = Control.FOCUS_ALL
	_network_port_field.alignment = HORIZONTAL_ALIGNMENT_CENTER
	_network_port_field.mouse_default_cursor_shape = Control.CURSOR_IBEAM
	UiKit.make_field_theme_ready(_network_port_field, 22)
	port_row.add_child(_network_port_field)
	column.add_child(port_row)
	column.add_child(UiKit.make_space(8.0))

	_network_hint = UiKit.make_text(
		"Локальная сеть (LAN): 2–4 игрока, порт 45454", "caption", UiKit.MUTED
	)
	_network_hint.name = "NetworkHint"
	_network_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_network_hint.custom_minimum_size = Vector2(0.0, 24.0)
	column.add_child(_network_hint)

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(spacer)

	var palette_note := UiKit.make_text(
		"Выбранный цвет сразу виден в меню, лобби и игре.", "caption", UiKit.MUTED
	)
	palette_note.name = "PaletteNote"
	palette_note.custom_minimum_size = Vector2(0.0, 24.0)
	column.add_child(palette_note)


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
		button.add_theme_font_size_override("font_size", 19)
		button.pressed.connect(func() -> void: _select_palette(id))
		_palette_grid.add_child(button)
		_palette_buttons[id] = button
		_palette_order.append(id)


func _palette_swatch(id: String) -> Texture2D:
	return UiKit.make_swatch_texture(_palette_color(id, "main"), 18)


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
	# The selected palette is marked by a text sign as well as by the preview
	# and gold surface, so the state is readable without relying on colour.
	for id in _palette_order:
		var button: Button = _palette_buttons.get(id, null)
		if button == null:
			continue
		var selected: bool = id == _selected_palette
		button.text = ("✓ " if selected else "") + _palette_title(id)
		UiKit.apply_palette_button(button, selected, true, 19)
	if _palette_preview != null and is_instance_valid(_palette_preview):
		var prefix := _palette_prefix(_selected_palette)
		var tex: Texture2D = null
		if prefix != "":
			tex = Tex.load_texture("%s_idle0.png" % prefix)
		_palette_preview.texture = tex


func _build_slider_group(label_text: String, value: float, gameplay: Dictionary) -> Dictionary:
	var group := VBoxContainer.new()
	group.add_theme_constant_override("separation", 4)

	var top_row := HBoxContainer.new()
	top_row.add_theme_constant_override("separation", 8)
	top_row.custom_minimum_size = Vector2(0.0, 28.0)
	var label := UiKit.make_text(label_text, "label", UiKit.INK)
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_row.add_child(label)
	var value_label := UiKit.make_text(str(roundi(clampf(value, 0.0, 1.0) * 10.0)),
		"caption_label", UiKit.SECONDARY, HORIZONTAL_ALIGNMENT_RIGHT)
	value_label.custom_minimum_size = Vector2(40.0, 0.0)
	value_label.name = "Value"
	top_row.add_child(value_label)
	group.add_child(top_row)

	var slider := UiKit.make_slider()
	slider.value = clampf(value, 0.0, 1.0)
	group.add_child(slider)
	slider.value_changed.connect(func(v: float) -> void:
		value_label.text = str(roundi(clampf(v, 0.0, 1.0) * 10.0)))
	return {"group": group, "slider": slider, "value_label": value_label}


func _build_toggle_group(label_text: String, value: bool, _gameplay: Dictionary) -> Dictionary:
	var group := HBoxContainer.new()
	group.add_theme_constant_override("separation", 8)
	group.custom_minimum_size = Vector2(0.0, 48.0)
	group.alignment = BoxContainer.ALIGNMENT_BEGIN
	var label := UiKit.make_text(label_text, "label", UiKit.INK)
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	group.add_child(label)
	var toggle := UiKit.make_toggle(value)
	toggle.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	group.add_child(toggle)
	var state_label := UiKit.make_text("Вкл" if value else "Выкл", "caption_label",
		UiKit.SECONDARY if value else UiKit.MUTED, HORIZONTAL_ALIGNMENT_RIGHT)
	state_label.name = "State"
	state_label.custom_minimum_size = Vector2(44.0, 0.0)
	group.add_child(state_label)
	toggle.toggled.connect(func(pressed: bool) -> void:
		state_label.text = "Вкл" if pressed else "Выкл"
		state_label.add_theme_color_override("font_color", UiKit.SECONDARY if pressed else UiKit.MUTED))
	return {"group": group, "toggle": toggle, "state_label": state_label}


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
