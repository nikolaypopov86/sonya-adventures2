extends Control
## Modal "Имя персонажа" dialog owned by App.
##
## The dialog only validates and returns a normalized name. It does not know
## about screens, sockets, lobbies or the sidecar; App decides what to do after
## submitted/cancelled. While open it consumes ui_accept/ui_cancel and traps
## keyboard focus, so the screen underneath cannot react to Escape or Enter.

const PlayerName := preload("res://net/player_name.gd")
const UiKit := preload("res://screens/ui_kit.gd")

signal submitted(name: String)
signal cancelled()

const PANEL_MIN_WIDTH := 820.0
const BUTTON_SIZE := Vector2(260, 56)
const FIELD_HEIGHT := 56.0
const FIELD_INPUT_CAP := 64

var _gameplay: Dictionary = {}
var _built := false
var _dialog_open := false
var _previous_focus: Control = null

var _panel: PanelContainer = null
var _title_label: Label = null
var _prompt_label: Label = null
var _field: LineEdit = null
var _hint_label: Label = null
var _error_bar: PanelContainer = null
var _error_label: Label = null
var _privacy_label: Label = null
var _continue_button: Button = null
var _cancel_button: Button = null


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	set_process_input(false)
	visible = false


## Builds the dialog once and shows it with the last valid name as prefill.
## The field is intentionally not truncated to 16 characters: a longer input
## must produce an error so the player can see and fix it.
func open_dialog(initial_name: String, gameplay: Dictionary) -> void:
	if _dialog_open:
		return
	_gameplay = gameplay
	if not _built:
		_build()
	else:
		theme = UiKit.make_theme(_gameplay)
	_previous_focus = null
	var focus_owner: Control = get_viewport().gui_get_focus_owner()
	if focus_owner != null and not is_ancestor_of(focus_owner):
		_previous_focus = focus_owner
	_field.text = initial_name
	_error_label.text = ""
	_error_bar.visible = false
	visible = true
	_dialog_open = true
	set_process_input(true)
	call_deferred("_focus_field")


## Closes without emitting a signal. Idempotent: App calls it after a signal
## has already closed the dialog.
func close_dialog(restore_focus: bool = true) -> void:
	if not _dialog_open:
		return
	_dialog_open = false
	set_process_input(false)
	visible = false
	if restore_focus and _previous_focus != null and is_instance_valid(_previous_focus) \
			and _previous_focus.is_inside_tree() and _previous_focus.is_visible_in_tree() \
			and _previous_focus.focus_mode != Control.FOCUS_NONE:
		_previous_focus.grab_focus()
	_previous_focus = null


func _build() -> void:
	_built = true
	theme = UiKit.make_theme(_gameplay)

	var backdrop := UiKit.make_modal("Dimmer")
	add_child(backdrop)
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var center := CenterContainer.new()
	center.name = "Center"
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_panel = PanelContainer.new()
	_panel.name = "PlayerNamePanel"
	_panel.custom_minimum_size = Vector2(PANEL_MIN_WIDTH, 0.0)
	var panel_style := UiKit.card_style(36.0)
	panel_style.content_margin_left = 40.0
	panel_style.content_margin_right = 40.0
	_panel.add_theme_stylebox_override("panel", panel_style)
	center.add_child(_panel)

	var content := VBoxContainer.new()
	content.name = "Content"
	content.add_theme_constant_override("separation", 0)
	_panel.add_child(content)

	var eyebrow := UiKit.make_text("ЗНАКОМСТВО", "caption_label", UiKit.SECONDARY)
	eyebrow.name = "DialogEyebrow"
	eyebrow.custom_minimum_size = Vector2(0.0, 24.0)
	content.add_child(eyebrow)
	content.add_child(UiKit.make_space(4.0))

	_title_label = UiKit.make_text("Имя персонажа", "display", UiKit.INK)
	_title_label.name = "DialogTitle"
	_title_label.add_theme_font_size_override("font_size", 48)
	_title_label.custom_minimum_size = Vector2(0.0, 60.0)
	content.add_child(_title_label)
	content.add_child(UiKit.make_space(8.0))

	_prompt_label = UiKit.make_text("Под каким именем вас увидят другие игроки?", "body", UiKit.INK)
	_prompt_label.name = "PromptLabel"
	_prompt_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_prompt_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.add_child(_prompt_label)
	content.add_child(UiKit.make_space(18.0))

	_field = LineEdit.new()
	_field.name = "NameField"
	_field.placeholder_text = "Например, Соня"
	_field.max_length = FIELD_INPUT_CAP
	_field.custom_minimum_size = Vector2(0.0, FIELD_HEIGHT)
	_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_field.focus_mode = Control.FOCUS_ALL
	_field.mouse_default_cursor_shape = Control.CURSOR_IBEAM
	UiKit.make_field_theme_ready(_field, 24)
	content.add_child(_field)
	content.add_child(UiKit.make_space(8.0))

	_hint_label = UiKit.make_text(
		"1–16 символов: кириллица, латиница, цифры, пробел, дефис или апостроф",
		"caption", UiKit.MUTED
	)
	_hint_label.name = "NameHint"
	_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.add_child(_hint_label)
	content.add_child(UiKit.make_space(10.0))

	_error_bar = UiKit.make_banner("", "error", "ErrorBanner")
	content.add_child(_error_bar)
	_error_label = _error_bar.get_node("Content/Message") as Label
	_error_label.name = "ErrorLabel"
	_error_bar.visible = false

	content.add_child(UiKit.make_space(12.0))
	_privacy_label = UiKit.make_text("Имя увидят только игроки вашей локальной сети.",
		"caption", UiKit.MUTED)
	_privacy_label.name = "PrivacyLabel"
	_privacy_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_privacy_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.add_child(_privacy_label)
	content.add_child(UiKit.make_space(24.0))

	var buttons := HBoxContainer.new()
	buttons.name = "Buttons"
	buttons.alignment = BoxContainer.ALIGNMENT_END
	buttons.add_theme_constant_override("separation", 12)
	content.add_child(buttons)

	_continue_button = UiKit.make_button("Продолжить", _gameplay, BUTTON_SIZE, "primary")
	_continue_button.name = "ContinueButton"
	buttons.add_child(_continue_button)
	_cancel_button = UiKit.make_button("Отмена", _gameplay, BUTTON_SIZE, "secondary")
	_cancel_button.name = "CancelButton"
	buttons.add_child(_cancel_button)

	_continue_button.pressed.connect(_on_continue_pressed)
	_cancel_button.pressed.connect(_on_cancel_pressed)
	_field.text_changed.connect(_on_field_text_changed)
	_field.text_submitted.connect(_on_field_text_submitted)
	_wire_focus()


func _wire_focus() -> void:
	var chain: Array = [_field, _continue_button, _cancel_button]
	var count := chain.size()
	for i in count:
		var node: Control = chain[i]
		var prev_node: Control = chain[(i - 1 + count) % count]
		var next_node: Control = chain[(i + 1) % count]
		node.focus_next = node.get_path_to(next_node)
		node.focus_previous = node.get_path_to(prev_node)
		node.set_focus_neighbor(SIDE_TOP, node.get_path_to(prev_node))
		node.set_focus_neighbor(SIDE_BOTTOM, node.get_path_to(next_node))
	# Do not override left/right on the LineEdit: those keys move its caret.
	_continue_button.set_focus_neighbor(SIDE_LEFT, _continue_button.get_path_to(_cancel_button))
	_continue_button.set_focus_neighbor(SIDE_RIGHT, _continue_button.get_path_to(_cancel_button))
	_cancel_button.set_focus_neighbor(SIDE_LEFT, _cancel_button.get_path_to(_continue_button))
	_cancel_button.set_focus_neighbor(SIDE_RIGHT, _cancel_button.get_path_to(_continue_button))


func _focus_field() -> void:
	if not _dialog_open or _field == null or not is_instance_valid(_field):
		return
	_field.grab_focus()
	if _field.text != "":
		_field.select_all()


func _input(event: InputEvent) -> void:
	if not _dialog_open:
		return
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_on_cancel_pressed()
		return
	if event.is_action_pressed("ui_accept"):
		var focus_owner: Control = get_viewport().gui_get_focus_owner()
		if focus_owner == _cancel_button:
			return  # let the focused Cancel button handle its own activation
		# Built-in ui_accept includes Space. While the player is typing, only a
		# keyboard Enter/Keypad Enter may submit here; gamepad ui_accept events
		# are not InputEventKey and still reach _submit below. Every printable
		# key, including Space, belongs to the LineEdit.
		if focus_owner == _field and event is InputEventKey \
				and not _is_enter_key(event as InputEventKey):
			return
		get_viewport().set_input_as_handled()
		_submit()


func _is_enter_key(event: InputEventKey) -> bool:
	return event.keycode == KEY_ENTER or event.keycode == KEY_KP_ENTER \
		or event.physical_keycode == KEY_ENTER or event.physical_keycode == KEY_KP_ENTER


func _on_field_text_changed(_text: String) -> void:
	if _error_label != null:
		_error_label.text = ""
	if _error_bar != null:
		_error_bar.visible = false


func _on_field_text_submitted(_text: String) -> void:
	_submit()


func _on_continue_pressed() -> void:
	_submit()


func _on_cancel_pressed() -> void:
	if not _dialog_open:
		return
	close_dialog()
	cancelled.emit()


func _submit() -> void:
	if not _dialog_open:
		return
	var result: Dictionary = PlayerName.validate(_field.text)
	if not bool(result.get("ok", false)):
		_error_label.text = str(result.get("message", ""))
		_error_bar.visible = true
		_field.grab_focus()
		return
	var accepted := str(result.get("name", ""))
	close_dialog()
	submitted.emit(accepted)


func is_dialog_open() -> bool:
	return _dialog_open


func get_name_field() -> LineEdit:
	return _field


func get_continue_button() -> Button:
	return _continue_button


func get_cancel_button() -> Button:
	return _cancel_button


func get_error_text() -> String:
	return _error_label.text if _error_label != null else ""


func get_title_text() -> String:
	return _title_label.text if _title_label != null else ""


func get_prompt_text() -> String:
	return _prompt_label.text if _prompt_label != null else ""


func get_hint_text() -> String:
	return _hint_label.text if _hint_label != null else ""


func get_privacy_text() -> String:
	return _privacy_label.text if _privacy_label != null else ""


func get_panel_rect() -> Rect2:
	return _panel.get_global_rect() if _panel != null else Rect2()
