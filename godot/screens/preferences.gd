extends Control
## Preferences: two volume sliders and three toggles; changes apply immediately.

const UiKit := preload("res://screens/ui_kit.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const SLIDER_WIDTH := 1440.0 / 3.5
const BUTTON_SIZE := Vector2(360, 64)
const ROW_SEPARATION := 30
const GROUP_INNER_SEPARATION := 10
const TITLE_CENTER_Y := 240.0       # Arcade y = height/4*3 from bottom -> 960-720
const COLUMN_CENTER_Y := 560.0

var app = null

var _sound_slider: HSlider = null
var _music_slider: HSlider = null
var _timer_toggle: CheckButton = null
var _fullscreen_toggle: CheckButton = null
var _vsync_toggle: CheckButton = null
var _back_button: Button = null
var _focusables: Array = []
var _title_label: Label = null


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
	var column := VBoxContainer.new()
	column.name = "PreferencesColumn"
	column.add_theme_constant_override("separation", ROW_SEPARATION)
	column.alignment = BoxContainer.ALIGNMENT_CENTER
	column.position = Vector2((LOGICAL_WIDTH - 480.0) / 2.0, 300.0)
	column.custom_minimum_size = Vector2(480, 0)
	add_child(column)

	# --- volume sliders -------------------------------------------------
	var sound_group := _build_slider_group(
		"Громкость эффектов", float(prefs.get("sound_volume", 1.0)), gameplay
	)
	column.add_child(sound_group["group"])
	_sound_slider = sound_group["slider"]

	var music_group := _build_slider_group(
		"Громкость музыки", float(prefs.get("music_volume", 1.0)), gameplay
	)
	column.add_child(music_group["group"])
	_music_slider = music_group["slider"]

	# --- toggles ---------------------------------------------------------
	var timer_group := _build_toggle_group("Игра с таймером", bool(prefs.get("timer_enabled", false)), gameplay)
	column.add_child(timer_group["group"])
	_timer_toggle = timer_group["toggle"]

	var fullscreen_group := _build_toggle_group("Полный экран", bool(prefs.get("fullscreen", true)), gameplay)
	column.add_child(fullscreen_group["group"])
	_fullscreen_toggle = fullscreen_group["toggle"]

	var vsync_group := _build_toggle_group("Вертикальная синхронизация", bool(prefs.get("vsync", true)), gameplay)
	column.add_child(vsync_group["group"])
	_vsync_toggle = vsync_group["toggle"]

	# --- back button -----------------------------------------------------
	var back_holder := HBoxContainer.new()
	back_holder.alignment = BoxContainer.ALIGNMENT_CENTER
	_back_button = UiKit.make_button("Назад", gameplay, BUTTON_SIZE)
	back_holder.add_child(_back_button)
	column.add_child(back_holder)

	_focusables = [_sound_slider, _music_slider, _timer_toggle, _fullscreen_toggle, _vsync_toggle, _back_button]
	_wire_focus()

	# Connect only after the initial values are in place, so building the
	# screen never fires application callbacks.
	_sound_slider.value_changed.connect(func(value: float) -> void: app.set_sound_volume(value))
	_music_slider.value_changed.connect(func(value: float) -> void: app.set_music_volume(value))
	_timer_toggle.toggled.connect(func(pressed: bool) -> void: app.set_timer_enabled(pressed))
	_fullscreen_toggle.toggled.connect(func(pressed: bool) -> void: app.apply_fullscreen(pressed))
	_vsync_toggle.toggled.connect(func(pressed: bool) -> void: app.apply_vsync(pressed))
	_back_button.pressed.connect(func() -> void: app.open_main_menu())

	if not _focusables.is_empty():
		call_deferred("_safe_grab_focus", _focusables[0])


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
	# Up/down moves through the rows (wrapping); sliders keep left/right for
	# value changes and CheckButtons/Buttons ignore them.
	var count := _focusables.size()
	for i in count:
		var node: Control = _focusables[i]
		var prev_node: Control = _focusables[(i - 1 + count) % count]
		var next_node: Control = _focusables[(i + 1) % count]
		node.set_focus_neighbor(SIDE_TOP, node.get_path_to(prev_node))
		node.set_focus_neighbor(SIDE_BOTTOM, node.get_path_to(next_node))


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


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree():
		control.grab_focus()
