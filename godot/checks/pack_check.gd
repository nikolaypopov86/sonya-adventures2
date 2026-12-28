extends SceneTree
## Packaged-release self-check.
##
## This script ships inside the PCK (the `tests/` directory is excluded from the
## release pack). The build script runs it with the *packaged* runtime, PCK and
## sidecar:
##
##   SONYA_SERVER_PATH=<pkg>/sonya-server \
##     <runtime> --headless --main-pack <pkg>/game.pck --script res://checks/pack_check.gd
##
## It verifies that every dependency (content JSON, baked layers, minimaps,
## tilesets, fonts, sounds, cat/coin frames) is really present in the pack and
## that a new game runs end-to-end against the packaged Go sidecar.

const MAIN_SCENE := "res://main.tscn"
const WATCHDOG_SECONDS := 120.0

var _passed := 0
var _failed := 0
var _fail_messages: Array = []


func _initialize() -> void:
	_run.call_deferred()


func _on_watchdog() -> void:
	print("FAIL: pack check timed out after %.0f s" % WATCHDOG_SECONDS)
	quit(1)


func _check(condition: bool, message: String) -> bool:
	if condition:
		_passed += 1
	else:
		_failed += 1
		_fail_messages.append(message)
		print("FAIL: " + message)
	return condition


func _wait_until(predicate: Callable, timeout_s: float, what: String) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while Time.get_ticks_msec() < deadline:
		if bool(predicate.call()):
			return true
		await physics_frame
	_check(false, "timeout waiting for " + what)
	return false


func _read_json(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		print("FAIL: missing JSON in pack: " + path)
		return null
	var text := FileAccess.get_file_as_string(path)
	if text.is_empty():
		print("FAIL: empty JSON in pack: " + path)
		return null
	return JSON.parse_string(text)


func _asset_exists(path: String) -> bool:
	if path.is_empty():
		return false
	if not ResourceLoader.exists(path):
		return false
	return load(path) != null


func _sprite_paths(entries) -> Array:
	var paths: Array = []
	if typeof(entries) != TYPE_ARRAY:
		return paths
	for entry in entries:
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var sprite = entry.get("sprite", null)
		if typeof(sprite) == TYPE_DICTIONARY:
			paths.append(str(sprite.get("texture", "")))
	return paths


func _run() -> void:
	var watchdog := create_timer(WATCHDOG_SECONDS, true, false, true)
	watchdog.timeout.connect(_on_watchdog)
	await process_frame

	var manifest = _read_json("res://content/manifest.json")
	var gameplay = _read_json("res://content/gameplay.json")
	if not _check(typeof(manifest) == TYPE_DICTIONARY, "manifest.json is present in the pack"):
		await _finish(1)
		return
	if not _check(typeof(gameplay) == TYPE_DICTIONARY, "gameplay.json is present in the pack"):
		await _finish(1)
		return

	var levels: Array = manifest.get("levels", [])
	_check(levels.size() == 23, "manifest lists 23 levels (got %d)" % levels.size())
	var rules: Dictionary = gameplay.get("rules", {})
	_check(int(rules.get("coin_score", 0)) == 50 and int(rules.get("fruit_score", 0)) == 100,
		"gameplay rules are readable (coin 50 / fruit 100)")

	# --- non-tile dependencies: fonts, sounds, cat and coin frames ---
	var ui: Dictionary = gameplay.get("ui", {})
	var audio_cfg: Dictionary = gameplay.get("audio", {})
	var player_cfg: Dictionary = gameplay.get("player", {})
	var coins_cfg: Dictionary = gameplay.get("coins", {})
	var missing: Array = []
	for key in ["font_hud", "font_menu"]:
		var font_path := str(ui.get(key, ""))
		if not _asset_exists(font_path):
			missing.append(font_path)
	for key in ["music", "jump"]:
		var sound_path := str(audio_cfg.get(key, ""))
		if not _asset_exists(sound_path):
			missing.append(sound_path)
	var sprite_prefix := str(player_cfg.get("sprite_prefix", ""))
	for i in int(player_cfg.get("walk_frames", 0)):
		var p := "%s_walk%d.png" % [sprite_prefix, i]
		if not _asset_exists(p):
			missing.append(p)
	for i in int(player_cfg.get("idle_frames", 0)):
		var p2 := "%s_idle%d.png" % [sprite_prefix, i]
		if not _asset_exists(p2):
			missing.append(p2)
	var coin_pattern := str(coins_cfg.get("texture_pattern", ""))
	for i in int(coins_cfg.get("frames", 0)):
		var p3 := coin_pattern % i
		if not _asset_exists(p3):
			missing.append(p3)
	_check(missing.is_empty(), "fonts, sounds, cat frames and coin frames are in the pack; missing: %s" % str(missing.slice(0, 8)))

	# --- every level: JSON, pickups, render layers, minimap, sprites ---
	var missing_assets: Array = []
	var level_diffs: Array = []
	var total_coins := 0
	var total_fruits := 0
	var total_hearts := 0
	for meta in levels:
		var file_path := str(meta.get("file", ""))
		var lvl = _read_json(file_path)
		if typeof(lvl) != TYPE_DICTIONARY:
			level_diffs.append("%s: not readable" % file_path)
			continue
		var pickups: Dictionary = lvl.get("pickups", {})
		var coins: Array = pickups.get("coins", [])
		var fruits: Array = pickups.get("fruits", [])
		var hearts: Array = pickups.get("hearts", [])
		total_coins += coins.size()
		total_fruits += fruits.size()
		total_hearts += hearts.size()
		if coins.size() != int(meta.get("coins_total", -1)):
			level_diffs.append("level %s coins %d != %d" % [str(meta.get("number", "?")), coins.size(), int(meta.get("coins_total", -1))])
		if fruits.size() != int(meta.get("fruits_total", -1)):
			level_diffs.append("level %s fruits %d != %d" % [str(meta.get("number", "?")), fruits.size(), int(meta.get("fruits_total", -1))])
		if hearts.size() != int(meta.get("hearts_total", -1)):
			level_diffs.append("level %s hearts %d != %d" % [str(meta.get("number", "?")), hearts.size(), int(meta.get("hearts_total", -1))])
		for layer in lvl.get("render_layers", []):
			var tex_path := str(layer.get("texture", ""))
			if not _asset_exists(tex_path):
				missing_assets.append(tex_path)
		var mm_path := str(lvl.get("minimap_texture", ""))
		if not _asset_exists(mm_path):
			missing_assets.append(mm_path)
		for p4 in _sprite_paths(coins) + _sprite_paths(fruits) + _sprite_paths(hearts):
			if not _asset_exists(str(p4)):
				missing_assets.append(str(p4))
		for p5 in _sprite_paths(lvl.get("moving_platforms", [])) + _sprite_paths(lvl.get("dynamic_items", [])):
			if not _asset_exists(str(p5)):
				missing_assets.append(str(p5))
	_check(level_diffs.is_empty(), "all 23 level JSONs are readable and match the manifest; problems: %s" % str(level_diffs.slice(0, 5)))
	_check(missing_assets.is_empty(), "all layer/minimap/pickup/platform textures are in the pack; missing: %s" % str(missing_assets.slice(0, 8)))
	_check(total_coins == 2294 and total_fruits == 646 and total_hearts == 48,
		"content totals in the pack: coins %d, fruits %d, hearts %d" % [total_coins, total_fruits, total_hearts])

	# --- run a real game: App + GameWorld + packaged Go sidecar ---
	var packed: PackedScene = load(MAIN_SCENE)
	if not _check(packed != null, "main.tscn is in the pack"):
		await _finish(1)
		return
	var app: Node = packed.instantiate()
	root.add_child(app)
	await process_frame
	await process_frame
	_check(app.get_screen_kind() == "menu", "packaged app starts on the main menu")
	var server_path := str(app.supervisor.find_server_path())
	_check(server_path != "" and FileAccess.file_exists(server_path), "packaged sidecar found: %s" % server_path)

	app.start_new_game()
	var running := await _wait_until(func() -> bool:
		return app.get_last_status() == "running" and app.get_active_world() != null, 20.0, "new game running from pack")
	if running:
		var world: Node = app.get_active_world()
		var hud: Dictionary = world.get_hud_snapshot()
		_check(int(world.level_number) == 1, "world built for level 1 from packed content")
		_check(int(hud.get("coins_total", -1)) == 63 and int(hud.get("fruits_total", -1)) == 17,
			"HUD totals come from packed content (63/17)")
		_check(app.audio.is_music_playing(), "packaged music stream plays")
		var coin: Node = null
		for c in world.coins:
			if c != null and is_instance_valid(c) and not bool(c.get("collected")):
				coin = c
				break
		if _check(coin != null, "packed level 1 has a coin node"):
			world.player.velocity = Vector2.ZERO
			world.player.position = coin.position
			await physics_frame
			await physics_frame
			var picked := await _wait_until(func() -> bool:
				return int(app.get_last_view().get("score", 0)) >= 50, 5.0, "coin collected through the packaged sidecar")
			if picked:
				_check(int(app.get_last_view()["coins"]["collected"]) == 1, "packaged sidecar reports one coin collected")
				_check(int(app.get_last_view()["score"]) == 50, "packaged sidecar awards 50 points")
		# clean pause -> menu, then quit
		app.get_game_screen().back_requested.emit()
		await _wait_until(func() -> bool:
			return app.get_screen_kind() == "menu" and app.has_paused_run(), 5.0, "pause to menu in packaged app")
		_check(app.has_paused_run(), "PausedRun works in the packaged app")

	if app.audio != null and app.audio.has_method("stop_music"):
		app.audio.stop_music()
	if app.has_method("_teardown_worlds"):
		app._teardown_worlds()
	if app.has_method("_shutdown_transport"):
		app._shutdown_transport()
	app.queue_free()
	await process_frame
	await process_frame
	await create_timer(0.3, true, false, true).timeout

	print("PACK CHECK SUMMARY: %d passed, %d failed" % [_passed, _failed])
	if _failed == 0:
		print("PACK CHECK OK: 23 levels, %d coins, %d fruits, %d hearts, sidecar=%s" % [total_coins, total_fruits, total_hearts, server_path])
	else:
		for msg in _fail_messages:
			print("  - " + str(msg))
	quit(1 if _failed > 0 else 0)


func _finish(code: int) -> void:
	print("PACK CHECK FAILED: %d passed, %d failed" % [_passed, _failed])
	quit(code)
