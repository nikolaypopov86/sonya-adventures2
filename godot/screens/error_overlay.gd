extends Control
## Modal error overlay (Night Forest): scrim, centered dark card with a calm
## human heading, the reason as body text and the only safe action ("В меню").

const UiKit := preload("res://screens/ui_kit.gd")

const CARD_WIDTH := 760.0
const BUTTON_SIZE := Vector2(240, 56)
const TITLE_TEXT := "Не получилось продолжить"

var app = null
var message: String = ""

var _card: PanelContainer = null
var _title_label: Label = null
var _message_label: Label = null
var _menu_button: Button = null


func _ready() -> void:
	_build()


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	var gameplay: Dictionary = app.catalog.load_gameplay() if app != null else {}
	theme = UiKit.make_theme(gameplay)
	UiKit.make_scrim(self)

	var center := CenterContainer.new()
	center.name = "Center"
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_card = UiKit.make_panel("card", 32.0, 28.0)
	_card.name = "ErrorCard"
	_card.custom_minimum_size = Vector2(CARD_WIDTH, 0.0)
	center.add_child(_card)

	var box := VBoxContainer.new()
	box.name = "Content"
	box.add_theme_constant_override("separation", 18)
	_card.add_child(box)

	_title_label = UiKit.make_heading(TITLE_TEXT, 36, UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT)
	_title_label.name = "Title"
	box.add_child(_title_label)

	_message_label = UiKit.make_label(message, 22, UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT, "regular")
	_message_label.name = "Message"
	_message_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_message_label.custom_minimum_size = Vector2(CARD_WIDTH - 64.0, 0.0)
	_message_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(_message_label)

	box.add_child(UiKit.make_divider())

	var holder := HBoxContainer.new()
	holder.alignment = BoxContainer.ALIGNMENT_END
	_menu_button = UiKit.make_button("В меню", gameplay, BUTTON_SIZE, "primary")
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


func get_title_text() -> String:
	return _title_label.text if _title_label != null else TITLE_TEXT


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
