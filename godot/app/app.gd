extends Node
## Composition root for the Godot application shell.
##
## Owns the screen host, the GameWorld lifecycle (active / paused run), the
## SessionClient state machine, preferences and audio. There are no autoloads:
## main.tscn is a single Node with this script.

const InputSetupScript := preload("res://app/input_setup.gd")
const ContentCatalogScript := preload("res://app/content_catalog.gd")
const ProcessSupervisorScript := preload("res://app/process_supervisor.gd")
const SessionClientScript := preload("res://app/session_client.gd")
const InputRouterScript := preload("res://app/input_router.gd")
const AudioServiceScript := preload("res://app/audio_service.gd")
const NetProtocol := preload("res://net/net_protocol.gd")
const PlayerName := preload("res://net/player_name.gd")
const GameWorldScript := preload("res://world/game_world.gd")
const MainMenuScreen := preload("res://screens/main_menu.gd")
const PreferencesScreen := preload("res://screens/preferences.gd")
const GameScreenScript := preload("res://screens/game_screen.gd")
const ResultScreen := preload("res://screens/result_screen.gd")
const ErrorOverlayScreen := preload("res://screens/error_overlay.gd")
const NetworkFlowScript := preload("res://app/network_flow.gd")
const LobbyScreen := preload("res://screens/lobby_screen.gd")
const NetworkJoinScreen := preload("res://screens/network_join.gd")
const NetworkPauseScreen := preload("res://screens/network_pause.gd")
const PlayerNameDialogScript := preload("res://screens/player_name_dialog.gd")
const SaveSelectScreen := preload("res://screens/save_select.gd")
const SaveStoreScript := preload("res://saves/save_store.gd")
const SaveRecordScript := preload("res://saves/save_record.gd")
const SoloRunScript := preload("res://saves/solo_run.gd")
const StartFrameRendererScript := preload("res://saves/start_frame_renderer.gd")
const SettingsStoreScript := preload("res://app/settings_store.gd")
const DataDirStoreScript := preload("res://app/data_dir_store.gd")
const DataDirSetupScreen := preload("res://screens/data_dir_setup.gd")

const UI_LAYER := 20
const SNAPSHOT_INTERVAL := 0.1
const SETTINGS_SAVE_DELAY := 0.4
const DEFAULT_HUD_TRANSPARENCY := 0.1
const MIN_HUD_PANEL_OPACITY := 0.2

# --- public state (tests and screens read these) ----------------------------
var catalog = null            # ContentCatalog
var session_client = null     # SessionClient
var input_router = null       # InputRouter
var audio = null              # AudioService
var preferences: Dictionary = {}
var supervisor = null         # ProcessSupervisor
var network_flow = null       # NetworkFlow (LAN host/guest), created on demand
var save_store = null         # SaveStore
var settings_store = null     # SettingsStore
var data_dir_store = null     # DataDirStore (bootstrap.json)
var frame_renderer = null     # StartFrameRenderer (replaceable in tests)

var active_world: Node:
	get:
		return get_active_world()

# --- internals ---------------------------------------------------------------
var _gameplay: Dictionary = {}
var _manifest: Dictionary = {}
var _ui_layer: CanvasLayer = null
var _screen_host: Control = null
var _current_screen: Control = null
var _current_screen_kind: String = ""
var _error_overlay: Control = null
var _game_screen: Node = null
var _active_world: Node = null
var _paused_world: Node = null
var _new_game_pending: bool = false
var _starting_new_game: bool = false
var _build_in_progress: bool = false
var _level_ready_pending: bool = false
var _pausing_requested: bool = false
var _overlay_active: bool = false
var _last_status: String = ""
var _last_view: Dictionary = {}
var _snapshot_accum: float = 0.0
var _shutdown_done: bool = false
var _last_error_message: String = ""
var _network_game_active: bool = false
var _preferences_origin: String = "menu"
var _network_confirm_dialog: ConfirmationDialog = null
var _network_confirm_action: Callable = Callable()
var _player_name_dialog = null
var _pending_network_mode := ""
var _player_name_edit_callback: Callable = Callable()
var _pending_solo_start := false
var _solo_run = null
var _pending_terminal_records: Dictionary = {}
var _last_save_error := ""
var _quit_in_progress := false
var _content_fingerprint_cache := ""
var _settings_timer: Timer = null
var _settings_dirty := false
var _loading_preferences := false
var _last_settings_error := ""
var _data_dir := ""            # absolute chosen data folder ("" in env-override mode)
var _data_dir_mode := ""       # env | bootstrap | wizard | recovery
var _startup_finished := false
var _startup_resolution: Dictionary = {}
var data_dir_notice := ""      # shown once in Preferences after a folder change
var _pack_check_root := ""     # temp data folder for the `--pack-check` self-check


func _ready() -> void:
	if _pack_check_requested():
		# Packaged self-check mode: use a throwaway data folder before the
		# startup resolution so App boots into the main menu, not the wizard.
		_prepare_pack_check_env()
	InputSetupScript.install()
	catalog = ContentCatalogScript.new()
	_manifest = catalog.load_manifest()
	_gameplay = catalog.load_gameplay()
	_build_ui_layer()
	# Resolve the data folder before any save/settings store or sidecar exists:
	# the first-run wizard must be able to pick the folder first.
	_startup_resolution = DataDirStoreScript.resolve_startup()
	_data_dir_mode = str(_startup_resolution.get("mode", "wizard"))
	data_dir_store = DataDirStoreScript.new()
	match _data_dir_mode:
		"env":
			_init_persistence(
				str(_startup_resolution.get("save_root", "user://saves")),
				str(_startup_resolution.get("settings_path", "user://settings.json")),
				""
			)
			_finish_startup()
		"bootstrap":
			_init_persistence(
				str(_startup_resolution.get("save_root", "")),
				str(_startup_resolution.get("settings_path", "")),
				str(_startup_resolution.get("data_dir", ""))
			)
			_finish_startup()
		_:
			# wizard / recovery: no SaveStore/SettingsStore yet, no sidecar, no
			# preferences written until the user confirms a folder.
			_show_data_dir_setup(
				str(_startup_resolution.get("data_dir", "")),
				_data_dir_mode,
				str(_startup_resolution.get("error", "")),
				_startup_resolution
			)


## Creates the persistence stores for a resolved data location. Called either
## from _ready() (env/bootstrap) or after the first-run wizard / folder change.
func _init_persistence(save_root: String, settings_path: String, data_dir: String) -> void:
	save_store = SaveStoreScript.new(save_root)
	settings_store = SettingsStoreScript.new(settings_path)
	_data_dir = data_dir
	_settings_dirty = false
	_last_settings_error = ""


## Second half of startup: timer, preferences, audio, sidecar, screen apply and
## the main menu. Runs once, after stores are initialized.
func _finish_startup() -> void:
	if _startup_finished:
		return
	_startup_finished = true
	var defaults := _default_preferences()
	_settings_timer = Timer.new()
	_settings_timer.name = "SettingsSaveTimer"
	_settings_timer.one_shot = true
	_settings_timer.wait_time = SETTINGS_SAVE_DELAY
	_settings_timer.timeout.connect(_on_settings_save_timeout)
	add_child(_settings_timer)
	_loading_preferences = true
	preferences = _load_preferences(defaults)
	frame_renderer = StartFrameRendererScript.new()
	frame_renderer.name = "StartFrameRenderer"
	add_child(frame_renderer)
	frame_renderer.configure(catalog)
	input_router = InputRouterScript.new()

	audio = AudioServiceScript.new()
	audio.name = "Audio"
	add_child(audio)
	audio.setup(_gameplay, float(preferences.get("music_volume", 1.0)), float(preferences.get("sound_volume", 1.0)))

	supervisor = ProcessSupervisorScript.new()
	supervisor.name = "ProcessSupervisor"
	add_child(supervisor)
	session_client = SessionClientScript.new()
	session_client.name = "SessionClient"
	add_child(session_client)
	session_client.setup(supervisor)
	session_client.view_received.connect(_on_view_received)
	session_client.transport_failed.connect(_on_transport_failed)
	session_client.command_rejected.connect(_on_command_rejected)

	apply_fullscreen(bool(preferences.get("fullscreen", true)))
	apply_vsync(bool(preferences.get("vsync", true)))
	_loading_preferences = false
	# Closing the window must save first instead of letting SceneTree quit
	# immediately. quit_game() and _exit_tree() are idempotent with this path.
	get_tree().auto_accept_quit = false
	_show_main_menu()
	if _pack_check_requested():
		_start_pack_check()


## True when the game was started with the user argument `--pack-check`
## (after `--`). Works in exported release builds, where `--script` is not
## available, as well as in the portable build.sh runtime.
func _pack_check_requested() -> bool:
	for arg in OS.get_cmdline_user_args():
		if str(arg) == "--pack-check":
			return true
	return false


func _prepare_pack_check_env() -> void:
	_pack_check_root = OS.get_temp_dir().path_join(
		"sonya-pack-check-%d-%d" % [Time.get_ticks_usec(), randi()]
	)
	DirAccess.make_dir_recursive_absolute(_pack_check_root.path_join("saves"))
	OS.set_environment("SONYA_SAVE_DIR", _pack_check_root.path_join("saves"))
	OS.set_environment("SONYA_SETTINGS_PATH", _pack_check_root.path_join("settings.json"))
	OS.set_environment("SONYA_BOOTSTRAP_PATH", _pack_check_root.path_join("bootstrap.json"))


func _start_pack_check() -> void:
	var packed_check = load("res://checks/pack_check.gd")
	if packed_check == null:
		push_error("Sonya pack check: res://checks/pack_check.gd is missing from this build")
		return
	var checker = packed_check.new()
	checker.name = "PackCheck"
	add_child(checker)
	checker.temp_root = _pack_check_root
	checker.start(self)


func _app_version() -> String:
	return str(ProjectSettings.get_setting("application/config/version", "0.0.0"))


func _show_data_dir_setup(default_path: String, mode: String, error_text: String, resolution: Dictionary) -> void:
	var screen = DataDirSetupScreen.new()
	screen.app = self
	screen.configure(mode, default_path, error_text, resolution)
	_replace_ui_screen(screen, "data_dir_setup")


# ---------------------------------------------------------------------------
# Data folder: first-run confirmation, Preferences change, migration
# ---------------------------------------------------------------------------


## Absolute folder that currently holds saves/ and settings.json.
func get_data_dir() -> String:
	if _data_dir != "":
		return _data_dir
	if settings_store != null:
		return DataDirStoreScript.to_absolute(str(settings_store.path)).get_base_dir()
	if save_store != null:
		return DataDirStoreScript.to_absolute(str(save_store.base_dir)).get_base_dir()
	return DataDirStoreScript.default_data_dir()


func get_bootstrap_store():
	return data_dir_store


func get_data_dir_mode() -> String:
	return _data_dir_mode


func is_startup_finished() -> bool:
	return _startup_finished


## Called by the first-run / recovery wizard's "Продолжить". Validates and
## creates the folder + marker, writes bootstrap atomically, initializes the
## stores and finishes startup. On failure the wizard stays on screen.
func submit_data_dir(path_in: String) -> Dictionary:
	if _startup_finished:
		return {"ok": false, "error": "Приложение уже запущено."}
	var ensured: Dictionary = DataDirStoreScript.ensure_data_dir(path_in, _app_version())
	if not bool(ensured.get("ok", false)):
		return {"ok": false, "error": str(ensured.get("error", "Не удалось подготовить папку данных."))}
	var abs_dir := str(ensured.get("abs_path", ""))
	if data_dir_store == null:
		data_dir_store = DataDirStoreScript.new()
	var written: Dictionary = data_dir_store.write_bootstrap(abs_dir)
	if not bool(written.get("ok", false)):
		return {"ok": false, "error": "Не удалось сохранить путь данных: " + str(written.get("error", "ошибка записи"))}
	_data_dir = abs_dir
	_data_dir_mode = "bootstrap"
	_init_persistence(abs_dir.path_join("saves"), abs_dir.path_join("settings.json"), abs_dir)
	_finish_startup()
	return {"ok": true, "error": "", "data_dir": abs_dir}


## Whether the Preferences "Изменить…" button may change the data folder right
## now: never during an active/paused run or a LAN match.
func can_change_data_dir() -> Dictionary:
	if not _startup_finished:
		return {"ok": false, "reason": "not_ready", "message": "Приложение ещё не готово."}
	if _data_dir_mode == "env":
		return {
			"ok": false, "reason": "env",
			"message": "Папка данных задана переменными окружения SONYA_SAVE_DIR/SONYA_SETTINGS_PATH.",
		}
	if _network_game_active or (network_flow != null and is_instance_valid(network_flow)):
		return {"ok": false, "reason": "network", "message": "Выйдите в главное меню: идёт сетевая игра."}
	if _active_world != null or has_paused_run() or _starting_new_game or _build_in_progress:
		return {"ok": false, "reason": "game", "message": "Выйдите в главное меню: партия ещё идёт."}
	return {"ok": true, "reason": "", "message": ""}


## Checks a candidate folder before any copy. Returns
## {"ok", "error", "mode": "move"|"use_existing", "abs_path", ...}.
func prepare_data_dir_change(path_in: String) -> Dictionary:
	var allowed := can_change_data_dir()
	if not bool(allowed.get("ok", false)):
		return {"ok": false, "error": str(allowed.get("message", "")), "reason": str(allowed.get("reason", ""))}
	var checked: Dictionary = DataDirStoreScript.validate_data_dir(path_in)
	if not bool(checked.get("ok", false)):
		return {"ok": false, "error": str(checked.get("error", "")), "reason": "invalid"}
	var target := str(checked.get("abs_path", ""))
	var current := DataDirStoreScript.trim_trailing(get_data_dir())
	if current != "" and DataDirStoreScript._normalized_key(current, OS.get_name()) == DataDirStoreScript._normalized_key(target, OS.get_name()):
		return {"ok": false, "error": "Эта папка уже используется.", "reason": "same", "abs_path": target}
	var source_bytes := DataDirStoreScript.dir_size(current) if DirAccess.dir_exists_absolute(current) else 0
	var info: Dictionary = DataDirStoreScript.inspect_data_dir(target, "", {}, source_bytes)
	if not bool(info.get("ok", false)):
		return {"ok": false, "error": str(info.get("error", "")), "reason": "invalid", "abs_path": target}
	var plat := OS.get_name()
	if DataDirStoreScript._is_same_or_inside(target, current, plat) or DataDirStoreScript._is_same_or_inside(current, target, plat):
		return {"ok": false, "error": "Нельзя перенести данные во вложенную папку или в родительскую папку текущей.", "reason": "nested", "abs_path": target}
	if bool(info.get("writable_checked", false)) and not bool(info.get("writable", false)):
		return {"ok": false, "error": "Нет прав на запись в папку: «%s»." % target, "reason": "not_writable", "abs_path": target}
	if bool(info.get("has_data", false)):
		return {
			"ok": true, "error": "", "mode": "use_existing", "abs_path": target,
			"info": info,
			"warning": "В выбранной папке уже есть сохранения или настройки. Текущие данные останутся на месте; можно использовать данные этой папки.",
		}
	if not bool(info.get("free_ok", true)):
		return {
			"ok": false, "reason": "no_space", "abs_path": target,
			"error": "Недостаточно свободного места в «%s»: нужно %s, доступно %s." % [
				target,
				DataDirStoreScript._format_bytes(int(info.get("required_bytes", 0))),
				DataDirStoreScript._format_bytes(int(info.get("free_bytes", 0))),
			],
		}
	return {"ok": true, "error": "", "mode": "move", "abs_path": target, "info": info}


## Performs the folder change chosen in Preferences. mode "move" copies
## settings.json + saves/ through a staging folder and verifies checksums;
## mode "use_existing" adopts a folder that already has data. bootstrap.json is
## updated last; any failure keeps the old folder and old stores active.
## Returns {"ok", "error", "old_dir", "data_dir", "mode"}.
func apply_data_dir_change(path_in: String, mode: String = "move") -> Dictionary:
	var allowed := can_change_data_dir()
	if not bool(allowed.get("ok", false)):
		return {"ok": false, "error": str(allowed.get("message", ""))}
	var checked: Dictionary = DataDirStoreScript.validate_data_dir(path_in)
	if not bool(checked.get("ok", false)):
		return {"ok": false, "error": str(checked.get("error", ""))}
	var target := str(checked.get("abs_path", ""))
	var current := DataDirStoreScript.trim_trailing(get_data_dir())
	var plat := OS.get_name()
	if current == "" or DataDirStoreScript._normalized_key(current, plat) == DataDirStoreScript._normalized_key(target, plat):
		return {"ok": false, "error": "Эта папка уже используется."}
	if data_dir_store == null:
		data_dir_store = DataDirStoreScript.new()

	if mode == "use_existing":
		var ensured: Dictionary = DataDirStoreScript.ensure_data_dir(target, _app_version())
		if not bool(ensured.get("ok", false)):
			return {"ok": false, "error": str(ensured.get("error", ""))}
		var written_use: Dictionary = data_dir_store.write_bootstrap(target)
		if not bool(written_use.get("ok", false)):
			return {"ok": false, "error": "Не удалось сохранить путь данных: " + str(written_use.get("error", ""))}
		_data_dir = target
		_data_dir_mode = "bootstrap"
		_reinit_persistence_after_change(target)
		data_dir_notice = "Теперь используются данные из «%s». Прежние данные остались в «%s»." % [target, current]
		return {"ok": true, "error": "", "old_dir": current, "data_dir": target, "mode": "use_existing"}

	if mode != "move":
		return {"ok": false, "error": "Неизвестный режим смены папки данных."}
	# Make sure the latest settings are on disk before they are copied.
	if settings_store != null and not flush_preferences():
		return {"ok": false, "error": "Не удалось сохранить настройки перед переносом: " + _last_settings_error}
	var migrated: Dictionary = DataDirStoreScript.migrate_data_dir(current, target, _app_version())
	if not bool(migrated.get("ok", false)):
		return {"ok": false, "error": str(migrated.get("error", ""))}
	var written: Dictionary = data_dir_store.write_bootstrap(target)
	if not bool(written.get("ok", false)):
		# Roll back everything we copied into the previously empty target.
		DataDirStoreScript.rollback_migration(target)
		return {"ok": false, "error": "Не удалось сохранить путь данных: " + str(written.get("error", ""))}
	_data_dir = target
	_data_dir_mode = "bootstrap"
	_reinit_persistence_after_change(target)
	data_dir_notice = "Данные перенесены в «%s». Старая папка «%s» осталась на месте — удалить её можно вручную позже." % [target, current]
	return {
		"ok": true, "error": "", "old_dir": current, "data_dir": target, "mode": "move",
		"copied_files": int(migrated.get("copied_files", 0)),
		"copied_bytes": int(migrated.get("copied_bytes", 0)),
	}


## Rebuilds SaveStore/SettingsStore on the new folder, reloads settings from
## settings.json and applies them (audio, fullscreen, vsync, HUD...).
func _reinit_persistence_after_change(data_dir: String) -> void:
	if _settings_timer != null:
		_settings_timer.stop()
	_init_persistence(data_dir.path_join("saves"), data_dir.path_join("settings.json"), data_dir)
	_loading_preferences = true
	preferences = _load_preferences(_default_preferences())
	apply_fullscreen(bool(preferences.get("fullscreen", true)))
	apply_vsync(bool(preferences.get("vsync", true)))
	set_sound_volume(float(preferences.get("sound_volume", 1.0)))
	set_music_volume(float(preferences.get("music_volume", 1.0)))
	set_hud_transparency(float(preferences.get("hud_transparency", DEFAULT_HUD_TRANSPARENCY)))
	set_timer_enabled(bool(preferences.get("timer_enabled", false)))
	set_cat_palette(str(preferences.get("cat_palette", "orange")))
	_loading_preferences = false
	_settings_dirty = false
	_last_settings_error = ""


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		_quit_after_save()


func _exit_tree() -> void:
	if audio != null and is_instance_valid(audio):
		audio.stop_music()
	if settings_store != null:
		flush_preferences()
	_flush_active_solo_run("exit_tree")
	_shutdown_transport()


func _process(delta: float) -> void:
	if _overlay_active or _active_world == null or _paused_world != null:
		return
	if _build_in_progress or _level_ready_pending or _starting_new_game:
		return
	if _last_status != "running":
		return
	if session_client == null or not session_client.has_session():
		return
	_snapshot_accum += delta
	if _snapshot_accum < SNAPSHOT_INTERVAL:
		return
	if not session_client.is_idle():
		return
	_snapshot_accum = 0.0
	session_client.send_snapshot(_on_snapshot_result)


# ---------------------------------------------------------------------------
# Public API used by screens / tests
# ---------------------------------------------------------------------------


func has_paused_run() -> bool:
	return _paused_world != null and is_instance_valid(_paused_world)


func get_active_world() -> Node:
	if _active_world != null and is_instance_valid(_active_world):
		return _active_world
	return null


func get_paused_world() -> Node:
	if _paused_world != null and is_instance_valid(_paused_world):
		return _paused_world
	return null


func get_current_screen() -> Control:
	if _current_screen != null and is_instance_valid(_current_screen):
		return _current_screen
	return null


func get_screen_kind() -> String:
	return _current_screen_kind


func get_error_overlay() -> Control:
	if _error_overlay != null and is_instance_valid(_error_overlay):
		return _error_overlay
	return null


func get_game_screen() -> Node:
	if _game_screen != null and is_instance_valid(_game_screen):
		return _game_screen
	return null


func get_gameplay() -> Dictionary:
	return _gameplay


func get_last_view() -> Dictionary:
	return _last_view.duplicate(true)


func get_last_status() -> String:
	return _last_status


func get_last_error_message() -> String:
	return _last_error_message


func get_last_save_error() -> String:
	return _last_save_error


func get_solo_run():
	return _solo_run


## Main-menu "Новая игра": the name is mandatory before a solo run starts.
func request_new_solo_game() -> void:
	if _overlay_active or _network_game_active or _starting_new_game \
			or _player_name_dialog != null or _active_world != null:
		return
	_pending_network_mode = ""
	_player_name_edit_callback = Callable()
	_pending_solo_start = true
	_open_player_name_dialog("", {
		"title": "Имя кошки",
		"badge": "Соня спрашивает",
		"prompt": "Как зовут кошку?",
		"privacy": "Имя сохранится только в записи игры на этом устройстве.",
		"confirm": "Начать игру",
	})


## Starts a new solo run after the name has been validated. Tests and the
## name-dialog flow both use this explicit entry point.
func start_new_solo_game(raw_name: String) -> bool:
	_last_save_error = ""
	var name_result: Dictionary = PlayerName.validate(raw_name)
	if not bool(name_result.get("ok", false)):
		_last_save_error = str(name_result.get("message", "Введите имя кошки"))
		return false
	if _starting_new_game or _active_world != null or _network_game_active \
			or _overlay_active or _player_name_dialog != null:
		_last_save_error = "Сейчас нельзя начать новую игру"
		return false
	_retry_pending_terminal_records()
	if network_flow != null and is_instance_valid(network_flow):
		_cleanup_network_flow()
	var run = SoloRunScript.new()
	run.configure_new(str(name_result["name"]), palette_id())
	_solo_run = run
	input_router.reset()
	_starting_new_game = true
	_new_game_pending = true
	_build_in_progress = false
	_level_ready_pending = false
	_pausing_requested = false
	_teardown_worlds()
	_last_status = ""
	_last_view = {}
	_show_game_screen()
	session_client.initialize(_on_initialize_for_new_game)
	return true


func _retry_pending_terminal_records() -> void:
	if save_store == null or _pending_terminal_records.is_empty():
		return
	for record_id in _pending_terminal_records.keys():
		var record: SaveRecord = _pending_terminal_records[record_id]
		var written: Dictionary = save_store.write_record(record, null, false)
		if bool(written.get("ok", false)):
			_pending_terminal_records.erase(record_id)


func _clear_solo_run_context() -> void:
	_solo_run = null
	_last_status = ""
	_last_view = {}


func _flush_active_solo_run(_reason: String = "exit") -> void:
	_retry_pending_terminal_records()
	if save_store == null or _solo_run == null or not _solo_run.has_record():
		return
	var record: SaveRecord = _solo_run.record
	if record.is_finished():
		return
	var next := record.duplicated()
	next.saved_at_ms = maxi(next.saved_at_ms, save_store.now_ms())
	var written: Dictionary = save_store.write_record(next, null, false)
	if bool(written.get("ok", false)):
		_solo_run.record = written["record"]
	else:
		push_warning("Sonya saves: cannot flush solo run: " + str(written.get("error", "")))


func _quit_after_save() -> void:
	if _quit_in_progress:
		return
	_quit_in_progress = true
	flush_preferences()
	_flush_active_solo_run("quit")
	_solo_run = null
	if audio != null and is_instance_valid(audio):
		audio.stop_music()
	if network_flow != null and is_instance_valid(network_flow):
		network_flow.shutdown()
	_teardown_worlds()
	_shutdown_transport()
	get_tree().quit()


func continue_game() -> void:
	var world = _paused_world
	if world == null or not is_instance_valid(world):
		return
	if _active_world != null or _starting_new_game:
		return
	input_router.reset()
	_paused_world = null
	_clear_ui_screen()
	_ensure_game_screen()
	_snapshot_accum = 0.0
	_active_world = world
	if world.has_method("set_active"):
		world.set_active(false)
	_game_screen.attach_world(world)
	audio.play_music()
	_last_status = "paused"
	session_client.send_command("resume", {}, func(result: Dictionary, error: Dictionary) -> void:
		if not error.is_empty():
			if str(error.get("code", "")) == "transport":
				return
			_show_error_overlay("Не удалось продолжить игру: " + str(error.get("message", "")))
			return
		if _active_world == world and is_instance_valid(world) and world.has_method("set_active"):
			world.set_active(true)
	)


func open_preferences() -> void:
	if _active_world != null or _network_game_active:
		return
	_show_preferences_screen()


## Opens Settings from the network pause/leave window without ending the LAN
## match. Only phases with a stable overlay are accepted: the host may open
## them from the shared pause, the guest also from the local leave dialog
## while the match keeps running.
func open_network_preferences() -> bool:
	if not _network_game_active or network_flow == null or not is_instance_valid(network_flow):
		return false
	if _current_screen_kind != "network_pause":
		return false
	var phase: String = network_flow.get_phase()
	var is_host: bool = str(network_flow.get_mode()) == "host"
	if is_host:
		if phase != "PAUSED":
			return false
	elif not (phase in ["PAUSED", "RUNNING"]):
		return false
	_preferences_origin = "network"
	_show_preferences_screen(true, phase == "RUNNING")
	_sync_network_input_gate()
	return true


## Single back/cancel route for PreferencesScreen: menu origin keeps the old
## behaviour, network origin returns to the network overlay by current phase.
func close_preferences() -> void:
	if _current_screen_kind != "preferences":
		return
	if _preferences_origin == "network":
		_return_from_network_preferences()
	else:
		open_main_menu()


func open_main_menu() -> void:
	if _active_world != null:
		return
	if network_flow != null and is_instance_valid(network_flow):
		_cleanup_network_flow()
	input_router.reset()
	_show_main_menu()


func open_save_select() -> void:
	if _active_world != null or _overlay_active or _network_game_active \
			or _starting_new_game or _player_name_dialog != null:
		return
	if network_flow != null and is_instance_valid(network_flow):
		_cleanup_network_flow()
	_retry_pending_terminal_records()
	input_router.reset()
	_show_save_select_screen()
	var screen = _current_screen
	if screen != null and is_instance_valid(screen) and screen.has_method("set_busy"):
		screen.set_busy(true)
		_refresh_old_thumbnails(screen)


func load_solo_save(save_id: String) -> bool:
	_last_save_error = ""
	if _starting_new_game or _active_world != null or _network_game_active \
			or _overlay_active or _player_name_dialog != null:
		_last_save_error = "Сейчас нельзя загрузить сохранение"
		return false
	_retry_pending_terminal_records()
	if _pending_terminal_records.has(save_id):
		_last_save_error = "Эта партия уже завершена"
		return false
	var loaded: Dictionary = save_store.read_record(save_id)
	if not bool(loaded.get("ok", false)):
		_last_save_error = "Не удалось прочитать сохранение: " + str(loaded.get("error", ""))
		return false
	var record: SaveRecord = loaded["record"]
	var described := _describe_save(record)
	if not bool(described.get("loadable", false)):
		if record.is_finished():
			_last_save_error = "Эта партия уже завершена"
		else:
			_last_save_error = str(described.get("reason", "Сохранение недоступно"))
		return false
	if network_flow != null and is_instance_valid(network_flow):
		_cleanup_network_flow()
	var run = SoloRunScript.new()
	run.configure_loaded(record)
	_solo_run = run
	input_router.reset()
	_starting_new_game = true
	_new_game_pending = true
	_build_in_progress = false
	_level_ready_pending = false
	_pausing_requested = false
	_teardown_worlds()
	_last_status = ""
	_last_view = {}
	_show_game_screen()
	# Loading right after a fresh launch must initialize the sidecar first.
	session_client.initialize(_on_initialize_for_new_game)
	return true


func delete_save(save_id: String) -> Dictionary:
	if _active_world != null or _starting_new_game:
		return {"ok": false, "error": "Нельзя удалить активную партию"}
	var deleted: Dictionary = save_store.delete_record(save_id)
	if not bool(deleted.get("ok", false)):
		return deleted
	_pending_terminal_records.erase(save_id)
	if _solo_run != null and _solo_run.has_record() and _solo_run.record.id == save_id:
		if _paused_world != null:
			_free_world(_paused_world)
			_paused_world = null
		_dispose_game_screen()
		_last_status = ""
		_last_view = {}
		_solo_run = null
	return {"ok": true, "error": ""}


func get_save_entries() -> Array:
	if save_store == null:
		return []
	var by_id: Dictionary = {}
	for record in save_store.list_records():
		by_id[record.id] = record
	for record_id in _pending_terminal_records.keys():
		if by_id.has(record_id):
			by_id[record_id] = _pending_terminal_records[record_id]
	var out: Array = []
	for record in by_id.values():
		var entry := _describe_save(record)
		entry["in_use"] = _is_paused_run_record(record.id)
		entry["pending_finalization"] = _pending_terminal_records.has(record.id)
		out.append(entry)
	out.sort_custom(func(a, b) -> bool:
		var ra: SaveRecord = a["record"]
		var rb: SaveRecord = b["record"]
		if ra.saved_at_ms == rb.saved_at_ms:
			if ra.created_at_ms == rb.created_at_ms:
				return ra.id > rb.id
			return ra.created_at_ms > rb.created_at_ms
		return ra.saved_at_ms > rb.saved_at_ms)
	return out


func _is_paused_run_record(save_id: String) -> bool:
	return _paused_world != null and is_instance_valid(_paused_world) \
		and _solo_run != null and _solo_run.has_record() and _solo_run.record.id == save_id


func _describe_save(record: SaveRecord) -> Dictionary:
	var out := {
		"record": record,
		"loadable": false,
		"reason": "",
		"thumbnail_path": save_store.thumbnail_path(record) if save_store != null else "",
	}
	if record.is_finished():
		return out
	if not _level_exists(record.level):
		out["reason"] = "Уровень недоступен"
		return out
	if not _is_valid_palette(record.palette_id):
		out["reason"] = "Окраска недоступна"
		return out
	var rules = _gameplay.get("rules", {})
	var max_lives := int(rules.get("max_lives", 7)) if typeof(rules) == TYPE_DICTIONARY else 7
	if record.lives > max_lives:
		out["reason"] = "Запас жизней несовместим"
		return out
	out["loadable"] = true
	return out


func _level_exists(level_number: int) -> bool:
	if _manifest.is_empty():
		return false
	for entry in _manifest.get("levels", []):
		if typeof(entry) == TYPE_DICTIONARY and int(entry.get("number", -1)) == level_number:
			return true
	return false


func _resolve_settings_path(save_root: String) -> String:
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


func _load_preferences(defaults: Dictionary) -> Dictionary:
	var loaded: Dictionary = settings_store.load_raw(defaults)
	for warning in loaded.get("warnings", []):
		push_warning("Sonya settings: " + str(warning))
	var error := str(loaded.get("error", ""))
	if error != "":
		push_warning("Sonya settings: " + error)
	var out: Dictionary = defaults.duplicate(true)
	var data: Dictionary = loaded.get("data", {})
	for key in SettingsStoreScript.PERSISTED_KEYS:
		if data.has(key):
			out[key] = data[key]
	if not _is_valid_palette(str(out.get("cat_palette", "orange"))):
		out["cat_palette"] = str(defaults.get("cat_palette", "orange"))
	var raw_name := str(out.get("player_name", ""))
	if raw_name == "":
		out["player_name"] = ""
	else:
		var checked: Dictionary = PlayerName.validate(raw_name)
		if bool(checked.get("ok", false)):
			out["player_name"] = str(checked.get("name", ""))
		else:
			out["player_name"] = str(defaults.get("player_name", ""))
	return out


func get_settings_path() -> String:
	return settings_store.path if settings_store != null else ""


func get_settings_save_error() -> String:
	return _last_settings_error


func _on_settings_save_timeout() -> void:
	if not _settings_dirty:
		return
	flush_preferences()


func _mark_preferences_dirty() -> void:
	if _loading_preferences:
		return
	_settings_dirty = true
	if _settings_timer != null:
		_settings_timer.start()


## Synchronously writes the current settings. Called by debounce, reset, and
## all normal application-exit paths before the sidecar/transport stops.
func flush_preferences() -> bool:
	if _settings_timer != null:
		_settings_timer.stop()
	if settings_store == null:
		_settings_dirty = true
		_last_settings_error = "settings store is not available"
		return false
	var result: Dictionary = settings_store.save(preferences)
	if bool(result.get("ok", false)):
		_settings_dirty = false
		_last_settings_error = ""
		return true
	_settings_dirty = true
	_last_settings_error = str(result.get("error", "unknown error"))
	push_warning("Sonya settings: cannot save settings: " + _last_settings_error)
	return false


func set_network_port(port: int) -> bool:
	if port < 1 or port > 65535:
		return false
	if int(preferences.get("network_port", 45454)) == port:
		return true
	preferences["network_port"] = port
	_mark_preferences_dirty()
	return true


func set_player_name(name: String) -> bool:
	var result: Dictionary = PlayerName.validate(name)
	if not bool(result.get("ok", false)):
		return false
	var normalized := str(result.get("name", ""))
	if str(preferences.get("player_name", "")) == normalized:
		return true
	preferences["player_name"] = normalized
	_mark_preferences_dirty()
	return true


## Resets all persisted settings, applies them through the normal setters and
## writes the file immediately. Locked down inside an active LAN match so it
## can never change connection/palette/timer of the running session.
func reset_preferences() -> bool:
	if _network_game_active:
		return false
	var defaults := _default_preferences()
	preferences = defaults.duplicate(true)
	_loading_preferences = true
	apply_fullscreen(bool(preferences.get("fullscreen", true)))
	apply_vsync(bool(preferences.get("vsync", true)))
	set_sound_volume(float(preferences.get("sound_volume", 1.0)))
	set_music_volume(float(preferences.get("music_volume", 1.0)))
	set_hud_transparency(float(preferences.get("hud_transparency", DEFAULT_HUD_TRANSPARENCY)))
	set_timer_enabled(bool(preferences.get("timer_enabled", false)))
	set_cat_palette(str(preferences.get("cat_palette", "orange")))
	_loading_preferences = false
	_settings_dirty = true
	flush_preferences()
	return true


func quit_game() -> void:
	_quit_after_save()


func set_timer_enabled(enabled: bool) -> void:
	if _network_game_active:
		return
	var changed := bool(preferences.get("timer_enabled", false)) != enabled
	preferences["timer_enabled"] = enabled
	if changed:
		_mark_preferences_dirty()
	if session_client == null or not session_client.has_session():
		return
	if not (_last_status in ["waiting_level", "running", "paused"]):
		return
	session_client.send_command("set_timer_enabled", {"enabled": enabled}, func(result: Dictionary, error: Dictionary) -> void:
		if not error.is_empty():
			if str(error.get("code", "")) == "transport":
				return
			_show_error_overlay("Не удалось изменить настройку таймера: " + str(error.get("message", "")))
			return
		_apply_result_events(_active_world, result)
	)


func set_sound_volume(v: float) -> void:
	var value := clampf(v, 0.0, 1.0)
	var changed := absf(float(preferences.get("sound_volume", 1.0)) - value) > 0.000001
	preferences["sound_volume"] = value
	if audio != null:
		audio.set_sound_volume(value)
	if changed:
		_mark_preferences_dirty()


func set_music_volume(v: float) -> void:
	var value := clampf(v, 0.0, 1.0)
	var changed := absf(float(preferences.get("music_volume", 1.0)) - value) > 0.000001
	preferences["music_volume"] = value
	if audio != null:
		audio.set_music_volume(value)
	if changed:
		_mark_preferences_dirty()


## HUD panel transparency is a real preference (0 = opaque, 1 = max
## transparency). The panel alpha spans 1.0..0.2; the default 0.1 maps to
## 0.92, close to the original HUD plates.
func hud_transparency() -> float:
	return clampf(float(preferences.get("hud_transparency", DEFAULT_HUD_TRANSPARENCY)), 0.0, 1.0)


func hud_panel_opacity() -> float:
	return 1.0 - (1.0 - MIN_HUD_PANEL_OPACITY) * hud_transparency()


func set_hud_transparency(v: float) -> void:
	var value := clampf(v, 0.0, 1.0)
	var changed := absf(float(preferences.get("hud_transparency", DEFAULT_HUD_TRANSPARENCY)) - value) > 0.000001
	preferences["hud_transparency"] = value
	_apply_hud_opacity()
	if changed:
		_mark_preferences_dirty()


func _apply_hud_opacity() -> void:
	var opacity := hud_panel_opacity()
	for world in [_active_world, _paused_world]:
		if world != null and is_instance_valid(world) and world.has_method("set_hud_opacity"):
			world.set_hud_opacity(opacity)
	if network_flow != null and is_instance_valid(network_flow) and network_flow.has_method("set_hud_opacity"):
		network_flow.set_hud_opacity(opacity)


## Selected cat palette (validated against the content palette list). Unknown
## ids fall back to orange; the choice applies to new solo and network games,
## never to an already running one.
func palette_id() -> String:
	var wanted := str(preferences.get("cat_palette", "orange"))
	return wanted if _is_valid_palette(wanted) else "orange"


func set_cat_palette(id: String) -> void:
	var wanted := id
	if not _is_valid_palette(wanted):
		wanted = "orange"
	var changed := str(preferences.get("cat_palette", "")) != wanted
	preferences["cat_palette"] = wanted
	if changed:
		_mark_preferences_dirty()


func _is_valid_palette(id: String) -> bool:
	var pl = _gameplay.get("player", {})
	if typeof(pl) != TYPE_DICTIONARY:
		return id == "orange"
	var palettes = pl.get("palettes", [])
	if typeof(palettes) != TYPE_ARRAY or palettes.is_empty():
		return id == "orange"
	for entry in palettes:
		if typeof(entry) == TYPE_DICTIONARY and str(entry.get("id", "")) == id:
			return true
	return false


func apply_fullscreen(enabled: bool) -> void:
	var changed := bool(preferences.get("fullscreen", true)) != enabled
	preferences["fullscreen"] = enabled
	if changed:
		_mark_preferences_dirty()
	if DisplayServer.get_name() == "headless":
		return
	if enabled:
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_FULLSCREEN)
	else:
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
		DisplayServer.window_set_size(Vector2i(1440, 960))


func apply_vsync(enabled: bool) -> void:
	var changed := bool(preferences.get("vsync", true)) != enabled
	preferences["vsync"] = enabled
	if changed:
		_mark_preferences_dirty()
	if DisplayServer.get_name() == "headless":
		return
	if enabled:
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED)
	else:
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)


# ---------------------------------------------------------------------------
# Session state machine
# ---------------------------------------------------------------------------


func _on_initialize_for_new_game(_result: Dictionary, error: Dictionary) -> void:
	if not _starting_new_game:
		return
	if not error.is_empty():
		_show_error_overlay("Не удалось запустить игровой сервер: " + str(error.get("message", "")))
		return
	_create_new_session()


func _create_new_session() -> void:
	var checkpoint: Dictionary = {}
	if _solo_run != null and _solo_run.loaded and _solo_run.has_record() \
			and not _solo_run.record.is_finished():
		checkpoint = _solo_run.get_checkpoint()
	session_client.create_session(
		bool(preferences.get("timer_enabled", false)), _on_new_session_created, checkpoint
	)


func _on_new_session_created(_result: Dictionary, error: Dictionary) -> void:
	if not error.is_empty():
		_show_error_overlay("Не удалось создать игровую сессию: " + str(error.get("message", "")))


func _on_view_received(view: Dictionary) -> void:
	if _overlay_active:
		return
	var sid := str(view.get("session_id", ""))
	var current := str(session_client.current_session_id())
	if sid != "" and current != "" and sid != current:
		return  # stale response from a previous session
	var status := str(view.get("status", ""))
	if status == "":
		return
	_last_view = view.duplicate(true)
	_last_status = status
	var level := int(view.get("level", 0))
	match status:
		"waiting_level":
			_handle_waiting_level(view, level)
		"game_over", "victory":
			_handle_terminal(view, status)
		"paused":
			_apply_view_to_worlds(view, level)
		"running":
			_apply_view_to_worlds(view, level)
			if _pausing_requested and _active_world != null and is_instance_valid(_active_world):
				# A snapshot that raced with the pause command must not re-enable
				# movement while we are on the way back to the menu.
				if _active_world.has_method("set_active"):
					_active_world.set_active(false)
		_:
			pass


func _apply_view_to_worlds(view: Dictionary, level: int) -> void:
	if _active_world != null and is_instance_valid(_active_world):
		if int(_active_world.get("level_number")) == level:
			_active_world.apply_view(view)
			return
	if _paused_world != null and is_instance_valid(_paused_world):
		if int(_paused_world.get("level_number")) == level:
			_paused_world.apply_view(view)


func _handle_waiting_level(view: Dictionary, level: int) -> void:
	# Ignore stray views when no run is being built or resumed (e.g. after the
	# user already returned to the menu from an error overlay).
	if not _starting_new_game and not _new_game_pending and _active_world == null and _paused_world == null and _game_screen == null:
		return
	if _build_in_progress:
		return
	if _active_world != null and is_instance_valid(_active_world) and int(_active_world.get("level_number")) == level:
		_active_world.apply_view(view)
		if not _level_ready_pending:
			call_deferred("_send_level_ready", level, _active_world)
		return
	if _paused_world != null:
		# A brand-new session replaced the paused run; it is no longer resumable.
		_free_world(_paused_world)
		_paused_world = null
	if _active_world != null:
		_free_world(_active_world)
		_active_world = null
	_build_world(level, view)


func _build_world(level: int, view: Dictionary) -> void:
	_build_in_progress = true
	_level_ready_pending = false
	_ensure_game_screen()
	var world = GameWorldScript.new()
	world.name = "GameWorld"
	if world.has_signal("build_failed"):
		world.build_failed.connect(_on_world_build_failed.bind(world))
	_active_world = world
	# configure() may be called before the node enters the tree; the world builds
	# in _ready(), after the parameters are stored.
	world.configure(
		catalog, level, session_client, input_router, audio, view,
		_run_palette_id(), hud_panel_opacity()
	)
	if _active_world != world or not is_instance_valid(world):
		_build_in_progress = false
		return
	if _game_screen == null or not is_instance_valid(_game_screen):
		_build_in_progress = false
		_show_error_overlay("Не удалось создать игровой экран")
		return
	_game_screen.attach_world(world)
	if _active_world != world or not is_instance_valid(world):
		# The world failed while entering the tree; the overlay is already up.
		_build_in_progress = false
		return
	world.apply_view(view)
	# The world stays in waiting_level. A small async barrier lets deferred
	# build_failed signals arrive, commits the level-entry save, and only then
	# sends level.ready.
	_finish_world_build(level, view, world)


func _run_palette_id() -> String:
	if _solo_run != null:
		return _solo_run.get_palette_id()
	return palette_id()


func _finish_world_build(level: int, view: Dictionary, world) -> void:
	await get_tree().process_frame
	if _active_world != world or not is_instance_valid(world) or _overlay_active:
		return
	if world.has_method("is_level_ready") and not bool(world.is_level_ready()):
		return
	if not await _save_level_entry(level, view, world):
		return
	if _active_world != world or not is_instance_valid(world) or _overlay_active:
		return
	_build_in_progress = false
	_new_game_pending = false
	_starting_new_game = false
	if _active_world == world and not _overlay_active:
		# One more idle step preserves the existing build_failed ordering.
		call_deferred("_send_level_ready", level, world)


func _save_level_entry(level: int, view: Dictionary, world) -> bool:
	if _solo_run == null:
		return true
	var run = _solo_run
	var checkpoint_level := int(view.get("level", level))
	var checkpoint_score := int(view.get("score", 0))
	var checkpoint_lives := int(view.get("lives", 1))
	var now: int = save_store.now_ms()
	var fingerprint := _thumbnail_cache_key()
	var next_record: SaveRecord = run.build_checkpoint(
		save_store, checkpoint_level, checkpoint_score, checkpoint_lives, now
	)
	var old_record: SaveRecord = run.record
	var needs_new_thumbnail := old_record == null
	if not needs_new_thumbnail:
		var old_thumbnail_ok: bool = save_store.thumbnail_path(old_record) != ""
		needs_new_thumbnail = not (
			old_record.thumbnail_matches(checkpoint_level, run.get_palette_id(), fingerprint)
			and old_thumbnail_ok
		)
	var image: Image = null
	if needs_new_thumbnail:
		var rendered: Dictionary = {"ok": false, "image": null, "error": "renderer is missing"}
		if frame_renderer != null and frame_renderer.has_method("render_start"):
			rendered = await frame_renderer.render_start(checkpoint_level, run.get_palette_id())
		if _solo_run != run or _active_world != world or not is_instance_valid(world) \
				or _overlay_active or _network_game_active:
			return false
		if bool(rendered.get("ok", false)) and rendered.get("image") is Image:
			image = rendered["image"]
			next_record.thumbnail_fingerprint = fingerprint
		else:
			next_record.thumbnail_fingerprint = ""
			var render_error := str(rendered.get("error", ""))
			if render_error != "start preview is unavailable in headless mode":
				push_warning("Sonya saves: start preview failed: " + render_error)
	var written: Dictionary = save_store.write_record(next_record, image, needs_new_thumbnail)
	if not bool(written.get("ok", false)):
		_last_save_error = "Не удалось сохранить прогресс: " + str(written.get("error", ""))
		_show_error_overlay(_last_save_error)
		return false
	run.record = written["record"]
	return true


func _content_fingerprint_value() -> String:
	if session_client != null and session_client.has_method("content_fingerprint"):
		var live := str(session_client.content_fingerprint())
		if live != "":
			_content_fingerprint_cache = live
			return live
	if _content_fingerprint_cache != "":
		return _content_fingerprint_cache
	var path := "res://content/build_info.json"
	if FileAccess.file_exists(path):
		var file := FileAccess.open(path, FileAccess.READ)
		if file != null:
			var parsed = JSON.parse_string(file.get_as_text())
			file.close()
			if typeof(parsed) == TYPE_DICTIONARY:
				var fp := str(parsed.get("content_fingerprint", ""))
				if fp != "":
					_content_fingerprint_cache = fp
					return fp
	return ""


func _thumbnail_cache_key() -> String:
	return "%s|%s" % [_content_fingerprint_value(), StartFrameRendererScript.THUMBNAIL_REVISION]


func _send_level_ready(level: int, world) -> void:
	if _overlay_active or _level_ready_pending:
		return
	if _active_world != world or not is_instance_valid(world):
		return
	_level_ready_pending = true
	session_client.send_command("level.ready", {}, func(result: Dictionary, error: Dictionary) -> void:
		if not error.is_empty():
			_level_ready_pending = false
			if str(error.get("code", "")) == "transport":
				return
			_show_error_overlay("Не удалось запустить уровень: " + str(error.get("message", "")))
			return
		_level_ready_pending = false
		_apply_result_events(world, result)
	)


func _apply_result_events(world, result: Dictionary) -> void:
	if world == null or not is_instance_valid(world) or _active_world != world:
		return
	if not world.has_method("apply_events"):
		return
	var events = result.get("events", [])
	if typeof(events) == TYPE_ARRAY and not events.is_empty():
		world.apply_events(events)


func _handle_terminal(view: Dictionary, status: String) -> void:
	var result_palette: String = _solo_run.get_palette_id() if _solo_run != null else ""
	var result_cat_name: String = _solo_run.get_cat_name() if _solo_run != null else "Соня"
	var save_warning := _finalize_solo_run_terminal(status, view)
	_teardown_worlds()
	_starting_new_game = false
	_new_game_pending = false
	_build_in_progress = false
	_level_ready_pending = false
	_pausing_requested = false
	_snapshot_accum = 0.0
	var heading := ""
	var reason := ""
	if status == "game_over":
		heading = "%s устала и ушла спать" % result_cat_name
		if str(view.get("reason", "")) == "time_up":
			reason = "Закончилось время"
		else:
			reason = "Закончились жизни"
	else:
		heading = "Ура! Соня прошла все приключения!"
		reason = ""
	_show_result_screen(
		heading, reason, int(view.get("score", 0)), save_warning, result_palette, result_cat_name
	)


func _finalize_solo_run_terminal(status: String, view: Dictionary = {}) -> String:
	if _solo_run == null or not _solo_run.has_record():
		_solo_run = null
		return ""
	var run = _solo_run
	var terminal_state := SaveRecordScript.STATE_VICTORY if status == "victory" \
		else SaveRecordScript.STATE_DEFEAT
	var final_score := int(view.get("score", run.record.score))
	var final_lives := int(view.get("lives", run.record.lives))
	var terminal: SaveRecord = run.build_terminal(
		terminal_state, save_store.now_ms(), final_score, final_lives
	)
	var written: Dictionary = save_store.write_record(terminal, null, false)
	_solo_run = null
	if bool(written.get("ok", false)):
		return ""
	_pending_terminal_records[terminal.id] = terminal
	return "Не удалось сохранить завершение партии. Попробуем ещё раз при выходе в меню."


func _on_game_screen_back_requested() -> void:
	if _active_world == null or not is_instance_valid(_active_world):
		return
	if _paused_world != null or _pausing_requested:
		return
	if _last_status != "running":
		return
	var world = _active_world
	_pausing_requested = true
	if world.has_method("set_active"):
		world.set_active(false)
	session_client.send_command("pause", {}, func(result: Dictionary, error: Dictionary) -> void:
		_pausing_requested = false
		if not error.is_empty():
			if str(error.get("code", "")) == "transport":
				return
			_show_error_overlay("Не удалось поставить игру на паузу: " + str(error.get("message", "")))
			return
		var v = result.get("view", {})
		if typeof(v) != TYPE_DICTIONARY or str(v.get("status", "")) != "paused":
			return
		_pause_active_world(world)
	)


func _pause_active_world(world) -> void:
	if _active_world != world:
		return
	if world != null and is_instance_valid(world) and world.has_method("set_active"):
		world.set_active(false)
	var detached = null
	if _game_screen != null and is_instance_valid(_game_screen) and _game_screen.get_world() == world:
		detached = _game_screen.detach_world()
	else:
		detached = world
		if world.get_parent() != null:
			world.get_parent().remove_child(world)
	_active_world = null
	_paused_world = world
	_dispose_game_screen()
	_show_main_menu()


func _on_snapshot_result(_result: Dictionary, error: Dictionary) -> void:
	if error.is_empty():
		return
	var code := str(error.get("code", ""))
	if code == "transport" or code == "busy" or code == "not_ready":
		return
	_show_error_overlay("Ошибка связи с игровым сервером: " + str(error.get("message", "")))


func _on_transport_failed(message: String) -> void:
	_show_error_overlay(message)


func _on_command_rejected(command_type: String, error: Dictionary) -> void:
	print_verbose("SessionClient: command %s rejected: %s (%s)" % [command_type, str(error.get("message", "")), str(error.get("code", ""))])


func _on_world_build_failed(message: String, world) -> void:
	if world != _active_world and world != _paused_world:
		return
	_show_error_overlay("Не удалось загрузить уровень: " + message)


# ---------------------------------------------------------------------------
# Screen management
# ---------------------------------------------------------------------------


func _build_ui_layer() -> void:
	_ui_layer = CanvasLayer.new()
	_ui_layer.name = "UILayer"
	_ui_layer.layer = UI_LAYER
	add_child(_ui_layer)
	_screen_host = Control.new()
	_screen_host.name = "ScreenHost"
	_screen_host.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ui_layer.add_child(_screen_host)
	_screen_host.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


func _sync_network_input_gate() -> void:
	if input_router == null or not input_router.has_method("set_blocked"):
		return
	var blocked: bool = _network_game_active and (
		_current_screen_kind == "network_pause"
		or (_current_screen_kind == "preferences" and _preferences_origin == "network")
	)
	if input_router.is_blocked() != blocked:
		input_router.set_blocked(blocked)


func _replace_ui_screen(screen: Control, kind: String) -> void:
	_close_player_name_dialog(false)
	if _current_screen != null and is_instance_valid(_current_screen):
		if _current_screen.get_parent() == _screen_host:
			_screen_host.remove_child(_current_screen)
		_current_screen.queue_free()
	_current_screen = screen
	_current_screen_kind = kind
	if kind != "preferences":
		_preferences_origin = "menu"
	_overlay_active = kind == "error"
	_error_overlay = screen if kind == "error" else null
	_screen_host.add_child(screen)
	screen.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_sync_network_input_gate()


func _clear_ui_screen() -> void:
	_close_player_name_dialog(false)
	if _current_screen != null and is_instance_valid(_current_screen):
		if _current_screen.get_parent() == _screen_host:
			_screen_host.remove_child(_current_screen)
		_current_screen.queue_free()
	_current_screen = null
	_current_screen_kind = ""
	_error_overlay = null
	_overlay_active = false
	_preferences_origin = "menu"
	_sync_network_input_gate()


func _show_main_menu(focus_text: String = "") -> void:
	_retry_pending_terminal_records()
	audio.stop_music()
	input_router.reset()
	_snapshot_accum = 0.0
	var menu = MainMenuScreen.new()
	menu.app = self
	_replace_ui_screen(menu, "menu")
	if focus_text != "" and menu.has_method("focus_button"):
		menu.focus_button(focus_text)


func _show_preferences_screen(network_context: bool = false, match_running: bool = false) -> void:
	if not network_context:
		audio.stop_music()
	input_router.reset()
	var screen = PreferencesScreen.new()
	screen.app = self
	screen.configure_context(network_context, match_running)
	_preferences_origin = "network" if network_context else "menu"
	_replace_ui_screen(screen, "preferences")


## Returns from network Settings by the *current* flow phase, never by a
## remembered overlay snapshot. This never sends pause/resume/leave commands.
func _return_from_network_preferences() -> void:
	if network_flow == null or not is_instance_valid(network_flow) or not _network_game_active:
		_show_main_menu()
		return
	var phase: String = network_flow.get_phase()
	var is_host: bool = str(network_flow.get_mode()) == "host"
	match phase:
		"PAUSED":
			_show_network_pause(true)
		"RUNNING":
			if is_host:
				_clear_ui_screen()
			else:
				_show_network_pause(false)
		"STARTING", "LOADING_NEXT":
			_clear_ui_screen()
		"LOBBY":
			_show_lobby_screen()
		"FINISHING", "CLOSED":
			_show_main_menu()
		_:
			_clear_ui_screen()


func _show_save_select_screen() -> void:
	audio.stop_music()
	input_router.reset()
	var screen = SaveSelectScreen.new()
	screen.app = self
	screen.back_requested.connect(_on_save_select_back_requested)
	_replace_ui_screen(screen, "saves")


## Older saves may have thumbnails from before the 2x/16:9 preview revision.
## Regenerate those in place before enabling the cards, preserving progress and
## timestamps. A failed render keeps the previous image for a later retry.
func _refresh_old_thumbnails(screen) -> void:
	if save_store == null:
		return
	var key := _thumbnail_cache_key()
	var stale: Array = []
	for record in save_store.list_records():
		if _pending_terminal_records.has(record.id):
			continue
		if save_store.thumbnail_path(record) != "" \
				and record.thumbnail_matches(record.level, record.palette_id, key):
			continue
		if not _level_exists(record.level) or not _is_valid_palette(record.palette_id):
			continue
		stale.append(record)
	for record in stale:
		if not is_instance_valid(screen) or _current_screen != screen:
			return
		if frame_renderer == null or not frame_renderer.has_method("render_start"):
			break
		var rendered: Dictionary = await frame_renderer.render_start(record.level, record.palette_id)
		if not is_instance_valid(screen) or _current_screen != screen:
			return
		if not bool(rendered.get("ok", false)) or not (rendered.get("image") is Image):
			continue
		if _pending_terminal_records.has(record.id):
			continue
		var latest: Dictionary = save_store.read_record(record.id)
		if not bool(latest.get("ok", false)):
			continue
		var next: SaveRecord = (latest["record"] as SaveRecord).duplicated()
		next.thumbnail_fingerprint = key
		save_store.write_record(next, rendered["image"], true)
	if is_instance_valid(screen) and _current_screen == screen:
		screen.set_busy(false)
		screen.refresh()


func _on_save_select_back_requested() -> void:
	_show_main_menu("Загрузить")


func _show_result_screen(
		heading: String, reason: String, score: int, save_warning: String = "",
		palette_override: String = "", cat_name: String = ""
) -> void:
	audio.stop_music()
	input_router.reset()
	var screen = ResultScreen.new()
	screen.app = self
	screen.cat_name = cat_name
	screen.configure(heading, reason, score)
	screen.palette_override = palette_override
	screen.configure_save_warning(save_warning)
	_replace_ui_screen(screen, "result")


func _show_error_overlay(message: String) -> void:
	if _overlay_active:
		return
	_last_error_message = message
	print_verbose("App error overlay: " + message)
	_teardown_worlds()
	_starting_new_game = false
	_new_game_pending = false
	_build_in_progress = false
	_level_ready_pending = false
	_pausing_requested = false
	_snapshot_accum = 0.0
	_solo_run = null
	audio.stop_music()
	input_router.reset()
	var screen = ErrorOverlayScreen.new()
	screen.app = self
	screen.message = message
	_replace_ui_screen(screen, "error")


func _ensure_game_screen() -> Node:
	if _game_screen == null or not is_instance_valid(_game_screen):
		_game_screen = GameScreenScript.new()
		_game_screen.name = "GameScreen"
		_game_screen.app = self
		add_child(_game_screen)
		_game_screen.back_requested.connect(_on_game_screen_back_requested)
	return _game_screen


func _show_game_screen() -> void:
	_clear_ui_screen()
	_snapshot_accum = 0.0
	_ensure_game_screen()
	audio.play_music()


func _dispose_game_screen() -> void:
	if _game_screen != null and is_instance_valid(_game_screen):
		if _game_screen.get_parent() == self:
			remove_child(_game_screen)
		_game_screen.queue_free()
	_game_screen = null


# ---------------------------------------------------------------------------
# World teardown
# ---------------------------------------------------------------------------


func _teardown_worlds() -> void:
	if _active_world != null:
		_free_world(_active_world)
		_active_world = null
	if _paused_world != null:
		_free_world(_paused_world)
		_paused_world = null
	_dispose_game_screen()


func _free_world(world) -> void:
	if world == null or not is_instance_valid(world):
		return
	if world.has_method("set_active"):
		world.set_active(false)
	if _game_screen != null and is_instance_valid(_game_screen) and _game_screen.get_world() == world:
		_game_screen.detach_world()
	var parent = world.get_parent()
	if parent != null:
		parent.remove_child(world)
	world.queue_free()


func _shutdown_transport() -> void:
	if _shutdown_done:
		return
	_shutdown_done = true
	if network_flow != null and is_instance_valid(network_flow):
		network_flow.shutdown()
		network_flow.queue_free()
		network_flow = null
	if session_client != null:
		session_client.shutdown()
	if supervisor != null:
		supervisor.stop()


# ---------------------------------------------------------------------------
# LAN multiplayer (NetworkFlow owns transport, session, rules adapter, world)
# ---------------------------------------------------------------------------


func request_network_create() -> void:
	_request_network_mode("create")


func request_network_join() -> void:
	_request_network_mode("join")


## Returns the last valid name stored for this session, or "" if there is none.
func get_player_name() -> String:
	var result: Dictionary = PlayerName.validate(str(preferences.get("player_name", "")))
	return str(result.get("name", "")) if bool(result.get("ok", false)) else ""


func get_player_name_dialog():
	return _player_name_dialog


## Opens the same name dialog over the join screen for pre-connection editing.
## The optional callback receives the normalized new name.
func request_player_name_edit(on_changed: Callable = Callable()) -> bool:
	if _overlay_active or _network_game_active or _starting_new_game or _player_name_dialog != null:
		return false
	_pending_network_mode = ""
	_player_name_edit_callback = on_changed
	_open_player_name_dialog(get_player_name())
	return true


func _request_network_mode(mode: String) -> void:
	if _overlay_active or _network_game_active or _starting_new_game or _player_name_dialog != null:
		return
	if has_paused_run():
		_ask_network_confirmation(
			"Сетевая игра закроет одиночную партию. Продолжить?",
			func() -> void: _prompt_network_mode_name(mode))
		return
	_prompt_network_mode_name(mode)


func _ask_network_confirmation(text: String, action: Callable) -> void:
	if _network_confirm_dialog == null:
		_network_confirm_dialog = ConfirmationDialog.new()
		_network_confirm_dialog.name = "NetworkConfirm"
		_network_confirm_dialog.title = "Сетевая игра"
		_network_confirm_dialog.ok_button_text = "Продолжить"
		_network_confirm_dialog.cancel_button_text = "Отмена"
		_network_confirm_dialog.confirmed.connect(confirm_network_transition)
		add_child(_network_confirm_dialog)
	_network_confirm_dialog.dialog_text = text
	_network_confirm_action = action
	_network_confirm_dialog.popup_centered()


## Confirms the pending "network game will close the solo run" dialog.
func confirm_network_transition() -> void:
	if _network_confirm_dialog != null:
		_network_confirm_dialog.hide()
	var action := _network_confirm_action
	_network_confirm_action = Callable()
	if action.is_valid():
		action.call()


func get_network_confirm_dialog() -> ConfirmationDialog:
	return _network_confirm_dialog


func _prompt_network_mode_name(mode: String) -> void:
	if _overlay_active or _network_game_active or _starting_new_game or _player_name_dialog != null:
		return
	_pending_solo_start = false
	_pending_network_mode = mode
	_player_name_edit_callback = Callable()
	_open_player_name_dialog(get_player_name())


func _open_player_name_dialog(initial_name: String, texts: Dictionary = {}) -> void:
	if _player_name_dialog != null and is_instance_valid(_player_name_dialog):
		return
	var dialog = PlayerNameDialogScript.new()
	dialog.name = "PlayerNameDialog"
	_screen_host.add_child(dialog)
	dialog.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dialog.submitted.connect(_on_player_name_submitted)
	dialog.cancelled.connect(_on_player_name_cancelled)
	_player_name_dialog = dialog
	dialog.open_dialog(initial_name, _gameplay, texts)


func _on_player_name_submitted(name: String) -> void:
	var result: Dictionary = PlayerName.validate(name)
	var mode := _pending_network_mode
	var start_solo := _pending_solo_start
	var callback := _player_name_edit_callback
	_pending_network_mode = ""
	_pending_solo_start = false
	_player_name_edit_callback = Callable()
	_close_player_name_dialog(false, false)
	if not bool(result.get("ok", false)):
		if mode != "":
			_prompt_network_mode_name(mode)
		return
	var normalized := str(result.get("name", ""))
	if start_solo:
		start_new_solo_game(normalized)
		return
	set_player_name(normalized)
	if mode == "create" or mode == "join":
		_open_network_mode(mode, normalized)
	elif callback.is_valid():
		callback.call(normalized)


func _on_player_name_cancelled() -> void:
	_pending_network_mode = ""
	_pending_solo_start = false
	_player_name_edit_callback = Callable()
	_close_player_name_dialog(false, false)


## Closes and frees the dialog. clear_context=false is used by the signal
## handlers, which have already captured the pending action.
func _close_player_name_dialog(restore_focus: bool = true, clear_context: bool = true) -> void:
	if clear_context:
		_pending_network_mode = ""
		_pending_solo_start = false
		_player_name_edit_callback = Callable()
	var dialog = _player_name_dialog
	_player_name_dialog = null
	if dialog != null and is_instance_valid(dialog):
		if dialog.has_method("close_dialog"):
			dialog.close_dialog(restore_focus)
		var parent = dialog.get_parent()
		if parent != null:
			parent.remove_child(dialog)
		dialog.queue_free()


func _open_network_mode(mode: String, player_name: String = "") -> void:
	var name_result: Dictionary = PlayerName.validate(player_name)
	if not bool(name_result.get("ok", false)):
		_prompt_network_mode_name(mode)
		return
	var normalized_name := str(name_result.get("name", ""))
	set_player_name(normalized_name)
	_prepare_for_network_mode()
	_clear_ui_screen()
	_ensure_network_flow()
	if mode == "create":
		var port := int(preferences.get("network_port", 45454))
		if port < 1 or port > 65535:
			port = 45454
		var res: Dictionary = network_flow.create_lobby(
			port,
			bool(preferences.get("timer_enabled", false)),
			NetProtocol.DEFAULT_DISCOVERY_PORT,
			true,
			normalized_name
		)
		if not bool(res.get("ok", false)):
			var lobby_error := str(res.get("error", ""))
			if lobby_error == "port_in_use":
				_show_error_overlay("Порт %d занят. Измените порт для создания игры в настройках и попробуйте снова." % port)
			elif lobby_error == "identity_port_busy":
				_show_error_overlay("Порт 45455 занят. Закройте другую копию игры и попробуйте снова.")
			elif lobby_error in ["encryption_unavailable", "lobby_identity_failed"]:
				_show_error_overlay("Не удалось создать защищённое лобби. Попробуйте ещё раз.")
			else:
				_show_error_overlay("Не удалось создать лобби")
			return
		_show_lobby_screen()
	else:
		_show_network_join_screen()


func _prepare_for_network_mode() -> void:
	# Close the paused/active solo run and stop the solo sidecar; the network
	# host owns its own Go process, the guest runs none for the network match.
	input_router.reset()
	_teardown_worlds()
	_starting_new_game = false
	_new_game_pending = false
	_build_in_progress = false
	_level_ready_pending = false
	_pausing_requested = false
	_snapshot_accum = 0.0
	_last_status = ""
	_last_view = {}
	_solo_run = null
	_pending_solo_start = false
	audio.stop_music()
	if session_client != null:
		session_client.shutdown()
	if supervisor != null:
		supervisor.stop()


func _ensure_network_flow() -> void:
	if network_flow != null and is_instance_valid(network_flow):
		return
	network_flow = NetworkFlowScript.new()
	network_flow.name = "NetworkFlow"
	add_child(network_flow)
	network_flow.setup(self)
	network_flow.lobby_changed.connect(_on_network_lobby_changed)
	network_flow.world_ready.connect(_on_network_world_ready)
	network_flow.match_running.connect(_on_network_match_running)
	network_flow.paused_for_ui.connect(_on_network_paused)
	network_flow.resumed_for_ui.connect(_on_network_resumed)
	network_flow.match_result_for_ui.connect(_on_network_result)
	network_flow.network_error.connect(_on_network_error)
	network_flow.flow_closed.connect(_on_network_flow_closed)


func _cleanup_network_flow() -> void:
	if network_flow != null and is_instance_valid(network_flow):
		if _game_screen != null and is_instance_valid(_game_screen):
			_game_screen.detach_world()
		network_flow.shutdown()
		network_flow.queue_free()
		network_flow = null
	_network_game_active = false
	_dispose_game_screen()
	_sync_network_input_gate()


func _show_lobby_screen() -> void:
	if network_flow == null:
		return
	audio.stop_music()
	input_router.reset()
	var screen = LobbyScreen.new()
	screen.app = self
	screen.flow = network_flow
	_replace_ui_screen(screen, "lobby")


func _show_network_join_screen() -> void:
	if network_flow == null:
		return
	audio.stop_music()
	input_router.reset()
	var screen = NetworkJoinScreen.new()
	screen.app = self
	screen.flow = network_flow
	_replace_ui_screen(screen, "network_join")


func _on_network_lobby_changed(state: Dictionary) -> void:
	if network_flow == null:
		return
	# The match returned to the lobby (first start cancelled): drop any
	# loading world and the pause/leave overlay, then show the lobby again.
	if network_flow.get_phase() == "LOBBY":
		_network_game_active = false
		_sync_network_input_gate()
		if _game_screen != null and is_instance_valid(_game_screen):
			_game_screen.detach_world()
		_dispose_game_screen()
		if _current_screen_kind != "lobby":
			_show_lobby_screen()
			return
		if _current_screen != null and _current_screen.has_method("apply_state"):
			_current_screen.apply_state(state)
		return
	if _current_screen_kind == "network_join":
		var joined := false
		if network_flow.get_session() != null:
			joined = int(network_flow.get_session().get_local_player_id()) > 0
		if joined:
			_show_lobby_screen()
			return
	elif _current_screen_kind == "lobby" and _current_screen != null and _current_screen.has_method("apply_state"):
		_current_screen.apply_state(state)


func _on_network_world_ready(world, _level: int) -> void:
	if world == null or not is_instance_valid(world):
		return
	_network_game_active = true
	# A guest may be in Settings while the others finish the level: keep the
	# overlay, mount the new world underneath and keep gameplay input blocked.
	var keep_overlay: bool = _current_screen_kind == "preferences" \
		and _preferences_origin == "network"
	if not keep_overlay:
		_clear_ui_screen()
	_ensure_game_screen()
	_game_screen.attach_world(world)
	audio.play_music()
	_sync_network_input_gate()


func _on_network_match_running() -> void:
	_network_game_active = true
	if _current_screen_kind == "lobby" or _current_screen_kind == "network_join":
		_clear_ui_screen()
	_sync_network_input_gate()


func _on_network_paused() -> void:
	if not _network_game_active or network_flow == null:
		return
	if _current_screen_kind == "preferences" and _preferences_origin == "network":
		return
	_show_network_pause(true)


func _on_network_resumed() -> void:
	if _current_screen_kind == "network_pause":
		_clear_ui_screen()


func _show_network_pause(guest_paused: bool = true) -> void:
	if network_flow == null:
		return
	var is_host: bool = str(network_flow.get_mode()) == "host"
	var phase: String = network_flow.get_phase()
	var can_open_settings: bool = phase == "PAUSED" or (phase == "RUNNING" and not is_host)
	var screen = NetworkPauseScreen.new()
	screen.app = self
	screen.configure(network_flow, is_host, guest_paused, can_open_settings)
	_replace_ui_screen(screen, "network_pause")


func hide_network_pause() -> void:
	if _current_screen_kind == "network_pause":
		_clear_ui_screen()


func network_pause_resume() -> void:
	if network_flow == null or not is_instance_valid(network_flow):
		return
	var phase: String = network_flow.get_phase()
	if phase == "PAUSED":
		network_flow.host_resume()
	elif phase == "STARTING" or phase == "LOADING_NEXT":
		# During loading there is no shared pause: the overlay only asks
		# whether to abort the match. "Продолжить" cancels the question.
		hide_network_pause()


func network_pause_abort() -> void:
	if network_flow != null and is_instance_valid(network_flow):
		network_flow.host_abort_match("host_aborted")


func network_pause_leave() -> void:
	if network_flow != null and is_instance_valid(network_flow):
		network_flow.guest_leave()


func _on_network_result(kind: String, reason: String, players: Array) -> void:
	_network_game_active = false
	_sync_network_input_gate()
	audio.stop_music()
	input_router.reset()
	var heading := ""
	var reason_text := ""
	match kind:
		"victory":
			heading = "Ура! Все приключения пройдены!"
			reason_text = ""
		"game_over":
			if reason == "time_up":
				heading = "Время вышло"
				reason_text = "Закончилось время"
			else:
				heading = "Все кошки выбыли"
				reason_text = "Закончились жизни"
		"cancelled":
			heading = "Матч прерван хозяином"
			match reason:
				"host_error":
					reason_text = "Ошибка у хозяина"
				"host_build_failed":
					reason_text = "Хозяин не смог загрузить уровень"
				"host_closed":
					reason_text = "Хозяин закрыл игру"
				"desync":
					reason_text = "Ошибка синхронизации"
				_:
					reason_text = ""
		_:
			heading = "Матч завершён"
			reason_text = reason
	var local_id := 1
	if network_flow != null and network_flow.get_session() != null:
		local_id = int(network_flow.get_session().get_local_player_id())
		if local_id <= 0:
			local_id = 1
	var screen = ResultScreen.new()
	screen.app = self
	screen.configure_coop(heading, reason_text, players, local_id)
	_replace_ui_screen(screen, "result")


func _on_network_error(message: String) -> void:
	_show_error_overlay(message)


func _on_network_flow_closed(_reason: String) -> void:
	# Keep the flow object alive briefly for the graceful transport close and
	# final delivery; it is cleaned on the next open_main_menu/start_new_game
	# or on application quit. When a result table is on screen (the host's
	# transport closes right after the guest acks), the table stays visible
	# until the player presses "В меню"; otherwise return to the main menu.
	_network_game_active = false
	if _game_screen != null and is_instance_valid(_game_screen):
		_game_screen.detach_world()
	_dispose_game_screen()
	if _current_screen_kind == "result":
		return
	audio.stop_music()
	input_router.reset()
	_clear_ui_screen()
	_show_main_menu()


func _unhandled_input(event: InputEvent) -> void:
	if not _network_game_active or network_flow == null:
		return
	if _current_screen_kind == "preferences":
		# PreferencesScreen handles Esc/Back itself and returns via
		# App.close_preferences(); do not turn it into a network pause/leave.
		return
	if event.is_action_pressed("back") or event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_on_network_back_requested()


func _on_network_back_requested() -> void:
	if _current_screen_kind == "preferences":
		return
	var phase: String = network_flow.get_phase() if network_flow != null else "CLOSED"
	var is_host: bool = network_flow != null and str(network_flow.get_mode()) == "host"
	if is_host:
		if phase == "RUNNING":
			network_flow.host_pause()
		elif phase == "PAUSED":
			_show_network_pause(true)
		elif phase == "STARTING" or phase == "LOADING_NEXT":
			# Pause is not available while a level is loading; ask whether to
			# abort the match for everyone instead.
			_show_network_pause(true)
	else:
		if phase == "PAUSED":
			_show_network_pause(true)
		elif phase == "RUNNING":
			_show_network_pause(false)


func _default_preferences() -> Dictionary:
	var rules: Dictionary = {}
	var audio_cfg: Dictionary = {}
	if typeof(_gameplay.get("rules", null)) == TYPE_DICTIONARY:
		rules = _gameplay["rules"]
	if typeof(_gameplay.get("audio", null)) == TYPE_DICTIONARY:
		audio_cfg = _gameplay["audio"]
	return {
		"music_volume": clampf(float(audio_cfg.get("music_volume", 1.0)), 0.0, 1.0),
		"sound_volume": clampf(float(audio_cfg.get("sound_volume", 1.0)), 0.0, 1.0),
		"timer_enabled": bool(rules.get("default_timer_enabled", false)),
		"fullscreen": true,
		"vsync": true,
		"hud_transparency": DEFAULT_HUD_TRANSPARENCY,
		"cat_palette": "orange",
		"network_port": 45454,
		"player_name": "",
	}
