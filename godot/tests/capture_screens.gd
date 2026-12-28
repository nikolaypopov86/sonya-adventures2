extends SceneTree
## Captures reference screenshots of the Godot client (requires a display; not headless).
##
## Run:
##   godot --windowed --resolution 1440x960 --path godot --script res://tests/capture_screens.gd
##
## The screenshots are written to docs/screenshots/ next to the godot/ directory.

const MAIN_SCENE := "res://main.tscn"
const WATCHDOG_SECONDS := 120.0

var _app: Node = null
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

	await _finish(0)


func _finish(code: int) -> void:
	if _app != null and is_instance_valid(_app):
		if _app.has_method("_shutdown_transport"):
			_app._shutdown_transport()
		if _app.audio != null and _app.audio.has_method("stop_music"):
			_app.audio.stop_music()
		_app.queue_free()
		await process_frame
		await process_frame
		await _wait(0.3)
	print("screenshot capture done, code=%d" % code)
	quit(code)
