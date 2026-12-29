class_name SaveStore
extends RefCounted
## Persistence for solo saves under user://saves/<id>/.
##
## Metadata is replaced atomically with a temporary file and a short-lived
## backup. Thumbnail files are versioned: a new image is written first, the
## metadata is committed second, and only then are older images removed.

const SaveRecordScript := preload("res://saves/save_record.gd")
const META_FILE := "meta.json"

var base_dir := "user://saves"
var _root_abs := ""
var _now_provider: Callable = Callable()


func _init(p_base_dir: String = "user://saves", now_provider: Callable = Callable()) -> void:
	base_dir = p_base_dir
	_root_abs = ProjectSettings.globalize_path(base_dir)
	_now_provider = now_provider


func now_ms() -> int:
	if _now_provider.is_valid():
		return int(_now_provider.call())
	return int(Time.get_unix_time_from_system() * 1000.0)


func make_new_record(
		cat_name: String, p_palette_id: String, p_level: int,
		p_score: int, p_lives: int, timestamp_ms: int = -1
) -> SaveRecord:
	var now := timestamp_ms if timestamp_ms >= 0 else now_ms()
	var record := SaveRecord.new()
	record.id = new_id(now)
	record.cat_name = cat_name
	record.palette_id = p_palette_id
	record.level = p_level
	record.score = p_score
	record.lives = p_lives
	record.state = SaveRecordScript.STATE_IN_PROGRESS
	record.created_at_ms = now
	record.saved_at_ms = now
	record.finished_at_ms = 0
	return record


func new_id(now: int) -> String:
	var stamp := Time.get_datetime_string_from_unix_time(int(now / 1000.0), false)
	stamp = stamp.replace("-", "").replace(":", "")
	for _attempt in 32:
		var candidate := "run_%s_%08x" % [stamp, randi()]
		if not DirAccess.dir_exists_absolute(_root_abs.path_join(candidate)):
			return candidate
	return "run_%s_%08x%08x" % [stamp, randi(), randi()]


func list_records() -> Array:
	var out: Array = []
	if not DirAccess.dir_exists_absolute(_root_abs):
		return out
	var dir := DirAccess.open(_root_abs)
	if dir == null:
		return out
	dir.include_hidden = false
	for entry in dir.get_directories():
		var loaded := _read_record_dir(_root_abs.path_join(entry), entry)
		if bool(loaded.get("ok", false)):
			out.append(loaded["record"])
	out.sort_custom(func(a, b) -> bool:
		if a.saved_at_ms == b.saved_at_ms:
			if a.created_at_ms == b.created_at_ms:
				return a.id > b.id
			return a.created_at_ms > b.created_at_ms
		return a.saved_at_ms > b.saved_at_ms)
	return out


func read_record(record_id: String) -> Dictionary:
	if not _is_safe_id(record_id):
		return _failure("invalid save id")
	var dir_abs := _root_abs.path_join(record_id)
	if not DirAccess.dir_exists_absolute(dir_abs):
		return _failure("save not found")
	return _read_record_dir(dir_abs, record_id)


func thumbnail_path(record: SaveRecord) -> String:
	if record == null or record.thumbnail == "" or not _is_safe_file(record.thumbnail):
		return ""
	var path := _record_dir(record.id).path_join(record.thumbnail)
	return path if FileAccess.file_exists(path) else ""


## Creates or updates a record. With replace_thumbnail=true the new image is
## committed as a fresh versioned file (or the reference is cleared when the
## image is absent/failed), never pairing new progress with an old picture.
func write_record(record: SaveRecord, image: Image = null, replace_thumbnail: bool = false) -> Dictionary:
	if record == null:
		return _failure("record is missing")
	var validated: Dictionary = SaveRecordScript.from_dict(record.to_dict())
	if not bool(validated.get("ok", false)):
		return validated
	var working: SaveRecord = validated["record"]
	var dir_abs := _record_dir(working.id)
	var dir_err := DirAccess.make_dir_recursive_absolute(dir_abs)
	if dir_err != OK and not DirAccess.dir_exists_absolute(dir_abs):
		return _failure("cannot create save directory (error %d)" % dir_err)
	_recover_primary_if_possible(dir_abs, working.id)

	var new_thumb_abs := ""
	if replace_thumbnail:
		working.thumbnail = ""
		working.thumbnail_fingerprint = ""
		if image != null and not image.is_empty():
			var version := _next_thumbnail_version(dir_abs, record.thumbnail)
			var filename := "thumb_%04d.png" % version
			var tmp_abs := dir_abs.path_join(filename + ".tmp")
			var final_abs := dir_abs.path_join(filename)
			var save_err := image.save_png(tmp_abs)
			if save_err == OK and DirAccess.rename_absolute(tmp_abs, final_abs) == OK:
				new_thumb_abs = final_abs
				working.thumbnail = filename
				working.thumbnail_fingerprint = record.thumbnail_fingerprint
			else:
				if FileAccess.file_exists(tmp_abs):
					DirAccess.remove_absolute(tmp_abs)

	var committed := _commit_meta(dir_abs, working)
	if not bool(committed.get("ok", false)):
		if new_thumb_abs != "":
			DirAccess.remove_absolute(new_thumb_abs)
		return committed
	_cleanup_record_dir(dir_abs, working.thumbnail)
	return {"ok": true, "record": working, "error": ""}


func delete_record(record_id: String) -> Dictionary:
	if not _is_safe_id(record_id):
		return _failure("invalid save id")
	var dir_abs := _root_abs.path_join(record_id)
	if not DirAccess.dir_exists_absolute(dir_abs):
		return _failure("save not found")
	var err := _remove_tree(dir_abs)
	if err != OK:
		return _failure("cannot delete save (error %d)" % err)
	return {"ok": true, "error": ""}


func _record_dir(record_id: String) -> String:
	return _root_abs.path_join(record_id)


func _read_record_dir(dir_abs: String, expected_id: String) -> Dictionary:
	var main := _read_meta(dir_abs.path_join(META_FILE), expected_id)
	if bool(main.get("ok", false)):
		return main
	var backup := _read_meta(dir_abs.path_join(META_FILE + ".bak"), expected_id)
	if bool(backup.get("ok", false)):
		return backup
	return _failure(str(main.get("error", "save is unreadable")))


func _read_meta(path: String, expected_id: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return _failure("metadata file is missing")
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return _failure("cannot open metadata (error %d)" % FileAccess.get_open_error())
	var text := file.get_as_text()
	file.close()
	var parser := JSON.new()
	if parser.parse(text) != OK:
		return _failure("metadata is not valid JSON")
	var parsed = parser.data
	var result: Dictionary = SaveRecordScript.from_dict(parsed)
	if not bool(result.get("ok", false)):
		return result
	var record: SaveRecord = result["record"]
	if record.id != expected_id:
		return _failure("metadata id does not match its directory")
	return result


func _recover_primary_if_possible(dir_abs: String, expected_id: String) -> void:
	var main_abs := dir_abs.path_join(META_FILE)
	var backup_abs := dir_abs.path_join(META_FILE + ".bak")
	if bool(_read_meta(main_abs, expected_id).get("ok", false)):
		return
	if not bool(_read_meta(backup_abs, expected_id).get("ok", false)):
		return
	if FileAccess.file_exists(main_abs):
		DirAccess.remove_absolute(main_abs)
	DirAccess.rename_absolute(backup_abs, main_abs)


func _commit_meta(dir_abs: String, record: SaveRecord) -> Dictionary:
	var meta_abs := dir_abs.path_join(META_FILE)
	var tmp_abs := meta_abs + ".tmp"
	var bak_abs := meta_abs + ".bak"
	var text := JSON.stringify(record.to_dict(), "  ")
	var parsed = JSON.parse_string(text)
	var check: Dictionary = SaveRecordScript.from_dict(parsed)
	if not bool(check.get("ok", false)):
		return _failure("serialized metadata is invalid: " + str(check.get("error", "")))
	var file := FileAccess.open(tmp_abs, FileAccess.WRITE)
	if file == null:
		return _failure("cannot write metadata (error %d)" % FileAccess.get_open_error())
	file.store_string(text)
	file.flush()
	file.close()
	if not bool(_read_meta(tmp_abs, record.id).get("ok", false)):
		DirAccess.remove_absolute(tmp_abs)
		return _failure("metadata verification failed")

	if FileAccess.file_exists(bak_abs):
		DirAccess.remove_absolute(bak_abs)
	if FileAccess.file_exists(meta_abs):
		if DirAccess.rename_absolute(meta_abs, bak_abs) != OK:
			DirAccess.remove_absolute(tmp_abs)
			return _failure("cannot replace save metadata")
	if DirAccess.rename_absolute(tmp_abs, meta_abs) != OK:
		if FileAccess.file_exists(bak_abs):
			DirAccess.rename_absolute(bak_abs, meta_abs)
		if FileAccess.file_exists(tmp_abs):
			DirAccess.remove_absolute(tmp_abs)
		return _failure("cannot commit save metadata")
	if not bool(_read_meta(meta_abs, record.id).get("ok", false)):
		DirAccess.remove_absolute(meta_abs)
		if FileAccess.file_exists(bak_abs):
			DirAccess.rename_absolute(bak_abs, meta_abs)
		return _failure("committed metadata failed verification")
	if FileAccess.file_exists(bak_abs):
		DirAccess.remove_absolute(bak_abs)
	return {"ok": true, "error": ""}


func _next_thumbnail_version(dir_abs: String, current_name: String) -> int:
	var highest := 0
	var dir := DirAccess.open(dir_abs)
	if dir != null:
		var rx := RegEx.new()
		rx.compile("^thumb_(\\d+)\\.png$")
		for file_name in dir.get_files():
			var found := rx.search(file_name)
			if found != null:
				highest = maxi(highest, int(found.get_string(1)))
	var current := RegEx.new()
	current.compile("^thumb_(\\d+)\\.png$")
	var current_match := current.search(current_name)
	if current_match != null:
		highest = maxi(highest, int(current_match.get_string(1)))
	return highest + 1


func _cleanup_record_dir(dir_abs: String, current_thumbnail: String) -> void:
	var dir := DirAccess.open(dir_abs)
	if dir == null:
		return
	for file_name in dir.get_files():
		var remove := false
		if file_name.begins_with("thumb_"):
			remove = file_name != current_thumbnail
		elif file_name == META_FILE + ".tmp" or file_name == META_FILE + ".bak":
			remove = true
		if remove:
			DirAccess.remove_absolute(dir_abs.path_join(file_name))


func _remove_tree(path: String) -> int:
	var dir := DirAccess.open(path)
	if dir == null:
		return ERR_CANT_OPEN
	dir.include_hidden = false
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if entry != "." and entry != "..":
			var child := path.path_join(entry)
			if dir.current_is_dir():
				var nested := _remove_tree(child)
				if nested != OK:
					dir.list_dir_end()
					return nested
			else:
				var removed := DirAccess.remove_absolute(child)
				if removed != OK:
					dir.list_dir_end()
					return removed
		entry = dir.get_next()
	dir.list_dir_end()
	return DirAccess.remove_absolute(path)


func _is_safe_id(value: String) -> bool:
	if value == "" or value.length() > 80:
		return false
	for i in value.length():
		var c := value.unicode_at(i)
		if not ((c >= 48 and c <= 57) or (c >= 65 and c <= 90) \
				or (c >= 97 and c <= 122) or c == 95 or c == 45):
			return false
	return true


func _is_safe_file(value: String) -> bool:
	if value == "" or value.length() > 128 or value == "." or value == "..":
		return false
	for i in value.length():
		var c := value.unicode_at(i)
		if not ((c >= 48 and c <= 57) or (c >= 65 and c <= 90) \
				or (c >= 97 and c <= 122) or c == 95 or c == 45 or c == 46):
			return false
	return true


func _failure(message: String) -> Dictionary:
	return {"ok": false, "record": null, "error": message}
