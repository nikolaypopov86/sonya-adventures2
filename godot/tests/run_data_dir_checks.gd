extends SceneTree
## Data folder checks: bootstrap.json (DataDirStore), env priority, path
## validation, marker, free space, migration/rollback, first-run/recovery
## wizard, App startup refactor and the Preferences "Папка данных" row.
##
## All paths are isolated temp directories; the real user:// bootstrap is never
## touched. Run like the other suites:
##   SONYA_SAVE_DIR=... SONYA_SETTINGS_PATH=... godot --headless --path godot \
##     --script res://tests/run_data_dir_checks.gd

const DataDirStoreScript := preload("res://app/data_dir_store.gd")
const SettingsStoreScript := preload("res://app/settings_store.gd")
const SaveStoreScript := preload("res://saves/save_store.gd")
const WATCHDOG_SECONDS := 240.0
const MIN_FREE := 64 * 1024 * 1024

var _passed := 0
var _failed := 0
var _fail_messages: Array = []
var _old_env: Dictionary = {}


func _initialize() -> void:
	_run.call_deferred()


func _on_watchdog() -> void:
	print("FAIL: data dir checks timed out after %.0f s" % WATCHDOG_SECONDS)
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
		"sonya-datadir-%s-%d-%d" % [prefix, Time.get_ticks_usec(), randi()]
	)
	DirAccess.make_dir_recursive_absolute(root_path)
	return root_path


func _write_text(path: String, text: String) -> void:
	var parent := path.get_base_dir()
	if parent != "" and not DirAccess.dir_exists_absolute(parent):
		DirAccess.make_dir_recursive_absolute(parent)
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return
	file.store_string(text)
	file.close()


func _read_text(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	return FileAccess.get_file_as_string(path)


func _spawn_app() -> Node:
	var scene: PackedScene = load("res://main.tscn")
	var app = scene.instantiate()
	root.add_child(app)
	await process_frame
	await process_frame
	await process_frame
	return app


func _free_app(app) -> void:
	if app != null and is_instance_valid(app):
		app.queue_free()
	await process_frame
	await process_frame


func _save_env() -> void:
	for key in ["SONYA_SAVE_DIR", "SONYA_SETTINGS_PATH", "SONYA_BOOTSTRAP_PATH", "HOME", "XDG_CONFIG_HOME"]:
		_old_env[key] = OS.get_environment(key)


func _restore_env() -> void:
	for key in _old_env:
		OS.set_environment(str(key), str(_old_env[key]))


func _clear_sonya_env() -> void:
	OS.set_environment("SONYA_SAVE_DIR", "")
	OS.set_environment("SONYA_SETTINGS_PATH", "")
	OS.set_environment("SONYA_BOOTSTRAP_PATH", "")


func _run() -> void:
	var watchdog := create_timer(WATCHDOG_SECONDS, true, false, true)
	watchdog.timeout.connect(_on_watchdog)
	_save_env()
	_clear_sonya_env()
	await process_frame
	_test_bootstrap_path_rules()
	_test_validate_data_dir()
	_test_bootstrap_roundtrip_and_fallback()
	_test_marker_inspect_ensure()
	_test_resolve_startup_rules()
	_test_migration()
	await _test_app_with_bootstrap()
	await _test_app_env_mode()
	await _test_wizard_flow()
	await _test_preferences_change_flow()
	_restore_env()
	_finish()


func _finish() -> void:
	print("")
	print("=== Data dir checks: %d passed, %d failed ===" % [_passed, _failed])
	for message in _fail_messages:
		print("  FAILED: " + message)
	quit(1 if _failed > 0 else 0)


# ---------------------------------------------------------------------------
# Pure path rules
# ---------------------------------------------------------------------------


func _test_bootstrap_path_rules() -> void:
	print("-- bootstrap path rules")
	var linux_env := {"HOME": "/home/sonya", "XDG_CONFIG_HOME": "", "SONYA_BOOTSTRAP_PATH": ""}
	_check_eq(
		DataDirStoreScript.resolve_bootstrap_path("Linux", linux_env),
		"/home/sonya/.config/sonya-adventures/bootstrap.json", "linux default bootstrap path"
	)
	linux_env["XDG_CONFIG_HOME"] = "/var/cfg"
	_check_eq(
		DataDirStoreScript.resolve_bootstrap_path("Linux", linux_env),
		"/var/cfg/sonya-adventures/bootstrap.json", "linux XDG_CONFIG_HOME bootstrap path"
	)
	_check_eq(
		DataDirStoreScript.resolve_bootstrap_path("macOS", {"HOME": "/Users/sonya", "SONYA_BOOTSTRAP_PATH": ""}),
		"/Users/sonya/Library/Application Support/SonyaAdventures/bootstrap.json", "macos bootstrap path"
	)
	_check_eq(
		DataDirStoreScript.resolve_bootstrap_path("Windows", {
			"APPDATA": "C:\\Users\\sonya\\AppData\\Roaming", "SONYA_BOOTSTRAP_PATH": "",
		}),
		"C:\\Users\\sonya\\AppData\\Roaming\\SonyaAdventures\\bootstrap.json", "windows bootstrap path"
	)
	_check_eq(
		DataDirStoreScript.resolve_bootstrap_path("Linux", {
			"HOME": "/home/sonya", "SONYA_BOOTSTRAP_PATH": "/tmp/custom/bootstrap.json",
		}),
		"/tmp/custom/bootstrap.json", "SONYA_BOOTSTRAP_PATH overrides the bootstrap location"
	)
	_check(not DataDirStoreScript.env_override_present({"SONYA_SAVE_DIR": "", "SONYA_SETTINGS_PATH": ""}),
		"no env override by default")
	_check(DataDirStoreScript.env_override_present({"SONYA_SAVE_DIR": "/tmp/saves", "SONYA_SETTINGS_PATH": ""}),
		"SONYA_SAVE_DIR is an env override")
	_check(DataDirStoreScript.env_override_present({"SONYA_SAVE_DIR": "", "SONYA_SETTINGS_PATH": "/tmp/settings.json"}),
		"SONYA_SETTINGS_PATH is an env override")
	_check(not DataDirStoreScript.env_override_present({
		"SONYA_SAVE_DIR": "", "SONYA_SETTINGS_PATH": "", "SONYA_BOOTSTRAP_PATH": "/tmp/bootstrap.json",
	}), "SONYA_BOOTSTRAP_PATH alone does not disable the wizard")
	_check_eq(
		DataDirStoreScript.trim_trailing(DataDirStoreScript.to_absolute(ProjectSettings.globalize_path("user://"))),
		DataDirStoreScript.default_data_dir(), "default data dir is the globalized user:// directory"
	)


func _test_validate_data_dir() -> void:
	print("-- validate data dir")
	var env := {
		"HOME": "/Users/sonya", "USER": "sonya", "XDG_CONFIG_HOME": "",
		"SystemRoot": "C:\\Windows", "ProgramFiles": "C:\\Program Files",
		"ProgramFiles(x86)": "C:\\Program Files (x86)", "ProgramData": "C:\\ProgramData",
		"APPDATA": "C:\\Users\\sonya\\AppData\\Roaming", "LOCALAPPDATA": "C:\\Users\\sonya\\AppData\\Local",
		"USERPROFILE": "C:\\Users\\sonya",
	}
	for bad in ["", "relative/path", "user://data", "~/data", "/", "/Users/sonya", "/Users/sonya/",
			"/Users", "/etc", "/etc/sonya", "/usr/local/share", "/Library", "/System/Library", "/Applications"]:
		var result: Dictionary = DataDirStoreScript.validate_data_dir(bad, "macOS", env)
		_check(not bool(result.get("ok", true)), "rejects unix path: '%s'" % bad)
		_check(str(result.get("error", "")) != "", "gives a diagnostic for: '%s'" % bad)
	for good in ["/Users/sonya/Games/SonyaData", "/tmp/sonya-data-test", "/var/folders/xx/sonya/data", "/Volumes/USB/Sonya"]:
		_check(bool(DataDirStoreScript.validate_data_dir(good, "macOS", env).get("ok", false)),
			"accepts unix data dir: '%s'" % good)
	_check_eq(
		str(DataDirStoreScript.validate_data_dir("/Users/sonya/Data/", "macOS", env).get("abs_path", "")),
		"/Users/sonya/Data", "trailing slash is trimmed"
	)
	# Windows rules (simulated on any host).
	for bad_win in ["", "SonyaData", "C:\\", "D:/", "C:\\Users\\sonya", "C:\\Windows", "C:\\Windows\\Temp",
			"C:\\Program Files\\Sonya", "/Users/sonya/Data"]:
		_check(not bool(DataDirStoreScript.validate_data_dir(bad_win, "Windows", env).get("ok", true)),
			"rejects windows path: '%s'" % bad_win)
	for good_win in ["C:\\Users\\sonya\\SonyaData", "D:\\Games\\Sonya Adventures"]:
		_check(bool(DataDirStoreScript.validate_data_dir(good_win, "Windows", env).get("ok", false)),
			"accepts windows data dir: '%s'" % good_win)


# ---------------------------------------------------------------------------
# Bootstrap file
# ---------------------------------------------------------------------------


func _test_bootstrap_roundtrip_and_fallback() -> void:
	print("-- bootstrap roundtrip")
	var root := _make_root("bootstrap")
	var bp := root.path_join("cfg").path_join("bootstrap.json")
	var target := root.path_join("data")
	DirAccess.make_dir_recursive_absolute(target)
	var store = DataDirStoreScript.new(bp)
	var missing: Dictionary = store.read_bootstrap()
	_check(not bool(missing.get("ok", true)) and str(missing.get("source", "")) == "missing",
		"missing bootstrap reports source=missing")
	var written: Dictionary = store.write_bootstrap(target)
	_check(bool(written.get("ok", false)), "write_bootstrap succeeds")
	_check(FileAccess.file_exists(bp), "bootstrap file exists")
	_check(not FileAccess.file_exists(bp + ".tmp") and not FileAccess.file_exists(bp + ".bak"),
		"no .tmp/.bak left after a successful bootstrap write")
	var parsed = JSON.parse_string(_read_text(bp))
	_check(typeof(parsed) == TYPE_DICTIONARY and int(parsed.get("schema_version", 0)) == 1
		and str(parsed.get("data_dir", "")) == target, "bootstrap JSON stores schema 1 + absolute path")
	var loaded: Dictionary = store.read_bootstrap()
	_check(bool(loaded.get("ok", false)) and str(loaded.get("source", "")) == "primary",
		"valid bootstrap is read from primary")
	_check_eq(str(loaded.get("data", {}).get("data_dir", "")), target, "bootstrap returns the data dir")
	_check(not bool(store.write_bootstrap("relative").get("ok", true)), "write_bootstrap rejects relative paths")
	_check(not bool(store.write_bootstrap("/").get("ok", true)), "write_bootstrap rejects /")
	_check(not bool(store.write_bootstrap("user://data").get("ok", true)), "write_bootstrap rejects user://")

	# Corrupt primary, no backup -> invalid with a diagnostic.
	_write_text(bp, "{ not json")
	var corrupt: Dictionary = store.read_bootstrap()
	_check(not bool(corrupt.get("ok", true)), "corrupt bootstrap is rejected")
	_check_eq(str(corrupt.get("source", "")), "invalid", "corrupt bootstrap reports source=invalid")
	_check(str(corrupt.get("error", "")) != "", "corrupt bootstrap reports an error")

	# Valid backup is used when the primary is corrupt.
	_write_text(bp, JSON.stringify({"schema_version": 1, "data_dir": target}, "  "))
	_write_text(bp + ".bak", JSON.stringify({"schema_version": 1, "data_dir": target}, "  "))
	_write_text(bp, "{ broken")
	var backup: Dictionary = store.read_bootstrap()
	_check(bool(backup.get("ok", false)), "valid backup is used when primary is corrupt")
	_check_eq(str(backup.get("source", "")), "backup", "backup fallback reports source=backup")
	_check(backup.get("warnings", []).size() > 0, "backup fallback reports a warning")

	# Wrong schema / relative path / user:// path.
	for bad_payload in [
		{"schema_version": 2, "data_dir": target},
		{"schema_version": "1", "data_dir": target},
		{"schema_version": 1, "data_dir": "relative/path"},
		{"schema_version": 1, "data_dir": "user://data"},
		{"schema_version": 1},
		{"schema_version": 1, "data_dir": "/"},
	]:
		if FileAccess.file_exists(bp + ".bak"):
			DirAccess.remove_absolute(bp + ".bak")
		_write_text(bp, JSON.stringify(bad_payload, "  "))
		var result: Dictionary = store.read_bootstrap()
		_check(not bool(result.get("ok", true)), "invalid bootstrap payload is rejected: %s" % str(bad_payload))

	# SONYA_BOOTSTRAP_PATH only changes the bootstrap location.
	var custom := root.path_join("custom").path_join("bootstrap.json")
	OS.set_environment("SONYA_BOOTSTRAP_PATH", custom)
	var env_store = DataDirStoreScript.new()
	_check_eq(DataDirStoreScript.to_absolute(env_store.path), custom,
		"DataDirStore() honours SONYA_BOOTSTRAP_PATH")
	OS.set_environment("SONYA_BOOTSTRAP_PATH", "")
	_check(DataDirStoreScript.resolve_bootstrap_path() != custom,
		"default bootstrap path is used when the override is cleared")


# ---------------------------------------------------------------------------
# Marker, inspection, ensure
# ---------------------------------------------------------------------------


func _test_marker_inspect_ensure() -> void:
	print("-- marker / inspect / ensure")
	var root := _make_root("inspect")
	var target := root.path_join("data")
	var before: Dictionary = DataDirStoreScript.inspect_data_dir(target)
	_check(bool(before.get("ok", false)), "inspect: nonexistent target is a valid path")
	_check(not bool(before.get("exists", true)), "inspect: nonexistent target reports exists=false")
	_check(bool(before.get("is_empty", false)), "inspect: nonexistent target is empty")
	_check(bool(before.get("writable_checked", false)) and bool(before.get("writable", false)),
		"inspect: nonexistent target checks nearest ancestor writability")
	_check(bool(before.get("free_bytes_available", false)) and int(before.get("free_bytes", 0)) > 0,
		"inspect: free space is reported")
	_check_eq(int(before.get("required_bytes", 0)), MIN_FREE, "inspect: minimum free bytes is 64 MiB")
	_check(bool(before.get("free_ok", false)), "inspect: enough free space on temp")

	var ensured: Dictionary = DataDirStoreScript.ensure_data_dir(target, "0.8.0")
	_check(bool(ensured.get("ok", false)) and bool(ensured.get("created", false)),
		"ensure_data_dir creates the folder")
	_check(DirAccess.dir_exists_absolute(target), "ensure_data_dir: folder exists")
	_check(DirAccess.dir_exists_absolute(target.path_join("saves")), "ensure_data_dir: saves/ exists")
	_check(FileAccess.file_exists(DataDirStoreScript.marker_path(target)), "ensure_data_dir: marker exists")
	var marker: Dictionary = DataDirStoreScript.read_marker(target)
	_check(bool(marker.get("ok", false)), "marker is valid")
	_check_eq(str(marker.get("data", {}).get("created_by", "")), "sonya-adventures", "marker created_by")
	_check_eq(int(marker.get("data", {}).get("schema_version", 0)), 1, "marker schema_version")
	_check_eq(str(marker.get("data", {}).get("app_version", "")), "0.8.0", "marker app_version")

	var after: Dictionary = DataDirStoreScript.inspect_data_dir(target)
	_check(bool(after.get("exists", false)) and bool(after.get("has_marker", false))
		and bool(after.get("marker_valid", false)) and bool(after.get("has_data", false)),
		"inspect recognises the created data folder")
	_check(not bool(after.get("is_empty", true)), "inspect: created folder is not empty")

	_write_text(target.path_join("saves").path_join("s1").path_join("meta.json"), "{}")
	_write_text(target.path_join("saves").path_join("s2").path_join("meta.json"), "{}")
	_write_text(target.path_join("saves").path_join("s3").path_join("thumb_0001.png"), "x")
	_write_text(target.path_join("settings.json"), "{}")
	var with_data: Dictionary = DataDirStoreScript.inspect_data_dir(target)
	_check_eq(int(with_data.get("saves_count", -1)), 2, "inspect counts saves with meta.json")
	_check(bool(with_data.get("has_settings", false)), "inspect sees settings.json")
	_check(bool(with_data.get("has_data", false)) and bool(with_data.get("has_saves", false)),
		"inspect reports existing data")

	# Not enough free space: extra_bytes pushes the requirement over any disk.
	var huge := 1024 * 1024 * 1024 * 1024 * 1024
	var tight: Dictionary = DataDirStoreScript.inspect_data_dir(root.path_join("other"), "", {}, huge)
	_check(not bool(tight.get("free_ok", true)), "inspect: huge extra requirement fails the free-space check")
	var huge_dir := root.path_join("huge")
	var refused: Dictionary = DataDirStoreScript.ensure_data_dir(huge_dir, "0.8.0", "", {}, huge)
	_check(not bool(refused.get("ok", true)), "ensure_data_dir refuses when free space is insufficient")
	_check(str(refused.get("error", "")).contains("Недостаточно"), "ensure_data_dir reports the space problem")
	_check(not DirAccess.dir_exists_absolute(huge_dir), "ensure_data_dir did not create a folder on space failure")
	_check(not bool(DataDirStoreScript.ensure_data_dir("/", "0.8.0").get("ok", true)),
		"ensure_data_dir rejects root")

	# Corrupt marker is detected.
	_write_text(DataDirStoreScript.marker_path(target), "{ broken")
	var bad_marker: Dictionary = DataDirStoreScript.read_marker(target)
	_check(not bool(bad_marker.get("ok", true)), "corrupt marker is rejected")
	_write_text(DataDirStoreScript.marker_path(target), JSON.stringify({"schema_version": 1, "created_by": "someone-else"}))
	_check(not bool(DataDirStoreScript.read_marker(target).get("ok", true)), "marker with foreign created_by is rejected")

	# Directory size helper.
	var size_root := root.path_join("size")
	_write_text(size_root.path_join("a.bin"), "12345")
	_write_text(size_root.path_join("sub").path_join("b.bin"), "123")
	_check_eq(DataDirStoreScript.dir_size(size_root), 8, "dir_size sums file sizes recursively")


# ---------------------------------------------------------------------------
# Startup resolution (env > bootstrap > wizard/recovery)
# ---------------------------------------------------------------------------


func _test_resolve_startup_rules() -> void:
	print("-- startup resolution")
	var root := _make_root("resolve")
	var bp := root.path_join("cfg").path_join("bootstrap.json")
	var base_env := {
		"SONYA_BOOTSTRAP_PATH": bp, "SONYA_SAVE_DIR": "", "SONYA_SETTINGS_PATH": "",
	}
	var save_dir := root.path_join("custom").path_join("saves")
	var settings_file := root.path_join("custom").path_join("settings.json")
	var env_mode := {
		"SONYA_BOOTSTRAP_PATH": bp, "SONYA_SAVE_DIR": save_dir, "SONYA_SETTINGS_PATH": settings_file,
	}
	var resolved_env: Dictionary = DataDirStoreScript.resolve_startup(env_mode)
	_check_eq(str(resolved_env.get("mode", "")), "env", "env override wins")
	_check_eq(str(resolved_env.get("save_root", "")), save_dir, "env save_root")
	_check_eq(str(resolved_env.get("settings_path", "")), settings_file, "env settings_path")
	var only_save := {"SONYA_BOOTSTRAP_PATH": bp, "SONYA_SAVE_DIR": save_dir, "SONYA_SETTINGS_PATH": ""}
	var resolved_save: Dictionary = DataDirStoreScript.resolve_startup(only_save)
	_check_eq(str(resolved_save.get("settings_path", "")), root.path_join("custom").path_join("settings.json"),
		"settings.json sits next to saves for SONYA_SAVE_DIR")
	var only_settings := {"SONYA_BOOTSTRAP_PATH": bp, "SONYA_SAVE_DIR": "", "SONYA_SETTINGS_PATH": settings_file}
	var resolved_settings: Dictionary = DataDirStoreScript.resolve_startup(only_settings)
	_check_eq(str(resolved_settings.get("save_root", "")), "user://saves", "SONYA_SETTINGS_PATH alone keeps user://saves")
	# Invalid bootstrap never blocks env overrides.
	_write_text(bp, "garbage")
	_check_eq(str(DataDirStoreScript.resolve_startup(env_mode).get("mode", "")), "env",
		"env override still wins with a corrupt bootstrap")

	# Missing bootstrap -> wizard with the default data folder.
	DirAccess.remove_absolute(bp)
	var missing: Dictionary = DataDirStoreScript.resolve_startup(base_env)
	_check_eq(str(missing.get("mode", "")), "wizard", "missing bootstrap -> wizard")
	_check(str(missing.get("error", "")) == "", "missing bootstrap is not an error")
	_check_eq(str(missing.get("data_dir", "")), DataDirStoreScript.default_data_dir(),
		"wizard default is the current user:// folder")

	# Invalid bootstrap -> wizard with diagnostics.
	_write_text(bp, "{ broken")
	var invalid: Dictionary = DataDirStoreScript.resolve_startup(base_env)
	_check_eq(str(invalid.get("mode", "")), "wizard", "invalid bootstrap -> wizard")
	_check(str(invalid.get("error", "")) != "", "invalid bootstrap reports a diagnostic")
	_write_text(bp, JSON.stringify({"schema_version": 1, "data_dir": "relative"}))
	_check(str(DataDirStoreScript.resolve_startup(base_env).get("mode", "")) == "wizard",
		"bootstrap with a relative path -> wizard")

	# Valid bootstrap + existing folder -> bootstrap mode.
	var data := root.path_join("data")
	DataDirStoreScript.ensure_data_dir(data, "0.8.0")
	var store = DataDirStoreScript.new(bp)
	_check(bool(store.write_bootstrap(data).get("ok", false)), "bootstrap written for existing folder")
	var boot: Dictionary = DataDirStoreScript.resolve_startup(base_env)
	_check_eq(str(boot.get("mode", "")), "bootstrap", "valid bootstrap -> bootstrap mode")
	_check_eq(str(boot.get("save_root", "")), data.path_join("saves"), "bootstrap save_root")
	_check_eq(str(boot.get("settings_path", "")), data.path_join("settings.json"), "bootstrap settings_path")
	_check_eq(str(boot.get("data_dir", "")), data, "bootstrap data_dir")

	# Valid bootstrap + missing folder -> recovery, nothing is created/deleted.
	var gone := root.path_join("gone")
	var store2 = DataDirStoreScript.new(bp)
	_check(bool(store2.write_bootstrap(gone).get("ok", false)), "bootstrap written for missing folder")
	var recovery: Dictionary = DataDirStoreScript.resolve_startup(base_env)
	_check_eq(str(recovery.get("mode", "")), "recovery", "missing data folder -> recovery")
	_check(str(recovery.get("error", "")).contains(gone), "recovery error names the missing path")
	_check(not DirAccess.dir_exists_absolute(gone), "recovery does not create the missing folder")

	# Valid bootstrap + file instead of folder (unavailable) -> recovery.
	var not_a_dir := root.path_join("file-not-dir")
	_write_text(not_a_dir, "x")
	_check(bool(store2.write_bootstrap(not_a_dir).get("ok", false)), "bootstrap written for non-folder path")
	var recovery2: Dictionary = DataDirStoreScript.resolve_startup(base_env)
	_check_eq(str(recovery2.get("mode", "")), "recovery", "non-folder data path -> recovery")
	_check_eq(str(recovery2.get("data_dir", "")), not_a_dir, "recovery keeps the configured data path")


# ---------------------------------------------------------------------------
# Migration / rollback
# ---------------------------------------------------------------------------


func _test_migration() -> void:
	print("-- migration / rollback")
	var root := _make_root("migrate")
	var src := root.path_join("src")
	_write_text(src.path_join("settings.json"), "{\"schema_version\":1,\"music_volume\":0.5}")
	_write_text(src.path_join("saves").path_join("s1").path_join("meta.json"), "{\"id\":\"s1\"}")
	_write_text(src.path_join("saves").path_join("s1").path_join("thumb_0001.png"), "png-bytes")
	_write_text(src.path_join("saves").path_join("s2").path_join("meta.json"), "{\"id\":\"s2\"}")
	var src_settings_sha := DataDirStoreScript.sha256_file(src.path_join("settings.json"))

	var dst := root.path_join("dst")
	var result: Dictionary = DataDirStoreScript.migrate_data_dir(src, dst, "0.8.0")
	_check(bool(result.get("ok", false)), "migration to an empty folder succeeds: " + str(result.get("error", "")))
	_check_eq(int(result.get("copied_files", -1)), 4, "migration reports copied file count")
	_check(FileAccess.file_exists(dst.path_join("settings.json")), "settings.json migrated")
	_check(FileAccess.file_exists(dst.path_join("saves").path_join("s1").path_join("meta.json")), "saves migrated")
	_check(FileAccess.file_exists(dst.path_join("saves").path_join("s1").path_join("thumb_0001.png")),
		"thumbnails migrated")
	_check_eq(DataDirStoreScript.sha256_file(dst.path_join("settings.json")), src_settings_sha,
		"migrated settings checksum matches")
	_check(bool(DataDirStoreScript.read_marker(dst).get("ok", false)), "migration writes the data marker")
	_check(FileAccess.file_exists(src.path_join("settings.json"))
		and FileAccess.file_exists(src.path_join("saves").path_join("s1").path_join("meta.json")),
		"source folder is untouched by migration")
	var leftovers := 0
	for entry in DataDirStoreScript.glob_entries(dst):
		if str(entry).begins_with(".sonya-staging-"):
			leftovers += 1
	_check_eq(leftovers, 0, "no staging folder remains after migration")

	# Target with existing data is never merged automatically.
	var existing: Dictionary = DataDirStoreScript.migrate_data_dir(src, dst, "0.8.0")
	_check(not bool(existing.get("ok", true)), "migration refuses a target that already has data")
	_check_eq(str(existing.get("reason", "")), "has_data", "migration reports reason=has_data")
	# Same folder / nested folders.
	_check_eq(str(DataDirStoreScript.migrate_data_dir(src, src, "0.8.0").get("reason", "")), "same",
		"migration refuses the same folder")
	_check_eq(str(DataDirStoreScript.migrate_data_dir(src, src.path_join("saves").path_join("inner"), "0.8.0").get("reason", "")),
		"nested", "migration refuses a folder nested in the source")
	_check_eq(str(DataDirStoreScript.migrate_data_dir(src, root, "0.8.0").get("reason", "")), "nested",
		"migration refuses a parent folder of the source")
	_check_eq(str(DataDirStoreScript.migrate_data_dir(src, "relative", "0.8.0").get("reason", "")), "invalid_target",
		"migration refuses a relative target")
	var missing_src: Dictionary = DataDirStoreScript.migrate_data_dir(root.path_join("nope"), root.path_join("dst2"), "0.8.0")
	_check_eq(str(missing_src.get("reason", "")), "source_missing", "migration refuses a missing source")

	# Rollback removes everything copied into the previously empty target.
	var dst3 := root.path_join("dst3")
	var moved: Dictionary = DataDirStoreScript.migrate_data_dir(src, dst3, "0.8.0")
	_check(bool(moved.get("ok", false)), "second migration succeeds")
	DataDirStoreScript.rollback_migration(dst3)
	_check(not DirAccess.dir_exists_absolute(dst3.path_join("saves")), "rollback removes copied saves/")
	_check(not FileAccess.file_exists(dst3.path_join("settings.json")), "rollback removes copied settings.json")
	_check(not FileAccess.file_exists(DataDirStoreScript.marker_path(dst3)), "rollback removes the marker")
	_check(FileAccess.file_exists(src.path_join("saves").path_join("s1").path_join("meta.json")),
		"rollback leaves the source data untouched")


# ---------------------------------------------------------------------------
# App with bootstrap.json
# ---------------------------------------------------------------------------


func _test_app_with_bootstrap() -> void:
	print("-- app with bootstrap")
	_clear_sonya_env()
	var root := _make_root("appboot")
	var data := root.path_join("data")
	var bp := root.path_join("cfg").path_join("bootstrap.json")
	_check(bool(DataDirStoreScript.ensure_data_dir(data, "0.8.0").get("ok", false)), "data dir prepared")
	var values := _defaults()
	values["music_volume"] = 0.25
	values["sound_volume"] = 0.4
	values["cat_palette"] = "blue"
	values["fullscreen"] = false
	values["vsync"] = false
	values["hud_transparency"] = 0.6
	values["network_port"] = 46001
	values["player_name"] = "Аня"
	values["timer_enabled"] = true
	_check(bool(SettingsStoreScript.new(data.path_join("settings.json")).save(values).get("ok", false)),
		"settings written into the data folder")
	var store = DataDirStoreScript.new(bp)
	_check(bool(store.write_bootstrap(data).get("ok", false)), "bootstrap points at the data folder")
	OS.set_environment("SONYA_BOOTSTRAP_PATH", bp)
	OS.set_environment("SONYA_SAVE_DIR", "")
	OS.set_environment("SONYA_SETTINGS_PATH", "")

	var app = await _spawn_app()
	_check_eq(app.get_screen_kind(), "menu", "bootstrap mode opens the main menu")
	_check_eq(app.get_data_dir_mode(), "bootstrap", "app reports bootstrap mode")
	_check(app.is_startup_finished(), "startup finished in bootstrap mode")
	_check_eq(DataDirStoreScript.to_absolute(str(app.save_store.base_dir)), data.path_join("saves"),
		"SaveStore is rooted in <data_dir>/saves")
	_check_eq(DataDirStoreScript.to_absolute(str(app.settings_store.path)), data.path_join("settings.json"),
		"SettingsStore uses <data_dir>/settings.json")
	_check_eq(app.get_data_dir(), data, "app reports the chosen data folder")
	_check(abs(float(app.preferences.get("music_volume", -1.0)) - 0.25) < 0.001, "music volume loaded from data folder")
	_check(abs(float(app.preferences.get("sound_volume", -1.0)) - 0.4) < 0.001, "sound volume loaded from data folder")
	_check_eq(str(app.preferences.get("cat_palette", "")), "blue", "palette loaded from data folder")
	_check_eq(bool(app.preferences.get("fullscreen", true)), false, "fullscreen loaded from data folder")
	_check_eq(bool(app.preferences.get("vsync", true)), false, "vsync loaded from data folder")
	_check_eq(int(app.preferences.get("network_port", 0)), 46001, "network port loaded from data folder")
	_check_eq(str(app.preferences.get("player_name", "")), "Аня", "player name loaded from data folder")

	var record = app.save_store.make_new_record("Аня", "blue", 1, 10, 5, 1234567890000)
	var written: Dictionary = app.save_store.write_record(record, null, false)
	_check(bool(written.get("ok", false)), "a save can be written into the chosen folder")
	var record_id := str(record.id)

	# --- change to an empty folder: move + rollback safety -------------------
	var allowed: Dictionary = app.can_change_data_dir()
	_check(bool(allowed.get("ok", false)), "folder change is allowed from the main menu")
	var target := root.path_join("newdata")
	var prep: Dictionary = app.prepare_data_dir_change(target)
	_check(bool(prep.get("ok", false)) and str(prep.get("mode", "")) == "move", "empty target -> move mode")
	_check(str(app.prepare_data_dir_change("relative").get("error", "")) != "", "relative target is rejected")
	_check(not bool(app.prepare_data_dir_change("/").get("ok", true)), "root target is rejected")
	var applied: Dictionary = app.apply_data_dir_change(target, "move")
	_check(bool(applied.get("ok", false)), "apply move succeeds: " + str(applied.get("error", "")))
	_check_eq(str(applied.get("old_dir", "")), data, "apply move reports the old folder")
	_check_eq(app.get_data_dir(), target, "app switches to the new folder")
	_check_eq(DataDirStoreScript.to_absolute(str(app.save_store.base_dir)), target.path_join("saves"),
		"SaveStore re-initialized on the new folder")
	_check_eq(DataDirStoreScript.to_absolute(str(app.settings_store.path)), target.path_join("settings.json"),
		"SettingsStore re-initialized on the new folder")
	_check(FileAccess.file_exists(target.path_join("saves").path_join(record_id).path_join("meta.json")),
		"save file exists in the new folder")
	_check(bool(DataDirStoreScript.read_marker(target).get("ok", false)), "new folder is marked")
	var boot_now: Dictionary = DataDirStoreScript.new(bp).read_bootstrap()
	_check(bool(boot_now.get("ok", false)) and str(boot_now.get("data", {}).get("data_dir", "")) == target,
		"bootstrap points at the new folder")
	_check(app.save_store.list_records().size() == 1, "the save is visible after the move")
	_check(FileAccess.file_exists(data.path_join("saves").path_join(record_id).path_join("meta.json"))
		and FileAccess.file_exists(data.path_join("settings.json")), "old folder is kept after the move")
	_check(str(app.data_dir_notice).contains(target), "data_dir_notice mentions the new folder")

	# --- adopt an existing data folder (no merge) ----------------------------
	var existing := root.path_join("existingdata")
	_check(bool(DataDirStoreScript.ensure_data_dir(existing, "0.8.0").get("ok", false)), "existing target prepared")
	var other_settings := _defaults()
	other_settings["music_volume"] = 0.75
	other_settings["cat_palette"] = "orange"
	other_settings["player_name"] = "Борис"
	SettingsStoreScript.new(existing.path_join("settings.json")).save(other_settings)
	var other_store = SaveStoreScript.new(existing.path_join("saves"))
	var other_record = other_store.make_new_record("Борис", "orange", 2, 30, 5, 1234567891000)
	_check(bool(other_store.write_record(other_record, null, false).get("ok", false)), "existing save written")
	var prep_existing: Dictionary = app.prepare_data_dir_change(existing)
	_check(bool(prep_existing.get("ok", false)) and str(prep_existing.get("mode", "")) == "use_existing",
		"target with data -> use_existing mode")
	_check(str(prep_existing.get("warning", "")) != "", "use_existing mode carries a warning")
	var applied_existing: Dictionary = app.apply_data_dir_change(existing, "use_existing")
	_check(bool(applied_existing.get("ok", false)), "use_existing succeeds: " + str(applied_existing.get("error", "")))
	_check_eq(app.get_data_dir(), existing, "app adopts the existing folder")
	_check(abs(float(app.preferences.get("music_volume", -1.0)) - 0.75) < 0.001, "settings reloaded from existing folder")
	_check_eq(str(app.preferences.get("player_name", "")), "Борис", "player name reloaded from existing folder")
	var ids: Array = []
	for entry in app.save_store.list_records():
		ids.append(str(entry.id))
	_check(ids.has(str(other_record.id)) and not ids.has(record_id), "existing saves used without merging old ones")
	_check(FileAccess.file_exists(target.path_join("saves").path_join(record_id).path_join("meta.json")),
		"previous folder data is kept after adopting another folder")
	_check(str(app.data_dir_notice).contains(existing), "data_dir_notice mentions the adopted folder")

	# Failed change keeps the current folder and stores.
	var before_dir: String = str(app.get_data_dir())
	var bad_apply: Dictionary = app.apply_data_dir_change("/", "move")
	_check(not bool(bad_apply.get("ok", true)), "changing to / fails")
	_check_eq(app.get_data_dir(), before_dir, "failed change keeps the current folder")
	_check_eq(str(app.data_dir_notice).contains(existing), true, "failed change does not replace the notice")

	# Blocked while a run is paused or a LAN match is active.
	var dummy := Node.new()
	app._paused_world = dummy
	var blocked_game: Dictionary = app.can_change_data_dir()
	_check(not bool(blocked_game.get("ok", true)) and str(blocked_game.get("reason", "")) == "game",
		"folder change is blocked while a run is paused")
	_check(str(blocked_game.get("message", "")).contains("Выйдите в главное меню"),
		"blocked explanation asks to leave to the main menu")
	_check(not bool(app.prepare_data_dir_change(root.path_join("blocked1")).get("ok", true)),
		"prepare is blocked during a paused run")
	app._paused_world = null
	dummy.free()
	app._network_game_active = true
	var blocked_net: Dictionary = app.can_change_data_dir()
	_check(not bool(blocked_net.get("ok", true)) and str(blocked_net.get("reason", "")) == "network",
		"folder change is blocked during a LAN match")
	_check(not bool(app.apply_data_dir_change(root.path_join("blocked2"), "move").get("ok", true)),
		"apply is blocked during a LAN match")
	app._network_game_active = false

	# Reset settings never removes/bootstrap.
	app.reset_preferences()
	_check(FileAccess.file_exists(bp), "bootstrap survives reset_preferences")
	_check_eq(str(DataDirStoreScript.new(bp).read_bootstrap().get("data", {}).get("data_dir", "")), existing,
		"bootstrap path unchanged by reset_preferences")

	# submit_data_dir is only for the wizard.
	var late: Dictionary = app.submit_data_dir(root.path_join("too-late"))
	_check(not bool(late.get("ok", true)), "submit_data_dir refuses after startup")
	await _free_app(app)


func _test_app_env_mode() -> void:
	print("-- app with env override")
	_clear_sonya_env()
	var root := _make_root("appenv")
	var save_dir := root.path_join("saves")
	var settings_path := root.path_join("settings.json")
	var bp := root.path_join("cfg").path_join("bootstrap.json")
	_write_text(bp, "garbage")
	OS.set_environment("SONYA_SAVE_DIR", save_dir)
	OS.set_environment("SONYA_SETTINGS_PATH", settings_path)
	OS.set_environment("SONYA_BOOTSTRAP_PATH", bp)
	var app = await _spawn_app()
	_check_eq(app.get_screen_kind(), "menu", "env override opens the main menu without bootstrap/wizard")
	_check_eq(app.get_data_dir_mode(), "env", "app reports env mode")
	_check_eq(DataDirStoreScript.to_absolute(str(app.save_store.base_dir)), save_dir, "env save root used")
	_check_eq(DataDirStoreScript.to_absolute(str(app.settings_store.path)), settings_path, "env settings path used")
	_check_eq(app.get_data_dir(), root, "env mode reports the effective data folder")
	_check_eq(str(DataDirStoreScript.new(bp).read_bootstrap().get("error", "x")), "bootstrap file is not valid JSON",
		"env mode never reads the bootstrap file")
	var blocked: Dictionary = app.can_change_data_dir()
	_check(not bool(blocked.get("ok", true)) and str(blocked.get("reason", "")) == "env",
		"folder change is disabled under env overrides")
	app.open_preferences()
	await process_frame
	await process_frame
	var screen = app.get_current_screen()
	_check_eq(app.get_screen_kind(), "preferences", "preferences opened in env mode")
	_check(screen.get_change_data_dir_button() != null and screen.get_change_data_dir_button().disabled,
		"Preferences button is disabled in env mode")
	_check(screen.get_data_dir_hint().visible and str(screen.get_data_dir_hint().text).contains("SONYA_"),
		"Preferences explains the env override")
	_check_eq(screen.get_data_dir_label().text, root, "Preferences shows the effective path")
	await _free_app(app)


# ---------------------------------------------------------------------------
# Wizard: first run / invalid bootstrap / recovery
# ---------------------------------------------------------------------------


func _test_wizard_flow() -> void:
	print("-- wizard flow")
	_clear_sonya_env()
	var root := _make_root("wizard")
	var bp := root.path_join("cfg").path_join("bootstrap.json")
	OS.set_environment("SONYA_BOOTSTRAP_PATH", bp)

	# 1) No bootstrap -> wizard, nothing is written before confirmation.
	var app = await _spawn_app()
	_check_eq(app.get_screen_kind(), "data_dir_setup", "first run shows the data folder wizard")
	_check(not app.is_startup_finished(), "startup is not finished before the wizard confirms")
	_check(app.save_store == null and app.settings_store == null, "no persistence stores before confirmation")
	_check(not FileAccess.file_exists(bp), "bootstrap is not written before confirmation")
	var wizard = app.get_current_screen()
	_check_eq(wizard.get_mode(), "wizard", "wizard mode is first run")
	_check_eq(wizard.get_path_value(), DataDirStoreScript.default_data_dir(),
		"wizard prefills the current user:// folder")
	_check(wizard.get_continue_button() != null and wizard.get_exit_button() != null
		and wizard.get_browse_button() != null, "wizard has path field, browse, continue and exit")

	wizard.set_path_value("relative/path")
	_check(wizard.get_continue_button().disabled, "continue is disabled for a relative path")
	_check(wizard.get_error_text() != "", "relative path shows an inline error")
	wizard.set_path_value("/")
	_check(wizard.get_continue_button().disabled, "continue is disabled for /")

	var chosen := root.path_join("mychoice")
	wizard.set_path_value(chosen)
	_check(not wizard.get_continue_button().disabled, "continue is enabled for a valid temp folder")
	_check(wizard.get_status_text().contains("будет создана"), "wizard says the folder will be created")
	_check(not DirAccess.dir_exists_absolute(chosen), "wizard does not create the folder before continue")

	# Folder with existing saves: shows the count and uses them.
	var with_data := root.path_join("withdata")
	DataDirStoreScript.ensure_data_dir(with_data, "0.8.0")
	_write_text(with_data.path_join("saves").path_join("s1").path_join("meta.json"), "{}")
	_write_text(with_data.path_join("saves").path_join("s2").path_join("meta.json"), "{}")
	_write_text(with_data.path_join("saves").path_join("s3").path_join("meta.json"), "{}")
	_write_text(with_data.path_join("settings.json"), "{}")
	wizard.set_path_value(with_data)
	_check(wizard.get_existing_text().contains("сохранений найдено: 3"), "wizard reports the number of found saves")
	_check(wizard.get_existing_text().contains("settings.json"), "wizard reports existing settings")
	_check(not wizard.get_continue_button().disabled, "continue is enabled for a folder with data")

	# Confirm with the empty folder through the real button.
	wizard.set_path_value(chosen)
	wizard.get_continue_button().pressed.emit()
	await process_frame
	await process_frame
	await process_frame
	_check_eq(app.get_screen_kind(), "menu", "confirming the wizard opens the main menu")
	_check(app.is_startup_finished(), "startup finished after wizard confirmation")
	_check(FileAccess.file_exists(bp), "bootstrap written after confirmation")
	var boot: Dictionary = DataDirStoreScript.new(bp).read_bootstrap()
	_check(bool(boot.get("ok", false)) and str(boot.get("data", {}).get("data_dir", "")) == chosen,
		"bootstrap records the chosen folder")
	_check(bool(DataDirStoreScript.read_marker(chosen).get("ok", false)), "chosen folder is marked")
	_check(DirAccess.dir_exists_absolute(chosen.path_join("saves")), "chosen folder has saves/")
	_check_eq(app.get_data_dir(), chosen, "app uses the chosen folder")
	_check_eq(DataDirStoreScript.to_absolute(str(app.settings_store.path)), chosen.path_join("settings.json"),
		"SettingsStore initialized from the wizard")
	_check_eq(DataDirStoreScript.to_absolute(str(app.save_store.base_dir)), chosen.path_join("saves"),
		"SaveStore initialized from the wizard")
	_check(not bool(app.submit_data_dir(root.path_join("again")).get("ok", true)),
		"wizard cannot be submitted twice")
	await _free_app(app)

	# Restart: wizard is not shown again.
	var app2 = await _spawn_app()
	_check_eq(app2.get_screen_kind(), "menu", "second launch goes straight to the menu")
	_check_eq(app2.get_data_dir(), chosen, "second launch uses the stored folder")
	await _free_app(app2)

	# 2) Recovery: bootstrap points to a missing folder.
	var missing := root.path_join("missingdata")
	var store = DataDirStoreScript.new(bp)
	_check(bool(store.write_bootstrap(missing).get("ok", false)), "bootstrap points at a missing folder")
	var app3 = await _spawn_app()
	_check_eq(app3.get_screen_kind(), "data_dir_setup", "missing data folder shows the recovery screen")
	var recovery = app3.get_current_screen()
	_check_eq(recovery.get_mode(), "recovery", "wizard mode is recovery")
	_check(recovery.get_recovery_text().contains(missing), "recovery screen names the missing path")
	_check(recovery.get_path_value() == missing, "recovery prefills the unavailable path")
	_check(not DirAccess.dir_exists_absolute(missing), "recovery does not recreate the missing folder silently")
	var other := root.path_join("otherdata")
	recovery.set_path_value(other)
	_check(not recovery.get_continue_button().disabled, "recovery allows choosing another folder")
	recovery.get_continue_button().pressed.emit()
	await process_frame
	await process_frame
	await process_frame
	_check_eq(app3.get_screen_kind(), "menu", "recovery confirmation opens the main menu")
	_check_eq(app3.get_data_dir(), other, "recovery uses the newly chosen folder")
	_check(str(DataDirStoreScript.new(bp).read_bootstrap().get("data", {}).get("data_dir", "")) == other,
		"bootstrap updated after recovery")
	_check(not DirAccess.dir_exists_absolute(missing), "old missing path is not created or deleted by recovery")
	await _free_app(app3)

	# 3) Invalid bootstrap: wizard with a diagnostic, old file untouched until confirm.
	_write_text(bp, "{ broken json")
	var app4 = await _spawn_app()
	_check_eq(app4.get_screen_kind(), "data_dir_setup", "invalid bootstrap shows the wizard")
	var invalid_wizard = app4.get_current_screen()
	_check_eq(invalid_wizard.get_mode(), "wizard", "invalid bootstrap uses the first-run wizard mode")
	_check(invalid_wizard.get_recovery_text() != "", "invalid bootstrap shows a diagnostic")
	_check_eq(_read_text(bp), "{ broken json", "invalid bootstrap is not rewritten before confirmation")
	await _free_app(app4)


# ---------------------------------------------------------------------------
# Preferences: row, dialog, network context, migration from the UI
# ---------------------------------------------------------------------------


func _test_preferences_change_flow() -> void:
	print("-- preferences data folder row")
	_clear_sonya_env()
	var base := _make_root("prefs")
	var data := base.path_join("data")
	var bp := base.path_join("cfg").path_join("bootstrap.json")
	DataDirStoreScript.ensure_data_dir(data, "0.8.0")
	DataDirStoreScript.new(bp).write_bootstrap(data)
	OS.set_environment("SONYA_BOOTSTRAP_PATH", bp)
	var app = await _spawn_app()
	_check_eq(app.get_screen_kind(), "menu", "bootstrap app ready for preferences")
	app.open_preferences()
	await process_frame
	await process_frame
	var screen = app.get_current_screen()
	_check_eq(app.get_screen_kind(), "preferences", "preferences opened")
	_check(screen.get_change_data_dir_button() != null, "Preferences has the data folder button")
	_check(not screen.get_change_data_dir_button().disabled, "data folder button is enabled in the menu")
	_check_eq(screen.get_data_dir_label().text, data, "Preferences shows the current data folder")

	# Cancel the move dialog: nothing changes.
	var target := base.path_join("target")
	var prepared: Dictionary = screen.request_data_dir_change(target)
	_check(bool(prepared.get("ok", false)) and str(prepared.get("mode", "")) == "move", "UI prepares a move")
	_check(screen.is_data_dir_dialog_open(), "move confirmation dialog opens")
	_check_eq(screen.get_data_dir_dialog_confirm_button().text, "Перенести", "move dialog confirm label")
	screen.get_data_dir_dialog_cancel_button().pressed.emit()
	await process_frame
	_check(not screen.is_data_dir_dialog_open(), "cancel closes the dialog")
	_check_eq(app.get_data_dir(), data, "cancel keeps the current folder")
	_check(not DirAccess.dir_exists_absolute(target), "cancel does not create the target")

	# Invalid folder: inline error, no dialog.
	var bad: Dictionary = screen.request_data_dir_change("relative/path")
	_check(not bool(bad.get("ok", true)), "UI rejects a relative folder")
	_check(not screen.is_data_dir_dialog_open(), "no dialog for an invalid folder")
	_check(screen.get_data_dir_error().visible and screen.get_data_dir_error().text != "",
		"invalid folder shows an inline error")

	# Confirm the move through the dialog: screen is rebuilt with the new path.
	screen.request_data_dir_change(target)
	_check(screen.is_data_dir_dialog_open(), "dialog reopened for the valid target")
	screen.get_data_dir_dialog_confirm_button().pressed.emit()
	await process_frame
	await process_frame
	await process_frame
	_check_eq(app.get_data_dir(), target, "confirmed move switches the folder")
	_check_eq(str(DataDirStoreScript.new(bp).read_bootstrap().get("data", {}).get("data_dir", "")), target,
		"confirmed move updates bootstrap")
	_check(DirAccess.dir_exists_absolute(data), "old folder stays after UI move")
	var screen2 = app.get_current_screen()
	_check_eq(app.get_screen_kind(), "preferences", "preferences stay open after the move")
	_check(screen2 != screen, "preferences screen is rebuilt after the move")
	_check_eq(screen2.get_data_dir_label().text, target, "Preferences shows the new data folder")
	_check(screen2.get_data_dir_hint().visible and str(screen2.get_data_dir_hint().text).contains("перенесены"),
		"Preferences shows the move notice with the old path")
	_check(not screen2.get_change_data_dir_button().disabled, "button stays enabled after the move")

	# Existing data folder: confirm label differs and cancel keeps the current folder.
	var existing := base.path_join("existing")
	DataDirStoreScript.ensure_data_dir(existing, "0.8.0")
	_write_text(existing.path_join("settings.json"), "{\"schema_version\":1,\"music_volume\":0.9}")
	var prep_existing: Dictionary = screen2.request_data_dir_change(existing)
	_check(bool(prep_existing.get("ok", false)) and str(prep_existing.get("mode", "")) == "use_existing",
		"UI detects an existing data folder")
	_check_eq(screen2.get_data_dir_dialog_confirm_button().text, "Использовать эти данные",
		"existing-folder dialog confirm label")
	screen2.get_data_dir_dialog_cancel_button().pressed.emit()
	await process_frame
	_check_eq(app.get_data_dir(), target, "cancel keeps the current folder when target has data")
	_check(not screen2.is_data_dir_dialog_open(), "existing-folder dialog closed by cancel")

	# Paused run: row is disabled with the "leave to main menu" explanation.
	var dummy := Node.new()
	app._paused_world = dummy
	var old_screen = app.get_current_screen()
	app.open_preferences()
	await process_frame
	await process_frame
	var paused_screen = app.get_current_screen()
	_check_eq(app.get_screen_kind(), "preferences", "preferences can open with a paused run")
	_check(paused_screen != old_screen, "preferences rebuilt for the paused run")
	_check(paused_screen.get_change_data_dir_button().disabled, "data folder button disabled during a paused run")
	_check(str(paused_screen.get_data_dir_hint().text).contains("Выйдите в главное меню"),
		"disabled hint asks to leave to the main menu")
	_check(paused_screen.get_change_data_dir_button().tooltip_text != "", "disabled button keeps a tooltip")
	app._paused_world = null
	dummy.free()

	# Network context: the row is not built at all.
	var PrefsScreen = load("res://screens/preferences.gd")
	var net_prefs = PrefsScreen.new()
	net_prefs.app = app
	net_prefs.configure_context(true, true)
	root.add_child(net_prefs)
	await process_frame
	_check(net_prefs.is_network_context(), "network-context preferences built")
	_check(net_prefs.get_change_data_dir_button() == null, "network context hides the data folder row")
	net_prefs.queue_free()
	await process_frame
	await _free_app(app)
