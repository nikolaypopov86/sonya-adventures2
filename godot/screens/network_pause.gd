extends Control
## Network pause / leave dialog. Host: "Пауза" with "Продолжить" and
## "Завершить игру для всех". Guest: "Игра приостановлена хозяином" (or the
## "Покинуть игру?" dialog when pressing Escape while running) with
## "Покинуть игру" / "Остаться".

const UiKit := preload("res://screens/ui_kit.gd")

const LOGICAL_WIDTH := 1440.0
const BUTTON_SIZE := Vector2(360, 64)
const DIM_COLOR := Color(0, 0, 0, 0.6)

var app = null
var flow = null
var is_host := true
var guest_paused := true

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
	box.add_theme_constant_override("separation", 22)
	box.custom_minimum_size = Vector2(560.0, 0.0)
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	center.add_child(box)

	if is_host:
		_title_text = "Пауза"
	elif guest_paused:
		_title_text = "Игра приостановлена хозяином"
	else:
		_title_text = "Покинуть игру?"
	_title_label = UiKit.make_label(_title_text, UiKit.TITLE_FONT_SIZE - 6)
	_title_label.name = "Title"
	box.add_child(_title_label)
	_hint_label = UiKit.make_label(
		"Соединение продолжает работать на паузе" if is_host else "Остальные игроки продолжают, если вы выйдете",
		UiKit.menu_font_size(gameplay) + 2)
	_hint_label.name = "Hint"
	_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_hint_label)

	if is_host:
		_resume_button = UiKit.make_button("Продолжить", gameplay, BUTTON_SIZE)
		_resume_button.name = "ResumeButton"
		_resume_button.pressed.connect(func() -> void:
			if app != null:
				app.network_pause_resume())
		box.add_child(_resume_button)
		_abort_button = UiKit.make_button("Завершить игру для всех", gameplay, BUTTON_SIZE)
		_abort_button.name = "AbortButton"
		_abort_button.pressed.connect(func() -> void:
			if app != null:
				app.network_pause_abort())
		box.add_child(_abort_button)
		_first_focus = _resume_button
	else:
		_leave_button = UiKit.make_button("Покинуть игру", gameplay, BUTTON_SIZE)
		_leave_button.name = "LeaveButton"
		_leave_button.pressed.connect(func() -> void:
			if app != null:
				app.network_pause_leave())
		box.add_child(_leave_button)
		_stay_button = UiKit.make_button("Остаться", gameplay, BUTTON_SIZE)
		_stay_button.name = "StayButton"
		_stay_button.pressed.connect(func() -> void:
			if app != null:
				app.hide_network_pause())
		box.add_child(_stay_button)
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
