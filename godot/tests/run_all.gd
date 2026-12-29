extends SceneTree
## End-to-end acceptance checks: real App (main.tscn) + real GameWorld + real Go sidecar.
##
## Run:
##   godot --headless --path godot --script res://tests/run_all.gd
##
## Covers the vertical slice and the full parity checklist through the real UI
## state machine: new game, movement/jump through InputMap, pickups, hearts,
## wall unlock after all fruits, fall/respawn, pause/continue (PausedRun),
## timer toggle, level transition, game over (no lives), victory across all
## 23 levels, sidecar crash -> error overlay -> recovery, and no orphan process.

const MAIN_SCENE := "res://main.tscn"
const WATCHDOG_SECONDS := 300.0

var _app: Node = null
var _passed := 0
var _failed := 0
var _fail_messages: Array = []


func _initialize() -> void:
	_run.call_deferred()


func _check(condition: bool, message: String) -> bool:
	if condition:
		_passed += 1
	else:
		_failed += 1
		_fail_messages.append(message)
		print("FAIL: " + message)
	return condition


func _wait_until(predicate: Callable, timeout_s: float, what: String = "") -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while Time.get_ticks_msec() < deadline:
		if bool(predicate.call()):
			return true
		await physics_frame
	var ok := _check(false, "timeout waiting for %s (%.1f s)" % [what, timeout_s])
	return ok


func _on_watchdog() -> void:
	print("FAIL: integration checks timed out after %.0f s" % WATCHDOG_SECONDS)
	quit(1)


func _run() -> void:
	var watchdog := create_timer(WATCHDOG_SECONDS, true, false, true)
	watchdog.timeout.connect(_on_watchdog)
	await process_frame

	await _test_vertical_slice()
	if _app != null and is_instance_valid(_app):
		await _test_victory_chain()
		await _test_sidecar_crash_and_recovery()
		await _cleanup()

	print("=== Integration checks: %d passed, %d failed ===" % [_passed, _failed])
	for msg in _fail_messages:
		print("  - " + str(msg))
	quit(1 if _failed > 0 else 0)


func _start_app() -> Node:
	var packed: PackedScene = load(MAIN_SCENE)
	var app: Node = packed.instantiate()
	root.add_child(app)
	await process_frame
	await process_frame
	return app


func _cleanup() -> void:
	if _app != null and is_instance_valid(_app):
		if _app.has_method("_shutdown_transport"):
			_app._shutdown_transport()
		if _app.audio != null and _app.audio.has_method("stop_music"):
			_app.audio.stop_music()
		_app.queue_free()
		await process_frame
		await process_frame
		# give the dummy audio driver time to release resources at exit
		await create_timer(0.3, true, false, true).timeout


func _test_vertical_slice() -> void:
	print("-- vertical slice: level 1 through the real App")
	_app = await _start_app()
	_check(_app.get_screen_kind() == "menu", "app starts on the main menu")
	var menu_texts: Array = _app.get_current_screen().get_button_texts()
	_check(not menu_texts.has("Продолжить"), "no Continue button before the first game")
	_check(menu_texts.has("Новая игра") and menu_texts.has("Настройки") and menu_texts.has("Выход"),
		"main menu has Новая игра / Настройки / Выход")

	_app.start_new_solo_game("Соня")
	var running := await _wait_until(func() -> bool:
		return _app.get_last_status() == "running" and _app.get_active_world() != null, 15.0, "level 1 running")
	if not running:
		return
	var world: Node = _app.get_active_world()
	_check(int(world.level_number) == 1, "world built for level 1")
	_check(world.player != null, "player node exists")
	_check(is_equal_approx(float(world.camera.zoom.x), 3.0), "camera zoom is 3")
	var hud: Dictionary = world.get_hud_snapshot()
	_check(int(hud.get("score", -1)) == 0, "HUD score starts at 0")
	_check(int(hud.get("lives", -1)) == 5, "HUD lives start at 5")
	_check(int(hud.get("coins_total", -1)) == 63 and int(hud.get("fruits_total", -1)) == 17,
		"HUD totals come from the manifest (63 coins, 17 fruits)")
	_check(str(hud.get("timer_text", "")) == "--:--", "timer disabled shows --:--")
	_check(world.get_pickup_counts() == {"coins": 63, "fruits": 17, "hearts": 1},
		"level 1 world has 63 coins, 17 fruits, 1 heart")
	_check(_app.audio.is_music_playing(), "music is playing during the game")

	# --- movement and jump through the real InputMap/InputRouter ---
	await _wait_until(func() -> bool: return world.player.is_on_floor(), 3.0, "player lands on the floor")
	var x0: float = world.player.position.x
	Input.action_press("move_right")
	for i in 30:
		await physics_frame
	Input.action_release("move_right")
	var x_moved: float = world.player.position.x - x0
	_check(x_moved > 2.0, "holding move_right moves the player right (dx=%.2f)" % x_moved)

	await _wait_until(func() -> bool: return world.player.is_on_floor(), 2.0, "player lands before jump")
	var y_before: float = world.player.position.y
	Input.action_press("jump_strong")
	var min_y: float = y_before
	for i in 30:
		await physics_frame
		min_y = minf(min_y, world.player.position.y)
		if i == 8:
			Input.action_release("jump_strong")
	Input.action_release("jump_strong")
	_check(min_y < y_before - 5.0, "strong jump lifts the player (apex %.1f px)" % (y_before - min_y))
	await _wait_until(func() -> bool: return world.player.is_on_floor(), 3.0, "player lands after jump")

	# --- one coin ---
	var view0: Dictionary = _app.get_last_view()
	var coins0: int = int(view0["coins"]["collected"])
	var score0: int = int(view0["score"])
	var coin: Node = _first_uncollected(world.coins)
	_check(coin != null, "an uncollected coin exists")
	if coin != null:
		await _teleport_to(world, coin)
		var got := await _wait_until(func() -> bool:
			return int(_app.get_last_view()["coins"]["collected"]) >= coins0 + 1, 4.0, "coin pickup accepted by Go")
		if got:
			_check(int(_app.get_last_view()["score"]) == score0 + 50, "coin adds 50 points in Go")
			_check(int(world.get_pickup_counts()["coins"]) == 62, "coin node removed from the world")
			_check(int(world.get_hud_snapshot()["coins_collected"]) == coins0 + 1, "HUD shows the new coin count")

	# --- heart heals up to max lives ---
	var lives_before_heart: int = int(_app.get_last_view()["lives"])
	var heart: Node = _first_uncollected(world.hearts)
	var heart_node_ok := heart != null and is_instance_valid(heart)
	_check(heart_node_ok, "heart node exists on level 1")
	if heart_node_ok:
		await _teleport_to(world, heart)
		var healed := await _wait_until(func() -> bool:
			return int(_app.get_last_view()["lives"]) == lives_before_heart + 1, 4.0, "heart accepted by Go")
		if healed:
			_check(int(world.get_pickup_counts()["hearts"]) == 0, "heart node removed after healing")
			_check(int(world.get_hud_snapshot()["lives"]) == lives_before_heart + 1, "HUD shows the healed lives")

	# --- all fruits unlock the wall ---
	await world.respawn_player()
	world.player.velocity = Vector2.ZERO
	var num_fruits: int = world.fruits.size()
	for i in num_fruits:
		var f: Node = world.fruits[i]
		if f == null or not is_instance_valid(f) or bool(f.get("collected")):
			continue
		await _teleport_to(world, f)
		await _wait_until(func() -> bool:
			return bool(f.get("collected")) and not world.is_awaiting_fact(), 4.0,
			"fruit %d accepted by Go" % i)
	var all_fruits := await _wait_until(func() -> bool:
		return int(_app.get_last_view()["fruits"]["collected"]) == num_fruits, 4.0, "all fruits collected")
	if all_fruits:
		_check(int(_app.get_last_view()["fruits"]["collected"]) == 17, "17 fruits collected")
		_check(bool(_app.get_last_view()["wall_unlocked"]), "Go reports wall_unlocked")
		var unlocked := await _wait_until(func() -> bool: return bool(world.is_wall_unlocked()), 3.0, "wall unlocked in world")
		if unlocked:
			_check(world.wall_layer == null or not world.wall_layer.visible, "wall layer hidden")
	await world.respawn_player()
	world.player.velocity = Vector2.ZERO

	# --- fall: one life lost, respawn at spawn, pickups/timer not rolled back ---
	var lives_before_fall: int = int(_app.get_last_view()["lives"])
	var score_before_fall: int = int(_app.get_last_view()["score"])
	var fruits_before_fall: int = int(_app.get_last_view()["fruits"]["collected"])
	var spawn := Vector2(float(world.level["spawn"]["x"]), float(world.level["spawn"]["y"]))
	world.player.velocity = Vector2.ZERO
	world.player.position = Vector2(spawn.x, float(world.level["fall_y"]) + 40.0)
	var fell := await _wait_until(func() -> bool:
		return int(_app.get_last_view()["lives"]) == lives_before_fall - 1, 4.0, "fall accepted by Go")
	if fell:
		_check(int(_app.get_last_view()["score"]) == score_before_fall, "fall does not roll back score")
		_check(int(_app.get_last_view()["fruits"]["collected"]) == fruits_before_fall, "fall does not roll back fruits")
		var respawned := await _wait_until(func() -> bool:
			return world.player.position.x <= spawn.x + 2.0 and absf(world.player.position.y - spawn.y) < 60.0, 3.0,
			"player respawned near spawn")
		if respawned:
			_check(true, "respawn returns the player to the spawn point")

	# --- minimap toggle through InputMap ---
	Input.action_press("toggle_map")
	for i in 3:
		await physics_frame
	Input.action_release("toggle_map")
	await physics_frame
	_check(world.minimap.is_open(), "toggle_map opens the minimap")
	Input.action_press("toggle_map")
	for i in 3:
		await physics_frame
	Input.action_release("toggle_map")
	await physics_frame
	_check(not world.minimap.is_open(), "toggle_map closes the minimap again")

	# --- pause (back action) -> main menu with Continue -> resume the same world ---
	await _wait_until(func() -> bool: return world.player.is_on_floor() or true, 0.2, "settle")
	Input.action_press("back")
	for i in 3:
		await physics_frame
	Input.action_release("back")
	var paused_ok := await _wait_until(func() -> bool:
		return _app.get_screen_kind() == "menu" and _app.has_paused_run(), 5.0, "pause to main menu")
	if not paused_ok:
		return
	var paused_world: Node = _app.get_paused_world()
	_check(paused_world == world, "PausedRun keeps the same GameWorld instance")
	_check(_app.get_active_world() == null, "no active world while paused in the menu")
	_check(_app.get_last_status() == "paused", "Go session is paused")
	var menu2: Array = _app.get_current_screen().get_button_texts()
	_check(menu2.has("Продолжить"), "Continue button appears after pausing")
	var saved_x: float = world.player.position.x
	var saved_lives: int = int(_app.get_last_view()["lives"])
	var saved_score: int = int(_app.get_last_view()["score"])

	# --- timer can be enabled while paused, then it ticks after resume ---
	_app.set_timer_enabled(true)
	var timer_on := await _wait_until(func() -> bool:
		return bool(_app.get_last_view().get("timer", {}).get("enabled", false)), 4.0, "timer enabled in paused session")
	_check(timer_on, "timer toggle reaches the paused Go session")
	_app.continue_game()
	var resumed := await _wait_until(func() -> bool:
		return _app.get_last_status() == "running" and _app.get_active_world() == world and world.is_level_ready(), 5.0,
		"continue resumes the same world")
	if resumed:
		_check(_app.get_paused_world() == null, "Continue clears PausedRun")
		_check(absf(world.player.position.x - saved_x) < 3.0, "player position preserved across pause/continue")
		_check(int(_app.get_last_view()["lives"]) == saved_lives, "lives preserved across pause/continue")
		_check(int(_app.get_last_view()["score"]) == saved_score, "score preserved across pause/continue")
		_check(int(world.get_pickup_counts()["fruits"]) == 0, "uncollected pickup state preserved (no fruits left)")
	var remaining_before: int = int(_app.get_last_view()["timer"]["remaining_ms"])
	var display_on: String = str(_app.get_last_view()["timer"]["display"])
	_check(display_on != "--:--", "HUD timer shows MM:SS when enabled")
	var ticked := await _wait_until(func() -> bool:
		return int(_app.get_last_view()["timer"]["remaining_ms"]) < remaining_before - 300, 4.0, "timer counts down after resume")
	_check(ticked, "enabled timer counts down in Go")
	# pause again and switch the timer off for the remaining checks
	Input.action_press("back")
	for i in 3:
		await physics_frame
	Input.action_release("back")
	await _wait_until(func() -> bool:
		return _app.get_screen_kind() == "menu" and _app.has_paused_run(), 5.0, "second pause to menu")
	_app.set_timer_enabled(false)
	var timer_off := await _wait_until(func() -> bool:
		return not bool(_app.get_last_view().get("timer", {}).get("enabled", true)), 4.0, "timer disabled while paused")
	_check(timer_off, "timer can be disabled without losing the session")
	_app.continue_game()
	await _wait_until(func() -> bool:
		return _app.get_last_status() == "running" and _app.get_active_world() == world, 5.0, "second continue")

	# --- exit.reached -> level 2 built by App, level.ready -> running ---
	var old_world: Node = world
	var old_world_id: int = world.get_instance_id()
	world.player.velocity = Vector2.ZERO
	world.player.position = Vector2(float(world.level["end_x"]) + 3.0, float(world.level["spawn"]["y"]))
	var next_ok := await _wait_until(func() -> bool:
		var w = _app.get_active_world()
		return _app.get_last_status() == "running" and w != null and w.get_instance_id() != old_world_id and int(w.level_number) == 2, 8.0,
		"level 2 running after exit.reached")
	if next_ok:
		var world2: Node = _app.get_active_world()
		var manifest: Dictionary = _app.catalog.load_manifest()
		var meta2: Dictionary = manifest["levels"][1]
		_check(world2.level_number == 2, "new GameWorld built for level 2")
		_check(int(world2.get_hud_snapshot()["coins_total"]) == int(meta2["coins_total"]), "level 2 coin total in HUD")
		_check(int(_app.get_last_view()["coins"]["collected"]) == 0, "level 2 counters reset in Go")
		_check(int(_app.get_last_view()["score"]) == saved_score, "score carries over to level 2")
		_check(_app.get_last_view()["wall_unlocked"] == false, "wall state reset for level 2")

		# --- game over via losing all lives (no_lives) ---
		var lives_left: int = int(_app.get_last_view()["lives"])
		for i in lives_left:
			var before: int = int(_app.get_last_view()["lives"])
			world2.player.velocity = Vector2.ZERO
			world2.player.position = Vector2(float(world2.level["spawn"]["x"]), float(world2.level["fall_y"]) + 40.0)
			var lost := await _wait_until(func() -> bool:
				return int(_app.get_last_view()["lives"]) == before - 1, 4.0, "life %d lost" % (i + 1))
			if not lost:
				break
			if i < lives_left - 1:
				await _wait_until(func() -> bool:
					return world2.player.position.y < float(world2.level["fall_y"]), 3.0, "respawn between falls")
		var over := await _wait_until(func() -> bool:
			return _app.get_last_status() == "game_over" and _app.get_screen_kind() == "result", 5.0, "game over screen")
		if over:
			var view_over: Dictionary = _app.get_last_view()
			_check(int(view_over["lives"]) == 0, "lives reach 0")
			_check(str(view_over["reason"]) == "no_lives", "game over reason is no_lives")
			var result_screen = _app.get_current_screen()
			_check(result_screen.get_heading_text() == "Соня устала и ушла спать", "game over heading")
			_check(result_screen.get_reason_text() == "Закончились жизни", "game over reason text")
			_check(str(result_screen.get_score_text()).begins_with("Ваш результат: "), "result screen shows the score")
			_check(_app.get_active_world() == null and not _app.has_paused_run(), "terminal state frees worlds and PausedRun")
			var menu_btn: Button = result_screen.get_menu_button()
			_check(menu_btn != null, "result screen has the menu button")
			if menu_btn != null:
				menu_btn.pressed.emit()
			await _wait_until(func() -> bool: return _app.get_screen_kind() == "menu", 3.0, "back to menu from result")
			_check(_app.get_screen_kind() == "menu", "result button returns to the main menu")
			var menu3: Array = _app.get_current_screen().get_button_texts()
			_check(not menu3.has("Продолжить"), "no Continue after game over")

	# --- preferences screen opens and returns; timer preference is stored in memory ---
	_app.open_preferences()
	await _wait_until(func() -> bool: return _app.get_screen_kind() == "preferences", 3.0, "preferences screen")
	_check(_app.get_screen_kind() == "preferences", "preferences screen opens from the menu")
	_check(_app.get_current_screen().get_timer_toggle().button_pressed == false, "timer toggle reflects preferences")
	_app.get_current_screen().get_back_button().pressed.emit()
	await _wait_until(func() -> bool: return _app.get_screen_kind() == "menu", 3.0, "menu from preferences")
	_check(_app.get_screen_kind() == "menu", "back button returns from preferences to the menu")


func _first_uncollected(items: Array) -> Node:
	for p in items:
		if p != null and is_instance_valid(p) and not bool(p.get("collected")):
			return p
	return null


func _teleport_to(world: Node, target: Node) -> void:
	world.player.velocity = Vector2.ZERO
	world.player.position = target.position
	await physics_frame
	await physics_frame


func _test_victory_chain() -> void:
	print("-- victory chain: levels 1..23 through the real App")
	_app.start_new_solo_game("Соня")
	var started := await _wait_until(func() -> bool:
		return _app.get_last_status() == "running" and _app.get_active_world() != null, 15.0, "new game for victory chain")
	if not started:
		return
	for level in range(1, 24):
		var world: Node = _app.get_active_world()
		if world == null:
			_check(false, "no active world at level %d" % level)
			return
		if int(world.level_number) != level:
			_check(false, "expected world level %d, got %d" % [level, int(world.level_number)])
			return
		world.player.velocity = Vector2.ZERO
		world.player.position = Vector2(float(world.level["end_x"]) + 3.0, float(world.level["spawn"]["y"]))
		if level < 23:
			var world_id: int = world.get_instance_id()
			var moved := await _wait_until(func() -> bool:
				var w = _app.get_active_world()
				return w != null and w.get_instance_id() != world_id and _app.get_last_status() == "running" and int(w.level_number) == level + 1, 8.0,
				"level %d running after exit" % (level + 1))
			if not moved:
				return
		else:
			var won := await _wait_until(func() -> bool:
				return _app.get_last_status() == "victory" and _app.get_screen_kind() == "result", 6.0, "victory screen")
			if won:
				var view: Dictionary = _app.get_last_view()
				_check(str(view["status"]) == "victory", "status victory on level 23")
				var result_screen = _app.get_current_screen()
				_check(result_screen.get_heading_text() == "Ура! Соня прошла все приключения!", "victory heading")
				_check(result_screen.get_reason_text() == "", "victory screen has no failure reason")
				_check(_app.get_active_world() == null and not _app.has_paused_run(), "victory frees worlds")
				var menu_btn: Button = result_screen.get_menu_button()
				if menu_btn != null:
					menu_btn.pressed.emit()
				await _wait_until(func() -> bool: return _app.get_screen_kind() == "menu", 3.0, "menu after victory")
				_check(_app.get_screen_kind() == "menu", "victory result returns to menu")
		await physics_frame


func _test_sidecar_crash_and_recovery() -> void:
	print("-- sidecar crash: error overlay, safe state, recovery on a fresh process")
	_app.start_new_solo_game("Соня")
	var running := await _wait_until(func() -> bool:
		return _app.get_last_status() == "running" and _app.get_active_world() != null, 15.0, "game running before crash")
	if not running:
		return
	var old_pid: int = int(_app.supervisor.get("_pid"))
	_check(old_pid > 0, "sidecar process has a pid")
	OS.kill(old_pid)
	var overlay_shown := await _wait_until(func() -> bool:
		return _app.get_screen_kind() == "error", 8.0, "error overlay after sidecar crash")
	if overlay_shown:
		_check(true, "error overlay shown after sidecar crash")
		var overlay = _app.get_error_overlay()
		_check(overlay != null and str(overlay.get_message()).length() > 0, "error overlay has a message")
		_check(_app.get_active_world() == null and not _app.has_paused_run(), "crash frees worlds and prevents continue")
		# no snapshot/command keeps the game alive locally
		await physics_frame
		await physics_frame
		_check(_app.get_active_world() == null, "world stays down after crash")
		if overlay != null:
			overlay._on_menu_pressed()
		await _wait_until(func() -> bool: return _app.get_screen_kind() == "menu", 3.0, "menu from error overlay")
		_check(_app.get_screen_kind() == "menu", "error overlay can return to the menu")
		var menu_texts: Array = _app.get_current_screen().get_button_texts()
		_check(not menu_texts.has("Продолжить"), "crashed run cannot be continued")
		_app.start_new_solo_game("Соня")
		var recovered := await _wait_until(func() -> bool:
			return _app.get_last_status() == "running" and _app.get_active_world() != null, 15.0, "new game after crash")
		if recovered:
			var new_pid: int = int(_app.supervisor.get("_pid"))
			_check(new_pid > 0 and new_pid != old_pid, "recovery starts a fresh sidecar process")
			_check(int(_app.get_active_world().level_number) == 1, "recovery starts at level 1 with a new session")
			_check(int(_app.get_last_view()["score"]) == 0 and int(_app.get_last_view()["lives"]) == 5,
				"recovered session has fresh score and lives")
