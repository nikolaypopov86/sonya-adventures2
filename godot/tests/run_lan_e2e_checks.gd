extends SceneTree
## End-to-end LAN integration: two App instances in one headless process, real
## ENet sockets on localhost, real Go sidecars (coop.* protocol v3), real
## NetworkWorld host simulation and guest replica, real screens.
##
## Flow: host creates lobby -> guest joins manually -> guest ready -> host
## starts -> both reach RUNNING with snapshots -> host pauses, guests see the
## overlay and snapshots stop -> host resumes -> both cats reach the exit ->
## next level loads on both sides -> host pauses and aborts the match ->
## both result screens arrive (cancelled, not a victory/defeat) -> guest acks
## -> host closes ENet but keeps the result table -> both return to the menu
## and the network flows are cleaned up.
##
## Run: godot --headless --path godot --script res://tests/run_lan_e2e_checks.gd

const LanSecurity := preload("res://net/lan_security.gd")

const PORT := 45917
const WATCHDOG_SECONDS := 120.0
const HOST_NAME := "Александра-Мария"  # exactly 16 characters, valid hyphenated name
const GUEST_NAME := "Д'Артаньян"       # valid apostrophe name

var _passed := 0
var _failed := 0
var _fail_messages: Array = []
var _host_app = null
var _guest_app = null


func _initialize() -> void:
	_run.call_deferred()


func _on_watchdog() -> void:
	print("FAIL: LAN e2e checks timed out after %.0f s" % WATCHDOG_SECONDS)
	_cleanup()
	quit(1)


func _check(cond: bool, message: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		_fail_messages.append(message)
		print("  FAILED: " + message)


func _check_eq(got, want, message: String) -> void:
	if typeof(got) == typeof(want) and got == want:
		_passed += 1
	else:
		_failed += 1
		_fail_messages.append("%s (got %s, want %s)" % [message, str(got), str(want)])
		print("  FAILED: %s (got %s, want %s)" % [message, str(got), str(want)])


func _wait_until(cond: Callable, timeout_sec: float = 5.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_sec * 1000.0)
	while Time.get_ticks_msec() < deadline:
		if bool(cond.call()):
			return true
		await create_timer(0.02).timeout
	return bool(cond.call())


func _enter_network_mode(app, mode: String, player_name: String) -> bool:
	if mode == "create":
		app.request_network_create()
	else:
		app.request_network_join()
	await process_frame
	await process_frame
	var dialog = app.get_player_name_dialog()
	if dialog == null or not dialog.is_dialog_open():
		return false
	dialog.get_name_field().text = player_name
	dialog.get_continue_button().pressed.emit()
	await process_frame
	await process_frame
	return app.get_player_name_dialog() == null


func _rows_contain(rows: Array, needle: String) -> bool:
	for row in rows:
		if str(row).find(needle) >= 0:
			return true
	return false


func _cleanup() -> void:
	for a in [_host_app, _guest_app]:
		if a != null and is_instance_valid(a):
			a.queue_free()
	_host_app = null
	_guest_app = null


func _run() -> void:
	var watchdog := create_timer(WATCHDOG_SECONDS, true, false, true)
	watchdog.timeout.connect(_on_watchdog)
	await process_frame
	var scene: PackedScene = load("res://main.tscn")
	_host_app = scene.instantiate()
	_host_app.name = "HostE2EApp"
	root.add_child(_host_app)
	_guest_app = scene.instantiate()
	_guest_app.name = "GuestE2EApp"
	root.add_child(_guest_app)
	await process_frame
	await process_frame

	# --- host creates the lobby through the real navigation path -----------
	_host_app.preferences["network_port"] = PORT
	_host_app.preferences["timer_enabled"] = false
	_host_app.preferences["hud_transparency"] = 0.5
	_guest_app.preferences["hud_transparency"] = 0.5
	var entered: bool = await _enter_network_mode(_host_app, "create", HOST_NAME)
	_check(entered, "e2e: host enters the name before the lobby is created")
	var ok: bool = await _wait_until(func() -> bool: return _host_app.get_screen_kind() == "lobby", 5.0)
	_check(ok, "e2e: host creates a lobby and sees the lobby screen")
	var host_flow = _host_app.network_flow
	_check(host_flow != null and host_flow.get_mode() == "host", "e2e: host owns a NetworkFlow in host mode")
	if host_flow == null:
		await _finish()
		return
	var first_host_cert: String = str(host_flow.get_host_identity_cert_pem())
	var first_host_sequence: Array = host_flow.get_host_sequence()
	_check(first_host_cert != "" and first_host_sequence.size() == 6,
		"e2e: host has an ephemeral identity and a six-fruit sequence")
	_check_eq(host_flow.get_phase(), "LOBBY", "e2e: host starts in LOBBY")
	_check_eq(host_flow.get_session().get_connected_count(), 1, "e2e: host alone in the lobby")
	_check_eq(str(host_flow._discovery_info().get("host_label", "")), HOST_NAME,
		"e2e: LAN discovery exposes the chosen host name")
	var host_initial = _host_app.get_current_screen()
	_check(host_initial != null and host_initial.has_method("get_start_button"), "e2e: lobby screen is shown to the host")
	_check(host_initial.get_start_button().disabled, "e2e: host cannot start alone")
	_check(str(host_initial.get_address_text()).find(":%d" % PORT) >= 0, "e2e: host sees the port for manual connection")
	_check(str(host_initial.get_player_row_text(1)).find(HOST_NAME) >= 0,
		"e2e: host lobby row uses the chosen host name")
	_check(host_initial.get_fruit_panel().visible, "e2e: host lobby shows the fruit confirmation block")
	_check_eq(host_initial.get_fruit_sequence_view().get_sequence(), first_host_sequence,
		"e2e: host lobby renders the sequence derived from the lobby certificate")
	_check_eq(host_initial.get_fruit_sequence_view().get_visible_icon_count(), 6,
		"e2e: host lobby renders six fruit icons")
	_check_eq(host_initial.get_fruit_sequence_view().get_accessibility_text(),
		"Фрукты для сверки: " + LanSecurity.sequence_names(first_host_sequence),
		"e2e: host fruit sequence is available to screen readers by fruit names")

	# --- guest opens the join screen and connects manually -----------------
	entered = await _enter_network_mode(_guest_app, "join", GUEST_NAME)
	_check(entered, "e2e: guest enters the name before the join screen opens")
	ok = await _wait_until(func() -> bool: return _guest_app.get_screen_kind() == "network_join", 5.0)
	_check(ok, "e2e: guest opens the join screen")
	var guest_flow = _guest_app.network_flow
	_check(guest_flow != null, "e2e: guest owns a NetworkFlow")
	if guest_flow == null:
		await _finish()
		return
	var join_screen = _guest_app.get_current_screen()
	_check(join_screen != null and join_screen.has_method("get_connect_button"),
		"e2e: the join screen is shown after the name prompt")
	_check_eq(str(join_screen.get_name_label().text), "Ваше имя: " + GUEST_NAME,
		"e2e: the join screen shows the chosen guest name")
	join_screen.get_ip_field().text = "127.0.0.1"
	join_screen.get_port_field().text = str(PORT)
	join_screen.get_connect_button().pressed.emit()
	_check(guest_flow.get_mode() == "guest", "e2e: guest flow switches to guest mode when connecting")
	ok = await _wait_until(func() -> bool: return join_screen.is_pairing_visible(), 6.0)
	_check(ok, "e2e: guest receives the lobby identity and waits for fruit confirmation")
	_check_eq(guest_flow.get_transport(), null, "e2e: guest has no ENet transport before confirmation")
	_check_eq(join_screen.get_pairing_sequence(), first_host_sequence,
		"e2e: host and guest see the same fruit sequence")
	_check_eq(join_screen.get_pairing_sequence_view().get_visible_icon_count(), 6,
		"e2e: guest pairing renders six fruit icons")
	_check_eq(join_screen.get_pairing_sequence_view().get_accessibility_text(),
		"Фрукты для сверки: " + LanSecurity.sequence_names(first_host_sequence),
		"e2e: guest fruit sequence is available by fruit names")
	join_screen.get_pairing_confirm_button().pressed.emit()
	await process_frame
	ok = await _wait_until(func() -> bool:
		return _guest_app.get_screen_kind() == "lobby" and guest_flow.get_session() != null \
			and guest_flow.get_session().get_local_player_id() == 2, 6.0)
	_check(ok, "e2e: guest completes the handshake and sees the lobby")
	_check_eq(host_flow.get_session().get_connected_count(), 2, "e2e: host sees two connected players")
	_check_eq(guest_flow.get_session().get_local_color(), "blue", "e2e: guest's preferred free colour is assigned")
	var host_lobby = _host_app.get_current_screen()
	ok = await _wait_until(func() -> bool: return host_lobby.get_player_count() == 2, 3.0)
	_check(ok, "e2e: host lobby screen lists the guest")
	_check(str(host_lobby.get_player_row_text(2)).find(GUEST_NAME) >= 0,
		"e2e: guest row uses the chosen name instead of Гость 2")
	_check(str(host_lobby.get_player_row_text(2)).find("Синяя") >= 0, "e2e: guest row shows the palette title")
	var guest_lobby = _guest_app.get_current_screen()
	_check(guest_lobby != null and guest_lobby.has_method("get_ready_button"), "e2e: guest sees the shared lobby screen")
	_check(not guest_lobby.get_fruit_panel().visible, "e2e: guest lobby does not show the host confirmation sequence")
	_check(str(guest_lobby.get_player_row_text(1)).find(HOST_NAME) >= 0,
		"e2e: guest sees the chosen host name in the lobby")
	_check(str(guest_lobby.get_player_row_text(2)).find("▶") >= 0 \
		and str(guest_lobby.get_player_row_text(2)).find(GUEST_NAME) >= 0,
		"e2e: guest's own lobby row is marked and uses the chosen name")
	_check(host_lobby.get_color_button("blue").disabled, "e2e: host cannot take the guest's palette")
	_check(not host_lobby.get_color_button("gold").disabled, "e2e: host can still pick a free palette")

	# --- ready + start through the lobby buttons ---------------------------
	guest_lobby.get_ready_button().pressed.emit()
	ok = await _wait_until(func() -> bool:
		for p in host_flow.get_lobby_state().get("players", []):
			if int(p.get("player_id", 0)) == 2:
				return bool(p.get("ready", false))
		return false, 3.0)
	_check(ok, "e2e: guest readiness reaches the host")
	ok = await _wait_until(func() -> bool: return not host_lobby.get_start_button().disabled, 3.0)
	_check(ok, "e2e: start button enables when both players are ready")
	host_lobby.get_start_button().pressed.emit()
	ok = await _wait_until(func() -> bool:
		return host_flow.get_phase() == "RUNNING" and guest_flow.get_phase() == "RUNNING" \
			and host_flow.get_world() != null and guest_flow.get_world() != null, 15.0)
	_check(ok, "e2e: both sides reach RUNNING (Go level.ready + load barrier)")
	if not ok:
		await _finish()
		return
	await create_timer(1.0).timeout
	var host_world = host_flow.get_world()
	var guest_world = guest_flow.get_world()
	_check_eq(host_world.level_number, 1, "e2e: host world is on level 1")
	_check_eq(guest_world.level_number, 1, "e2e: guest replica is on level 1")
	_check_eq(host_world.players.size(), 2, "e2e: host simulates two cats")
	_check_eq(guest_world.players.size(), 2, "e2e: guest replica has two cats")
	_check(absf(host_world.hud.get_panel_opacity() - 0.6) < 0.001 and absf(guest_world.hud.get_panel_opacity() - 0.6) < 0.001 \
		and absf(host_world.minimap.get_panel_opacity() - 0.6) < 0.001 and absf(guest_world.minimap.get_panel_opacity() - 0.6) < 0.001,
		"e2e: host/guest HUD and minimap inherit the 0.5 transparency preference (0.6 opacity)")
	_check(_guest_app.get_screen_kind() == "" and _guest_app.get_game_screen() != null and _guest_app.get_game_screen().get_world() == guest_world, "e2e: guest game screen shows the network world")
	_check(_host_app.get_game_screen() != null and _host_app.get_game_screen().get_world() == host_world, "e2e: host game screen shows the network world")
	_check(not guest_world._last_applied_snapshot.is_empty(), "e2e: guest receives snapshots")
	var gstats: Dictionary = guest_world.get_replica_stats()
	_check(int(gstats.get("latest_tick", 0)) > 0, "e2e: guest snapshot ticks advance")
	_check_eq(guest_world.hud.coop_mode, true, "e2e: guest HUD is cooperative")
	_check(guest_world.hud.get_coop_label_text(2).find("▶") >= 0, "e2e: guest HUD marks the local player")
	_check(guest_world.hud.get_coop_label_text(1).find(HOST_NAME) >= 0,
		"e2e: guest HUD lists the host by the chosen name")
	_check(guest_world.hud.get_coop_label_text(2).find(GUEST_NAME) >= 0,
		"e2e: guest HUD lists the local player by the chosen name")
	_check(host_world.hud.get_coop_label_text(2).find(GUEST_NAME) >= 0,
		"e2e: host HUD lists the guest by the chosen name")
	var host_tag = guest_world.get_player_node(1).get_node_or_null("NameTag")
	var guest_tag = guest_world.get_player_node(2).get_node_or_null("NameTag")
	_check(host_tag != null and str(host_tag.text).find(HOST_NAME) >= 0,
		"e2e: the host name tag shows the chosen name")
	_check(guest_tag != null and str(guest_tag.text).find(GUEST_NAME) >= 0 \
		and str(guest_tag.text).find("▶") >= 0,
		"e2e: the guest name tag shows the chosen name and local marker")
	_check(host_tag != null and host_tag.size.x >= 160.0,
		"e2e: name tags have room for a 16-character name")
	# The guest replica approaches the authoritative host pose (the cats have
	# settled on the floor after 1 s). Own cat has no interpolation delay, the
	# remote one has a small playout delay.
	var host_pos2: Vector2 = host_world.get_player_position(2)
	var guest_pos2: Vector2 = guest_world.get_player_position(2)
	_check(host_pos2.distance_to(guest_pos2) < 3.0, "e2e: guest local cat tracks the host-authoritative position (host %s guest %s)" % [str(host_pos2), str(guest_pos2)])

	# --- host pause: both overlays, snapshot stream stops -------------------
	var arrivals_before: int = int(guest_world.get_replica_stats().get("arrivals", 0))
	host_flow.host_pause()
	ok = await _wait_until(func() -> bool: return host_flow.get_phase() == "PAUSED" and guest_flow.get_phase() == "PAUSED", 4.0)
	_check(ok, "e2e: pause is confirmed by Go and reaches the guest")
	await process_frame
	await process_frame
	_check_eq(_host_app.get_screen_kind(), "network_pause", "e2e: host sees the pause overlay")
	_check_eq(_guest_app.get_screen_kind(), "network_pause", "e2e: guest sees the pause overlay")
	var host_pause = _host_app.get_current_screen()
	var guest_pause = _guest_app.get_current_screen()
	_check_eq(host_pause.get_title_text(), "Пауза", "e2e: host pause title")
	_check_eq(guest_pause.get_title_text(), "Игра приостановлена хозяином", "e2e: guest pause title")
	_check(guest_pause.get_resume_button() == null and guest_pause.get_abort_button() == null, "e2e: guest cannot control the shared pause")
	_check_eq(guest_world.get_overlay_text(), "Игра приостановлена хозяином", "e2e: world overlay shows the host pause")
	await create_timer(0.4).timeout
	var arrivals_paused: int = int(guest_world.get_replica_stats().get("arrivals", 0))
	_check(arrivals_paused - arrivals_before <= 3, "e2e: snapshot stream stops while paused (%d new)" % (arrivals_paused - arrivals_before))

	# --- host opens Settings from the paused overlay ------------------------
	_check(host_pause.get_settings_button() != null, "e2e: host pause has the Settings button")
	host_pause.get_settings_button().pressed.emit()
	await process_frame
	await process_frame
	var host_prefs = _host_app.get_current_screen()
	_check_eq(_host_app.get_screen_kind(), "preferences", "e2e: host opens Settings without leaving the match")
	_check_eq(host_flow.get_phase(), "PAUSED", "e2e: host Settings keeps the shared pause")
	_check_eq(_guest_app.get_screen_kind(), "network_pause", "e2e: guest still sees the host-paused overlay")
	_check(_host_app.audio.is_music_playing(), "e2e: network music keeps playing while host Settings is open")
	_check(_host_app.get_game_screen() != null and _host_app.get_game_screen().get_world() == host_world,
		"e2e: host network world stays attached under Settings")
	_check(host_prefs.is_network_context(), "e2e: host Settings is built in network context")
	var host_timer: CheckButton = host_prefs.get_timer_toggle()
	_check(host_timer.disabled and host_prefs.get_timer_hint_label() != null,
		"e2e: host timer toggle is disabled with an explanation")
	_check(host_prefs.get_palette_button("pink").disabled and host_prefs.get_network_create_button().disabled \
		and not host_prefs.get_network_port_field().editable,
		"e2e: host Settings locks palette, connection buttons and port")
	var timer_before := bool(_host_app.preferences.get("timer_enabled", false))
	host_timer.button_pressed = not timer_before
	host_timer.set_pressed_no_signal(timer_before)
	_host_app.set_timer_enabled(not timer_before)
	_check(bool(_host_app.preferences.get("timer_enabled", false)) == timer_before,
		"e2e: host timer preference cannot be changed while the LAN match is active")
	_check_eq(host_flow.get_phase(), "PAUSED", "e2e: timer attempt does not change the current match")
	_check(host_flow.get_rules() != null \
		and not bool(host_flow.get_rules().get_view().get("timer", {}).get("enabled", true)),
		"e2e: the current LAN match continues with its start-time timer")
	var palette_before := str(_host_app.preferences.get("cat_palette", ""))
	var port_before := int(_host_app.preferences.get("network_port", 0))
	host_prefs.get_palette_button("pink").pressed.emit()
	host_prefs.get_network_port_field().text_changed.emit("46002")
	_check_eq(str(_host_app.preferences.get("cat_palette", "")), palette_before,
		"e2e: host palette preference is unchanged by a programmatic press")
	_check_eq(int(_host_app.preferences.get("network_port", 0)), port_before,
		"e2e: host port preference is unchanged by a programmatic text change")
	# Allowed local settings apply immediately while the shared pause holds.
	host_prefs.get_hud_transparency_slider().value = 0.0
	host_prefs.get_music_slider().value = 0.3
	host_prefs.get_sound_slider().value = 0.4
	await process_frame
	_check(absf(host_world.hud.get_panel_opacity() - 1.0) < 0.001 \
		and absf(host_world.minimap.get_panel_opacity() - 1.0) < 0.001,
		"e2e: host HUD/minimap transparency applies immediately while paused")
	_check(absf(_host_app.audio.get_music_volume() - 0.3) < 0.001 \
		and absf(_host_app.audio.get_sound_volume() - 0.4) < 0.001,
		"e2e: host volume sliders apply immediately to the running audio service")
	_check(absf(guest_world.hud.get_panel_opacity() - 0.6) < 0.001,
		"e2e: host HUD preference is local and does not change the guest HUD")
	# Fullscreen/VSync still update preferences (headless-safe).
	host_prefs.get_fullscreen_toggle().button_pressed = false
	host_prefs.get_vsync_toggle().button_pressed = false
	_check(_host_app.preferences.get("fullscreen", true) == false \
		and _host_app.preferences.get("vsync", true) == false,
		"e2e: host fullscreen/VSync toggles remain active in network Settings")
	host_prefs.get_fullscreen_toggle().button_pressed = true
	host_prefs.get_vsync_toggle().button_pressed = true
	host_prefs.get_hud_transparency_slider().value = 0.5
	host_prefs.get_music_slider().value = 1.0
	host_prefs.get_sound_slider().value = 1.0
	await process_frame
	# Back returns to the host pause overlay, not the main menu.
	host_prefs.get_back_button().pressed.emit()
	await process_frame
	await process_frame
	_check_eq(_host_app.get_screen_kind(), "network_pause", "e2e: host Back from Settings returns to the pause overlay")
	_check_eq(_host_app.get_current_screen().get_title_text(), "Пауза", "e2e: returned host overlay is the shared pause")
	_check_eq(host_flow.get_phase(), "PAUSED", "e2e: returning from Settings keeps the match paused")
	_check_eq(guest_flow.get_phase(), "PAUSED", "e2e: guest stays paused after host Settings")
	_check_eq(host_flow.get_session().get_connected_count(), 2, "e2e: connection stays alive through host Settings")
	host_pause = _host_app.get_current_screen()

	# --- guest opens Settings while the host keeps the shared pause ---------
	_check(guest_pause.get_settings_button() != null, "e2e: host-paused guest overlay has Settings")
	guest_pause.get_settings_button().pressed.emit()
	await process_frame
	await process_frame
	var guest_prefs_paused = _guest_app.get_current_screen()
	_check_eq(_guest_app.get_screen_kind(), "preferences", "e2e: guest opens Settings from the host-paused overlay")
	_check_eq(guest_flow.get_phase(), "PAUSED", "e2e: guest Settings keeps the shared pause")
	_check(guest_prefs_paused.get_timer_toggle().disabled, "e2e: guest timer toggle is disabled in network Settings")
	guest_prefs_paused.get_hud_transparency_slider().value = 0.0
	await process_frame
	_check(absf(guest_world.hud.get_panel_opacity() - 1.0) < 0.001 \
		and absf(host_world.hud.get_panel_opacity() - 0.6) < 0.001,
		"e2e: guest HUD transparency applies locally without touching the host HUD")
	guest_prefs_paused.get_hud_transparency_slider().value = 0.5
	await process_frame
	var cancel_ev := InputEventAction.new()
	cancel_ev.action = "ui_cancel"
	cancel_ev.pressed = true
	guest_prefs_paused._unhandled_input(cancel_ev)
	await process_frame
	await process_frame
	_check_eq(_guest_app.get_screen_kind(), "network_pause", "e2e: guest Esc returns from Settings to the network overlay")
	_check_eq(_guest_app.get_current_screen().get_title_text(), "Игра приостановлена хозяином",
		"e2e: guest Back returns to the host-paused overlay")
	_check_eq(host_flow.get_phase(), "PAUSED", "e2e: host remains paused after guest Settings")
	_check_eq(host_flow.get_session().get_connected_count(), 2, "e2e: guest stays connected after local Settings")
	guest_pause = _guest_app.get_current_screen()

	# Keepalive: pausing for longer than the 5 s silence timeout must not drop
	# the guest (pings continue on the control channel).
	await create_timer(5.5).timeout
	_check_eq(host_flow.get_session().get_connected_count(), 2, "e2e: keepalive pings preserve the session during a long pause")
	_check_eq(guest_flow.get_phase(), "PAUSED", "e2e: guest stays paused after >5 s")
	# --- resume through the host overlay button ----------------------------
	host_pause.get_resume_button().pressed.emit()
	ok = await _wait_until(func() -> bool:
		return host_flow.get_phase() == "RUNNING" and guest_flow.get_phase() == "RUNNING" \
			and _host_app.get_screen_kind() == "" and _guest_app.get_screen_kind() == "", 4.0)
	_check(ok, "e2e: resume clears both pause overlays")
	await create_timer(0.4).timeout
	_check(int(guest_world.get_replica_stats().get("arrivals", 0)) > arrivals_paused, "e2e: snapshots resume after resume")

	# --- guest Settings over a running match: local overlay, input blocked ---
	_guest_app._on_network_back_requested()
	await process_frame
	await process_frame
	_check_eq(_guest_app.get_screen_kind(), "network_pause", "e2e: guest Esc opens the local leave dialog while running")
	var guest_leave = _guest_app.get_current_screen()
	_check_eq(guest_leave.get_title_text(), "Покинуть игру?", "e2e: guest running overlay asks whether to leave")
	_check(guest_leave.get_settings_button() != null, "e2e: guest leave dialog offers Settings")
	_check(_guest_app.input_router.is_blocked(), "e2e: gameplay input is blocked behind the guest leave dialog")
	guest_leave.get_settings_button().pressed.emit()
	await process_frame
	await process_frame
	var guest_prefs_run = _guest_app.get_current_screen()
	_check_eq(_guest_app.get_screen_kind(), "preferences", "e2e: guest opens Settings while the match is running")
	_check_eq(guest_flow.get_phase(), "RUNNING", "e2e: guest Settings does not pause the match")
	_check_eq(host_flow.get_phase(), "RUNNING", "e2e: host keeps running while the guest reads Settings")
	_check(guest_prefs_run.get_locked_hint_label() != null \
		and guest_prefs_run.get_locked_hint_label().text.find("Матч продолжается") >= 0,
		"e2e: guest Settings warns that the match continues")
	_check(_guest_app.input_router.is_blocked(), "e2e: gameplay input stays blocked while guest Settings is open")
	var arrivals_guest_settings := int(guest_world.get_replica_stats().get("arrivals", 0))
	Input.action_press(&"move_left")
	Input.action_press(&"jump_strong")
	var blocked_frame: Dictionary = _guest_app.input_router.consume()
	_check(blocked_frame["held"].is_empty() and blocked_frame["pressed"].is_empty(),
		"e2e: slider/game keys cannot reach the guest cat while Settings is open")
	Input.action_release(&"move_left")
	Input.action_release(&"jump_strong")
	await create_timer(0.3).timeout
	_check(int(guest_world.get_replica_stats().get("arrivals", 0)) > arrivals_guest_settings,
		"e2e: snapshots keep arriving while guest Settings is open")
	_check_eq(host_flow.get_session().get_connected_count(), 2,
		"e2e: guest stays connected while reading Settings in a running match")
	guest_prefs_run.get_back_button().pressed.emit()
	await process_frame
	await process_frame
	_check_eq(_guest_app.get_screen_kind(), "network_pause", "e2e: guest Back returns to the leave dialog while still running")
	_check_eq(_guest_app.get_current_screen().get_title_text(), "Покинуть игру?",
		"e2e: running match Back restores the leave dialog, not the pause")
	_check(_guest_app.input_router.is_blocked(), "e2e: input stays blocked behind the returned leave dialog")
	_guest_app.get_current_screen().get_stay_button().pressed.emit()
	await process_frame
	await process_frame
	_check_eq(_guest_app.get_screen_kind(), "", "e2e: Stay closes the leave dialog")
	_check(not _guest_app.input_router.is_blocked(), "e2e: gameplay input is released after Stay")
	Input.action_press(&"move_right")
	var live_frame: Dictionary = _guest_app.input_router.consume()
	_check(live_frame["held"].has(&"move_right") and live_frame["pressed"].has(&"move_right"),
		"e2e: guest gameplay input works again after closing the overlay")
	Input.action_release(&"move_right")
	_guest_app.input_router.consume()

	# --- host pause/resume while guest Settings is open ---------------------
	_guest_app._on_network_back_requested()
	await process_frame
	await process_frame
	_guest_app.get_current_screen().get_settings_button().pressed.emit()
	await process_frame
	await process_frame
	_check_eq(_guest_app.get_screen_kind(), "preferences", "e2e: guest reopens Settings over the running match")
	host_flow.host_pause()
	ok = await _wait_until(func() -> bool: return host_flow.get_phase() == "PAUSED" and guest_flow.get_phase() == "PAUSED", 4.0)
	_check(ok, "e2e: host pauses while guest Settings is open")
	await process_frame
	await process_frame
	_check_eq(_guest_app.get_screen_kind(), "preferences", "e2e: host pause does not replace guest Settings")
	_check_eq(_host_app.get_screen_kind(), "network_pause", "e2e: host sees the pause overlay")
	_guest_app.get_current_screen().get_back_button().pressed.emit()
	await process_frame
	await process_frame
	_check_eq(_guest_app.get_screen_kind(), "network_pause", "e2e: guest Back after host pause returns to the overlay")
	_check_eq(_guest_app.get_current_screen().get_title_text(), "Игра приостановлена хозяином",
		"e2e: guest Back follows the current PAUSED phase")
	_guest_app.get_current_screen().get_settings_button().pressed.emit()
	await process_frame
	await process_frame
	_check_eq(_guest_app.get_screen_kind(), "preferences", "e2e: guest Settings opens from the host-paused overlay")
	host_flow.host_resume()
	ok = await _wait_until(func() -> bool: return host_flow.get_phase() == "RUNNING" and guest_flow.get_phase() == "RUNNING", 4.0)
	_check(ok, "e2e: host resumes while guest Settings is open")
	await process_frame
	await process_frame
	_check_eq(_guest_app.get_screen_kind(), "preferences", "e2e: guest Settings survives the host resume")
	_check_eq(_host_app.get_screen_kind(), "", "e2e: host resume clears the host pause overlay")
	_guest_app.get_current_screen().get_back_button().pressed.emit()
	await process_frame
	await process_frame
	_check_eq(_guest_app.get_screen_kind(), "network_pause", "e2e: guest Back after resume returns to the leave dialog")
	_check_eq(_guest_app.get_current_screen().get_title_text(), "Покинуть игру?",
		"e2e: guest Back follows the current RUNNING phase")
	_guest_app.get_current_screen().get_stay_button().pressed.emit()
	await process_frame
	await process_frame
	_check_eq(_guest_app.get_screen_kind(), "", "e2e: guest returns to the running game after the pause round-trip")
	_check_eq(host_flow.get_phase(), "RUNNING", "e2e: match is running after the pause round-trip")

	# --- both cats reach the exit: next level loads through the barrier -----
	_guest_app._on_network_back_requested()
	await process_frame
	await process_frame
	_guest_app.get_current_screen().get_settings_button().pressed.emit()
	await process_frame
	await process_frame
	_check_eq(_guest_app.get_screen_kind(), "preferences", "e2e: guest opens Settings before the level transition")
	for pid in [1, 2]:
		var node = host_world.get_player_node(pid)
		node.position = Vector2(host_world._end_x + 1.0, host_world.spawn.y)
	ok = await _wait_until(func() -> bool:
		return host_flow.get_world() != null and host_flow.get_world().level_number == 2 \
			and host_flow.get_phase() == "RUNNING" \
			and guest_flow.get_world() != null and guest_flow.get_world().level_number == 2 \
			and guest_flow.get_phase() == "RUNNING", 15.0)
	_check(ok, "e2e: exit quorum loads level 2 on both sides")
	if ok:
		await create_timer(0.6).timeout
		var hw2 = host_flow.get_world()
		var gw2 = guest_flow.get_world()
		_check_eq(hw2.level_number, 2, "e2e: host rebuilt the world for level 2")
		_check_eq(gw2.level_number, 2, "e2e: guest rebuilt the replica for level 2")
		_check_eq(hw2.players.size(), 2, "e2e: level 2 has both cats on the host")
		_check_eq(gw2.players.size(), 2, "e2e: level 2 has both cats on the guest")
		_check(int(host_flow.get_generation()) > 1, "e2e: generation incremented for the new level")
		_check(int(guest_flow.get_generation()) == int(host_flow.get_generation()), "e2e: both sides share the new generation")
		_check(guest_flow.get_world().hud.get_coop_row(1) != null, "e2e: guest HUD rebuilt for level 2")
		_check(guest_flow.get_world().hud.get_coop_label_text(1).find(HOST_NAME) >= 0 \
			and host_flow.get_world().hud.get_coop_label_text(2).find(GUEST_NAME) >= 0,
			"e2e: chosen names survive the level transition")
		_check(not guest_flow.get_world()._last_applied_snapshot.is_empty(), "e2e: guest receives level 2 snapshots")
		_check(_guest_app.get_game_screen() != null and _guest_app.get_game_screen().get_world() == gw2, "e2e: guest game screen re-attached the level 2 world")
		_check(_host_app.get_game_screen() != null and _host_app.get_game_screen().get_world() == hw2, "e2e: host game screen re-attached the level 2 world")
		_check_eq(_guest_app.get_screen_kind(), "preferences",
			"e2e: guest Settings survives the level transition")
		_check_eq(guest_flow.get_phase(), "RUNNING", "e2e: level 2 runs while guest Settings stays open")
		_check(_guest_app.input_router.is_blocked(), "e2e: gameplay input stays blocked after the level rebuild")

	# --- pause + abort: cancelled result on both, acks, host keeps the table
	host_flow.host_pause()
	ok = await _wait_until(func() -> bool: return host_flow.get_phase() == "PAUSED" and guest_flow.get_phase() == "PAUSED", 4.0)
	_check(ok, "e2e: second pause before abort")
	await process_frame
	await process_frame
	_check_eq(_guest_app.get_screen_kind(), "preferences",
		"e2e: guest Settings remains open when the host pauses for abort")
	var pause2 = _host_app.get_current_screen()
	_check(pause2 != null and pause2.has_method("get_abort_button"), "e2e: host pause overlay has the abort button")
	if pause2 != null and pause2.has_method("get_abort_button"):
		pause2.get_abort_button().pressed.emit()
	ok = await _wait_until(func() -> bool: return _guest_app.get_screen_kind() == "result" and _host_app.get_screen_kind() == "result", 6.0)
	_check(ok, "e2e: match_cancelled shows the result screen on both sides")
	if ok:
		var guest_result = _guest_app.get_current_screen()
		var host_result = _host_app.get_current_screen()
		_check_eq(guest_result.get_heading_text(), "Матч прерван хозяином", "e2e: guest cancelled heading")
		_check_eq(host_result.get_heading_text(), "Матч прерван хозяином", "e2e: host cancelled heading")
		_check_eq(guest_result.get_coop_rows().size(), 2, "e2e: guest result table lists all players")
		_check_eq(host_result.get_coop_rows().size(), 2, "e2e: host result table lists all players")
		_check_eq(_guest_app.get_screen_kind(), "result",
			"e2e: match end replaces guest Settings with the result screen")
		_check(not _guest_app.input_router.is_blocked(), "e2e: input gate is released when the match ends")
		_check_eq(_guest_app._preferences_origin, "menu",
			"e2e: network Settings context is cleared on the result")
		_check(_rows_contain(guest_result.get_coop_rows(), GUEST_NAME) \
			and _rows_contain(guest_result.get_coop_rows(), HOST_NAME),
			"e2e: guest result table shows both chosen names")
		_check(_rows_contain(host_result.get_coop_rows(), GUEST_NAME) \
			and _rows_contain(host_result.get_coop_rows(), HOST_NAME),
			"e2e: host result table shows both chosen names")
		_check(not str(guest_result.get_heading_text()).find("Ура") >= 0, "e2e: cancellation is not a victory")
		_check(str(guest_result.get_reason_text()).find("жизн") < 0, "e2e: cancellation is not a defeat")
		# Host waits for the guest's result_ack, then closes ENet while the
		# result screen stays.
		ok = await _wait_until(func() -> bool: return host_flow.get_phase() == "CLOSED" or host_flow.get_transport() == null, 5.0)
		_check(ok, "e2e: host closes ENet after the result ack")
		await create_timer(0.3).timeout
		_check_eq(_host_app.get_screen_kind(), "result", "e2e: host keeps the result table after closing ENet")
		_check_eq(_guest_app.get_screen_kind(), "result", "e2e: guest keeps the result after host closes ENet")
		_check_eq(guest_flow.get_phase(), "FINISHED", "e2e: guest stays in the absorbing finished state")
		# Return to the menu from the result screens.
		guest_result.get_menu_button().pressed.emit()
		await process_frame
		await process_frame
		_check_eq(_guest_app.get_screen_kind(), "menu", "e2e: guest returns to the menu from the result")
		_check(_guest_app.network_flow == null, "e2e: guest network flow is cleaned up on leaving")
		host_result.get_menu_button().pressed.emit()
		await process_frame
		await process_frame
		_check_eq(_host_app.get_screen_kind(), "menu", "e2e: host returns to the menu from the result")
		_check(_host_app.network_flow == null, "e2e: host network flow is cleaned up on leaving")
		# The same host port can be bound again: no listener or sidecar leaks
		# after the match/lobby was closed.
		entered = await _enter_network_mode(_host_app, "create", HOST_NAME)
		_check(entered, "e2e: the name dialog is asked again for the fresh lobby")
		ok = await _wait_until(func() -> bool: return _host_app.get_screen_kind() == "lobby", 4.0)
		_check(ok, "e2e: the same port can be reused for a new lobby (sockets released)")
		if ok:
			var fresh_flow = _host_app.network_flow
			_check(fresh_flow != null and fresh_flow.get_host_identity_cert_pem() != first_host_cert,
				"e2e: a new lobby gets a new ephemeral certificate")
			_check(fresh_flow != null and fresh_flow.get_host_sequence() != first_host_sequence,
				"e2e: a new lobby gets a newly derived fruit sequence")
			_host_app.open_main_menu()
			await process_frame
			await process_frame
			_check_eq(_host_app.get_screen_kind(), "menu", "e2e: abandoning the fresh lobby returns to the menu")
			_check(_host_app.network_flow == null, "e2e: the fresh lobby is cleaned up on leaving")
		# Solo mode still starts after the network game (sidecar restart path).
		_host_app.start_new_solo_game("Соня")
		ok = await _wait_until(func() -> bool:
			return _host_app.get_active_world() != null and _host_app.get_last_status() == "running", 10.0)
		_check(ok, "e2e: solo game starts after a network match (Go sidecar restart)")
		_host_app.open_main_menu()
		await process_frame
	await _finish()


func _finish() -> void:
	var hf = _host_app.network_flow if _host_app != null and is_instance_valid(_host_app) else null
	var gf = _guest_app.network_flow if _guest_app != null and is_instance_valid(_guest_app) else null
	if hf != null and is_instance_valid(hf):
		hf.shutdown()
	if gf != null and is_instance_valid(gf):
		gf.shutdown()
	_cleanup()
	await process_frame
	await process_frame
	print("=== LAN e2e checks: %d passed, %d failed ===" % [_passed, _failed])
	if _failed > 0:
		for m in _fail_messages:
			print("  FAILED: " + m)
		quit(1)
	else:
		quit(0)
