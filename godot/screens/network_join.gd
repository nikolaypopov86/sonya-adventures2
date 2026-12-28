extends Control
## "Подключиться": discovered LAN lobbies on the left and manual IPv4:port
## entry as an equal path on the right. Discovery refreshes via LanDiscovery
## (3 s TTL); the screen never resolves host names and never blocks the UI.

const UiKit := preload("res://screens/ui_kit.gd")
const PlayerName := preload("res://net/player_name.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const BUTTON_WIDTH := 220.0
const BUTTON_SIZE := Vector2(BUTTON_WIDTH, 56)
const EDIT_NAME_BUTTON_SIZE := Vector2(160, 44)
const GAME_BUTTON_HEIGHT := 56.0
const MAX_GAME_BUTTONS := 6
const LIST_CARD_RECT := Rect2(96.0, 188.0, 760.0, 552.0)
const MANUAL_CARD_RECT := Rect2(880.0, 188.0, 464.0, 472.0)
const STATUS_RECT := Rect2(96.0, 756.0, 1248.0, 56.0)

var app = null
var flow = null

var _status_text := ""
var _status_banner: PanelContainer = null
var _status_label: Label = null
var _games: Array = []
var _game_buttons: Array = []
var _games_box: VBoxContainer = null
var _empty_state: PanelContainer = null
var _ip_field: LineEdit = null
var _port_field: LineEdit = null
var _connect_button: Button = null
var _back_button: Button = null
var _list_label: Label = null
var _name_label: Label = null
var _edit_name_button: Button = null
var _browser_started := false
var _connecting := false


func _ready() -> void:
	_build()
	_refresh_player_name()
	if flow != null:
		if flow.has_signal("discovered_games_changed") and not flow.discovered_games_changed.is_connected(_on_games_changed):
			flow.discovered_games_changed.connect(_on_games_changed)
		if flow.has_signal("join_failed") and not flow.join_failed.is_connected(_on_join_failed):
			flow.join_failed.connect(_on_join_failed)
		flow.start_browser()
		_browser_started = true
		_on_games_changed(flow.get_discovered_games())
	else:
		_on_games_changed([])
	call_deferred("_safe_grab_focus", _connect_button)


func _exit_tree() -> void:
	if flow != null:
		if flow.has_signal("discovered_games_changed") and flow.discovered_games_changed.is_connected(_on_games_changed):
			flow.discovered_games_changed.disconnect(_on_games_changed)
		if flow.has_signal("join_failed") and flow.join_failed.is_connected(_on_join_failed):
			flow.join_failed.disconnect(_on_join_failed)
		if _browser_started:
			flow.stop_browser()


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	var gameplay: Dictionary = app.catalog.load_gameplay() if app != null else {}
	theme = UiKit.make_theme(gameplay)
	UiKit.add_background(self, gameplay)

	_build_header(gameplay)
	_build_list_card(gameplay)
	_build_manual_card(gameplay)

	_back_button = UiKit.make_button("Назад", gameplay, BUTTON_SIZE, "secondary")
	_back_button.name = "BackButton"
	_back_button.position = Vector2(96.0, 836.0)
	_back_button.size = BUTTON_SIZE
	_back_button.pressed.connect(_on_back_pressed)
	add_child(_back_button)

	_status_banner = UiKit.make_banner("", "info", "StatusBanner")
	_status_banner.position = STATUS_RECT.position
	_status_banner.size = STATUS_RECT.size
	_status_banner.visible = false
	add_child(_status_banner)
	_status_label = _status_banner.get_node_or_null("Content/Message") as Label

	_wire_focus()


func _build_header(gameplay: Dictionary) -> void:
	var eyebrow := UiKit.make_text("СЕТЕВАЯ ИГРА", "caption_label", UiKit.SECONDARY)
	eyebrow.position = Vector2(100.0, 38.0)
	eyebrow.size = Vector2(600.0, 24.0)
	add_child(eyebrow)

	var title := UiKit.make_text("Подключиться", "display", UiKit.INK)
	title.name = "Title"
	title.position = Vector2(92.0, 62.0)
	title.size = Vector2(620.0, 76.0)
	add_child(title)

	var subtitle := UiKit.make_text("Найдите друзей в локальной сети или введите адрес вручную",
		"body", UiKit.MUTED)
	subtitle.position = Vector2(100.0, 144.0)
	subtitle.size = Vector2(660.0, 30.0)
	add_child(subtitle)

	var name_panel := UiKit.make_panel(UiKit.panel_style(UiKit.FIELD, UiKit.LINE, 2, 10,
		12.0, true), "PlayerNamePanel")
	name_panel.position = Vector2(760.0, 50.0)
	name_panel.size = Vector2(584.0, 68.0)
	add_child(name_panel)
	var row := HBoxContainer.new()
	row.name = "Content"
	row.add_theme_constant_override("separation", 12)
	name_panel.add_child(row)
	_name_label = UiKit.make_text("", "label", UiKit.INK)
	_name_label.name = "PlayerNameLabel"
	_name_label.clip_text = true
	_name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_name_label.custom_minimum_size = Vector2(0.0, 28.0)
	row.add_child(_name_label)
	_edit_name_button = UiKit.make_button("Изменить", gameplay, EDIT_NAME_BUTTON_SIZE, "secondary")
	_edit_name_button.name = "EditNameButton"
	_edit_name_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_edit_name_button.pressed.connect(_on_edit_name_pressed)
	row.add_child(_edit_name_button)


func _build_list_card(gameplay: Dictionary) -> void:
	var card := UiKit.make_card(28.0, "LobbyListCard")
	card.position = LIST_CARD_RECT.position
	card.size = LIST_CARD_RECT.size
	add_child(card)

	var column := VBoxContainer.new()
	column.name = "Content"
	column.add_theme_constant_override("separation", 0)
	card.add_child(column)

	var header := HBoxContainer.new()
	header.name = "ListHeader"
	header.add_theme_constant_override("separation", 10)
	column.add_child(header)
	var paw := UiKit.make_paw(26)
	paw.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	header.add_child(paw)
	var list_title := UiKit.make_text("Лобби рядом", "h2", UiKit.INK)
	list_title.name = "ListTitle"
	list_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(list_title)
	column.add_child(UiKit.make_space(6.0))

	_list_label = UiKit.make_text("", "body", UiKit.MUTED)
	_list_label.name = "ListLabel"
	_list_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_list_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_label.custom_minimum_size = Vector2(0.0, 28.0)
	column.add_child(_list_label)
	column.add_child(UiKit.make_space(12.0))

	_games_box = VBoxContainer.new()
	_games_box.name = "GamesBox"
	_games_box.add_theme_constant_override("separation", 8)
	_games_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(_games_box)

	_empty_state = _build_empty_state()
	column.add_child(_empty_state)
	column.add_child(UiKit.make_space(6.0))

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(spacer)
	var footer := UiKit.make_text("Хост и число игроков видны до подключения.", "caption", UiKit.MUTED)
	footer.name = "ListFooter"
	footer.custom_minimum_size = Vector2(20.0, 24.0)
	column.add_child(footer)


func _build_empty_state() -> PanelContainer:
	var panel := UiKit.make_panel(UiKit.panel_style(UiKit.FIELD, Color(UiKit.LINE, 0.32),
		2, 10, 20.0), "EmptyState")
	panel.custom_minimum_size = Vector2(0.0, 208.0)
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.visible = false
	var column := VBoxContainer.new()
	column.name = "Content"
	column.add_theme_constant_override("separation", 8)
	column.alignment = BoxContainer.ALIGNMENT_CENTER
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_child(column)
	var paw := UiKit.make_paw(44)
	paw.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	column.add_child(paw)
	var title := UiKit.make_text("Пока никого рядом", "label", UiKit.INK, HORIZONTAL_ALIGNMENT_CENTER)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(title)
	var caption := UiKit.make_text("Введите адрес и порт справа — или подождите немного.",
		"caption", UiKit.MUTED, HORIZONTAL_ALIGNMENT_CENTER)
	caption.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	caption.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(caption)
	return panel


func _build_manual_card(gameplay: Dictionary) -> void:
	var card := UiKit.make_card(28.0, "ManualCard")
	card.position = MANUAL_CARD_RECT.position
	card.size = MANUAL_CARD_RECT.size
	add_child(card)

	var column := VBoxContainer.new()
	column.name = "Content"
	column.add_theme_constant_override("separation", 0)
	card.add_child(column)

	var heading := UiKit.make_text("Ввести адрес", "h2", UiKit.INK)
	heading.custom_minimum_size = Vector2(0.0, 36.0)
	column.add_child(heading)
	column.add_child(UiKit.make_space(6.0))

	var caption := UiKit.make_text("IP-адрес и порт хозяина", "caption", UiKit.MUTED)
	caption.custom_minimum_size = Vector2(0.0, 24.0)
	column.add_child(caption)
	column.add_child(UiKit.make_space(14.0))

	var ip_caption := UiKit.make_text("IP-АДРЕС", "caption_label", UiKit.SECONDARY)
	ip_caption.custom_minimum_size = Vector2(0.0, 22.0)
	column.add_child(ip_caption)
	column.add_child(UiKit.make_space(4.0))
	_ip_field = LineEdit.new()
	_ip_field.name = "IpField"
	_ip_field.placeholder_text = "192.168.1.10"
	_ip_field.text = "192.168.1.10"
	_ip_field.max_length = 15
	_ip_field.custom_minimum_size = Vector2(0.0, 56.0)
	_ip_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ip_field.mouse_default_cursor_shape = Control.CURSOR_IBEAM
	UiKit.make_field_theme_ready(_ip_field, 24)
	column.add_child(_ip_field)
	column.add_child(UiKit.make_space(12.0))

	var port_caption := UiKit.make_text("ПОРТ", "caption_label", UiKit.SECONDARY)
	port_caption.custom_minimum_size = Vector2(0.0, 22.0)
	column.add_child(port_caption)
	column.add_child(UiKit.make_space(4.0))
	_port_field = LineEdit.new()
	_port_field.name = "PortField"
	_port_field.text = "45454"
	_port_field.max_length = 5
	_port_field.custom_minimum_size = Vector2(0.0, 56.0)
	_port_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_port_field.mouse_default_cursor_shape = Control.CURSOR_IBEAM
	UiKit.make_field_theme_ready(_port_field, 24)
	column.add_child(_port_field)
	column.add_child(UiKit.make_space(16.0))

	_connect_button = UiKit.make_button("Подключиться", gameplay, Vector2(408.0, 60.0), "primary")
	_connect_button.name = "ConnectButton"
	_connect_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_connect_button.pressed.connect(_on_connect_pressed)
	column.add_child(_connect_button)
	column.add_child(UiKit.make_space(10.0))

	var hint := UiKit.make_text(
		"Не подключается? Проверьте адрес, одну сеть и firewall (UDP 45454).",
		"caption", UiKit.MUTED
	)
	hint.name = "ManualHint"
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(hint)


func _wire_focus() -> void:
	var chain: Array = []
	if _edit_name_button != null:
		chain.append(_edit_name_button)
	for b in _game_buttons:
		chain.append(b)
	chain.append(_ip_field)
	chain.append(_port_field)
	chain.append(_connect_button)
	chain.append(_back_button)
	var count := chain.size()
	for i in count:
		var node: Control = chain[i]
		var prev_node: Control = chain[(i - 1 + count) % count]
		var next_node: Control = chain[(i + 1) % count]
		node.set_focus_neighbor(SIDE_TOP, node.get_path_to(prev_node))
		node.set_focus_neighbor(SIDE_BOTTOM, node.get_path_to(next_node))


func _on_games_changed(games: Array) -> void:
	_games = games.duplicate(true)
	for b in _game_buttons:
		if is_instance_valid(b):
			b.queue_free()
	_game_buttons.clear()
	var gameplay: Dictionary = app.catalog.load_gameplay() if app != null else {}
	var count := mini(_games.size(), MAX_GAME_BUTTONS)
	for i in count:
		var g = _games[i]
		if typeof(g) != TYPE_DICTIONARY:
			continue
		var timer_text := "таймер" if bool(g.get("timer_enabled", false)) else "без таймера"
		var text := "%s   ·   %d/%d   ·   %s   ·   %s:%d" % [
			str(g.get("host_label", "Хозяин")), int(g.get("players", 1)),
			int(g.get("max_players", 4)), timer_text, str(g.get("address", "")),
			int(g.get("port", 45454)),
		]
		var button := UiKit.make_button(text, gameplay, Vector2(0.0, GAME_BUTTON_HEIGHT), "row",
			HORIZONTAL_ALIGNMENT_LEFT)
		button.name = "GameButton_%d" % i
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.add_theme_font_size_override("font_size", 20)
		button.clip_text = true
		var rec: Dictionary = g.duplicate(true)
		button.pressed.connect(func() -> void: _connect_to_game(rec))
		_games_box.add_child(button)
		_game_buttons.append(button)
	if count == 0:
		_list_label.text = "Пока никого. Обновите список или введите IP вручную"
	else:
		_list_label.text = "Найдено в локальной сети: %d" % count
	if _empty_state != null:
		_empty_state.visible = count == 0
	_wire_focus()


static func is_valid_ipv4(text: String) -> bool:
	var s := text.strip_edges()
	if s == "":
		return false
	var parts := s.split(".", true)
	if parts.size() != 4:
		return false
	for part in parts:
		if part == "" or part.length() > 3:
			return false
		if not part.is_valid_int():
			return false
		var v := int(part)
		if v < 0 or v > 255:
			return false
		if part.length() > 1 and part.begins_with("0"):
			return false
	return true


func _on_connect_pressed() -> void:
	_try_connect()


func _try_connect() -> bool:
	if flow == null:
		return false
	var ip := _ip_field.text.strip_edges()
	var port_text := _port_field.text.strip_edges()
	if not is_valid_ipv4(ip):
		_set_status("Введите корректный IPv4-адрес, например 192.168.1.10", "error")
		return false
	if not port_text.is_valid_int():
		_set_status("Порт должен быть числом от 1 до 65535", "error")
		return false
	var port := int(port_text)
	if port < 1 or port > 65535:
		_set_status("Порт должен быть числом от 1 до 65535", "error")
		return false
	_set_connecting(true)
	_set_status("Подключение к %s:%d…" % [ip, port], "info")
	var preferred := "orange"
	if app != null and app.has_method("palette_id"):
		preferred = str(app.palette_id())
	var res: Dictionary = flow.join_game(ip, port, preferred, _current_player_name())
	if not bool(res.get("ok", true)) and str(res.get("error", "")) == "connect_failed":
		_set_connecting(false)
		_set_status("Не удалось подключиться: проверьте адрес, порт и firewall (UDP 45454)", "error")
		return false
	return true


func _connect_to_game(rec: Dictionary) -> void:
	if flow == null:
		return
	_set_connecting(true)
	_set_status("Подключение к %s:%d…" % [str(rec.get("address", "")), int(rec.get("port", 45454))], "info")
	var preferred := "orange"
	if app != null and app.has_method("palette_id"):
		preferred = str(app.palette_id())
	flow.join_game(
		str(rec.get("address", "")),
		int(rec.get("port", 45454)),
		preferred,
		_current_player_name()
	)


func _set_connecting(connecting: bool) -> void:
	_connecting = connecting
	if _connect_button != null:
		_connect_button.disabled = connecting
	for b in _game_buttons:
		if is_instance_valid(b):
			b.disabled = connecting
	_refresh_player_name()


func _can_edit_name() -> bool:
	return app != null and app.has_method("request_player_name_edit")


func _on_edit_name_pressed() -> void:
	if _connecting or not _can_edit_name():
		return
	app.request_player_name_edit(Callable(self, "_on_player_name_changed"))


func _on_player_name_changed(_name: String) -> void:
	_refresh_player_name()
	call_deferred("_safe_grab_focus", _edit_name_button)


func _refresh_player_name() -> void:
	if _name_label == null:
		return
	var current := _current_player_name()
	_name_label.text = "Ваше имя: %s" % current if current != "" else "Ваше имя: не задано"
	if _edit_name_button != null:
		_edit_name_button.disabled = _connecting or not _can_edit_name()


func _current_player_name() -> String:
	var raw := ""
	if app != null:
		if app.has_method("get_player_name"):
			raw = str(app.get_player_name())
		elif typeof(app.get("preferences")) == TYPE_DICTIONARY:
			raw = str(app.preferences.get("player_name", ""))
	return PlayerName.validated_or(raw, "")


func _on_join_failed(code: String, message: String) -> void:
	_set_connecting(false)
	var text := message
	match code:
		"version_mismatch":
			text = "Несовместимая версия игры"
		"build_mismatch":
			text = "Несовместимая сборка игры"
		"content_mismatch":
			text = "Несовместимый контент игры — обновите игру у обоих участников"
		"lobby_full":
			text = "Лобби заполнено"
		"match_started":
			text = "Матч уже начался"
		"join_timeout":
			text = "Хозяин не отвечает (таймаут 5 с)"
		"connection_refused", "connect_failed":
			text = "Не удалось подключиться: проверьте IP, порт, одну сеть и firewall (UDP 45454)"
	_set_status(text, "error")


func _on_back_pressed() -> void:
	if flow != null:
		flow.stop_browser()
	if app != null:
		app.open_preferences()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_on_back_pressed()


func _set_status(text: String, tone: String = "info") -> void:
	_status_text = text
	if _status_banner != null:
		UiKit.update_banner(_status_banner, text, tone)
		_status_banner.visible = text != ""
	if _status_label != null:
		_status_label.text = text


func get_status_text() -> String:
	return _status_text


func get_status_banner() -> PanelContainer:
	return _status_banner


func get_ip_field() -> LineEdit:
	return _ip_field


func get_port_field() -> LineEdit:
	return _port_field


func get_connect_button() -> Button:
	return _connect_button


func get_back_button() -> Button:
	return _back_button


func get_name_label() -> Label:
	return _name_label


func get_edit_name_button() -> Button:
	return _edit_name_button


func get_game_buttons() -> Array:
	return _game_buttons.duplicate()


func get_list_label_text() -> String:
	return _list_label.text if _list_label != null else ""


func get_empty_state() -> PanelContainer:
	return _empty_state


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree():
		control.grab_focus()
