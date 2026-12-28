extends Control
## "Подключиться" (Night Forest): two dark columns — auto-discovered LAN
## lobbies on the left and manual IPv4:port entry on the right. Discovery is
## refreshed by LanDiscovery (3 s TTL). Never resolves host names (IPv4 literal
## only), never blocks the UI.

const UiKit := preload("res://screens/ui_kit.gd")
const PlayerName := preload("res://net/player_name.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const SAFE_MARGIN := 96.0
const TITLE_POS := Vector2(96, 50)
const NAME_POS := Vector2(600, 70)
const NAME_SIZE := Vector2(600, 32)
const EDIT_NAME_BUTTON_SIZE := Vector2(128, 44)
const EDIT_NAME_BUTTON_POS := Vector2(1216, 64)
const LIST_PANEL_POS := Vector2(96, 146)
const LIST_PANEL_SIZE := Vector2(760, 596)
const MANUAL_PANEL_POS := Vector2(888, 146)
const MANUAL_PANEL_SIZE := Vector2(456, 596)
const BUTTON_SIZE := Vector2(240, 56)
const GAME_BUTTON_SIZE := Vector2(712, 56)
const BACK_BUTTON_POS := Vector2(96, 824)
const MAX_GAME_BUTTONS := 6

var app = null
var flow = null

var _status_text := ""
var _games: Array = []
var _game_buttons: Array = []
var _games_box: VBoxContainer = null
var _empty_hint: Label = null
var _status_label: Label = null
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

	var title := UiKit.make_heading("Подключиться", 48, UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT)
	title.name = "Title"
	title.position = TITLE_POS
	title.size = Vector2(460.0, 64.0)
	add_child(title)

	_name_label = UiKit.make_label("", 22, UiKit.SECONDARY, HORIZONTAL_ALIGNMENT_RIGHT, "semibold")
	_name_label.name = "PlayerNameLabel"
	_name_label.position = NAME_POS
	_name_label.size = NAME_SIZE
	_name_label.clip_text = true
	_name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	add_child(_name_label)

	_edit_name_button = UiKit.make_button("Изменить", gameplay, EDIT_NAME_BUTTON_SIZE, "secondary")
	_edit_name_button.name = "EditNameButton"
	_edit_name_button.position = EDIT_NAME_BUTTON_POS
	_edit_name_button.size = EDIT_NAME_BUTTON_SIZE
	_edit_name_button.pressed.connect(_on_edit_name_pressed)
	add_child(_edit_name_button)

	# --- left column: discovered lobbies --------------------------------
	var list_panel := UiKit.make_panel("card", 24.0, 22.0)
	list_panel.name = "LobbyListPanel"
	list_panel.position = LIST_PANEL_POS
	list_panel.size = LIST_PANEL_SIZE
	list_panel.custom_minimum_size = LIST_PANEL_SIZE
	add_child(list_panel)
	var left := VBoxContainer.new()
	left.name = "LobbyListContent"
	left.add_theme_constant_override("separation", 12)
	list_panel.add_child(left)

	_list_label = UiKit.make_label("Найденные игры в локальной сети:", 24, UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT, "bold")
	_list_label.name = "ListLabel"
	_list_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_list_label.custom_minimum_size = Vector2(GAME_BUTTON_SIZE.x, 0.0)
	left.add_child(_list_label)
	left.add_child(UiKit.make_divider())

	_games_box = VBoxContainer.new()
	_games_box.name = "GamesBox"
	_games_box.add_theme_constant_override("separation", 8)
	left.add_child(_games_box)

	_empty_hint = UiKit.make_label(
		"Пока никого. Включите игру у хозяина или введите IP-адрес вручную справа.",
		UiKit.BODY_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT, "regular"
	)
	_empty_hint.name = "EmptyHint"
	_empty_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_hint.custom_minimum_size = Vector2(GAME_BUTTON_SIZE.x, 0.0)
	_empty_hint.visible = false
	left.add_child(_empty_hint)

	# --- right column: manual address -----------------------------------
	var manual_panel := UiKit.make_panel("card", 24.0, 22.0)
	manual_panel.name = "ManualPanel"
	manual_panel.position = MANUAL_PANEL_POS
	manual_panel.size = MANUAL_PANEL_SIZE
	manual_panel.custom_minimum_size = MANUAL_PANEL_SIZE
	add_child(manual_panel)
	var right := VBoxContainer.new()
	right.name = "ManualContent"
	right.add_theme_constant_override("separation", 10)
	manual_panel.add_child(right)

	right.add_child(UiKit.make_label("Ввести адрес", 24, UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT, "bold"))
	right.add_child(UiKit.make_divider())

	right.add_child(UiKit.make_label("IP-адрес", UiKit.CAPTION_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT, "regular"))
	_ip_field = UiKit.make_field("192.168.1.10", 22, 52.0)
	_ip_field.name = "IpField"
	_ip_field.text = "192.168.1.10"
	_ip_field.max_length = 15
	_ip_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.add_child(_ip_field)

	right.add_child(UiKit.make_label("Порт", UiKit.CAPTION_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT, "regular"))
	_port_field = UiKit.make_field("45454", 22, 52.0)
	_port_field.name = "PortField"
	_port_field.text = "45454"
	_port_field.max_length = 5
	_port_field.custom_minimum_size = Vector2(160.0, 52.0)
	_port_field.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	right.add_child(_port_field)

	var connect_gap := Control.new()
	connect_gap.custom_minimum_size = Vector2(0.0, 4.0)
	connect_gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	right.add_child(connect_gap)

	_connect_button = UiKit.make_button("Подключиться", gameplay, BUTTON_SIZE, "primary")
	_connect_button.name = "ConnectButton"
	_connect_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_connect_button.pressed.connect(_on_connect_pressed)
	right.add_child(_connect_button)

	var firewall_hint := UiKit.make_label(
		"Локальная сеть (LAN): 2–4 игрока. Если не удаётся подключиться, проверьте firewall (UDP 45454).",
		UiKit.CAPTION_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT, "regular"
	)
	firewall_hint.name = "FirewallHint"
	firewall_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	firewall_hint.custom_minimum_size = Vector2(400.0, 0.0)
	right.add_child(firewall_hint)

	_back_button = UiKit.make_button("Назад", gameplay, BUTTON_SIZE, "secondary")
	_back_button.name = "BackButton"
	_back_button.position = BACK_BUTTON_POS
	_back_button.size = BUTTON_SIZE
	_back_button.pressed.connect(_on_back_pressed)
	add_child(_back_button)

	_status_label = UiKit.make_label("", 20, UiKit.DANGER, HORIZONTAL_ALIGNMENT_LEFT, "semibold")
	_status_label.name = "StatusLabel"
	_status_label.position = Vector2(96.0, 776.0)
	_status_label.size = Vector2(1248.0, 34.0)
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_status_label)

	_wire_focus()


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
		var text := "%s   ·   %d/%d   ·   %s:%d   ·   %s" % [
			str(g.get("host_label", "Хозяин")), int(g.get("players", 1)),
			int(g.get("max_players", 4)), str(g.get("address", "")),
			int(g.get("port", 45454)), timer_text,
		]
		var button := UiKit.make_button(text, gameplay, GAME_BUTTON_SIZE, "secondary")
		button.name = "GameButton_%d" % i
		button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.add_theme_font_size_override("font_size", UiKit.menu_font_size(gameplay) - 2)
		var rec: Dictionary = g.duplicate(true)
		button.pressed.connect(func() -> void: _connect_to_game(rec))
		_games_box.add_child(button)
		_game_buttons.append(button)
	if count == 0 and _list_label != null:
		_list_label.text = "Найденные игры в локальной сети: пока никого — введите IP вручную справа"
	elif _list_label != null:
		_list_label.text = "Найденные игры в локальной сети (%d):" % count
	if _empty_hint != null:
		_empty_hint.visible = count == 0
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
		_set_status("Введите корректный IPv4-адрес, например 192.168.1.10")
		return false
	if not port_text.is_valid_int():
		_set_status("Порт должен быть числом от 1 до 65535")
		return false
	var port := int(port_text)
	if port < 1 or port > 65535:
		_set_status("Порт должен быть числом от 1 до 65535")
		return false
	_set_connecting(true)
	_set_status("Подключение к %s:%d…" % [ip, port], "info")
	var preferred := "orange"
	if app != null and app.has_method("palette_id"):
		preferred = str(app.palette_id())
	var res: Dictionary = flow.join_game(ip, port, preferred, _current_player_name())
	if not bool(res.get("ok", true)) and str(res.get("error", "")) == "connect_failed":
		_set_connecting(false)
		_set_status("Не удалось подключиться: проверьте адрес, порт и firewall (UDP 45454)")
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
	_set_status(text)


func _on_back_pressed() -> void:
	if flow != null:
		flow.stop_browser()
	if app != null:
		app.open_preferences()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_on_back_pressed()


func _set_status(text: String, tone: String = "error") -> void:
	_status_text = text
	if _status_label != null:
		_status_label.text = text
		_status_label.add_theme_color_override("font_color", UiKit.SECONDARY if tone == "info" else UiKit.DANGER)


func get_status_text() -> String:
	return _status_text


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


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree():
		control.grab_focus()
