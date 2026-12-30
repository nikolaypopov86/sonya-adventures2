extends Control
## Shared LAN lobby screen for the host and the guest — Stickerbook room card.
## The host is the single source of roster/colours/readiness; this screen only
## renders lobby_state and forwards actions to NetworkFlow (no game rules here).

const UiKit := preload("res://screens/ui_kit.gd")
const FruitSequenceViewScript := preload("res://screens/fruit_sequence_view.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const TITLE_Y := 32.0
const CARD_TOP := 162.0
const CARD_HEIGHT := 716.0
const LEFT_CARD_X := 60.0
const LEFT_CARD_WIDTH := 744.0
const RIGHT_CARD_X := 828.0
const RIGHT_CARD_WIDTH := 552.0
const COLOR_BUTTON_SIZE := Vector2(238, 50)
const BUTTON_HEIGHT := 60.0

var app = null
var flow = null
var role := "host"

var _state: Dictionary = {}
var _title_label: Label = null
var _address_label: Label = null
var _fruit_panel: PanelContainer = null
var _fruit_view: HBoxContainer = null
var _status_label: Label = null
var _status_banner: PanelContainer = null
var _warning_label: Label = null
var _warning_banner: PanelContainer = null
var _players_box: VBoxContainer = null
var _count_badge: PanelContainer = null
var _player_labels: Dictionary = {}   # player_id -> name Label
var _player_texts: Dictionary = {}    # player_id -> accessible text view
var _player_rows: Dictionary = {}     # player_id -> Control
var _host_controls: Control = null
var _guest_controls: Control = null
var _start_button: Button = null
var _close_button: Button = null
var _timer_toggle: CheckButton = null
var _timer_state_label: Label = null
var _ready_button: Button = null
var _leave_button: Button = null
var _color_box: GridContainer = null
var _color_buttons: Dictionary = {}   # palette id -> Button
var _palette_titles: Dictionary = {}
var _palette_colors: Dictionary = {}
var _palette_order: Array = []
var _focus_order: Array = []
var _hint_label: Label = null
var _hint_row: HBoxContainer = null
var _switch_hint_row: HBoxContainer = null
var _guest_hint: Label = null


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
	var game: Dictionary = gameplay()
	theme = UiKit.make_theme(game)
	UiKit.add_background(self, game, "cards")
	_load_palettes(game)
	_build_header()
	_build_roster_card()
	_build_color_card(game)
	_wire_focus()
	_apply_controls_visibility()


func _build_header() -> void:
	var icon := UiKit.make_icon_tile("users", UiKit.MINT, UiKit.INK, 64.0, 20)
	icon.position = Vector2(72, 36)
	add_child(icon)
	_title_label = UiKit.make_label("Лобби", 64, UiKit.INK, "display", HORIZONTAL_ALIGNMENT_LEFT)
	_title_label.name = "Title"
	_title_label.position = Vector2(154, 26)
	_title_label.size = Vector2(560, 86)
	UiKit.add_outline(_title_label, 9, UiKit.CARD)
	UiKit.add_shadow(_title_label, Vector2(4, 5))
	add_child(_title_label)
	var subtitle := UiKit.make_label(
		"Собери друзей — и в путь!", 21, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT
	)
	subtitle.name = "Subtitle"
	subtitle.position = Vector2(158, 108)
	subtitle.size = Vector2(620, 32)
	UiKit.add_outline(subtitle, 4, UiKit.CARD)
	add_child(subtitle)

	var badges := HBoxContainer.new()
	badges.name = "HeaderBadges"
	badges.position = Vector2(980, 54)
	badges.size = Vector2(388, 42)
	badges.alignment = BoxContainer.ALIGNMENT_END
	badges.add_theme_constant_override("separation", 8)
	badges.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(badges)
	if role == "host":
		badges.add_child(UiKit.make_badge("ВЫ — ХОЗЯИН", "sun", "crown", 18))
	else:
		badges.add_child(UiKit.make_badge("ВЫ — ГОСТЬ", "violet_light", "users", 18))
	badges.add_child(UiKit.make_icon_tile("sparkle", UiKit.SUN, UiKit.INK, 42.0, 13))
	badges.add_child(UiKit.make_icon_tile("star", UiKit.VIOLET_LIGHT, UiKit.INK, 42.0, 13))


func _build_roster_card() -> void:
	var card := UiKit.make_card(30, UiKit.CARD, UiKit.INK, 5, 26.0, 18.0, Vector2(8.0, 8.0))
	card.name = "RosterPanel"
	card.position = Vector2(LEFT_CARD_X, CARD_TOP)
	card.size = Vector2(LEFT_CARD_WIDTH, CARD_HEIGHT)
	add_child(card)

	var column := VBoxContainer.new()
	column.name = "RosterColumn"
	column.add_theme_constant_override("separation", 8)
	card.add_child(column)

	var header := HBoxContainer.new()
	header.name = "RosterHeader"
	header.add_theme_constant_override("separation", 10)
	header.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(header)
	header.add_child(UiKit.make_icon_tile("users", UiKit.MINT, UiKit.INK, 46.0, 14))
	var title := UiKit.make_label("Игроки", 29, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	header.add_child(title)
	_count_badge = UiKit.make_badge("0 / 4", "sun", "", 18)
	_count_badge.name = "PlayerCountBadge"
	_count_badge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	header.add_child(_count_badge)

	var subtitle := UiKit.make_label(
		"Цвета уникальны: каждый играет своей кошкой.", 17, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT
	)
	subtitle.name = "RosterHint"
	subtitle.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(subtitle)
	column.add_child(UiKit.make_divider(2.0, UiKit.muted(UiKit.INK, 0.11)))

	_players_box = VBoxContainer.new()
	_players_box.name = "PlayersBox"
	_players_box.add_theme_constant_override("separation", 8)
	_players_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(_players_box)

	column.add_child(UiKit.make_divider(2.0, UiKit.muted(UiKit.INK, 0.11)))

	var address_panel := UiKit.make_card(18, UiKit.SUN_PALE, UiKit.INK, 3, 16.0, 9.0, Vector2(3.0, 3.0))
	address_panel.name = "AddressPanel"
	address_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(address_panel)
	var address_row := HBoxContainer.new()
	address_row.name = "AddressRow"
	address_row.add_theme_constant_override("separation", 10)
	address_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	address_panel.add_child(address_row)
	var network_icon := UiKit.make_glyph("network", UiKit.INK, 24.0)
	network_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	address_row.add_child(network_icon)
	_address_label = UiKit.make_label("", 18, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	_address_label.name = "AddressLabel"
	_address_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_address_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_address_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	address_row.add_child(_address_label)

	# Host-only confirmation block: every new lobby has its own ephemeral
	# certificate, so this sequence changes when the lobby is recreated.
	_fruit_panel = UiKit.make_card(18, UiKit.CARD_ALT, UiKit.INK, 3, 14.0, 7.0, Vector2(3.0, 3.0))
	_fruit_panel.name = "FruitSequencePanel"
	_fruit_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_fruit_panel.visible = false
	column.add_child(_fruit_panel)
	var fruit_box := VBoxContainer.new()
	fruit_box.name = "FruitSequenceBox"
	fruit_box.add_theme_constant_override("separation", 1)
	_fruit_panel.add_child(fruit_box)
	var fruit_row := HBoxContainer.new()
	fruit_row.name = "FruitSequenceRow"
	fruit_row.add_theme_constant_override("separation", 8)
	fruit_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	fruit_box.add_child(fruit_row)
	var fruit_lock := UiKit.make_glyph("lock", UiKit.INK, 22.0)
	fruit_lock.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	fruit_row.add_child(fruit_lock)
	var fruit_title := UiKit.make_label("Фрукты для сверки", 18, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	fruit_title.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	fruit_row.add_child(fruit_title)
	_fruit_view = FruitSequenceViewScript.new()
	_fruit_view.name = "FruitSequenceView"
	_fruit_view.set_icon_size(48.0)
	_fruit_view.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	fruit_row.add_child(_fruit_view)
	var fruit_hint := UiKit.make_label(
		"Гость должен увидеть те же фрукты в том же порядке.", 15, UiKit.INK_SOFT,
		"regular", HORIZONTAL_ALIGNMENT_LEFT
	)
	fruit_hint.name = "FruitSequenceHint"
	fruit_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	fruit_box.add_child(fruit_hint)

	var tags_row := HBoxContainer.new()
	tags_row.name = "RosterTagsRow"
	tags_row.add_theme_constant_override("separation", 8)
	tags_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(tags_row)
	tags_row.add_child(UiKit.make_badge("до 4 игроков", "light", "users", 14))
	tags_row.add_child(UiKit.make_badge("одна сеть", "mint", "network", 14))
	tags_row.add_child(UiKit.make_badge("одна версия", "sun", "check", 14))
	tags_row.add_child(UiKit.make_badge("защищено • DTLS", "mint", "lock", 14))

	_warning_banner = UiKit.make_banner("", "warning", "warning")
	_warning_banner.name = "DiscoveryWarning"
	_warning_banner.visible = false
	column.add_child(_warning_banner)
	_warning_label = _warning_banner.find_child("BannerLabel", true, false) as Label

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(spacer)

	_status_banner = UiKit.make_banner("", "error", "warning")
	_status_banner.name = "StatusBanner"
	_status_banner.visible = false
	column.add_child(_status_banner)
	_status_label = _status_banner.find_child("BannerLabel", true, false) as Label


func _build_color_card(gameplay: Dictionary) -> void:
	var card := UiKit.make_card(30, UiKit.CARD, UiKit.INK, 5, 26.0, 18.0, Vector2(8.0, 8.0))
	card.name = "CatCard"
	card.position = Vector2(RIGHT_CARD_X, CARD_TOP)
	card.size = Vector2(RIGHT_CARD_WIDTH, CARD_HEIGHT)
	add_child(card)

	var column := VBoxContainer.new()
	column.name = "CatColumn"
	column.add_theme_constant_override("separation", 8)
	card.add_child(column)

	var header := HBoxContainer.new()
	header.name = "CatHeader"
	header.add_theme_constant_override("separation", 10)
	header.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(header)
	header.add_child(UiKit.make_icon_tile("palette", UiKit.VIOLET, UiKit.WHITE, 46.0, 14))
	var title := UiKit.make_label("Ваша кошка", 28, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	header.add_child(title)
	header.add_child(UiKit.make_badge("6 цветов", "light", "", 14))

	var subtitle := UiKit.make_label(
		"Выбери окрас — друзья увидят его в игре.", 17, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT
	)
	subtitle.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(subtitle)
	column.add_child(UiKit.make_divider(2.0, UiKit.muted(UiKit.INK, 0.11)))

	_color_box = GridContainer.new()
	_color_box.name = "ColorBox"
	_color_box.columns = 2
	_color_box.add_theme_constant_override("h_separation", 10)
	_color_box.add_theme_constant_override("v_separation", 8)
	_color_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(_color_box)
	for id in _palette_order:
		var button := UiKit.make_button(str(_palette_titles.get(id, id)), gameplay, COLOR_BUTTON_SIZE, "palette", "", 18)
		button.name = "LobbyColor_%s" % id
		var fill: Color = _palette_colors.get(id, UiKit.CORAL)
		button.icon = UiKit.make_swatch_texture(fill, 22, UiKit.INK)
		UiKit.style_palette_button(button, false)
		button.pressed.connect(func() -> void: _on_color_pressed(id))
		_color_box.add_child(button)
		_color_buttons[id] = button

	column.add_child(UiKit.make_divider(2.0, UiKit.muted(UiKit.INK, 0.11)))

	_build_host_controls(gameplay, column)
	_build_guest_controls(gameplay, column)

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(spacer)

	var sticker_row := HBoxContainer.new()
	sticker_row.name = "LobbyStickerRow"
	sticker_row.alignment = BoxContainer.ALIGNMENT_CENTER
	sticker_row.add_theme_constant_override("separation", 10)
	column.add_child(sticker_row)
	sticker_row.add_child(UiKit.make_icon_tile("star", UiKit.SUN, UiKit.INK, 38.0, 12))
	sticker_row.add_child(UiKit.make_icon_tile("heart", UiKit.CORAL, UiKit.WHITE, 38.0, 12))
	sticker_row.add_child(UiKit.make_icon_tile("paw", UiKit.MINT, UiKit.INK, 38.0, 12))
	sticker_row.add_child(UiKit.make_icon_tile("sparkle", UiKit.VIOLET_LIGHT, UiKit.INK, 38.0, 12))


func _build_host_controls(gameplay: Dictionary, parent: VBoxContainer) -> void:
	var box := VBoxContainer.new()
	box.name = "HostControls"
	box.add_theme_constant_override("separation", 8)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(box)
	_host_controls = box

	var timer_row := HBoxContainer.new()
	timer_row.name = "TimerRow"
	timer_row.add_theme_constant_override("separation", 10)
	timer_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	box.add_child(timer_row)
	timer_row.add_child(UiKit.make_icon_tile("timer", UiKit.SUN, UiKit.INK, 42.0, 13))
	var timer_label := UiKit.make_label("Игра с таймером", 21, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	timer_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	timer_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	timer_row.add_child(timer_label)
	_timer_state_label = UiKit.make_label("Выкл", 16, UiKit.INK_SOFT, "bold", HORIZONTAL_ALIGNMENT_RIGHT)
	_timer_state_label.custom_minimum_size = Vector2(36.0, 0.0)
	_timer_state_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	timer_row.add_child(_timer_state_label)
	_timer_toggle = CheckButton.new()
	_timer_toggle.name = "LobbyTimerToggle"
	_timer_toggle.focus_mode = Control.FOCUS_ALL
	_timer_toggle.custom_minimum_size = Vector2(70.0, 42.0)
	_timer_toggle.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	UiKit.add_focus_ring(_timer_toggle)
	_timer_toggle.toggled.connect(func(pressed: bool) -> void:
		if _timer_state_label != null:
			_timer_state_label.text = "Вкл" if pressed else "Выкл"
		if flow != null:
			flow.host_set_timer(pressed))
	timer_row.add_child(_timer_toggle)

	_start_button = UiKit.make_button("Начать игру", gameplay, Vector2(0.0, BUTTON_HEIGHT), "primary", "play", 23)
	_start_button.name = "StartButton"
	_start_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_start_button.pressed.connect(_on_start_pressed)
	box.add_child(_start_button)

	_hint_row = HBoxContainer.new()
	_hint_row.name = "StartHintRow"
	_hint_row.add_theme_constant_override("separation", 8)
	_hint_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	_hint_row.visible = false
	box.add_child(_hint_row)
	var hint_icon := UiKit.make_glyph("info", UiKit.CORAL, 18.0)
	hint_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_hint_row.add_child(hint_icon)
	_hint_label = UiKit.make_label("", 17, UiKit.INK_SOFT, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	_hint_label.name = "HintLabel"
	_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_hint_row.add_child(_hint_label)

	box.add_child(UiKit.make_divider(2.0, UiKit.muted(UiKit.INK, 0.10)))

	_close_button = UiKit.make_button("Закрыть лобби", gameplay, Vector2(0.0, 56.0), "danger", "exit", 21)
	_close_button.name = "CloseLobbyButton"
	_close_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_close_button.pressed.connect(_on_close_pressed)
	box.add_child(_close_button)

	var tip_row := HBoxContainer.new()
	tip_row.name = "HostTipRow"
	tip_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	box.add_child(tip_row)
	tip_row.add_child(UiKit.make_pill(
		"Все игроки — в одной сети и на одной версии", "network", UiKit.VIOLET_PALE, UiKit.INK,
		15, 14, 13.0, 6.0, false
	))


func _build_guest_controls(gameplay: Dictionary, parent: VBoxContainer) -> void:
	var box := VBoxContainer.new()
	box.name = "GuestControls"
	box.add_theme_constant_override("separation", 10)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(box)
	_guest_controls = box

	_ready_button = UiKit.make_button("Готов", gameplay, Vector2(0.0, BUTTON_HEIGHT), "primary", "check", 23)
	_ready_button.name = "ReadyButton"
	_ready_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ready_button.pressed.connect(_on_ready_pressed)
	box.add_child(_ready_button)

	_switch_hint_row = HBoxContainer.new()
	_switch_hint_row.name = "GuestHintRow"
	_switch_hint_row.add_theme_constant_override("separation", 8)
	_switch_hint_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	box.add_child(_switch_hint_row)
	var hint_icon := UiKit.make_glyph("info", UiKit.CORAL, 18.0)
	hint_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_switch_hint_row.add_child(hint_icon)
	_guest_hint = UiKit.make_label(
		"Нажми «Готов», когда будешь на месте.", 17, UiKit.INK_SOFT, "semi", HORIZONTAL_ALIGNMENT_LEFT
	)
	_guest_hint.name = "GuestHintLabel"
	_guest_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_guest_hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_switch_hint_row.add_child(_guest_hint)

	box.add_child(UiKit.make_divider(2.0, UiKit.muted(UiKit.INK, 0.10)))

	_leave_button = UiKit.make_button("Выйти", gameplay, Vector2(0.0, 58.0), "secondary", "exit", 22)
	_leave_button.name = "LeaveButton"
	_leave_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_leave_button.pressed.connect(_on_leave_pressed)
	box.add_child(_leave_button)

	var tip_row := HBoxContainer.new()
	tip_row.name = "GuestTipRow"
	tip_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	box.add_child(tip_row)
	tip_row.add_child(UiKit.make_pill(
		"Готовность увидит хозяин лобби", "flag", UiKit.VIOLET_PALE, UiKit.INK,
		15, 14, 13.0, 6.0, false
	))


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
			_palette_colors[id] = UiKit.palette_color(gameplay, id, "main")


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
	_set_status(text)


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

	_rebuild_player_rows(players, local_id)
	if _count_badge != null:
		_set_badge_text(_count_badge, "%d / 4" % mini(players.size(), 4))

	# Colour buttons: taken palettes are disabled and labelled "занят"; own
	# palette stays selectable and carries the check mark.
	var taken := {}
	for p in players:
		if typeof(p) == TYPE_DICTIONARY:
			taken[str(p.get("color", ""))] = int(p.get("player_id", 0))
	for id in _color_buttons.keys():
		var button: Button = _color_buttons[id]
		var owner_pid := int(taken.get(id, 0))
		var owned_by_other := owner_pid != 0 and owner_pid != local_id
		var mine := owner_pid != 0 and owner_pid == local_id
		var title := str(_palette_titles.get(id, id))
		if owned_by_other:
			button.text = title + " (занят)"
		elif mine:
			button.text = "✓ " + title
		else:
			button.text = title
		button.disabled = owned_by_other
		UiKit.style_palette_button(button, mine)
		button.queue_redraw()

	# Options and buttons.
	var options = state.get("options", {})
	if typeof(options) == TYPE_DICTIONARY and _timer_toggle != null:
		_timer_toggle.set_pressed_no_signal(bool(options.get("timer_enabled", false)))
		if _timer_state_label != null:
			_timer_state_label.text = "Вкл" if bool(options.get("timer_enabled", false)) else "Выкл"
	if role == "host":
		var connected: int = players.size()
		var all_ready: bool = connected >= 2
		for p in players:
			if typeof(p) == TYPE_DICTIONARY and not bool(p.get("host", false)) and not bool(p.get("ready", false)):
				all_ready = false
		if _start_button != null:
			_start_button.disabled = not all_ready
			_start_button.queue_redraw()
		var hint := ""
		if connected < 2:
			hint = "Нужно минимум 2 игрока"
		elif not all_ready:
			hint = "Ждём готовности гостей"
		_set_host_hint(hint)
		if _address_label != null:
			var addr := "Порт %d" % int(flow._port) if flow != null else ""
			if flow != null:
				var addrs = flow.get_local_addresses()
				if not addrs.is_empty():
					addr = "Подключение по IP: %s:%d" % [str(addrs[0]), int(flow._port)]
				var warning: String = flow.get_discovery_warning()
				if _warning_banner != null:
					if warning != "":
						if _warning_label != null:
							_warning_label.text = warning
						_warning_banner.visible = true
					else:
						_warning_banner.visible = false
			_address_label.text = addr
	else:
		var me := {}
		for p in players:
			if typeof(p) == TYPE_DICTIONARY and int(p.get("player_id", 0)) == local_id:
				me = p
		var is_ready := bool(me.get("ready", false))
		if _ready_button != null:
			_ready_button.text = "Не готов" if is_ready else "Готов"
			_ready_button.glyph_kind = "close" if is_ready else "check"
			UiKit.style_button(_ready_button, "secondary" if is_ready else "primary", 23)
			_ready_button.queue_redraw()
		if _guest_hint != null:
			_guest_hint.text = "Ты готов! Ждём остальных игроков." if is_ready else "Нажми «Готов», когда будешь на месте."
		if _address_label != null:
			_address_label.text = "Лобби хозяина: %s" % str(state.get("host_label", "Хозяин"))
		if _warning_banner != null:
			_warning_banner.visible = false
	_update_fruit_sequence()


func _update_fruit_sequence() -> void:
	if _fruit_panel == null or _fruit_view == null:
		return
	var sequence: Array = []
	if role == "host" and flow != null and flow.has_method("get_host_sequence"):
		sequence = flow.get_host_sequence()
	if role == "host" and typeof(sequence) == TYPE_ARRAY and sequence.size() == 6:
		_fruit_view.set_sequence(sequence)
		_fruit_panel.visible = true
	else:
		_fruit_view.set_sequence([])
		_fruit_panel.visible = false


func _set_host_hint(hint: String) -> void:
	if _hint_label != null:
		_hint_label.text = hint
	if _hint_row != null:
		_hint_row.visible = hint != ""


func _rebuild_player_rows(players: Array, local_id: int) -> void:
	for child in _players_box.get_children():
		_players_box.remove_child(child)
		child.queue_free()
	_player_labels.clear()
	_player_texts.clear()
	_player_rows.clear()
	var shown := 0
	for p in players:
		if typeof(p) != TYPE_DICTIONARY or shown >= 4:
			continue
		var row := _build_player_row(p, local_id)
		_players_box.add_child(row)
		shown += 1
	for i in range(shown, 4):
		_players_box.add_child(_build_empty_slot())


func _build_player_row(p: Dictionary, local_id: int) -> PanelContainer:
	var pid := int(p.get("player_id", 0))
	var label_text := str(p.get("label", "Игрок %d" % pid))
	var color_id := str(p.get("color", ""))
	var color_title := str(_palette_titles.get(color_id, color_id))
	var is_local := pid == local_id
	var is_host := bool(p.get("host", false))
	var is_ready := bool(p.get("ready", false))
	var status_text := "хозяин" if is_host else ("готов" if is_ready else "не готов")
	_player_texts[pid] = "%s%s — %s — %s" % ["▶ " if is_local else "", label_text, color_title, status_text]
	var row := UiKit.make_card(18, UiKit.SUN_PALE if is_local else UiKit.FIELD, UiKit.INK,
		4 if is_local else 3, 14.0, 8.0, Vector2(3.0, 3.0))
	row.name = "PlayerRow_%d" % pid
	row.custom_minimum_size = Vector2(0.0, 68.0)
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var line := HBoxContainer.new()
	line.name = "RowLine"
	line.add_theme_constant_override("separation", 10)
	line.alignment = BoxContainer.ALIGNMENT_BEGIN
	row.add_child(line)
	var marker := UiKit.make_label("▶" if is_local else "", 20, UiKit.CORAL, "bold")
	marker.custom_minimum_size = Vector2(24.0, 0.0)
	marker.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.add_child(marker)
	var fill: Color = _palette_colors.get(color_id, UiKit.CORAL)
	var swatch := TextureRect.new()
	swatch.name = "Swatch"
	swatch.texture = UiKit.make_swatch_texture(fill, 38, UiKit.INK)
	swatch.custom_minimum_size = Vector2(40.0, 40.0)
	swatch.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	swatch.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	swatch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	swatch.mouse_filter = Control.MOUSE_FILTER_IGNORE
	line.add_child(swatch)
	var name_column := VBoxContainer.new()
	name_column.name = "NameColumn"
	name_column.add_theme_constant_override("separation", 0)
	name_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_column.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.add_child(name_column)
	var name_label := UiKit.make_label(label_text, 23, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	name_label.name = "NameLabel"
	name_label.clip_text = true
	name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	name_label.tooltip_text = label_text
	name_label.mouse_filter = Control.MOUSE_FILTER_STOP
	name_column.add_child(name_label)
	var color_label := UiKit.make_label(color_title, 15, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT)
	color_label.name = "ColorLabel"
	name_column.add_child(color_label)
	_player_labels[pid] = name_label

	var badge_row := HBoxContainer.new()
	badge_row.name = "BadgeRow"
	badge_row.add_theme_constant_override("separation", 6)
	badge_row.alignment = BoxContainer.ALIGNMENT_END
	badge_row.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.add_child(badge_row)
	if is_local:
		badge_row.add_child(UiKit.make_badge("ВЫ", "coral", "", 13))
	if is_host:
		badge_row.add_child(UiKit.make_badge("ХОЗЯИН", "sun", "crown", 13))
		badge_row.add_child(UiKit.make_badge("В ЛОББИ", "light", "check", 13))
	elif is_ready:
		badge_row.add_child(UiKit.make_badge("ГОТОВ", "mint", "check", 13))
	else:
		badge_row.add_child(UiKit.make_badge("НЕ ГОТОВ", "violet_light", "timer", 13))
	_player_rows[pid] = row
	return row


func _build_empty_slot() -> PanelContainer:
	var row := UiKit.make_card(18, Color(UiKit.CARD_ALT.r, UiKit.CARD_ALT.g, UiKit.CARD_ALT.b, 0.62),
		UiKit.muted(UiKit.INK, 0.26), 2, 14.0, 8.0, Vector2.ZERO)
	row.name = "EmptySlot"
	row.custom_minimum_size = Vector2(0.0, 62.0)
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 10)
	line.alignment = BoxContainer.ALIGNMENT_BEGIN
	row.add_child(line)
	line.add_child(UiKit.make_icon_tile("paw", UiKit.CARD, UiKit.INK_SOFT, 38.0, 12))
	var waiting := UiKit.make_label("Ждём игрока…", 18, UiKit.INK_SOFT, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	waiting.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	waiting.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.add_child(waiting)
	var free_label := UiKit.make_label("свободный слот", 15, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_RIGHT)
	free_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.add_child(free_label)
	return row


func _set_badge_text(badge: PanelContainer, text: String) -> void:
	var label = badge.find_child("BadgeLabel", true, false)
	if label is Label:
		label.text = text


func gameplay() -> Dictionary:
	if app != null and app.has_method("get_gameplay"):
		return app.get_gameplay()
	if app != null and app.catalog != null:
		return app.catalog.load_gameplay()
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
	if _status_banner != null:
		_status_banner.visible = text != ""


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


func get_fruit_panel():
	return _fruit_panel


func get_fruit_sequence_view():
	return _fruit_view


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
	return str(_player_texts.get(player_id, ""))


func get_player_count() -> int:
	return _player_texts.size()


func get_state() -> Dictionary:
	return _state.duplicate(true)


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree() and not control.is_queued_for_deletion():
		control.grab_focus()
