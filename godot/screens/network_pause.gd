extends Control
## Network pause / leave dialog (Night Forest): scrim + centered dark card.
## Host: "Пауза" with amber primary "Продолжить" and danger
## "Завершить игру для всех". Guest: "Игра приостановлена хозяином" (or the
## "Покинуть игру?" dialog when pressing Escape while running) with the safe
## action "Остаться" as primary and "Покинуть игру" as danger.

const UiKit := preload("res://screens/ui_kit.gd")

const CARD_WIDTH := 620.0
const BUTTON_SIZE := Vector2(360, 56)

var app = null
var flow = null
var is_host := true
var guest_paused := true

var _card: PanelContainer = null
var _title_label: Label = null
var _hint_label: Label = null
var _resume_button: Button = null
var _abort_button: Button = null
var _leave_button: Button = null
var _stay_button: Button = null
var _title_text := ""
var _first_focus: Button = null


func configure(p_flow, p_is_host: bool, p_guest_paused: bool = true) -> void:
	flow = p_flow
	is_host = p_is_host
	guest_paused = p_guest_paused


func _ready() -> void:
	_build()


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	var gameplay: Dictionary = app.catalog.load_gameplay() if app != null else {}
	theme = UiKit.make_theme(gameplay)
	UiKit.make_scrim(self, "Dim")

	var center := CenterContainer.new()
	center.name = "Center"
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_card = UiKit.make_panel("card", 32.0, 28.0)
	_card.name = "PauseCard"
	_card.custom_minimum_size = Vector2(CARD_WIDTH, 0.0)
	center.add_child(_card)

	var box := VBoxContainer.new()
	box.name = "Content"
	box.add_theme_constant_override("separation", 18)
	_card.add_child(box)

	if is_host:
		_title_text = "Пауза"
	elif guest_paused:
		_title_text = "Игра приостановлена хозяином"
	else:
		_title_text = "Покинуть игру?"
	_title_label = UiKit.make_heading(_title_text, 36, UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT)
	_title_label.name = "Title"
	_title_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_title_label.custom_minimum_size = Vector2(CARD_WIDTH - 64.0, 0.0)
	box.add_child(_title_label)

	_hint_label = UiKit.make_label(
		"Соединение продолжает работать на паузе" if is_host else "Остальные игроки продолжают, если вы выйдете",
		UiKit.BODY_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT, "regular")
	_hint_label.name = "Hint"
	_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint_label.custom_minimum_size = Vector2(CARD_WIDTH - 64.0, 0.0)
	box.add_child(_hint_label)

	box.add_child(UiKit.make_divider())

	var buttons := VBoxContainer.new()
	buttons.name = "Buttons"
	buttons.add_theme_constant_override("separation", 12)
	box.add_child(buttons)

	if is_host:
		_resume_button = UiKit.make_button("Продолжить", gameplay, BUTTON_SIZE, "primary")
		_resume_button.name = "ResumeButton"
		_resume_button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		_resume_button.pressed.connect(func() -> void:
			if app != null:
				app.network_pause_resume())
		buttons.add_child(_resume_button)
		buttons.add_child(UiKit.make_divider())
		_abort_button = UiKit.make_button("Завершить игру для всех", gameplay, BUTTON_SIZE, "danger")
		_abort_button.name = "AbortButton"
		_abort_button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		_abort_button.pressed.connect(func() -> void:
			if app != null:
				app.network_pause_abort())
		buttons.add_child(_abort_button)
		_first_focus = _resume_button
	else:
		_stay_button = UiKit.make_button("Остаться", gameplay, BUTTON_SIZE, "primary")
		_stay_button.name = "StayButton"
		_stay_button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		_stay_button.pressed.connect(func() -> void:
			if app != null:
				app.hide_network_pause())
		buttons.add_child(_stay_button)
		_leave_button = UiKit.make_button("Покинуть игру", gameplay, BUTTON_SIZE, "danger")
		_leave_button.name = "LeaveButton"
		_leave_button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		_leave_button.pressed.connect(func() -> void:
			if app != null:
				app.network_pause_leave())
		buttons.add_child(_leave_button)
		_first_focus = _stay_button
	if _first_focus != null:
		call_deferred("_safe_grab_focus", _first_focus)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		if not is_host and app != null:
			app.hide_network_pause()


func get_title_text() -> String:
	return _title_text


func get_resume_button() -> Button:
	return _resume_button


func get_abort_button() -> Button:
	return _abort_button


func get_leave_button() -> Button:
	return _leave_button


func get_stay_button() -> Button:
	return _stay_button


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree():
		control.grab_focus()
