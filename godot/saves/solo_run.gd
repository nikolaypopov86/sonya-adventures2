class_name SoloRun
extends RefCounted
## In-memory context of the one active solo run. It never owns the world or the
## Go session; App coordinates those and uses this object for save identity,
## palette, checkpoint and pending terminal finalization.

var record: SaveRecord = null
var loaded := false
var pending_terminal := false
var deleted := false

var _cat_name := ""
var _palette_id := ""


func configure_new(cat_name: String, palette_id: String) -> void:
	record = null
	_cat_name = cat_name
	_palette_id = palette_id
	loaded = false
	pending_terminal = false
	deleted = false


func configure_loaded(saved: SaveRecord) -> void:
	record = saved.duplicated()
	_cat_name = record.cat_name
	_palette_id = record.palette_id
	loaded = true
	pending_terminal = false
	deleted = false


func has_record() -> bool:
	return record != null


func get_cat_name() -> String:
	return record.cat_name if record != null else _cat_name


func get_palette_id() -> String:
	return record.palette_id if record != null else _palette_id


func get_checkpoint() -> Dictionary:
	if record == null:
		return {}
	return {"level": record.level, "score": record.score, "lives": record.lives}


## Builds the next metadata state without mutating the committed record.
func build_checkpoint(
		store: SaveStore, level_number: int, checkpoint_score: int, checkpoint_lives: int, now_ms: int
) -> SaveRecord:
	if record == null:
		return store.make_new_record(
			get_cat_name(), get_palette_id(), level_number, checkpoint_score, checkpoint_lives, now_ms
		)
	var next := record.duplicated()
	next.level = level_number
	next.score = checkpoint_score
	next.lives = checkpoint_lives
	next.saved_at_ms = maxi(record.saved_at_ms, now_ms)
	next.state = SaveRecord.STATE_IN_PROGRESS
	next.finished_at_ms = 0
	return next


func build_terminal(state: String, now_ms: int, final_score: int = -1, final_lives: int = -1) -> SaveRecord:
	var next := record.duplicated()
	var timestamp := maxi(record.saved_at_ms, now_ms)
	next.state = state
	if final_score >= 0:
		next.score = final_score
	if final_lives >= 0:
		next.lives = final_lives
	next.saved_at_ms = timestamp
	next.finished_at_ms = timestamp
	return next
