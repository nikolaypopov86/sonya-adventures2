# GameWorld — owner: godot-world.
# One level's Godot representation: render layers, collisions, player, pickups,
# moving platforms, dynamic items, camera, HUD and minimap. The world only moves
# the player and reports facts to the Go session while the last applied view has
# status "running" and the world is active. API fixed by implementation-contract §5.
extends Node2D
class_name GameWorld

signal back_requested
signal build_failed(message: String)

const Layers = preload("res://world/layers.gd")
const LevelLoaderScript = preload("res://world/level_loader.gd")
const HudScript = preload("res://world/hud.gd")
const MinimapScript = preload("res://world/minimap.gd")

const PICKUP_HALF := 8.0  # pickups are 16x16 centred on their position

var level_number: int = 1
var player: Node2D = null

# Public node references (used by tests and integration checks).
var level: Dictionary = {}
var gameplay: Dictionary = {}
var coins: Array = []
var fruits: Array = []
var hearts: Array = []
var moving_platforms: Array = []
var dynamic_items: Array = []
var collision_bodies: Dictionary = {}
var wall_body = null
var wall_layer = null
var render_layer_sprites: Array = []
var camera: Camera2D = null
var hud = null
var minimap = null
var level_ready := false
var build_error := ""

# --- injected dependencies (untyped: godot-core classes must not be referenced here) ---
var _catalog = null
var _session = null
var _input_router = null
var _audio = null
var _configured := false
var _built := false
var _initial_view: Dictionary = {}
var _palette_id := "orange"
var _hud_opacity := 0.92

# --- runtime state ---
var _active := true
var _status := ""
var _last_view: Dictionary = {}
var _lives := 0
var _max_lives := 7
var _wall_unlocked := false
var _awaiting_fact := false
var _awaiting_kind := ""
var _inflight_hearts: Array = []
var _level_root: Node2D = null

var _map_w := 0.0
var _map_h := 0.0
var _end_x := 0.0
var _fall_y := 0.0
var _spawn := Vector2.ZERO
var _body_size := 13.866666666666667
var _zoom := 3.0
var _viewport_w := 1440.0
var _viewport_h := 960.0

var _coin_textures: Array = []
var _coin_frame_seconds := 0.3333333333333333
var _coin_elapsed := 0.0
var _coin_frame := 0


func configure(
		catalog, p_level_number: int, session, input_router, audio, initial_view: Dictionary,
		palette_id: String = "orange", p_hud_opacity: float = 0.92
) -> void:
	_catalog = catalog
	level_number = p_level_number
	_session = session
	_input_router = input_router
	_audio = audio
	_palette_id = palette_id if palette_id != "" else "orange"
	_hud_opacity = clampf(p_hud_opacity, 0.2, 1.0)
	_initial_view = initial_view.duplicate(true) if typeof(initial_view) == TYPE_DICTIONARY else {}
	_configured = true
	# configure() may be called before or after add_child().
	if is_inside_tree() and not _built:
		_build()


func _ready() -> void:
	if _configured and not _built:
		_build()


func _notification(what: int) -> void:
	if what == NOTIFICATION_ENTER_TREE and _built:
		# Re-attaching a paused world: restore camera and simulation gating.
		call_deferred("_refresh_after_enter")


func _refresh_after_enter() -> void:
	if not is_inside_tree() or not level_ready:
		return
	if camera != null and is_instance_valid(camera):
		camera.make_current()
	_sync_dynamic_items()
	_update_camera()


# ---------------------------------------------------------------------------
# Build
# ---------------------------------------------------------------------------

func _build() -> void:
	if _built:
		return
	_built = true
	if not _configured:
		return
	if _catalog == null:
		_fail_build("content catalog is missing")
		return
	if not _catalog.has_method("load_level") or not _catalog.has_method("load_gameplay"):
		_fail_build("content catalog is missing load_level/load_gameplay")
		return
	var lvl = _catalog.load_level(level_number)
	var gp = _catalog.load_gameplay()
	if typeof(lvl) != TYPE_DICTIONARY or lvl.is_empty():
		_fail_build("level %d data is missing or corrupt" % level_number)
		return
	if typeof(gp) != TYPE_DICTIONARY or gp.is_empty():
		_fail_build("gameplay data is missing or corrupt")
		return

	var loader = LevelLoaderScript.new()
	if not loader.build(lvl, gp, _palette_id):
		var msg: String = loader.error_message if loader.error_message != "" else "level %d could not be built" % level_number
		loader.dispose()
		_fail_build(msg)
		return

	level = lvl
	gameplay = gp
	_level_root = loader.level_root
	add_child(_level_root)
	player = loader.player
	coins = loader.coins
	fruits = loader.fruits
	hearts = loader.hearts
	moving_platforms = loader.moving_platforms
	dynamic_items = loader.dynamic_items
	collision_bodies = loader.collision_bodies
	wall_body = loader.wall_body
	wall_layer = loader.wall_layer
	render_layer_sprites = loader.render_layer_sprites
	_coin_textures = loader.coin_textures

	_map_w = float(lvl.get("width_px", 0.0))
	_map_h = float(lvl.get("height_px", 0.0))
	_spawn = loader.spawn
	_end_x = float(lvl.get("end_x", _map_w))
	_fall_y = float(lvl.get("fall_y", _map_h - 16.0 / 3.0))
	var vp = gp.get("viewport", {})
	if typeof(vp) != TYPE_DICTIONARY:
		vp = {}
	_viewport_w = float(vp.get("width", 1440.0))
	_viewport_h = float(vp.get("height", 960.0))
	_zoom = float(vp.get("camera_zoom", 3.0))
	if _zoom <= 0.0:
		_zoom = 3.0
	var pl = gp.get("player", {})
	if typeof(pl) != TYPE_DICTIONARY:
		pl = {}
	_body_size = float(pl.get("body_size", 13.866666666666667))
	var coins_cfg = gp.get("coins", {})
	if typeof(coins_cfg) != TYPE_DICTIONARY:
		coins_cfg = {}
	_coin_frame_seconds = float(coins_cfg.get("frame_seconds", 0.3333333333333333))
	var rules = gp.get("rules", {})
	if typeof(rules) != TYPE_DICTIONARY:
		rules = {}
	_max_lives = int(rules.get("max_lives", 7))
	_lives = int(rules.get("start_lives", 0))

	_setup_camera()
	_setup_hud()
	_setup_minimap(loader.minimap_texture)
	level_ready = true

	apply_view(_initial_view)


func _fail_build(message: String) -> void:
	build_error = message
	level_ready = false
	player = null
	push_error("GameWorld: level %d build failed: %s" % [level_number, message])
	# Deferred so that App (which connects after add_child) receives the signal.
	call_deferred("_emit_build_failed", message)


func _emit_build_failed(message: String) -> void:
	build_failed.emit(message)


func _setup_camera() -> void:
	camera = Camera2D.new()
	camera.name = "Camera"
	camera.zoom = Vector2(_zoom, _zoom)
	camera.position_smoothing_enabled = false
	camera.enabled = true
	add_child(camera)
	_update_camera()
	camera.make_current()


func _setup_hud() -> void:
	hud = HudScript.new()
	hud.name = "Hud"
	add_child(hud)
	hud.setup(gameplay, level, {
		"level": level_number,
		"coins_total": coins.size(),
		"fruits_total": fruits.size(),
		"lives": _lives,
		"max_lives": _max_lives,
		"score": 0,
		"coins_collected": 0,
		"fruits_collected": 0,
		"timer_text": "--:--",
		"panel_opacity": _hud_opacity,
	})


func _setup_minimap(texture: Texture2D) -> void:
	minimap = MinimapScript.new()
	minimap.name = "Minimap"
	add_child(minimap)
	minimap.setup(gameplay, level, moving_platforms, texture, _hud_opacity)
	minimap.set_open(false)


func set_hud_opacity(value: float) -> void:
	_hud_opacity = clampf(value, 0.2, 1.0)
	if hud != null and is_instance_valid(hud) and hud.has_method("set_panel_opacity"):
		hud.set_panel_opacity(_hud_opacity)
	if minimap != null and is_instance_valid(minimap) and minimap.has_method("set_panel_opacity"):
		minimap.set_panel_opacity(_hud_opacity)


# ---------------------------------------------------------------------------
# Public API
# ---------------------------------------------------------------------------

func apply_view(view: Dictionary) -> void:
	if typeof(view) != TYPE_DICTIONARY:
		return
	_last_view = view.duplicate(true)
	if view.has("status"):
		_status = str(view.get("status", _status))
	if view.has("lives"):
		_lives = int(view.get("lives", _lives))
	if view.has("max_lives"):
		_max_lives = int(view.get("max_lives", _max_lives))
	if view.has("wall_unlocked") and bool(view.get("wall_unlocked", false)):
		unlock_wall()
	if hud != null:
		hud.apply_view(view)
	_sync_dynamic_items()
	if level_ready:
		_update_camera()


func apply_events(events: Array) -> void:
	_apply_events(events)


func set_active(active: bool) -> void:
	_active = active
	_sync_dynamic_items()


func respawn_player() -> void:
	if player == null or not is_instance_valid(player):
		return
	player.call("respawn", _spawn)
	if level_ready:
		_update_camera()


func unlock_wall() -> void:
	if _wall_unlocked:
		return
	_wall_unlocked = true
	if wall_layer != null and is_instance_valid(wall_layer):
		wall_layer.visible = false
	if wall_body != null and is_instance_valid(wall_body):
		wall_body.collision_layer = 0
		wall_body.collision_mask = 0
		for child in wall_body.get_children():
			if child is CollisionShape2D:
				child.disabled = true


func is_wall_unlocked() -> bool:
	return _wall_unlocked


func get_pickup_counts() -> Dictionary:
	return {
		"coins": _remaining(coins),
		"fruits": _remaining(fruits),
		"hearts": _remaining(hearts),
	}


func get_hud_snapshot() -> Dictionary:
	if hud != null:
		return hud.get_snapshot()
	return _snapshot_from_view(_initial_view)


func is_awaiting_fact() -> bool:
	return _awaiting_fact


func get_status() -> String:
	return _status


func is_level_ready() -> bool:
	return level_ready


# ---------------------------------------------------------------------------
# Per-tick logic
# ---------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if not level_ready:
		return

	# Consume input exactly once per physics tick.
	var held: Dictionary = {}
	var pressed: Dictionary = {}
	if _input_router != null and _input_router.has_method("consume"):
		var frame = _input_router.consume()
		if typeof(frame) == TYPE_DICTIONARY:
			var h = frame.get("held", {})
			if typeof(h) == TYPE_DICTIONARY:
				held = h
			var p = frame.get("pressed", {})
			if typeof(p) == TYPE_DICTIONARY:
				pressed = p

	if _active:
		if _action_in(pressed, "toggle_map"):
			_toggle_minimap()
		if _status == "running" and _action_in(pressed, "back"):
			back_requested.emit()

	# Only running worlds simulate and report facts.
	if not _active or _status != "running":
		return

	_advance_coin_animation(delta)

	# Deterministic order: platforms move, then the player is simulated.
	for plat in moving_platforms:
		if is_instance_valid(plat):
			plat.tick(delta)

	if player != null and is_instance_valid(player):
		var jumped: bool = bool(player.call("tick", delta, held, pressed))
		if jumped:
			_play_jump_sound()
		_update_camera()
		_process_facts()

	if minimap != null:
		if minimap.is_open():
			if player != null and is_instance_valid(player):
				minimap.update_player(player.position)
			minimap.update_platforms(moving_platforms)


func _process_facts() -> void:
	if player == null or not is_instance_valid(player):
		return
	if _awaiting_fact:
		return
	if not _session_idle():
		return
	var ppos: Vector2 = player.position

	# 1. Fall below the map.
	if ppos.y > _fall_y:
		_begin_fact("fall")
		_send_fact("player.fell", {})
		return
	# 2. Exit at the right edge.
	if ppos.x >= _end_x:
		_begin_fact("exit")
		_send_fact("exit.reached", {})
		return
	# 3. Pickups overlapping the player AABB.
	_gather_pickups()


func _begin_fact(kind: String) -> void:
	_awaiting_fact = true
	_awaiting_kind = kind


func _send_fact(command_type: String, params: Dictionary) -> void:
	if _session == null or not _session.has_method("send_command"):
		_awaiting_fact = false
		_awaiting_kind = ""
		return
	var cb := Callable()
	match command_type:
		"pickups":
			cb = Callable(self, "_on_pickups_result")
		"player.fell":
			cb = Callable(self, "_on_fall_result")
		"exit.reached":
			cb = Callable(self, "_on_exit_result")
	_session.send_command(command_type, params, cb)


func _gather_pickups() -> void:
	if player == null:
		return
	# Use the player's real collider (the visible cat hit box, offset from the
	# 32x32 sprite frame centre) so pickups match what the player sees.
	var player_rect: Rect2
	if player.has_method("get_body_rect"):
		player_rect = player.call("get_body_rect")
	else:
		var ppos: Vector2 = player.position
		var half := _body_size * 0.5
		player_rect = Rect2(ppos - Vector2(half, half), Vector2(_body_size, _body_size))
	var n_coins := 0
	var n_fruits := 0
	var n_hearts := 0
	for c in coins:
		if _overlaps(c, player_rect):
			c.set_collected(true)
			n_coins += 1
	for f in fruits:
		if _overlaps(f, player_rect):
			f.set_collected(true)
			n_fruits += 1
	# Hearts are only gathered while lives < max_lives (source rule).
	if _lives < _max_lives:
		for h in hearts:
			if _overlaps(h, player_rect):
				h.set_collected(true)
				n_hearts += 1
				_inflight_hearts.append(h)
	if n_coins + n_fruits + n_hearts <= 0:
		return
	# _process_facts() checked is_idle() before calling us: the command can be sent now.
	_begin_fact("pickups")
	_send_fact("pickups", {"coins": n_coins, "fruits": n_fruits, "hearts": n_hearts})


func _overlaps(p, player_rect: Rect2) -> bool:
	if p == null or not is_instance_valid(p):
		return false
	if p.collected:
		return false
	var prect := Rect2(p.position - Vector2(PICKUP_HALF, PICKUP_HALF), Vector2(PICKUP_HALF * 2.0, PICKUP_HALF * 2.0))
	return player_rect.intersects(prect)


func _remaining(items: Array) -> int:
	var n := 0
	for p in items:
		if p != null and is_instance_valid(p) and not p.collected:
			n += 1
	return n


func _session_idle() -> bool:
	if _session == null:
		return false
	if _session.has_method("is_idle"):
		return bool(_session.is_idle())
	return _session.has_method("send_command")


# ---------------------------------------------------------------------------
# Fact callbacks: func(result: Dictionary, error: Dictionary)
# ---------------------------------------------------------------------------

func _on_pickups_result(result, error) -> void:
	if _awaiting_kind == "pickups":
		_awaiting_fact = false
		_awaiting_kind = ""
	var failed := _is_error(error)
	if failed:
		# The App surfaces the error and tears the world down; nothing is restored.
		_inflight_hearts.clear()
		return
	var accepted_hearts := _inflight_hearts.size()
	if typeof(result) == TYPE_DICTIONARY:
		var accepted = result.get("accepted", null)
		if typeof(accepted) == TYPE_DICTIONARY and accepted.has("hearts"):
			accepted_hearts = int(accepted.get("hearts", accepted_hearts))
		var events = result.get("events", [])
		if typeof(events) == TYPE_ARRAY:
			_apply_events(events)
	# Restore the surplus hearts rejected by the Go rules (e.g. fell at max lives).
	var surplus := _inflight_hearts.size() - accepted_hearts
	if surplus > 0:
		for i in range(_inflight_hearts.size() - 1, -1, -1):
			if surplus <= 0:
				break
			var h = _inflight_hearts[i]
			if h != null and is_instance_valid(h):
				h.restore()
				surplus -= 1
	_inflight_hearts.clear()


func _on_fall_result(result, error) -> void:
	if _awaiting_kind == "fall":
		_awaiting_fact = false
		_awaiting_kind = ""
	var failed := _is_error(error)
	if failed:
		return
	if typeof(result) == TYPE_DICTIONARY:
		var events = result.get("events", [])
		if typeof(events) == TYPE_ARRAY:
			_apply_events(events)


func _on_exit_result(_result, error) -> void:
	var failed := _is_error(error)
	if failed:
		if _awaiting_kind == "exit":
			_awaiting_fact = false
			_awaiting_kind = ""
		return
	# On success we stay awaiting: App replaces this world on the next view
	# (waiting_level / victory), so no further facts must be emitted.


func _is_error(error) -> bool:
	if typeof(error) != TYPE_DICTIONARY:
		return false
	var err: Dictionary = error
	return not err.is_empty()


func _apply_events(events) -> void:
	if typeof(events) != TYPE_ARRAY:
		return
	for ev in events:
		if typeof(ev) != TYPE_DICTIONARY:
			continue
		var t := str(ev.get("type", ""))
		if t == "unlock_wall":
			unlock_wall()
		elif t == "respawn":
			respawn_player()


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

func _action_in(map: Dictionary, action: String) -> bool:
	if map.has(action):
		return bool(map[action])
	var sn := StringName(action)
	if map.has(sn):
		return bool(map[sn])
	return false


func _sync_dynamic_items() -> void:
	var simulate := _active and _status == "running" and level_ready
	for item in dynamic_items:
		if item != null and is_instance_valid(item):
			item.set_simulated(simulate)


func _advance_coin_animation(dt: float) -> void:
	if _coin_textures.size() <= 1 or _coin_frame_seconds <= 0.0 or dt <= 0.0:
		return
	var cycle := float(_coin_textures.size()) * _coin_frame_seconds
	_coin_elapsed = fmod(_coin_elapsed + dt, cycle)
	var frame := int(_coin_elapsed / _coin_frame_seconds) % _coin_textures.size()
	if frame != _coin_frame:
		_coin_frame = frame
		var tex: Texture2D = _coin_textures[frame]
		for c in coins:
			if c != null and is_instance_valid(c):
				c.set_coin_texture(tex)


func _update_camera() -> void:
	if camera == null or player == null or not is_instance_valid(player):
		return
	var view_w := _viewport_w / _zoom
	var view_h := _viewport_h / _zoom
	var ppos: Vector2 = player.position
	var cx := _map_w * 0.5 if _map_w <= view_w else clampf(ppos.x, view_w * 0.5, _map_w - view_w * 0.5)
	var cy := _map_h * 0.5 if _map_h <= view_h else clampf(ppos.y, view_h * 0.5, _map_h - view_h * 0.5)
	camera.position = Vector2(cx, cy)


func _toggle_minimap() -> void:
	if minimap == null:
		return
	minimap.set_open(not minimap.is_open())
	if minimap.is_open():
		if player != null and is_instance_valid(player):
			minimap.update_player(player.position)
		minimap.update_platforms(moving_platforms)


func _play_jump_sound() -> void:
	if _audio != null and _audio.has_method("play_jump"):
		_audio.play_jump()


func _snapshot_from_view(view: Dictionary) -> Dictionary:
	var snap := {
		"score": 0,
		"lives": 0,
		"level": level_number,
		"coins_collected": 0,
		"coins_total": coins.size(),
		"fruits_collected": 0,
		"fruits_total": fruits.size(),
		"timer_text": "--:--",
	}
	if typeof(view) != TYPE_DICTIONARY:
		return snap
	if view.has("score"):
		snap["score"] = int(view.get("score", 0))
	if view.has("lives"):
		snap["lives"] = int(view.get("lives", 0))
	if view.has("level"):
		snap["level"] = int(view.get("level", level_number))
	var c = view.get("coins", null)
	if typeof(c) == TYPE_DICTIONARY:
		snap["coins_collected"] = int(c.get("collected", 0))
		snap["coins_total"] = int(c.get("total", snap["coins_total"]))
	var f = view.get("fruits", null)
	if typeof(f) == TYPE_DICTIONARY:
		snap["fruits_collected"] = int(f.get("collected", 0))
		snap["fruits_total"] = int(f.get("total", snap["fruits_total"]))
	var t = view.get("timer", null)
	if typeof(t) == TYPE_DICTIONARY:
		snap["timer_text"] = str(t.get("display", "--:--"))
	return snap
