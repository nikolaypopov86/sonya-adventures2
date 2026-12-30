class_name SettingsStore
extends RefCounted
## Persists application settings as one small JSON file.
##
## The file lives next to the saves directory by default
## (user://settings.json beside user://saves/). Replacement is atomic: the new
## JSON is written and verified in <file>.tmp, the previous file is moved to
## <file>.bak, then the new file is committed. A corrupt primary falls back to
## the backup and finally to the supplied defaults.

const SCHEMA_VERSION := 1
const PERSISTED_KEYS: Array[String] = [
	"music_volume", "sound_volume", "timer_enabled", "fullscreen", "vsync",
	"hud_transparency", "cat_palette", "network_port", "player_name",
]

var path := "user://settings.json"
var _path_abs := ""
var _tmp_abs := ""
var _bak_abs := ""


func _init(p_path: String = "user://settings.json") -> void:
	path = p_path
	_path_abs = ProjectSettings.globalize_path(p_path)
	_tmp_abs = _path_abs + ".tmp"
	_bak_abs = _path_abs + ".bak"


## Returns {"ok", "data", "error", "warnings", "source"}.
## "data" always contains all persisted keys. A missing file is not an error:
## ok=false, error="", source="defaults".
func load_raw(defaults: Dictionary) -> Dictionary:
	var main := _read_file(_path_abs, defaults)
	if bool(main.get("ok", false)):
		return {
			"ok": true, "data": main["data"], "error": "",
			"warnings": main.get("warnings", []), "source": "primary",
		}
	var backup := _read_file(_bak_abs, defaults)
	if bool(backup.get("ok", false)):
		var warnings: Array = []
		var main_error := str(main.get("error", ""))
		if main_error != "":
			warnings.append(main_error)
		warnings.append("settings backup was used")
		return {
			"ok": true, "data": backup["data"], "error": "",
			"warnings": warnings, "source": "backup",
		}
	var errors: Array = []
	var main_err := str(main.get("error", ""))
	var backup_err := str(backup.get("error", ""))
	if main_err != "":
		errors.append(main_err)
	if backup_err != "":
		errors.append("backup: " + backup_err)
	return {
		"ok": false, "data": _defaults_only(defaults),
		"error": "; ".join(PackedStringArray(errors)), "warnings": [], "source": "defaults",
	}


## Atomically writes only the persisted keys plus schema_version.
## Returns {"ok": bool, "error": String}.
func save(settings: Dictionary) -> Dictionary:
	var payload: Dictionary = {"schema_version": SCHEMA_VERSION}
	for key in PERSISTED_KEYS:
		if settings.has(key):
			payload[key] = settings[key]
	var text := JSON.stringify(payload, "  ")
	var parsed = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY or not _is_schema_value(parsed.get("schema_version", null)):
		return _failure("serialized settings are invalid")
	var dir_abs := _path_abs.get_base_dir()
	if dir_abs != "" and not DirAccess.dir_exists_absolute(dir_abs):
		var mkdir_err := DirAccess.make_dir_recursive_absolute(dir_abs)
		if mkdir_err != OK and not DirAccess.dir_exists_absolute(dir_abs):
			return _failure("cannot create settings directory (error %d)" % mkdir_err)
	if FileAccess.file_exists(_tmp_abs):
		DirAccess.remove_absolute(_tmp_abs)
	var file := FileAccess.open(_tmp_abs, FileAccess.WRITE)
	if file == null:
		return _failure("cannot write settings (error %d)" % FileAccess.get_open_error())
	file.store_string(text)
	file.flush()
	file.close()
	var tmp_check := _read_json_object(_tmp_abs)
	if not bool(tmp_check.get("ok", false)):
		if FileAccess.file_exists(_tmp_abs):
			DirAccess.remove_absolute(_tmp_abs)
		return _failure("settings temporary file verification failed: " + str(tmp_check.get("error", "")))

	if FileAccess.file_exists(_bak_abs):
		DirAccess.remove_absolute(_bak_abs)
	var had_main := FileAccess.file_exists(_path_abs)
	if had_main:
		if DirAccess.rename_absolute(_path_abs, _bak_abs) != OK:
			if FileAccess.file_exists(_tmp_abs):
				DirAccess.remove_absolute(_tmp_abs)
			return _failure("cannot replace settings file")
	if DirAccess.rename_absolute(_tmp_abs, _path_abs) != OK:
		if had_main and FileAccess.file_exists(_bak_abs):
			DirAccess.rename_absolute(_bak_abs, _path_abs)
		if FileAccess.file_exists(_tmp_abs):
			DirAccess.remove_absolute(_tmp_abs)
		return _failure("cannot commit settings file")
	var committed := _read_json_object(_path_abs)
	if not bool(committed.get("ok", false)):
		if FileAccess.file_exists(_path_abs):
			DirAccess.remove_absolute(_path_abs)
		if had_main and FileAccess.file_exists(_bak_abs):
			DirAccess.rename_absolute(_bak_abs, _path_abs)
		return _failure("committed settings file failed verification: " + str(committed.get("error", "")))
	if FileAccess.file_exists(_bak_abs):
		DirAccess.remove_absolute(_bak_abs)
	return {"ok": true, "error": ""}


func _read_file(abs_path: String, defaults: Dictionary) -> Dictionary:
	var parsed := _read_json_object(abs_path)
	if not bool(parsed.get("ok", false)):
		return {
			"ok": false, "data": _defaults_only(defaults),
			"error": str(parsed.get("error", "")), "warnings": [],
		}
	var sanitized := _sanitize(parsed["raw"], defaults)
	return {
		"ok": true, "data": sanitized["data"], "error": "",
		"warnings": sanitized["warnings"],
	}


func _read_json_object(abs_path: String) -> Dictionary:
	if not FileAccess.file_exists(abs_path):
		return {"ok": false, "raw": {}, "error": ""}
	var file := FileAccess.open(abs_path, FileAccess.READ)
	if file == null:
		return {"ok": false, "raw": {}, "error": "cannot open settings file (error %d)" % FileAccess.get_open_error()}
	var text := file.get_as_text()
	file.close()
	var parser := JSON.new()
	if parser.parse(text) != OK:
		return {"ok": false, "raw": {}, "error": "settings file is not valid JSON"}
	var raw = parser.data
	if typeof(raw) != TYPE_DICTIONARY:
		return {"ok": false, "raw": {}, "error": "settings file must contain a JSON object"}
	var schema = raw.get("schema_version", null)
	if not _is_schema_value(schema):
		return {"ok": false, "raw": {}, "error": "unsupported settings schema_version"}
	return {"ok": true, "raw": raw, "error": ""}


func _sanitize(raw: Dictionary, defaults: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	var warnings: Array = []
	for key in PERSISTED_KEYS:
		var fallback = defaults.get(key)
		if not raw.has(key):
			out[key] = fallback
			continue
		var checked := _sanitize_field(key, raw[key], fallback)
		if bool(checked.get("ok", false)):
			out[key] = checked["value"]
		else:
			out[key] = fallback
			warnings.append("settings: invalid %s, using default" % key)
	return {"data": out, "warnings": warnings}


func _sanitize_field(key: String, value, fallback) -> Dictionary:
	match key:
		"music_volume", "sound_volume", "hud_transparency":
			if not _is_number(value):
				return {"ok": false}
			var number := float(value)
			if is_nan(number) or is_inf(number):
				return {"ok": false}
			return {"ok": true, "value": clampf(number, 0.0, 1.0)}
		"timer_enabled", "fullscreen", "vsync":
			if typeof(value) != TYPE_BOOL:
				return {"ok": false}
			return {"ok": true, "value": value}
		"network_port":
			if not _is_number(value):
				return {"ok": false}
			var port_float := float(value)
			if is_nan(port_float) or is_inf(port_float):
				return {"ok": false}
			if port_float < 1.0 or port_float > 65535.0 or port_float != floor(port_float):
				return {"ok": false}
			return {"ok": true, "value": int(port_float)}
		"cat_palette", "player_name":
			if typeof(value) != TYPE_STRING:
				return {"ok": false}
			return {"ok": true, "value": value}
	return {"ok": false}


func _defaults_only(defaults: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for key in PERSISTED_KEYS:
		out[key] = defaults.get(key)
	return out


static func _is_number(value) -> bool:
	return typeof(value) == TYPE_INT or typeof(value) == TYPE_FLOAT


static func _is_schema_value(value) -> bool:
	if not _is_number(value):
		return false
	var number := float(value)
	return not is_nan(number) and not is_inf(number) \
		and number == floor(number) and int(number) == SCHEMA_VERSION


func _failure(message: String) -> Dictionary:
	return {"ok": false, "error": message}
