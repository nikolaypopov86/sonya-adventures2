class_name DataDirStore
extends RefCounted
## Owns the tiny bootstrap.json that points at the user's data folder, and the
## helpers that validate, create, migrate and mark that folder.
##
## The bootstrap file stores ONLY the absolute path of the data folder:
##   {"schema_version": 1, "data_dir": "/absolute/path"}
## Saves live in <data_dir>/saves and settings in <data_dir>/settings.json;
## <data_dir>/.sonya-data.json marks folders owned by the game and is required
## before any destructive action (migration rollback, uninstaller data
## removal). The bootstrap location does not depend on the chosen folder and
## survives reinstall/update:
##   Windows  %APPDATA%\SonyaAdventures\bootstrap.json
##   macOS    ~/Library/Application Support/SonyaAdventures/bootstrap.json
##   Linux    ${XDG_CONFIG_HOME:-~/.config}/sonya-adventures/bootstrap.json
## SONYA_BOOTSTRAP_PATH overrides only the bootstrap file location.
## SONYA_SAVE_DIR / SONYA_SETTINGS_PATH remain dev/test overrides and take
## priority over the bootstrap (the first-run wizard is not shown).

const SCHEMA_VERSION := 1
const MARKER_NAME := ".sonya-data.json"
const MARKER_SCHEMA_VERSION := 1
const MARKER_CREATED_BY := "sonya-adventures"
const MIN_DATA_FREE_BYTES := 64 * 1024 * 1024
const BOOTSTRAP_NAME := "bootstrap.json"

var path := ""            # as passed in (native absolute, or user://...)
var _path_abs := ""
var _tmp_abs := ""
var _bak_abs := ""


func _init(p_path: String = "") -> void:
	path = p_path if p_path != "" else resolve_bootstrap_path()
	_path_abs = to_absolute(path)
	_tmp_abs = _path_abs + ".tmp"
	_bak_abs = _path_abs + ".bak"


# ---------------------------------------------------------------------------
# Environment / platform paths
# ---------------------------------------------------------------------------


static func _read_env(key: String, env: Dictionary = {}) -> String:
	if env.has(key):
		return str(env[key])
	return OS.get_environment(key)


## True when the old dev/test overrides are set: no wizard, no bootstrap.
static func env_override_present(env: Dictionary = {}) -> bool:
	return _read_env("SONYA_SAVE_DIR", env) != "" \
		or _read_env("SONYA_SETTINGS_PATH", env) != ""


## Resolves the bootstrap file path for a platform. `env` lets tests simulate
## HOME/APPDATA/XDG_CONFIG_HOME without touching the real environment.
static func resolve_bootstrap_path(platform_name: String = "", env: Dictionary = {}) -> String:
	var override := _read_env("SONYA_BOOTSTRAP_PATH", env)
	if override != "":
		return override
	var plat := platform_name if platform_name != "" else OS.get_name()
	var home := trim_trailing(_read_env("HOME", env))
	match plat:
		"Windows":
			var appdata := trim_trailing(_read_env("APPDATA", env))
			if appdata == "":
				appdata = trim_trailing(OS.get_data_dir())
			if appdata == "":
				return "bootstrap.json"
			return appdata.path_join("SonyaAdventures").path_join(BOOTSTRAP_NAME).replace("/", "\\")
		"macOS":
			if home == "":
				home = trim_trailing(OS.get_user_data_dir())
			return home.path_join("Library/Application Support/SonyaAdventures").path_join(BOOTSTRAP_NAME)
		_:
			var xdg := trim_trailing(_read_env("XDG_CONFIG_HOME", env))
			if xdg != "":
				return xdg.path_join("sonya-adventures").path_join(BOOTSTRAP_NAME)
			if home != "":
				return home.path_join(".config").path_join("sonya-adventures").path_join(BOOTSTRAP_NAME)
			return "sonya-adventures/" + BOOTSTRAP_NAME


## Current default data folder: the existing user:// directory globalized, so
## saves/settings already made by 0.8.0 keep being used after the update.
static func default_data_dir() -> String:
	return trim_trailing(to_absolute(ProjectSettings.globalize_path("user://")))


## Converts user:// / res:// paths to native absolute paths and trims trailing
## separators (except the filesystem root itself).
static func to_absolute(p: String) -> String:
	if p.begins_with("user://") or p.begins_with("res://"):
		return trim_trailing(ProjectSettings.globalize_path(p))
	return trim_trailing(p)


static func trim_trailing(p: String) -> String:
	var out := p
	while out.length() > 1 and (out.ends_with("/") or out.ends_with("\\")):
		if out.length() == 3 and out[1] == ":":
			break
		out = out.substr(0, out.length() - 1)
	return out


## Legacy resolution used by App/SettingsStore for SONYA_SAVE_DIR style roots.
static func legacy_settings_path(save_root: String) -> String:
	var override := OS.get_environment("SONYA_SETTINGS_PATH")
	if override != "":
		return override
	var root := save_root
	while root.length() > 1 and (root.ends_with("/") or root.ends_with("\\")):
		root = root.substr(0, root.length() - 1)
	var parent := root.get_base_dir()
	if parent == "":
		return "settings.json"
	return parent.path_join("settings.json")


# ---------------------------------------------------------------------------
# Path validation
# ---------------------------------------------------------------------------


static func is_absolute_path(p: String, platform_name: String = "") -> bool:
	if p == "" or p.contains("://"):
		return false
	var plat := platform_name if platform_name != "" else OS.get_name()
	if plat == "Windows":
		var candidate := p.replace("/", "\\")
		if candidate.begins_with("\\\\"):
			return candidate.length() > 3
		return candidate.length() >= 3 and candidate[1] == ":" and candidate[2] == "\\"
	return p.begins_with("/")


static func _normalized_key(p: String, platform_name: String) -> String:
	var out := trim_trailing(p.replace("\\", "/"))
	if platform_name == "Windows":
		out = out.to_lower()
	return out


static func _is_same_or_inside(child: String, parent: String, platform_name: String) -> bool:
	var c := _normalized_key(child, platform_name)
	var par := _normalized_key(parent, platform_name)
	if c == par:
		return true
	if par == "/":
		return c.begins_with("/")
	return c.begins_with(par + "/")


static func _is_drive_root(path_abs: String, platform_name: String) -> bool:
	if platform_name == "Windows":
		var c := path_abs.replace("/", "\\")
		if c.length() == 3 and c[1] == ":" and c[2] == "\\":
			return true
		if c.length() == 2 and c[1] == ":":
			return true
		return false
	return path_abs == "/" or path_abs == "" or path_abs == "//"


static func _system_roots(platform_name: String, env: Dictionary) -> Dictionary:
	# "nested": the path itself and anything below it is forbidden.
	# "exact": only the directory itself is forbidden (temp/data parents).
	if platform_name == "Windows":
		var nested: Array = []
		var system_root := trim_trailing(_read_env("SystemRoot", env))
		if system_root == "":
			system_root = trim_trailing(_read_env("WINDIR", env))
		if system_root == "":
			system_root = "C:\\Windows"
		nested.append(system_root)
		for key in ["ProgramFiles", "ProgramFiles(x86)", "ProgramW6432"]:
			var value := trim_trailing(_read_env(key, env))
			if value != "":
				nested.append(value)
		var exact: Array = []
		for key in ["ProgramData", "APPDATA", "LOCALAPPDATA", "ALLUSERSPROFILE"]:
			var value := trim_trailing(_read_env(key, env))
			if value != "":
				exact.append(value)
		return {"nested": nested, "exact": exact}
	var unix_nested := [
		"/etc", "/usr", "/bin", "/sbin", "/boot", "/dev", "/proc", "/sys",
		"/System", "/private/etc", "/private/var/db",
	]
	var unix_exact := ["/Library", "/Applications", "/private", "/var", "/tmp", "/opt", "/private/tmp"]
	return {"nested": unix_nested, "exact": unix_exact}


static func _home_dirs(platform_name: String, env: Dictionary) -> Array:
	var out: Array = []
	var home := trim_trailing(_read_env("HOME", env))
	if home != "":
		out.append(home)
	if platform_name == "Windows":
		for key in ["USERPROFILE", "HOME"]:
			var value := trim_trailing(_read_env(key, env))
			if value != "" and not out.has(value):
				out.append(value)
	else:
		var user := _read_env("USER", env)
		if home == "" and user != "":
			out.append("/home/" + user)
	return out


## Validates a data folder path (absolute, not root/home/system). Returns
## {"ok": bool, "error": String, "abs_path": String}. No filesystem access.
static func validate_data_dir(path_in: String, platform_name: String = "", env: Dictionary = {}) -> Dictionary:
	var plat := platform_name if platform_name != "" else OS.get_name()
	var raw := str(path_in).strip_edges()
	if raw == "":
		return {"ok": false, "error": "Путь к папке данных не указан.", "abs_path": ""}
	if raw.contains("://"):
		return {"ok": false, "error": "Папка данных должна задаваться абсолютным путём, а не «%s»." % raw, "abs_path": ""}
	if not is_absolute_path(raw, plat):
		return {"ok": false, "error": "Нужен абсолютный путь к папке данных: «%s»." % raw, "abs_path": ""}
	var abs_path := trim_trailing(raw)
	if _is_drive_root(abs_path, plat):
		return {"ok": false, "error": "Нельзя выбрать корень диска как папку данных.", "abs_path": abs_path}
	for home in _home_dirs(plat, env):
		if _is_same_or_inside(home, abs_path, plat):
			if _normalized_key(home, plat) == _normalized_key(abs_path, plat):
				return {"ok": false, "error": "Нельзя выбрать домашний каталог как папку данных.", "abs_path": abs_path}
			return {"ok": false, "error": "Нельзя выбрать каталог, содержащий домашнюю папку, как папку данных.", "abs_path": abs_path}
	var roots := _system_roots(plat, env)
	for root in roots.get("nested", []):
		if _is_same_or_inside(abs_path, str(root), plat):
			return {"ok": false, "error": "Нельзя выбрать системный каталог «%s» как папку данных." % str(root), "abs_path": abs_path}
	for root in roots.get("exact", []):
		if _normalized_key(abs_path, plat) == _normalized_key(str(root), plat):
			return {"ok": false, "error": "Нельзя выбрать системный каталог «%s» как папку данных." % str(root), "abs_path": abs_path}
	return {"ok": true, "error": "", "abs_path": abs_path}


# ---------------------------------------------------------------------------
# Bootstrap file
# ---------------------------------------------------------------------------


## Returns {"ok", "data", "error", "warnings", "source"} with
## source in primary|backup|missing|invalid. The data dict holds
## {"schema_version", "data_dir"} with a validated absolute data_dir.
func read_bootstrap() -> Dictionary:
	var primary := _read_file(_path_abs)
	if bool(primary.get("ok", false)):
		return {
			"ok": true, "data": primary["data"], "error": "",
			"warnings": primary.get("warnings", []), "source": "primary",
		}
	if not FileAccess.file_exists(_path_abs) and not FileAccess.file_exists(_bak_abs):
		return {
			"ok": false, "data": {}, "error": str(primary.get("error", "")),
			"warnings": [], "source": "missing",
		}
	var backup := _read_file(_bak_abs)
	if bool(backup.get("ok", false)):
		var warnings: Array = []
		var main_error := str(primary.get("error", ""))
		if main_error != "":
			warnings.append(main_error)
		warnings.append("bootstrap backup was used")
		return {
			"ok": true, "data": backup["data"], "error": "",
			"warnings": warnings, "source": "backup",
		}
	var errors: Array = []
	var main_err := str(primary.get("error", ""))
	var backup_err := str(backup.get("error", ""))
	if main_err != "":
		errors.append(main_err)
	if backup_err != "":
		errors.append("backup: " + backup_err)
	return {
		"ok": false, "data": {},
		"error": "; ".join(PackedStringArray(errors)),
		"warnings": [], "source": "invalid",
	}


## Atomically writes {"schema_version": 1, "data_dir": absolute}. The previous
## file is kept as <file>.bak and restored on a failed commit.
func write_bootstrap(data_dir: String) -> Dictionary:
	var checked := validate_data_dir(data_dir)
	if not bool(checked.get("ok", false)):
		return {"ok": false, "error": str(checked.get("error", ""))}
	var abs_dir := str(checked["abs_path"])
	var payload := {"schema_version": SCHEMA_VERSION, "data_dir": abs_dir}
	var text := JSON.stringify(payload, "  ")
	var parsed = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY or int(parsed.get("schema_version", 0)) != SCHEMA_VERSION:
		return {"ok": false, "error": "serialized bootstrap is invalid"}
	var dir_abs := _path_abs.get_base_dir()
	if dir_abs != "" and dir_abs != "." and not DirAccess.dir_exists_absolute(dir_abs):
		var mkdir_err := DirAccess.make_dir_recursive_absolute(dir_abs)
		if mkdir_err != OK and not DirAccess.dir_exists_absolute(dir_abs):
			return {"ok": false, "error": "cannot create bootstrap directory (error %d)" % mkdir_err}
	if FileAccess.file_exists(_tmp_abs):
		DirAccess.remove_absolute(_tmp_abs)
	var file := FileAccess.open(_tmp_abs, FileAccess.WRITE)
	if file == null:
		return {"ok": false, "error": "cannot write bootstrap (error %d)" % FileAccess.get_open_error()}
	file.store_string(text)
	file.flush()
	file.close()
	var tmp_check := _read_file(_tmp_abs)
	if not bool(tmp_check.get("ok", false)):
		if FileAccess.file_exists(_tmp_abs):
			DirAccess.remove_absolute(_tmp_abs)
		return {"ok": false, "error": "bootstrap temporary file verification failed: " + str(tmp_check.get("error", ""))}
	if FileAccess.file_exists(_bak_abs):
		DirAccess.remove_absolute(_bak_abs)
	var had_main := FileAccess.file_exists(_path_abs)
	if had_main:
		if DirAccess.rename_absolute(_path_abs, _bak_abs) != OK:
			if FileAccess.file_exists(_tmp_abs):
				DirAccess.remove_absolute(_tmp_abs)
			return {"ok": false, "error": "cannot replace bootstrap file"}
	if DirAccess.rename_absolute(_tmp_abs, _path_abs) != OK:
		if had_main and FileAccess.file_exists(_bak_abs):
			DirAccess.rename_absolute(_bak_abs, _path_abs)
		if FileAccess.file_exists(_tmp_abs):
			DirAccess.remove_absolute(_tmp_abs)
		return {"ok": false, "error": "cannot commit bootstrap file"}
	var committed := _read_file(_path_abs)
	if not bool(committed.get("ok", false)):
		if FileAccess.file_exists(_path_abs):
			DirAccess.remove_absolute(_path_abs)
		if had_main and FileAccess.file_exists(_bak_abs):
			DirAccess.rename_absolute(_bak_abs, _path_abs)
		return {"ok": false, "error": "committed bootstrap file failed verification: " + str(committed.get("error", ""))}
	if FileAccess.file_exists(_bak_abs):
		DirAccess.remove_absolute(_bak_abs)
	return {"ok": true, "error": ""}


func _read_file(abs_path: String) -> Dictionary:
	if not FileAccess.file_exists(abs_path):
		return {"ok": false, "data": {}, "error": "", "warnings": []}
	var file := FileAccess.open(abs_path, FileAccess.READ)
	if file == null:
		return {"ok": false, "data": {}, "error": "cannot open bootstrap file (error %d)" % FileAccess.get_open_error(), "warnings": []}
	var text := file.get_as_text()
	file.close()
	var parser := JSON.new()
	if parser.parse(text) != OK:
		return {"ok": false, "data": {}, "error": "bootstrap file is not valid JSON", "warnings": []}
	var raw = parser.data
	if typeof(raw) != TYPE_DICTIONARY:
		return {"ok": false, "data": {}, "error": "bootstrap file must contain a JSON object", "warnings": []}
	var schema = raw.get("schema_version", null)
	if not _is_schema_value(schema):
		return {"ok": false, "data": {}, "error": "unsupported bootstrap schema_version", "warnings": []}
	var data_dir = raw.get("data_dir", null)
	if typeof(data_dir) != TYPE_STRING:
		return {"ok": false, "data": {}, "error": "bootstrap data_dir must be a string", "warnings": []}
	var checked := validate_data_dir(str(data_dir))
	if not bool(checked.get("ok", false)):
		return {"ok": false, "data": {}, "error": "bootstrap data_dir is invalid: " + str(checked.get("error", "")), "warnings": []}
	return {
		"ok": true,
		"data": {"schema_version": SCHEMA_VERSION, "data_dir": str(checked["abs_path"])},
		"error": "", "warnings": [],
	}


static func _is_schema_value(value) -> bool:
	if typeof(value) == TYPE_INT:
		return int(value) == SCHEMA_VERSION
	if typeof(value) == TYPE_FLOAT:
		var number := float(value)
		return not is_nan(number) and not is_inf(number) and number == floor(number) and int(number) == SCHEMA_VERSION
	return false


# ---------------------------------------------------------------------------
# Marker (.sonya-data.json)
# ---------------------------------------------------------------------------


static func marker_path(data_dir: String) -> String:
	return trim_trailing(data_dir).path_join(MARKER_NAME)


static func read_marker(data_dir: String) -> Dictionary:
	var marker := marker_path(data_dir)
	if not FileAccess.file_exists(marker):
		return {"ok": false, "data": {}, "error": ""}
	var text := FileAccess.get_file_as_string(marker)
	var parsed = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return {"ok": false, "data": {}, "error": "marker is not valid JSON"}
	if not _is_schema_value(parsed.get("schema_version", null)):
		return {"ok": false, "data": {}, "error": "unsupported marker schema_version"}
	if str(parsed.get("created_by", "")) != MARKER_CREATED_BY:
		return {"ok": false, "data": {}, "error": "marker created_by mismatch"}
	return {"ok": true, "data": parsed, "error": ""}


static func write_marker(data_dir: String, app_version: String = "") -> Dictionary:
	var dir_abs := trim_trailing(data_dir)
	if not DirAccess.dir_exists_absolute(dir_abs):
		return {"ok": false, "error": "data folder does not exist"}
	var marker := marker_path(dir_abs)
	var payload := {
		"schema_version": MARKER_SCHEMA_VERSION,
		"created_by": MARKER_CREATED_BY,
		"app_version": app_version,
	}
	var tmp := marker + ".tmp"
	var file := FileAccess.open(tmp, FileAccess.WRITE)
	if file == null:
		return {"ok": false, "error": "cannot write data marker (error %d)" % FileAccess.get_open_error()}
	file.store_string(JSON.stringify(payload, "  "))
	file.flush()
	file.close()
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(tmp))
	if typeof(parsed) != TYPE_DICTIONARY or not _is_schema_value(parsed.get("schema_version", null)) \
			or str(parsed.get("created_by", "")) != MARKER_CREATED_BY:
		if FileAccess.file_exists(tmp):
			DirAccess.remove_absolute(tmp)
		return {"ok": false, "error": "data marker verification failed"}
	if FileAccess.file_exists(marker):
		DirAccess.remove_absolute(marker)
	if DirAccess.rename_absolute(tmp, marker) != OK:
		if FileAccess.file_exists(tmp):
			DirAccess.remove_absolute(tmp)
		return {"ok": false, "error": "cannot commit data marker"}
	return {"ok": true, "error": ""}


# ---------------------------------------------------------------------------
# Inspection and filesystem helpers
# ---------------------------------------------------------------------------


static func _nearest_existing_dir(abs_path: String) -> String:
	var current := trim_trailing(abs_path)
	while current != "":
		if DirAccess.dir_exists_absolute(current):
			return current
		var parent := current.get_base_dir()
		if parent == current or parent == "":
			return ""
		current = parent
	return ""


static func _probe_writable(dir_abs: String) -> bool:
	if dir_abs == "" or not DirAccess.dir_exists_absolute(dir_abs):
		return false
	var probe := dir_abs.path_join(".sonya-write-probe-%d-%d" % [Time.get_ticks_usec(), randi()])
	var file := FileAccess.open(probe, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string("ok")
	file.close()
	var ok := FileAccess.file_exists(probe)
	DirAccess.remove_absolute(probe)
	return ok


## Free space in bytes for the filesystem holding path (or its nearest
## existing ancestor). {"ok", "bytes", "error"}.
static func free_bytes_for(path_in: String) -> Dictionary:
	var existing := _nearest_existing_dir(trim_trailing(path_in))
	if existing == "":
		return {"ok": false, "bytes": -1, "error": "no existing parent directory"}
	var da := DirAccess.open(existing)
	if da == null:
		return {"ok": false, "bytes": -1, "error": "cannot open directory"}
	var bytes := int(da.get_space_left())
	if bytes <= 0:
		return {"ok": false, "bytes": -1, "error": "free space is unavailable"}
	return {"ok": true, "bytes": bytes, "error": ""}


static func glob_entries(dir_abs: String) -> Array:
	var out: Array = []
	var da := DirAccess.open(dir_abs)
	if da == null:
		return out
	da.include_hidden = true
	da.list_dir_begin()
	var name := da.get_next()
	while name != "":
		if name != "." and name != "..":
			out.append(name)
		name = da.get_next()
	da.list_dir_end()
	out.sort()
	return out


static func dir_size(path_in: String) -> int:
	var total := 0
	if not DirAccess.dir_exists_absolute(path_in):
		return 0
	var da := DirAccess.open(path_in)
	if da == null:
		return 0
	da.include_hidden = true
	da.list_dir_begin()
	var name := da.get_next()
	while name != "":
		if name != "." and name != "..":
			var child := path_in.path_join(name)
			if da.current_is_dir():
				total += dir_size(child)
			else:
				var f := FileAccess.open(child, FileAccess.READ)
				if f != null:
					total += f.get_length()
					f.close()
		name = da.get_next()
	da.list_dir_end()
	return total


static func _count_save_dirs(saves_dir: String) -> int:
	var count := 0
	for entry in glob_entries(saves_dir):
		var child := saves_dir.path_join(entry)
		if DirAccess.dir_exists_absolute(child):
			if FileAccess.file_exists(child.path_join("meta.json")):
				count += 1
	return count


static func sha256_file(path_in: String) -> String:
	var file := FileAccess.open(path_in, FileAccess.READ)
	if file == null:
		return ""
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	while not file.eof_reached():
		var chunk := file.get_buffer(65536)
		if chunk.size() > 0:
			ctx.update(chunk)
	file.close()
	return ctx.finish().hex_encode()


## Inspects a candidate data folder without modifying the filesystem.
## extra_bytes is added to MIN_DATA_FREE_BYTES for the free-space check
## (migration copies the existing data, so it needs room for it).
static func inspect_data_dir(path_in: String, platform_name: String = "", env: Dictionary = {}, extra_bytes: int = 0) -> Dictionary:
	var checked := validate_data_dir(path_in, platform_name, env)
	var out := {
		"ok": false, "error": "", "abs_path": str(checked.get("abs_path", "")),
		"exists": false, "writable": false, "writable_checked": false,
		"saves_count": 0, "has_settings": false, "has_saves": false,
		"has_marker": false, "marker_valid": false, "has_data": false,
		"is_empty": true, "used_bytes": 0, "free_bytes": -1,
		"free_bytes_available": false, "required_bytes": MIN_DATA_FREE_BYTES + maxi(0, extra_bytes),
		"free_ok": true,
	}
	if not bool(checked.get("ok", false)):
		out["error"] = str(checked.get("error", ""))
		return out
	var abs_path := str(checked["abs_path"])
	out["ok"] = true
	out["abs_path"] = abs_path
	var exists := DirAccess.dir_exists_absolute(abs_path)
	out["exists"] = exists
	var check_dir := abs_path if exists else _nearest_existing_dir(abs_path)
	if check_dir != "":
		out["writable_checked"] = true
		out["writable"] = _probe_writable(check_dir)
	if exists:
		var entries := glob_entries(abs_path)
		out["is_empty"] = entries.is_empty()
		var saves_dir := abs_path.path_join("saves")
		out["has_saves"] = DirAccess.dir_exists_absolute(saves_dir)
		out["saves_count"] = _count_save_dirs(saves_dir) if bool(out["has_saves"]) else 0
		out["has_settings"] = FileAccess.file_exists(abs_path.path_join("settings.json"))
		out["has_marker"] = FileAccess.file_exists(marker_path(abs_path))
		out["marker_valid"] = bool(read_marker(abs_path).get("ok", false))
		out["has_data"] = bool(out["has_saves"]) or bool(out["has_settings"]) or bool(out["has_marker"])
		out["used_bytes"] = dir_size(abs_path)
	var free := free_bytes_for(abs_path)
	out["free_bytes_available"] = bool(free.get("ok", false))
	out["free_bytes"] = int(free.get("bytes", -1))
	var required := MIN_DATA_FREE_BYTES + maxi(0, extra_bytes)
	out["required_bytes"] = required
	out["free_ok"] = (not bool(free.get("ok", false))) or int(free.get("bytes", 0)) >= required
	return out


## Creates the data folder (if needed), ensures <dir>/saves exists and writes
## the .sonya-data.json marker. Errors are returned, never fatal.
static func ensure_data_dir(path_in: String, app_version: String = "", platform_name: String = "", env: Dictionary = {}, extra_bytes: int = 0) -> Dictionary:
	var info := inspect_data_dir(path_in, platform_name, env, extra_bytes)
	if not bool(info.get("ok", false)):
		return {"ok": false, "error": str(info.get("error", "")), "abs_path": str(info.get("abs_path", "")), "created": false}
	if bool(info.get("writable_checked", false)) and not bool(info.get("writable", false)):
		return {"ok": false, "error": "Нет прав на запись в папку данных: «%s»." % str(info["abs_path"]), "abs_path": str(info["abs_path"]), "created": false}
	if not bool(info.get("free_ok", true)):
		return {
			"ok": false,
			"error": "Недостаточно свободного места в «%s»: нужно %s, доступно %s." % [
				str(info["abs_path"]), _format_bytes(int(info["required_bytes"])), _format_bytes(int(info["free_bytes"])),
			],
			"abs_path": str(info["abs_path"]), "created": false,
		}
	var abs_path := str(info["abs_path"])
	var created := false
	if not DirAccess.dir_exists_absolute(abs_path):
		var mkdir_err := DirAccess.make_dir_recursive_absolute(abs_path)
		if mkdir_err != OK and not DirAccess.dir_exists_absolute(abs_path):
			return {"ok": false, "error": "Не удалось создать папку данных (ошибка %d): «%s»." % [mkdir_err, abs_path], "abs_path": abs_path, "created": false}
		created = true
		if not _probe_writable(abs_path):
			return {"ok": false, "error": "Нет прав на запись в папку данных: «%s»." % abs_path, "abs_path": abs_path, "created": created}
	var saves_dir := abs_path.path_join("saves")
	if not DirAccess.dir_exists_absolute(saves_dir):
		DirAccess.make_dir_recursive_absolute(saves_dir)
	var marker := write_marker(abs_path, app_version)
	if not bool(marker.get("ok", false)):
		return {"ok": false, "error": "Не удалось записать маркер данных: " + str(marker.get("error", "")), "abs_path": abs_path, "created": created}
	return {"ok": true, "error": "", "abs_path": abs_path, "created": created}


static func _format_bytes(bytes: int) -> String:
	var value := float(maxi(bytes, 0))
	if value >= 1024.0 * 1024.0 * 1024.0:
		return "%.1f ГБ" % (value / (1024.0 * 1024.0 * 1024.0))
	if value >= 1024.0 * 1024.0:
		return "%.1f МБ" % (value / (1024.0 * 1024.0))
	if value >= 1024.0:
		return "%.0f КБ" % (value / 1024.0)
	return "%d Б" % int(value)


# ---------------------------------------------------------------------------
# Migration
# ---------------------------------------------------------------------------


static func _copy_file(src: String, dst: String) -> bool:
	var src_file := FileAccess.open(src, FileAccess.READ)
	if src_file == null:
		return false
	var parent := dst.get_base_dir()
	if parent != "" and not DirAccess.dir_exists_absolute(parent):
		if DirAccess.make_dir_recursive_absolute(parent) != OK and not DirAccess.dir_exists_absolute(parent):
			src_file.close()
			return false
	var dst_file := FileAccess.open(dst, FileAccess.WRITE)
	if dst_file == null:
		src_file.close()
		return false
	var total := 0
	while not src_file.eof_reached():
		var chunk := src_file.get_buffer(65536)
		if chunk.size() > 0:
			dst_file.store_buffer(chunk)
			total += chunk.size()
	dst_file.flush()
	dst_file.close()
	src_file.close()
	return total == _file_length(src)


static func _collect_files(src_dir: String, rel_prefix: String, out: Array) -> void:
	var da := DirAccess.open(src_dir)
	if da == null:
		return
	da.include_hidden = true
	da.list_dir_begin()
	var name := da.get_next()
	while name != "":
		if name != "." and name != "..":
			var child := src_dir.path_join(name)
			var rel := name if rel_prefix == "" else rel_prefix.path_join(name)
			if da.current_is_dir():
				_collect_files(child, rel, out)
			else:
				out.append({"src": child, "rel": rel})
		name = da.get_next()
	da.list_dir_end()


static func remove_dir_recursive(dir_abs: String) -> bool:
	if not DirAccess.dir_exists_absolute(dir_abs):
		return true
	var da := DirAccess.open(dir_abs)
	if da == null:
		return false
	da.include_hidden = true
	da.list_dir_begin()
	var name := da.get_next()
	var names: Array = []
	while name != "":
		if name != "." and name != "..":
			names.append(name)
		name = da.get_next()
	da.list_dir_end()
	for entry in names:
		var child := dir_abs.path_join(entry)
		if DirAccess.dir_exists_absolute(child):
			if not remove_dir_recursive(child):
				return false
		else:
			if DirAccess.remove_absolute(child) != OK:
				return false
	return DirAccess.remove_absolute(dir_abs) == OK


## Copies settings.json and saves/ from from_dir into an empty to_dir using a
## staging folder, verifies count/size/sha256 of every file, writes the marker
## and only then returns ok=true. On any error everything created in to_dir is
## removed and from_dir is left untouched. The caller updates bootstrap.json
## afterwards (and rolls back with rollback_migration() if that fails).
static func migrate_data_dir(from_dir: String, to_dir: String, app_version: String = "", platform_name: String = "", env: Dictionary = {}) -> Dictionary:
	var from_check := validate_data_dir(from_dir, platform_name, env)
	if not bool(from_check.get("ok", false)):
		return {"ok": false, "error": str(from_check.get("error", "")), "reason": "invalid_source"}
	var target_check := validate_data_dir(to_dir, platform_name, env)
	if not bool(target_check.get("ok", false)):
		return {"ok": false, "error": str(target_check.get("error", "")), "reason": "invalid_target"}
	var source := str(from_check["abs_path"])
	var target := str(target_check["abs_path"])
	if _normalized_key(source, platform_name if platform_name != "" else OS.get_name()) == _normalized_key(target, platform_name if platform_name != "" else OS.get_name()):
		return {"ok": false, "error": "Новая папка данных совпадает с текущей.", "reason": "same"}
	if not DirAccess.dir_exists_absolute(source):
		return {"ok": false, "error": "Текущая папка данных не существует: «%s»." % source, "reason": "source_missing"}
	var plat := platform_name if platform_name != "" else OS.get_name()
	if _is_same_or_inside(target, source, plat) or _is_same_or_inside(source, target, plat):
		return {"ok": false, "error": "Нельзя перенести данные во вложенную папку или в родительскую папку текущей.", "reason": "nested"}
	var source_bytes := dir_size(source)
	var info := inspect_data_dir(target, platform_name, env, source_bytes)
	if not bool(info.get("ok", false)):
		return {"ok": false, "error": str(info.get("error", "")), "reason": "invalid_target"}
	if bool(info.get("has_data", false)):
		return {"ok": false, "error": "В выбранной папке уже есть данные сохранений или настроек.", "reason": "has_data"}
	if bool(info.get("writable_checked", false)) and not bool(info.get("writable", false)):
		return {"ok": false, "error": "Нет прав на запись в папку данных: «%s»." % target, "reason": "not_writable"}
	if not bool(info.get("free_ok", true)):
		return {
			"ok": false, "reason": "no_space",
			"error": "Недостаточно свободного места в «%s»: нужно %s, доступно %s." % [
				target, _format_bytes(int(info["required_bytes"])), _format_bytes(int(info["free_bytes"])),
			],
		}
	var created_target := false
	if not DirAccess.dir_exists_absolute(target):
		var mkdir_err := DirAccess.make_dir_recursive_absolute(target)
		if mkdir_err != OK and not DirAccess.dir_exists_absolute(target):
			return {"ok": false, "error": "Не удалось создать папку данных (ошибка %d): «%s»." % [mkdir_err, target], "reason": "mkdir_failed"}
		created_target = true
	var staging := target.path_join(".sonya-staging-%d" % Time.get_ticks_usec())
	if DirAccess.make_dir_recursive_absolute(staging) != OK:
		if created_target:
			DirAccess.remove_absolute(target)
		return {"ok": false, "error": "Не удалось создать временную папку переноса.", "reason": "staging_failed"}

	# Plan the copy: settings.json and saves/ only.
	var planned: Array = []
	var settings_src := source.path_join("settings.json")
	if FileAccess.file_exists(settings_src):
		planned.append({"src": settings_src, "rel": "settings.json"})
	var saves_src := source.path_join("saves")
	if DirAccess.dir_exists_absolute(saves_src):
		_collect_files(saves_src, "saves", planned)

	var failure := ""
	var copied_bytes := 0
	for item in planned:
		var src_path := str(item["src"])
		var dst_path := staging.path_join(str(item["rel"]))
		if not _copy_file(src_path, dst_path):
			failure = "Не удалось скопировать файл «%s»." % str(item["rel"])
			break
		var src_size := _file_length(src_path)
		var dst_size := _file_length(dst_path)
		if src_size != dst_size:
			failure = "Размер скопированного файла «%s» не совпадает (%d != %d)." % [str(item["rel"]), dst_size, src_size]
			break
		if sha256_file(src_path) != sha256_file(dst_path):
			failure = "Контрольная сумма скопированного файла «%s» не совпадает." % str(item["rel"])
			break
		copied_bytes += dst_size
	if failure == "":
		# Verify the staging tree contains exactly the planned files.
		var staged: Array = []
		_collect_files(staging, "", staged)
		if staged.size() != planned.size():
			failure = "Количество скопированных файлов не совпадает (%d != %d)." % [staged.size(), planned.size()]

	if failure == "":
		# Commit: move staged items into the target, then mark the target.
		var commit_error := ""
		if FileAccess.file_exists(staging.path_join("settings.json")):
			if DirAccess.rename_absolute(staging.path_join("settings.json"), target.path_join("settings.json")) != OK:
				commit_error = "Не удалось переместить settings.json в выбранную папку."
			# rename_absolute fails across filesystems; fall back to verified copy.
			if commit_error != "" and _copy_verified(staging.path_join("settings.json"), target.path_join("settings.json")):
				commit_error = ""
				DirAccess.remove_absolute(staging.path_join("settings.json"))
		if commit_error == "" and DirAccess.dir_exists_absolute(staging.path_join("saves")):
			if DirAccess.rename_absolute(staging.path_join("saves"), target.path_join("saves")) != OK:
				if _move_tree(staging.path_join("saves"), target.path_join("saves")):
					DirAccess.remove_absolute(staging.path_join("saves"))
				else:
					commit_error = "Не удалось переместить папку сохранений в выбранную папку."
		if commit_error == "":
			var marker := write_marker(target, app_version)
			if not bool(marker.get("ok", false)):
				commit_error = "Не удалось записать маркер данных: " + str(marker.get("error", ""))
		if commit_error != "":
			failure = commit_error
			rollback_migration(target)

	if failure != "":
		remove_dir_recursive(staging)
		if created_target:
			# Only remove our own empty leftover; never a pre-existing folder.
			var leftovers := glob_entries(target)
			if leftovers.is_empty():
				DirAccess.remove_absolute(target)
		return {"ok": false, "error": failure, "reason": "copy_failed"}
	remove_dir_recursive(staging)
	return {
		"ok": true, "error": "", "reason": "",
		"source_dir": source, "target_dir": target,
		"copied_files": planned.size(), "copied_bytes": copied_bytes,
	}


static func _file_length(path_in: String) -> int:
	var f := FileAccess.open(path_in, FileAccess.READ)
	if f == null:
		return -1
	var length := f.get_length()
	f.close()
	return length


static func _copy_verified(src: String, dst: String) -> bool:
	if not _copy_file(src, dst):
		return false
	return _file_length(src) == _file_length(dst) and sha256_file(src) == sha256_file(dst)


static func _move_tree(src_dir: String, dst_dir: String) -> bool:
	var files: Array = []
	_collect_files(src_dir, "", files)
	for item in files:
		var dst := dst_dir.path_join(str(item["rel"]))
		if not _copy_verified(str(item["src"]), dst):
			remove_dir_recursive(dst_dir)
			return false
	return true


## Removes files created by a completed or partially completed migration into a
## previously empty target (saves/, settings.json, marker, staging folders).
## Used when updating bootstrap.json fails. Never touches the source folder.
static func rollback_migration(target_dir: String) -> void:
	var target := trim_trailing(target_dir)
	if target == "" or not DirAccess.dir_exists_absolute(target):
		return
	var saves_dir := target.path_join("saves")
	if DirAccess.dir_exists_absolute(saves_dir):
		remove_dir_recursive(saves_dir)
	for name in ["settings.json", "settings.json.tmp", MARKER_NAME, MARKER_NAME + ".tmp"]:
		var file := target.path_join(name)
		if FileAccess.file_exists(file):
			DirAccess.remove_absolute(file)
	for entry in glob_entries(target):
		if str(entry).begins_with(".sonya-staging-"):
			remove_dir_recursive(target.path_join(str(entry)))


# ---------------------------------------------------------------------------
# Startup resolution
# ---------------------------------------------------------------------------


## Resolves where saves/settings live without touching the filesystem beyond
## read-only checks. Returns:
##   {"mode": "env"|"bootstrap"|"wizard"|"recovery",
##    "save_root", "settings_path", "data_dir", "bootstrap", ...}
## mode "recovery": bootstrap is valid but the folder is missing/unavailable;
## the wizard must show that path and error and offer another folder.
static func resolve_startup(env: Dictionary = {}, platform_name: String = "") -> Dictionary:
	var plat := platform_name if platform_name != "" else OS.get_name()
	var env_save := _read_env("SONYA_SAVE_DIR", env)
	var env_settings := _read_env("SONYA_SETTINGS_PATH", env)
	if env_save != "" or env_settings != "":
		var save_root := env_save if env_save != "" else "user://saves"
		var settings_path := env_settings if env_settings != "" else legacy_settings_path(save_root)
		var env_data_dir := ""
		if env_save != "" and not env_save.contains("://"):
			env_data_dir = to_absolute(env_save.get_base_dir())
		elif env_save == "":
			env_data_dir = to_absolute(settings_path.get_base_dir())
		return {
			"mode": "env", "save_root": save_root, "settings_path": settings_path,
			"data_dir": env_data_dir, "bootstrap": {}, "error": "",
			"from_env": true,
		}
	var store := DataDirStore.new(resolve_bootstrap_path(plat, env))
	var loaded := store.read_bootstrap()
	if bool(loaded.get("ok", false)):
		var data_dir := str(loaded["data"]["data_dir"])
		var inspected := inspect_data_dir(data_dir, platform_name, env)
		if bool(inspected.get("exists", false)) and bool(inspected.get("writable", false)):
			return {
				"mode": "bootstrap", "save_root": data_dir.path_join("saves"),
				"settings_path": data_dir.path_join("settings.json"),
				"data_dir": data_dir, "bootstrap": loaded, "error": "",
				"from_env": false,
			}
		if not bool(inspected.get("exists", false)):
			return {
				"mode": "recovery", "save_root": "", "settings_path": "",
				"data_dir": data_dir, "bootstrap": loaded,
				"error": "Папка данных не найдена: «%s»." % data_dir,
				"recovery_reason": "missing", "from_env": false,
			}
		return {
			"mode": "recovery", "save_root": "", "settings_path": "",
			"data_dir": data_dir, "bootstrap": loaded,
			"error": "Нет прав на запись в папку данных: «%s»." % data_dir,
			"recovery_reason": "not_writable", "from_env": false,
		}
	return {
		"mode": "wizard", "save_root": "", "settings_path": "",
		"data_dir": default_data_dir(), "bootstrap": loaded,
		"error": str(loaded.get("error", "")), "bootstrap_source": str(loaded.get("source", "missing")),
		"from_env": false,
	}
