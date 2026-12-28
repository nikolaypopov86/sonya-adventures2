extends Control
## Main menu (Night Forest): title top-left, subtitle, vertical action list on
## the left, darkened level frame behind. One amber primary action.

const UiKit := preload("res://screens/ui_kit.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const SAFE_MARGIN := 96.0
const BUTTON_SIZE := Vector2(360, 64)
const BUTTON_SPACING := 20
const COLUMN_TOP := 132.0

var app = null

var _buttons: Array = []
var _title_label: Label = null
var _subtitle_label: Label = null
var _menu_box: VBoxContainer = null
var _hint_label: Label = null
var _cat_sprite: TextureRect = null


func _ready() -> void:
	_build()


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	var gameplay: Dictionary = app.catalog.load_gameplay() if app != null else {}
	theme = UiKit.make_theme(gameplay)
	UiKit.add_background(self, gameplay)

	var column := VBoxContainer.new()
	column.name = "MenuColumn"
	column.position = Vector2(SAFE_MARGIN, COLUMN_TOP)
	column.add_theme_constant_override("separation", 14)
	add_child(column)

	_title_label = UiKit.make_heading("Приключения кошки Сони", UiKit.TITLE_FONT_SIZE)
	_title_label.name = "Title"
	_title_label.custom_minimum_size = Vector2(760.0, 0.0)
	_title_label.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	column.add_child(_title_label)

	_subtitle_label = UiKit.make_label(
		"Тихая сказка, которую можно пройти вместе",
		UiKit.BODY_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT, "regular"
	)
	_subtitle_label.name = "Subtitle"
	column.add_child(_subtitle_label)

	var gap := Control.new()
	gap.name = "Gap"
	gap.custom_minimum_size = Vector2(0.0, 30.0)
	gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(gap)

	var specs: Array = []
	if app != null and app.has_paused_run():
		specs.append(["Продолжить", func() -> void: app.continue_game(), "primary"])
		specs.append(["Новая игра", func() -> void: app.start_new_game(), "secondary"])
	else:
		specs.append(["Новая игра", func() -> void: app.start_new_game(), "primary"])
	specs.append(["Настройки", func() -> void: app.open_preferences(), "secondary"])

	_menu_box = VBoxContainer.new()
	_menu_box.name = "Buttons"
	_menu_box.add_theme_constant_override("separation", BUTTON_SPACING)
	_menu_box.custom_minimum_size = Vector2(BUTTON_SIZE.x, 0.0)
	_menu_box.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	column.add_child(_menu_box)

	for spec in specs:
		var button := UiKit.make_button(str(spec[0]), gameplay, BUTTON_SIZE, str(spec[2]))
		var action: Callable = spec[1]
		button.pressed.connect(action)
		_menu_box.add_child(button)
		_buttons.append(button)

	var divider_gap := Control.new()
	divider_gap.custom_minimum_size = Vector2(0.0, 4.0)
	divider_gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_menu_box.add_child(divider_gap)
	var divider := UiKit.make_divider()
	divider.custom_minimum_size = Vector2(BUTTON_SIZE.x, 1.0)
	divider.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_menu_box.add_child(divider)

	var quit_button := UiKit.make_button("Выход", gameplay, BUTTON_SIZE, "quiet")
	quit_button.pressed.connect(func() -> void: app.quit_game())
	_menu_box.add_child(quit_button)
	_buttons.append(quit_button)

	# Decorative cat in the current palette (pixel art stays crisp).
	_cat_sprite = UiKit.make_cat_sprite(UiKit.selected_cat_prefix(app, gameplay), 7.0)
	_cat_sprite.position = Vector2(1060.0, 470.0)
	add_child(_cat_sprite)

	_hint_label = UiKit.make_label(
		"Enter — выбрать    ·    ↑ ↓ — переход    ·    Esc — назад",
		UiKit.CAPTION_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT, "regular"
	)
	_hint_label.name = "ControlsHint"
	_hint_label.position = Vector2(SAFE_MARGIN, LOGICAL_HEIGHT - 72.0)
	_hint_label.size = Vector2(LOGICAL_WIDTH - SAFE_MARGIN * 2.0, 28.0)
	add_child(_hint_label)

	if not _buttons.is_empty():
		call_deferred("_safe_grab_focus", _buttons[0])


func get_buttons() -> Array:
	return _buttons


func get_button_texts() -> Array:
	var texts: Array = []
	for b in _buttons:
		texts.append((b as Button).text)
	return texts


func get_title_text() -> String:
	return _title_label.text if _title_label != null else ""


func _unhandled_input(event: InputEvent) -> void:
	# Back/escape does nothing on the main menu (matches the Arcade source).
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree():
		control.grab_focus()
