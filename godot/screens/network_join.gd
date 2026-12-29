extends Control
## "Подключиться" — Stickerbook LAN browser. Discovered lobbies are bright
## cards on the left; manual IPv4:port entry is an equal partner on the right.
## No hostname resolution, no blocking; the original flow methods are intact.

const UiKit := preload("res://screens/ui_kit.gd")
const PlayerName := preload("res://net/player_name.gd")
const FruitSequenceViewScript := preload("res://screens/fruit_sequence_view.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const CARD_TOP := 166.0
const CARD_HEIGHT := 688.0
const LEFT_CARD_X := 60.0
const LEFT_CARD_WIDTH := 792.0
const RIGHT_CARD_X := 882.0
const RIGHT_CARD_WIDTH := 498.0
const GAME_BUTTON_HEIGHT := 76.0
const MAX_GAME_BUTTONS := 6
const EDIT_NAME_BUTTON_SIZE := Vector2(142, 46)

var app = null
var flow = null

var _status_text := ""
var _games: Array = []
var _game_buttons: Array = []
var _games_box: VBoxContainer = null
var _status_banner: PanelContainer = null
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
var _pairing_overlay: Control = null
var _pairing_view: HBoxContainer = null
var _pairing_host_label: Label = null
var _pairing_confirm_button: Button = null
var _pairing_cancel_button: Button = null
var _pairing_visible := false
var _pairing_sequence: Array = []


func _ready() -> void:
	_build()
	_refresh_player_name()
	if flow != null:
		if flow.has_signal("discovered_games_changed") and not flow.discovered_games_changed.is_connected(_on_games_changed):
			flow.discovered_games_changed.connect(_on_games_changed)
		if flow.has_signal("join_failed") and not flow.join_failed.is_connected(_on_join_failed):
			flow.join_failed.connect(_on_join_failed)
		if flow.has_signal("join_identity_ready") and not flow.join_identity_ready.is_connected(_on_join_identity_ready):
			flow.join_identity_ready.connect(_on_join_identity_ready)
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
		if flow.has_signal("join_identity_ready") and flow.join_identity_ready.is_connected(_on_join_identity_ready):
			flow.join_identity_ready.disconnect(_on_join_identity_ready)
		if flow.has_method("has_pending_join") and flow.has_pending_join():
			flow.cancel_join()
		if _browser_started:
			flow.stop_browser()


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	var gameplay: Dictionary = app.catalog.load_gameplay() if app != null else {}
	theme = UiKit.make_theme(gameplay)
	UiKit.add_background(self, gameplay, "cards")
	_build_header(gameplay)
	_build_discovery_card(gameplay)
	_build_manual_card(gameplay)
	_build_back_button(gameplay)
	_build_pairing_overlay(gameplay)
	_wire_focus()


func _build_header(gameplay: Dictionary) -> void:
	var icon := UiKit.make_icon_tile("network", UiKit.MINT, UiKit.INK, 64.0, 20)
	icon.position = Vector2(64, 38)
	add_child(icon)
	var title := UiKit.make_label("Подключиться к игре", 56, UiKit.INK, "display", HORIZONTAL_ALIGNMENT_LEFT)
	title.name = "Title"
	title.position = Vector2(146, 28)
	title.size = Vector2(740, 82)
	UiKit.add_outline(title, 9, UiKit.CARD)
	UiKit.add_shadow(title, Vector2(4, 5))
	add_child(title)
	var subtitle := UiKit.make_label(
		"Выбери лобби рядом или введи адрес друга", 20, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT
	)
	subtitle.position = Vector2(150, 108)
	subtitle.size = Vector2(700, 32)
	UiKit.add_outline(subtitle, 4, UiKit.CARD)
	add_child(subtitle)

	# Player profile sticker in the top-right corner.
	var profile := UiKit.make_card(22, UiKit.CARD, UiKit.INK, 4, 12.0, 10.0, Vector2(5.0, 5.0))
	profile.name = "PlayerProfileCard"
	profile.position = Vector2(900, 38)
	profile.size = Vector2(480, 76)
	add_child(profile)
	var row := HBoxContainer.new()
	row.name = "PlayerProfileRow"
	row.add_theme_constant_override("separation", 10)
	row.alignment = BoxContainer.ALIGNMENT_BEGIN
	profile.add_child(row)
	row.add_child(UiKit.make_icon_tile("paw", UiKit.SUN, UiKit.INK, 42.0, 13))
	_name_label = UiKit.make_label("", 20, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	_name_label.name = "PlayerNameLabel"
	_name_label.clip_text = true
	_name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_name_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(_name_label)
	_edit_name_button = UiKit.make_button("Изменить", gameplay, EDIT_NAME_BUTTON_SIZE, "secondary", "edit", 17)
	_edit_name_button.name = "EditNameButton"
	_edit_name_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_edit_name_button.pressed.connect(_on_edit_name_pressed)
	row.add_child(_edit_name_button)


func _build_discovery_card(gameplay: Dictionary) -> void:
	var card := UiKit.make_card(30, UiKit.CARD, UiKit.INK, 5, 24.0, 18.0, Vector2(8.0, 8.0))
	card.name = "DiscoveryCard"
	card.position = Vector2(LEFT_CARD_X, CARD_TOP)
	card.size = Vector2(LEFT_CARD_WIDTH, CARD_HEIGHT)
	add_child(card)

	var column := VBoxContainer.new()
	column.name = "DiscoveryColumn"
	column.add_theme_constant_override("separation", 8)
	card.add_child(column)

	var header := HBoxContainer.new()
	header.name = "DiscoveryHeader"
	header.add_theme_constant_override("separation", 10)
	header.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(header)
	header.add_child(UiKit.make_icon_tile("network", UiKit.MINT, UiKit.INK, 46.0, 14))
	_list_label = UiKit.make_label("Ищем лобби в локальной сети…", 25, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	_list_label.name = "ListLabel"
	_list_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_list_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	header.add_child(_list_label)
	header.add_child(UiKit.make_badge("LAN", "light", "network", 14))

	var subtitle := UiKit.make_label(
		"Список обновляется сам. Карточка лобби подключает сразу.", 17, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT
	)
	subtitle.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(subtitle)
	column.add_child(UiKit.make_divider(2.0, UiKit.muted(UiKit.INK, 0.11)))

	_games_box = VBoxContainer.new()
	_games_box.name = "GamesBox"
	_games_box.add_theme_constant_override("separation", 8)
	_games_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_games_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	column.add_child(_games_box)

	var footer := HBoxContainer.new()
	footer.name = "DiscoveryFooter"
	footer.add_theme_constant_override("separation", 8)
	footer.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(footer)
	var footer_icon := UiKit.make_glyph("info", UiKit.INK_SOFT, 18.0)
	footer_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	footer.add_child(footer_icon)
	var footer_label := UiKit.make_label(
		"Не нашёл друга? Введи его IP справа вручную.", 16, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT
	)
	footer_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	footer_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	footer.add_child(footer_label)


func _build_manual_card(gameplay: Dictionary) -> void:
	var card := UiKit.make_card(30, UiKit.CARD, UiKit.INK, 5, 22.0, 18.0, Vector2(8.0, 8.0))
	card.name = "ManualCard"
	card.position = Vector2(RIGHT_CARD_X, CARD_TOP)
	card.size = Vector2(RIGHT_CARD_WIDTH, CARD_HEIGHT)
	add_child(card)

	var column := VBoxContainer.new()
	column.name = "ManualColumn"
	column.add_theme_constant_override("separation", 8)
	card.add_child(column)

	var header := HBoxContainer.new()
	header.name = "ManualHeader"
	header.add_theme_constant_override("separation", 10)
	header.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(header)
	header.add_child(UiKit.make_icon_tile("edit", UiKit.VIOLET, UiKit.WHITE, 46.0, 14))
	var title := UiKit.make_label("Ввести адрес", 28, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	header.add_child(title)
	header.add_child(UiKit.make_badge("IPv4", "light", "", 14))

	var subtitle := UiKit.make_label(
		"Если лобби не нашлось — введи IP и порт вручную.", 17, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT
	)
	subtitle.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(subtitle)
	column.add_child(UiKit.make_divider(2.0, UiKit.muted(UiKit.INK, 0.11)))

	var ip_label := UiKit.make_label("IP-адрес", 18, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	column.add_child(ip_label)
	_ip_field = LineEdit.new()
	_ip_field.name = "IpField"
	_ip_field.placeholder_text = "192.168.1.10"
	_ip_field.text = "192.168.1.10"
	_ip_field.max_length = 15
	_ip_field.custom_minimum_size = Vector2(0.0, 56.0)
	_ip_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ip_field.add_theme_font_size_override("font_size", 24)
	UiKit.add_focus_ring(_ip_field)
	column.add_child(_ip_field)

	var port_label := UiKit.make_label("Порт", 18, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	column.add_child(port_label)
	_port_field = LineEdit.new()
	_port_field.name = "PortField"
	_port_field.text = "45454"
	_port_field.max_length = 5
	_port_field.custom_minimum_size = Vector2(0.0, 56.0)
	_port_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_port_field.add_theme_font_size_override("font_size", 24)
	UiKit.add_focus_ring(_port_field)
	column.add_child(_port_field)

	_connect_button = UiKit.make_button("Подключиться", gameplay, Vector2(0.0, 62.0), "primary", "network", 22)
	_connect_button.name = "ConnectButton"
	_connect_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_connect_button.pressed.connect(_on_connect_pressed)
	column.add_child(_connect_button)

	_status_banner = UiKit.make_banner("", "info", "info")
	_status_banner.name = "StatusBanner"
	_status_banner.visible = false
	column.add_child(_status_banner)
	_status_label = _status_banner.find_child("BannerLabel", true, false) as Label

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(spacer)

	var tip_row := HBoxContainer.new()
	tip_row.name = "ManualTipRow"
	tip_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(tip_row)
	tip_row.add_child(UiKit.make_pill(
		"Одна Wi‑Fi сеть и UDP 45454", "info", UiKit.CARD_ALT, UiKit.INK, 16, 15, 14.0, 7.0, false
	))

	var stickers := HBoxContainer.new()
	stickers.name = "JoinStickerRow"
	stickers.alignment = BoxContainer.ALIGNMENT_CENTER
	stickers.add_theme_constant_override("separation", 10)
	column.add_child(stickers)
	stickers.add_child(UiKit.make_icon_tile("star", UiKit.SUN, UiKit.INK, 40.0, 12))
	stickers.add_child(UiKit.make_icon_tile("paw", UiKit.MINT, UiKit.INK, 40.0, 12))
	stickers.add_child(UiKit.make_icon_tile("heart", UiKit.CORAL, UiKit.WHITE, 40.0, 12))


func _build_pairing_overlay(gameplay: Dictionary) -> void:
	_pairing_overlay = Control.new()
	_pairing_overlay.name = "PairingOverlay"
	_pairing_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	_pairing_overlay.visible = false
	add_child(_pairing_overlay)
	_pairing_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var scrim: ColorRect = UiKit.make_scrim()
	scrim.name = "PairingScrim"
	_pairing_overlay.add_child(scrim)
	scrim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var center := CenterContainer.new()
	center.name = "PairingCenter"
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pairing_overlay.add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var card := UiKit.make_card(30, UiKit.CARD, UiKit.INK, 5, 30.0, 26.0, Vector2(8.0, 8.0))
	card.name = "PairingCard"
	card.custom_minimum_size = Vector2(860, 0)
	center.add_child(card)
	var column := VBoxContainer.new()
	column.name = "PairingColumn"
	column.add_theme_constant_override("separation", 12)
	card.add_child(column)

	var title := UiKit.make_label(
		"Сверьте фрукты с экраном хозяина", 32, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_CENTER
	)
	title.name = "PairingTitle"
	title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(title)

	_pairing_host_label = UiKit.make_label("", 18, UiKit.INK_SOFT, "semi", HORIZONTAL_ALIGNMENT_CENTER)
	_pairing_host_label.name = "PairingHostLabel"
	_pairing_host_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(_pairing_host_label)

	_pairing_view = FruitSequenceViewScript.new()
	_pairing_view.name = "PairingFruitSequence"
	_pairing_view.set_icon_size(64.0)
	_pairing_view.alignment = BoxContainer.ALIGNMENT_CENTER
	_pairing_view.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	column.add_child(_pairing_view)

	var explain := UiKit.make_label(
		"На экране хозяина должны быть те же фрукты в том же порядке. " +
		"Если набор или порядок отличаются — не подключайтесь.",
		19, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT
	)
	explain.name = "PairingExplain"
	explain.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	explain.custom_minimum_size = Vector2(780, 0)
	column.add_child(explain)

	var warning := UiKit.make_label(
		"Сравните все шесть фруктов. Если сомневаетесь — нажмите «Отмена».",
		17, UiKit.INK_SOFT, "semi", HORIZONTAL_ALIGNMENT_CENTER
	)
	warning.name = "PairingWarning"
	warning.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(warning)

	var buttons := HBoxContainer.new()
	buttons.name = "PairingButtons"
	buttons.alignment = BoxContainer.ALIGNMENT_CENTER
	buttons.add_theme_constant_override("separation", 12)
	column.add_child(buttons)
	_pairing_confirm_button = UiKit.make_button(
		"Фрукты совпадают — подключиться", gameplay, Vector2(390, 64), "primary", "check", 21
	)
	_pairing_confirm_button.name = "PairingConfirmButton"
	_pairing_confirm_button.pressed.connect(_on_pairing_confirm_pressed)
	buttons.add_child(_pairing_confirm_button)
	_pairing_cancel_button = UiKit.make_button("Отмена", gameplay, Vector2(190, 64), "secondary", "close", 21)
	_pairing_cancel_button.name = "PairingCancelButton"
	_pairing_cancel_button.pressed.connect(_on_pairing_cancel_pressed)
	buttons.add_child(_pairing_cancel_button)


func _build_back_button(gameplay: Dictionary) -> void:
	_back_button = UiKit.make_button("Назад", gameplay, Vector2(280, 58), "secondary", "back", 22)
	_back_button.name = "BackButton"
	_back_button.position = Vector2(60, 870)
	_back_button.size = Vector2(280, 58)
	_back_button.pressed.connect(_on_back_pressed)
	add_child(_back_button)


func _wire_focus() -> void:
	var chain: Array = []
	if _edit_name_button != null:
		chain.append(_edit_name_button)
	for b in _game_buttons:
		if is_instance_valid(b):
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
	_game_buttons.clear()
	for child in _games_box.get_children():
		_games_box.remove_child(child)
		child.queue_free()
	var gameplay: Dictionary = app.catalog.load_gameplay() if app != null else {}
	var count := mini(_games.size(), MAX_GAME_BUTTONS)
	for i in count:
		var g = _games[i]
		if typeof(g) != TYPE_DICTIONARY:
			continue
		var timer_text := "таймер" if bool(g.get("timer_enabled", false)) else "без таймера"
		var host_label := str(g.get("host_label", "Хозяин"))
		var address := str(g.get("address", ""))
		var port := int(g.get("port", 45454))
		var text := "%s  •  %d/%d  •  %s\n%s:%d" % [
			host_label, int(g.get("players", 1)), int(g.get("max_players", 4)), timer_text,
			address, port,
		]
		var button := UiKit.make_button(text, gameplay, Vector2(0.0, GAME_BUTTON_HEIGHT), "secondary", "users", 18)
		button.name = "GameButton_%d" % i
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button.add_theme_constant_override("line_spacing", -2)
		button.disabled = _connecting
		var rec: Dictionary = g.duplicate(true)
		button.pressed.connect(func() -> void: _connect_to_game(rec))
		_games_box.add_child(button)
		_game_buttons.append(button)
	if count == 0:
		_games_box.add_child(_build_empty_state())
	if _list_label != null:
		if count == 0:
			_list_label.text = "Пока никого рядом — введите IP вручную"
		else:
			_list_label.text = "Найденные игры рядом (%d)" % count
	_wire_focus()


func _build_empty_state() -> PanelContainer:
	var panel := UiKit.make_card(24, UiKit.CARD_ALT, UiKit.muted(UiKit.INK, 0.22), 3, 24.0, 20.0, Vector2(4.0, 4.0))
	panel.name = "EmptyDiscovery"
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var column := VBoxContainer.new()
	column.name = "EmptyColumn"
	column.alignment = BoxContainer.ALIGNMENT_CENTER
	column.add_theme_constant_override("separation", 10)
	panel.add_child(column)
	var icons := HBoxContainer.new()
	icons.alignment = BoxContainer.ALIGNMENT_CENTER
	icons.add_theme_constant_override("separation", 10)
	column.add_child(icons)
	icons.add_child(UiKit.make_icon_tile("paw", UiKit.SUN, UiKit.INK, 64.0, 20))
	icons.add_child(UiKit.make_icon_tile("network", UiKit.MINT, UiKit.INK, 64.0, 20))
	icons.add_child(UiKit.make_icon_tile("sparkle", UiKit.VIOLET_LIGHT, UiKit.INK, 64.0, 20))
	var title := UiKit.make_label("Пока никого рядом", 30, UiKit.INK, "bold")
	title.name = "EmptyTitle"
	column.add_child(title)
	var text := UiKit.make_label(
		"Попроси друга создать лобби или введи IP справа — и ты уже в игре.", 20, UiKit.INK_SOFT, "regular"
	)
	text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	text.custom_minimum_size = Vector2(520.0, 0.0)
	column.add_child(text)
	var pill_row := HBoxContainer.new()
	pill_row.alignment = BoxContainer.ALIGNMENT_CENTER
	column.add_child(pill_row)
	pill_row.add_child(UiKit.make_pill(
		"Ручное подключение — в соседней карточке", "arrow_right", UiKit.CARD, UiKit.INK,
		16, 15, 14.0, 7.0, false
	))
	return panel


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
	_set_status("Подключение к %s:%d: получаем сертификат лобби…" % [ip, port])
	var preferred := "orange"
	if app != null and app.has_method("palette_id"):
		preferred = str(app.palette_id())
	var res: Dictionary = flow.begin_join(ip, port, preferred, _current_player_name())
	if not bool(res.get("ok", false)):
		_set_connecting(false)
		_set_status("Не удалось начать подключение: проверьте адрес, порт и firewall (UDP 45454 и 45455)")
		return false
	return true


func _connect_to_game(rec: Dictionary) -> void:
	if flow == null:
		return
	if _connecting:
		return
	_set_connecting(true)
	_set_status("Подключение к %s:%d: получаем сертификат лобби…" % [
		str(rec.get("address", "")), int(rec.get("port", 45454))
	])
	var preferred := "orange"
	if app != null and app.has_method("palette_id"):
		preferred = str(app.palette_id())
	var res: Dictionary = flow.begin_join(
		str(rec.get("address", "")),
		int(rec.get("port", 45454)),
		preferred,
		_current_player_name()
	)
	if not bool(res.get("ok", false)):
		_set_connecting(false)
		_set_status("Не удалось начать подключение: проверьте адрес, порт и firewall (UDP 45454 и 45455)")


func _on_join_identity_ready(sequence: Array, host_label: String, address: String, port: int) -> void:
	if not is_inside_tree():
		return
	_pairing_sequence = sequence.duplicate()
	if _pairing_view != null:
		_pairing_view.set_sequence(_pairing_sequence)
	if _pairing_host_label != null:
		var label := host_label if host_label != "" else "Хозяин"
		_pairing_host_label.text = "Хозяин: %s  •  %s:%d" % [label, address, port]
	_pairing_visible = true
	if _pairing_overlay != null:
		_pairing_overlay.visible = true
	_set_connecting(true)
	if _pairing_confirm_button != null:
		_pairing_confirm_button.disabled = false
	if _pairing_cancel_button != null:
		_pairing_cancel_button.disabled = false
	_set_status("Сверьте фрукты с экраном хозяина")
	call_deferred("_safe_grab_focus", _pairing_cancel_button)


func _hide_pairing() -> void:
	_pairing_visible = false
	if _pairing_overlay != null:
		_pairing_overlay.visible = false
	if _pairing_view != null:
		_pairing_view.set_sequence([])
	_pairing_sequence = []


func _on_pairing_confirm_pressed() -> void:
	if not _pairing_visible or flow == null:
		return
	if _pairing_confirm_button != null:
		_pairing_confirm_button.disabled = true
	if _pairing_cancel_button != null:
		_pairing_cancel_button.disabled = true
	var res: Dictionary = flow.confirm_join()
	if bool(res.get("ok", false)):
		_hide_pairing()
		_browser_started = false
		_set_connecting(true)
		_set_status("Устанавливаем защищённое соединение…")
		return
	_on_local_pairing_failure("Не удалось начать защищённое подключение. Попробуйте снова")


func _on_pairing_cancel_pressed() -> void:
	_cancel_pending_join()
	_set_status("Подключение отменено")


func _cancel_pending_join() -> void:
	if flow != null and flow.has_method("cancel_join"):
		flow.cancel_join()
	_hide_pairing()
	_set_connecting(false)
	_browser_started = false
	# If the first phase was cancelled, the browser is still alive; after a
	# failed confirmed attempt it must be recreated.
	_restart_browser_if_needed()
	call_deferred("_safe_grab_focus", _connect_button)


func _on_local_pairing_failure(text: String) -> void:
	_hide_pairing()
	_set_connecting(false)
	_browser_started = false
	_restart_browser_if_needed()
	_set_status(text)
	call_deferred("_safe_grab_focus", _connect_button)


func _restart_browser_if_needed() -> void:
	if flow == null or not is_inside_tree():
		return
	var active := false
	if flow.has_method("is_browser_active"):
		active = bool(flow.is_browser_active())
	elif _browser_started:
		active = true
	if active:
		_browser_started = true
		return
	if flow.has_method("start_browser"):
		var err: int = int(flow.start_browser())
		_browser_started = err == OK


func _set_connecting(connecting: bool) -> void:
	_connecting = connecting
	if _connect_button != null:
		_connect_button.disabled = connecting
		_connect_button.queue_redraw()
	for b in _game_buttons:
		if is_instance_valid(b):
			b.disabled = connecting
			b.queue_redraw()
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
	_name_label.tooltip_text = _name_label.text
	if _edit_name_button != null:
		_edit_name_button.disabled = _connecting or not _can_edit_name()
		_edit_name_button.queue_redraw()


func _current_player_name() -> String:
	var raw := ""
	if app != null:
		if app.has_method("get_player_name"):
			raw = str(app.get_player_name())
		elif typeof(app.get("preferences")) == TYPE_DICTIONARY:
			raw = str(app.preferences.get("player_name", ""))
	return PlayerName.validated_or(raw, "")


func _on_join_failed(code: String, message: String) -> void:
	_hide_pairing()
	if flow != null and flow.has_method("cancel_join"):
		flow.cancel_join()
	_set_connecting(false)
	_browser_started = false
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
		"identity_timeout", "identity_unavailable":
			text = "Не удалось получить сертификат лобби. Проверьте, что хозяин в лобби и UDP 45455 не закрыт firewall"
		"identity_invalid":
			text = "Хозяин прислал некорректный сертификат. Подключение отменено"
		"identity_send_failed":
			text = "Не удалось отправить запрос на подключение. Проверьте адрес, порт и firewall"
		"tls_handshake_failed", "connection_failed", "transport_error":
			text = "Не удалось установить защищённое соединение. Возможно, хозяин пересоздал лобби или у него старая версия. Попробуйте снова"
		"connection_refused", "connect_failed":
			text = "Не удалось подключиться: проверьте IP, порт, одну сеть и firewall (UDP 45454 и 45455)"
	_restart_browser_if_needed()
	_set_status(text)
	call_deferred("_safe_grab_focus", _connect_button)


func _on_back_pressed() -> void:
	var pending := _pairing_visible
	if _connecting and flow != null and flow.has_method("has_pending_join"):
		pending = pending or bool(flow.has_pending_join())
	if pending:
		_cancel_pending_join()
		_set_status("Подключение отменено")
		return
	if flow != null:
		flow.stop_browser()
	if app != null:
		app.open_preferences()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_on_back_pressed()


func _status_tone(text: String) -> String:
	if text.begins_with("Подключение"):
		return "info"
	for needle in ["Не удалось", "Введите", "Порт должен", "Несовместим", "заполнено",
			"уже начался", "не отвечает", "Ошибка"]:
		if text.find(needle) >= 0:
			return "error"
	return "info"


func _set_status(text: String) -> void:
	_status_text = text
	if _status_label != null:
		_status_label.text = text
	if _status_banner != null:
		UiKit.apply_banner(_status_banner, text, _status_tone(text) if text != "" else "info")
		_status_banner.visible = text != ""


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


func is_pairing_visible() -> bool:
	return _pairing_visible


func get_pairing_sequence_view():
	return _pairing_view


func get_pairing_sequence() -> Array:
	return _pairing_sequence.duplicate()


func get_pairing_host_label() -> Label:
	return _pairing_host_label


func get_pairing_confirm_button() -> Button:
	return _pairing_confirm_button


func get_pairing_cancel_button() -> Button:
	return _pairing_cancel_button


func get_list_label_text() -> String:
	return _list_label.text if _list_label != null else ""


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree():
		control.grab_focus()
