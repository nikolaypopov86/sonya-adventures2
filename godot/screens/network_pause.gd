extends Control
## Network pause / leave dialog. Host: "Пауза" with "Продолжить" and
## "Завершить игру для всех". Guest: "Игра приостановлена хозяином" (or the
## "Покинуть игру?" dialog when pressing Escape while running) with
## "Покинуть игру" / "Остаться". Focus defaults to the safe action.

const UiKit := preload("res://screens/ui_kit.gd")

const BUTTON_SIZE := Vector2(380, 60)
const PANEL_WIDTH := 680.0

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

	var dim := UiKit.make_modal("Dim")
	add_child(dim)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var center := CenterContainer.new()
	center.name = "Center"
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var panel := UiKit.make_panel(UiKit.card_style(36.0), "PausePanel")
	panel.custom_minimum_size = Vector2(PANEL_WIDTH, 0.0)
	center.add_child(panel)
	var box := VBoxContainer.new()
	box.name = "Content"
	box.add_theme_constant_override("separation", 0)
	panel.add_child(box)

	if is_host:
		_title_text = "Пауза"
	elif guest_paused:
		_title_text = "Игра приостановлена хозяином"
	else:
		_title_text = "Покинуть игру?"
	var short_title := _title_text.length() <= 16
	var eyebrow_text := "ПАУЗА" if (is_host or guest_paused) else "ВЫХОД ИЗ ИГРЫ"
	if short_title and not is_host and not guest_paused:
		eyebrow_text = "ВЫХОД ИЗ ИГРЫ"
	elif guest_paused and not short_title:
		eyebrow_text = "ПАУЗА ХОЗЯИНА"
	elif is_host:
		eyebrow_text = "ИГРОВАЯ КОМНАТА"
	var eyebrow := UiKit.make_text(eyebrow_text, "caption_label", UiKit.SECONDARY,
		HORIZONTAL_ALIGNMENT_CENTER)
	eyebrow.custom_minimum_size = Vector2(0.0, 24.0)
	box.add_child(eyebrow)
	box.add_child(UiKit.make_space(4.0))

	if short_title:
		_title_label = UiKit.make_text(_title_text, "display", UiKit.INK,
			HORIZONTAL_ALIGNMENT_CENTER)
		_title_label.add_theme_font_size_override("font_size", 48)
		_title_label.custom_minimum_size = Vector2(0.0, 62.0)
	else:
		_title_label = UiKit.make_text(_title_text, "h1", UiKit.INK, HORIZONTAL_ALIGNMENT_CENTER)
		_title_label.add_theme_font_size_override("font_size", 34)
		_title_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_title_label.custom_minimum_size = Vector2(0.0, 48.0)
	_title_label.name = "Title"
	box.add_child(_title_label)
	box.add_child(UiKit.make_space(10.0))

	var hint_text := "Соединение продолжает работать на паузе"
	if not is_host and guest_paused:
		hint_text = "Игру приостановил хозяин. Можно остаться и подождать."
	elif not is_host:
		hint_text = "Остальные игроки продолжат без вас."
	_hint_label = UiKit.make_text(hint_text, "body", UiKit.MUTED, HORIZONTAL_ALIGNMENT_CENTER)
	_hint_label.name = "Hint"
	_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(_hint_label)
	box.add_child(UiKit.make_space(24.0))

	if is_host:
		_resume_button = _add_centered_button(box, "Продолжить", "primary", "ResumeButton")
		_resume_button.pressed.connect(func() -> void:
			if app != null:
				app.network_pause_resume())
		box.add_child(UiKit.make_divider(4.0, 4.0))
		_abort_button = _add_centered_button(box, "Завершить игру для всех", "danger", "AbortButton")
		_abort_button.pressed.connect(func() -> void:
			if app != null:
				app.network_pause_abort())
		_first_focus = _resume_button
	else:
		_stay_button = _add_centered_button(box, "Остаться", "primary", "StayButton")
		_stay_button.pressed.connect(func() -> void:
			if app != null:
				app.hide_network_pause())
		box.add_child(UiKit.make_divider(4.0, 4.0))
		_leave_button = _add_centered_button(box, "Покинуть игру", "danger", "LeaveButton")
		_leave_button.pressed.connect(func() -> void:
			if app != null:
				app.network_pause_leave())
		_first_focus = _stay_button
	if _first_focus != null:
		call_deferred("_safe_grab_focus", _first_focus)


func _add_centered_button(box: VBoxContainer, text: String, role: String,
		node_name: String) -> Button:
	var holder := HBoxContainer.new()
	holder.alignment = BoxContainer.ALIGNMENT_CENTER
	var button := UiKit.make_button(text, {}, BUTTON_SIZE, role)
	button.name = node_name
	holder.add_child(button)
	box.add_child(holder)
	return button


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
