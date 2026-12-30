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
## The check isolates the app's user data in a temporary folder through
## SONYA_SAVE_DIR / SONYA_SETTINGS_PATH / SONYA_BOOTSTRAP_PATH so it never
## touches real saves and never stops at the first-run data-folder wizard
## (env overrides skip the wizard and start straight in the main menu).
##
## It verifies that every dependency (content JSON, baked layers, minimaps,
## tilesets, fonts, sounds, cat/coin frames) is really present in the pack and
## that a new game runs end-to-end against the packaged Go sidecar.

const MAIN_SCENE := "res://main.tscn"
const WATCHDOG_SECONDS := 120.0

var _passed := 0
var _failed := 0
var _fail_messages: Array = []
var _verify_root := ""


func _initialize() -> void:
	_run.call_deferred()


func _on_watchdog() -> void:
	_cleanup_user_data()
	print("FAIL: pack check timed out after %.0f s" % WATCHDOG_SECONDS)
	quit(1)


## Keeps the packaged self-check away from the player's data folder and from
## the first-run wizard: env overrides are the documented dev/test path.
func _isolate_user_data() -> void:
	_verify_root = OS.get_temp_dir().path_join(
		"sonya-pack-check-%d-%d" % [Time.get_ticks_usec(), randi()]
	)
	DirAccess.make_dir_recursive_absolute(_verify_root.path_join("saves"))
	OS.set_environment("SONYA_SAVE_DIR", _verify_root.path_join("saves"))
	OS.set_environment("SONYA_SETTINGS_PATH", _verify_root.path_join("settings.json"))
	OS.set_environment("SONYA_BOOTSTRAP_PATH", _verify_root.path_join("bootstrap.json"))


func _cleanup_user_data() -> void:
	if _verify_root != "":
		_remove_dir(_verify_root)
		_verify_root = ""


func _remove_dir(dir_abs: String) -> void:
	if not DirAccess.dir_exists_absolute(dir_abs):
		return
	var da := DirAccess.open(dir_abs)
	if da == null:
		return
	da.include_hidden = true
	da.list_dir_begin()
	var names: Array = []
	var name := da.get_next()
	while name != "":
		if name != "." and name != "..":
			names.append(name)
		name = da.get_next()
	da.list_dir_end()
	for entry in names:
		var child := dir_abs.path_join(str(entry))
		if DirAccess.dir_exists_absolute(child):
			_remove_dir(child)
		else:
			DirAccess.remove_absolute(child)
	DirAccess.remove_absolute(dir_abs)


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


func _is_sha256_hex(value) -> bool:
	if typeof(value) != TYPE_STRING:
		return false
	var text := str(value)
	if text.length() != 64:
		return false
	for c in text:
		if "0123456789abcdefABCDEF".find(c) < 0:
			return false
	return true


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
	_isolate_user_data()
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
	var build_info = _read_json("res://content/build_info.json")
	var build_info_ok := typeof(build_info) == TYPE_DICTIONARY
	_check(build_info_ok, "content/build_info.json is present in the pack")
	var pack_fingerprint := ""
	var pack_build_id := ""
	if build_info_ok:
		pack_fingerprint = str(build_info.get("content_fingerprint", ""))
		pack_build_id = str(build_info.get("app_build_id", ""))
		_check(_is_sha256_hex(pack_fingerprint) and pack_build_id != "",
			"build_info.json has a sha256 content_fingerprint and a non-empty app_build_id")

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

	# --- cat palettes: every palette contributes all 48 frames to the pack ---
	# The default player.sprite_prefix above only covers orange; the other five
	# generated palettes live in their own asset directories and must be present
	# too (plan §8.3: the pack includes the new cat PNGs and build_info.json).
	var palette_issues: Array = []
	var palette_count := 0
	var palette_frames := 0
	var palettes = player_cfg.get("palettes", null)
	if typeof(palettes) != TYPE_ARRAY:
		palette_issues.append("player.palettes is not an array")
	else:
		palette_count = palettes.size()
		var expected_ids := ["orange", "blue", "violet", "green", "pink", "gold"]
		var got_ids: Array = []
		var orange_prefix := ""
		for entry in palettes:
			if typeof(entry) != TYPE_DICTIONARY:
				palette_issues.append("palette entry is not an object")
				continue
			var palette_id := str(entry.get("id", ""))
			got_ids.append(palette_id)
			if palette_id == "orange":
				orange_prefix = str(entry.get("sprite_prefix", ""))
			if str(entry.get("title", "")) == "":
				palette_issues.append("palette %s has no title" % palette_id)
			var prefix := str(entry.get("sprite_prefix", ""))
			if prefix == "":
				palette_issues.append("palette %s has no sprite_prefix" % palette_id)
				continue
			for i in int(player_cfg.get("walk_frames", 0)):
				var wp := "%s_walk%d.png" % [prefix, i]
				if _asset_exists(wp):
					palette_frames += 1
				else:
					palette_issues.append(wp)
			for i in int(player_cfg.get("idle_frames", 0)):
				var ip := "%s_idle%d.png" % [prefix, i]
				if _asset_exists(ip):
					palette_frames += 1
				else:
					palette_issues.append(ip)
		if got_ids != expected_ids:
			palette_issues.append("palette ids/order = %s" % str(got_ids))
		if orange_prefix != sprite_prefix:
			palette_issues.append("orange palette prefix differs from player.sprite_prefix")
	_check(palette_issues.is_empty(), "all 6 cat palettes x 48 frames are in the pack; problems: %s" % str(palette_issues.slice(0, 8)))
	_check(palette_count == 6 and palette_frames == 288,
		"cat palette assets in the pack: %d palettes, %d frames" % [palette_count, palette_frames])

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
	var server_path := ""
	var app_ready := app.supervisor != null and app.session_client != null
	_check(app_ready, "packaged app initialized ProcessSupervisor and SessionClient")
	if app.supervisor != null:
		server_path = str(app.supervisor.find_server_path())
	_check(server_path != "" and FileAccess.file_exists(server_path), "packaged sidecar found: %s" % server_path)

	var running := false
	if app_ready:
		app.start_new_solo_game("Соня")
		running = await _wait_until(func() -> bool:
			return app.get_last_status() == "running" and app.get_active_world() != null, 20.0, "new game running from pack")
	if running:
		var world: Node = app.get_active_world()
		var hud: Dictionary = world.get_hud_snapshot()
		_check(int(world.level_number) == 1, "world built for level 1 from packed content")
		_check(int(hud.get("coins_total", -1)) == 63 and int(hud.get("fruits_total", -1)) == 17,
			"HUD totals come from packed content (63/17)")
		_check(app.session_client.content_fingerprint() == pack_fingerprint
			and app.session_client.app_build_id() == pack_build_id,
			"sidecar hello v2 reports the pack's content_fingerprint and app_build_id")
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
		print("PACK CHECK OK: 23 levels, %d coins, %d fruits, %d hearts, 6 cat palettes x 48 frames, sidecar=%s" % [total_coins, total_fruits, total_hearts, server_path])
	else:
		for msg in _fail_messages:
			print("  - " + str(msg))
	_cleanup_user_data()
	quit(1 if _failed > 0 else 0)


func _finish(code: int) -> void:
	_cleanup_user_data()
	print("PACK CHECK FAILED: %d passed, %d failed" % [_passed, _failed])
	quit(code)
