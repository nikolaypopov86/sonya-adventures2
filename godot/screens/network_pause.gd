extends Control
## Network pause / leave dialog — Stickerbook card on a dark scrim.
## Host: "Пауза" with "Продолжить" and "Завершить игру для всех".
## Guest: shared host pause or "Покинуть игру?" with "Остаться" / "Покинуть игру".

const UiKit := preload("res://screens/ui_kit.gd")

const BUTTON_SIZE := Vector2(325, 64)
const CARD_WIDTH := 780.0

var app = null
var flow = null
var is_host := true
var guest_paused := true
var can_open_settings := true

var _title_label: Label = null
var _hint_label: Label = null
var _resume_button: Button = null
var _abort_button: Button = null
var _leave_button: Button = null
var _stay_button: Button = null
var _settings_button: Button = null
var _title_text := ""
var _first_focus: Button = null


func configure(p_flow, p_is_host: bool, p_guest_paused: bool = true, p_can_open_settings: bool = true) -> void:
	flow = p_flow
	is_host = p_is_host
	guest_paused = p_guest_paused
	can_open_settings = p_can_open_settings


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
	card.name = "PauseCard"
	card.custom_minimum_size = Vector2(CARD_WIDTH, 0.0)
	center.add_child(card)

	var column := VBoxContainer.new()
	column.name = "PauseContent"
	column.add_theme_constant_override("separation", 16)
	card.add_child(column)

	var header := HBoxContainer.new()
	header.name = "PauseHeader"
	header.add_theme_constant_override("separation", 14)
	header.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(header)

	var icon_kind := "pause"
	var icon_fill := UiKit.SUN
	var icon_tint := UiKit.INK
	var hint_text := ""
	if is_host:
		_title_text = "Пауза"
		hint_text = "Соединение продолжает работать на паузе. Можно передохнуть — Соня подождёт."
		icon_kind = "pause"
		icon_fill = UiKit.SUN
	elif guest_paused:
		_title_text = "Игра приостановлена хозяином"
		hint_text = "Хозяин поставил общее приключение на паузу. Можно передохнуть — остальные тоже ждут."
		icon_kind = "timer"
		icon_fill = UiKit.MINT
	else:
		_title_text = "Покинуть игру?"
		hint_text = "Остальные игроки продолжают, если вы выйдете. Соня останется с командой."
		icon_kind = "exit"
		icon_fill = UiKit.CORAL
		icon_tint = UiKit.WHITE
	header.add_child(UiKit.make_icon_tile(icon_kind, icon_fill, icon_tint, 62.0, 20))

	_title_label = UiKit.make_label(_title_text, 36, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	_title_label.name = "Title"
	_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_title_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	header.add_child(_title_label)
	header.add_child(UiKit.make_icon_tile("star", UiKit.VIOLET_LIGHT, UiKit.INK, 40.0, 13))

	_hint_label = UiKit.make_label(hint_text, 21, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT)
	_hint_label.name = "Hint"
	_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(_hint_label)

	var tip_row := HBoxContainer.new()
	tip_row.name = "PauseTipRow"
	tip_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(tip_row)
	if is_host:
		tip_row.add_child(UiKit.make_pill(
			"Игра ждёт твоего возвращения", "paw", UiKit.MINT_PALE, UiKit.INK, 18, 16, 16.0, 9.0, false
		))
	elif guest_paused:
		tip_row.add_child(UiKit.make_pill(
			"Пауза у всех игроков", "users", UiKit.SUN_PALE, UiKit.INK, 18, 16, 16.0, 9.0, false
		))
	else:
		tip_row.add_child(UiKit.make_pill(
			"Выйти можно только по своему желанию", "heart", UiKit.CORAL_PALE, UiKit.INK, 18, 16, 16.0, 9.0, false
		))

	column.add_child(UiKit.make_divider())

	var buttons := HBoxContainer.new()
	buttons.name = "PauseButtons"
	buttons.alignment = BoxContainer.ALIGNMENT_CENTER
	buttons.add_theme_constant_override("separation", 14)
	column.add_child(buttons)
	var danger_buttons: HBoxContainer = buttons
	if can_open_settings:
		# Two rows: primary action + Settings, then the destructive action, so
		# three 325 px buttons still fit the 780 px card without shrinking them.
		danger_buttons = HBoxContainer.new()
		danger_buttons.name = "PauseDangerButtons"
		danger_buttons.alignment = BoxContainer.ALIGNMENT_CENTER
		danger_buttons.add_theme_constant_override("separation", 14)
		column.add_child(danger_buttons)
	if is_host:
		_resume_button = UiKit.make_button("Продолжить", gameplay, BUTTON_SIZE, "primary", "play", 22)
		_resume_button.name = "ResumeButton"
		_resume_button.pressed.connect(func() -> void:
			if app != null:
				app.network_pause_resume())
		buttons.add_child(_resume_button)
		if can_open_settings:
			_add_settings_button(buttons, gameplay)
		_abort_button = UiKit.make_button("Завершить игру для всех", gameplay, BUTTON_SIZE, "danger", "exit", 21)
		_abort_button.name = "AbortButton"
		_abort_button.pressed.connect(func() -> void:
			if app != null:
				app.network_pause_abort())
		danger_buttons.add_child(_abort_button)
		_first_focus = _resume_button
	else:
		_stay_button = UiKit.make_button("Остаться", gameplay, BUTTON_SIZE, "primary", "heart", 22)
		_stay_button.name = "StayButton"
		_stay_button.pressed.connect(func() -> void:
			if app != null:
				app.hide_network_pause())
		buttons.add_child(_stay_button)
		if can_open_settings:
			_add_settings_button(buttons, gameplay)
		_leave_button = UiKit.make_button("Покинуть игру", gameplay, BUTTON_SIZE, "danger", "exit", 22)
		_leave_button.name = "LeaveButton"
		_leave_button.pressed.connect(func() -> void:
			if app != null:
				app.network_pause_leave())
		danger_buttons.add_child(_leave_button)
		_first_focus = _stay_button

	if _first_focus != null:
		call_deferred("_safe_grab_focus", _first_focus)


func _add_settings_button(buttons: HBoxContainer, gameplay: Dictionary) -> void:
	_settings_button = UiKit.make_button("Настройки", gameplay, BUTTON_SIZE, "secondary", "gear", 22)
	_settings_button.name = "SettingsButton"
	_settings_button.pressed.connect(func() -> void:
		if app != null:
			app.open_network_preferences())
	buttons.add_child(_settings_button)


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


func get_settings_button() -> Button:
	return _settings_button


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree():
		control.grab_focus()
