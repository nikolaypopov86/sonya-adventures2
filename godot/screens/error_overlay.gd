extends Control
## Modal error overlay: dimmed background, message and the only safe action
## ("В меню"). Shown for transport failures and world build failures.

const UiKit := preload("res://screens/ui_kit.gd")

const DIM_COLOR := Color(0, 0, 0, 0.65)
const BUTTON_SIZE := Vector2(360, 64)
const MESSAGE_WIDTH := 1100.0

var app = null
var message: String = ""

var _title_label: Label = null
var _message_label: Label = null
var _menu_button: Button = null


func _ready() -> void:
	_build()


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	var gameplay: Dictionary = app.catalog.load_gameplay() if app != null else {}
	theme = UiKit.make_theme(gameplay)

	var dim := ColorRect.new()
	dim.name = "Dim"
	dim.color = DIM_COLOR
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(dim)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var center := CenterContainer.new()
	center.name = "Center"
	add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 24)
	box.custom_minimum_size = Vector2(MESSAGE_WIDTH, 0)
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	center.add_child(box)

	_title_label = UiKit.make_label("Произошла ошибка", UiKit.TITLE_FONT_SIZE)
	box.add_child(_title_label)

	_message_label = UiKit.make_label(message, 26)
	_message_label.name = "Message"
	_message_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_message_label.custom_minimum_size = Vector2(MESSAGE_WIDTH, 0)
	box.add_child(_message_label)

	var holder := HBoxContainer.new()
	holder.alignment = BoxContainer.ALIGNMENT_CENTER
	_menu_button = UiKit.make_button("В меню", gameplay, BUTTON_SIZE)
	_menu_button.name = "MenuButton"
	_menu_button.pressed.connect(_on_menu_pressed)
	holder.add_child(_menu_button)
	box.add_child(holder)

	call_deferred("_safe_grab_focus", _menu_button)


func set_message(text: String) -> void:
	message = text
	if _message_label != null and is_instance_valid(_message_label):
		_message_label.text = text


func get_message() -> String:
	return message


func _on_menu_pressed() -> void:
	if app != null:
		app.open_main_menu()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_on_menu_pressed()


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree():
		control.grab_focus()
