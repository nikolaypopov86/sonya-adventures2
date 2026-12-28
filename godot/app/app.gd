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
const UiKit := preload("res://screens/ui_kit.gd")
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

const UI_LAYER := 20
const SNAPSHOT_INTERVAL := 0.1

# --- public state (tests and screens read these) ----------------------------
var catalog = null            # ContentCatalog
var session_client = null     # SessionClient
var input_router = null       # InputRouter
var audio = null              # AudioService
var preferences: Dictionary = {}
var supervisor = null         # ProcessSupervisor
var network_flow = null       # NetworkFlow (LAN host/guest), created on demand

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
var _network_confirm_dialog: ConfirmationDialog = null
var _network_confirm_action: Callable = Callable()
var _player_name_dialog = null
var _pending_network_mode := ""
var _player_name_edit_callback: Callable = Callable()


func _ready() -> void:
	InputSetupScript.install()
	catalog = ContentCatalogScript.new()
	_manifest = catalog.load_manifest()
	_gameplay = catalog.load_gameplay()
	preferences = _default_preferences()
	input_router = InputRouterScript.new()

	audio = AudioServiceScript.new()
	audio.name = "Audio"
	add_child(audio)
	audio.setup(_gameplay, float(preferences.get("music_volume", 1.0)), float(preferences.get("sound_volume", 1.0)))

	_build_ui_layer()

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
	_show_main_menu()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		_shutdown_transport()


func _exit_tree() -> void:
	if audio != null and is_instance_valid(audio):
		audio.stop_music()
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


func start_new_game() -> void:
	if _starting_new_game:
		return
	if network_flow != null and is_instance_valid(network_flow):
		_cleanup_network_flow()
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
	if _active_world != null:
		return
	_show_preferences_screen()


func open_main_menu() -> void:
	if _active_world != null:
		return
	if network_flow != null and is_instance_valid(network_flow):
		_cleanup_network_flow()
	input_router.reset()
	_show_main_menu()


func quit_game() -> void:
	audio.stop_music()
	if network_flow != null and is_instance_valid(network_flow):
		network_flow.shutdown()
	_teardown_worlds()
	_shutdown_transport()
	get_tree().quit()


func set_timer_enabled(enabled: bool) -> void:
	preferences["timer_enabled"] = enabled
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
	preferences["sound_volume"] = value
	if audio != null:
		audio.set_sound_volume(value)


func set_music_volume(v: float) -> void:
	var value := clampf(v, 0.0, 1.0)
	preferences["music_volume"] = value
	if audio != null:
		audio.set_music_volume(value)


## HUD background opacity (ui.md variant C): 0.2..1.0, default 0.86. Applies to
## the active, paused and LAN worlds immediately; text/icons stay opaque.
func set_hud_opacity(v: float) -> void:
	var value := clampf(v, UiKit.HUD_OPACITY_MIN, UiKit.HUD_OPACITY_MAX)
	preferences["hud_opacity"] = value
	_apply_hud_opacity(value)


func get_hud_opacity() -> float:
	var raw = preferences.get("hud_opacity", UiKit.HUD_OPACITY_DEFAULT)
	return clampf(float(raw), UiKit.HUD_OPACITY_MIN, UiKit.HUD_OPACITY_MAX)


func _apply_hud_opacity(value: float) -> void:
	if _active_world != null and is_instance_valid(_active_world) and _active_world.has_method("set_hud_opacity"):
		_active_world.set_hud_opacity(value)
	if _paused_world != null and is_instance_valid(_paused_world) and _paused_world.has_method("set_hud_opacity"):
		_paused_world.set_hud_opacity(value)
	if network_flow != null and is_instance_valid(network_flow) and network_flow.has_method("get_world"):
		var net_world = network_flow.get_world()
		if net_world != null and is_instance_valid(net_world) and net_world.has_method("set_hud_opacity"):
			net_world.set_hud_opacity(value)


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
	preferences["cat_palette"] = wanted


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
	preferences["fullscreen"] = enabled
	if DisplayServer.get_name() == "headless":
		return
	if enabled:
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_FULLSCREEN)
	else:
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
		DisplayServer.window_set_size(Vector2i(1440, 960))


func apply_vsync(enabled: bool) -> void:
	preferences["vsync"] = enabled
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
	session_client.create_session(bool(preferences.get("timer_enabled", false)), _on_new_session_created)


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
	if world.has_method("set_hud_opacity"):
		world.set_hud_opacity(get_hud_opacity())
	if world.has_signal("build_failed"):
		world.build_failed.connect(_on_world_build_failed.bind(world))
	_active_world = world
	# configure() may be called before the node enters the tree; the world builds
	# in _ready(), after the parameters are stored.
	world.configure(catalog, level, session_client, input_router, audio, view, palette_id())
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
	_build_in_progress = false
	_new_game_pending = false
	_starting_new_game = false
	if _active_world == world and not _overlay_active:
		# One idle step later, so a world that reports build_failed deferred
		# (GameWorld does) is torn down before the level is actually started.
		call_deferred("_send_level_ready", level, world)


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
		heading = "Кошечка Соня устала и ушла спать"
		if str(view.get("reason", "")) == "time_up":
			reason = "Закончилось время"
		else:
			reason = ""
	else:
		heading = "Ура! Соня прошла все приключения!"
		reason = ""
	_show_result_screen(heading, reason, int(view.get("score", 0)))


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


func _replace_ui_screen(screen: Control, kind: String) -> void:
	_close_player_name_dialog(false)
	if _current_screen != null and is_instance_valid(_current_screen):
		if _current_screen.get_parent() == _screen_host:
			_screen_host.remove_child(_current_screen)
		_current_screen.queue_free()
	_current_screen = screen
	_current_screen_kind = kind
	_overlay_active = kind == "error"
	_error_overlay = screen if kind == "error" else null
	_screen_host.add_child(screen)
	screen.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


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


func _show_main_menu() -> void:
	audio.stop_music()
	input_router.reset()
	_snapshot_accum = 0.0
	var menu = MainMenuScreen.new()
	menu.app = self
	_replace_ui_screen(menu, "menu")


func _show_preferences_screen() -> void:
	audio.stop_music()
	input_router.reset()
	var screen = PreferencesScreen.new()
	screen.app = self
	_replace_ui_screen(screen, "preferences")


func _show_result_screen(heading: String, reason: String, score: int) -> void:
	audio.stop_music()
	input_router.reset()
	var screen = ResultScreen.new()
	screen.app = self
	screen.configure(heading, reason, score)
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
	_pending_network_mode = mode
	_player_name_edit_callback = Callable()
	_open_player_name_dialog(get_player_name())


func _open_player_name_dialog(initial_name: String) -> void:
	if _player_name_dialog != null and is_instance_valid(_player_name_dialog):
		return
	var dialog = PlayerNameDialogScript.new()
	dialog.name = "PlayerNameDialog"
	_screen_host.add_child(dialog)
	dialog.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dialog.submitted.connect(_on_player_name_submitted)
	dialog.cancelled.connect(_on_player_name_cancelled)
	_player_name_dialog = dialog
	dialog.open_dialog(initial_name, _gameplay)


func _on_player_name_submitted(name: String) -> void:
	var result: Dictionary = PlayerName.validate(name)
	var mode := _pending_network_mode
	var callback := _player_name_edit_callback
	_pending_network_mode = ""
	_player_name_edit_callback = Callable()
	_close_player_name_dialog(false, false)
	if not bool(result.get("ok", false)):
		if mode != "":
			_prompt_network_mode_name(mode)
		return
	var normalized := str(result.get("name", ""))
	preferences["player_name"] = normalized
	if mode == "create" or mode == "join":
		_open_network_mode(mode, normalized)
	elif callback.is_valid():
		callback.call(normalized)


func _on_player_name_cancelled() -> void:
	_pending_network_mode = ""
	_player_name_edit_callback = Callable()
	_close_player_name_dialog(false, false)


## Closes and frees the dialog. clear_context=false is used by the signal
## handlers, which have already captured the pending action.
func _close_player_name_dialog(restore_focus: bool = true, clear_context: bool = true) -> void:
	if clear_context:
		_pending_network_mode = ""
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
	preferences["player_name"] = normalized_name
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
			if str(res.get("error", "")) == "port_in_use":
				_show_error_overlay("Порт %d занят. Измените порт для создания игры в настройках и попробуйте снова." % port)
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
	if world.has_method("set_hud_opacity"):
		world.set_hud_opacity(get_hud_opacity())
	_clear_ui_screen()
	_ensure_game_screen()
	_game_screen.attach_world(world)
	audio.play_music()


func _on_network_match_running() -> void:
	_network_game_active = true
	if _current_screen_kind == "lobby" or _current_screen_kind == "network_join":
		_clear_ui_screen()


func _on_network_paused() -> void:
	if not _network_game_active or network_flow == null:
		return
	_show_network_pause(true)


func _on_network_resumed() -> void:
	if _current_screen_kind == "network_pause":
		_clear_ui_screen()


func _show_network_pause(guest_paused: bool = true) -> void:
	if network_flow == null:
		return
	var is_host: bool = str(network_flow.get_mode()) == "host"
	var screen = NetworkPauseScreen.new()
	screen.app = self
	screen.configure(network_flow, is_host, guest_paused)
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
				reason_text = ""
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
	if event.is_action_pressed("back") or event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_on_network_back_requested()


func _on_network_back_requested() -> void:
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
		"hud_opacity": UiKit.HUD_OPACITY_DEFAULT,
		"timer_enabled": bool(rules.get("default_timer_enabled", false)),
		"fullscreen": true,
		"vsync": true,
		"cat_palette": "orange",
		"network_port": 45454,
		"player_name": "",
	}
