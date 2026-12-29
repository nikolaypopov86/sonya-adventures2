extends Control
## Stickerbook save-selection page. It reads entries and asks App to load or
## delete a record; it never touches save files directly.

const UiKit := preload("res://screens/ui_kit.gd")
const SaveCardScript := preload("res://screens/save_card.gd")

signal back_requested

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const CARD_COLUMNS := 3
const CARD_GAP := 20

var app = null

var _gameplay: Dictionary = {}
var _scroll: ScrollContainer = null
var _grid: GridContainer = null
var _empty_state: Control = null
var _cards: Array = []
var _focusables: Array = []
var _back_button: Button = null
var _error_banner: PanelContainer = null
var _error_label: Label = null
var _busy := false

var _delete_dialog: Control = null
var _delete_text: Label = null
var _cancel_delete_button: Button = null
var _confirm_delete_button: Button = null
var _delete_dialog_open := false
var _pending_delete_id := ""
var _delete_trigger: Button = null
var _pending_delete_in_use := false


func _ready() -> void:
	_build()
	refresh()


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	_gameplay = app.catalog.load_gameplay() if app != null else {}
	theme = UiKit.make_theme(_gameplay)
	UiKit.add_background(self, _gameplay, "cards")

	var heading_icon := UiKit.make_icon_tile("folder", UiKit.SUN, UiKit.INK, 64.0, 20)
	heading_icon.position = Vector2(72, 36)
	add_child(heading_icon)
	var title := UiKit.make_label("Сохранения", 64, UiKit.INK, "display", HORIZONTAL_ALIGNMENT_LEFT)
	title.name = "Title"
	title.position = Vector2(154, 28)
	title.size = Vector2(760, 86)
	UiKit.add_outline(title, 9, UiKit.CARD)
	UiKit.add_shadow(title, Vector2(4, 5))
	add_child(title)
	var subtitle := UiKit.make_label(
		"Выбери, с чего продолжить приключение", 21, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT
	)
	subtitle.name = "Subtitle"
	subtitle.position = Vector2(158, 112)
	subtitle.size = Vector2(760, 32)
	UiKit.add_outline(subtitle, 4, UiKit.CARD)
	add_child(subtitle)

	var badge := UiKit.make_badge("Стикербук Сони", "sun", "sparkle", 17)
	badge.position = Vector2(1110, 42)
	badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(badge)

	_back_button = UiKit.make_button("В меню", _gameplay, Vector2(232, 56), "secondary", "back", 21)
	_back_button.name = "BackButton"
	_back_button.position = Vector2(1136, 98)
	_back_button.tooltip_text = "Вернуться в главное меню"
	_back_button.pressed.connect(_on_back_pressed)
	add_child(_back_button)

	_scroll = ScrollContainer.new()
	_scroll.name = "SavesScroll"
	_scroll.position = Vector2(60, 166)
	_scroll.size = Vector2(1320, 712)
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_scroll.follow_focus = true
	add_child(_scroll)

	var center := CenterContainer.new()
	center.name = "GridCenter"
	center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_scroll.add_child(center)

	_grid = GridContainer.new()
	_grid.name = "SavesGrid"
	_grid.columns = CARD_COLUMNS
	_grid.add_theme_constant_override("h_separation", CARD_GAP)
	_grid.add_theme_constant_override("v_separation", CARD_GAP)
	center.add_child(_grid)

	_build_empty_state()
	_build_error_banner()
	_build_delete_dialog()

	var hint_row := CenterContainer.new()
	hint_row.name = "AutosaveHintRow"
	hint_row.position = Vector2(0, 890)
	hint_row.size = Vector2(LOGICAL_WIDTH, 52)
	hint_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(hint_row)
	var hint := UiKit.make_pill(
		"Прогресс сохраняется автоматически на входе в каждый уровень",
		"check", UiKit.CARD, UiKit.INK, 18, 18, 20.0, 8.0, true
	)
	hint.name = "AutosaveHint"
	hint_row.add_child(hint)


func _build_empty_state() -> void:
	_empty_state = Control.new()
	_empty_state.name = "EmptyState"
	_empty_state.position = Vector2(340, 290)
	_empty_state.size = Vector2(760, 320)
	_empty_state.visible = false
	add_child(_empty_state)

	var card := UiKit.make_card(34, UiKit.CARD, UiKit.INK, 5, 36.0, 28.0, Vector2(9.0, 9.0))
	card.name = "EmptyCard"
	_empty_state.add_child(card)
	card.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var column := VBoxContainer.new()
	column.name = "EmptyColumn"
	column.alignment = BoxContainer.ALIGNMENT_CENTER
	column.add_theme_constant_override("separation", 12)
	card.add_child(column)
	var icon_row := CenterContainer.new()
	icon_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	icon_row.add_child(UiKit.make_icon_tile("paw", UiKit.SUN, UiKit.INK, 70.0, 22))
	column.add_child(icon_row)
	var heading := UiKit.make_label("Сохранений пока нет", 36, UiKit.INK, "bold")
	heading.name = "EmptyTitle"
	column.add_child(heading)
	var text := UiKit.make_label(
		"Начни одиночное приключение и укажи имя кошки —\nпрогресс появится здесь автоматически.",
		22, UiKit.INK_SOFT, "regular"
	)
	text.name = "EmptyText"
	text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(text)
	var note := UiKit.make_badge("Солнечный альбом ждёт первую историю", "mint", "sparkle", 16)
	note.name = "EmptyNote"
	note.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	column.add_child(note)


func _build_error_banner() -> void:
	_error_banner = UiKit.make_banner("", "error", "warning")
	_error_banner.name = "SaveError"
	_error_banner.position = Vector2(300, 150)
	_error_banner.size = Vector2(840, 64)
	_error_banner.z_index = 5
	_error_banner.visible = false
	add_child(_error_banner)
	_error_label = _error_banner.find_child("BannerLabel", true, false) as Label


func _build_delete_dialog() -> void:
	_delete_dialog = Control.new()
	_delete_dialog.name = "DeleteDialog"
	_delete_dialog.visible = false
	_delete_dialog.mouse_filter = Control.MOUSE_FILTER_STOP
	_delete_dialog.z_index = 20
	add_child(_delete_dialog)
	_delete_dialog.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var scrim := UiKit.make_scrim()
	scrim.name = "Dimmer"
	scrim.mouse_filter = Control.MOUSE_FILTER_STOP
	_delete_dialog.add_child(scrim)
	scrim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var center := CenterContainer.new()
	center.name = "Center"
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_delete_dialog.add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var panel := UiKit.make_card(32, UiKit.CARD, UiKit.INK, 5, 36.0, 28.0, Vector2(9.0, 9.0))
	panel.name = "DeletePanel"
	panel.custom_minimum_size = Vector2(760, 0.0)
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	center.add_child(panel)
	var column := VBoxContainer.new()
	column.name = "DeleteContent"
	column.add_theme_constant_override("separation", 14)
	panel.add_child(column)
	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 14)
	column.add_child(header)
	header.add_child(UiKit.make_icon_tile("warning", UiKit.CORAL, UiKit.WHITE, 54.0, 18))
	var title := UiKit.make_label("Удалить сохранение?", 36, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title)
	_delete_text = UiKit.make_label("", 21, UiKit.INK, "regular", HORIZONTAL_ALIGNMENT_LEFT)
	_delete_text.name = "DeleteText"
	_delete_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_delete_text.custom_minimum_size = Vector2(0.0, 94.0)
	column.add_child(_delete_text)
	column.add_child(UiKit.make_divider(2.0, UiKit.muted(UiKit.INK, 0.12)))
	var buttons := HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_END
	buttons.add_theme_constant_override("separation", 14)
	column.add_child(buttons)
	_cancel_delete_button = UiKit.make_button("Отмена", _gameplay, Vector2(220, 58), "secondary", "close", 22)
	_cancel_delete_button.name = "CancelDeleteButton"
	_cancel_delete_button.pressed.connect(_on_cancel_delete_pressed)
	buttons.add_child(_cancel_delete_button)
	_confirm_delete_button = UiKit.make_button("Удалить", _gameplay, Vector2(230, 58), "danger", "trash", 22)
	_confirm_delete_button.name = "ConfirmDeleteButton"
	_confirm_delete_button.pressed.connect(_on_confirm_delete_pressed)
	buttons.add_child(_confirm_delete_button)
	_wire_dialog_focus()


func _wire_dialog_focus() -> void:
	_cancel_delete_button.focus_next = _cancel_delete_button.get_path_to(_confirm_delete_button)
	_cancel_delete_button.focus_previous = _cancel_delete_button.get_path_to(_confirm_delete_button)
	_confirm_delete_button.focus_next = _confirm_delete_button.get_path_to(_cancel_delete_button)
	_confirm_delete_button.focus_previous = _confirm_delete_button.get_path_to(_cancel_delete_button)


func refresh() -> void:
	clear_error()
	for card in _cards:
		if is_instance_valid(card):
			if card.get_parent() == _grid:
				_grid.remove_child(card)
			card.queue_free()
	_cards.clear()
	var entries: Array = app.get_save_entries() if app != null and app.has_method("get_save_entries") else []
	for entry in entries:
		var card = SaveCardScript.new()
		card.configure(entry, _gameplay)
		card.load_requested.connect(_on_card_load_requested)
		card.delete_requested.connect(_on_card_delete_requested)
		_grid.add_child(card)
		_cards.append(card)
	_grid.visible = not _cards.is_empty()
	_scroll.visible = not _cards.is_empty()
	_empty_state.visible = _cards.is_empty()
	_wire_focus()
	call_deferred("_focus_initial")


func _wire_focus() -> void:
	_focusables.clear()
	if _back_button != null:
		_focusables.append(_back_button)
	for card in _cards:
		if not is_instance_valid(card):
			continue
		if card.loadable:
			_focusables.append(card)
		if card.get_delete_button() != null:
			_focusables.append(card.get_delete_button())
	var count := _focusables.size()
	if count == 0:
		return
	for i in count:
		var control: Control = _focusables[i]
		var previous: Control = _focusables[(i - 1 + count) % count]
		var next: Control = _focusables[(i + 1) % count]
		control.focus_next = control.get_path_to(next)
		control.focus_previous = control.get_path_to(previous)


func _focus_initial() -> void:
	if _delete_dialog_open or _busy:
		return
	for control in _focusables:
		if is_instance_valid(control) and control != _back_button \
				and control.focus_mode != Control.FOCUS_NONE and control.is_visible_in_tree():
			control.grab_focus()
			return
	if _back_button != null and is_instance_valid(_back_button):
		_back_button.grab_focus()


func _on_back_pressed() -> void:
	if _busy or _delete_dialog_open:
		return
	back_requested.emit()


func _on_card_load_requested(save_id: String) -> void:
	if _busy or _delete_dialog_open or app == null:
		return
	clear_error()
	_set_busy(true)
	var started := bool(app.load_solo_save(save_id))
	if not started:
		_set_busy(false)
		show_error(str(app.get_last_save_error()))


func _on_card_delete_requested(save_id: String) -> void:
	if _busy or _delete_dialog_open:
		return
	var card = _find_card(save_id)
	if card == null:
		return
	_pending_delete_id = save_id
	_delete_trigger = card.get_delete_button()
	_pending_delete_in_use = bool(card.entry.get("in_use", false))
	var record = card.record
	var text := "Удалить сохранение «%s» (уровень %d)? Файл будет удалён без возможности восстановления." \
		% [record.cat_name, record.level]
	if _pending_delete_in_use:
		text += "\nТекущая приостановленная партия тоже будет закрыта."
	_delete_text.text = text
	_delete_dialog.visible = true
	_delete_dialog_open = true
	_set_busy(true)
	call_deferred("_focus_cancel_delete")


func _focus_cancel_delete() -> void:
	if _delete_dialog_open and _cancel_delete_button != null:
		_cancel_delete_button.grab_focus()


func _on_cancel_delete_pressed() -> void:
	if not _delete_dialog_open:
		return
	_close_delete_dialog(true)


func _on_confirm_delete_pressed() -> void:
	if not _delete_dialog_open or app == null:
		return
	var save_id := _pending_delete_id
	var result: Dictionary = app.delete_save(save_id)
	_close_delete_dialog(false)
	if not bool(result.get("ok", false)):
		show_error("Не удалось удалить сохранение: " + str(result.get("error", "")))
		return
	refresh()


func _close_delete_dialog(restore_focus: bool) -> void:
	if not _delete_dialog_open:
		return
	_delete_dialog_open = false
	_delete_dialog.visible = false
	_pending_delete_id = ""
	_pending_delete_in_use = false
	_set_busy(false)
	var trigger := _delete_trigger
	_delete_trigger = null
	if restore_focus and trigger != null and is_instance_valid(trigger) \
			and trigger.is_inside_tree() and trigger.is_visible_in_tree():
		trigger.grab_focus()


func _find_card(save_id: String):
	for card in _cards:
		if is_instance_valid(card) and card.save_id == save_id:
			return card
	return null


func _set_busy(value: bool) -> void:
	_busy = value
	if _back_button != null:
		_back_button.disabled = value
	for card in _cards:
		if not is_instance_valid(card):
			continue
		card.disabled = value or not card.loadable
		card.focus_mode = Control.FOCUS_ALL if (not value and card.loadable) else Control.FOCUS_NONE
		var delete_button: Button = card.get_delete_button()
		if delete_button != null:
			delete_button.disabled = value


func set_busy(value: bool) -> void:
	_set_busy(value)


func show_error(text: String) -> void:
	if _error_banner == null:
		return
	_error_label.text = text
	_error_banner.visible = text != ""


func clear_error() -> void:
	if _error_banner != null:
		_error_banner.visible = false
	if _error_label != null:
		_error_label.text = ""


func _input(event: InputEvent) -> void:
	if not event.is_action_pressed("ui_cancel"):
		return
	if _delete_dialog_open:
		get_viewport().set_input_as_handled()
		_close_delete_dialog(true)
	elif not _busy:
		get_viewport().set_input_as_handled()
		back_requested.emit()


func get_cards() -> Array:
	return _cards.duplicate()


func get_back_button() -> Button:
	return _back_button


func is_empty_state_visible() -> bool:
	return _empty_state != null and _empty_state.visible


func get_empty_state() -> Control:
	return _empty_state


func is_delete_dialog_open() -> bool:
	return _delete_dialog_open


func get_delete_dialog() -> Control:
	return _delete_dialog


func get_delete_text() -> String:
	return _delete_text.text if _delete_text != null else ""


func get_error_text() -> String:
	return _error_label.text if _error_label != null and _error_banner.visible else ""


func is_busy() -> bool:
	return _busy
