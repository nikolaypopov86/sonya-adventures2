extends Control
## Shared LAN lobby screen for the host and the guest (Night Forest).
## Two dark panels: roster with occupied/empty slots and the "Ваша кошка"
## controls. The host is the single source of roster/colours/readiness; this
## screen only renders lobby_state and forwards actions to NetworkFlow.

const UiKit := preload("res://screens/ui_kit.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const SAFE_MARGIN := 96.0
const BUTTON_SIZE := Vector2(320, 56)
const COLOR_BUTTON_SIZE := Vector2(220, 44)
const TITLE_POS := Vector2(96, 50)
const ADDRESS_POS := Vector2(640, 58)
const ADDRESS_SIZE := Vector2(704, 56)
const ROSTER_POS := Vector2(96, 146)
const ROSTER_SIZE := Vector2(672, 596)
const SIDE_POS := Vector2(800, 146)
const SIDE_SIZE := Vector2(544, 596)
const STATUS_POS := Vector2(96, 770)
const MAX_PLAYERS := 4

var app = null
var flow = null
var role := "host"

var _state: Dictionary = {}
var _title_label: Label = null
var _address_label: Label = null
var _status_label: Label = null
var _players_box: VBoxContainer = null
var _slots_box: VBoxContainer = null
var _count_label: Label = null
var _player_labels: Dictionary = {}   # player_id -> Label
var _player_rows: Dictionary = {}     # player_id -> Control
var _player_swatches: Dictionary = {} # player_id -> ColorRect
var _player_color_labels: Dictionary = {} # player_id -> Label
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
var _palette_colors: Dictionary = {}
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

	_title_label = UiKit.make_heading("Лобби", 48, UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT)
	_title_label.name = "Title"
	_title_label.position = TITLE_POS
	_title_label.size = Vector2(520.0, 64.0)
	add_child(_title_label)

	_address_label = UiKit.make_label("", 22, UiKit.SECONDARY, HORIZONTAL_ALIGNMENT_RIGHT, "semibold")
	_address_label.name = "AddressLabel"
	_address_label.position = ADDRESS_POS
	_address_label.size = ADDRESS_SIZE
	_address_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_address_label)

	# --- roster panel (left) --------------------------------------------
	var roster_panel := UiKit.make_panel("card", 24.0, 22.0)
	roster_panel.name = "RosterPanel"
	roster_panel.position = ROSTER_POS
	roster_panel.size = ROSTER_SIZE
	roster_panel.custom_minimum_size = ROSTER_SIZE
	add_child(roster_panel)
	var roster := VBoxContainer.new()
	roster.name = "RosterContent"
	roster.add_theme_constant_override("separation", 12)
	roster_panel.add_child(roster)

	var heading_row := HBoxContainer.new()
	heading_row.name = "RosterHeadingRow"
	heading_row.add_theme_constant_override("separation", 12)
	roster.add_child(heading_row)
	var roster_heading := UiKit.make_label("Игроки", UiKit.H2_FONT_SIZE, UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT, "bold")
	roster_heading.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	heading_row.add_child(roster_heading)
	_count_label = UiKit.make_label("0/%d" % MAX_PLAYERS, UiKit.H2_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_RIGHT, "semibold")
	_count_label.name = "PlayerCount"
	heading_row.add_child(_count_label)

	var hint := UiKit.make_label(
		"Цвета уникальны, у хозяина метка «хозяин»",
		UiKit.CAPTION_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT, "regular"
	)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	roster.add_child(hint)
	roster.add_child(UiKit.make_divider())

	_players_box = VBoxContainer.new()
	_players_box.name = "PlayersBox"
	_players_box.add_theme_constant_override("separation", 8)
	roster.add_child(_players_box)

	_slots_box = VBoxContainer.new()
	_slots_box.name = "EmptySlots"
	_slots_box.add_theme_constant_override("separation", 8)
	roster.add_child(_slots_box)

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	roster.add_child(spacer)

	var footnote := UiKit.make_label(
		"Подключайтесь по адресу вверху — до 4 игроков в одной сети",
		UiKit.CAPTION_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT, "regular"
	)
	footnote.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	roster.add_child(footnote)

	# --- cat & controls panel (right) -----------------------------------
	var side_panel := UiKit.make_panel("card", 24.0, 22.0)
	side_panel.name = "SidePanel"
	side_panel.position = SIDE_POS
	side_panel.size = SIDE_SIZE
	side_panel.custom_minimum_size = SIDE_SIZE
	add_child(side_panel)
	var side := VBoxContainer.new()
	side.name = "SideContent"
	side.add_theme_constant_override("separation", 12)
	side_panel.add_child(side)

	side.add_child(UiKit.make_label("Ваша кошка", UiKit.H2_FONT_SIZE, UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT, "bold"))
	var color_caption := UiKit.make_label(
		"Цвет вашей кошки", UiKit.CAPTION_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT, "regular"
	)
	side.add_child(color_caption)

	_color_box = GridContainer.new()
	_color_box.name = "ColorBox"
	_color_box.columns = 2
	_color_box.add_theme_constant_override("h_separation", 12)
	_color_box.add_theme_constant_override("v_separation", 8)
	side.add_child(_color_box)
	for id in _palette_order:
		var button := UiKit.make_button(str(_palette_titles.get(id, id)), gameplay, COLOR_BUTTON_SIZE, "secondary")
		button.name = "LobbyColor_%s" % id
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.add_theme_font_size_override("font_size", UiKit.menu_font_size(gameplay) - 2)
		button.pressed.connect(func() -> void: _on_color_pressed(id))
		_color_box.add_child(button)
		_color_buttons[id] = button

	side.add_child(UiKit.make_divider())

	_build_host_controls(gameplay, side)
	_build_guest_controls(gameplay, side)

	_status_label = UiKit.make_label("", 20, UiKit.DANGER, HORIZONTAL_ALIGNMENT_LEFT, "semibold")
	_status_label.name = "StatusLabel"
	_status_label.position = STATUS_POS
	_status_label.size = Vector2(LOGICAL_WIDTH - SAFE_MARGIN * 2.0, 32.0)
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_status_label)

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
			var colors = entry.get("colors", {})
			if typeof(colors) == TYPE_DICTIONARY:
				var rgb = colors.get("main", null)
				if typeof(rgb) == TYPE_ARRAY and rgb.size() >= 3:
					_palette_colors[id] = Color(
						float(rgb[0]) / 255.0, float(rgb[1]) / 255.0, float(rgb[2]) / 255.0, 1.0)


func _build_host_controls(gameplay: Dictionary, parent: VBoxContainer) -> void:
	var box := VBoxContainer.new()
	box.name = "HostControls"
	box.add_theme_constant_override("separation", 10)
	box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	parent.add_child(box)
	_host_controls = box

	var timer_row := HBoxContainer.new()
	timer_row.name = "TimerRow"
	timer_row.add_theme_constant_override("separation", 10)
	var timer_label := UiKit.make_label("Игра с таймером", UiKit.menu_font_size(gameplay), UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT, "regular")
	timer_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_timer_toggle = CheckButton.new()
	_timer_toggle.name = "LobbyTimerToggle"
	_timer_toggle.focus_mode = Control.FOCUS_ALL
	_timer_toggle.custom_minimum_size = Vector2(56, 36)
	_timer_toggle.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_timer_toggle.toggled.connect(func(pressed: bool) -> void:
		if flow != null:
			flow.host_set_timer(pressed))
	timer_row.add_child(timer_label)
	timer_row.add_child(_timer_toggle)
	box.add_child(timer_row)

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(spacer)

	_hint_label = UiKit.make_label("", 20, UiKit.PRIMARY, HORIZONTAL_ALIGNMENT_LEFT, "regular")
	_hint_label.name = "HintLabel"
	_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint_label.custom_minimum_size = Vector2(0.0, 26.0)
	box.add_child(_hint_label)

	_start_button = UiKit.make_button("Начать игру", gameplay, BUTTON_SIZE, "primary")
	_start_button.name = "StartButton"
	_start_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_start_button.pressed.connect(_on_start_pressed)
	box.add_child(_start_button)
	_close_button = UiKit.make_button("Закрыть лобби", gameplay, BUTTON_SIZE, "danger")
	_close_button.name = "CloseLobbyButton"
	_close_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_close_button.pressed.connect(_on_close_pressed)
	box.add_child(_close_button)


func _build_guest_controls(gameplay: Dictionary, parent: VBoxContainer) -> void:
	var box := VBoxContainer.new()
	box.name = "GuestControls"
	box.add_theme_constant_override("separation", 12)
	box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	parent.add_child(box)
	_guest_controls = box

	var guest_spacer := Control.new()
	guest_spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	guest_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(guest_spacer)

	var guest_hint := UiKit.make_label(
		"Нажмите «Готов», когда кошка будет выбрана",
		UiKit.CAPTION_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT, "regular"
	)
	guest_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(guest_hint)

	_ready_button = UiKit.make_button("Готов", gameplay, BUTTON_SIZE, "primary")
	_ready_button.name = "ReadyButton"
	_ready_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ready_button.pressed.connect(_on_ready_pressed)
	box.add_child(_ready_button)
	_leave_button = UiKit.make_button("Выйти", gameplay, BUTTON_SIZE, "danger")
	_leave_button.name = "LeaveButton"
	_leave_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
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


func _swatch_color(color_id: String) -> Color:
	return _palette_colors.get(color_id, UiKit.PRIMARY)


func _make_player_row(pid: int) -> Dictionary:
	var row := PanelContainer.new()
	row.name = "PlayerRow_%d" % pid
	row.custom_minimum_size = Vector2(0.0, 52.0)
	row.add_theme_stylebox_override("panel", UiKit.make_card_style(12.0, 8.0, UiKit.SURFACE_RAISED, UiKit.LINE))
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var content := HBoxContainer.new()
	content.name = "RowContent"
	content.add_theme_constant_override("separation", 10)
	content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(content)

	var swatch := ColorRect.new()
	swatch.name = "Swatch"
	swatch.custom_minimum_size = Vector2(16, 16)
	swatch.size = Vector2(16, 16)
	swatch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	swatch.mouse_filter = Control.MOUSE_FILTER_IGNORE
	content.add_child(swatch)

	var label := UiKit.make_label("", UiKit.menu_font_size(gameplay()), UiKit.TEXT, HORIZONTAL_ALIGNMENT_LEFT, "semibold")
	label.name = "PlayerRowLabel_%d" % pid
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	label.clip_text = true
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	content.add_child(label)

	var color_label := UiKit.make_label("", UiKit.CAPTION_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_RIGHT, "regular")
	color_label.name = "ColorLabel_%d" % pid
	color_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	content.add_child(color_label)

	_players_box.add_child(row)
	return {"row": row, "label": label, "swatch": swatch, "color_label": color_label}


func _rebuild_empty_slots(occupied: int) -> void:
	if _slots_box == null:
		return
	for child in _slots_box.get_children():
		_slots_box.remove_child(child)
		child.queue_free()
	for i in range(occupied, MAX_PLAYERS):
		var slot := PanelContainer.new()
		slot.name = "EmptySlot_%d" % i
		slot.custom_minimum_size = Vector2(0.0, 44.0)
		var style := UiKit.make_card_style(12.0, 8.0, Color(0.055, 0.106, 0.129, 0.65), Color(UiKit.LINE.r, UiKit.LINE.g, UiKit.LINE.b, 0.6))
		slot.add_theme_stylebox_override("panel", style)
		slot.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var label := UiKit.make_label("Ждём игрока", UiKit.CAPTION_FONT_SIZE, UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT, "regular")
		label.name = "EmptySlotLabel"
		slot.add_child(label)
		_slots_box.add_child(slot)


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
	var occupied := 0
	for p in players:
		if typeof(p) != TYPE_DICTIONARY:
			continue
		occupied += 1
		var pid := int(p.get("player_id", 0))
		seen[pid] = true
		if not _player_labels.has(pid):
			var entry := _make_player_row(pid)
			_player_rows[pid] = entry["row"]
			_player_labels[pid] = entry["label"]
			_player_swatches[pid] = entry["swatch"]
			_player_color_labels[pid] = entry["color_label"]
		var marker := "▶ " if pid == local_id else ""
		var who := str(p.get("label", ""))
		if pid == local_id:
			who += " (вы)"
		var color_id := str(p.get("color", ""))
		var color_title := str(_palette_titles.get(color_id, color_id))
		var is_host_player := bool(p.get("host", false))
		var ready_text := "хозяин" if is_host_player else ("готов" if bool(p.get("ready", false)) else "не готов")
		(_player_labels[pid] as Label).text = "%s%s  ·  %s" % [marker, who, ready_text]
		(_player_color_labels[pid] as Label).text = color_title
		(_player_swatches[pid] as ColorRect).color = _swatch_color(color_id)
	for pid in _player_labels.keys():
		if not seen.has(pid):
			var row: Control = _player_rows.get(pid, null)
			if row != null and is_instance_valid(row):
				row.queue_free()
			_player_labels.erase(pid)
			_player_rows.erase(pid)
			_player_swatches.erase(pid)
			_player_color_labels.erase(pid)
	if _count_label != null:
		_count_label.text = "%d/%d" % [occupied, MAX_PLAYERS]
	_rebuild_empty_slots(occupied)
	# Colour buttons: taken palettes are disabled and labelled "занят"; own
	# palette stays selectable and carries the ✓ marker.
	var taken := {}
	for p in players:
		if typeof(p) == TYPE_DICTIONARY:
			taken[str(p.get("color", ""))] = int(p.get("player_id", 0))
	for id in _polygon_keys(_color_buttons):
		var button: Button = _color_buttons[id]
		var owner_pid := int(taken.get(id, 0))
		var owned_by_other := owner_pid != 0 and owner_pid != local_id
		var is_own := owner_pid != 0 and owner_pid == local_id
		var title := str(_palette_titles.get(id, id))
		button.text = ("✓ " if is_own else "") + title + (" (занят)" if owned_by_other else "")
		button.disabled = owned_by_other
		UiKit.apply_button_role(button, "secondary", UiKit.menu_font_size(gameplay()) - 2)
		if is_own:
			button.add_theme_stylebox_override("normal", UiKit.make_card_style(
				UiKit.BUTTON_PAD_H, UiKit.BUTTON_PAD_V, UiKit.CHIP, UiKit.PRIMARY, UiKit.RADIUS, 2))
			button.add_theme_stylebox_override("hover", UiKit.make_card_style(
				UiKit.BUTTON_PAD_H, UiKit.BUTTON_PAD_V, UiKit.CHIP, UiKit.FOCUS, UiKit.RADIUS, 2))
			button.add_theme_stylebox_override("pressed", UiKit.make_card_style(
				UiKit.BUTTON_PAD_H, UiKit.BUTTON_PAD_V, UiKit.SURFACE, UiKit.PRIMARY, UiKit.RADIUS, 2))
			button.add_theme_color_override("font_color", UiKit.TEXT)
			button.add_theme_color_override("font_hover_color", UiKit.TEXT)
			button.add_theme_color_override("font_pressed_color", UiKit.TEXT)
			button.add_theme_color_override("font_focus_color", UiKit.TEXT)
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
	# If the focused control just became disabled (e.g. a guest's first palette
	# button was taken by the host), move focus to an enabled control instead of
	# leaving the amber focus ring on a disabled button.
	if is_inside_tree():
		var focus_owner: Control = get_viewport().gui_get_focus_owner()
		if focus_owner != null and focus_owner is BaseButton and (focus_owner as BaseButton).disabled:
			var next_focus: Control = null
			for id in _palette_order:
				if int(taken.get(id, 0)) == local_id and local_id != 0:
					var own_button: Button = _color_buttons.get(id, null)
					if own_button != null and not own_button.disabled:
						next_focus = own_button
					break
			if next_focus == null:
				for node in _focus_order:
					if node is BaseButton and not (node as BaseButton).disabled:
						next_focus = node
						break
			if next_focus != null:
				next_focus.call_deferred("grab_focus")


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
	# Public test/screen getter: full row content including the palette title,
	# which is drawn as a separate muted column in the Night Forest layout.
	var text := (_player_labels[player_id] as Label).text
	if _player_color_labels.has(player_id):
		var color_title := (_player_color_labels[player_id] as Label).text
		if color_title != "":
			text += "  ·  " + color_title
	return text


func get_player_count() -> int:
	return _player_labels.size()


func get_empty_slot_count() -> int:
	return _slots_box.get_child_count() if _slots_box != null else 0


func get_state() -> Dictionary:
	return _state.duplicate(true)


func _safe_grab_focus(control: Control) -> void:
	# Never park keyboard focus on a disabled button (e.g. the guest's first
	# palette when that colour is already taken by the host).
	if control is BaseButton and (control as BaseButton).disabled:
		var fallback: Control = null
		for node in _focus_order:
			if node is BaseButton and not (node as BaseButton).disabled:
				fallback = node
				break
		if fallback == null:
			return
		control = fallback
	if is_instance_valid(control) and control.is_inside_tree() and not control.is_queued_for_deletion():
		control.grab_focus()
