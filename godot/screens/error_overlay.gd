extends Control
## Modal error overlay: scrim, a calm paper card with a human heading, the
## reason as body text and the only safe action ("В меню").

const UiKit := preload("res://screens/ui_kit.gd")

const BUTTON_SIZE := Vector2(280, 60)
const PANEL_WIDTH := 780.0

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
	UiKit.add_background(self, gameplay)

	var dim := UiKit.make_modal("Dim")
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(dim)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var center := CenterContainer.new()
	center.name = "Center"
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var panel := PanelContainer.new()
	panel.name = "ErrorPanel"
	panel.custom_minimum_size = Vector2(PANEL_WIDTH, 0.0)
	var panel_style := UiKit.card_style(36.0)
	panel_style.content_margin_left = 40.0
	panel_style.content_margin_right = 40.0
	panel.add_theme_stylebox_override("panel", panel_style)
	center.add_child(panel)

	var content := VBoxContainer.new()
	content.name = "Content"
	content.add_theme_constant_override("separation", 0)
	panel.add_child(content)

	var header := HBoxContainer.new()
	header.name = "Header"
	header.add_theme_constant_override("separation", 18)
	content.add_child(header)
	var icon_plate := UiKit.make_panel(UiKit.panel_style(UiKit.FIELD, UiKit.LINE, 2, 12, 12.0),
		"IconPlate")
	icon_plate.custom_minimum_size = Vector2(72.0, 72.0)
	icon_plate.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	header.add_child(icon_plate)
	var paw := UiKit.make_paw(44)
	paw.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	paw.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	icon_plate.add_child(paw)
	var titles := VBoxContainer.new()
	titles.add_theme_constant_override("separation", 2)
	titles.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	titles.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	header.add_child(titles)
	var eyebrow := UiKit.make_text("ПРЕРВАННЫЙ МАРШРУТ", "caption_label", UiKit.SECONDARY)
	eyebrow.custom_minimum_size = Vector2(0.0, 24.0)
	titles.add_child(eyebrow)
	_title_label = UiKit.make_text("Не получилось продолжить", "h1", UiKit.INK)
	_title_label.name = "Title"
	_title_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	titles.add_child(_title_label)

	content.add_child(UiKit.make_space(22.0))

	var message_inset := UiKit.make_inset(18.0, "MessagePanel")
	var message_label := UiKit.make_text(message, "body", UiKit.INK)
	message_label.name = "Message"
	message_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	message_label.custom_minimum_size = Vector2(0.0, 28.0)
	message_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	message_inset.add_child(message_label)
	_message_label = message_label
	content.add_child(message_inset)

	content.add_child(UiKit.make_space(14.0))
	var hint := UiKit.make_text("Вернитесь в меню: там можно изменить настройки и попробовать снова.",
		"caption", UiKit.MUTED)
	hint.name = "Hint"
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	content.add_child(hint)
	content.add_child(UiKit.make_space(24.0))

	var holder := HBoxContainer.new()
	holder.alignment = BoxContainer.ALIGNMENT_END
	_menu_button = UiKit.make_button("В меню", gameplay, BUTTON_SIZE, "primary")
	_menu_button.name = "MenuButton"
	_menu_button.pressed.connect(_on_menu_pressed)
	holder.add_child(_menu_button)
	content.add_child(holder)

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
