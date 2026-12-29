class_name SaveRecord
extends RefCounted
## Versioned metadata for one solo save. The record is pure data: persistence
## lives in SaveStore, gameplay compatibility and UI state live in App.

const PlayerName := preload("res://net/player_name.gd")

const SCHEMA_VERSION := 1
const STATE_IN_PROGRESS := "in_progress"
const STATE_VICTORY := "victory"
const STATE_DEFEAT := "defeat"

var id := ""
var cat_name := ""
var palette_id := ""
var level := 1
var score := 0
var lives := 1
var state := STATE_IN_PROGRESS
var created_at_ms := 0
var saved_at_ms := 0
var finished_at_ms := 0
var thumbnail := ""
var thumbnail_fingerprint := ""


func is_finished() -> bool:
	return state == STATE_VICTORY or state == STATE_DEFEAT


func thumbnail_matches(level_number: int, wanted_palette: String, fingerprint: String) -> bool:
	return thumbnail != "" and level == level_number and palette_id == wanted_palette \
		and thumbnail_fingerprint == fingerprint


func to_dict() -> Dictionary:
	return {
		"schema_version": SCHEMA_VERSION,
		"id": id,
		"cat_name": cat_name,
		"palette_id": palette_id,
		"level": level,
		"score": score,
		"lives": lives,
		"state": state,
		"created_at_ms": created_at_ms,
		"saved_at_ms": saved_at_ms,
		"finished_at_ms": finished_at_ms,
		"thumbnail": thumbnail,
		"thumbnail_fingerprint": thumbnail_fingerprint,
	}


func duplicated() -> SaveRecord:
	var out := SaveRecord.new()
	out.id = id
	out.cat_name = cat_name
	out.palette_id = palette_id
	out.level = level
	out.score = score
	out.lives = lives
	out.state = state
	out.created_at_ms = created_at_ms
	out.saved_at_ms = saved_at_ms
	out.finished_at_ms = finished_at_ms
	out.thumbnail = thumbnail
	out.thumbnail_fingerprint = thumbnail_fingerprint
	return out


static func from_dict(raw: Variant) -> Dictionary:
	if typeof(raw) != TYPE_DICTIONARY:
		return _failure("meta.json must contain a JSON object")
	var data: Dictionary = raw
	if not _is_int(data.get("schema_version", null)) or int(data["schema_version"]) != SCHEMA_VERSION:
		return _failure("unsupported schema_version")
	for key in [
		"id", "cat_name", "palette_id", "state", "thumbnail", "thumbnail_fingerprint",
	]:
		if typeof(data.get(key, null)) != TYPE_STRING:
			return _failure("field '%s' must be a string" % key)
	for key in ["level", "score", "lives", "created_at_ms", "saved_at_ms", "finished_at_ms"]:
		if not _is_int(data.get(key, null)):
			return _failure("field '%s' must be an integer" % key)

	var record_id := str(data["id"])
	if not _is_safe_name(record_id, 80):
		return _failure("field 'id' is not a safe identifier")
	var name_result: Dictionary = PlayerName.validate(data["cat_name"])
	if not bool(name_result.get("ok", false)):
		return _failure("field 'cat_name' is invalid")
	var wanted_palette := str(data["palette_id"])
	if wanted_palette == "" or wanted_palette.length() > 64:
		return _failure("field 'palette_id' is invalid")
	var wanted_state := str(data["state"])
	if not (wanted_state in [STATE_IN_PROGRESS, STATE_VICTORY, STATE_DEFEAT]):
		return _failure("field 'state' is invalid")
	var wanted_thumbnail := str(data["thumbnail"])
	if wanted_thumbnail != "" and not _is_safe_name(wanted_thumbnail, 128):
		return _failure("field 'thumbnail' is not a safe file name")

	var wanted_level := int(data["level"])
	var wanted_score := int(data["score"])
	var wanted_lives := int(data["lives"])
	var created := int(data["created_at_ms"])
	var saved := int(data["saved_at_ms"])
	var finished := int(data["finished_at_ms"])
	if wanted_level < 1:
		return _failure("field 'level' must be positive")
	if wanted_score < 0:
		return _failure("field 'score' must be non-negative")
	if wanted_lives < 0 or (wanted_state == STATE_IN_PROGRESS and wanted_lives < 1):
		return _failure("field 'lives' must be positive for an in-progress save")
	if created <= 0 or saved < created:
		return _failure("save timestamps are invalid")
	if wanted_state == STATE_IN_PROGRESS:
		if finished != 0:
			return _failure("in-progress save must not have finished_at_ms")
	elif finished <= 0 or finished > saved:
		return _failure("finished save timestamps are invalid")

	var record := SaveRecord.new()
	record.id = record_id
	record.cat_name = str(name_result.get("name", ""))
	record.palette_id = wanted_palette
	record.level = wanted_level
	record.score = wanted_score
	record.lives = wanted_lives
	record.state = wanted_state
	record.created_at_ms = created
	record.saved_at_ms = saved
	record.finished_at_ms = finished
	record.thumbnail = wanted_thumbnail
	record.thumbnail_fingerprint = str(data["thumbnail_fingerprint"])
	return {"ok": true, "record": record, "error": ""}


static func _is_int(value: Variant) -> bool:
	if typeof(value) == TYPE_INT:
		return true
	if typeof(value) == TYPE_FLOAT:
		var f := float(value)
		return is_finite(f) and floorf(f) == f and absf(f) <= 9007199254740991.0
	return false


static func _is_safe_name(value: String, max_length: int) -> bool:
	if value == "" or value.length() > max_length or value == "." or value == "..":
		return false
	for i in value.length():
		var c := value.unicode_at(i)
		var ok := (c >= 48 and c <= 57) or (c >= 65 and c <= 90) \
			or (c >= 97 and c <= 122) or c == 95 or c == 45 or c == 46
		if not ok:
			return false
	return true


static func _failure(message: String) -> Dictionary:
	return {"ok": false, "record": null, "error": message}
