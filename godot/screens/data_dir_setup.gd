extends Control
## First-run / recovery wizard: pick ONE data folder that holds saves/ and
## settings.json. Shown before the main menu only when bootstrap.json is
## absent/invalid (first run) or points to a missing/unavailable folder
## (recovery) and no SONYA_SAVE_DIR/SONYA_SETTINGS_PATH dev override is set.
## Styled like the rest of the Stickerbook UI.

const UiKit := preload("res://screens/ui_kit.gd")
const DataDirStoreScript := preload("res://app/data_dir_store.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const MIN_DATA_FREE_BYTES := 64 * 1024 * 1024

var app = null

var _mode := "wizard"                 # wizard | recovery
var _initial_error := ""
var _default_dir := ""
var _resolution: Dictionary = {}
var _gameplay: Dictionary = {}
var _status: Dictionary = {}
var _default_has_data := false
var _busy := false

var _title_label: Label = null
var _subtitle_label: Label = null
var _recovery_label: Label = null
var _path_field: LineEdit = null
var _browse_button: Button = null
var _continue_button: Button = null
var _exit_button: Button = null
var _status_label: Label = null
var _existing_label: Label = null
var _space_label: Label = null
var _warning_label: Label = null
var _error_label: Label = null
var _folder_dialog: FileDialog = null


## Configured by App before the screen enters the tree.
func configure(mode: String, default_path: String, error_text: String, resolution: Dictionary = {}) -> void:
	_mode = mode if mode != "" else "wizard"
	_initial_error = error_text
	_resolution = resolution
	_default_dir = default_path if default_path != "" else DataDirStoreScript.default_data_dir()


func get_mode() -> String:
	return _mode


func get_status() -> Dictionary:
	return _status.duplicate(true)


func get_path_field() -> LineEdit:
	return _path_field


func get_path_value() -> String:
	return _path_field.text if _path_field != null else ""


func get_browse_button() -> Button:
	return _browse_button


func get_continue_button() -> Button:
	return _continue_button


func get_exit_button() -> Button:
	return _exit_button


func get_error_text() -> String:
	return _error_label.text if _error_label != null else ""


func get_warning_text() -> String:
	return _warning_label.text if _warning_label != null else ""


func get_status_text() -> String:
	return _status_label.text if _status_label != null else ""


func get_existing_text() -> String:
	return _existing_label.text if _existing_label != null else ""


func get_space_text() -> String:
	return _space_label.text if _space_label != null else ""


func get_recovery_text() -> String:
	return _recovery_label.text if _recovery_label != null else ""


func get_folder_dialog() -> FileDialog:
	return _folder_dialog


## Sets the path programmatically (tests / dialog), re-validates.
func set_path_value(text: String) -> void:
	if _path_field == null:
		return
	_path_field.text = text
	_refresh_status()


## Opens the native folder picker when available; in headless mode the path
## field stays editable and the dialog is never required.
func open_folder_dialog() -> void:
	if _folder_dialog == null:
		return
	if DisplayServer.get_name() == "headless":
		if _path_field != null:
			_safe_grab_focus(_path_field)
		return
	_folder_dialog.current_dir = get_path_value()
	_folder_dialog.popup_centered(Vector2i(900, 620))


func _ready() -> void:
	_default_has_data = bool(DataDirStoreScript.inspect_data_dir(_default_dir).get("has_data", false))
	_build()


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	_gameplay = app.catalog.load_gameplay() if app != null and app.catalog != null else {}
	theme = UiKit.make_theme(_gameplay)
	UiKit.add_background(self, _gameplay, "cards")

	var badge_row := CenterContainer.new()
	badge_row.name = "AlbumBadgeRow"
	badge_row.position = Vector2(0, 26)
	badge_row.size = Vector2(LOGICAL_WIDTH, 42)
	badge_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(badge_row)
	badge_row.add_child(UiKit.make_badge("Стикербук Сони", "sun", "sparkle", 19))

	var recovering := _mode == "recovery"
	_title_label = UiKit.make_label(
		"Папка данных недоступна" if recovering else "Где хранить сохранения и настройки?",
		52, UiKit.INK, "display", HORIZONTAL_ALIGNMENT_CENTER
	)
	_title_label.name = "Title"
	_title_label.position = Vector2(120, 76)
	_title_label.size = Vector2(1200, 80)
	UiKit.add_outline(_title_label, 9, UiKit.CARD)
	UiKit.add_shadow(_title_label, Vector2(4, 5))
	add_child(_title_label)

	_subtitle_label = UiKit.make_label(
		"Выбери одну папку — в ней будут лежать все сохранения и настройки игры.",
		22, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_CENTER
	)
	_subtitle_label.name = "Subtitle"
	_subtitle_label.position = Vector2(220, 160)
	_subtitle_label.size = Vector2(1000, 36)
	UiKit.add_outline(_subtitle_label, 4, UiKit.CARD)
	add_child(_subtitle_label)

	var card := UiKit.make_card(30, UiKit.CARD, UiKit.INK, 5, 30.0, 26.0, Vector2(8.0, 8.0))
	card.name = "DataDirCard"
	card.position = Vector2(170, 214)
	card.size = Vector2(1100, 640)
	add_child(card)

	var column := VBoxContainer.new()
	column.name = "DataDirColumn"
	column.add_theme_constant_override("separation", 12)
	card.add_child(column)

	var header := HBoxContainer.new()
	header.name = "Header"
	header.add_theme_constant_override("separation", 12)
	column.add_child(header)
	header.add_child(UiKit.make_icon_tile("folder", UiKit.SUN, UiKit.INK, 56.0, 16))
	var header_text := UiKit.make_label("Папка данных", 26, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	header_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header_text.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	header.add_child(header_text)
	header.add_child(UiKit.make_badge("saves + settings.json", "mint", "check", 16))
	column.add_child(UiKit.make_divider())

	_recovery_label = UiKit.make_label("", 18, UiKit.DANGER, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	_recovery_label.name = "RecoveryMessage"
	_recovery_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_recovery_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_recovery_label.visible = false
	column.add_child(_recovery_label)
	if _initial_error != "":
		var recovery_text := _initial_error
		if recovering:
			recovery_text += "\nДанные по старому пути не удалены — выбери другую папку или ту же, если хочешь начать в ней заново."
		_recovery_label.text = recovery_text
		_recovery_label.visible = true

	var path_caption := UiKit.make_label("Куда сохранять игру", 20, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	path_caption.name = "PathCaption"
	column.add_child(path_caption)

	var path_row := HBoxContainer.new()
	path_row.name = "PathRow"
	path_row.add_theme_constant_override("separation", 12)
	column.add_child(path_row)
	_path_field = LineEdit.new()
	_path_field.name = "DataDirField"
	_path_field.text = _default_dir
	_path_field.placeholder_text = "/абсолютный/путь/к/папке"
	_path_field.custom_minimum_size = Vector2(0, 58)
	_path_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_path_field.add_theme_font_size_override("font_size", 20)
	_path_field.add_theme_color_override("font_color", UiKit.INK)
	_path_field.add_theme_color_override("caret_color", UiKit.INK)
	_path_field.focus_mode = Control.FOCUS_ALL
	UiKit.add_focus_ring(_path_field)
	path_row.add_child(_path_field)
	_browse_button = UiKit.make_button("Обзор…", _gameplay, Vector2(190, 58), "secondary", "folder", 21)
	_browse_button.name = "BrowseButton"
	path_row.add_child(_browse_button)

	_status_label = UiKit.make_label("", 19, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	_status_label.name = "StatusLabel"
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(_status_label)

	_existing_label = UiKit.make_label("", 18, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT)
	_existing_label.name = "ExistingDataLabel"
	_existing_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_existing_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(_existing_label)

	_space_label = UiKit.make_label("", 18, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT)
	_space_label.name = "SpaceLabel"
	_space_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_space_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(_space_label)

	_warning_label = UiKit.make_label("", 18, UiKit.CORAL, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	_warning_label.name = "WarningLabel"
	_warning_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_warning_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(_warning_label)

	_error_label = UiKit.make_label("", 18, UiKit.DANGER, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	_error_label.name = "ErrorLabel"
	_error_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_error_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(_error_label)

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(spacer)

	var note := UiKit.make_pill(
		"Папку можно поменять позже в «Настройках» — данные перенесутся", "info",
		UiKit.VIOLET_PALE, UiKit.INK, 17, 14, 14.0, 8.0, false
	)
	note.name = "NotePill"
	note.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	column.add_child(note)

	var button_row := HBoxContainer.new()
	button_row.name = "ButtonsRow"
	button_row.add_theme_constant_override("separation", 14)
	button_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(button_row)
	_continue_button = UiKit.make_button("Продолжить", _gameplay, Vector2(300, 64), "primary", "play", 24)
	_continue_button.name = "ContinueButton"
	button_row.add_child(_continue_button)
	var button_spacer := Control.new()
	button_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	button_row.add_child(button_spacer)
	_exit_button = UiKit.make_button("Выход", _gameplay, Vector2(200, 64), "quiet", "exit", 22)
	_exit_button.name = "ExitButton"
	button_row.add_child(_exit_button)

	# Folder picker (native when available; hidden in headless).
	_folder_dialog = FileDialog.new()
	_folder_dialog.name = "FolderDialog"
	_folder_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
	_folder_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_folder_dialog.title = "Выберите папку данных"
	_folder_dialog.ok_button_text = "Выбрать"
	_folder_dialog.cancel_button_text = "Отмена"
	_folder_dialog.use_native_dialog = DisplayServer.get_name() != "headless"
	_folder_dialog.dir_selected.connect(_on_folder_selected)
	_folder_dialog.file_selected.connect(_on_folder_selected)
	add_child(_folder_dialog)

	# Connect after initial values are in place so building never fires callbacks.
	_path_field.text_changed.connect(func(_text: String) -> void: _refresh_status())
	_path_field.text_submitted.connect(func(_text: String) -> void: _refresh_status())
	_browse_button.pressed.connect(open_folder_dialog)
	_continue_button.pressed.connect(_on_continue_pressed)
	_exit_button.pressed.connect(_on_exit_pressed)
	_wire_focus()
	_refresh_status()
	_safe_grab_focus(_continue_button if not _continue_button.disabled else _path_field)


func _wire_focus() -> void:
	var chain: Array = [_path_field, _browse_button, _continue_button, _exit_button]
	var count := chain.size()
	for i in count:
		var node: Control = chain[i]
		node.set_focus_neighbor(SIDE_TOP, node.get_path_to(chain[(i - 1 + count) % count]))
		node.set_focus_neighbor(SIDE_BOTTOM, node.get_path_to(chain[(i + 1) % count]))
	_path_field.set_focus_neighbor(SIDE_LEFT, _path_field.get_path_to(_path_field))


func _on_folder_selected(path: String) -> void:
	if path != "":
		set_path_value(path)
	_refresh_status()


func _on_exit_pressed() -> void:
	if app != null:
		app.quit_game()


func _on_continue_pressed() -> void:
	if _busy or _continue_button == null or _continue_button.disabled:
		return
	if app == null:
		return
	_busy = true
	_set_buttons_enabled(false)
	_error_label.text = ""
	var result: Dictionary = app.submit_data_dir(get_path_value().strip_edges())
	if bool(result.get("ok", false)):
		# App replaces this screen with the main menu.
		return
	_busy = false
	_set_buttons_enabled(true)
	_error_label.text = str(result.get("error", "Не удалось использовать эту папку данных."))
	_refresh_status(true)


func _set_buttons_enabled(enabled: bool) -> void:
	if _browse_button != null:
		_browse_button.disabled = not enabled
	if _exit_button != null:
		_exit_button.disabled = not enabled
	if _continue_button != null:
		_continue_button.disabled = (not enabled) or not _status_allows_continue()


func _status_allows_continue() -> bool:
	if _status.is_empty():
		return false
	if not bool(_status.get("ok", false)):
		return false
	if bool(_status.get("writable_checked", false)) and not bool(_status.get("writable", false)):
		return false
	if not bool(_status.get("free_ok", true)):
		return false
	return true


func _format_bytes(bytes: int) -> String:
	return DataDirStoreScript._format_bytes(bytes)


## Re-runs validation and refreshes all inline messages and the button state.
func _refresh_status(keep_error: bool = false) -> void:
	if _path_field == null:
		return
	var path := _path_field.text.strip_edges()
	_status = DataDirStoreScript.inspect_data_dir(path)
	var ok := bool(_status.get("ok", false))
	var abs_path := str(_status.get("abs_path", ""))
	_existing_label.text = ""
	_warning_label.text = ""
	_space_label.text = ""
	if not keep_error:
		_error_label.text = ""
	if not ok:
		_status_label.text = "Укажи абсолютный путь к папке данных."
		_error_label.text = str(_status.get("error", ""))
		_continue_button.disabled = true
		return

	var exists := bool(_status.get("exists", false))
	var has_data := bool(_status.get("has_data", false))
	var saves_count := int(_status.get("saves_count", 0))
	if has_data:
		var parts: Array = []
		if bool(_status.get("has_saves", false)):
			parts.append("сохранений найдено: %d" % saves_count)
		if bool(_status.get("has_settings", false)):
			parts.append("settings.json есть")
		_existing_label.text = "В папке уже есть данные (%s) — они будут использованы без перезаписи." % ", ".join(PackedStringArray(parts))
		_status_label.text = "Используем существующую папку:"
	else:
		_existing_label.text = "Папка пустая — сохранения и настройки будут храниться здесь."
		_status_label.text = ("Папка уже существует:" if exists else "Папка будет создана:") + " " + abs_path

	# Old data in the default user:// folder is never moved or deleted silently.
	if not has_data and _default_dir != "" and _default_dir != abs_path and _default_has_data:
		_warning_label.text = "В прежней папке «%s» остались сохранения/настройки — они останутся на месте." % _default_dir

	if int(_status.get("free_bytes", -1)) > 0:
		_space_label.text = "Свободно в выбранной папке: %s • нужно не меньше %s." % [
			_format_bytes(int(_status["free_bytes"])), _format_bytes(int(_status.get("required_bytes", MIN_DATA_FREE_BYTES)))
		]
		if int(_status["free_bytes"]) < 2 * int(_status.get("required_bytes", MIN_DATA_FREE_BYTES)) and bool(_status.get("free_ok", true)):
			_warning_label.text = "Свободного места немного — сохранениям может не хватить."
	else:
		_space_label.text = "Свободное место определить не удалось — продолжайте осторожно."
		if _warning_label.text == "":
			_warning_label.text = "Не удалось определить свободное место в выбранной папке."

	if bool(_status.get("writable_checked", false)) and not bool(_status.get("writable", false)):
		_error_label.text = "Нет прав на запись в «%s» — выбери другую папку." % abs_path
	if not bool(_status.get("free_ok", true)):
		_error_label.text = "Недостаточно свободного места в «%s»: нужно %s, доступно %s." % [
			abs_path, _format_bytes(int(_status.get("required_bytes", 0))), _format_bytes(int(_status.get("free_bytes", 0)))
		]
	_continue_button.disabled = _busy or not _status_allows_continue()


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree():
		control.grab_focus()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		if _folder_dialog != null and _folder_dialog.visible:
			_folder_dialog.hide()
			return
		_on_exit_pressed()
