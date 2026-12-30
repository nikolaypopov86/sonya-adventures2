extends SceneTree
## Save persistence, save-selection UI and solo lifecycle checks.
##
## Run:
##   godot --headless --path godot --script res://tests/run_saves_checks.gd

const SaveStoreScript := preload("res://saves/save_store.gd")
const SaveRecordScript := preload("res://saves/save_record.gd")
const SaveTimeScript := preload("res://saves/save_time.gd")

const WATCHDOG_SECONDS := 240.0

var _passed := 0
var _failed := 0
var _fail_messages: Array = []
var _temp_dirs: Array = []


class TestClock extends RefCounted:
	var now_ms: int = 1798558200000

	func _init(start_ms: int = 1798558200000) -> void:
		now_ms = start_ms

	func now() -> int:
		return now_ms


class FakeRenderer extends Node:
	var calls: Array = []

	func render_start(level: int, palette_id: String) -> Dictionary:
		calls.append({"level": level, "palette": palette_id})
		await get_tree().process_frame
		var image := Image.create(16, 16, false, Image.FORMAT_RGBA8)
		image.fill(Color(0.32, 0.46, 0.62, 1.0))
		return {"ok": true, "image": image, "error": ""}


class FlakyStore extends SaveStore:
	var fail_finish := false

	func _init(base: String, provider: Callable) -> void:
		super._init(base, provider)

	func write_record(record: SaveRecord, image: Image = null, replace_thumbnail: bool = false) -> Dictionary:
		if fail_finish and record != null and record.is_finished():
			return {"ok": false, "record": null, "error": "injected finish failure"}
		return super.write_record(record, image, replace_thumbnail)


func _initialize() -> void:
	_run.call_deferred()


func _on_watchdog() -> void:
	print("FAIL: save checks timed out after %.0f s" % WATCHDOG_SECONDS)
	_cleanup()
	quit(1)


func _run() -> void:
	var watchdog := create_timer(WATCHDOG_SECONDS, true, false, true)
	watchdog.timeout.connect(_on_watchdog)
	await process_frame
	_test_record_and_time()
	_test_store()
	await _test_app_save_flow()
	_cleanup()
	_finish()


func _finish() -> void:
	print("")
	print("=== Save checks: %d passed, %d failed ===" % [_passed, _failed])
	for message in _fail_messages:
		print("  FAILED: " + str(message))
	quit(1 if _failed > 0 else 0)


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


func _wait_until(predicate: Callable, timeout_s: float = 6.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while true:
		if bool(predicate.call()):
			return true
		if Time.get_ticks_msec() >= deadline:
			return false
		await process_frame
	return false


func _make_temp_dir(tag: String) -> String:
	var path := ProjectSettings.globalize_path(
		"user://saves_check_%s_%d_%d" % [tag, Time.get_ticks_usec(), randi() % 100000]
	)
	DirAccess.make_dir_recursive_absolute(path)
	_temp_dirs.append(path)
	return path


func _cleanup() -> void:
	for path in _temp_dirs:
		_remove_tree(path)
	_temp_dirs.clear()


func _remove_tree(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.include_hidden = false
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if entry != "." and entry != "..":
			var child := path.path_join(entry)
			if dir.current_is_dir():
				_remove_tree(child)
			else:
				DirAccess.remove_absolute(child)
		entry = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(path)


func _image(fill: Color) -> Image:
	var image := Image.create(12, 12, false, Image.FORMAT_RGBA8)
	image.fill(fill)
	return image


func _valid_dict() -> Dictionary:
	return {
		"schema_version": 1,
		"id": "run_20261229T153000_deadbeef",
		"cat_name": "  Соня   Луна ",
		"palette_id": "violet",
		"level": 7,
		"score": 1250,
		"lives": 4,
		"state": "in_progress",
		"created_at_ms": 1798551000000,
		"saved_at_ms": 1798552200000,
		"finished_at_ms": 0,
		"thumbnail": "thumb_0002.png",
		"thumbnail_fingerprint": "fp-1",
	}


func _test_record_and_time() -> void:
	print("-- SaveRecord and time")
	var parsed: Dictionary = SaveRecordScript.from_dict(_valid_dict())
	_check(bool(parsed.get("ok", false)), "record: valid JSON shape is accepted")
	if bool(parsed.get("ok", false)):
		var record: SaveRecord = parsed["record"]
		_check_eq(record.cat_name, "Соня Луна", "record: name is normalized")
		_check_eq(record.to_dict()["level"], 7, "record: round-trip keeps level")
		_check_eq(record.to_dict()["thumbnail_fingerprint"], "fp-1", "record: round-trip keeps thumbnail fingerprint")
		_check(not record.is_finished(), "record: active state is not finished")
		_check(record.thumbnail_matches(7, "violet", "fp-1"), "record: thumbnail key matches")
		_check(not record.thumbnail_matches(8, "violet", "fp-1"), "record: thumbnail key rejects another level")

	var bad_cases: Array = []
	var bad: Dictionary = _valid_dict()
	bad["schema_version"] = 2
	bad_cases.append(["unknown schema", bad])
	bad = _valid_dict()
	bad["cat_name"] = "   "
	bad_cases.append(["empty name", bad])
	bad = _valid_dict()
	bad["score"] = -1
	bad_cases.append(["negative score", bad])
	bad = _valid_dict()
	bad["lives"] = 0
	bad_cases.append(["zero lives", bad])
	bad = _valid_dict()
	bad["saved_at_ms"] = 1
	bad_cases.append(["saved before created", bad])
	bad = _valid_dict()
	bad["finished_at_ms"] = 1798552200000
	bad_cases.append(["active record with finish time", bad])
	bad = _valid_dict()
	bad["thumbnail"] = "../escape.png"
	bad_cases.append(["unsafe thumbnail name", bad])
	for item in bad_cases:
		_check(not bool(SaveRecordScript.from_dict(item[1]).get("ok", false)), "record: rejects " + str(item[0]))

	var finished: Dictionary = _valid_dict()
	finished["state"] = "victory"
	finished["finished_at_ms"] = 1798552200000
	var parsed_finished: Dictionary = SaveRecordScript.from_dict(finished)
	_check(bool(parsed_finished.get("ok", false)) and (parsed_finished["record"] as SaveRecord).is_finished(),
		"record: victory state requires and carries finish time")

	var utc_seconds := 1798558200
	_check_eq(SaveTimeScript.format_local(utc_seconds * 1000, 300), "29.12.2026, 20:30",
		"time: UTC timestamp is shown in UTC+5")
	_check_eq(SaveTimeScript.format_local(utc_seconds * 1000, -60), "29.12.2026, 14:30",
		"time: UTC timestamp is shown in UTC-1")


func _test_store() -> void:
	print("-- SaveStore")
	var dir := _make_temp_dir("store")
	var clock := TestClock.new(1798558200000)
	var store = SaveStoreScript.new(dir, Callable(clock, "now"))
	var first: SaveRecord = store.make_new_record("Соня", "violet", 1, 0, 5)
	first.thumbnail_fingerprint = "fp-a"
	var write_one: Dictionary = store.write_record(first, _image(Color(0.2, 0.3, 0.4)), true)
	_check(bool(write_one.get("ok", false)), "store: first record is written")
	var first_saved: SaveRecord = write_one["record"]
	_check_eq(first_saved.thumbnail, "thumb_0001.png", "store: first thumbnail is version 1")
	_check(FileAccess.file_exists(store.thumbnail_path(first_saved)), "store: first thumbnail exists")
	_check_eq(store.list_records().size(), 1, "store: list returns one record")

	clock.now_ms += 1000
	var second: SaveRecord = store.make_new_record("Соня", "orange", 2, 50, 5)
	var write_two: Dictionary = store.write_record(second, _image(Color(0.6, 0.2, 0.2)), true)
	_check(bool(write_two.get("ok", false)), "store: duplicate name is accepted")
	var second_saved: SaveRecord = write_two["record"]
	_check(second_saved.id != first_saved.id, "store: records get distinct ids")
	var listed: Array = store.list_records()
	_check_eq(listed.size(), 2, "store: lists both records")
	_check_eq(listed[0].id, second_saved.id, "store: newest record sorts first")

	clock.now_ms += 1000
	var touched := second_saved.duplicated()
	touched.saved_at_ms = clock.now_ms
	var touch_result: Dictionary = store.write_record(touched, null, false)
	_check(bool(touch_result.get("ok", false)), "store: timestamp touch succeeds")
	_check_eq((touch_result["record"] as SaveRecord).thumbnail, "thumb_0001.png",
		"store: timestamp touch keeps the same thumbnail")
	_check(FileAccess.file_exists(store.thumbnail_path(touch_result["record"])),
		"store: touched thumbnail still exists")

	clock.now_ms += 1000
	var next_level := (touch_result["record"] as SaveRecord).duplicated()
	next_level.level = 3
	next_level.score = 100
	next_level.saved_at_ms = clock.now_ms
	next_level.thumbnail_fingerprint = "fp-b"
	var replace_result: Dictionary = store.write_record(next_level, _image(Color(0.1, 0.7, 0.3)), true)
	_check(bool(replace_result.get("ok", false)), "store: checkpoint with new image succeeds")
	var replaced: SaveRecord = replace_result["record"]
	_check_eq(replaced.thumbnail, "thumb_0002.png", "store: new thumbnail advances version")
	var dir_abs := dir.path_join(replaced.id)
	_check(not FileAccess.file_exists(dir_abs.path_join("thumb_0001.png")),
		"store: old thumbnail is cleaned after commit")
	var touched_files := _files_in(dir_abs)
	_check(not touched_files.has("meta.json.tmp") and not touched_files.has("meta.json.bak"),
		"store: no temporary metadata remains after commit")

	# A new target whose image is unavailable must not keep the previous level's picture.
	var no_image := replaced.duplicated()
	no_image.level = 4
	no_image.saved_at_ms = clock.now_ms + 1000
	no_image.thumbnail_fingerprint = "fp-c"
	var no_image_result: Dictionary = store.write_record(no_image, null, true)
	_check(bool(no_image_result.get("ok", false)), "store: metadata commits when a new image is unavailable")
	_check_eq((no_image_result["record"] as SaveRecord).thumbnail, "",
		"store: unavailable image clears the thumbnail reference")
	_check(_files_in(dir_abs).filter(func(f: String) -> bool: return f.begins_with("thumb_")).is_empty(),
		"store: no stale thumbnail remains for the new target")

	# Seed a valid image again, then force metadata commit failure by turning
	# the temp metadata path into a directory. The previous pair must survive.
	var with_image := (no_image_result["record"] as SaveRecord).duplicated()
	with_image.level = 5
	with_image.saved_at_ms = clock.now_ms + 2000
	with_image.thumbnail_fingerprint = "fp-d"
	var seeded: Dictionary = store.write_record(with_image, _image(Color(0.8, 0.7, 0.1)), true)
	_check(bool(seeded.get("ok", false)), "store: seed record for failure test")
	var seeded_record: SaveRecord = seeded["record"]
	var old_thumb_name := seeded_record.thumbnail
	var blocked := seeded_record.duplicated()
	blocked.level = 6
	blocked.saved_at_ms = clock.now_ms + 3000
	blocked.thumbnail_fingerprint = "fp-e"
	DirAccess.make_dir_absolute(dir_abs.path_join("meta.json.tmp"))
	var failed: Dictionary = store.write_record(blocked, _image(Color(0.9, 0.1, 0.7)), true)
	_check(not bool(failed.get("ok", false)), "store: metadata failure is reported")
	DirAccess.remove_absolute(dir_abs.path_join("meta.json.tmp"))
	var after_failure: Dictionary = store.read_record(seeded_record.id)
	_check(bool(after_failure.get("ok", false)) and (after_failure["record"] as SaveRecord).level == 5,
		"store: previous checkpoint survives metadata failure")
	_check(FileAccess.file_exists(dir_abs.path_join(old_thumb_name)),
		"store: previous thumbnail survives metadata failure")
	var thumbs_after_failure: Array = _files_in(dir_abs).filter(func(f: String) -> bool: return f.begins_with("thumb_"))
	_check_eq(thumbs_after_failure.size(), 1, "store: failed new image is removed as an orphan")

	# Reading recovers from a backup when the primary metadata is corrupt.
	var meta_path := dir_abs.path_join("meta.json")
	var meta_text := FileAccess.get_file_as_string(meta_path)
	var backup_file := FileAccess.open(meta_path + ".bak", FileAccess.WRITE)
	backup_file.store_string(meta_text)
	backup_file.close()
	var corrupt := FileAccess.open(meta_path, FileAccess.WRITE)
	corrupt.store_string("{broken")
	corrupt.close()
	var recovered: Dictionary = store.read_record(seeded_record.id)
	_check(bool(recovered.get("ok", false)) and (recovered["record"] as SaveRecord).level == 5,
		"store: backup metadata restores a readable record")
	DirAccess.remove_absolute(meta_path + ".bak")
	# Restore the primary so delete/list checks below are independent.
	var repair := FileAccess.open(meta_path, FileAccess.WRITE)
	repair.store_string(meta_text)
	repair.close()

	var broken_dir := dir.path_join("broken_record")
	DirAccess.make_dir_recursive_absolute(broken_dir)
	var bad_file := FileAccess.open(broken_dir.path_join("meta.json"), FileAccess.WRITE)
	bad_file.store_string("{not json")
	bad_file.close()
	_check_eq(store.list_records().size(), 2, "store: structurally broken record is skipped")
	_check(not bool(store.read_record("broken_record").get("ok", false)), "store: broken record is not loadable")

	var finished := seeded_record.duplicated()
	finished.state = SaveRecord.STATE_DEFEAT
	finished.finished_at_ms = clock.now_ms + 5000
	finished.saved_at_ms = finished.finished_at_ms
	var finish_result: Dictionary = store.write_record(finished, null, false)
	_check(bool(finish_result.get("ok", false)) and (finish_result["record"] as SaveRecord).state == "defeat",
		"store: terminal state is persisted without changing the thumbnail")
	var deleted: Dictionary = store.delete_record(seeded_record.id)
	_check(bool(deleted.get("ok", false)) and not DirAccess.dir_exists_absolute(dir_abs),
		"store: delete removes the whole record directory")


func _files_in(path: String) -> Array:
	var out: Array = []
	var dir := DirAccess.open(path)
	if dir == null:
		return out
	for file_name in dir.get_files():
		out.append(file_name)
	return out


func _new_app(save_dir: String, clock: TestClock) -> Array:
	var settings_path := OS.get_environment("SONYA_SETTINGS_PATH")
	if settings_path != "":
		for suffix in ["", ".bak", ".tmp"]:
			var candidate: String = settings_path + str(suffix)
			if FileAccess.file_exists(candidate):
				DirAccess.remove_absolute(candidate)
	var scene: PackedScene = load("res://main.tscn")
	var app = scene.instantiate()
	root.add_child(app)
	await process_frame
	await process_frame
	app.save_store = SaveStoreScript.new(save_dir, Callable(clock, "now"))
	if app.frame_renderer != null and is_instance_valid(app.frame_renderer):
		app.frame_renderer.queue_free()
	var fake := FakeRenderer.new()
	fake.name = "FakeFrameRenderer"
	app.add_child(fake)
	app.frame_renderer = fake
	return [app, fake]


func _send_command(app, type: String, params: Dictionary = {}) -> Dictionary:
	var state := {"done": false, "result": {}, "error": {}}
	await _wait_until(func() -> bool: return app.session_client.is_idle(), 4.0)
	app.session_client.send_command(type, params, func(result: Dictionary, error: Dictionary) -> void:
		state["done"] = true
		state["result"] = result
		state["error"] = error)
	if not bool(state["done"]):
		await _wait_until(func() -> bool: return bool(state["done"]), 5.0)
	return state


func _test_app_save_flow() -> void:
	print("-- App save flow")
	var dir := _make_temp_dir("app")
	var clock := TestClock.new(1798558200000)
	var first_pair: Array = await _new_app(dir, clock)
	var app = first_pair[0]
	var fake: FakeRenderer = first_pair[1]

	# Empty screen and its back button.
	app.open_save_select()
	await process_frame
	await process_frame
	var empty_screen = app.get_current_screen()
	_check_eq(app.get_screen_kind(), "saves", "ui: Load opens the save-selection screen")
	_check(empty_screen != null and empty_screen.is_empty_state_visible(), "ui: empty save list shows the empty state")
	if empty_screen != null:
		empty_screen.get_back_button().pressed.emit()
		await process_frame
		await process_frame
	_check_eq(app.get_screen_kind(), "menu", "ui: Back button returns to the main menu")
	var returned_focus = root.gui_get_focus_owner()
	_check(returned_focus is Button and (returned_focus as Button).text == "Загрузить",
		"ui: Back from saves returns focus to the Load button")

	# The solo dialog has solo copy, requires a name, and does not touch the LAN name.
	app.set_cat_palette("violet")
	app.request_new_solo_game()
	await process_frame
	var dialog = app.get_player_name_dialog()
	_check(dialog != null and dialog.is_dialog_open(), "name: New game opens the name dialog")
	if dialog != null:
		_check_eq(dialog.get_title_text(), "Имя кошки", "name: solo dialog title")
		_check_eq(dialog.get_prompt_text(), "Как зовут кошку?", "name: solo dialog prompt")
		_check(dialog.get_privacy_text().find("записи игры") >= 0, "name: solo privacy text mentions the save")
		_check_eq(dialog.get_continue_button().text, "Начать игру", "name: solo confirm button text")
		_check_eq(dialog.get_name_field().text, "", "name: solo field starts empty")
		dialog.get_continue_button().pressed.emit()
		await process_frame
		_check(dialog.get_error_text() != "" and app.get_solo_run() == null, "name: empty name is rejected")
		dialog.get_name_field().text = "Соня"
		dialog.get_continue_button().pressed.emit()
		await process_frame
		_check(app.get_player_name_dialog() == null, "name: valid name closes the dialog")
		_check_eq(str(app.preferences.get("player_name", "")), "", "name: solo name does not change LAN preferences")
	var running: bool = await _wait_until(func() -> bool:
		return app.get_last_status() == "running" and app.get_active_world() != null, 10.0)
	_check(running, "flow: new solo run reaches running")
	var run1 = app.get_solo_run()
	_check(run1 != null and run1.has_record(), "flow: first level-entry save is created")
	if run1 != null and run1.has_record():
		_check_eq(run1.record.cat_name, "Соня", "flow: cat name is saved")
		_check_eq(run1.record.palette_id, "violet", "flow: palette is captured from settings at start")
		_check_eq(run1.record.level, 1, "flow: first checkpoint is level 1")
		_check_eq(run1.record.score, 0, "flow: first checkpoint score is 0")
		_check_eq(run1.record.lives, 5, "flow: first checkpoint has start lives")
		_check(run1.record.thumbnail != "", "flow: thumbnail is recorded")
		_check(app.save_store.thumbnail_path(run1.record) != "", "flow: thumbnail file exists")
		_check(not run1.record.thumbnail_fingerprint.is_empty(), "flow: thumbnail fingerprint is recorded")
		_check(fake.calls.size() == 1 and int(fake.calls[0]["level"]) == 1 \
			and str(fake.calls[0]["palette"]) == "violet", "renderer: initial preview uses level 1 and violet")
		_check_eq(FileAccess.get_file_as_string(dir.path_join(run1.record.id).path_join("meta.json")).find("\"thumbnail\": \"thumb_0001.png\"") >= 0, true,
			"store: committed metadata references its versioned preview")

	# Finish level 1 through the real Go session; the next checkpoint includes its rewards.
	var pick = await _send_command(app, "pickups", {"coins": 2})
	_check(pick["error"].is_empty(), "flow: level 1 pickups accepted")
	var exit1 = await _send_command(app, "exit.reached")
	_check(exit1["error"].is_empty(), "flow: level 1 exit accepted")
	var level2_running: bool = await _wait_until(func() -> bool:
		return app.get_last_status() == "running" and app.get_active_world() != null \
			and int(app.get_active_world().level_number) == 2, 12.0)
	_check(level2_running, "flow: next level reaches running")
	var record_after_level2: SaveRecord = app.get_solo_run().record
	_check_eq(record_after_level2.level, 2, "flow: transition saves level 2")
	_check_eq(record_after_level2.score, 100, "flow: transition checkpoint includes level 1 rewards")
	_check_eq(record_after_level2.lives, 5, "flow: transition checkpoint keeps lives")
	_check_eq(record_after_level2.thumbnail, "thumb_0002.png", "flow: next level gets a new preview version")
	_check(FileAccess.file_exists(app.save_store.thumbnail_path(record_after_level2)),
		"flow: next-level preview exists")
	_check(fake.calls.size() == 2 and int(fake.calls[1]["level"]) == 2,
		"renderer: next-level preview uses the new level")
	var after3: Array = _files_in(dir.path_join(record_after_level2.id))
	_check(not after3.has("thumb_0001.png"), "store: previous level preview is removed")

	# Progress inside level 2 must not leak into the entry checkpoint on flush.
	var pick2 = await _send_command(app, "pickups", {"coins": 1})
	_check(pick2["error"].is_empty(), "flow: level 2 pickup accepted")
	var before_exit: SaveRecord = app.get_solo_run().record
	_check_eq(before_exit.score, 100, "flush: in-level rewards stay out of the checkpoint")
	var saved_id := record_after_level2.id
	clock.now_ms += 500
	app.queue_free()
	await process_frame
	await process_frame
	var after_exit_store = SaveStoreScript.new(dir, Callable(clock, "now"))
	var after_exit: Dictionary = after_exit_store.read_record(saved_id)
	var migration_time := 0
	_check(bool(after_exit.get("ok", false)), "flush: record is readable after App exit")
	if bool(after_exit.get("ok", false)):
		var exited_run: SaveRecord = after_exit["record"]
		_check_eq(exited_run.level, 2, "flush: App exit keeps the current level")
		_check_eq(exited_run.score, 100, "flush: App exit does not count in-level rewards")
		_check_eq(exited_run.lives, 5, "flush: App exit keeps entry lives")
		_check_eq(exited_run.saved_at_ms, clock.now_ms, "flush: App exit updates the last-saved time")
		migration_time = exited_run.saved_at_ms
		# Simulate a pre-revision save: keep its old thumbnail file, but replace
		# the cache key with the content fingerprint alone.
		var legacy := exited_run.duplicated()
		legacy.thumbnail_fingerprint = str(exited_run.thumbnail_fingerprint).get_slice("|", 0)
		var legacy_written: Dictionary = after_exit_store.write_record(legacy, null, false)
		_check(bool(legacy_written.get("ok", false)), "migration: legacy thumbnail key is prepared")

	# A fresh App must initialize the sidecar before loading. Its default orange
	# setting must not repaint the violet cat from the record.
	clock.now_ms += 10000
	var second_pair: Array = await _new_app(dir, clock)
	var app2 = second_pair[0]
	var fake2: FakeRenderer = second_pair[1]
	_check_eq(app2.palette_id(), "orange", "load: fresh App has the default palette")
	app2.open_save_select()
	await process_frame
	var select_screen = app2.get_current_screen()
	_check_eq(app2.get_screen_kind(), "saves", "load: save screen opens in a fresh App")
	var migration_done: bool = await _wait_until(func() -> bool:
		return select_screen != null and is_instance_valid(select_screen) \
			and app2.get_current_screen() == select_screen and not select_screen.is_busy(), 8.0)
	_check(migration_done, "migration: old thumbnail upgrade finishes and unlocks the screen")
	await process_frame
	var cards: Array = select_screen.get_cards() if select_screen != null else []
	_check_eq(cards.size(), 1, "ui: one saved run is shown")
	_check(fake2.calls.size() == 1 and int(fake2.calls[0]["level"]) == 2 \
		and str(fake2.calls[0]["palette"]) == "violet",
		"migration: legacy preview is re-rendered with the current framing")
	var migrated: Dictionary = app2.save_store.read_record(saved_id)
	_check(bool(migrated.get("ok", false)) \
		and str((migrated["record"] as SaveRecord).thumbnail_fingerprint).find("|zoom2-16x9") >= 0 \
		and (migrated["record"] as SaveRecord).saved_at_ms == migration_time,
		"migration: new cache key is saved without changing the save timestamp")
	if cards.size() == 1:
		var card = cards[0]
		_check_eq(card.get_name_label().text, "Соня", "ui: card shows the cat name")
		_check_eq(card.get_level_label().text, "Уровень 2", "ui: card shows the level number")
		_check(card.get_date_label().text.begins_with("Сохранено: ") and card.get_date_label().text.find(".") >= 0,
			"ui: card shows the saved date and time")
		_check_eq(card.get_score_label().text, "Очки: 100", "ui: card shows the saved score")
		_check_eq(card.get_lives_label().text, "5", "ui: card shows the saved lives next to a heart")
		_check(card.get_heart_glyph() != null, "ui: card has a heart symbol for lives")
		_check(card.get_thumbnail_rect() != null and card.get_thumbnail_rect().texture != null,
			"ui: card shows the saved preview image")
		_check(not card.disabled, "ui: active save card is loadable")
		card.pressed.emit()
	var loaded_running: bool = await _wait_until(func() -> bool:
		return app2.get_last_status() == "running" and app2.get_active_world() != null \
			and int(app2.get_active_world().level_number) == 2, 12.0)
	_check(loaded_running, "load: click starts the saved level after a fresh launch")
	if app2.get_active_world() != null:
		_check_eq(app2.get_active_world().player.palette_id, "violet", "load: saved cat palette is restored")
	var loaded_view: Dictionary = app2.get_last_view()
	_check_eq(int(loaded_view.get("level", 0)), 2, "load: restored level is 2")
	_check_eq(int(loaded_view.get("score", -1)), 100, "load: restored score is the entry checkpoint")
	_check_eq(int(loaded_view.get("lives", -1)), 5, "load: restored lives are the entry checkpoint")
	_check_eq(int(loaded_view.get("coins", {}).get("collected", -1)), 0, "load: level pickups restart from zero")
	_check(app2.get_solo_run() != null and app2.get_solo_run().loaded, "load: run is marked as loaded")
	_check(fake2.calls.size() == 1, "load: migrated matching preview is reused instead of re-rendered")
	var reloaded: Dictionary = app2.save_store.read_record(saved_id)
	_check(bool(reloaded.get("ok", false)) and (reloaded["record"] as SaveRecord).saved_at_ms == clock.now_ms,
		"load: level-entry timestamp updates the existing record")

	# Terminal write failure stays completed in memory and retries; deleting that
	# card must cancel the retry and never recreate its directory.
	var flaky := FlakyStore.new(dir, Callable(clock, "now"))
	flaky.fail_finish = true
	app2.save_store = flaky
	for i in 5:
		var fall = await _send_command(app2, "player.fell")
		_check(fall["error"].is_empty(), "terminal: fall %d accepted" % (i + 1))
	var result_shown: bool = await _wait_until(func() -> bool: return app2.get_screen_kind() == "result", 8.0)
	_check(result_shown, "terminal: game over shows the result screen")
	_check(app2._pending_terminal_records.has(saved_id), "terminal: failed finish remains pending in memory")
	var disk_after_failure: Dictionary = app2.save_store.read_record(saved_id)
	_check(bool(disk_after_failure.get("ok", false)) and (disk_after_failure["record"] as SaveRecord).state == "in_progress",
		"terminal: failed finish leaves the last valid active checkpoint on disk")
	var result_screen = app2.get_current_screen()
	_check(result_screen != null and result_screen.save_warning != "", "terminal: failed finish is surfaced to the player")
	_check(result_screen != null and result_screen.palette_override == "violet",
		"terminal: result cat keeps the loaded save's palette")
	_check(result_screen != null and result_screen.heading == "Соня устала и ушла спать",
		"terminal: defeat heading substitutes the cat name")
	_check(result_screen != null and result_screen.cat_name == "Соня",
		"terminal: defeat caption receives the cat name")
	if result_screen != null and result_screen.has_method("get_menu_button"):
		result_screen.get_menu_button().pressed.emit()
		await process_frame
		await process_frame
	_check_eq(app2.get_screen_kind(), "menu", "terminal: result returns to the menu")
	app2.open_save_select()
	await process_frame
	await process_frame
	var pending_screen = app2.get_current_screen()
	var pending_cards: Array = pending_screen.get_cards() if pending_screen != null else []
	_check_eq(pending_cards.size(), 1, "terminal: pending completed save is still listed")
	if pending_cards.size() == 1:
		var pending_card = pending_cards[0]
		_check_eq(pending_card.record.state, "defeat", "terminal: pending card is marked defeat")
		_check(pending_card.disabled and not pending_card.loadable, "terminal: completed card is not loadable")
		_check_eq(pending_card.get_status_text(), "Соня устала",
			"defeat wording: card badge uses the cat name")
		_check_eq(pending_card.get_disabled_pill_text(), "Соня устала",
			"defeat wording: disabled overlay uses the cat name")
		_check_eq(pending_card.get_date_label().text.begins_with("Завершено: "), true,
			"ui: completed card shows the finish date")
		_check_eq(pending_card.get_score_label().text, "Очки: 100", "ui: defeat card shows the final score")
		_check_eq(pending_card.get_lives_label().text, "0", "ui: defeat card shows zero lives")
		pending_card.get_delete_button().pressed.emit()
		await process_frame
		_check(pending_screen.is_delete_dialog_open(), "delete: delete opens a confirmation")
		_check(pending_screen.get_delete_text().find("Соня") >= 0 and pending_screen.get_delete_text().find("без возможности") >= 0,
			"delete: confirmation names the record and warns that deletion is permanent")
		pending_screen.get_delete_dialog().find_child("CancelDeleteButton", true, false).pressed.emit()
		await process_frame
		_check(not pending_screen.is_delete_dialog_open() and pending_screen.get_cards().size() == 1,
			"delete: cancel keeps the record")
		pending_screen.get_cards()[0].get_delete_button().pressed.emit()
		await process_frame
		pending_screen.get_delete_dialog().find_child("ConfirmDeleteButton", true, false).pressed.emit()
		await process_frame
		await process_frame
	_check(not app2._pending_terminal_records.has(saved_id), "delete: deleting a pending card cancels finalization")
	_check(not DirAccess.dir_exists_absolute(dir.path_join(saved_id)), "delete: record directory is removed")
	flaky.fail_finish = false
	app2._retry_pending_terminal_records()
	_check(not DirAccess.dir_exists_absolute(dir.path_join(saved_id)), "delete: no later retry recreates the deleted record")
	_check(pending_screen.get_cards().is_empty(), "ui: list becomes empty after the last delete")

	# A normal terminal state and the delete-confirm flow on a completed card.
	if pending_screen != null:
		pending_screen.get_back_button().pressed.emit()
		await process_frame
		await process_frame
	app2.start_new_solo_game("Проверка")
	var third_running: bool = await _wait_until(func() -> bool:
		return app2.get_last_status() == "running" and app2.get_active_world() != null, 10.0)
	_check(third_running, "terminal: a new run can start after deleting a pending record")
	var third_id := str(app2.get_solo_run().record.id)
	for i in 5:
		await _send_command(app2, "player.fell")
	var third_result: bool = await _wait_until(func() -> bool: return app2.get_screen_kind() == "result", 8.0)
	_check(third_result, "terminal: second game over shows the result screen")
	_check(third_result and app2.get_current_screen() != null \
		and app2.get_current_screen().heading == "Проверка устала и ушла спать",
		"defeat wording: heading follows another cat name")
	_check(third_result and app2.get_current_screen() != null \
		and app2.get_current_screen().cat_name == "Проверка",
		"defeat wording: caption follows another cat name")
	var third_disk: Dictionary = app2.save_store.read_record(third_id)
	_check(bool(third_disk.get("ok", false)) and (third_disk["record"] as SaveRecord).state == "defeat",
		"terminal: successful finish is written immediately")
	_check(app2._pending_terminal_records.is_empty(), "terminal: no pending retry after a successful finish")
	if third_result and app2.get_current_screen() != null and app2.get_current_screen().has_method("get_menu_button"):
		app2.get_current_screen().get_menu_button().pressed.emit()
		await process_frame
		await process_frame
	app2.open_save_select()
	await process_frame
	await process_frame
	var completed_screen = app2.get_current_screen()
	var completed_cards: Array = completed_screen.get_cards() if completed_screen != null else []
	_check(completed_cards.size() == 1 and completed_cards[0].disabled, "ui: completed save cannot be opened")
	if completed_cards.size() == 1:
		_check_eq(completed_cards[0].get_status_text(), "Проверка устала",
			"defeat wording: completed card badge follows the cat name")
		completed_cards[0].get_delete_button().pressed.emit()
		await process_frame
		var delete_dialog = completed_screen.get_delete_dialog()
		delete_dialog.find_child("ConfirmDeleteButton", true, false).pressed.emit()
		await process_frame
		await process_frame
	_check(not DirAccess.dir_exists_absolute(dir.path_join(third_id)), "delete: completed record can be deleted")

	# Deleting the record of the currently paused run closes that run too.
	if completed_screen != null:
		completed_screen.get_back_button().pressed.emit()
		await process_frame
		await process_frame
	app2.start_new_solo_game("Пауза")
	var paused_run: bool = await _wait_until(func() -> bool:
		return app2.get_last_status() == "running" and app2.get_active_world() != null, 10.0)
	_check(paused_run, "paused-delete: a new run starts")
	var pause_id := str(app2.get_solo_run().record.id)
	app2.get_active_world().back_requested.emit()
	var paused_ok: bool = await _wait_until(func() -> bool:
		return app2.has_paused_run() and app2.get_screen_kind() == "menu", 8.0)
	_check(paused_ok, "paused-delete: Back pauses the run")
	var paused_menu = app2.get_current_screen()
	_check(paused_menu != null and paused_menu.get_button_texts().has("Продолжить"),
		"paused-delete: Continue is present")
	app2.open_save_select()
	await process_frame
	await process_frame
	var paused_screen = app2.get_current_screen()
	var paused_cards: Array = paused_screen.get_cards() if paused_screen != null else []
	_check_eq(paused_cards.size(), 1, "paused-delete: paused save is listed")
	if paused_cards.size() == 1:
		_check(bool(paused_cards[0].entry.get("in_use", false)), "paused-delete: card is marked as currently paused")
		paused_cards[0].get_delete_button().pressed.emit()
		await process_frame
		_check(paused_screen.get_delete_text().find("приостановленная партия") >= 0,
			"paused-delete: confirmation warns that the paused run closes")
		paused_screen.get_delete_dialog().find_child("ConfirmDeleteButton", true, false).pressed.emit()
		await process_frame
		await process_frame
	_check(not app2.has_paused_run(), "paused-delete: paused world is gone after deletion")
	_check(not DirAccess.dir_exists_absolute(dir.path_join(pause_id)), "paused-delete: file is gone")
	if paused_screen != null:
		paused_screen.get_back_button().pressed.emit()
		await process_frame
		await process_frame
	var final_menu = app2.get_current_screen()
	_check(final_menu != null and not final_menu.get_button_texts().has("Продолжить"),
		"paused-delete: Continue disappears after deleting its save")

	# Victory uses the same terminal-finalization path with the victory marker.
	app2.start_new_solo_game("Победа")
	var victory_running: bool = await _wait_until(func() -> bool:
		return app2.get_last_status() == "running" and app2.get_active_world() != null, 10.0)
	_check(victory_running, "victory: run for terminal check starts")
	var victory_id := str(app2.get_solo_run().record.id)
	app2._handle_terminal({"score": 350}, "victory")
	await process_frame
	await process_frame
	var victory_disk: Dictionary = app2.save_store.read_record(victory_id)
	_check(bool(victory_disk.get("ok", false)) and (victory_disk["record"] as SaveRecord).state == "victory",
		"victory: completed record is marked victory")
	_check(not app2.get_save_entries()[0].get("loadable", true),
		"victory: completed victory record is not loadable")
	_check_eq(app2.get_current_screen().palette_override, "orange",
		"victory: result cat keeps the run palette")

	# Compact layout: six cards (three columns, two rows) are fully visible in
	# the album area without scrolling, and every card carries score/lives.
	app2.open_main_menu()
	await process_frame
	await process_frame
	for i in 5:
		clock.now_ms += 1000
		var extra: SaveRecord = app2.save_store.make_new_record(
			"Игрок %d" % (i + 1), "orange", 1, 150 * (i + 1), 5 - (i % 3), clock.now_ms
		)
		extra.thumbnail_fingerprint = "compact-test-%d" % i
		var extra_written: Dictionary = app2.save_store.write_record(
			extra, _image(Color(0.2 + 0.1 * i, 0.55, 0.35)), true
		)
		_check(bool(extra_written.get("ok", false)), "layout: fixture save %d is written" % (i + 1))
	app2.open_save_select()
	await process_frame
	await process_frame
	await process_frame
	var layout_screen = app2.get_current_screen()
	var layout_cards: Array = layout_screen.get_cards() if layout_screen != null else []
	_check_eq(layout_cards.size(), 6, "layout: six saves are shown together")
	var scroll: ScrollContainer = layout_screen.find_child("SavesScroll", true, false) as ScrollContainer \
		if layout_screen != null else null
	_check(scroll != null, "layout: save grid has a scroll container")
	if scroll != null and layout_cards.size() == 6:
		var area := scroll.get_global_rect()
		var row_tops: Dictionary = {}
		var all_inside := true
		for card in layout_cards:
			var rect: Rect2 = card.get_global_rect()
			if rect.position.y < area.position.y - 0.5 or rect.end.y > area.end.y + 0.5:
				all_inside = false
			row_tops[int(round(rect.position.y))] = true
		_check(all_inside, "layout: all six cards fit in the visible album area")
		_check_eq(row_tops.size(), 2, "layout: six cards form two rows")
		_check_eq(scroll.scroll_vertical, 0, "layout: six cards do not require scrolling")
		for card in layout_cards:
			_check(card.get_score_label() != null and card.get_score_label().text.begins_with("Очки: "),
				"layout: every card shows a score label")
			_check(card.get_lives_label() != null and card.get_lives_label().text.is_valid_int()
				and card.get_heart_glyph() != null, "layout: every card shows a heart and a lives number")
		var recent = layout_cards[0]
		_check_eq(recent.get_score_label().text, "Очки: %d" % (recent.record as SaveRecord).score,
			"layout: score value matches the saved record")
		_check_eq(recent.get_lives_label().text, str((recent.record as SaveRecord).lives),
			"layout: lives value matches the saved record")

	app2.queue_free()
	await process_frame
	await process_frame
