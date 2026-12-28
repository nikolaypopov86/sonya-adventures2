extends Control
## Shared LAN lobby screen for the host and the guest. The host is the single
## source of roster/colours/readiness; this screen only renders lobby_state and
## forwards actions to NetworkFlow (no game rules here).
##
## Layout: four explicit roster slots on the left and the cat/game card on the
## right. Public getters and the live network flow remain unchanged.

const UiKit := preload("res://screens/ui_kit.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const SLOT_COUNT := 4
const SLOT_HEIGHT := 76.0
const BUTTON_WIDTH := 444.0
const START_BUTTON_SIZE := Vector2(BUTTON_WIDTH, 60)
const ACTION_BUTTON_SIZE := Vector2(BUTTON_WIDTH, 56)
const COLOR_BUTTON_SIZE := Vector2(216, 50)
const ROSTER_RECT := Rect2(96.0, 184.0, 724.0, 616.0)
const SIDE_RECT := Rect2(844.0, 184.0, 500.0, 616.0)

var app = null
var flow = null
var role := "host"

var _state: Dictionary = {}
var _title_label: Label = null
var _address_label: Label = null
var _address_caption: Label = null
var _status_banner: PanelContainer = null
var _status_label: Label = null
var _status_text := ""
var _players_box: VBoxContainer = null
var _slots: Array = []                    # four slot dictionaries in visual order
var _player_row_texts: Dictionary = {}    # player_id -> readable summary
var _player_count_badge: PanelContainer = null
var _host_controls: Control = null
var _guest_controls: Control = null
var _start_button: Button = null
var _close_button: Button = null
var _timer_toggle: CheckButton = null
var _timer_state_label: Label = null
var _ready_button: Button = null
var _leave_button: Button = null
var _color_box: GridContainer = null
var _color_buttons: Dictionary = {}       # palette id -> Button
var _palette_titles: Dictionary = {}
var _palette_colors: Dictionary = {}      # palette id -> Color (game data)
var _palette_order: Array = []
var _focus_order: Array = []
var _hint_label: Label = null
var _warning_banner: PanelContainer = null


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

	_build_header(gameplay)
	_build_roster(gameplay)
	_build_side_card(gameplay)
	_build_status_banner()

	_wire_focus()
	_apply_controls_visibility()


func _build_header(gameplay: Dictionary) -> void:
	var eyebrow := UiKit.make_text("СЕТЕВАЯ ИГРА", "caption_label", UiKit.SECONDARY)
	eyebrow.position = Vector2(100.0, 38.0)
	eyebrow.size = Vector2(500.0, 24.0)
	add_child(eyebrow)

	_title_label = UiKit.make_text("Лобби", "display", UiKit.INK)
	_title_label.name = "Title"
	_title_label.position = Vector2(92.0, 62.0)
	_title_label.size = Vector2(420.0, 76.0)
	add_child(_title_label)

	var address_panel := UiKit.make_panel(UiKit.panel_style(UiKit.FIELD, UiKit.LINE, 2, 10, 12.0, true),
		"AddressPanel")
	address_panel.position = Vector2(760.0, 50.0)
	address_panel.size = Vector2(584.0, 68.0)
	add_child(address_panel)

	var address_row := HBoxContainer.new()
	address_row.name = "Content"
	address_row.add_theme_constant_override("separation", 10)
	address_panel.add_child(address_row)
	var paw := UiKit.make_paw(28)
	paw.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	address_row.add_child(paw)
	var address_column := VBoxContainer.new()
	address_column.add_theme_constant_override("separation", 0)
	address_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	address_column.alignment = BoxContainer.ALIGNMENT_CENTER
	address_row.add_child(address_column)
	_address_caption = UiKit.make_text("АДРЕС ЛОББИ", "caption_label", UiKit.SECONDARY)
	_address_caption.custom_minimum_size = Vector2(0.0, 20.0)
	address_column.add_child(_address_caption)
	_address_label = UiKit.make_text("", "label", UiKit.INK)
	_address_label.name = "AddressLabel"
	_address_label.clip_text = true
	_address_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_address_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_address_label.custom_minimum_size = Vector2(0.0, 26.0)
	address_column.add_child(_address_label)

	_warning_banner = UiKit.make_banner("", "warning", "DiscoveryWarningBanner")
	_warning_banner.position = Vector2(760.0, 126.0)
	_warning_banner.size = Vector2(584.0, 40.0)
	_warning_banner.visible = false
	add_child(_warning_banner)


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
			var color := Color(0.81, 0.39, 0.11, 1.0)
			if typeof(colors) == TYPE_DICTIONARY:
				var rgb = colors.get("main", null)
				if typeof(rgb) == TYPE_ARRAY and rgb.size() >= 3:
					color = Color(float(rgb[0]) / 255.0, float(rgb[1]) / 255.0,
						float(rgb[2]) / 255.0, 1.0)
			_palette_colors[id] = color


func _build_roster(gameplay: Dictionary) -> void:
	var card := UiKit.make_card(28.0, "RosterPanel")
	card.position = ROSTER_RECT.position
	card.size = ROSTER_RECT.size
	add_child(card)

	var column := VBoxContainer.new()
	column.name = "Content"
	column.add_theme_constant_override("separation", 0)
	card.add_child(column)

	var header := HBoxContainer.new()
	header.name = "RosterHeader"
	header.add_theme_constant_override("separation", 12)
	column.add_child(header)
	var title := UiKit.make_text("Игроки", "h2", UiKit.INK)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.custom_minimum_size = Vector2(0.0, 36.0)
	header.add_child(title)
	_player_count_badge = UiKit.make_badge("0/4", "gold")
	_player_count_badge.name = "PlayerCountBadge"
	header.add_child(_player_count_badge)

	column.add_child(UiKit.make_space(6.0))
	var caption := UiKit.make_text("До четырёх игроков · цвета не повторяются", "caption",
		UiKit.MUTED)
	caption.custom_minimum_size = Vector2(0.0, 24.0)
	column.add_child(caption)
	column.add_child(UiKit.make_space(14.0))

	_players_box = VBoxContainer.new()
	_players_box.name = "PlayersBox"
	_players_box.add_theme_constant_override("separation", 10)
	column.add_child(_players_box)
	for i in SLOT_COUNT:
		var slot := _build_slot(i)
		_players_box.add_child(slot["row"])
		_slots.append(slot)

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(spacer)
	var footer := UiKit.make_text("Свободные слоты ждут друзей. Цвет каждого игрока виден всем.",
		"caption", UiKit.MUTED)
	footer.name = "RosterFooter"
	footer.custom_minimum_size = Vector2(0.0, 24.0)
	column.add_child(footer)


func _build_slot(index: int) -> Dictionary:
	var row := UiKit.make_panel(_empty_slot_style(), "PlayerSlot_%d" % (index + 1))
	row.custom_minimum_size = Vector2(0.0, SLOT_HEIGHT)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var line := HBoxContainer.new()
	line.name = "Row"
	line.add_theme_constant_override("separation", 10)
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(line)

	var marker := UiKit.make_text("", "label", UiKit.SECONDARY)
	marker.name = "Marker"
	marker.custom_minimum_size = Vector2(22.0, 0.0)
	marker.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	line.add_child(marker)

	var swatch := UiKit.make_swatch(Color(UiKit.FIELD, 0.0), 20)
	swatch.name = "Swatch"
	swatch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.add_child(swatch)

	var name_column := VBoxContainer.new()
	name_column.name = "NameColumn"
	name_column.add_theme_constant_override("separation", 0)
	name_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_column.size_flags_vertical = Control.SIZE_EXPAND_FILL
	name_column.alignment = BoxContainer.ALIGNMENT_CENTER
	name_column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	line.add_child(name_column)

	var name_label := UiKit.make_text("", "label", UiKit.INK)
	name_label.name = "Name"
	name_label.clip_text = true
	name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_label.custom_minimum_size = Vector2(0.0, 28.0)
	name_column.add_child(name_label)

	var color_label := UiKit.make_text("", "caption", UiKit.MUTED)
	color_label.name = "Color"
	color_label.clip_text = true
	color_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	color_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	color_label.custom_minimum_size = Vector2(0.0, 20.0)
	color_label.visible = false
	name_column.add_child(color_label)

	var badges := HBoxContainer.new()
	badges.name = "Badges"
	badges.add_theme_constant_override("separation", 6)
	badges.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	badges.mouse_filter = Control.MOUSE_FILTER_IGNORE
	line.add_child(badges)
	var you_badge := UiKit.make_badge("вы", "info")
	you_badge.name = "YouBadge"
	badges.add_child(you_badge)
	var host_badge := UiKit.make_badge("Хозяин", "gold")
	host_badge.name = "HostBadge"
	badges.add_child(host_badge)
	var state_badge := UiKit.make_badge("Не готов", "muted")
	state_badge.name = "StateBadge"
	badges.add_child(state_badge)

	return {
		"row": row, "marker": marker, "swatch": swatch, "name": name_label,
		"color": color_label, "you": you_badge, "host": host_badge, "state": state_badge,
	}


func _empty_slot_style() -> StyleBoxFlat:
	return UiKit.panel_style(Color("f7ecd7"), Color(UiKit.LINE, 0.28), 1, 8, 12.0)


func _occupied_slot_style() -> StyleBoxFlat:
	return UiKit.inset_style(12.0, UiKit.FIELD, Color(UiKit.LINE, 0.55), 8)


func _populate_slot(slot: Dictionary, p: Dictionary, local_id: int) -> void:
	var pid := int(p.get("player_id", 0))
	var color_id := str(p.get("color", ""))
	var color: Color = _palette_colors.get(color_id, Color(0.81, 0.39, 0.11, 1.0))
	(slot["row"] as PanelContainer).add_theme_stylebox_override("panel", _occupied_slot_style())
	(slot["marker"] as Label).text = "▶" if pid == local_id else ""
	var swatch: PanelContainer = slot["swatch"]
	swatch.add_theme_stylebox_override("panel", UiKit.panel_style(color, UiKit.LINE, 2, 4, 0.0))
	var name_label: Label = slot["name"]
	name_label.text = str(p.get("label", "Игрок %d" % pid))
	name_label.add_theme_color_override("font_color", UiKit.INK)
	var color_label: Label = slot["color"]
	color_label.text = str(_palette_titles.get(color_id, color_id))
	color_label.visible = true
	var is_local := pid == local_id
	var is_host := bool(p.get("host", false))
	(slot["you"] as Control).visible = is_local
	(slot["host"] as Control).visible = is_host
	var state_badge: PanelContainer = slot["state"]
	if is_host:
		state_badge.visible = false
	else:
		state_badge.visible = true
		if bool(p.get("ready", false)):
			UiKit.set_badge(state_badge, "Готов", "success")
		else:
			UiKit.set_badge(state_badge, "Не готов", "muted")


func _clear_slot(slot: Dictionary) -> void:
	(slot["row"] as PanelContainer).add_theme_stylebox_override("panel", _empty_slot_style())
	(slot["marker"] as Label).text = ""
	(slot["swatch"] as PanelContainer).add_theme_stylebox_override("panel",
		UiKit.panel_style(Color(UiKit.FIELD, 0.0), Color(UiKit.LINE, 0.28), 1, 4, 0.0))
	var name_label: Label = slot["name"]
	name_label.text = "Ждём игрока"
	name_label.add_theme_color_override("font_color", UiKit.MUTED)
	(slot["color"] as Label).text = ""
	(slot["color"] as Label).visible = false
	(slot["you"] as Control).visible = false
	(slot["host"] as Control).visible = false
	(slot["state"] as Control).visible = false


func _build_side_card(gameplay: Dictionary) -> void:
	var card := UiKit.make_card(28.0, "SideCard")
	card.position = SIDE_RECT.position
	card.size = SIDE_RECT.size
	add_child(card)

	var column := VBoxContainer.new()
	column.name = "Content"
	column.add_theme_constant_override("separation", 0)
	card.add_child(column)

	var heading := UiKit.make_text("Ваша кошка", "h2", UiKit.INK)
	heading.custom_minimum_size = Vector2(0.0, 36.0)
	column.add_child(heading)
	column.add_child(UiKit.make_space(6.0))
	var caption := UiKit.make_text("Цвет виден всем в игре", "caption", UiKit.MUTED)
	caption.custom_minimum_size = Vector2(0.0, 24.0)
	column.add_child(caption)
	column.add_child(UiKit.make_space(12.0))

	_color_box = GridContainer.new()
	_color_box.name = "ColorBox"
	_color_box.columns = 2
	_color_box.add_theme_constant_override("h_separation", 12)
	_color_box.add_theme_constant_override("v_separation", 10)
	column.add_child(_color_box)
	for id in _palette_order:
		var button := UiKit.make_button(str(_palette_titles.get(id, id)), gameplay, COLOR_BUTTON_SIZE,
			"secondary")
		button.name = "LobbyColor_%s" % id
		button.icon = UiKit.make_swatch_texture(_palette_colors.get(id, UiKit.PRIMARY), 18)
		button.add_theme_font_size_override("font_size", 17)
		button.pressed.connect(func() -> void: _on_color_pressed(id))
		_color_box.add_child(button)
		_color_buttons[id] = button

	column.add_child(UiKit.make_space(18.0))
	column.add_child(UiKit.make_divider(0.0, 0.0))
	column.add_child(UiKit.make_space(14.0))

	_build_host_controls(gameplay)
	_build_guest_controls(gameplay)
	column.add_child(_host_controls)
	column.add_child(_guest_controls)


func _build_host_controls(gameplay: Dictionary) -> void:
	var box := VBoxContainer.new()
	box.name = "HostControls"
	box.add_theme_constant_override("separation", 0)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_host_controls = box

	var timer_row := HBoxContainer.new()
	timer_row.name = "TimerRow"
	timer_row.add_theme_constant_override("separation", 8)
	timer_row.custom_minimum_size = Vector2(0.0, 48.0)
	var timer_label := UiKit.make_text("Игра с таймером", "label", UiKit.INK)
	timer_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	timer_row.add_child(timer_label)
	_timer_state_label = UiKit.make_text("Выкл", "caption_label", UiKit.MUTED,
		HORIZONTAL_ALIGNMENT_RIGHT)
	_timer_state_label.custom_minimum_size = Vector2(44.0, 0.0)
	timer_row.add_child(_timer_state_label)
	_timer_toggle = UiKit.make_toggle(false)
	_timer_toggle.name = "LobbyTimerToggle"
	_timer_toggle.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_timer_toggle.toggled.connect(func(pressed: bool) -> void:
		_set_timer_state(pressed)
		if flow != null:
			flow.host_set_timer(pressed))
	timer_row.add_child(_timer_toggle)
	box.add_child(timer_row)
	box.add_child(UiKit.make_space(10.0))

	_start_button = UiKit.make_button("Начать игру", gameplay, START_BUTTON_SIZE, "primary")
	_start_button.name = "StartButton"
	_start_button.pressed.connect(_on_start_pressed)
	box.add_child(_start_button)
	box.add_child(UiKit.make_space(6.0))

	_hint_label = UiKit.make_text("", "caption", UiKit.MUTED)
	_hint_label.name = "HintLabel"
	_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(_hint_label)
	box.add_child(UiKit.make_space(12.0))

	_close_button = UiKit.make_button("Закрыть лобби", gameplay, ACTION_BUTTON_SIZE, "danger")
	_close_button.name = "CloseLobbyButton"
	_close_button.pressed.connect(_on_close_pressed)
	box.add_child(_close_button)


func _build_guest_controls(gameplay: Dictionary) -> void:
	var box := VBoxContainer.new()
	box.name = "GuestControls"
	box.add_theme_constant_override("separation", 0)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_guest_controls = box
	box.add_child(UiKit.make_space(10.0))
	_ready_button = UiKit.make_button("Готов", gameplay, START_BUTTON_SIZE, "primary")
	_ready_button.name = "ReadyButton"
	_ready_button.pressed.connect(_on_ready_pressed)
	box.add_child(_ready_button)
	box.add_child(UiKit.make_space(12.0))
	_leave_button = UiKit.make_button("Выйти", gameplay, ACTION_BUTTON_SIZE, "danger")
	_leave_button.name = "LeaveButton"
	_leave_button.pressed.connect(_on_leave_pressed)
	box.add_child(_leave_button)


func _set_timer_state(on: bool) -> void:
	if _timer_state_label == null:
		return
	_timer_state_label.text = "Вкл" if on else "Выкл"
	_timer_state_label.add_theme_color_override("font_color",
		UiKit.SECONDARY if on else UiKit.MUTED)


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
	_set_status(text, "warning")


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
	_player_row_texts.clear()
	var count := mini(players.size(), SLOT_COUNT)
	for i in SLOT_COUNT:
		var slot: Dictionary = _slots[i]
		if i < count and typeof(players[i]) == TYPE_DICTIONARY:
			var p: Dictionary = players[i]
			_populate_slot(slot, p, local_id)
			var pid := int(p.get("player_id", 0))
			var marker := "▶ " if pid == local_id else "  "
			var who := str(p.get("label", ""))
			if pid == local_id:
				who += " (вы)"
			var color_id := str(p.get("color", ""))
			var color_title := str(_palette_titles.get(color_id, color_id))
			var state_text := "хозяин" if bool(p.get("host", false)) else (
				"готов" if bool(p.get("ready", false)) else "не готов")
			_player_row_texts[pid] = "%s%s — %s — %s" % [marker, who, color_title, state_text]
		else:
			_clear_slot(slot)
	UiKit.set_badge(_player_count_badge, "%d/%d" % [count, SLOT_COUNT],
		"gold" if count >= 2 else "neutral")

	# Colour buttons: taken palettes are disabled and labelled "занят"; the
	# local player's own palette stays selectable and carries a check mark.
	var taken := {}
	for p in players:
		if typeof(p) == TYPE_DICTIONARY:
			taken[str(p.get("color", ""))] = int(p.get("player_id", 0))
	for id in _sorted_keys(_color_buttons):
		var button: Button = _color_buttons[id]
		var owner_pid := int(taken.get(id, 0))
		var owned_by_other := owner_pid != 0 and owner_pid != local_id
		var selected := owner_pid != 0 and owner_pid == local_id
		var title := str(_palette_titles.get(id, id))
		if owned_by_other:
			button.text = title + " · занят"
		elif selected:
			button.text = "✓ " + title
		else:
			button.text = title
		button.disabled = owned_by_other
		UiKit.apply_palette_button(button, selected and not owned_by_other, true, 17)

	# Options and buttons.
	var options = state.get("options", {})
	if typeof(options) == TYPE_DICTIONARY and _timer_toggle != null:
		_timer_toggle.set_pressed_no_signal(bool(options.get("timer_enabled", false)))
		_set_timer_state(bool(options.get("timer_enabled", false)))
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
		if _address_caption != null:
			_address_caption.text = "АДРЕС ЛОББИ"
		if _address_label != null:
			var addr := "Порт %d" % int(flow._port) if flow != null else ""
			if flow != null:
				var addrs = flow.get_local_addresses()
				if not addrs.is_empty():
					addr = "Подключение по IP: %s:%d" % [str(addrs[0]), int(flow._port)]
			_address_label.text = addr
		if flow != null and flow.has_method("get_discovery_warning"):
			var warning := str(flow.get_discovery_warning())
			if warning != "":
				UiKit.update_banner(_warning_banner, warning, "warning")
				_warning_banner.visible = true
			else:
				_warning_banner.visible = false
	else:
		var me := {}
		for p in players:
			if typeof(p) == TYPE_DICTIONARY and int(p.get("player_id", 0)) == local_id:
				me = p
		if _ready_button != null:
			var ready := bool(me.get("ready", false))
			_ready_button.text = "Не готов" if ready else "Готов"
			UiKit.apply_button_role(_ready_button, "secondary" if ready else "primary")
		if _address_caption != null:
			_address_caption.text = "ВАШ ХОЗЯИН"
		if _address_label != null:
			_address_label.text = "Лобби хозяина: %s" % str(state.get("host_label", "Хозяин"))
		if _warning_banner != null:
			_warning_banner.visible = false


func _sorted_keys(d: Dictionary) -> Array:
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
			_set_status("Цвет уже занят", "error")
	else:
		flow.guest_request_color(id)


func _on_start_pressed() -> void:
	if flow == null:
		return
	var res: Dictionary = flow.host_start_match()
	if not bool(res.get("ok", false)):
		match str(res.get("error", "")):
			"not_enough_players":
				_set_status("Нужно минимум 2 игрока", "warning")
			"not_ready":
				_set_status("Не все гости готовы", "warning")
			_:
				_set_status("Не удалось начать игру", "error")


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


func _set_status(text: String, tone: String = "warning") -> void:
	_status_text = text
	if _status_banner != null:
		UiKit.update_banner(_status_banner, text, tone)
		_status_banner.visible = text != ""


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		# Host must not silently leave the lobby; the guest has an explicit
		# "Выйти" button (a stray Escape on the lobby does not leave the match).
		get_viewport().set_input_as_handled()


func _build_status_banner() -> void:
	_status_banner = UiKit.make_banner("", "warning", "StatusBanner")
	_status_banner.position = Vector2(96.0, 812.0)
	_status_banner.size = Vector2(1248.0, 48.0)
	_status_banner.visible = false
	add_child(_status_banner)
	_status_label = _status_banner.get_node_or_null("Content/Message") as Label


func get_title_text() -> String:
	return _title_label.text if _title_label != null else ""


func get_status_text() -> String:
	return _status_text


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
	return str(_player_row_texts.get(player_id, ""))


func get_player_count() -> int:
	return _player_row_texts.size()


func get_state() -> Dictionary:
	return _state.duplicate(true)


func get_status_banner() -> PanelContainer:
	return _status_banner


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree() and not control.is_queued_for_deletion():
		control.grab_focus()
