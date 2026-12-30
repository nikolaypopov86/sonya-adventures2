extends SceneTree
## Core checks (owner: godot-core).
##
## Run:
##   godot --headless --path godot --script res://tests/run_core_checks.gd
##
## Covers: InputSetup/InputRouter, ContentCatalog against the converted content,
## AudioService in headless mode, SessionClient against the real sonya-server
## sidecar (normal flow, queueing, error paths, queue overflow, re-initialize),
## and an App smoke test through the real main scene + sidecar + GameWorld.

const ContentCatalogScript := preload("res://app/content_catalog.gd")
const ProcessSupervisorScript := preload("res://app/process_supervisor.gd")
const SessionClientScript := preload("res://app/session_client.gd")
const InputRouterScript := preload("res://app/input_router.gd")
const InputSetupScript := preload("res://app/input_setup.gd")
const AudioServiceScript := preload("res://app/audio_service.gd")

const WATCHDOG_SECONDS := 150.0
const ACTION_NAMES: Array[StringName] = [
	&"move_left", &"move_right", &"jump_strong", &"jump_short",
	&"toggle_map", &"confirm", &"back",
]

var _passed := 0
var _failed := 0
var _fail_messages: Array = []


## Catalog stand-in that makes GameWorld fail to build a level.
class FakeCatalog extends RefCounted:
	func load_manifest() -> Dictionary:
		return {}

	func manifest() -> Dictionary:
		return {}

	func load_gameplay() -> Dictionary:
		return {}

	func load_level(_number: int) -> Dictionary:
		return {}


func _initialize() -> void:
	_run.call_deferred()


func _on_watchdog() -> void:
	print("FAIL: core checks timed out after %.0f s" % WATCHDOG_SECONDS)
	quit(1)


func _run() -> void:
	var watchdog := create_timer(WATCHDOG_SECONDS, true, false, true)
	watchdog.timeout.connect(_on_watchdog)
	await process_frame
	await _test_input_setup()
	await _test_input_router()
	await _test_content_catalog()
	await _test_audio()
	await _test_session_client()
	await _test_session_client_failures()
	await _test_app_smoke()
	_finish()


func _finish() -> void:
	print("")
	print("=== Core checks: %d passed, %d failed ===" % [_passed, _failed])
	for m in _fail_messages:
		print("  FAILED: " + str(m))
	quit(1 if _failed > 0 else 0)


# ---------------------------------------------------------------------------
# Assertion helpers
# ---------------------------------------------------------------------------


func _check(condition: bool, label: String) -> void:
	if condition:
		_passed += 1
		print("PASS: " + label)
	else:
		_failed += 1
		_fail_messages.append(label)
		print("FAIL: " + label)


func _check_eq(actual, expected, label: String) -> void:
	if actual == expected:
		_check(true, label)
	else:
		_failed += 1
		_fail_messages.append(label)
		print("FAIL: %s (expected %s, got %s)" % [label, str(expected), str(actual)])


func _wait_until(predicate: Callable, timeout_s: float = 5.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while true:
		if predicate.call():
			return true
		if Time.get_ticks_msec() >= deadline:
			return false
		await process_frame
	return false


## Calls starter(callback) and waits for the (result, error) callback.
## Returns [result, error]; on timeout returns [{}, {"code":"test_timeout",...}].
func _request(starter: Callable, timeout_s: float = 6.0) -> Array:
	var state := {"done": false, "result": {}, "error": {}}
	var cb := func(result: Dictionary, error: Dictionary) -> void:
		state["done"] = true
		state["result"] = result
		state["error"] = error
	starter.call(cb)
	if not state["done"]:
		await _wait_until(func() -> bool: return bool(state["done"]), timeout_s)
	if not state["done"]:
		return [{}, {"code": "test_timeout", "message": "callback was not called"}]
	return [state["result"], state["error"]]


func _cmd(client, type: String, params: Dictionary = {}) -> Array:
	return await _request(func(cb: Callable) -> void: client.send_command(type, params, cb), 6.0)


func _has_event(events, type: String, extra_key: String = "", extra_value = null) -> bool:
	if typeof(events) != TYPE_ARRAY:
		return false
	for e in events:
		if typeof(e) == TYPE_DICTIONARY and str(e.get("type", "")) == type:
			if extra_key == "":
				return true
			var actual = e.get(extra_key, null)
			if typeof(extra_value) in [TYPE_INT, TYPE_FLOAT]:
				if actual != null and int(actual) == int(extra_value):
					return true
			elif str(actual) == str(extra_value):
				return true
	return false


func _has_key(action: StringName, code: int) -> bool:
	for ev in InputMap.action_get_events(action):
		if ev is InputEventKey:
			var k := ev as InputEventKey
			if k.physical_keycode == code or k.keycode == code:
				return true
	return false


func _has_joy(action: StringName, button: int) -> bool:
	for ev in InputMap.action_get_events(action):
		if ev is InputEventJoypadButton and (ev as InputEventJoypadButton).button_index == button:
			return true
	return false


## Independent liveness probe. OS.is_process_running() only knows children of
## this process and logs an engine error once the child has been reaped, so it
## is unsuitable for "is it really gone?" checks from test code.
func _pid_exists(pid: int) -> bool:
	if pid <= 0:
		return false
	var out: Array = []
	var code := OS.execute("ps", ["-p", str(pid), "-o", "pid="], out, true)
	if code != 0 or out.is_empty():
		return false
	return str(out[0]).strip_edges() != ""


# ---------------------------------------------------------------------------
# Input setup / router
# ---------------------------------------------------------------------------


func _test_input_setup() -> void:
	InputSetupScript.install()
	InputSetupScript.install()  # must be idempotent
	for action in ACTION_NAMES:
		_check(InputMap.has_action(action), "input: action exists: %s" % action)
	_check(InputMap.action_get_events(&"move_left").size() == 3, "input: move_left has exactly A + Left + d-pad left")
	_check(_has_key(&"move_left", KEY_A), "input: move_left includes physical key A")
	_check(_has_key(&"move_left", KEY_LEFT), "input: move_left includes physical key Left")
	_check(_has_joy(&"move_left", JOY_BUTTON_DPAD_LEFT), "input: move_left includes d-pad left")
	_check(InputMap.action_get_events(&"move_right").size() == 3, "input: move_right has exactly D + Right + d-pad right")
	_check(_has_key(&"move_right", KEY_D) and _has_key(&"move_right", KEY_RIGHT) and _has_joy(&"move_right", JOY_BUTTON_DPAD_RIGHT), "input: move_right bindings")
	_check(InputMap.action_get_events(&"jump_strong").size() == 4, "input: jump_strong has exactly W + Up + d-pad up + joy A")
	_check(_has_key(&"jump_strong", KEY_W) and _has_key(&"jump_strong", KEY_UP), "input: jump_strong includes W and Up")
	_check(_has_joy(&"jump_strong", JOY_BUTTON_DPAD_UP) and _has_joy(&"jump_strong", JOY_BUTTON_A), "input: jump_strong includes d-pad up and joy A")
	_check(_has_key(&"jump_short", KEY_SPACE) and _has_joy(&"jump_short", JOY_BUTTON_B), "input: jump_short includes Space and joy B")
	_check(_has_key(&"toggle_map", KEY_N) and _has_joy(&"toggle_map", JOY_BUTTON_Y), "input: toggle_map includes N and joy Y")
	_check(_has_key(&"confirm", KEY_ENTER) and _has_joy(&"confirm", JOY_BUTTON_START), "input: confirm includes Enter and joy Start")
	_check(_has_key(&"back", KEY_ESCAPE) and _has_joy(&"back", JOY_BUTTON_BACK), "input: back includes Escape and joy Back")
	# Keys are registered as physical keycodes so WASD is layout independent.
	var physical_only := true
	for action in ACTION_NAMES:
		for ev in InputMap.action_get_events(action):
			if ev is InputEventKey and (ev as InputEventKey).physical_keycode == 0:
				physical_only = false
	_check(physical_only, "input: all gameplay keys use physical_keycode")
	_check(_has_joy(&"ui_accept", JOY_BUTTON_START), "input: ui_accept includes joy Start")
	_check(_has_joy(&"ui_cancel", JOY_BUTTON_BACK), "input: ui_cancel includes joy Back")
	_check(_has_key(&"ui_accept", KEY_ENTER), "input: ui_accept still includes Enter")
	_check(_has_key(&"ui_cancel", KEY_ESCAPE), "input: ui_cancel still includes Escape")
	await process_frame


func _test_input_router() -> void:
	InputSetupScript.install()
	for a in ACTION_NAMES:
		Input.action_release(a)
	var router = InputRouterScript.new()
	router.reset()
	var frame: Dictionary = router.consume()
	_check(frame["held"].is_empty() and frame["pressed"].is_empty(), "router: idle frame is empty")

	Input.action_press(&"move_left")
	frame = router.consume()
	_check(frame["held"].has(&"move_left") and frame["pressed"].has(&"move_left"), "router: press produces held + edge")
	frame = router.consume()
	_check(frame["held"].has(&"move_left") and not frame["pressed"].has(&"move_left"), "router: holding has no repeated edge")

	router.reset()
	frame = router.consume()
	_check(not frame["held"].has(&"move_left") and not frame["pressed"].has(&"move_left"), "router: reset suppresses an already-held action")
	_check(not router.is_held(&"move_left"), "router: is_held false while suppressed")
	frame = router.consume()
	_check(not frame["held"].has(&"move_left") and not router.is_held(&"move_left"), "router: suppression persists while the key is still held")

	Input.action_release(&"move_left")
	frame = router.consume()
	_check(frame["held"].is_empty() and frame["pressed"].is_empty(), "router: release clears the suppression")

	Input.action_press(&"move_left")
	Input.action_press(&"jump_strong")
	frame = router.consume()
	_check(frame["pressed"].has(&"move_left") and frame["pressed"].has(&"jump_strong"), "router: fresh press after release is an edge again")
	_check(router.is_held(&"jump_strong"), "router: is_held true for a held action")
	Input.action_release(&"move_left")
	Input.action_release(&"jump_strong")
	router.consume()
	router.reset()

	# Blocking is used while a modal network overlay is open over a running
	# match: no gameplay action may reach the world.
	router.set_blocked(true)
	_check(router.is_blocked(), "router: set_blocked(true) reports blocked")
	Input.action_press(&"move_left")
	frame = router.consume()
	_check(frame["held"].is_empty() and frame["pressed"].is_empty(),
		"router: blocked consume returns no held or pressed actions")
	_check(not router.is_held(&"move_left"), "router: is_held false while blocked")
	router.set_blocked(false)
	_check(not router.is_blocked(), "router: set_blocked(false) unblocks")
	frame = router.consume()
	_check(frame["held"].is_empty() and frame["pressed"].is_empty(),
		"router: unblocking suppresses a key held through the overlay")
	Input.action_release(&"move_left")
	frame = router.consume()
	_check(frame["held"].is_empty() and frame["pressed"].is_empty(),
		"router: releasing after unblock produces no stale edge")
	Input.action_press(&"jump_strong")
	frame = router.consume()
	_check(frame["pressed"].has(&"jump_strong"), "router: fresh input works after unblock")
	Input.action_release(&"jump_strong")
	router.consume()
	router.set_blocked(true)
	router.set_blocked(false)
	router.set_blocked(false)
	_check(not router.is_blocked(), "router: repeated set_blocked(false) stays idempotent")
	await process_frame


# ---------------------------------------------------------------------------
# Content
# ---------------------------------------------------------------------------


func _test_content_catalog() -> void:
	var catalog = ContentCatalogScript.new()
	var manifest: Dictionary = catalog.load_manifest()
	_check(not manifest.is_empty(), "content: manifest loads")
	_check(not catalog.manifest().is_empty(), "content: manifest() alias returns the manifest")
	_check(int(manifest.get("format_version", 0)) == 1, "content: manifest format_version == 1")
	var levels: Array = manifest.get("levels", [])
	_check(levels.size() == 23, "content: manifest lists 23 levels")
	var coins := 0
	var fruits := 0
	var hearts := 0
	var timer := 0.0
	var contiguous := true
	for i in levels.size():
		var meta: Dictionary = levels[i]
		if int(meta.get("number", -1)) != i + 1:
			contiguous = false
		coins += int(meta.get("coins_total", 0))
		fruits += int(meta.get("fruits_total", 0))
		hearts += int(meta.get("hearts_total", 0))
		timer += float(meta.get("timer_seconds", 0.0))
	_check(contiguous, "content: level numbers are contiguous 1..23")
	_check_eq(coins, 2294, "content: coins total == 2294")
	_check_eq(fruits, 646, "content: fruits total == 646")
	_check_eq(hearts, 48, "content: hearts total == 48")
	_check(absf(timer - 8720.0) < 0.001, "content: timer seconds total == 8720")

	var gameplay: Dictionary = catalog.load_gameplay()
	var rules: Dictionary = gameplay.get("rules", {})
	_check_eq(int(rules.get("coin_score", 0)), 50, "content: gameplay coin_score 50")
	_check_eq(int(rules.get("fruit_score", 0)), 100, "content: gameplay fruit_score 100")
	_check_eq(int(rules.get("start_lives", 0)), 5, "content: gameplay start_lives 5")
	_check_eq(int(rules.get("max_lives", 0)), 7, "content: gameplay max_lives 7")
	_check_eq(int(rules.get("start_level", 0)), 1, "content: gameplay start_level 1")
	var tick: Dictionary = gameplay.get("tick", {})
	_check_eq(int(tick.get("hz", 0)), 60, "content: gameplay tick hz 60")
	var viewport: Dictionary = gameplay.get("viewport", {})
	_check(int(viewport.get("width", 0)) == 1440 and int(viewport.get("height", 0)) == 960, "content: gameplay viewport 1440x960")
	_check(absf(float(viewport.get("camera_zoom", 0.0)) - 3.0) < 0.001, "content: gameplay camera zoom 3")
	var ui: Dictionary = gameplay.get("ui", {})
	_check(str(ui.get("title", "")) == "Приключения кошки Сони", "content: gameplay title string")
	var bg: Array = ui.get("menu_background_color", [])
	_check(bg.size() >= 3 and int(bg[0]) == 135 and int(bg[1]) == 206 and int(bg[2]) == 235, "content: gameplay menu background color is 135,206,235")
	var audio_cfg: Dictionary = gameplay.get("audio", {})
	for key in ["music", "jump"]:
		var path := str(audio_cfg.get(key, ""))
		_check(path != "" and FileAccess.file_exists(path), "content: audio file exists for %s (%s)" % [key, path])
	var font_path := str(ui.get("font_menu", ""))
	_check(font_path != "" and FileAccess.file_exists(font_path), "content: menu font exists")

	# Every level loads, uses the manifest file, and matches the manifest counts.
	var all_ok := true
	var detail := ""
	for i in levels.size():
		var meta: Dictionary = levels[i]
		var number := int(meta.get("number", 0))
		var expected_file := str(meta.get("file", ""))
		if str(meta.get("file", "")) != "res://content/levels/map_%02d.json" % number:
			all_ok = false
			detail = "file path level %d" % number
		var lvl: Dictionary = catalog.load_level(number)
		if lvl.is_empty():
			all_ok = false
			detail = "level %d failed to load" % number
			continue
		if int(lvl.get("number", -1)) != number or int(lvl.get("format_version", 0)) != 1:
			all_ok = false
			detail = "level %d header" % number
		var pickups: Dictionary = lvl.get("pickups", {})
		var lc: Array = pickups.get("coins", [])
		var lf: Array = pickups.get("fruits", [])
		var lh: Array = pickups.get("hearts", [])
		if lc.size() != int(meta.get("coins_total", -1)) or lf.size() != int(meta.get("fruits_total", -1)) or lh.size() != int(meta.get("hearts_total", -1)):
			all_ok = false
			detail = "level %d pickup totals" % number
		if (lvl.get("render_layers", []) as Array).is_empty():
			all_ok = false
			detail = "level %d render_layers" % number
		var spawn: Dictionary = lvl.get("spawn", {})
		if not spawn.has("x") or not spawn.has("y") or not lvl.has("collision"):
			all_ok = false
			detail = "level %d spawn/collision" % number
		if str(lvl.get("minimap_texture", "")) != "res://content/minimap/map_%02d.png" % number:
			all_ok = false
			detail = "level %d minimap path" % number
		if expected_file == "":
			all_ok = false
			detail = "level %d has no file in manifest" % number
	_check(all_ok, "content: all 23 levels load and match the manifest%s" % ("" if all_ok else " (" + detail + ")"))
	_check(is_same(catalog.load_level(1), catalog.load_level(1)), "content: load_level returns the cached dictionary")
	_check(is_same(catalog.load_manifest(), catalog.load_manifest()), "content: load_manifest returns the cached dictionary")
	var level2: Dictionary = catalog.load_level(2)
	_check(not level2.is_empty() and int(level2.get("number", 0)) == 2, "content: load_level(2) works")
	# Assets referenced by all levels actually exist on disk.
	var missing_assets: Array = []
	for i in levels.size():
		var lvl: Dictionary = catalog.load_level(int(levels[i].get("number", 0)))
		var paths: Array = []
		for layer in lvl.get("render_layers", []):
			paths.append(str(layer.get("texture", "")))
		paths.append(str(lvl.get("minimap_texture", "")))
		for c in lvl.get("pickups", {}).get("coins", []):
			paths.append(str(c.get("sprite", {}).get("texture", "")))
		for f in lvl.get("pickups", {}).get("fruits", []):
			paths.append(str(f.get("sprite", {}).get("texture", "")))
		for h in lvl.get("pickups", {}).get("hearts", []):
			paths.append(str(h.get("sprite", {}).get("texture", "")))
		for p in lvl.get("moving_platforms", []):
			paths.append(str(p.get("sprite", {}).get("texture", "")))
		for d in lvl.get("dynamic_items", []):
			paths.append(str(d.get("sprite", {}).get("texture", "")))
		for path in paths:
			if path != "" and not FileAccess.file_exists(path):
				missing_assets.append(path)
	_check(missing_assets.is_empty(), "content: every asset referenced by levels exists%s" % ("" if missing_assets.is_empty() else " (missing: %s)" % str(missing_assets.slice(0, 3))))
	var missing: Dictionary = catalog.load_level(999)
	_check(missing.is_empty(), "content: load_level for a missing level returns {}")


# ---------------------------------------------------------------------------
# Audio
# ---------------------------------------------------------------------------


func _test_audio() -> void:
	var catalog = ContentCatalogScript.new()
	var gameplay: Dictionary = catalog.load_gameplay()
	var audio = AudioServiceScript.new()
	root.add_child(audio)
	audio.setup(gameplay, 0.5, 0.7)
	_check(AudioServer.get_bus_index(&"Music") != -1, "audio: Music bus exists after setup")
	_check(AudioServer.get_bus_index(&"SFX") != -1, "audio: SFX bus exists after setup")
	audio.play_music()
	await process_frame
	await process_frame
	_check(audio.is_music_playing(), "audio: play_music starts the stream")
	audio.stop_music()
	await process_frame
	_check(not audio.is_music_playing(), "audio: stop_music stops the stream")
	audio.set_music_volume(0.0)
	var midx := AudioServer.get_bus_index(&"Music")
	_check(absf(AudioServer.get_bus_volume_db(midx) + 80.0) < 0.01, "audio: volume 0 mutes the Music bus to -80 dB")
	audio.set_music_volume(0.5)
	_check(absf(AudioServer.get_bus_volume_db(midx) - linear_to_db(0.5)) < 0.01, "audio: volume uses linear_to_db")
	audio.set_sound_volume(0.0)
	var sidx := AudioServer.get_bus_index(&"SFX")
	_check(absf(AudioServer.get_bus_volume_db(sidx) + 80.0) < 0.01, "audio: volume 0 mutes the SFX bus to -80 dB")
	audio.set_sound_volume(1.0)
	audio.setup(gameplay, 0.5, 0.7)  # idempotent re-setup
	_check(AudioServer.get_bus_index(&"Music") != -1 and AudioServer.get_bus_index(&"SFX") != -1, "audio: setup is idempotent")
	audio.play_jump()  # must not crash, even in headless
	await process_frame
	audio.queue_free()
	await process_frame


# ---------------------------------------------------------------------------
# SessionClient (real sidecar)
# ---------------------------------------------------------------------------


## A fake sidecar that reads nothing and never answers, so the client's
## request timeout can be exercised. Writes its own pid next to the script.
func _make_silent_server() -> String:
	# The user data directory is the normal location; when it is not writable
	# (restricted CI sandboxes) fall back to a project-local ignored temp dir.
	var dirs := [
		OS.get_user_data_dir().path_join("sonya_core_checks_tmp"),
		ProjectSettings.globalize_path("res://.tmp_tests/silent"),
	]
	for dir in dirs:
		DirAccess.make_dir_recursive_absolute(dir)
		var path: String = dir.path_join("silent-server.sh")
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)
			DirAccess.remove_absolute(path + ".pid")
		var f := FileAccess.open(path, FileAccess.WRITE)
		if f == null:
			continue
		f.store_line("#!/bin/sh")
		f.store_line("echo $$ > \"$0.pid\"")
		f.store_line("exec sleep 30")
		f.close()
		OS.execute("chmod", ["+x", path])
		return path
	return ""


func _new_client() -> Dictionary:
	var sup = ProcessSupervisorScript.new()
	root.add_child(sup)
	var client = SessionClientScript.new()
	root.add_child(client)
	client.setup(sup)
	return {"sup": sup, "client": client}


func _free_client(h: Dictionary) -> void:
	if h.get("client", null) != null and is_instance_valid(h["client"]):
		h["client"].shutdown()
		h["client"].queue_free()
	if h.get("sup", null) != null and is_instance_valid(h["sup"]):
		h["sup"].queue_free()
	await process_frame


func _test_session_client() -> void:
	var h := _new_client()
	var sup = h["sup"]
	var client = h["client"]
	var events := {"failed": [], "views": [], "rejected": []}
	client.transport_failed.connect(func(msg: String) -> void: events["failed"].append(msg))
	client.view_received.connect(func(v: Dictionary) -> void: events["views"].append(v.duplicate(true)))
	client.command_rejected.connect(func(t: String, e: Dictionary) -> void: events["rejected"].append({"type": t, "error": e}))

	var r: Array = await _request(client.initialize, 8.0)
	_check(r[1].is_empty(), "client: initialize (hello) succeeds against the real sidecar")
	_check_eq(int(r[0].get("protocol", 0)), 3, "client: hello protocol == 3")
	_check(str(r[0].get("server_version", "")) != "", "client: hello reports server_version")
	_check(client.is_initialized() and client.is_idle(), "client: initialized and idle after hello")
	_check(not client.has_session(), "client: no session before create")

	r = await _request(func(cb: Callable) -> void: client.create_session(false, cb))
	_check(r[1].is_empty(), "client: create_session succeeds")
	var cresult: Dictionary = r[0]
	_check(not cresult.is_empty() and client.has_session(), "client: has_session() after create")
	_check(client.current_session_id().begins_with("run-"), "client: session id has the run- prefix")
	var cview: Dictionary = cresult.get("view", {})
	_check(str(cview.get("status", "")) == "waiting_level", "client: create view is waiting_level")
	_check_eq(int(cview.get("level", 0)), 1, "client: new session starts at level 1")
	_check_eq(str(cview.get("timer", {}).get("display", "")), "--:--", "client: disabled timer displays --:--")
	_check_eq(client.last_view().get("revision", -1), cview.get("revision", -2), "client: last_view mirrors the latest view")
	_check_eq(events["views"].size(), 1, "client: view_received emitted for session.create")

	# level.ready
	var lv: Array = await _cmd(client, "level.ready")
	_check(lv[1].is_empty(), "client: level.ready accepted")
	var running: Dictionary = lv[0].get("view", {})
	_check_eq(str(running.get("status", "")), "running", "client: level.ready -> running")
	_check(typeof(lv[0].get("events", null)) == TYPE_ARRAY, "client: command result carries an events array")

	# pickups
	var pk: Array = await _cmd(client, "pickups", {"coins": 2, "fruits": 1, "hearts": 0})
	_check(pk[1].is_empty(), "client: pickups accepted")
	var accepted: Dictionary = pk[0].get("accepted", {})
	_check(int(accepted.get("coins", -1)) == 2 and int(accepted.get("fruits", -1)) == 1 and int(accepted.get("hearts", -1)) == 0, "client: accepted counts echoed for pickups")
	var pv: Dictionary = pk[0].get("view", {})
	_check_eq(int(pv.get("score", -1)), 200, "client: pickups score = 2*50 + 1*100")
	_check(int(pv.get("coins", {}).get("collected", -1)) == 2 and int(pv.get("fruits", {}).get("collected", -1)) == 1, "client: level counters advanced")
	_check(int(pv.get("revision", 0)) > int(running.get("revision", 0)), "client: revision increases after a command")

	# pause -> snapshot -> resume
	var pa: Array = await _cmd(client, "pause")
	_check(pa[1].is_empty() and str(pa[0].get("view", {}).get("status", "")) == "paused", "client: pause -> paused")
	var sn: Array = await _request(func(cb: Callable) -> void: client.send_snapshot(cb))
	_check(sn[1].is_empty() and str(sn[0].get("view", {}).get("status", "")) == "paused", "client: snapshot returns the current view")
	_check(client.is_idle(), "client: idle after a snapshot")
	var re: Array = await _cmd(client, "resume")
	_check(re[1].is_empty() and str(re[0].get("view", {}).get("status", "")) == "running", "client: resume -> running")

	# timer toggle
	var tt: Array = await _cmd(client, "set_timer_enabled", {"enabled": true})
	var tview: Dictionary = tt[0].get("view", {})
	_check(tt[1].is_empty() and bool(tview.get("timer", {}).get("enabled", false)) == true, "client: set_timer_enabled(true) enables the timer")
	_check(str(tview.get("timer", {}).get("display", "")) != "--:--", "client: enabled timer shows MM:SS")
	_check(bool(tt[0].get("view", {}).get("timer", {}).get("enabled", false)), "client: timer view enabled flag")

	# snapshot emits view_received
	var views_before: int = events["views"].size()
	sn = await _request(func(cb: Callable) -> void: client.send_snapshot(cb))
	_check_eq(events["views"].size(), views_before + 1, "client: snapshot emits view_received")

	# exit.reached -> next level
	var ex: Array = await _cmd(client, "exit.reached")
	var eview: Dictionary = ex[0].get("view", {})
	_check(ex[1].is_empty() and str(eview.get("status", "")) == "waiting_level", "client: exit.reached -> waiting_level")
	_check_eq(int(eview.get("level", 0)), 2, "client: exit.reached moves to level 2")
	_check(_has_event(ex[0].get("events", []), "load_level", "level", 2), "client: exit.reached emits load_level(2)")
	if not client.is_idle():
		await _wait_until(func() -> bool: return client.is_idle(), 2.0)

	# rejected command
	var bad: Array = await _cmd(client, "pickups", {"coins": 1})
	_check(not bad[1].is_empty() and str(bad[1].get("code", "")) == "invalid_state", "client: invalid_state surfaces as an error dictionary")
	_check(bad[0].is_empty(), "client: a failing command returns an empty result")
	_check(events["rejected"].size() == 1 and str(events["rejected"][0]["type"]) == "pickups", "client: command_rejected emitted for the failing command")

	# level 2 + lives
	lv = await _cmd(client, "level.ready")
	_check(lv[1].is_empty() and str(lv[0].get("view", {}).get("status", "")) == "running", "client: level 2 reaches running")
	var lives_before := int(lv[0].get("view", {}).get("lives", 0))
	var fell_ok := true
	for i in lives_before - 1:
		var f: Array = await _cmd(client, "player.fell")
		var expect_lives := lives_before - (i + 1)
		if not f[1].is_empty() or int(f[0].get("view", {}).get("lives", -99)) != expect_lives or not _has_event(f[0].get("events", []), "respawn"):
			fell_ok = false
	_check(fell_ok, "client: non-lethal falls emit respawn and decrement lives")
	var last_fall: Array = await _cmd(client, "player.fell")
	var final_view: Dictionary = last_fall[0].get("view", {})
	_check(last_fall[1].is_empty() and str(final_view.get("status", "")) == "game_over", "client: last life -> game_over")
	_check_eq(str(final_view.get("reason", "")), "no_lives", "client: game_over reason no_lives")
	_check_eq(int(final_view.get("lives", -1)), 0, "client: lives never go below zero")
	_check(_has_event(last_fall[0].get("events", []), "game_over", "reason", "no_lives"), "client: game_over event carries its reason")
	var after: Array = await _cmd(client, "pause")
	_check(not after[1].is_empty() and str(after[1].get("code", "")) == "invalid_state", "client: terminal session rejects pause with invalid_state")

	var cl: Array = await _request(func(cb: Callable) -> void: client.close_session(cb))
	_check(cl[1].is_empty() and bool(cl[0].get("closed", false)), "client: close_session -> closed")
	_check(not client.has_session(), "client: no session after close")

	# create again: seq must be reset, session id increments
	var create2: Array = await _request(func(cb: Callable) -> void: client.create_session(false, cb))
	_check(create2[1].is_empty() and int(create2[0].get("view", {}).get("level", 0)) == 1, "client: second create replaces the session at level 1")
	_check(str(client.current_session_id()) != str(cresult.get("session_id", "")), "client: session id increments on create")
	var lv2: Array = await _cmd(client, "level.ready")
	_check(lv2[1].is_empty(), "client: seq was reset by create (first command is accepted)")

	# queued commands run FIFO; a snapshot while busy is dropped
	var order: Array = []
	var s1 := {"done": false, "error": {}}
	var s2 := {"done": false, "error": {}}
	var pause_cb := func(_res: Dictionary, err: Dictionary) -> void:
		s1["done"] = true
		s1["error"] = err
		order.append("pause")
	var resume_cb := func(_res: Dictionary, err: Dictionary) -> void:
		s2["done"] = true
		s2["error"] = err
		order.append("resume")
	client.send_command("pause", {}, pause_cb)
	client.send_command("resume", {}, resume_cb)
	var busy := {"called": false, "error": {}}
	var busy_cb := func(_res: Dictionary, err: Dictionary) -> void:
		busy["called"] = true
		busy["error"] = err
	client.send_snapshot(busy_cb)
	_check(busy["called"], "client: a snapshot sent while busy is dropped immediately")
	_check(str(busy["error"].get("code", "")) == "busy", "client: the dropped snapshot reports code busy")
	await _wait_until(func() -> bool: return bool(s1["done"]) and bool(s2["done"]), 5.0)
	_check(s1["error"].is_empty() and s2["error"].is_empty(), "client: both queued commands succeed")
	_check(order == ["pause", "resume"], "client: queued commands are executed FIFO")
	_check(client.is_idle(), "client: idle after the queue drains")
	_check_eq(str(client.last_view().get("status", "")), "running", "client: last_view reflects the final queued command")

	cl = await _request(func(cb: Callable) -> void: client.close_session(cb))
	_check(cl[1].is_empty(), "client: close the second session")
	_check(events["failed"].is_empty(), "client: no transport failures during the normal flow")
	var sidecar_pid := int(sup._pid)
	client.shutdown()
	await process_frame
	var child_gone: bool = await _wait_until(func() -> bool: return not _pid_exists(sidecar_pid), 2.0)
	_check(not sup.is_running() and child_gone, "supervisor: shutdown stops the child process (no orphan)")
	client.queue_free()
	sup.queue_free()
	await process_frame


func _test_session_client_failures() -> void:
	var old_env := OS.get_environment("SONYA_SERVER_PATH")

	# --- bogus server path: start failure, then recovery ---------------
	OS.set_environment("SONYA_SERVER_PATH", "/nonexistent/sonya-server-missing")
	var h := _new_client()
	var sup = h["sup"]
	var client = h["client"]
	var failed := {"count": 0, "last": ""}
	var failed_cb := func(msg: String) -> void:
		failed["count"] += 1
		failed["last"] = msg
	client.transport_failed.connect(failed_cb)
	var r: Array = await _request(client.initialize, 8.0)
	_check(not r[1].is_empty() and str(r[1].get("code", "")) == "transport", "client: a bogus SONYA_SERVER_PATH fails initialize with a transport error")
	_check_eq(failed["count"], 1, "client: transport_failed emitted exactly once for a start failure")
	_check(not client.is_initialized() and not client.has_session(), "client: failed client exposes no session")
	var c: Array = await _request(func(cb: Callable) -> void: client.create_session(false, cb))
	_check(not c[1].is_empty(), "client: create_session fails while transport is down")

	OS.set_environment("SONYA_SERVER_PATH", old_env)
	r = await _request(client.initialize, 8.0)
	_check(r[1].is_empty() and client.is_initialized(), "client: re-initialize after a failure starts a fresh supervisor + hello")
	c = await _request(func(cb: Callable) -> void: client.create_session(false, cb))
	_check(c[1].is_empty() and client.has_session(), "client: create works after re-initialize")

	# --- command queue overflow -----------------------------------------
	var callbacks := {"called": 0, "errors": 0}
	var total := 80
	var burst_cb := func(_res: Dictionary, err: Dictionary) -> void:
		callbacks["called"] += 1
		if not err.is_empty():
			callbacks["errors"] += 1
	for i in total:
		client.send_command("level.ready", {}, burst_cb)
	_check_eq(failed["count"], 2, "client: queue overflow emits a second transport_failed")
	_check_eq(failed["last"], "command queue overflow", "client: overflow signal message is 'command queue overflow'")
	_check_eq(callbacks["called"], total, "client: every request from the overflowing burst gets a callback")
	_check_eq(callbacks["errors"], total, "client: every request from the overflowing burst gets a transport error")
	_check(not client.has_session() and not sup.is_running(), "client: transport failure stops the child and clears the session")
	c = await _request(func(cb: Callable) -> void: client.create_session(false, cb))
	_check(not c[1].is_empty(), "client: create_session is rejected after transport failure")
	r = await _request(client.initialize, 8.0)
	_check(r[1].is_empty() and client.is_initialized(), "client: recover after queue overflow with initialize")
	c = await _request(func(cb: Callable) -> void: client.create_session(false, cb))
	_check(c[1].is_empty(), "client: create works after overflow recovery")
	var lv: Array = await _cmd(client, "level.ready")
	_check(lv[1].is_empty(), "client: commands work after overflow recovery")
	var closed := {"done": false}
	client.close_session(func(_res: Dictionary, _err: Dictionary) -> void: closed["done"] = true)
	await _wait_until(func() -> bool: return bool(closed["done"]), 3.0)
	client.shutdown()
	await process_frame
	client.queue_free()
	sup.queue_free()
	await process_frame

	# --- request timeout: a sidecar that never answers ---------------------
	var silent_path := _make_silent_server()
	if silent_path != "" and FileAccess.file_exists(silent_path):
		OS.set_environment("SONYA_SERVER_PATH", silent_path)
		var h2 := _new_client()
		var sup2 = h2["sup"]
		var client2 = h2["client"]
		var timed_out := {"count": 0, "last": ""}
		var timeout_cb := func(msg: String) -> void:
			timed_out["count"] += 1
			timed_out["last"] = msg
		client2.transport_failed.connect(timeout_cb)
		var started_ms := Time.get_ticks_msec()
		var tr: Array = await _request(client2.initialize, 9.0)
		var elapsed_ms := Time.get_ticks_msec() - started_ms
		_check(not tr[1].is_empty() and str(tr[1].get("code", "")) == "transport", "client: an unanswered hello fails with a transport error")
		_check(timed_out["count"] == 1 and str(timed_out["last"]).find("timed out") >= 0, "client: request timeout emits transport_failed('request timed out: hello')")
		_check(elapsed_ms >= 4500 and elapsed_ms < 9000, "client: hello timeout fires after ~5 s (waited %d ms)" % elapsed_ms)
		_check(not client2.is_initialized() and not client2.has_session(), "client: timed-out client exposes no session")
		var silent_pid := 0
		var pid_text := FileAccess.get_file_as_string(silent_path + ".pid").strip_edges()
		if pid_text.is_valid_int():
			silent_pid = int(pid_text)
		_check(silent_pid > 0, "client: fake sidecar reported its pid")
		var silent_gone: bool = await _wait_until(func() -> bool: return silent_pid > 0 and not _pid_exists(silent_pid), 2.0)
		_check(silent_gone, "client: a timeout stops the unresponsive child process")
		DirAccess.remove_absolute(silent_path)
		DirAccess.remove_absolute(silent_path + ".pid")
		client2.shutdown()
		client2.queue_free()
		sup2.queue_free()
		await process_frame
		OS.set_environment("SONYA_SERVER_PATH", old_env)
	else:
		_check(false, "client: silent fake sidecar script could be created")
		OS.set_environment("SONYA_SERVER_PATH", old_env)


# ---------------------------------------------------------------------------
# App smoke test (main scene + real sidecar + GameWorld)
# ---------------------------------------------------------------------------


func _test_app_smoke() -> void:
	var scene: PackedScene = load("res://main.tscn")
	if scene == null:
		_check(false, "app: main.tscn loads")
		return
	var app = scene.instantiate()
	root.add_child(app)
	await process_frame
	await process_frame
	_check(app.get_screen_kind() == "menu", "app: main menu is shown at startup")
	_check(app.catalog != null and app.session_client != null and app.input_router != null and app.audio != null, "app: composition objects exist")
	_check(app.has_paused_run() == false, "app: no paused run initially")
	var menu = app.get_current_screen()
	var texts: Array = menu.get_button_texts() if menu != null and menu.has_method("get_button_texts") else []
	_check_eq(texts, ["Новая игра", "Загрузить", "Настройки", "Выход"], "app: main menu buttons without a paused run")
	_check(menu != null and menu.size == Vector2(1440, 960), "app: menu screen fills the 1440x960 logical viewport")
	if menu != null and menu.has_method("get_buttons"):
		var buttons: Array = menu.get_buttons()
		_check(not buttons.is_empty() and root.gui_get_focus_owner() == buttons[0], "app: first main-menu button has keyboard focus")
		_check(not buttons.is_empty() and buttons[0].size == Vector2(360, 64), "app: menu buttons are 360x64")
		if buttons.size() == 4:
			# Centered column: total height 4*64 + 3*20 = 316, centre at 560.
			_check(absf(buttons[0].global_position.x - 540.0) < 0.5 and absf(buttons[1].global_position.y - buttons[0].global_position.y - 84.0) < 0.5, "app: menu buttons are centred in a 360x64 column with 20 px spacing")

	# --- preferences ----------------------------------------------------
	app.open_preferences()
	await process_frame
	await process_frame
	_check(app.get_screen_kind() == "preferences", "app: preferences screen opens")
	var prefs_screen = app.get_current_screen()
	_check(prefs_screen != null and prefs_screen.size == Vector2(1440, 960), "app: preferences screen fills the 1440x960 logical viewport")
	_check(prefs_screen != null and prefs_screen.get_sound_slider() != null and prefs_screen.get_music_slider() != null \
		and prefs_screen.get_hud_transparency_slider() != null,
		"app: preferences has both volume sliders and the panel transparency slider")
	_check(prefs_screen != null and prefs_screen.get_timer_toggle() != null and prefs_screen.get_fullscreen_toggle() != null and prefs_screen.get_vsync_toggle() != null, "app: preferences has all three toggles")
	_check(prefs_screen != null and prefs_screen.get_back_button() != null and prefs_screen.get_back_button().text == "Назад", "app: preferences back button is 'Назад'")
	_check(prefs_screen != null and absf(prefs_screen.get_sound_slider().value - 1.0) < 0.001, "app: sound slider reflects the default volume")
	_check(prefs_screen != null and absf(prefs_screen.get_hud_transparency_slider().value - 0.1) < 0.001 \
		and absf(prefs_screen.get_hud_transparency_slider().step - 0.1) < 0.001,
		"app: panel transparency slider defaults to 1/10 and uses the volume-slider scale")
	if prefs_screen != null:
		var down_ok: bool = prefs_screen.get_sound_slider().get_focus_neighbor(SIDE_BOTTOM) == prefs_screen.get_sound_slider().get_path_to(prefs_screen.get_music_slider())
		var hud_down_ok: bool = prefs_screen.get_hud_transparency_slider().get_focus_neighbor(SIDE_BOTTOM) == prefs_screen.get_hud_transparency_slider().get_path_to(prefs_screen.get_timer_toggle())
		var music_hud_ok: bool = prefs_screen.get_music_slider().get_focus_neighbor(SIDE_BOTTOM) == prefs_screen.get_music_slider().get_path_to(prefs_screen.get_hud_transparency_slider())
		var wrap_ok: bool = prefs_screen.get_back_button().get_focus_neighbor(SIDE_BOTTOM) == prefs_screen.get_back_button().get_path_to(prefs_screen.get_sound_slider())
		_check(down_ok and music_hud_ok and hud_down_ok and wrap_ok, "app: preferences rows are wired for up/down focus navigation (wrapping) with transparency between music and toggles")
	_check(prefs_screen != null and root.gui_get_focus_owner() == prefs_screen.get_sound_slider(), "app: preferences focuses the first slider")
	if prefs_screen != null:
		prefs_screen.get_timer_toggle().button_pressed = true
		await process_frame
		_check(app.preferences.get("timer_enabled", false) == true, "app: timer toggle updates preferences")
		prefs_screen.get_sound_slider().value = 0.4
		await process_frame
		_check(absf(float(app.preferences.get("sound_volume", -1.0)) - 0.4) < 0.001, "app: sound slider updates preferences")
		_check(absf(app.audio.get_sound_volume() - 0.4) < 0.001, "app: sound slider updates the audio bus")
		prefs_screen.get_music_slider().value = 0.3
		await process_frame
		_check(absf(float(app.preferences.get("music_volume", -1.0)) - 0.3) < 0.001 and absf(app.audio.get_music_volume() - 0.3) < 0.001, "app: music slider updates preferences and audio")
		prefs_screen.get_hud_transparency_slider().value = 0.5
		await process_frame
		_check(absf(float(app.preferences.get("hud_transparency", -1.0)) - 0.5) < 0.001 \
			and absf(app.hud_panel_opacity() - 0.6) < 0.001,
			"app: panel transparency slider updates preferences and maps 0.5 to 0.6 panel opacity")
		prefs_screen.get_fullscreen_toggle().button_pressed = false
		prefs_screen.get_vsync_toggle().button_pressed = false
		await process_frame
		_check(app.preferences.get("fullscreen", true) == false and app.preferences.get("vsync", true) == false, "app: fullscreen/vsync toggles update preferences (headless-safe)")
		_check(DisplayServer.get_name() == "headless", "app: running headless (fullscreen/vsync calls were guarded)")
	app.open_main_menu()
	await process_frame
	await process_frame
	_check(app.get_screen_kind() == "menu", "app: back from preferences returns to the main menu")
	app.preferences["timer_enabled"] = false

	# --- new game ---------------------------------------------------------
	app.start_new_solo_game("Соня")
	var game_running := func() -> bool:
		return app.get_active_world() != null and app.get_last_status() == "running"
	var started: bool = await _wait_until(game_running, 12.0)
	_check(started, "app: new game starts the sidecar, builds the world and reaches running")
	if not started:
		_check(false, "app: active world after new game (last error: %s)" % str(app.get_last_error_message()))
		app.queue_free()
		await process_frame
		return
	var world = app.get_active_world()
	_check(world != null and int(world.level_number) == 1, "app: active world is level 1")
	_check(app.get_last_status() == "running", "app: session status is running")
	_check(app.session_client.has_session(), "app: session alive after new game")
	_check(app.get_screen_kind() == "", "app: menu hidden while the game is visible")
	_check(app.get_paused_world() == null, "app: no paused world during play")
	_check(app.get_game_screen() != null and app.get_game_screen().get_world() == world, "app: game screen hosts the active world")
	_check(app.audio.is_music_playing(), "app: music plays on the game screen")
	_check(not app.has_paused_run(), "app: has_paused_run false during play")
	_check(world.hud != null and world.minimap != null \
		and absf(world.hud.get_panel_opacity() - 0.6) < 0.001 \
		and absf(world.minimap.get_panel_opacity() - 0.6) < 0.001,
		"app: new solo world HUD/minimap inherit 0.6 opacity from the 0.5 transparency preference")

	# snapshot polling at ~10 Hz (view_received fires for every snapshot)
	var poll := {"views": 0}
	var poll_cb := func(_v: Dictionary) -> void: poll["views"] += 1
	app.session_client.view_received.connect(poll_cb)
	await create_timer(0.5).timeout
	_check(poll["views"] >= 2, "app: snapshots are polled at ~10 Hz while running (got %d views in 0.5 s)" % int(poll["views"]))

	# --- back -> pause -> menu ----------------------------------------------
	world.back_requested.emit()
	var is_paused := func() -> bool:
		return app.get_paused_world() != null and app.get_screen_kind() == "menu"
	var paused_ok: bool = await _wait_until(is_paused, 6.0)
	_check(paused_ok, "app: back pauses, detaches the world and shows the main menu")
	_check(app.get_active_world() == null, "app: active world cleared after back")
	var paused = app.get_paused_world()
	_check(paused != null and int(paused.level_number) == 1, "app: paused world kept at level 1")
	_check(paused != null and paused.get_parent() == null, "app: paused world is detached from the tree")
	_check(app.get_last_status() == "paused", "app: session status is paused")
	_check(not app.audio.is_music_playing(), "app: music stops in the main menu")
	var menu2 = app.get_current_screen()
	_check(menu2 != null and menu2.has_method("get_button_texts") and menu2.get_button_texts() == ["Продолжить", "Загрузить", "Новая игра", "Настройки", "Выход"], "app: Continue and Load buttons appear with a paused run")
	# Panel transparency can be changed from Settings while a run is paused;
	# the detached paused world updates immediately.
	app.open_preferences()
	await process_frame
	await process_frame
	var paused_prefs = app.get_current_screen()
	_check(paused_prefs != null and app.get_screen_kind() == "preferences", "app: preferences opens while a run is paused")
	paused_prefs.get_hud_transparency_slider().value = 0.0
	await process_frame
	_check(paused != null and absf(paused.hud.get_panel_opacity() - 1.0) < 0.001 \
		and absf(paused.minimap.get_panel_opacity() - 1.0) < 0.001,
		"app: changing panel transparency while paused updates the paused HUD/minimap immediately")
	paused_prefs.get_back_button().pressed.emit()
	await process_frame
	await process_frame
	_check(app.get_screen_kind() == "menu" and app.get_paused_world() == paused,
		"app: back from preferences returns to the menu with the paused run intact")
	poll["views"] = 0
	await create_timer(0.35).timeout
	_check(poll["views"] == 0, "app: snapshot polling stops while paused")
	app.session_client.view_received.disconnect(poll_cb)

	# --- continue -----------------------------------------------------------
	app.continue_game()
	var is_resumed := func() -> bool:
		return app.get_active_world() == paused and app.get_last_status() == "running"
	var resumed: bool = await _wait_until(is_resumed, 6.0)
	_check(resumed, "app: continue reattaches the paused world and resumes to running")
	_check(app.get_paused_world() == null, "app: paused world cleared after continue")
	_check(app.get_screen_kind() == "", "app: menu hidden after continue")
	_check(app.get_active_world() != null and app.get_game_screen() != null and app.get_game_screen().get_world() == paused, "app: resumed world reattached to a game screen")
	_check(app.audio.is_music_playing(), "app: music plays again after continue")

	# --- timer toggle while running sends set_timer_enabled -----------------
	app.set_timer_enabled(true)
	var timer_is_on := func() -> bool:
		return bool(app.session_client.last_view().get("timer", {}).get("enabled", false)) == true
	var timer_on: bool = await _wait_until(timer_is_on, 4.0)
	_check(timer_on, "app: set_timer_enabled(true) while running reaches the session")
	_check(bool(app.preferences.get("timer_enabled", false)) == true, "app: timer preference updated while running")
	app.set_timer_enabled(false)
	var timer_is_off := func() -> bool:
		return bool(app.session_client.last_view().get("timer", {}).get("enabled", true)) == false
	var timer_off: bool = await _wait_until(timer_is_off, 4.0)
	_check(timer_off, "app: set_timer_enabled(false) while running reaches the session")

	# --- terminal state via player.fell -------------------------------------
	var lives := int(app.get_last_view().get("lives", 5))
	var falls_ok := true
	for i in lives:
		var f: Array = await _cmd(app.session_client, "player.fell")
		if not f[1].is_empty():
			falls_ok = false
			break
	_check(falls_ok, "app: falling through the last life is accepted")
	var result_ok: bool = await _wait_until(func() -> bool: return app.get_screen_kind() == "result", 5.0)
	_check(result_ok, "app: game_over view switches to the result screen")
	_check(app.get_active_world() == null and app.get_paused_world() == null, "app: both worlds are freed at game over")
	var rs = app.get_current_screen()
	_check(rs != null and rs.has_method("get_heading_text") and rs.get_heading_text() == "Соня устала и ушла спать", "app: game over heading matches the source")
	_check(rs != null and rs.has_method("get_reason_text") and rs.get_reason_text() == "Закончились жизни", "app: game over reason for no_lives")
	_check(rs != null and rs.has_method("get_score_text") and rs.get_score_text().begins_with("Ваш результат: "), "app: result screen shows 'Ваш результат: N'")
	_check(app.get_last_status() == "game_over", "app: last status is game_over")
	_check(not app.audio.is_music_playing(), "app: music stops on the result screen")
	await process_frame
	_check(rs != null and rs.get_menu_button() != null and root.gui_get_focus_owner() == rs.get_menu_button(), "app: result screen focuses its menu button")
	app.open_main_menu()
	await process_frame
	await process_frame
	_check(app.get_screen_kind() == "menu", "app: result screen returns to the main menu")
	var menu3 = app.get_current_screen()
	_check(menu3 != null and menu3.has_method("get_button_texts") and not ("Продолжить" in menu3.get_button_texts()), "app: no Continue button after the run is over")

	# --- freeing the App stops the sidecar ----------------------------------
	var sidecar_pid := int(app.session_client.supervisor._pid)
	_check(sidecar_pid > 0, "app: the sidecar process was started")
	app.queue_free()
	await process_frame
	await process_frame
	await process_frame
	var first_gone: bool = await _wait_until(func() -> bool: return not _pid_exists(sidecar_pid), 2.0)
	_check(first_gone, "app: freeing the App stops the sidecar (no orphan process)")

	# --- second App: level transition, full victory chain, time_up mapping and
	#     recovery after the sidecar dies ---------------------------------------
	var app2 = scene.instantiate()
	root.add_child(app2)
	await process_frame
	await process_frame
	app2.start_new_solo_game("Соня")
	var game_running2 := func() -> bool:
		return app2.get_active_world() != null and app2.get_last_status() == "running"
	var started2: bool = await _wait_until(game_running2, 12.0)
	_check(started2, "app: a second App instance starts a fresh game (new sidecar process)")
	if not started2:
		app2.queue_free()
		await process_frame
		return

	# exit.reached -> App frees the level-1 world, builds level 2, sends level.ready
	var world1 = app2.get_active_world()
	var world1_id: int = world1.get_instance_id() if world1 != null else 0
	var ex: Array = await _cmd(app2.session_client, "exit.reached")
	var level2_ready := func() -> bool:
		var w = app2.get_active_world()
		return w != null and w.get_instance_id() != world1_id and int(w.level_number) == 2 and app2.get_last_status() == "running"
	var moved: bool = await _wait_until(level2_ready, 10.0)
	_check(ex[1].is_empty() and moved, "app: exit.reached rebuilds the world for level 2 and reaches running")
	var current2 = app2.get_active_world()
	_check(current2 != null and current2.get_instance_id() != world1_id and app2.get_game_screen() != null and app2.get_game_screen().get_world() == current2, "app: level 2 world is mounted in the game screen")

	# Play through the remaining levels: every exit.reached makes App build the
	# next world and send level.ready; the last level yields victory.
	var chain_ok := true
	for lvl in range(2, 24):
		var chain_res: Array = await _cmd(app2.session_client, "exit.reached")
		if not chain_res[1].is_empty():
			chain_ok = false
			break
		if lvl < 23:
			var target_level := lvl + 1
			var next_running := func() -> bool:
				var w = app2.get_active_world()
				return w != null and int(w.level_number) == target_level and app2.get_last_status() == "running"
			var next_ok: bool = await _wait_until(next_running, 10.0)
			if not next_ok:
				chain_ok = false
				break
	_check(chain_ok, "app: exit.reached is accepted for levels 2..23 and every next world reaches running")
	var victory_shown: bool = await _wait_until(func() -> bool: return app2.get_screen_kind() == "result", 15.0)
	_check(victory_shown, "app: finishing the last level shows the victory result screen")
	var vrs = app2.get_current_screen()
	_check(vrs != null and vrs.has_method("get_heading_text") and vrs.get_heading_text() == "Ура! Соня прошла все приключения!", "app: victory heading matches the source")
	_check(vrs != null and vrs.has_method("get_reason_text") and vrs.get_reason_text() == "", "app: victory screen has no reason line")
	_check(app2.get_last_status() == "victory", "app: last status is victory")
	_check(app2.get_active_world() == null and app2.get_paused_world() == null, "app: worlds are freed at victory")
	app2.open_main_menu()
	await process_frame
	await process_frame
	_check(app2.get_screen_kind() == "menu", "app: victory screen returns to the main menu")

	# time_up reason mapping (a real 300 s countdown is out of scope here)
	app2._handle_terminal({"status": "game_over", "reason": "time_up", "score": 42}, "game_over")
	await process_frame
	var trs = app2.get_current_screen()
	_check(app2.get_screen_kind() == "result" and trs != null and trs.get_heading_text() == "Соня устала и ушла спать", "app: time_up game over uses the game over heading")
	_check(trs != null and trs.get_reason_text() == "Закончилось время", "app: time_up reason text is 'Закончилось время'")
	_check(trs != null and trs.get_score_text() == "Ваш результат: 42", "app: time_up result screen shows the score")
	app2.open_main_menu()
	await process_frame
	await process_frame
	_check(app2.get_screen_kind() == "menu", "app: time_up result returns to the main menu")

	# transport failure: kill the sidecar while a game is running
	app2.start_new_solo_game("Соня")
	var started3: bool = await _wait_until(game_running2, 12.0)
	_check(started3, "app: a new game can be started again after victory")
	if started3:
		var pid3 := int(app2.session_client.supervisor._pid)
		_check(pid3 > 0, "app: the new game started a sidecar process")
		OS.kill(pid3)
		var overlay_shown: bool = await _wait_until(func() -> bool: return app2.get_screen_kind() == "error", 8.0)
		_check(overlay_shown, "app: sidecar death shows the error overlay")
		var ov = app2.get_error_overlay()
		_check(ov != null and ov.has_method("get_message") and str(ov.get_message()).find("sidecar") >= 0, "app: error overlay carries the transport message")
		_check(app2.get_active_world() == null and app2.get_paused_world() == null, "app: worlds are freed on transport failure")
		app2.open_main_menu()
		await process_frame
		await process_frame
		_check(app2.get_screen_kind() == "menu", "app: error overlay returns to the main menu")
		_check(not app2.has_paused_run(), "app: the run is not resumable after a transport failure")
		app2.start_new_solo_game("Соня")
		var restarted: bool = await _wait_until(game_running2, 12.0)
		_check(restarted, "app: new game after a transport failure starts a fresh sidecar and reaches running")
		if restarted:
			var pid4 := int(app2.session_client.supervisor._pid)
			_check(pid4 > 0 and pid4 != pid3, "app: recovery uses a fresh sidecar process")
			app2.queue_free()
			await process_frame
			await process_frame
			await process_frame
			var gone4: bool = await _wait_until(func() -> bool: return not _pid_exists(pid4), 2.0)
			_check(gone4, "app: second App's sidecar stopped on free")
			_check(not _pid_exists(pid3), "app: the killed sidecar is gone")
			# Let the (dummy, headless) audio server release the stopped music
			# playback before the SceneTree exits, so the run ends without
			# "resources still in use" noise from the engine.
			await create_timer(0.3).timeout
		else:
			app2.queue_free()
			await process_frame
	else:
		app2.queue_free()
		await process_frame

	# --- world build failure: overlay, level.ready withheld, run not resumable --
	var app3 = scene.instantiate()
	root.add_child(app3)
	await process_frame
	await process_frame
	app3.catalog = FakeCatalog.new()
	app3.start_new_solo_game("Соня")
	var build_failed_shown: bool = await _wait_until(func() -> bool: return app3.get_screen_kind() == "error", 12.0)
	_check(build_failed_shown, "app: a world build failure shows the error overlay")
	_check(app3.get_last_status() == "waiting_level", "app: level.ready is withheld when the world failed to build")
	_check(app3.get_active_world() == null and app3.get_paused_world() == null, "app: the failed world is freed")
	_check(app3.get_game_screen() == null, "app: the game screen is disposed on build failure")
	var ov3 = app3.get_error_overlay()
	_check(ov3 != null and ov3.has_method("get_message") and str(ov3.get_message()).find("уровень") >= 0, "app: build-failure overlay explains that the level could not be loaded")
	_check(app3.session_client.is_idle(), "app: no command is left in flight after a build failure")
	app3.open_main_menu()
	await process_frame
	await process_frame
	_check(app3.get_screen_kind() == "menu", "app: build-failure overlay returns to the main menu")
	_check(not app3.has_paused_run(), "app: a failed world is not resumable")
	# A working catalog lets a fresh session recover on the same sidecar.
	app3.catalog = ContentCatalogScript.new()
	app3.start_new_solo_game("Соня")
	var running3 := func() -> bool:
		return app3.get_active_world() != null and app3.get_last_status() == "running"
	var recovered: bool = await _wait_until(running3, 12.0)
	_check(recovered, "app: with a working catalog a new game reaches running after a build failure")
	var pid5 := int(app3.session_client.supervisor._pid)
	_check(pid5 > 0, "app: third App has a sidecar process")
	app3.queue_free()
	await process_frame
	await process_frame
	await process_frame
	var gone5: bool = await _wait_until(func() -> bool: return not _pid_exists(pid5), 2.0)
	_check(gone5, "app: third App's sidecar stopped on free")
	await create_timer(0.3).timeout
