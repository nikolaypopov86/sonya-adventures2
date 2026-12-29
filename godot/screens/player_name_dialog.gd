extends Control
## Modal "Имя персонажа" dialog owned by App — Stickerbook edition.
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
const BUTTON_SIZE := Vector2(250, 60)
const FIELD_HEIGHT := 60.0
const FIELD_INPUT_CAP := 64

const DEFAULT_TEXTS := {
	"title": "Имя персонажа",
	"badge": "Соня спрашивает",
	"prompt": "Под каким именем вас увидят другие игроки?",
	"privacy": "Имя увидят только игроки вашей локальной сети.",
	"confirm": "Продолжить",
}

var _gameplay: Dictionary = {}
var _built := false
var _dialog_open := false
var _previous_focus: Control = null
var _texts: Dictionary = DEFAULT_TEXTS.duplicate()

var _panel: PanelContainer = null
var _title_label: Label = null
var _prompt_label: Label = null
var _field: LineEdit = null
var _hint_label: Label = null
var _error_banner: PanelContainer = null
var _error_label: Label = null
var _privacy_label: Label = null
var _continue_button: Button = null
var _cancel_button: Button = null
var _side_badge: PanelContainer = null
var _side_badge_label: Label = null


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	set_process_input(false)
	visible = false


## Builds the dialog once and shows it with the last valid name as prefill.
## The field is intentionally not truncated to 16 characters: a longer input
## must produce an error so the player can see and fix it.
func open_dialog(initial_name: String, gameplay: Dictionary, texts: Dictionary = {}) -> void:
	if _dialog_open:
		return
	_gameplay = gameplay
	_texts = DEFAULT_TEXTS.duplicate()
	for key in texts.keys():
		_texts[key] = texts[key]
	if not _built:
		_build()
	else:
		theme = UiKit.make_theme(_gameplay)
	_apply_texts()
	_previous_focus = null
	var focus_owner: Control = get_viewport().gui_get_focus_owner()
	if focus_owner != null and not is_ancestor_of(focus_owner):
		_previous_focus = focus_owner
	_field.text = initial_name
	_error_label.text = ""
	_error_banner.visible = false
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

	var backdrop := UiKit.make_scrim()
	backdrop.name = "Dimmer"
	add_child(backdrop)
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var center := CenterContainer.new()
	center.name = "Center"
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_panel = UiKit.make_card(32, UiKit.CARD, UiKit.INK, 5, 38.0, 28.0, Vector2(9.0, 9.0))
	_panel.name = "PlayerNamePanel"
	_panel.custom_minimum_size = Vector2(PANEL_MIN_WIDTH, 0.0)
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	center.add_child(_panel)

	var content := VBoxContainer.new()
	content.name = "Content"
	content.add_theme_constant_override("separation", 12)
	_panel.add_child(content)

	# Header: large paw tile, the required title and a friendly side badge.
	var header := HBoxContainer.new()
	header.name = "Header"
	header.add_theme_constant_override("separation", 14)
	header.alignment = BoxContainer.ALIGNMENT_BEGIN
	content.add_child(header)
	header.add_child(UiKit.make_icon_tile("paw", UiKit.SUN, UiKit.INK, 56.0, 18))
	_title_label = UiKit.make_label(str(_texts["title"]), 38, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	_title_label.name = "DialogTitle"
	_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	header.add_child(_title_label)
	_side_badge = UiKit.make_badge(str(_texts["badge"]), "mint", "sparkle", 16)
	_side_badge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	header.add_child(_side_badge)
	_side_badge_label = _side_badge.find_child("BadgeLabel", true, false) as Label

	_prompt_label = UiKit.make_label(
		str(_texts["prompt"]), 22, UiKit.INK, "regular", HORIZONTAL_ALIGNMENT_LEFT
	)
	_prompt_label.name = "PromptLabel"
	_prompt_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_prompt_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.add_child(_prompt_label)

	_field = LineEdit.new()
	_field.name = "NameField"
	_field.placeholder_text = "Например, Соня"
	_field.max_length = FIELD_INPUT_CAP
	_field.custom_minimum_size = Vector2(0.0, FIELD_HEIGHT)
	_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_field.focus_mode = Control.FOCUS_ALL
	_field.add_theme_font_size_override("font_size", 25)
	_field.add_theme_color_override("font_color", UiKit.INK)
	_field.add_theme_color_override("font_placeholder_color", Color(UiKit.INK_SOFT.r, UiKit.INK_SOFT.g, UiKit.INK_SOFT.b, 0.62))
	_field.add_theme_color_override("caret_color", UiKit.CORAL)
	UiKit.add_focus_ring(_field)
	content.add_child(_field)

	var hint_row := HBoxContainer.new()
	hint_row.name = "HintRow"
	hint_row.add_theme_constant_override("separation", 8)
	hint_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	content.add_child(hint_row)
	var hint_icon := UiKit.make_glyph("info", UiKit.INK_SOFT, 20.0)
	hint_icon.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	hint_row.add_child(hint_icon)
	_hint_label = UiKit.make_label(
		"1–16 символов: кириллица, латиница, цифры, пробел, дефис или апостроф",
		18, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT
	)
	_hint_label.name = "NameHint"
	_hint_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hint_row.add_child(_hint_label)

	# Reserved error slot prevents the buttons from jumping when validation fails.
	var error_slot := VBoxContainer.new()
	error_slot.name = "ErrorSlot"
	error_slot.custom_minimum_size = Vector2(0.0, 44.0)
	error_slot.alignment = BoxContainer.ALIGNMENT_BEGIN
	content.add_child(error_slot)
	_error_banner = UiKit.make_banner("", "error", "warning")
	_error_banner.name = "ErrorBanner"
	_error_banner.visible = false
	error_slot.add_child(_error_banner)
	_error_label = _error_banner.find_child("BannerLabel", true, false) as Label
	_error_label.name = "ErrorLabel"
	_error_label.add_theme_font_size_override("font_size", 19)

	var privacy_row := HBoxContainer.new()
	privacy_row.name = "PrivacyRow"
	privacy_row.add_theme_constant_override("separation", 8)
	privacy_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	content.add_child(privacy_row)
	privacy_row.add_child(UiKit.make_glyph("lock", UiKit.INK_SOFT, 20.0))
	_privacy_label = UiKit.make_label(
		str(_texts["privacy"]), 17, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT
	)
	_privacy_label.name = "PrivacyLabel"
	_privacy_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_privacy_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_privacy_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	privacy_row.add_child(_privacy_label)

	var button_divider := UiKit.make_divider(2.0, UiKit.muted(UiKit.INK, 0.10))
	content.add_child(button_divider)

	var buttons := HBoxContainer.new()
	buttons.name = "Buttons"
	buttons.alignment = BoxContainer.ALIGNMENT_END
	buttons.add_theme_constant_override("separation", 14)
	content.add_child(buttons)
	var key_hint := UiKit.make_label("Enter — подтвердить  •  Esc — отмена", 16, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT)
	key_hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	key_hint.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	buttons.add_child(key_hint)
	_cancel_button = UiKit.make_button("Отмена", _gameplay, BUTTON_SIZE, "secondary", "close", 22)
	_cancel_button.name = "CancelButton"
	buttons.add_child(_cancel_button)
	_continue_button = UiKit.make_button(str(_texts["confirm"]), _gameplay, BUTTON_SIZE, "primary", "check", 22)
	_continue_button.name = "ContinueButton"
	buttons.add_child(_continue_button)

	_continue_button.pressed.connect(_on_continue_pressed)
	_cancel_button.pressed.connect(_on_cancel_pressed)
	_field.text_changed.connect(_on_field_text_changed)
	_field.text_submitted.connect(_on_field_text_submitted)
	_wire_focus()


func _apply_texts() -> void:
	if _title_label != null:
		_title_label.text = str(_texts["title"])
	if _prompt_label != null:
		_prompt_label.text = str(_texts["prompt"])
	if _privacy_label != null:
		_privacy_label.text = str(_texts["privacy"])
	if _continue_button != null:
		_continue_button.text = str(_texts["confirm"])
	if _side_badge != null:
		var badge_text := str(_texts["badge"])
		_side_badge.visible = badge_text != ""
		if _side_badge_label != null:
			_side_badge_label.text = badge_text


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
	if _error_banner != null:
		_error_banner.visible = false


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
		_error_banner.visible = true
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
