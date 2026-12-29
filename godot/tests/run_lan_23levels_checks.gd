extends SceneTree
## Test-only accelerated LAN playthrough of all 23 levels (plan §10.3):
## two App instances in one headless process, real ENet on localhost, real Go
## sidecars (coop.* v2), real NetworkWorld host simulation and guest replica.
## The driver only teleports the host's cats to the exit of the current level;
## everything else (exit facts -> Go quorum -> generation++ -> load_level
## barrier -> host/guest world rebuild -> level.ready -> running -> snapshots)
## is the production network cycle. The driver lives only in tests and is not
## part of the release build. A full manual 23-level playthrough stays in the
## M7 release gate.
##
## Run: godot --headless --path godot --script res://tests/run_lan_23levels_checks.gd

const NetProtocol := preload("res://net/net_protocol.gd")
const PORT := 45931
const WATCHDOG_SECONDS := 180.0
const LEVEL_COUNT := 23
const HOST_NAME := "Хозяйка"
const GUEST_NAME := "Гостья"

var _passed := 0
var _failed := 0
var _fail_messages: Array = []
var _host_app = null
var _guest_app = null


func _initialize() -> void:
	_run.call_deferred()


func _on_watchdog() -> void:
	print("FAIL: LAN 23-level checks timed out after %.0f s" % WATCHDOG_SECONDS)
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


func _wait_until(cond: Callable, timeout_sec: float = 10.0) -> bool:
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


func _cleanup() -> void:
	for a in [_host_app, _guest_app]:
		if a != null and is_instance_valid(a):
			a.network_flow = null
			a.queue_free()
	_host_app = null
	_guest_app = null


func _run() -> void:
	var watchdog := create_timer(WATCHDOG_SECONDS, true, false, true)
	watchdog.timeout.connect(_on_watchdog)
	await process_frame
	var scene: PackedScene = load("res://main.tscn")
	_host_app = scene.instantiate()
	root.add_child(_host_app)
	_guest_app = scene.instantiate()
	root.add_child(_guest_app)
	await process_frame
	await process_frame

	_host_app.preferences["network_port"] = PORT
	_host_app.preferences["timer_enabled"] = false
	var entered: bool = await _enter_network_mode(_host_app, "create", HOST_NAME)
	_check(entered, "23lvl: host enters a name before creating the lobby")
	var ok: bool = await _wait_until(func() -> bool: return _host_app.get_screen_kind() == "lobby", 5.0)
	_check(ok, "23lvl: host creates lobby")
	var host_flow = _host_app.network_flow
	if host_flow == null or not ok:
		await _finish()
		return
	entered = await _enter_network_mode(_guest_app, "join", GUEST_NAME)
	_check(entered, "23lvl: guest enters a name before opening the join screen")
	ok = await _wait_until(func() -> bool: return _guest_app.get_screen_kind() == "network_join", 5.0)
	_check(ok, "23lvl: guest opens join screen")
	if not ok:
		await _finish()
		return
	var guest_flow = _guest_app.network_flow
	var join_screen = _guest_app.get_current_screen()
	join_screen.get_ip_field().text = "127.0.0.1"
	join_screen.get_port_field().text = str(PORT)
	join_screen.get_connect_button().pressed.emit()
	_check(guest_flow.get_mode() == "guest", "23lvl: guest starts connecting from the join screen")
	ok = await _wait_until(func() -> bool: return join_screen.is_pairing_visible(), 6.0)
	_check(ok, "23lvl: guest receives the lobby certificate and sees fruit confirmation")
	if not ok:
		await _finish()
		return
	join_screen.get_pairing_confirm_button().pressed.emit()
	ok = await _wait_until(func() -> bool:
		return _guest_app.get_screen_kind() == "lobby" and guest_flow.get_session() != null \
			and guest_flow.get_session().get_local_player_id() == 2, 6.0)
	_check(ok, "23lvl: guest joins the lobby")
	if not ok:
		await _finish()
		return
	_check(str(_host_app.get_current_screen().get_player_row_text(2)).find(GUEST_NAME) >= 0,
		"23lvl: host lobby shows the guest's chosen name")
	_check(str(_guest_app.get_current_screen().get_player_row_text(1)).find(HOST_NAME) >= 0,
		"23lvl: guest lobby shows the host's chosen name")
	_guest_app.get_current_screen().get_ready_button().pressed.emit()
	ok = await _wait_until(func() -> bool:
		for p in host_flow.get_lobby_state().get("players", []):
			if int(p.get("player_id", 0)) == 2:
				return bool(p.get("ready", false))
		return false, 4.0)
	_check(ok, "23lvl: host sees the guest ready")
	if not ok:
		await _finish()
		return
	_host_app.get_current_screen().get_start_button().pressed.emit()
	ok = await _wait_until(func() -> bool:
		return host_flow.get_phase() == "RUNNING" and guest_flow.get_phase() == "RUNNING" \
			and host_flow.get_world() != null and guest_flow.get_world() != null, 15.0)
	_check(ok, "23lvl: level 1 starts")
	if not ok:
		await _finish()
		return
	_check(host_flow.get_world().level_number == 1 and guest_flow.get_world().level_number == 1, "23lvl: both sides start on level 1")

	for level in range(1, LEVEL_COUNT + 1):
		ok = await _wait_until(func() -> bool:
			return host_flow.get_phase() == "RUNNING" and guest_flow.get_phase() == "RUNNING" \
				and host_flow.get_world() != null and guest_flow.get_world() != null \
				and host_flow.get_world().level_number == level and guest_flow.get_world().level_number == level, 12.0)
		if not ok:
			_check(false, "23lvl: both sides are RUNNING on level %d (host %s/%s guest %s/%s)" % [
				level, str(host_flow.get_world().level_number if host_flow.get_world() != null else -1),
				str(host_flow.get_phase()),
				str(guest_flow.get_world().level_number if guest_flow.get_world() != null else -1),
				str(guest_flow.get_phase())])
			break
		_check(true, "")
		var host_world = host_flow.get_world()
		_check(host_world.players.size() == 2, "23lvl: level %d has two cats on the host" % level)
		_check(guest_flow.get_world().players.size() == 2, "23lvl: level %d has two cats on the guest" % level)
		_check(int(host_flow.get_generation()) == level, "23lvl: level %d has generation %d (got %d)" % [level, level, host_flow.get_generation()])
		_check(int(guest_flow.get_generation()) == level, "23lvl: guest generation matches on level %d" % level)
		# Let at least one snapshot of this level reach the guest.
		ok = await _wait_until(func() -> bool:
			return not guest_flow.get_world()._last_applied_snapshot.is_empty() \
				and NetProtocol.as_int(guest_flow.get_world()._last_applied_snapshot.get("generation", -1), -1) == level \
				and int(guest_flow.get_world().get_replica_stats().get("latest_tick", 0)) >= 2, 3.0)
		_check(ok, "23lvl: guest receives snapshots of level %d" % level)
		_check(guest_flow.get_world().hud.get_coop_row(1) != null and guest_flow.get_world().hud.get_coop_row(2) != null, "23lvl: guest HUD has both players on level %d" % level)
		_check(not str(guest_flow.get_world().hud.get_coop_label_text(2)).find("выбыл") >= 0, "23lvl: guest player is active at the start of level %d" % level)
		# Test-only acceleration: put both host cats at the exit of this level
		# (also on level 23, so the last level completes with victory).
		for pid in [1, 2]:
			var node = host_world.get_player_node(pid)
			node.position = Vector2(host_world._end_x + 1.0, host_world.spawn.y)
		if level == LEVEL_COUNT:
			break
		# Wait for the next level's world on both sides (the old world is freed
		# and replaced during the generation barrier). Capture the instance id,
		# not the old node: a freed object cannot be a lambda capture.
		var old_world_id: int = host_world.get_instance_id()
		ok = await _wait_until(func() -> bool:
			return host_flow.get_world() != null and host_flow.get_world().get_instance_id() != old_world_id \
				and host_flow.get_world().level_number == level + 1 \
				and guest_flow.get_world() != null and guest_flow.get_world().level_number == level + 1 \
				and host_flow.get_phase() == "RUNNING" and guest_flow.get_phase() == "RUNNING", 12.0)
		_check(ok, "23lvl: exit quorum on level %d loads level %d on both sides" % [level, level + 1])
		if not ok:
			break

	# Level 23 was completed: Go returns victory, the host sends match_ended
	# and both result screens appear without a defeat.
	if _failed == 0:
		ok = await _wait_until(func() -> bool:
			return _host_app.get_screen_kind() == "result" and _guest_app.get_screen_kind() == "result", 8.0)
		_check(ok, "23lvl: victory shows the result screen on both sides")
		if ok:
			var host_result = _host_app.get_current_screen()
			var guest_result = _guest_app.get_current_screen()
			_check(str(host_result.get_heading_text()).find("пройдены") >= 0, "23lvl: host sees the victory heading")
			_check(str(guest_result.get_heading_text()).find("пройдены") >= 0, "23lvl: guest sees the victory heading")
			_check(not str(host_result.get_heading_text()).find("прерван") >= 0, "23lvl: victory is not a cancellation")
			_check_eq(guest_result.get_coop_rows().size(), 2, "23lvl: guest result table has both players")
			ok = await _wait_until(func() -> bool: return host_flow.get_phase() == "CLOSED" or host_flow.get_transport() == null, 5.0)
			_check(ok, "23lvl: host closes ENet after the final ack")
			await create_timer(0.3).timeout
			_check(_host_app.get_screen_kind() == "result" and _guest_app.get_screen_kind() == "result", "23lvl: both result screens stay after ENet closes")
			_guest_app.get_current_screen().get_menu_button().pressed.emit()
			await process_frame
			await process_frame
			_host_app.get_current_screen().get_menu_button().pressed.emit()
			await process_frame
			await process_frame
			_check(_guest_app.get_screen_kind() == "menu" and _host_app.get_screen_kind() == "menu", "23lvl: both players return to the menu")
	await _finish()


func _finish() -> void:
	for a in [_host_app, _guest_app]:
		if a != null and is_instance_valid(a) and a.network_flow != null and is_instance_valid(a.network_flow):
			a.network_flow.shutdown()
	await process_frame
	_cleanup()
	await process_frame
	await process_frame
	print("=== LAN 23-level checks: %d passed, %d failed ===" % [_passed, _failed])
	if _failed > 0:
		for m in _fail_messages:
			print("  FAILED: " + m)
		quit(1)
	else:
		quit(0)
