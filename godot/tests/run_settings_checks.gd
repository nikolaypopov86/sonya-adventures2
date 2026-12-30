extends SceneTree
## Settings file checks: SettingsStore, path resolution, App load/debounce/
## flush/reset and the Preferences reset dialog. Run with the same isolated
## SONYA_SETTINGS_PATH/SONYA_SAVE_DIR environment as the other suites; this
## script also sets its own unique temp paths.

const SettingsStoreScript := preload("res://app/settings_store.gd")
const WATCHDOG_SECONDS := 120.0

var _passed := 0
var _failed := 0
var _fail_messages: Array = []
var _old_save_dir := ""
var _old_settings_path := ""


func _initialize() -> void:
	_run.call_deferred()


func _on_watchdog() -> void:
	print("FAIL: settings checks timed out after %.0f s" % WATCHDOG_SECONDS)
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


func _wait_until(cond: Callable, timeout_sec: float = 3.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_sec * 1000.0)
	while Time.get_ticks_msec() < deadline:
		if bool(cond.call()):
			return true
		await create_timer(0.02).timeout
	return bool(cond.call())


func _defaults() -> Dictionary:
	return {
		"music_volume": 1.0,
		"sound_volume": 1.0,
		"timer_enabled": false,
		"fullscreen": true,
		"vsync": true,
		"hud_transparency": 0.1,
		"cat_palette": "orange",
		"network_port": 45454,
		"player_name": "",
	}


func _make_root(prefix: String) -> String:
	var root_path := OS.get_temp_dir().path_join(
		"sonya-settings-%s-%d-%d" % [prefix, Time.get_ticks_usec(), randi()]
	)
	DirAccess.make_dir_recursive_absolute(root_path)
	return root_path


func _write_text(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return
	file.store_string(text)
	file.close()


func _read_dict(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(path))
	return parsed if typeof(parsed) == TYPE_DICTIONARY else {}


func _spawn_app() -> Node:
	var scene: PackedScene = load("res://main.tscn")
	var app = scene.instantiate()
	root.add_child(app)
	await process_frame
	await process_frame
	return app


func _free_app(app) -> void:
	if app != null and is_instance_valid(app):
		app.queue_free()
	await process_frame
	await process_frame


func _restore_env() -> void:
	OS.set_environment("SONYA_SAVE_DIR", _old_save_dir)
	OS.set_environment("SONYA_SETTINGS_PATH", _old_settings_path)


func _run() -> void:
	var watchdog := create_timer(WATCHDOG_SECONDS, true, false, true)
	watchdog.timeout.connect(_on_watchdog)
	_old_save_dir = OS.get_environment("SONYA_SAVE_DIR")
	_old_settings_path = OS.get_environment("SONYA_SETTINGS_PATH")
	await process_frame
	_test_store_roundtrip_and_backup()
	_test_store_invalid_fields_and_errors()
	await _test_path_resolution()
	await _test_app_load_debounce_flush()
	await _test_reset_flow_and_ui()
	_restore_env()
	_finish()


func _finish() -> void:
	print("")
	print("=== Settings checks: %d passed, %d failed ===" % [_passed, _failed])
	for m in _fail_messages:
		print("  FAILED: " + m)
	quit(1 if _failed > 0 else 0)


func _test_store_roundtrip_and_backup() -> void:
	var dir_path := _make_root("store")
	var path := dir_path.path_join("settings.json")
	var store = SettingsStoreScript.new(path)
	var defaults := _defaults()
	var missing: Dictionary = store.load_raw(defaults)
	_check(not bool(missing.get("ok", true)), "settings store: missing file is not ok")
	_check_eq(str(missing.get("error", "x")), "", "settings store: missing file is not an error")
	_check_eq(str(missing.get("source", "")), "defaults", "settings store: missing file reports defaults")
	_check_eq(missing.get("data", {}).size(), 9, "settings store: missing file fills all nine keys")

	var values := defaults.duplicate(true)
	values["music_volume"] = 0.3
	values["sound_volume"] = 0.4
	values["timer_enabled"] = true
	values["fullscreen"] = false
	values["vsync"] = false
	values["hud_transparency"] = 0.7
	values["cat_palette"] = "blue"
	values["network_port"] = 46000
	values["player_name"] = "Аня"
	values["extra_key"] = "must not be persisted"
	var saved: Dictionary = store.save(values)
	_check(bool(saved.get("ok", false)), "settings store: save succeeds")
	_check(FileAccess.file_exists(path), "settings store: primary file is created")
	_check(not FileAccess.file_exists(path + ".tmp"), "settings store: no .tmp remains after save")
	_check(not FileAccess.file_exists(path + ".bak"), "settings store: no .bak remains after successful save")
	var raw := _read_dict(path)
	_check_eq(int(raw.get("schema_version", 0)), 1, "settings store: schema_version is 1")
	_check(not raw.has("extra_key"), "settings store: only persisted keys are written")
	var loaded: Dictionary = store.load_raw(defaults)
	_check(bool(loaded.get("ok", false)) and str(loaded.get("source", "")) == "primary",
		"settings store: valid primary is loaded")
	for key in SettingsStoreScript.PERSISTED_KEYS:
		_check_eq(loaded.get("data", {}).get(key), values[key],
			"settings store: round-trip preserves %s" % key)

	# A corrupt primary falls back to the backup and reports warnings.
	var backup_values := defaults.duplicate(true)
	backup_values["music_volume"] = 0.9
	var backup_payload := backup_values.duplicate(true)
	backup_payload["schema_version"] = 1
	_write_text(path + ".bak", JSON.stringify(backup_payload))
	_write_text(path, "{not JSON")
	var fallback: Dictionary = store.load_raw(defaults)
	_check(bool(fallback.get("ok", false)) and str(fallback.get("source", "")) == "backup",
		"settings store: corrupt primary falls back to .bak")
	_check(absf(float(fallback.get("data", {}).get("music_volume", 0.0)) - 0.9) < 0.001,
		"settings store: backup values are used")
	_check(not (fallback.get("warnings", []) as Array).is_empty(),
		"settings store: backup fallback reports a warning")
	DirAccess.remove_absolute(path + ".bak")


func _test_store_invalid_fields_and_errors() -> void:
	var dir_path := _make_root("invalid")
	var path := dir_path.path_join("settings.json")
	var store = SettingsStoreScript.new(path)
	var defaults := _defaults()
	var bad := defaults.duplicate(true)
	bad["schema_version"] = 1
	bad["music_volume"] = "loud"
	bad["sound_volume"] = 2.5
	bad["timer_enabled"] = 1
	bad["fullscreen"] = false
	bad["vsync"] = "yes"
	bad["hud_transparency"] = -0.5
	bad["cat_palette"] = 5
	bad["network_port"] = 70000
	bad["player_name"] = []
	_write_text(path, JSON.stringify(bad))
	var loaded: Dictionary = store.load_raw(defaults)
	_check(bool(loaded.get("ok", false)), "settings store: per-field validation keeps the file usable")
	var data: Dictionary = loaded.get("data", {})
	_check(absf(float(data.get("music_volume", 0.0)) - 1.0) < 0.001,
		"settings store: wrong-type volume falls back to default")
	_check(absf(float(data.get("sound_volume", 0.0)) - 1.0) < 0.001,
		"settings store: volume above 1 is clamped")
	_check_eq(data.get("timer_enabled"), false, "settings store: number is not a bool")
	_check_eq(data.get("fullscreen"), false, "settings store: valid bool in the same file is kept")
	_check_eq(data.get("vsync"), true, "settings store: invalid vsync falls back to default")
	_check(absf(float(data.get("hud_transparency", 1.0)) - 0.0) < 0.001,
		"settings store: negative transparency is clamped")
	_check_eq(str(data.get("cat_palette", "")), "orange", "settings store: non-string palette falls back")
	_check_eq(int(data.get("network_port", 0)), 45454, "settings store: out-of-range port falls back")
	_check_eq(str(data.get("player_name", "x")), "", "settings store: non-string name falls back")
	_check(not (loaded.get("warnings", []) as Array).is_empty(),
		"settings store: invalid fields are reported")

	var schema_bad := defaults.duplicate(true)
	schema_bad["schema_version"] = 2
	_write_text(path, JSON.stringify(schema_bad))
	var unsupported: Dictionary = store.load_raw(defaults)
	_check(not bool(unsupported.get("ok", true)), "settings store: unknown schema_version is rejected")
	_check(str(unsupported.get("error", "")).find("schema_version") >= 0,
		"settings store: schema error is explained")

	# An unwritable parent (a regular file blocks the directory) fails cleanly.
	var blocker := dir_path.path_join("blocker")
	_write_text(blocker, "x")
	var bad_store = SettingsStoreScript.new(blocker.path_join("settings.json"))
	var failed: Dictionary = bad_store.save(defaults)
	_check(not bool(failed.get("ok", true)) and str(failed.get("error", "")) != "",
		"settings store: unwritable path returns a write error")
	_check(FileAccess.file_exists(blocker) and FileAccess.get_file_as_string(blocker) == "x",
		"settings store: failed write does not touch the blocking file")


func _test_path_resolution() -> void:
	var scene: PackedScene = load("res://main.tscn")
	var app = scene.instantiate()
	OS.set_environment("SONYA_SETTINGS_PATH", "")
	_check_eq(app._resolve_settings_path("user://saves"), "user://settings.json",
		"settings path: default is next to user://saves/")
	_check_eq(app._resolve_settings_path("/tmp/game/saves"), "/tmp/game/settings.json",
		"settings path: SONYA_SAVE_DIR root resolves to its parent")
	_check_eq(app._resolve_settings_path("/tmp/game/saves/"), "/tmp/game/settings.json",
		"settings path: trailing slash is ignored")
	OS.set_environment("SONYA_SETTINGS_PATH", "/tmp/custom/settings.json")
	_check_eq(app._resolve_settings_path("/tmp/game/saves"), "/tmp/custom/settings.json",
		"settings path: SONYA_SETTINGS_PATH overrides the derived path")
	OS.set_environment("SONYA_SETTINGS_PATH", "")
	app.free()

	# Real App: with only SONYA_SAVE_DIR set the file is beside that directory.
	var root_path := _make_root("path")
	OS.set_environment("SONYA_SAVE_DIR", root_path.path_join("saves"))
	OS.set_environment("SONYA_SETTINGS_PATH", "")
	var real_app = await _spawn_app()
	_check_eq(real_app.get_settings_path(), root_path.path_join("settings.json"),
		"settings path: App follows SONYA_SAVE_DIR when no override is set")
	await _free_app(real_app)
	_check(FileAccess.file_exists(root_path.path_join("settings.json")),
		"settings path: normal app exit creates the file next to saves")


func _test_app_load_debounce_flush() -> void:
	var root_path := _make_root("app")
	var settings_path := root_path.path_join("settings.json")
	var save_path := root_path.path_join("saves")
	OS.set_environment("SONYA_SAVE_DIR", save_path)
	OS.set_environment("SONYA_SETTINGS_PATH", settings_path)
	var app = await _spawn_app()
	_check_eq(app.get_settings_path(), settings_path, "app settings: override path is used")
	var defaults: Dictionary = app._default_preferences()
	_check(not FileAccess.file_exists(settings_path),
		"app settings: missing file is not created on startup")
	_check(absf(app.audio.get_music_volume() - float(defaults["music_volume"])) < 0.001,
		"app settings: audio starts with default volume")

	# Debounce: a change waits ~400 ms before writing.
	app.set_sound_volume(0.3)
	_check(not FileAccess.file_exists(settings_path),
		"app settings: change schedules a write but does not write immediately")
	await create_timer(0.15).timeout
	_check(not FileAccess.file_exists(settings_path),
		"app settings: debounce has not fired after 150 ms")
	var appeared: bool = await _wait_until(func() -> bool: return FileAccess.file_exists(settings_path), 2.0)
	_check(appeared, "app settings: debounce writes the file")
	var raw := _read_dict(settings_path)
	_check(absf(float(raw.get("sound_volume", 0.0)) - 0.3) < 0.001,
		"app settings: debounced value reaches the file")

	# Rapid slider-like changes produce one final value.
	app.set_music_volume(0.2)
	app.set_music_volume(0.4)
	app.set_music_volume(0.6)
	await create_timer(0.6).timeout
	raw = _read_dict(settings_path)
	_check(absf(float(raw.get("music_volume", 0.0)) - 0.6) < 0.001,
		"app settings: rapid changes persist only the last value")

	# Immediate flush works and writes the latest state synchronously.
	app.set_hud_transparency(0.4)
	_check(app.flush_preferences(), "app settings: flush_preferences succeeds")
	raw = _read_dict(settings_path)
	_check(absf(float(raw.get("hud_transparency", 0.0)) - 0.4) < 0.001,
		"app settings: flush writes immediately")

	# Port and player name setters validate before marking dirty.
	_check(app.set_network_port(46000), "app settings: valid port is accepted")
	_check(not app.set_network_port(0), "app settings: port 0 is rejected")
	_check_eq(int(app.preferences.get("network_port", 0)), 46000,
		"app settings: rejected port leaves the previous value")
	_check(app.set_player_name("  Анна  "), "app settings: valid name is accepted")
	_check_eq(str(app.preferences.get("player_name", "")), "Анна",
		"app settings: player name is normalized")
	_check(not app.set_player_name("!!!"), "app settings: invalid name is rejected")
	_check_eq(str(app.preferences.get("player_name", "")), "Анна",
		"app settings: rejected name leaves the previous value")
	app.set_cat_palette("blue")
	_check(app.flush_preferences(), "app settings: flush after port/name/palette")
	raw = _read_dict(settings_path)
	_check_eq(int(raw.get("network_port", 0)), 46000, "app settings: port is persisted")
	_check_eq(str(raw.get("player_name", "")), "Анна", "app settings: name is persisted")
	_check_eq(str(raw.get("cat_palette", "")), "blue", "app settings: palette is persisted")

	# Exit flushes even when the debounce has not fired.
	app.set_timer_enabled(true)
	raw = _read_dict(settings_path)
	_check_eq(raw.get("timer_enabled"), false,
		"app settings: pending timer change is not on disk yet")
	await _free_app(app)
	raw = _read_dict(settings_path)
	_check_eq(raw.get("timer_enabled"), true, "app settings: exit flushes a pending change")

	# A fresh App loads every persisted value and does not mark it dirty.
	var app2 = await _spawn_app()
	_check(absf(app2.audio.get_music_volume() - 0.6) < 0.001,
		"app settings: loaded music volume reaches AudioService")
	_check(absf(app2.audio.get_sound_volume() - 0.3) < 0.001,
		"app settings: loaded sound volume reaches AudioService")
	_check(absf(float(app2.preferences.get("hud_transparency", 0.0)) - 0.4) < 0.001,
		"app settings: loaded HUD transparency is applied")
	_check_eq(str(app2.preferences.get("cat_palette", "")), "blue",
		"app settings: loaded palette is available to new games")
	_check_eq(int(app2.preferences.get("network_port", 0)), 46000,
		"app settings: loaded port is available")
	_check_eq(str(app2.preferences.get("player_name", "")), "Анна",
		"app settings: loaded player name is available")
	_check_eq(app2.preferences.get("timer_enabled"), true,
		"app settings: loaded timer preference is kept")
	var before_text := FileAccess.get_file_as_string(settings_path)
	await create_timer(0.6).timeout
	_check_eq(FileAccess.get_file_as_string(settings_path), before_text,
		"app settings: startup load does not trigger a write")
	_check(not FileAccess.file_exists(settings_path + ".tmp") and not FileAccess.file_exists(settings_path + ".bak"),
		"app settings: no temporary files remain after normal saves")

	# Reset applies all defaults and writes synchronously.
	var defaults2: Dictionary = app2._default_preferences()
	_check(app2.reset_preferences(), "app settings: reset_preferences succeeds outside LAN")
	for key in SettingsStoreScript.PERSISTED_KEYS:
		_check_eq(app2.preferences.get(key), defaults2.get(key),
			"app settings: reset restores %s" % key)
	raw = _read_dict(settings_path)
	for key in SettingsStoreScript.PERSISTED_KEYS:
		if key == "network_port":
			_check_eq(int(raw.get(key, 0)), int(defaults2.get(key, 0)),
				"app settings: reset writes %s to disk" % key)
		else:
			_check_eq(raw.get(key), defaults2.get(key),
				"app settings: reset writes %s to disk" % key)

	# Reset is rejected while a LAN match is active.
	app2.set_sound_volume(0.2)
	app2.flush_preferences()
	app2._network_game_active = true
	var before_guard: Dictionary = app2.preferences.duplicate(true)
	_check(not app2.reset_preferences(), "app settings: reset is rejected in an active LAN match")
	_check_eq(app2.preferences, before_guard, "app settings: LAN reset guard keeps preferences unchanged")
	app2._network_game_active = false
	await _free_app(app2)

	# Corrupt primary with no backup starts from defaults.
	_write_text(settings_path, "{broken")
	var app3 = await _spawn_app()
	_check_eq(str(app3.preferences.get("cat_palette", "")), "orange",
		"app settings: corrupt file falls back to default palette")
	_check_eq(int(app3.preferences.get("network_port", 0)), 45454,
		"app settings: corrupt file falls back to default port")
	_check_eq(str(app3.preferences.get("player_name", "")), "",
		"app settings: corrupt file falls back to empty name")
	await _free_app(app3)


func _test_reset_flow_and_ui() -> void:
	var root_path := _make_root("ui")
	var settings_path := root_path.path_join("settings.json")
	OS.set_environment("SONYA_SAVE_DIR", root_path.path_join("saves"))
	OS.set_environment("SONYA_SETTINGS_PATH", settings_path)
	var app = await _spawn_app()
	app.set_sound_volume(0.3)
	app.set_cat_palette("blue")
	app.set_network_port(46000)
	app.set_player_name("Аня")
	check_flush_ok(app, "reset-ui: preparation flush")
	app.open_preferences()
	await process_frame
	await process_frame
	var screen = app.get_current_screen()
	_check(screen != null and app.get_screen_kind() == "preferences",
		"reset-ui: Preferences opens")
	var reset_button: Button = screen.get_reset_button()
	_check(reset_button != null, "reset-ui: reset button exists in menu context")
	if reset_button == null:
		await _free_app(app)
		return
	_check(screen.get_reset_confirm_button() != null and screen.get_reset_cancel_button() != null,
		"reset-ui: confirmation dialog has both actions")
	var port_field: LineEdit = screen.get_network_port_field()
	_check_eq(port_field.get_focus_neighbor(SIDE_BOTTOM), port_field.get_path_to(reset_button),
		"reset-ui: port field links to the reset button in the right focus chain")
	_check_eq(reset_button.get_focus_neighbor(SIDE_BOTTOM),
		reset_button.get_path_to(screen.get_palette_button("orange")),
		"reset-ui: reset button wraps to the first palette button")
	var saved_pill: Control = screen.find_child("SettingsSavedPill", true, false)
	_check(saved_pill != null, "reset-ui: autosave note is shown next to reset")
	_check(screen.find_child("PlayfulNoteWrap", true, false) == null,
		"reset-ui: decorative note yields to the reset row in menu context")

	reset_button.pressed.emit()
	await process_frame
	await process_frame
	_check(screen.is_reset_dialog_open(), "reset-ui: reset button opens the confirmation modal")
	_check(screen.get_reset_text().find("Сохранения партий останутся на месте") >= 0,
		"reset-ui: confirmation says game saves stay intact")
	_check(root.gui_get_focus_owner() == screen.get_reset_cancel_button(),
		"reset-ui: focus starts on Cancel in the reset modal")
	screen.get_reset_cancel_button().pressed.emit()
	await process_frame
	await process_frame
	_check(not screen.is_reset_dialog_open(), "reset-ui: Cancel closes the modal")
	_check(absf(float(app.preferences.get("sound_volume", 0.0)) - 0.3) < 0.001,
		"reset-ui: Cancel keeps the current settings")
	_check(root.gui_get_focus_owner() == reset_button,
		"reset-ui: Cancel returns focus to the reset button")

	reset_button.pressed.emit()
	await process_frame
	await process_frame
	var cancel_event := InputEventAction.new()
	cancel_event.action = "ui_cancel"
	cancel_event.pressed = true
	screen._unhandled_input(cancel_event)
	await process_frame
	_check(not screen.is_reset_dialog_open() and app.get_screen_kind() == "preferences",
		"reset-ui: Esc closes the modal and stays on Preferences")

	reset_button.pressed.emit()
	await process_frame
	await process_frame
	screen.get_reset_confirm_button().pressed.emit()
	await process_frame
	await process_frame
	_check(not screen.is_reset_dialog_open(), "reset-ui: confirm closes the modal")
	_check_eq(str(app.preferences.get("cat_palette", "")), "orange",
		"reset-ui: confirm resets the palette")
	_check_eq(int(app.preferences.get("network_port", 0)), 45454,
		"reset-ui: confirm resets the port")
	_check_eq(str(app.preferences.get("player_name", "")), "",
		"reset-ui: confirm clears the network name")
	_check(absf(float(screen.get_sound_slider().value) - 1.0) < 0.001,
		"reset-ui: confirm updates the sound slider")
	_check_eq(screen.get_network_port_field().text, "45454",
		"reset-ui: confirm updates the port field")
	_check_eq(screen.get_selected_palette(), "orange",
		"reset-ui: confirm updates the palette selection")
	_check_eq(app.get_screen_kind(), "preferences",
		"reset-ui: the player stays on Preferences after reset")
	var raw := _read_dict(settings_path)
	_check_eq(str(raw.get("cat_palette", "")), "orange",
		"reset-ui: confirm writes the defaults immediately")
	_check_eq(int(raw.get("network_port", 0)), 45454,
		"reset-ui: reset writes the default port")
	await _free_app(app)


func check_flush_ok(app, message: String) -> void:
	_check(app.flush_preferences(), message)
