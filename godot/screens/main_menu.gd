extends Control
## Main menu: title, optional "Продолжить", "Новая игра", "Настройки", "Выход".

const UiKit := preload("res://screens/ui_kit.gd")

const LOGICAL_WIDTH := 1440.0
const BUTTON_SIZE := Vector2(360, 64)
const BUTTON_SPACING := 20
## Title centre: Arcade y = height/3*2 from the bottom -> 960 - 640 = 320 (top-down).
const TITLE_CENTER_Y := 320.0
## Button column centre: Arcade centre - 80 in y-up -> 640 + ... = 480 + 80 = 560 (top-down).
const COLUMN_CENTER_Y := 560.0

var app = null

var _buttons: Array = []
var _title_label: Label = null
var _menu_box: VBoxContainer = null


func _ready() -> void:
	_build()


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	var gameplay: Dictionary = app.catalog.load_gameplay() if app != null else {}
	theme = UiKit.make_theme(gameplay)
	UiKit.add_background(self, gameplay)

	_title_label = UiKit.make_label("Приключения кошки Сони", UiKit.TITLE_FONT_SIZE)
	_title_label.name = "Title"
	_title_label.position = Vector2(0, TITLE_CENTER_Y - 40.0)
	_title_label.size = Vector2(LOGICAL_WIDTH, 80)
	add_child(_title_label)

	var specs: Array = []
	if app != null and app.has_paused_run():
		specs.append(["Продолжить", func() -> void: app.continue_game()])
	specs.append(["Новая игра", func() -> void: app.start_new_game()])
	specs.append(["Настройки", func() -> void: app.open_preferences()])
	specs.append(["Выход", func() -> void: app.quit_game()])

	_menu_box = VBoxContainer.new()
	_menu_box.name = "Buttons"
	_menu_box.add_theme_constant_override("separation", BUTTON_SPACING)
	var count := specs.size()
	var total_height := count * int(BUTTON_SIZE.y) + (count - 1) * BUTTON_SPACING
	_menu_box.position = Vector2((LOGICAL_WIDTH - BUTTON_SIZE.x) / 2.0, COLUMN_CENTER_Y - total_height / 2.0)
	_menu_box.size = Vector2(BUTTON_SIZE.x, total_height)
	add_child(_menu_box)

	for spec in specs:
		var button := UiKit.make_button(str(spec[0]), gameplay, BUTTON_SIZE)
		var action: Callable = spec[1]
		button.pressed.connect(action)
		_menu_box.add_child(button)
		_buttons.append(button)

	if not _buttons.is_empty():
		call_deferred("_safe_grab_focus", _buttons[0])


func get_buttons() -> Array:
	return _buttons


func get_button_texts() -> Array:
	var texts: Array = []
	for b in _buttons:
		texts.append((b as Button).text)
	return texts


func _unhandled_input(event: InputEvent) -> void:
	# Back/escape does nothing on the main menu (matches the Arcade source).
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree():
		control.grab_focus()
