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
	if image.get_width() != 1440 or image.get_height() != 960:
		# HiDPI "retina" runs render the 1440x960 logical canvas at 2x. The
		# reference set is kept at the documented 1440x960 deliverable size.
		image.resize(1440, 960, Image.INTERPOLATE_LANCZOS)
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

	# --- first-run data folder wizard (no env override, missing bootstrap) ---
	var old_save := OS.get_environment("SONYA_SAVE_DIR")
	var old_settings := OS.get_environment("SONYA_SETTINGS_PATH")
	var old_bootstrap := OS.get_environment("SONYA_BOOTSTRAP_PATH")
	var tmp_boot := OS.get_temp_dir().path_join("sonya-capture-bootstrap-%d.json" % Time.get_ticks_usec())
	OS.set_environment("SONYA_SAVE_DIR", "")
	OS.set_environment("SONYA_SETTINGS_PATH", "")
	OS.set_environment("SONYA_BOOTSTRAP_PATH", tmp_boot)
	var wizard_app = packed.instantiate()
	root.add_child(wizard_app)
	await _wait(0.4)
	await _capture("24_data_dir_setup.png")
	wizard_app.queue_free()
	await _wait(0.1)
	OS.set_environment("SONYA_BOOTSTRAP_PATH", old_bootstrap)
	# Isolate the rest of the capture run from the developer's real saves/settings.
	if old_save == "" and old_settings == "":
		var tmp_dir := OS.get_temp_dir().path_join("sonya-capture-%d" % Time.get_ticks_usec())
		DirAccess.make_dir_recursive_absolute(tmp_dir.path_join("saves"))
		OS.set_environment("SONYA_SAVE_DIR", tmp_dir.path_join("saves"))
		OS.set_environment("SONYA_SETTINGS_PATH", tmp_dir.path_join("settings.json"))
	else:
		OS.set_environment("SONYA_SAVE_DIR", old_save)
		OS.set_environment("SONYA_SETTINGS_PATH", old_settings)

	_app = packed.instantiate()
	root.add_child(_app)
	await _wait(0.5)
	await _capture("01_main_menu.png")

	# --- gameplay: level 1 ---
	_app.start_new_solo_game("Луна")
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
	var prefs_screen_for_reset = _app.get_current_screen()
	if prefs_screen_for_reset != null and prefs_screen_for_reset.has_method("get_reset_button") \
			and prefs_screen_for_reset.get_reset_button() != null:
		prefs_screen_for_reset.get_reset_button().pressed.emit()
		await _wait(0.2)
		await _capture("23_settings_reset.png")
		prefs_screen_for_reset.get_reset_cancel_button().pressed.emit()
		await _wait(0.1)
	else:
		print("FAIL: reset settings button was not found")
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
	_app.start_new_solo_game("Соня")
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

	# --- save selection and the solo name dialog ------------------------------
	if _app.get_active_world() != null:
		_app.get_active_world().back_requested.emit()
	await _wait_until(func() -> bool:
		return _app.get_screen_kind() == "menu" and _app.has_paused_run(), 6.0)
	# Extend the two played saves to six cards so the reference shows the
	# compact 3x2 album layout.
	var active_entry = null
	for entry in _app.get_save_entries():
		if bool(entry.get("loadable", false)):
			active_entry = entry
			break
	if active_entry != null:
		var active_record = active_entry["record"]
		var thumb := Image.load_from_file(str(active_entry.get("thumbnail_path", "")))
		var extras := [["Барсик", 350, 4], ["Мурка", 700, 3], ["Рыжик", 250, 5], ["Тучка", 50, 4]]
		for i in extras.size():
			var timestamp := int(active_record.saved_at_ms) - (i + 1) * 60000
			var extra = _app.save_store.make_new_record(
				str(extras[i][0]), str(active_record.palette_id), int(active_record.level),
				int(extras[i][1]), int(extras[i][2]), timestamp
			)
			extra.thumbnail_fingerprint = str(active_record.thumbnail_fingerprint)
			_app.save_store.write_record(extra, thumb, true)
	_app.open_save_select()
	await _wait_until(func() -> bool: return _app.get_screen_kind() == "saves", 3.0)
	await _wait(0.4)
	await _capture("18_save_select.png")
	if _app.get_current_screen() != null and _app.get_screen_kind() == "saves":
		_app.get_current_screen().get_back_button().pressed.emit()
	await _wait_until(func() -> bool: return _app.get_screen_kind() == "menu", 3.0)
	_app.request_new_solo_game()
	await process_frame
	await process_frame
	await _wait(0.2)
	await _capture("19_solo_name_dialog.png")
	var solo_dialog = _app.get_player_name_dialog()
	if solo_dialog != null:
		solo_dialog.get_cancel_button().pressed.emit()
	await process_frame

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
	dialog.get_name_field().text = "Аня!"
	dialog.get_continue_button().pressed.emit()
	await _wait(0.2)
	await _capture("14_player_name_dialog_error.png")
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
	# Wait briefly for the host's real UDP responder so the reference shot
	# shows a discovered lobby card; otherwise the empty state is captured.
	await _wait_until(func() -> bool: return join_screen.get_game_buttons().size() > 0, 2.5)
	await _wait(0.2)
	await _capture("15_network_join.png")
	join_screen.get_ip_field().text = "127.0.0.1"
	join_screen.get_port_field().text = str(NETWORK_PORT)
	join_screen.get_connect_button().pressed.emit()
	var pairing_ok := await _wait_until(func() -> bool: return join_screen.is_pairing_visible(), 5.0)
	if not pairing_ok:
		print("FAIL: guest did not receive the lobby identity for confirmation")
		await _finish(1)
		return
	await _wait(0.2)
	await _capture("20_network_pairing_guest.png")
	join_screen.get_pairing_confirm_button().pressed.emit()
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
	# The guest App renders above the host. Hide only its current screen so the
	# reference also shows the host's two-player lobby with the fruit block.
	var guest_lobby_screen = _guest_app.get_current_screen()
	if guest_lobby_screen != null:
		guest_lobby_screen.visible = false
		await _wait(0.2)
	await _capture("21_lobby_host_fruits.png")
	if guest_lobby_screen != null and is_instance_valid(guest_lobby_screen):
		guest_lobby_screen.visible = true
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
		# Guest Settings over a running match (local overlay, match continues).
		_guest_app._on_network_back_requested()
		var leave_ok := await _wait_until(func() -> bool:
			return _guest_app.get_screen_kind() == "network_pause", 3.0)
		var guest_leave = _guest_app.get_current_screen() if leave_ok else null
		if guest_leave != null and guest_leave.get_settings_button() != null:
			guest_leave.get_settings_button().pressed.emit()
			var prefs_ok := await _wait_until(func() -> bool:
				return _guest_app.get_screen_kind() == "preferences", 3.0)
			if prefs_ok:
				await _wait(0.2)
				await _capture("22_network_preferences_guest.png")
				_guest_app.get_current_screen().get_back_button().pressed.emit()
				await _wait_until(func() -> bool:
					return _guest_app.get_screen_kind() == "network_pause", 3.0)
				_guest_app.get_current_screen().get_stay_button().pressed.emit()
				await _wait_until(func() -> bool:
					return _guest_app.get_screen_kind() == "", 3.0)
			else:
				print("FAIL: guest network preferences screen did not open")
		else:
			print("FAIL: guest leave dialog with Settings was not shown")
		host_flow.host_pause()
		await _wait_until(func() -> bool:
			return host_flow.get_phase() == "PAUSED" and guest_flow.get_phase() == "PAUSED" \
				and _guest_app.get_screen_kind() == "network_pause", 4.0)
		await _wait(0.2)
		await _capture("16_network_pause_guest.png")
		host_flow.host_abort_match("host_aborted")
		var result_ok := await _wait_until(func() -> bool:
			return _guest_app.get_screen_kind() == "result", 6.0)
		if result_ok:
			await _wait(0.3)
			await _capture("13_result_network_guest.png")
			if _guest_app.has_method("_show_error_overlay"):
				_guest_app._show_error_overlay("Не удалось загрузить уровень: проверьте целостность файлов игры.")
				await _wait(0.3)
				await _capture("17_error_overlay.png")
		else:
			print("FAIL: guest result screen did not appear")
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
