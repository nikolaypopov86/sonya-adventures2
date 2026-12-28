# NetworkWorld — the LAN world, separate from the solo GameWorld (plan §3.4).
#
# Host mode owns the authoritative simulation in Godot: all cats, platforms,
# moving/dynamic items, pickups and world facts. It ticks every cat in
# player_id order, marks pickups taken immediately, applies input from the
# local InputRouter (host cat) and from NetworkSession.take_host_input()
# (guests), sends facts to the Go rules sidecar through a HostRulesAdapter and
# emits the complete snapshot fields every tick for NetworkSession.
#
# Guest mode is a replica only: it builds the same geometry with LevelLoader,
# never ticks Player/MovingPlatform and never writes to RigidBody2D. Snapshots
# are applied to the presentation: the local cat uses the newest authoritative
# snapshot without extra interpolation delay, remote cats/platforms/items are
# interpolated by a playout clock with an adaptive 50..150 ms delay.
extends Node2D

signal build_failed(message: String)
signal level_built()
signal snapshot_fields(fields: Dictionary, rules_revision: int)
signal world_event(type: String, fields: Dictionary)
signal local_eliminated(player_id: int)
signal local_at_exit(player_id: int)

const LevelLoaderScript := preload("res://world/level_loader.gd")
const HudScript := preload("res://world/hud.gd")
const MinimapScript := preload("res://world/minimap.gd")
const PlayerScript := preload("res://world/player.gd")

const PICKUP_HALF := 8.0
const TICK_HZ := 60.0
const PLAYOUT_MIN_MS := 50.0
const PLAYOUT_MAX_MS := 150.0
const PLAYOUT_TARGET_MIN := 35.0
const PLAYOUT_TARGET_MAX := 165.0
const SNAPSHOT_BUFFER_MAX := 12
const SNAPSHOT_WINDOW_TICKS := 10
const HUD_UPDATE_MS := 100.0

var role := "host"
var level_number := 1
var gameplay: Dictionary = {}
var level: Dictionary = {}
var level_ready := false
var build_error := ""
var local_player_id := 1
var match_id := ""
var roster: Array = []          # [{player_id,label,color,host}]

var players: Dictionary = {}    # player_id -> {node, palette, label, color}
var level_root: Node2D = null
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
var spawn := Vector2.ZERO
var player_z := 0
var _wall_unlocked := false
var _minimap_texture: Texture2D = null
var _hud_opacity := 0.92

# injected
var _catalog = null
var _input_router = null
var _rules = null
var _net = null
var _audio = null
var _configured := false
var _built := false
var _active := true

# level geometry
var _map_w := 0.0
var _map_h := 0.0
var _end_x := 0.0
var _fall_y := 0.0
var _viewport_w := 1440.0
var _viewport_h := 960.0
var _zoom := 3.0
var _coin_textures: Array = []
var _coin_frame_seconds := 0.3333333333333333
var _coin_elapsed := 0.0
var _coin_frame := 0
var _palette_colors: Dictionary = {}  # palette id -> Color(main)
var _labels_by_id: Dictionary = {}

# host state
var _view: Dictionary = {}
var _awaiting: Dictionary = {}       # player_id -> command type in flight
var _heart_facts: Dictionary = {}    # player_id -> Array[Pickup] requested this fact
var _pending_hearts: Dictionary = {} # player_id -> requested hearts not confirmed yet
var _camera_player_id := 1
var _last_local_eliminated := false
var _last_local_at_exit := false

# guest replica state
var _buffer: Array = []
var _latest_tick := -1
var _clock_ms := 0.0
var _playhead := 0.0
var _delay_ms := PLAYOUT_MIN_MS
var _underrun_count := 0
var _late_snapshot_count := 0
var _snapshot_arrivals := 0
var _hud_accum_ms := 1000.0
var _last_applied_snapshot: Dictionary = {}
var _guest_alive: Dictionary = {}
var _guest_rules: Dictionary = {}    # player_id -> rules player dict
var _guest_local_hidden := false
var _guest_camera_pos := Vector2.ZERO
var _playhead_initialized := false
var _last_snapshot_recv_ms := -1.0
var _overlay_label: Label = null


# --- configuration ----------------------------------------------------------

func _read_roster_entries(p_roster: Array, fallback_colors: Dictionary) -> void:
	roster = []
	_labels_by_id.clear()
	for entry in p_roster:
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var pid := int(entry.get("player_id", entry.get("id", 0)))
		if pid <= 0:
			continue
		var color := str(entry.get("color", entry.get("palette", fallback_colors.get(pid, "orange"))))
		var label := str(entry.get("label", ""))
		if label == "":
			label = "Хозяин" if pid == 1 else "Гость %d" % pid
		roster.append({
			"player_id": pid, "label": label, "color": color,
			"host": bool(entry.get("host", pid == 1)),
		})
		_labels_by_id[pid] = label
	roster.sort_custom(func(a, b) -> bool: return int(a["player_id"]) < int(b["player_id"]))


func configure_host(
		catalog, p_level_number: int, p_roster: Array, p_local_player_id: int, input_router,
		rules, net, audio, p_match_id: String = "", p_hud_opacity: float = 0.92
) -> void:
	role = "host"
	_catalog = catalog
	level_number = p_level_number
	_read_roster_entries(p_roster, {})
	local_player_id = p_local_player_id
	_input_router = input_router
	_rules = rules
	_net = net
	_audio = audio
	match_id = p_match_id
	_hud_opacity = clampf(p_hud_opacity, 0.2, 1.0)
	_configured = true
	_active = true
	_view = {}
	_awaiting.clear()
	_heart_facts.clear()
	_pending_hearts.clear()
	_last_local_eliminated = false
	_last_local_at_exit = false
	if is_inside_tree() and not _built:
		_build()


func configure_guest(
		catalog, p_level_number: int, p_roster: Array, p_local_player_id: int, input_router,
		net, audio, p_hud_opacity: float = 0.92
) -> void:
	role = "guest"
	_catalog = catalog
	level_number = p_level_number
	_read_roster_entries(p_roster, {})
	local_player_id = p_local_player_id
	_input_router = input_router
	_net = net
	_audio = audio
	_hud_opacity = clampf(p_hud_opacity, 0.2, 1.0)
	_configured = true
	_active = true
	_buffer.clear()
	_latest_tick = -1
	_playhead_initialized = false
	_delay_ms = PLAYOUT_MIN_MS
	_underrun_count = 0
	_late_snapshot_count = 0
	_snapshot_arrivals = 0
	_last_snapshot_recv_ms = -1.0
	_guest_alive.clear()
	_guest_rules.clear()
	_last_applied_snapshot = {}
	if is_inside_tree() and not _built:
		_build()


func _ready() -> void:
	if _configured and not _built:
		_build()


func set_active(active: bool) -> void:
	_active = active
	_sync_dynamic_items()


func _sync_dynamic_items() -> void:
	if role == "guest":
		for item in dynamic_items:
			if item != null and is_instance_valid(item):
				item.set_simulated(false)
		return
	var simulate := _active and level_ready and str(_view.get("status", "")) == "running"
	for item in dynamic_items:
		if item != null and is_instance_valid(item):
			item.set_simulated(simulate)


# --- build ------------------------------------------------------------------

func _fail_build(message: String) -> void:
	build_error = message
	level_ready = false
	push_error("NetworkWorld: level %d build failed: %s" % [level_number, message])
	call_deferred("_emit_build_failed", message)


func _emit_build_failed(message: String) -> void:
	build_failed.emit(message)


func _build() -> void:
	if _built:
		return
	_built = true
	if not _configured or _catalog == null:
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
	level = lvl
	gameplay = gp
	var pl = gp.get("player", {})
	if typeof(pl) == TYPE_DICTIONARY:
		var palettes = pl.get("palettes", [])
		if typeof(palettes) == TYPE_ARRAY:
			for entry in palettes:
				if typeof(entry) != TYPE_DICTIONARY:
					continue
				var colors = entry.get("colors", {})
				if typeof(colors) != TYPE_DICTIONARY:
					continue
				var rgb = colors.get("main", null)
				if typeof(rgb) == TYPE_ARRAY and rgb.size() >= 3:
					_palette_colors[str(entry.get("id", ""))] = Color(
						float(rgb[0]) / 255.0, float(rgb[1]) / 255.0, float(rgb[2]) / 255.0, 1.0)

	# Build geometry without the automatic single player; the network world
	# creates its own roster of cats below.
	var loader = LevelLoaderScript.new()
	if not loader.build(lvl, gp, "orange", false):
		var msg: String = loader.error_message if loader.error_message != "" else "level %d could not be built" % level_number
		loader.dispose()
		_fail_build(msg)
		return
	level_root = loader.level_root
	add_child(level_root)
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
	_minimap_texture = loader.minimap_texture
	spawn = loader.spawn
	player_z = loader.player_z
	_map_w = float(lvl.get("width_px", 0.0))
	_map_h = float(lvl.get("height_px", 0.0))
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
	var coins_cfg = gp.get("coins", {})
	if typeof(coins_cfg) == TYPE_DICTIONARY:
		_coin_frame_seconds = float(coins_cfg.get("frame_seconds", 0.3333333333333333))

	# One cat per roster entry, palette from the lobby assignment.
	var index := 0
	for entry in roster:
		var pid := int(entry["player_id"])
		var palette := str(entry["color"])
		var p = PlayerScript.new()
		p.name = "Player_%d" % pid
		if not p.configure(gp, spawn, palette):
			var perr: String = p.config_error if p.config_error != "" else "player %d could not be configured" % pid
			p.free()
			_fail_build(perr)
			return
		p.z_index = player_z
		level_root.add_child(p)
		_add_name_tag(p, pid, str(entry["label"]))
		players[pid] = {
			"node": p, "palette": palette, "label": str(entry["label"]),
			"color": _palette_colors.get(palette, Color(0.81, 0.39, 0.11, 1.0)),
		}
		index += 1
	_camera_player_id = local_player_id

	_setup_camera()
	_setup_hud()
	_setup_minimap()
	level_ready = true
	_apply_roles_static()
	level_built.emit()


func _apply_roles_static() -> void:
	if role == "guest":
		# The guest is a pure replica: no physics sync for its decorative
		# bodies, so snapshot-driven transforms apply immediately in _process.
		for item in dynamic_items:
			if item != null and is_instance_valid(item):
				item.set_simulated(false)
		for plat in moving_platforms:
			if plat != null and is_instance_valid(plat):
				plat.sync_to_physics = false


func set_overlay_text(text: String) -> void:
	if _overlay_label == null or not is_instance_valid(_overlay_label):
		return
	_overlay_label.text = text
	_overlay_label.visible = text != ""


func get_overlay_text() -> String:
	if _overlay_label == null or not is_instance_valid(_overlay_label):
		return ""
	return _overlay_label.text


func _add_name_tag(player: Node, pid: int, label: String) -> void:
	var tag := Label.new()
	tag.name = "NameTag"
	tag.text = ("▶ " if pid == local_player_id else "") + label
	tag.add_theme_font_size_override("font_size", 7)
	tag.add_theme_color_override("font_color", Color.WHITE)
	tag.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	tag.add_theme_constant_override("outline_size", 2)
	tag.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	# Up to 16 characters must fit without colliding with neighbouring tags.
	# The tag is wider than the old 64 px placeholder and clips with an ellipsis
	# only if a future alphabet/longer fallback ever exceeds this width.
	tag.position = Vector2(-80.0, -35.0)
	tag.size = Vector2(160.0, 12.0)
	tag.clip_text = true
	tag.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	tag.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tag.z_index = 1
	player.add_child(tag)


func _setup_camera() -> void:
	camera = Camera2D.new()
	camera.name = "Camera"
	camera.zoom = Vector2(_zoom, _zoom)
	camera.position_smoothing_enabled = false
	camera.enabled = true
	add_child(camera)
	camera.position = _clamp_camera(spawn)
	camera.make_current()


func _setup_hud() -> void:
	hud = HudScript.new()
	hud.name = "Hud"
	add_child(hud)
	hud.setup_coop(gameplay, level, {
		"level": level_number,
		"coins_total": coins.size(),
		"fruits_total": fruits.size(),
		"total_players": roster.size(),
		"panel_opacity": _hud_opacity,
	})
	_overlay_label = Label.new()
	_overlay_label.name = "StatusOverlay"
	_overlay_label.text = ""
	_overlay_label.visible = false
	_overlay_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_overlay_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_overlay_label.position = Vector2(0.0, _viewport_h * 0.5 - 40.0)
	_overlay_label.size = Vector2(_viewport_w, 80.0)
	_overlay_label.add_theme_font_size_override("font_size", 34)
	_overlay_label.add_theme_color_override("font_color", Color.WHITE)
	_overlay_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_overlay_label.add_theme_constant_override("outline_size", 4)
	_overlay_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.root.add_child(_overlay_label)


func _setup_minimap() -> void:
	minimap = MinimapScript.new()
	minimap.name = "Minimap"
	add_child(minimap)
	minimap.setup(gameplay, level, moving_platforms, _minimap_texture, _hud_opacity)
	minimap.setup_coop_markers(local_player_id)
	minimap.set_open(false)


func set_hud_opacity(value: float) -> void:
	_hud_opacity = clampf(value, 0.2, 1.0)
	if hud != null and is_instance_valid(hud) and hud.has_method("set_panel_opacity"):
		hud.set_panel_opacity(_hud_opacity)
	if minimap != null and is_instance_valid(minimap) and minimap.has_method("set_panel_opacity"):
		minimap.set_panel_opacity(_hud_opacity)


func _clamp_camera(pos: Vector2) -> Vector2:
	var view_w := _viewport_w / _zoom
	var view_h := _viewport_h / _zoom
	var cx := _map_w * 0.5 if _map_w <= view_w else clampf(pos.x, view_w * 0.5, _map_w - view_w * 0.5)
	var cy := _map_h * 0.5 if _map_h <= view_h else clampf(pos.y, view_h * 0.5, _map_h - view_h * 0.5)
	return Vector2(cx, cy)


func _update_camera() -> void:
	if camera == null:
		return
	var target_pos := _guest_camera_pos
	if role == "host":
		target_pos = _host_camera_position()
	camera.position = _clamp_camera(target_pos)


func _host_camera_position() -> Vector2:
	var entry = players.get(_camera_player_id, null)
	if entry != null and is_instance_valid(entry["node"]):
		return (entry["node"] as Node2D).position
	return spawn


# --- host simulation --------------------------------------------------------

func _physics_process(delta: float) -> void:
	if not level_ready or not _active:
		return
	if role == "host":
		host_tick(delta)
	else:
		_guest_input_tick()


func host_tick(dt: float) -> void:
	if role != "host" or not level_ready or not _active or dt <= 0.0:
		return
	if str(_view.get("status", "")) != "running":
		return
	if _net != null and str(_net.get_phase()) != "RUNNING":
		return
	_advance_coin_animation(dt)
	for plat in moving_platforms:
		if plat != null and is_instance_valid(plat):
			plat.tick(dt)
	var view_players := _view_players_sorted()
	for pv in view_players:
		var pid := int(pv.get("id", 0))
		if pid <= 0 or not _is_playing(pv):
			continue
		var awaiting := str(_awaiting.get(pid, ""))
		if awaiting == "player.fell" or awaiting == "exit.reached":
			continue  # hidden / blocked until Go answers
		var entry = players.get(pid, null)
		if entry == null:
			continue
		var node = entry["node"]
		if node == null or not is_instance_valid(node):
			continue
		var held: Dictionary = {}
		var pressed: Dictionary = {}
		if pid == local_player_id:
			if _input_router != null and _input_router.has_method("consume"):
				var frame = _input_router.consume()
				if typeof(frame) == TYPE_DICTIONARY:
					held = frame.get("held", {}) if typeof(frame.get("held", {})) == TYPE_DICTIONARY else {}
					pressed = frame.get("pressed", {}) if typeof(frame.get("pressed", {})) == TYPE_DICTIONARY else {}
		else:
			if _net != null and _net.has_method("take_host_input"):
				var inp: Dictionary = _net.take_host_input(pid)
				held = inp.get("held", {}) if typeof(inp.get("held", {})) == TYPE_DICTIONARY else {}
				pressed = inp.get("pressed", {}) if typeof(inp.get("pressed", {})) == TYPE_DICTIONARY else {}
		var jumped: bool = bool(node.call("tick", dt, held, pressed))
		if jumped and pid == local_player_id:
			_play_jump_sound()
	_update_camera()
	_collect_facts()
	_publish_host_snapshot()
	if minimap != null and minimap.is_open():
		_refresh_minimap()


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


func _view_players_sorted() -> Array:
	var players_arr = _view.get("players", [])
	if typeof(players_arr) != TYPE_ARRAY:
		return []
	var sorted: Array = players_arr.duplicate()
	sorted.sort_custom(func(a, b) -> bool: return int(a.get("id", 0)) < int(b.get("id", 0)))
	return sorted


func _view_player(player_id: int) -> Dictionary:
	var players_arr = _view.get("players", [])
	if typeof(players_arr) != TYPE_ARRAY:
		return {}
	for p in players_arr:
		if typeof(p) == TYPE_DICTIONARY and int(p.get("id", -1)) == player_id:
			return p
	return {}


static func _is_playing(pv: Dictionary) -> bool:
	return bool(pv.get("connected", false)) and not bool(pv.get("eliminated", false)) and not bool(pv.get("at_exit", false))


func _collect_facts() -> void:
	for pv in _view_players_sorted():
		var pid := int(pv.get("id", 0))
		if pid <= 0 or not _is_playing(pv):
			continue
		if _awaiting.has(pid):
			continue
		var entry = players.get(pid, null)
		if entry == null:
			continue
		var node = entry["node"]
		if node == null or not is_instance_valid(node):
			continue
		var pos: Vector2 = node.position
		# Priority within one tick: fall -> exit -> pickups (plan §4.3).
		if pos.y > _fall_y:
			_set_player_hidden(pid, true)
			_send_fact(pid, {"type": "player.fell", "player": pid})
			world_event.emit("player_fell", {"player": pid})
			continue
		if pos.x >= _end_x:
			_send_fact(pid, {"type": "exit.reached", "player": pid})
			continue
		_gather_pickups(pid, pv, node)


func _gather_pickups(pid: int, pv: Dictionary, node) -> void:
	var player_rect: Rect2 = node.call("get_body_rect") if node.has_method("get_body_rect") else Rect2(node.position - Vector2(7.0, 7.0), Vector2(14.0, 14.0))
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
	var room := int(pv.get("max_lives", 0)) - int(pv.get("lives", 0)) - int(_pending_hearts.get(pid, 0))
	var heart_nodes: Array = []
	if room > 0:
		for h in hearts:
			if n_hearts >= room:
				break
			if _overlaps(h, player_rect):
				h.set_collected(true)
				n_hearts += 1
				heart_nodes.append(h)
	if n_coins + n_fruits + n_hearts <= 0:
		return
	_heart_facts[pid] = heart_nodes
	_pending_hearts[pid] = n_hearts
	_send_fact(pid, {"type": "pickups", "player": pid, "coins": n_coins, "fruits": n_fruits, "hearts": n_hearts})


func _overlaps(p, player_rect: Rect2) -> bool:
	if p == null or not is_instance_valid(p):
		return false
	if bool(p.collected):
		return false
	var pos: Vector2 = p.position
	var prect := Rect2(pos - Vector2(PICKUP_HALF, PICKUP_HALF), Vector2(PICKUP_HALF * 2.0, PICKUP_HALF * 2.0))
	return player_rect.intersects(prect)


func _send_fact(pid: int, command: Dictionary) -> bool:
	if _rules == null:
		return false
	_awaiting[pid] = str(command.get("type", ""))
	var ok: bool = bool(_rules.send_fact(command, Callable(self, "_on_fact_result").bind(pid, command)))
	if not ok:
		_awaiting.erase(pid)
		_restore_rejected_pickups(pid, command)
	return ok


func _restore_rejected_pickups(pid: int, command: Dictionary) -> void:
	if str(command.get("type", "")) != "pickups":
		return
	var heart_nodes: Array = _heart_facts.get(pid, [])
	for h in heart_nodes:
		if h != null and is_instance_valid(h):
			h.restore()
	_heart_facts.erase(pid)
	_pending_hearts[pid] = 0


func _on_fact_result(result: Dictionary, error: Dictionary, player_id: int, command: Dictionary) -> void:
	_awaiting.erase(player_id)
	var ctype := str(command.get("type", ""))
	if not error.is_empty():
		# A rejected fact is resolved through a fresh coop.snapshot by the
		# adapter; nothing is retried. Restore the local presentation for the
		# rejected collection; a terminal race will end the match anyway.
		if ctype == "pickups":
			_restore_rejected_pickups(player_id, command)
		elif ctype == "player.fell":
			var pv := _view_player(player_id)
			if pv.is_empty() or not bool(pv.get("eliminated", false)):
				_set_player_hidden(player_id, false)
		return
	if ctype == "pickups":
		var requested_hearts := int(command.get("hearts", 0))
		var accepted_hearts := requested_hearts
		var accepted = result.get("accepted", null)
		if typeof(accepted) == TYPE_DICTIONARY and accepted.has("hearts"):
			accepted_hearts = int(accepted.get("hearts", requested_hearts))
		var surplus := requested_hearts - accepted_hearts
		if surplus > 0:
			var heart_nodes: Array = _heart_facts.get(player_id, [])
			for i in range(heart_nodes.size() - 1, -1, -1):
				if surplus <= 0:
					break
				var h = heart_nodes[i]
				if h != null and is_instance_valid(h):
					h.restore()
					surplus -= 1
		_heart_facts.erase(player_id)
		_pending_hearts[player_id] = 0
		world_event.emit("pickup_taken", {
			"player": player_id,
			"coins": int(command.get("coins", 0)),
			"fruits": int(command.get("fruits", 0)),
			"hearts": accepted_hearts,
		})
	elif ctype == "player.fell":
		var events = result.get("events", [])
		if typeof(events) == TYPE_ARRAY:
			for ev in events:
				if typeof(ev) != TYPE_DICTIONARY:
					continue
				var t := str(ev.get("type", ""))
				if t == "respawn" and int(ev.get("player", player_id)) == player_id:
					_respawn_player(player_id)
				elif t == "player_eliminated" and int(ev.get("player", player_id)) == player_id:
					_set_player_hidden(player_id, true)
					world_event.emit("player_eliminated", {"player": player_id})
	elif ctype == "exit.reached":
		world_event.emit("player_at_exit", {"player": player_id})
	var events_all = result.get("events", [])
	if typeof(events_all) == TYPE_ARRAY:
		for ev in events_all:
			if typeof(ev) == TYPE_DICTIONARY and str(ev.get("type", "")) == "unlock_wall":
				world_event.emit("wall_unlocked", {})


func _respawn_player(pid: int) -> void:
	var entry = players.get(pid, null)
	if entry == null:
		return
	var node = entry["node"]
	if node == null or not is_instance_valid(node):
		return
	node.call("respawn", spawn)
	node.visible = true
	_guest_camera_pos = spawn


func _set_player_hidden(pid: int, hidden: bool) -> void:
	var entry = players.get(pid, null)
	if entry == null:
		return
	var node = entry["node"]
	if node != null and is_instance_valid(node):
		node.visible = not hidden


func apply_rules_view(view: Dictionary) -> void:
	if role != "host" or typeof(view) != TYPE_DICTIONARY:
		return
	_view = view.duplicate(true)
	_apply_host_view_visuals()
	if str(_view.get("status", "")) == "running":
		_sync_dynamic_items()
	else:
		_sync_dynamic_items()


func _apply_host_view_visuals() -> void:
	if bool(_view.get("wall_unlocked", false)):
		unlock_wall()
	var local_pv := _view_player(local_player_id)
	for pv in _view_players_sorted():
		var pid := int(pv.get("id", 0))
		var entry = players.get(pid, null)
		if entry == null:
			continue
		var node = entry["node"]
		if node == null or not is_instance_valid(node):
			continue
		var alive := bool(pv.get("connected", false)) and not bool(pv.get("eliminated", false))
		if str(_awaiting.get(pid, "")) == "player.fell":
			alive = false
		node.visible = alive
	# Camera follows the local cat; if it is eliminated, switch to the next
	# active player by ascending player_id and keep the last position if none.
	if not local_pv.is_empty() and bool(local_pv.get("eliminated", false)):
		var picked := 0
		for pv in _view_players_sorted():
			if bool(pv.get("connected", false)) and not bool(pv.get("eliminated", false)):
				picked = int(pv.get("id", 0))
				break
		if picked > 0:
			_camera_player_id = picked
	else:
		_camera_player_id = local_player_id
	_update_camera()
	_update_hud_from_view()
	# Local status overlay (the paused overlay is set by NetworkFlow and stays
	# until the next running view/snapshot replaces it).
	if not local_pv.is_empty():
		if bool(local_pv.get("eliminated", false)):
			set_overlay_text("Вы выбыли до следующего уровня")
		elif bool(local_pv.get("at_exit", false)):
			set_overlay_text("Ждём остальных")
		elif str(_view.get("status", "running")) == "running":
			set_overlay_text("")


func _update_hud_from_view() -> void:
	if hud == null or _view.is_empty():
		return
	hud.apply_coop_view(_hud_view_from_rules(_view), local_player_id)


func _hud_view_from_rules(view: Dictionary) -> Dictionary:
	var out := view.duplicate(true)
	var merged: Array = []
	var players_arr = view.get("players", [])
	if typeof(players_arr) == TYPE_ARRAY:
		for p in players_arr:
			if typeof(p) != TYPE_DICTIONARY:
				continue
			var d: Dictionary = p.duplicate(true)
			var pid := int(p.get("id", 0))
			var entry = players.get(pid, null)
			if entry != null:
				d["palette"] = str(entry.get("palette", "orange"))
				d["label"] = str(entry.get("label", ""))
			merged.append(d)
	out["players"] = merged
	var timer = view.get("timer", {})
	if typeof(timer) == TYPE_DICTIONARY:
		var t: Dictionary = timer.duplicate(true)
		if not t.has("display"):
			t["display"] = _timer_display(int(t.get("remaining_ms", 0)), bool(t.get("enabled", false)))
		out["timer"] = t
	return out


static func _timer_display(remaining_ms: int, enabled: bool) -> String:
	if not enabled:
		return "--:--"
	var seconds := int(ceil(float(maxi(remaining_ms, 0)) / 1000.0))
	return "%02d:%02d" % [seconds / 60, seconds % 60]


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


func _publish_host_snapshot() -> void:
	if role != "host":
		return
	var fields := get_host_snapshot_fields()
	snapshot_fields.emit(fields, int(_view.get("revision", 0)))


func get_host_snapshot_fields() -> Dictionary:
	var players_arr: Array = []
	var sorted_players: Array = _view_players_sorted()
	for pv in sorted_players:
		var pid := int(pv.get("id", 0))
		var entry = players.get(pid, null)
		if entry == null:
			continue
		var node = entry["node"]
		if node == null or not is_instance_valid(node):
			continue
		var anim_state: Dictionary = node.call("get_anim_state") if node.has_method("get_anim_state") else {"facing": 1, "anim": "idle", "frame": 0}
		players_arr.append({
			"id": pid,
			"x": float(node.position.x), "y": float(node.position.y),
			"vx": float(node.velocity.x), "vy": float(node.velocity.y),
			"facing": int(anim_state.get("facing", 1)),
			"anim": str(anim_state.get("anim", "idle")),
			"frame": int(anim_state.get("frame", 0)),
			"palette": str(entry["palette"]),
			"alive": bool(node.visible),
		})
	var platforms_arr: Array = []
	for plat in moving_platforms:
		if plat != null and is_instance_valid(plat):
			platforms_arr.append({
				"id": int(plat.platform_id), "x": float(plat.position.x), "y": float(plat.position.y),
			})
	var items_arr: Array = []
	for item in dynamic_items:
		if item != null and is_instance_valid(item):
			items_arr.append({
				"id": int(item.item_id), "x": float(item.global_position.x),
				"y": float(item.global_position.y), "rot": float(item.rotation),
			})
	var collected: Array = []
	for c in coins:
		if c != null and is_instance_valid(c) and bool(c.collected):
			collected.append("coin:%d" % int(c.pickup_id))
	for f in fruits:
		if f != null and is_instance_valid(f) and bool(f.collected):
			collected.append("fruit:%d" % int(f.pickup_id))
	for h in hearts:
		if h != null and is_instance_valid(h) and bool(h.collected):
			collected.append("heart:%d" % int(h.pickup_id))
	var coins_v = _view.get("coins", {})
	var fruits_v = _view.get("fruits", {})
	var timer_v = _view.get("timer", {})
	return {
		"players": players_arr,
		"platforms": platforms_arr,
		"items": items_arr,
		"collected": collected,
		"shared_state": {
			"level": int(_view.get("level", level_number)),
			"coins": int(coins_v.get("collected", 0)) if typeof(coins_v) == TYPE_DICTIONARY else 0,
			"fruits": int(fruits_v.get("collected", 0)) if typeof(fruits_v) == TYPE_DICTIONARY else 0,
			"timer_ms": int(timer_v.get("remaining_ms", 0)) if typeof(timer_v) == TYPE_DICTIONARY else 0,
			"timer_enabled": bool(timer_v.get("enabled", false)) if typeof(timer_v) == TYPE_DICTIONARY else false,
			"wall_unlocked": bool(_view.get("wall_unlocked", false)),
			"status": str(_view.get("status", "running")),
			"reason": str(_view.get("reason", "")),
			"match_id": match_id,
		},
		"rules_state": {"players": _view.get("players", []).duplicate(true) if typeof(_view.get("players", [])) == TYPE_ARRAY else []},
	}


func get_rules_view() -> Dictionary:
	return _view.duplicate(true)


func is_awaiting_fact(player_id: int = 0) -> bool:
	if player_id > 0:
		return _awaiting.has(player_id)
	return not _awaiting.is_empty()


# --- guest replica ----------------------------------------------------------

func _guest_input_tick() -> void:
	if role != "guest" or _net == null or _input_router == null:
		return
	if not _input_router.has_method("consume"):
		return
	var frame = _input_router.consume()
	if typeof(frame) != TYPE_DICTIONARY:
		return
	if str(_net.get_phase()) != "RUNNING":
		return
	var held = frame.get("held", {})
	if typeof(held) == TYPE_DICTIONARY:
		_net.guest_send_input(held)
	var pressed = frame.get("pressed", {})
	if typeof(pressed) == TYPE_DICTIONARY:
		if bool(pressed.get("jump_strong", false)):
			_net.guest_press_jump("jump_strong")
		if bool(pressed.get("jump_short", false)):
			_net.guest_press_jump("jump_short")


static func _parse_snapshot_players(arr) -> Dictionary:
	var out: Dictionary = {}
	if typeof(arr) != TYPE_ARRAY:
		return out
	for p in arr:
		if typeof(p) != TYPE_DICTIONARY:
			continue
		out[int(p.get("id", 0))] = p.duplicate(true)
	return out


static func _parse_snapshot_by_id(arr) -> Dictionary:
	var out: Dictionary = {}
	if typeof(arr) != TYPE_ARRAY:
		return out
	for p in arr:
		if typeof(p) != TYPE_DICTIONARY:
			continue
		out[int(p.get("id", 0))] = p.duplicate(true)
	return out


func apply_snapshot(snapshot: Dictionary) -> void:
	if role != "guest" or not level_ready:
		return
	if not snapshot.has("server_tick"):
		return
	var tick := int(snapshot.get("server_tick", 0))
	var entry := {
		"tick": tick,
		"players": _parse_snapshot_players(snapshot.get("players", [])),
		"platforms": _parse_snapshot_by_id(snapshot.get("platforms", [])),
		"items": _parse_snapshot_by_id(snapshot.get("items", [])),
	}
	_snapshot_arrivals += 1
	# Late snapshot detection: arrival gap above ~2 frames counts as jitter and
	# pushes the playout delay up (never above PLAYOUT_MAX_MS).
	if _last_snapshot_recv_ms >= 0.0:
		var gap := _clock_ms - _last_snapshot_recv_ms
		if gap > 34.0:
			_late_snapshot_count += 1
			_delay_ms = minf(PLAYOUT_MAX_MS, _delay_ms + 10.0)
	_last_snapshot_recv_ms = _clock_ms
	# Keep the buffer sorted and bounded (3..10 snapshots).
	var inserted := false
	for i in _buffer.size():
		if tick < int(_buffer[i]["tick"]):
			_buffer.insert(i, entry)
			inserted = true
			break
		if tick == int(_buffer[i]["tick"]):
			_buffer[i] = entry
			inserted = true
			break
	if not inserted:
		_buffer.append(entry)
	while _buffer.size() > SNAPSHOT_BUFFER_MAX:
		_buffer.pop_front()
	while _buffer.size() > 2 and int(_buffer[0]["tick"]) < tick - SNAPSHOT_WINDOW_TICKS:
		_buffer.pop_front()
	_latest_tick = maxi(_latest_tick, tick)
	_last_applied_snapshot = snapshot.duplicate(true)
	_apply_guest_shared(snapshot)
	_apply_guest_local_player(entry)
	_apply_guest_remote_visibility(snapshot)


func _apply_guest_shared(snapshot: Dictionary) -> void:
	var shared = snapshot.get("shared_state", {})
	var rules = snapshot.get("rules_state", {})
	if typeof(shared) != TYPE_DICTIONARY:
		shared = {}
	if typeof(rules) != TYPE_DICTIONARY:
		rules = {"players": []}
	var collected_arr = snapshot.get("collected_pickups", [])
	var collected := {}
	if typeof(collected_arr) == TYPE_ARRAY:
		for cid in collected_arr:
			collected[str(cid)] = true
	for c in coins:
		if c != null and is_instance_valid(c):
			c.set_collected(collected.has("coin:%d" % int(c.pickup_id)))
	for f in fruits:
		if f != null and is_instance_valid(f):
			f.set_collected(collected.has("fruit:%d" % int(f.pickup_id)))
	for h in hearts:
		if h != null and is_instance_valid(h):
			h.set_collected(collected.has("heart:%d" % int(h.pickup_id)))
	if bool(shared.get("wall_unlocked", false)):
		unlock_wall()
	# Remember rules for visibility / HUD.
	_guest_rules.clear()
	var rp_arr = rules.get("players", [])
	if typeof(rp_arr) == TYPE_ARRAY:
		for rp in rp_arr:
			if typeof(rp) == TYPE_DICTIONARY:
				_guest_rules[int(rp.get("id", 0))] = rp
	# Throttled HUD update (10 Hz); pickups/wall above apply immediately.
	# _hud_accum_ms advances in advance_replica(); the very first snapshot
	# sees the initial large value and updates the HUD right away.
	var view := _guest_hud_view(snapshot)
	if _hud_accum_ms >= HUD_UPDATE_MS:
		_hud_accum_ms = 0.0
		if hud != null:
			hud.apply_coop_view(view, local_player_id)
	# Local elimination/at_exit signals (edge-triggered from authoritative state).
	var local_rp: Dictionary = _guest_rules.get(local_player_id, {})
	var eliminated := bool(local_rp.get("eliminated", false))
	var at_exit := bool(local_rp.get("at_exit", false))
	if eliminated and not _guest_local_hidden:
		local_eliminated.emit(local_player_id)
	if at_exit and not _last_local_at_exit:
		local_at_exit.emit(local_player_id)
	_guest_local_hidden = eliminated
	_last_local_at_exit = at_exit
	if eliminated:
		set_overlay_text("Вы выбыли до следующего уровня")
	elif at_exit:
		set_overlay_text("Ждём остальных")
	elif str(shared.get("status", "running")) == "running":
		set_overlay_text("")


func _guest_hud_view(snapshot: Dictionary) -> Dictionary:
	var shared = snapshot.get("shared_state", {})
	if typeof(shared) != TYPE_DICTIONARY:
		shared = {}
	var snap_players := _parse_snapshot_players(snapshot.get("players", []))
	var merged: Array = []
	for pid in _roster_ids_sorted():
		var rp: Dictionary = _guest_rules.get(pid, {})
		if rp.is_empty():
			continue
		var d: Dictionary = rp.duplicate(true)
		var sp: Dictionary = snap_players.get(pid, {})
		d["palette"] = str(sp.get("palette", _roster_color(pid)))
		d["label"] = str(_labels_by_id.get(pid, ""))
		merged.append(d)
	var timer_enabled := bool(shared.get("timer_enabled", false))
	var timer_ms := int(shared.get("timer_ms", 0))
	return {
		"level": int(shared.get("level", level_number)),
		"status": str(shared.get("status", "running")),
		"reason": str(shared.get("reason", "")),
		"coins": {"collected": int(shared.get("coins", 0)), "total": coins.size()},
		"fruits": {"collected": int(shared.get("fruits", 0)), "total": fruits.size()},
		"timer": {"enabled": timer_enabled, "remaining_ms": timer_ms,
			"display": _timer_display(timer_ms, timer_enabled)},
		"wall_unlocked": bool(shared.get("wall_unlocked", false)),
		"players": merged,
	}


func _roster_ids_sorted() -> Array:
	var ids: Array = []
	for entry in roster:
		ids.append(int(entry["player_id"]))
	ids.sort()
	return ids


func _roster_color(pid: int) -> String:
	for entry in roster:
		if int(entry["player_id"]) == pid:
			return str(entry["color"])
	return "orange"


func _apply_guest_local_player(entry: Dictionary) -> void:
	var pid := local_player_id
	var sp: Dictionary = entry["players"].get(pid, {})
	if sp.is_empty():
		return
	var pentry = players.get(pid, null)
	if pentry == null:
		return
	var node = pentry["node"]
	if node == null or not is_instance_valid(node):
		return
	node.position = Vector2(float(sp.get("x", node.position.x)), float(sp.get("y", node.position.y)))
	node.velocity = Vector2(float(sp.get("vx", 0.0)), float(sp.get("vy", 0.0)))
	if node.has_method("apply_network_state"):
		node.apply_network_state(sp)
	_guest_camera_pos = node.position
	_update_camera()
	if _playhead_initialized == false:
		_playhead = float(_latest_tick) - _delay_ms * TICK_HZ / 1000.0
		_playhead_initialized = true


func _apply_guest_remote_visibility(snapshot: Dictionary) -> void:
	var snap_players := _parse_snapshot_players(snapshot.get("players", []))
	for pid in players.keys():
		if pid == local_player_id:
			var rp: Dictionary = _guest_rules.get(pid, {})
			var alive_local := not rp.is_empty() and bool(rp.get("connected", false)) and not bool(rp.get("eliminated", false))
			var sp_local: Dictionary = snap_players.get(pid, {})
			if sp_local.is_empty():
				alive_local = false
			(players[pid]["node"] as Node2D).visible = alive_local
			continue
		var rp: Dictionary = _guest_rules.get(pid, {})
		var alive := not rp.is_empty() and bool(rp.get("connected", false)) and not bool(rp.get("eliminated", false))
		var sp: Dictionary = snap_players.get(pid, {})
		if sp.is_empty():
			alive = false
		(players[pid]["node"] as Node2D).visible = alive
		_guest_alive[pid] = alive


func discover_players() -> Array:
	return _roster_ids_sorted()


func _process(delta: float) -> void:
	if role == "guest" and level_ready and _active:
		advance_replica(delta * 1000.0)


func advance_replica(delta_ms: float) -> void:
	if role != "guest" or not level_ready or delta_ms <= 0.0:
		return
	_clock_ms += delta_ms
	_hud_accum_ms += delta_ms
	if _buffer.is_empty():
		return
	var newest: Dictionary = _buffer[_buffer.size() - 1]
	var newest_tick := int(newest["tick"])
	var oldest_tick := int(_buffer[0]["tick"])
	var delay_ticks := _delay_ms * TICK_HZ / 1000.0
	var span := float(newest_tick - oldest_tick)
	if not _playhead_initialized:
		_playhead = maxf(float(oldest_tick), float(newest_tick) - delay_ticks)
		_playhead_initialized = true
	if span < delay_ticks:
		# Warm-up: the buffer is not deep enough for the playout delay yet.
		# Hold the newest authoritative pose; this is not counted as underrun.
		_apply_held_pose(newest)
		_after_replica_advance(delta_ms, newest_tick)
		return
	var target := float(newest_tick) - delay_ticks
	_playhead += delta_ms * TICK_HZ / 1000.0
	var starved := false
	if _playhead < float(oldest_tick):
		# The playhead fell behind the retained window (a long stall): resync
		# forward to the playout target, never below the oldest retained
		# snapshot (otherwise it would stall forever against a growing delay).
		_playhead = maxf(target, float(oldest_tick))
		starved = true
	if _playhead >= float(newest_tick) - 0.0001:
		# No buffered snapshots ahead: hold the newest authoritative pose. The
		# playhead is clamped to the newest tick (no extrapolation) and the
		# adaptive delay grows until fresh snapshots arrive.
		_playhead = float(newest_tick)
		starved = true
		_underrun_count += 1
		_apply_held_pose(newest)
	else:
		var a: Dictionary = {}
		var b: Dictionary = {}
		for i in range(_buffer.size() - 1):
			var t0 := int(_buffer[i]["tick"])
			var t1 := int(_buffer[i + 1]["tick"])
			if float(t0) <= _playhead and _playhead <= float(t1):
				a = _buffer[i]
				b = _buffer[i + 1]
				break
		if a.is_empty() or b.is_empty():
			_underrun_count += 1
			starved = true
			_apply_held_pose(newest)
		else:
			var span_ab := float(int(b["tick"]) - int(a["tick"]))
			var alpha := 0.0 if span_ab <= 0.0 else clampf((_playhead - float(a["tick"])) / span_ab, 0.0, 1.0)
			_interpolate_entry(a, b, alpha, newest)
	if starved:
		_delay_ms = minf(PLAYOUT_MAX_MS, _delay_ms + minf(2.0, delta_ms * 0.1))
	# Adaptive delay: a shallow buffer ahead increases the delay, a deep one
	# slowly relaxes it back toward the 50 ms minimum.
	var ahead := float(newest_tick) - _playhead
	var desired := _delay_ms * TICK_HZ / 1000.0
	if ahead < 2.0 and not starved:
		_delay_ms = minf(PLAYOUT_MAX_MS, _delay_ms + delta_ms * 0.02)
	elif ahead > desired + 2.0 and _delay_ms > PLAYOUT_MIN_MS and not starved:
		_delay_ms = maxf(PLAYOUT_MIN_MS, _delay_ms - delta_ms * 0.02)
	_after_replica_advance(delta_ms, newest_tick)


func _after_replica_advance(_delta_ms: float, _newest_tick: int) -> void:
	# Throttled HUD refresh from the newest snapshot (the playout is delayed,
	# but the HUD shows the authoritative latest rules state).
	if _hud_accum_ms >= HUD_UPDATE_MS and not _last_applied_snapshot.is_empty():
		_hud_accum_ms = 0.0
		if hud != null:
			hud.apply_coop_view(_guest_hud_view(_last_applied_snapshot), local_player_id)
	if minimap != null and minimap.is_open():
		_refresh_minimap()


func _apply_held_pose(newest: Dictionary) -> void:
	# Use the newest known pose for every remote entity without extrapolation.
	_apply_remote_poses(newest["players"], newest["players"], 0.0, newest)
	# Platforms and items are shown at their newest known state as well.
	for plat in moving_platforms:
		if plat == null or not is_instance_valid(plat):
			continue
		var p = newest["platforms"].get(int(plat.platform_id), null)
		if typeof(p) == TYPE_DICTIONARY:
			plat.position = Vector2(float(p.get("x", plat.position.x)), float(p.get("y", plat.position.y)))
	for item in dynamic_items:
		if item == null or not is_instance_valid(item):
			continue
		var it = newest["items"].get(int(item.item_id), null)
		if typeof(it) == TYPE_DICTIONARY:
			item.global_position = Vector2(float(it.get("x", item.global_position.x)), float(it.get("y", item.global_position.y)))
			item.rotation = float(it.get("rot", item.rotation))


func _interpolate_entry(a: Dictionary, b: Dictionary, alpha: float, newest: Dictionary) -> void:
	_apply_remote_poses(a["players"], b["players"], alpha, newest)
	# Platforms.
	for plat in moving_platforms:
		if plat == null or not is_instance_valid(plat):
			continue
		var pid := int(plat.platform_id)
		var pa = a["platforms"].get(pid, null)
		var pb = b["platforms"].get(pid, null)
		if typeof(pa) != TYPE_DICTIONARY:
			pa = pb
		if typeof(pb) != TYPE_DICTIONARY:
			pb = pa
		if typeof(pa) != TYPE_DICTIONARY or typeof(pb) != TYPE_DICTIONARY:
			continue
		plat.position = Vector2(
			lerpf(float(pa.get("x", 0.0)), float(pb.get("x", 0.0)), alpha),
			lerpf(float(pa.get("y", 0.0)), float(pb.get("y", 0.0)), alpha))
	# Dynamic items.
	for item in dynamic_items:
		if item == null or not is_instance_valid(item):
			continue
		var iid := int(item.item_id)
		var ia = a["items"].get(iid, null)
		var ib = b["items"].get(iid, null)
		if typeof(ia) != TYPE_DICTIONARY:
			ia = ib
		if typeof(ib) != TYPE_DICTIONARY:
			ib = ia
		if typeof(ia) != TYPE_DICTIONARY or typeof(ib) != TYPE_DICTIONARY:
			continue
		item.global_position = Vector2(
			lerpf(float(ia.get("x", 0.0)), float(ib.get("x", 0.0)), alpha),
			lerpf(float(ia.get("y", 0.0)), float(ib.get("y", 0.0)), alpha))
		item.rotation = lerp_angle(float(ia.get("rot", 0.0)), float(ib.get("rot", 0.0)), alpha)


func _apply_remote_poses(players_a: Dictionary, players_b: Dictionary, alpha: float, newest: Dictionary) -> void:
	for pid in players.keys():
		if pid == local_player_id:
			continue
		var pentry = players.get(pid, null)
		if pentry == null:
			continue
		var node = pentry["node"]
		if node == null or not is_instance_valid(node):
			continue
		var pa = players_a.get(pid, null)
		var pb = players_b.get(pid, null)
		if typeof(pa) != TYPE_DICTIONARY and typeof(pb) != TYPE_DICTIONARY:
			continue
		if typeof(pa) != TYPE_DICTIONARY:
			pa = pb
		if typeof(pb) != TYPE_DICTIONARY:
			pb = pa
		if not bool(node.visible):
			continue
		node.position = Vector2(
			lerpf(float(pa.get("x", 0.0)), float(pb.get("x", 0.0)), alpha),
			lerpf(float(pa.get("y", 0.0)), float(pb.get("y", 0.0)), alpha))
		var anim_source: Dictionary = pb if alpha >= 0.5 else pa
		if node.has_method("apply_network_state"):
			node.apply_network_state(anim_source)


func _refresh_minimap() -> void:
	if minimap == null or not minimap.is_open():
		return
	var list: Array = []
	for pid in players.keys():
		var entry = players[pid]
		var node = entry["node"]
		if node == null or not is_instance_valid(node) or not node.visible:
			continue
		var color: Color = entry.get("color", Color(0.81, 0.39, 0.11, 1.0))
		list.append({"id": pid, "pos": node.position, "color": color, "alive": true})
	minimap.update_coop_players(list)


func toggle_minimap() -> void:
	if minimap == null:
		return
	minimap.set_open(not minimap.is_open())
	if minimap.is_open():
		_refresh_minimap()


func is_minimap_open() -> bool:
	return minimap != null and minimap.is_open()


func get_replica_stats() -> Dictionary:
	return {
		"delay_ms": _delay_ms,
		"underruns": _underrun_count,
		"late_snapshots": _late_snapshot_count,
		"buffer_size": _buffer.size(),
		"latest_tick": _latest_tick,
		"playhead": _playhead,
		"arrivals": _snapshot_arrivals,
	}


func get_player_node(player_id: int):
	var entry = players.get(player_id, null)
	if entry == null:
		return null
	return entry["node"]


func get_player_position(player_id: int) -> Vector2:
	var node = get_player_node(player_id)
	if node == null or not is_instance_valid(node):
		return Vector2.ZERO
	return (node as Node2D).position


func get_hud_snapshot() -> Dictionary:
	if hud != null and hud.has_method("get_snapshot"):
		return hud.get_snapshot()
	return {}


func _play_jump_sound() -> void:
	if _audio != null and _audio.has_method("play_jump"):
		_audio.play_jump()
