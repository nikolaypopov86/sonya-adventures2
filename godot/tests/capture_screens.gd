extends SceneTree
## Captures reference screenshots of the Godot client (requires a display; not headless).
##
## Run:
##   godot --windowed --resolution 1440x960 --path godot --script res://tests/capture_screens.gd
##
## The screenshots are written to docs/screenshots/ next to the godot/ directory.

const MAIN_SCENE := "res://main.tscn"
const WATCHDOG_SECONDS := 180.0
const NETWORK_PORT := 45918
const CAPTURE_SIZE := Vector2i(1440, 960)

var _app: Node = null
var _guest_app: Node = null
var _out_dir := ""


func _initialize() -> void:
	_run.call_deferred()


func _on_watchdog() -> void:
	print("FAIL: screenshot capture timed out")
	quit(1)


func _destination_dir() -> String:
	var root_dir := ProjectSettings.globalize_path("res://").simplify_path()
	var parent := root_dir.get_base_dir()
	var dir := parent.path_join("docs").path_join("screenshots")
	DirAccess.make_dir_recursive_absolute(dir)
	return dir


func _capture(file_name: String) -> void:
	await process_frame
	await process_frame
	await RenderingServer.frame_post_draw
	var image: Image = root.get_texture().get_image()
	# HiDPI displays can render the same logical 1440x960 viewport at 2x.
	# Reference screenshots are always stored at the logical canvas size.
	if image.get_size() != CAPTURE_SIZE:
		image.resize(CAPTURE_SIZE.x, CAPTURE_SIZE.y, Image.INTERPOLATE_LANCZOS)
	var path := _out_dir.path_join(file_name)
	var err := image.save_png(path)
	print("capture %s -> %s (%dx%d) err=%d" % [file_name, path, image.get_width(), image.get_height(), err])


func _wait(seconds: float) -> void:
	await create_timer(seconds, true, false, true).timeout


func _wait_until(predicate: Callable, timeout_s: float) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while Time.get_ticks_msec() < deadline:
		if bool(predicate.call()):
			return true
		await process_frame
	return false


func _run() -> void:
	var watchdog := create_timer(WATCHDOG_SECONDS, true, false, true)
	watchdog.timeout.connect(_on_watchdog)
	_out_dir = _destination_dir()
	print("screenshots dir: ", _out_dir)
	await process_frame

	var packed: PackedScene = load(MAIN_SCENE)
	_app = packed.instantiate()
	root.add_child(_app)
	await _wait(0.5)
	await _capture("01_main_menu.png")

	# --- gameplay: level 1 ---
	_app.start_new_game()
	var running := await _wait_until(func() -> bool:
		return _app.get_last_status() == "running" and _app.get_active_world() != null, 15.0)
	if not running:
		print("FAIL: new game did not reach running")
		await _finish(1)
		return
	await _wait(0.8)
	var world: Node = _app.get_active_world()
	await _capture("02_gameplay_level1.png")

	world.minimap.set_open(true)
	await _wait(0.2)
	await _capture("03_gameplay_minimap.png")
	world.minimap.set_open(false)

	# Collect a few coins to show a non-zero HUD.
	var collected := 0
	for coin in world.coins:
		if collected >= 3:
			break
		if coin != null and is_instance_valid(coin) and not bool(coin.get("collected")):
			world.player.velocity = Vector2.ZERO
			world.player.position = coin.position
			await _wait(0.15)
			collected += 1
	await _wait(0.2)
	await _capture("04_gameplay_score.png")

	# --- pause -> menu with Continue ---
	_app.get_game_screen().back_requested.emit()
	await _wait_until(func() -> bool:
		return _app.get_screen_kind() == "menu" and _app.has_paused_run(), 5.0)
	await _wait(0.2)
	await _capture("05_main_menu_continue.png")

	# --- preferences ---
	_app.open_preferences()
	await _wait_until(func() -> bool: return _app.get_screen_kind() == "preferences", 3.0)
	await _wait(0.2)
	await _capture("06_preferences.png")
	# Focused switch: the focus ring must follow the capsule, not draw a square
	# frame around the control.
	var prefs_for_focus = _app.get_current_screen()
	if prefs_for_focus != null and prefs_for_focus.has_method("get_timer_toggle"):
		prefs_for_focus.get_timer_toggle().grab_focus()
		await _wait(0.2)
		await _capture("18_preferences_toggle_focus.png")
	_app.get_current_screen().get_back_button().pressed.emit()
	await _wait_until(func() -> bool: return _app.get_screen_kind() == "menu", 3.0)

	# --- game over screen: resume, then lose all lives ---
	_app.continue_game()
	await _wait_until(func() -> bool:
		return _app.get_last_status() == "running" and _app.get_active_world() == world, 5.0)
	await _wait(0.2)
	var lives: int = int(_app.get_last_view().get("lives", 0))
	for i in lives:
		if not is_instance_valid(world):
			break
		world.player.velocity = Vector2.ZERO
		world.player.position = Vector2(float(world.level["spawn"]["x"]), float(world.level["fall_y"]) + 40.0)
		await _wait(0.35)
	await _wait_until(func() -> bool:
		return _app.get_last_status() == "game_over" and _app.get_screen_kind() == "result", 5.0)
	await _wait(0.3)
	await _capture("07_game_over.png")
	if _app.get_current_screen() != null and _app.get_screen_kind() == "result":
		_app.get_current_screen().get_menu_button().pressed.emit()
	await _wait_until(func() -> bool: return _app.get_screen_kind() == "menu", 3.0)

	# --- level 2 gameplay (different tileset/biome) ---
	_app.start_new_game()
	await _wait_until(func() -> bool:
		return _app.get_last_status() == "running" and _app.get_active_world() != null, 15.0)
	if _app.get_active_world() != null:
		world = _app.get_active_world()
		world.player.velocity = Vector2.ZERO
		world.player.position = Vector2(float(world.level["end_x"]) + 3.0, float(world.level["spawn"]["y"]))
		await _wait_until(func() -> bool:
			var w = _app.get_active_world()
			return w != null and int(w.level_number) == 2 and _app.get_last_status() == "running", 8.0)
		await _wait(0.6)
		await _capture("08_gameplay_level2.png")

	# --- LAN: name dialog, named lobby, network HUD and result ---------------
	# The solo run has served its purpose; App's network preparation tears the
	# world and solo sidecar down cleanly before opening the LAN lobby.
	_app._prepare_for_network_mode()
	await _wait(0.1)
	_app.open_main_menu()
	await _wait_until(func() -> bool: return _app.get_screen_kind() == "menu", 3.0)
	_app.open_preferences()
	await _wait_until(func() -> bool: return _app.get_screen_kind() == "preferences", 3.0)
	_app.preferences["network_port"] = NETWORK_PORT
	_app.preferences["timer_enabled"] = false
	_app.request_network_create()
	await process_frame
	await process_frame
	var dialog = _app.get_player_name_dialog()
	if dialog == null or not dialog.is_dialog_open():
		print("FAIL: name dialog did not open")
		await _finish(1)
		return
	await _wait(0.2)
	await _capture("09_player_name_dialog.png")
	dialog.get_name_field().text = "Хозяйка Соня"
	dialog.get_continue_button().pressed.emit()
	var host_lobby_ok := await _wait_until(func() -> bool: return _app.get_screen_kind() == "lobby", 4.0)
	if not host_lobby_ok:
		print("FAIL: named host lobby did not open")
		await _finish(1)
		return
	await _wait(0.4)
	await _capture("10_lobby_named_host.png")

	# A second App in the same SceneTree renders on top of the host and gives
	# real guest-facing reference shots (lobby, HUD, result table).
	_guest_app = packed.instantiate()
	_guest_app.name = "GuestCaptureApp"
	root.add_child(_guest_app)
	await _wait(0.5)
	_guest_app.preferences["network_port"] = NETWORK_PORT
	_guest_app.request_network_join()
	await process_frame
	await process_frame
	var guest_dialog = _guest_app.get_player_name_dialog()
	if guest_dialog == null or not guest_dialog.is_dialog_open():
		print("FAIL: guest name dialog did not open")
		await _finish(1)
		return
	guest_dialog.get_name_field().text = "Аня"
	guest_dialog.get_continue_button().pressed.emit()
	var join_ok := await _wait_until(func() -> bool: return _guest_app.get_screen_kind() == "network_join", 4.0)
	if not join_ok:
		print("FAIL: guest join screen did not open")
		await _finish(1)
		return
	var join_screen = _guest_app.get_current_screen()
	await _wait(0.3)
	await _capture("14_join_screen.png")
	join_screen.get_ip_field().text = "127.0.0.1"
	join_screen.get_port_field().text = str(NETWORK_PORT)
	join_screen.get_connect_button().pressed.emit()
	var host_flow = _app.network_flow
	var guest_flow = _guest_app.network_flow
	var joined := await _wait_until(func() -> bool:
		return guest_flow != null and _guest_app.get_screen_kind() == "lobby" \
			and guest_flow.get_session() != null and guest_flow.get_session().get_local_player_id() == 2, 6.0)
	if not joined or host_flow == null:
		print("FAIL: guest did not join the named lobby")
		await _finish(1)
		return
	await _wait_until(func() -> bool:
		return _app.get_current_screen() != null and _app.get_current_screen().get_player_count() == 2, 4.0)
	await _wait(0.4)
	await _capture("11_lobby_named_guest.png")

	var guest_lobby = _guest_app.get_current_screen()
	guest_lobby.get_ready_button().pressed.emit()
	await _wait_until(func() -> bool:
		var host_screen = _app.get_current_screen()
		return host_screen != null and host_screen.has_method("get_start_button") \
			and not host_screen.get_start_button().disabled, 4.0)
	_app.get_current_screen().get_start_button().pressed.emit()
	var running_network := await _wait_until(func() -> bool:
		return host_flow.get_phase() == "RUNNING" and guest_flow.get_phase() == "RUNNING" \
			and host_flow.get_world() != null and guest_flow.get_world() != null, 15.0)
	if running_network:
		await _wait(0.8)
		# Both Apps share one viewport. Gameplay has no opaque menu backdrop, so
		# hide the simulated host's visuals; the guest App on top remains visible.
		var host_world_for_capture = host_flow.get_world()
		if host_world_for_capture != null and is_instance_valid(host_world_for_capture):
			# The cats spawn at the same point; separate them for a readable
			# reference shot of the name tags.
			var host_cat = host_world_for_capture.get_player_node(1)
			if host_cat != null:
				host_cat.position.x += 120.0
			await _wait(0.5)
			host_world_for_capture.visible = false
			if host_world_for_capture.camera != null:
				host_world_for_capture.camera.enabled = false
			if host_world_for_capture.hud != null:
				host_world_for_capture.hud.visible = false
			if host_world_for_capture.minimap != null:
				host_world_for_capture.minimap.visible = false
		await _wait(0.2)
		await _capture("12_gameplay_network_guest.png")
		host_flow.host_pause()
		await _wait_until(func() -> bool:
			return host_flow.get_phase() == "PAUSED" and guest_flow.get_phase() == "PAUSED", 4.0)
		await _wait(0.3)
		# Guest pause modal is on top (guest App was added last).
		await _capture("15_network_pause_guest.png")
		# For the host pause modal, hide the guest App's UI/world and bring the
		# host world back for this one reference shot.
		var guest_ui_layer := _guest_app.get_node_or_null("UILayer") as CanvasLayer
		if guest_ui_layer != null:
			guest_ui_layer.visible = false
		var guest_world_for_capture = guest_flow.get_world()
		if guest_world_for_capture != null and is_instance_valid(guest_world_for_capture):
			guest_world_for_capture.visible = false
		var host_world_paused = host_flow.get_world()
		if host_world_paused != null and is_instance_valid(host_world_paused):
			host_world_paused.visible = true
			if host_world_paused.camera != null:
				host_world_paused.camera.enabled = true
			if host_world_paused.hud != null:
				host_world_paused.hud.visible = true
		await _wait(0.3)
		await _capture("16_network_pause_host.png")
		if guest_ui_layer != null:
			guest_ui_layer.visible = true
		if guest_world_for_capture != null and is_instance_valid(guest_world_for_capture):
			guest_world_for_capture.visible = true
		host_flow.host_abort_match("host_aborted")
		var result_ok := await _wait_until(func() -> bool:
			return _guest_app.get_screen_kind() == "result", 6.0)
		if result_ok:
			await _wait(0.3)
			await _capture("13_result_network_guest.png")
		else:
			print("FAIL: guest result screen did not appear")
		# Final state: the paper error card on the host App. Hide the guest UI
		# layer so the host overlay is the visible one.
		if guest_ui_layer != null:
			guest_ui_layer.visible = false
		_app._show_error_overlay("Не удалось продолжить игру: сервер не отвечает")
		await _wait(0.3)
		await _capture("17_error_overlay.png")
	else:
		print("FAIL: network match did not reach RUNNING")

	await _finish(0)


func _finish(code: int) -> void:
	for app in [_app, _guest_app]:
		if app == null or not is_instance_valid(app):
			continue
		if app.has_method("_shutdown_transport"):
			app._shutdown_transport()
		if app.audio != null and app.audio.has_method("stop_music"):
			app.audio.stop_music()
		app.queue_free()
	_app = null
	_guest_app = null
	for i in 2:
		await process_frame
	await _wait(0.3)
	print("screenshot capture done, code=%d" % code)
	quit(code)
