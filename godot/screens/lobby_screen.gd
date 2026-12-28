extends Control
## Shared LAN lobby screen for the host and the guest. The host is the single
## source of roster/colours/readiness; this screen only renders lobby_state and
## forwards actions to NetworkFlow (no game rules here).

const UiKit := preload("res://screens/ui_kit.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const BUTTON_SIZE := Vector2(320, 60)
const COLOR_BUTTON_SIZE := Vector2(190, 44)
const TITLE_Y := 120.0
const PLAYERS_TOP := 210.0

var app = null
var flow = null
var role := "host"

var _state: Dictionary = {}
var _title_label: Label = null
var _address_label: Label = null
var _status_label: Label = null
var _players_box: VBoxContainer = null
var _player_labels: Dictionary = {}   # player_id -> Label
var _player_rows: Dictionary = {}     # player_id -> Control
var _host_controls: Control = null
var _guest_controls: Control = null
var _start_button: Button = null
var _close_button: Button = null
var _timer_toggle: CheckButton = null
var _ready_button: Button = null
var _leave_button: Button = null
var _color_box: GridContainer = null
var _color_buttons: Dictionary = {}   # palette id -> Button
var _palette_titles: Dictionary = {}
var _palette_order: Array = []
var _focus_order: Array = []
var _hint_label: Label = null


func _ready() -> void:
	role = flow.get_mode() if flow != null else role
	_build()
	if flow != null:
		if not flow.lobby_changed.is_connected(_on_lobby_changed):
			flow.lobby_changed.connect(_on_lobby_changed)
		if not flow.status_message.is_connected(_on_status_message):
			flow.status_message.connect(_on_status_message)
		apply_state(flow.get_lobby_state())
	if not _focus_order.is_empty():
		call_deferred("_safe_grab_focus", _focus_order[0])


func _exit_tree() -> void:
	if flow != null:
		if flow.lobby_changed.is_connected(_on_lobby_changed):
			flow.lobby_changed.disconnect(_on_lobby_changed)
		if flow.status_message.is_connected(_on_status_message):
			flow.status_message.disconnect(_on_status_message)


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	var gameplay: Dictionary = app.catalog.load_gameplay() if app != null else {}
	theme = UiKit.make_theme(gameplay)
	UiKit.add_background(self, gameplay)
	_load_palettes(gameplay)

	_title_label = UiKit.make_label("Лобби", UiKit.TITLE_FONT_SIZE)
	_title_label.position = Vector2(0, TITLE_Y - 40.0)
	_title_label.size = Vector2(LOGICAL_WIDTH, 80.0)
	add_child(_title_label)

	_address_label = UiKit.make_label("", UiKit.menu_font_size(gameplay))
	_address_label.name = "AddressLabel"
	_address_label.position = Vector2(0, TITLE_Y + 40.0)
	_address_label.size = Vector2(LOGICAL_WIDTH, 40.0)
	_address_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_address_label)

	# Roster panel (left).
	var roster_panel := PanelContainer.new()
	roster_panel.name = "RosterPanel"
	roster_panel.position = Vector2(80.0, PLAYERS_TOP)
	roster_panel.custom_minimum_size = Vector2(700.0, 420.0)
	roster_panel.size = Vector2(700.0, 420.0)
	add_child(roster_panel)
	_players_box = VBoxContainer.new()
	_players_box.name = "PlayersBox"
	_players_box.add_theme_constant_override("separation", 10)
	roster_panel.add_child(_players_box)
	var hint := UiKit.make_label("Игроки (до 4): цвета уникальны, у хозяина метка «хозяин»", UiKit.menu_font_size(gameplay))
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_players_box.add_child(hint)

	_status_label = UiKit.make_label("", UiKit.menu_font_size(gameplay) + 4)
	_status_label.name = "StatusLabel"
	_status_label.position = Vector2(80.0, 650.0)
	_status_label.size = Vector2(1280.0, 40.0)
	add_child(_status_label)

	_hint_label = UiKit.make_label("", UiKit.menu_font_size(gameplay))
	_hint_label.name = "HintLabel"
	_hint_label.position = Vector2(80.0, 692.0)
	_hint_label.size = Vector2(1280.0, 34.0)
	add_child(_hint_label)

	_build_color_picker(gameplay)
	_build_host_controls(gameplay)
	_build_guest_controls(gameplay)
	_wire_focus()
	_apply_controls_visibility()


func _load_palettes(gameplay: Dictionary) -> void:
	var pl = gameplay.get("player", {})
	var palettes = pl.get("palettes", []) if typeof(pl) == TYPE_DICTIONARY else []
	if typeof(palettes) == TYPE_ARRAY:
		for entry in palettes:
			if typeof(entry) != TYPE_DICTIONARY:
				continue
			var id := str(entry.get("id", ""))
			if id == "":
				continue
			_palette_order.append(id)
			_palette_titles[id] = str(entry.get("title", id))


func _build_color_picker(gameplay: Dictionary) -> void:
	var label := UiKit.make_label("Ваш цвет", UiKit.menu_font_size(gameplay) + 2)
	label.position = Vector2(820.0, PLAYERS_TOP)
	label.size = Vector2(520.0, 34.0)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	add_child(label)
	_color_box = GridContainer.new()
	_color_box.name = "ColorBox"
	_color_box.columns = 2
	_color_box.add_theme_constant_override("h_separation", 12)
	_color_box.add_theme_constant_override("v_separation", 8)
	_color_box.position = Vector2(820.0, PLAYERS_TOP + 40.0)
	add_child(_color_box)
	for id in _palette_order:
		var button := UiKit.make_button(str(_palette_titles.get(id, id)), gameplay, COLOR_BUTTON_SIZE)
		button.name = "LobbyColor_%s" % id
		button.add_theme_font_size_override("font_size", UiKit.menu_font_size(gameplay) - 2)
		button.pressed.connect(func() -> void: _on_color_pressed(id))
		_color_box.add_child(button)
		_color_buttons[id] = button


func _build_host_controls(gameplay: Dictionary) -> void:
	var box := VBoxContainer.new()
	box.name = "HostControls"
	box.position = Vector2(820.0, PLAYERS_TOP + 320.0)
	box.add_theme_constant_override("separation", 12)
	add_child(box)
	_host_controls = box
	var timer_row := HBoxContainer.new()
	timer_row.add_theme_constant_override("separation", 10)
	var timer_label := UiKit.make_label("Игра с таймером", UiKit.menu_font_size(gameplay))
	timer_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	timer_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_timer_toggle = CheckButton.new()
	_timer_toggle.name = "LobbyTimerToggle"
	_timer_toggle.focus_mode = Control.FOCUS_ALL
	_timer_toggle.toggled.connect(func(pressed: bool) -> void:
		if flow != null:
			flow.host_set_timer(pressed))
	timer_row.add_child(timer_label)
	timer_row.add_child(_timer_toggle)
	box.add_child(timer_row)
	_start_button = UiKit.make_button("Начать игру", gameplay, BUTTON_SIZE)
	_start_button.name = "StartButton"
	_start_button.pressed.connect(_on_start_pressed)
	box.add_child(_start_button)
	_close_button = UiKit.make_button("Закрыть лобби", gameplay, BUTTON_SIZE)
	_close_button.name = "CloseLobbyButton"
	_close_button.pressed.connect(_on_close_pressed)
	box.add_child(_close_button)


func _build_guest_controls(gameplay: Dictionary) -> void:
	var box := VBoxContainer.new()
	box.name = "GuestControls"
	box.position = Vector2(820.0, PLAYERS_TOP + 320.0)
	box.add_theme_constant_override("separation", 12)
	add_child(box)
	_guest_controls = box
	_ready_button = UiKit.make_button("Готов", gameplay, BUTTON_SIZE)
	_ready_button.name = "ReadyButton"
	_ready_button.pressed.connect(_on_ready_pressed)
	box.add_child(_ready_button)
	_leave_button = UiKit.make_button("Выйти", gameplay, BUTTON_SIZE)
	_leave_button.name = "LeaveButton"
	_leave_button.pressed.connect(_on_leave_pressed)
	box.add_child(_leave_button)


func _apply_controls_visibility() -> void:
	if _host_controls != null:
		_host_controls.visible = role == "host"
	if _guest_controls != null:
		_guest_controls.visible = role == "guest"


func _wire_focus() -> void:
	_focus_order = []
	for id in _palette_order:
		if _color_buttons.has(id):
			_focus_order.append(_color_buttons[id])
	if role == "host":
		if _timer_toggle != null:
			_focus_order.append(_timer_toggle)
		if _start_button != null:
			_focus_order.append(_start_button)
		if _close_button != null:
			_focus_order.append(_close_button)
	else:
		if _ready_button != null:
			_focus_order.append(_ready_button)
		if _leave_button != null:
			_focus_order.append(_leave_button)
	var count := _focus_order.size()
	for i in count:
		var node: Control = _focus_order[i]
		var prev_node: Control = _focus_order[(i - 1 + count) % count]
		var next_node: Control = _focus_order[(i + 1) % count]
		node.set_focus_neighbor(SIDE_TOP, node.get_path_to(prev_node))
		node.set_focus_neighbor(SIDE_BOTTOM, node.get_path_to(next_node))


func _on_lobby_changed(state: Dictionary) -> void:
	apply_state(state)


func _on_status_message(text: String) -> void:
	if _status_label != null:
		_status_label.text = text


func apply_state(state: Dictionary) -> void:
	if typeof(state) != TYPE_DICTIONARY:
		return
	_state = state.duplicate(true)
	if _players_box == null:
		return
	var players = state.get("players", [])
	if typeof(players) != TYPE_ARRAY:
		players = []
	var local_id := 0
	if flow != null and flow.get_session() != null:
		local_id = flow.get_session().get_local_player_id()
	var seen := {}
	for p in players:
		if typeof(p) != TYPE_DICTIONARY:
			continue
		var pid := int(p.get("player_id", 0))
		seen[pid] = true
		if not _player_labels.has(pid):
			var label := UiKit.make_label("", UiKit.menu_font_size(gameplay() ))
			label.name = "PlayerRow_%d" % pid
			label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
			_players_box.add_child(label)
			_player_labels[pid] = label
		var marker := "▶ " if pid == local_id else "  "
		var who := str(p.get("label", ""))
		if pid == local_id:
			who += " (вы)"
		var color_id := str(p.get("color", ""))
		var color_title := str(_palette_titles.get(color_id, color_id))
		var ready_text := "хозяин" if bool(p.get("host", false)) else ("готов" if bool(p.get("ready", false)) else "не готов")
		(_player_labels[pid] as Label).text = "%s%s — %s — %s" % [marker, who, color_title, ready_text]
	for pid in _player_labels.keys():
		if not seen.has(pid):
			(_player_labels[pid] as Label).queue_free()
			_player_labels.erase(pid)
	# Colour buttons: taken palettes are disabled and labelled "занят"; own
	# palette stays selectable.
	var taken := {}
	for p in players:
		if typeof(p) == TYPE_DICTIONARY:
			taken[str(p.get("color", ""))] = int(p.get("player_id", 0))
	for id in _polygon_keys(_color_buttons):
		var button: Button = _color_buttons[id]
		var owner_pid := int(taken.get(id, 0))
		var owned_by_other := owner_pid != 0 and owner_pid != local_id
		var title := str(_palette_titles.get(id, id))
		button.text = title + (" (занят)" if owned_by_other else "")
		button.disabled = owned_by_other
	# Options and buttons.
	var options = state.get("options", {})
	if typeof(options) == TYPE_DICTIONARY and _timer_toggle != null:
		_timer_toggle.set_pressed_no_signal(bool(options.get("timer_enabled", false)))
	if role == "host":
		var connected: int = players.size()
		var all_ready: bool = connected >= 2
		for p in players:
			if typeof(p) == TYPE_DICTIONARY and not bool(p.get("host", false)) and not bool(p.get("ready", false)):
				all_ready = false
		if _start_button != null:
			_start_button.disabled = not all_ready
		var hint := ""
		if connected < 2:
			hint = "Нужно минимум 2 игрока"
		elif not all_ready:
			hint = "Ждём готовности гостей"
		if _hint_label != null:
			_hint_label.text = hint
		if _address_label != null:
			var addr := "Порт %d" % int(flow._port) if flow != null else ""
			if flow != null:
				var addrs = flow.get_local_addresses()
				if not addrs.is_empty():
					addr = "Подключение по IP: %s:%d" % [str(addrs[0]), int(flow._port)]
				var warning: String = flow.get_discovery_warning()
				if warning != "":
					addr += "   ⚠ " + warning
			_address_label.text = addr
	else:
		var me := {}
		for p in players:
			if typeof(p) == TYPE_DICTIONARY and int(p.get("player_id", 0)) == local_id:
				me = p
		if _ready_button != null:
			_ready_button.text = "Не готов" if bool(me.get("ready", false)) else "Готов"
		if _address_label != null:
			_address_label.text = "Лобби хозяина: %s" % str(state.get("host_label", "Хозяин"))


func _polygon_keys(d: Dictionary) -> Array:
	var keys: Array = d.keys()
	keys.sort()
	return keys


func gameplay() -> Dictionary:
	if app != null and app.has_method("get_gameplay"):
		return app.get_gameplay()
	return {}


func _on_color_pressed(id: String) -> void:
	if flow == null:
		return
	if role == "host":
		var res: Dictionary = flow.host_request_color(id)
		if not bool(res.get("ok", false)) and str(res.get("code", "")) == "color_taken":
			_set_status("Цвет уже занят")
	else:
		flow.guest_request_color(id)


func _on_start_pressed() -> void:
	if flow == null:
		return
	var res: Dictionary = flow.host_start_match()
	if not bool(res.get("ok", false)):
		match str(res.get("error", "")):
			"not_enough_players":
				_set_status("Нужно минимум 2 игрока")
			"not_ready":
				_set_status("Не все гости готовы")
			_:
				_set_status("Не удалось начать игру")


func _on_close_pressed() -> void:
	if flow != null:
		flow.host_close_lobby()


func _on_ready_pressed() -> void:
	if flow == null:
		return
	var me := {}
	var local_id := 0
	if flow.get_session() != null:
		local_id = flow.get_session().get_local_player_id()
	for p in _state.get("players", []):
		if typeof(p) == TYPE_DICTIONARY and int(p.get("player_id", 0)) == local_id:
			me = p
	flow.guest_set_ready(not bool(me.get("ready", false)))


func _on_leave_pressed() -> void:
	if flow != null:
		flow.guest_leave()


func _set_status(text: String) -> void:
	if _status_label != null:
		_status_label.text = text


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		# Host must not silently leave the lobby; the guest has an explicit
		# "Выйти" button (a stray Escape on the lobby does not leave the match).
		get_viewport().set_input_as_handled()


func get_title_text() -> String:
	return _title_label.text if _title_label != null else ""


func get_status_text() -> String:
	return _status_label.text if _status_label != null else ""


func get_address_text() -> String:
	return _address_label.text if _address_label != null else ""


func get_start_button() -> Button:
	return _start_button


func get_close_button() -> Button:
	return _close_button


func get_ready_button() -> Button:
	return _ready_button


func get_leave_button() -> Button:
	return _leave_button


func get_timer_toggle() -> CheckButton:
	return _timer_toggle


func get_color_button(id: String) -> Button:
	return _color_buttons.get(id, null)


func get_color_ids() -> Array:
	return _palette_order.duplicate()


func get_hint_label_text() -> String:
	return _hint_label.text if _hint_label != null else ""


func get_player_row_text(player_id: int) -> String:
	if not _player_labels.has(player_id):
		return ""
	return (_player_labels[player_id] as Label).text


func get_player_count() -> int:
	return _player_labels.size()


func get_state() -> Dictionary:
	return _state.duplicate(true)


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree() and not control.is_queued_for_deletion():
		control.grab_focus()
