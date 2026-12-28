extends Control
## Modal error overlay — a friendly sticker card on a dark scrim. It keeps the
## original contract: a message, exactly one safe action ("В меню"), Esc works.

const UiKit := preload("res://screens/ui_kit.gd")

const BUTTON_SIZE := Vector2(280, 62)
const CARD_WIDTH := 920.0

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

	var dim := UiKit.make_scrim()
	dim.name = "Dim"
	add_child(dim)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var center := CenterContainer.new()
	center.name = "Center"
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var card := UiKit.make_card(32, UiKit.CARD, UiKit.INK, 5, 40.0, 32.0, Vector2(9.0, 9.0))
	card.name = "ErrorCard"
	card.custom_minimum_size = Vector2(CARD_WIDTH, 0.0)
	card.mouse_filter = Control.MOUSE_FILTER_STOP
	center.add_child(card)

	var column := VBoxContainer.new()
	column.name = "ErrorContent"
	column.add_theme_constant_override("separation", 16)
	card.add_child(column)

	var header := HBoxContainer.new()
	header.name = "ErrorHeader"
	header.add_theme_constant_override("separation", 14)
	header.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(header)
	header.add_child(UiKit.make_icon_tile("warning", UiKit.SUN, UiKit.INK, 62.0, 20))
	_title_label = UiKit.make_label("Не получилось продолжить", 38, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	_title_label.name = "Title"
	_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_title_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	header.add_child(_title_label)
	var badge := UiKit.make_badge("Соня рядом", "mint", "heart", 16)
	badge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	header.add_child(badge)

	_message_label = UiKit.make_label(message, 23, UiKit.INK, "regular", HORIZONTAL_ALIGNMENT_LEFT)
	_message_label.name = "Message"
	_message_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_message_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_message_label.custom_minimum_size = Vector2(0.0, 72.0)
	column.add_child(_message_label)

	var tip_row := HBoxContainer.new()
	tip_row.name = "ErrorTipRow"
	tip_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(tip_row)
	tip_row.add_child(UiKit.make_pill(
		"Приключение можно начать заново из главного меню", "paw", UiKit.MINT_PALE, UiKit.INK,
		18, 16, 16.0, 9.0, false
	))

	column.add_child(UiKit.make_divider())

	var footer := HBoxContainer.new()
	footer.name = "ErrorFooter"
	footer.add_theme_constant_override("separation", 14)
	footer.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(footer)
	var footer_note := UiKit.make_label("Состояние партии не сохранено — ничего не сломалось", 16, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT)
	footer_note.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	footer_note.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	footer_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	footer.add_child(footer_note)
	_menu_button = UiKit.make_button("В меню", gameplay, BUTTON_SIZE, "primary", "paw", 22)
	_menu_button.name = "MenuButton"
	_menu_button.pressed.connect(_on_menu_pressed)
	footer.add_child(_menu_button)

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
