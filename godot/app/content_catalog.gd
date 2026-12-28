class_name ContentCatalog
extends RefCounted
## Read-only, cached access to the converted content JSON in res://content.
## Paths inside the JSON are used verbatim (res://content/..., res://assets/...).

const MANIFEST_PATH := "res://content/manifest.json"
const GAMEPLAY_PATH := "res://content/gameplay.json"
const LEVELS_DIR := "res://content/levels/"

var _manifest: Dictionary = {}
var _gameplay: Dictionary = {}
var _levels: Dictionary = {}
var _manifest_loaded: bool = false
var _gameplay_loaded: bool = false


func load_manifest() -> Dictionary:
	if _manifest_loaded:
		return _manifest
	var data = _read_json(MANIFEST_PATH)
	if typeof(data) != TYPE_DICTIONARY or typeof(data.get("levels", null)) != TYPE_ARRAY:
		push_error("ContentCatalog: cannot load manifest at %s" % MANIFEST_PATH)
		return {}
	_manifest = data
	_manifest_loaded = true
	return _manifest


func manifest() -> Dictionary:
	return load_manifest()


func load_gameplay() -> Dictionary:
	if _gameplay_loaded:
		return _gameplay
	var data = _read_json(GAMEPLAY_PATH)
	if typeof(data) != TYPE_DICTIONARY or data.is_empty():
		push_error("ContentCatalog: cannot load gameplay config at %s" % GAMEPLAY_PATH)
		return {}
	_gameplay = data
	_gameplay_loaded = true
	return _gameplay


func load_level(number: int) -> Dictionary:
	if _levels.has(number):
		return _levels[number]
	var path := _level_path(number)
	if path == "":
		push_error("ContentCatalog: level %d is not present in the manifest" % number)
		return {}
	var data = _read_json(path)
	if typeof(data) != TYPE_DICTIONARY or data.is_empty():
		push_error("ContentCatalog: cannot load level %d from %s" % [number, path])
		return {}
	_levels[number] = data
	return data


func _level_path(number: int) -> String:
	var m := load_manifest()
	if m.is_empty():
		return ""
	for entry in m.get("levels", []):
		if typeof(entry) == TYPE_DICTIONARY and int(entry.get("number", -1)) == number:
			var f := str(entry.get("file", ""))
			if f != "":
				return f
			break
	if number <= 0:
		return ""
	return "%smap_%02d.json" % [LEVELS_DIR, number]


func _read_json(path: String) -> Variant:
	if path == "" or not FileAccess.file_exists(path):
		return null
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return null
	var text := f.get_as_text()
	f.close()
	if text.strip_edges() == "":
		return null
	return JSON.parse_string(text)
