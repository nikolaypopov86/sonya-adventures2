extends SceneTree
# Headless world checks (owner: godot-world).
# Run: godot --headless --path godot --script res://tests/run_world_checks.gd
# Needs no Go sidecar: local fake catalog/session/input/audio are used. The fake
# catalog reads the converted JSON files in res://content directly.

const GameWorldScript = preload("res://world/game_world.gd")
const PlayerScript = preload("res://world/player.gd")
const MovingPlatformScript = preload("res://world/moving_platform.gd")
const DynamicItemScript = preload("res://world/dynamic_item.gd")
const Layers = preload("res://world/layers.gd")

const MANIFEST_PATH := "res://content/manifest.json"
const GAMEPLAY_PATH := "res://content/gameplay.json"
const TIMEOUT_SEC := 180.0
const DT := 1.0 / 60.0

var _checks := 0
var _failures := 0
var _started_ms := 0


class FakeCatalog extends RefCounted:
	var _manifest: Dictionary = {}
	var _gameplay: Dictionary = {}
	var _levels: Dictionary = {}
	var broken := false
	var corrupt_levels := false

	func _read_json(path: String):
		if path == "" or not FileAccess.file_exists(path):
			return null
		var text := FileAccess.get_file_as_string(path)
		if text == "":
			return null
		return JSON.parse_string(text)

	func load_manifest() -> Dictionary:
		if _manifest.is_empty():
			var data = _read_json(MANIFEST_PATH)
			if typeof(data) == TYPE_DICTIONARY:
				_manifest = data
		return _manifest

	func manifest() -> Dictionary:
		return load_manifest()

	func load_gameplay() -> Dictionary:
		if broken:
			return {}
		if _gameplay.is_empty():
			var data = _read_json(GAMEPLAY_PATH)
			if typeof(data) == TYPE_DICTIONARY:
				_gameplay = data
		return _gameplay

	func load_level(number: int) -> Dictionary:
		if broken:
			return {}
		if corrupt_levels:
			return {"number": number}
		if _levels.has(number):
			return _levels[number]
		var m := load_manifest()
		for entry in m.get("levels", []):
			if typeof(entry) == TYPE_DICTIONARY and int(entry.get("number", -1)) == number:
				var data = _read_json(str(entry.get("file", "")))
				if typeof(data) == TYPE_DICTIONARY:
					_levels[number] = data
					return data
				return {}
		return {}


class FakeSession extends RefCounted:
	var auto_reply := false
	var commands: Array = []
	var _pending: Array = []
	var callbacks_done := 0

	func is_idle() -> bool:
		return _pending.is_empty()

	func send_command(type: String, params: Dictionary = {}, callback: Callable = Callable()) -> void:
		var rec := {"type": type, "params": params.duplicate(true), "callback": callback}
		commands.append(rec)
		_pending.append(rec)
		if auto_reply:
			_auto_complete(rec)

	func _auto_complete(rec: Dictionary) -> void:
		var result := {"view": {"status": "running"}, "events": []}
		match str(rec["type"]):
			"pickups":
				result["accepted"] = rec["params"].duplicate(true)
			"player.fell":
				result["events"] = [{"type": "respawn"}]
			_:
				result["events"] = []
		var idx := _pending.find(rec)
		if idx >= 0:
			_pending.remove_at(idx)
			_call(rec, result, {})

	func _call(rec: Dictionary, result: Dictionary, error: Dictionary) -> void:
		callbacks_done += 1
		var cb: Callable = rec["callback"]
		if cb.is_valid():
			cb.call(result, error)

	func complete(result: Dictionary, error: Dictionary = {}) -> bool:
		if _pending.is_empty():
			return false
		var rec: Dictionary = _pending.pop_front()
		_call(rec, result, error)
		return true

	func complete_all_accepted() -> int:
		var n := 0
		while not _pending.is_empty():
			var rec: Dictionary = _pending.pop_front()
			var params: Dictionary = rec["params"]
			_call(rec, {"view": {"status": "running"}, "events": [], "accepted": params.duplicate(true)}, {})
			n += 1
		return n

	func pending_count() -> int:
		return _pending.size()

	func last_command() -> Dictionary:
		if commands.is_empty():
			return {}
		return commands[commands.size() - 1]


class FakeInput extends RefCounted:
	var held: Dictionary = {}
	var pressed: Dictionary = {}
	var consume_count := 0

	func consume() -> Dictionary:
		consume_count += 1
		var frame := {"held": held.duplicate(true), "pressed": pressed.duplicate(true)}
		pressed.clear()
		return frame

	func is_held(action: StringName) -> bool:
		return held.has(action) or held.has(String(action))

	func reset() -> void:
		pressed.clear()
		held.clear()


class FakeAudio extends RefCounted:
	var jump_count := 0

	func play_jump() -> void:
		jump_count += 1


func _init() -> void:
	_started_ms = Time.get_ticks_msec()
	_begin.call_deferred()


func _begin() -> void:
	var timer := Timer.new()
	timer.wait_time = TIMEOUT_SEC
	timer.one_shot = true
	timer.autostart = true
	timer.timeout.connect(func():
		print("FAIL: world checks hard timeout after %.0f s" % TIMEOUT_SEC)
		quit(2))
	root.add_child(timer)
	_run()


func _expect(cond: bool, message: String) -> bool:
	_checks += 1
	if not cond:
		_failures += 1
		print("FAIL: " + message)
	return cond


func _group_pass(title: String, failures_before: int) -> void:
	if _failures == failures_before:
		print("PASS: " + title)


func _running_view(level: int, lives: int = 3, max_lives: int = 7) -> Dictionary:
	return {
		"session_id": "test",
		"revision": 1,
		"status": "running",
		"reason": "",
		"level": level,
		"next_level": level + 1,
		"score": 0,
		"lives": lives,
		"max_lives": max_lives,
		"coins": {"collected": 0, "total": 0},
		"fruits": {"collected": 0, "total": 0},
		"timer": {"enabled": false, "remaining_ms": 0, "display": "--:--"},
		"wall_unlocked": false,
	}


func _waiting_view(level: int) -> Dictionary:
	var v := _running_view(level, 5, 7)
	v["status"] = "waiting_level"
	v["revision"] = 0
	return v


func _mount_world(catalog, n: int, session, input, audio, initial_view = null):
	var view: Dictionary = initial_view if typeof(initial_view) == TYPE_DICTIONARY else _waiting_view(n)
	var world = GameWorldScript.new()
	world.name = "World_%d" % n
	world.configure(catalog, n, session, input, audio, view)
	root.add_child(world)
	await process_frame
	return world


func _unmount(world) -> void:
	if not is_instance_valid(world):
		return
	var parent = world.get_parent()
	if parent != null:
		parent.remove_child(world)
	world.free()


func _free_spot(level: Dictionary, pos: Vector2, margin: float, pickups_level = null) -> bool:
	# True when the 2*margin square around pos touches no collision rect (and, when
	# pickups_level is given, no pickup rect either).
	var r := Rect2(pos - Vector2(margin, margin), Vector2(margin * 2.0, margin * 2.0))
	for rect in level.get("collision", []):
		var cr := Rect2(float(rect["x"]), float(rect["y"]), float(rect["w"]), float(rect["h"]))
		if r.intersects(cr):
			return false
	if pickups_level != null and typeof(pickups_level) == TYPE_DICTIONARY:
		var pk: Dictionary = pickups_level.get("pickups", {})
		for kind in ["coins", "fruits", "hearts"]:
			for item in pk.get(kind, []):
				var pr := Rect2(Vector2(float(item["x"]), float(item["y"])) - Vector2(8.0, 8.0), Vector2(16.0, 16.0))
				if r.intersects(pr):
					return false
	return true


func _run() -> void:
	print("== world checks ==")
	if not FileAccess.file_exists(MANIFEST_PATH) or not FileAccess.file_exists(GAMEPLAY_PATH):
		print("FAIL: converted content not found at res://content (run sonya-convert and godot --import first)")
		quit(1)
		return
	var catalog := FakeCatalog.new()
	var manifest := catalog.load_manifest()
	var gameplay := catalog.load_gameplay()
	_expect(not manifest.is_empty(), "manifest loads")
	_expect(not gameplay.is_empty(), "gameplay loads")
	var levels: Array = manifest.get("levels", [])
	_expect(levels.size() == 23, "manifest lists 23 levels (got %d)" % levels.size())
	if levels.is_empty() or gameplay.is_empty():
		print("FAIL: world checks cannot continue without content")
		quit(1)
		return

	await _test_all_levels(catalog, manifest)
	await _test_player_controller(gameplay)
	await _test_wall(catalog)
	await _test_moving_platform(catalog)
	await _test_moving_platform_in_world(catalog)
	await _test_hud_minimap(catalog)
	await _test_facts(catalog)
	await _test_gating_and_input(catalog)
	await _test_dynamic_item_push(catalog)
	await _test_detach_reattach(catalog)
	await _test_build_failure()

	print("== world checks finished: %d assertions, %d failures, %.1f s ==" % [_checks, _failures, (Time.get_ticks_msec() - _started_ms) / 1000.0])
	quit(1 if _failures > 0 else 0)


# ---------------------------------------------------------------------------
# 1. All 23 levels
# ---------------------------------------------------------------------------

func _test_all_levels(catalog, manifest: Dictionary) -> void:
	var f0 := _failures
	var levels: Array = manifest.get("levels", [])
	var host := Node2D.new()
	host.name = "AllLevelsHost"
	root.add_child(host)
	var total_coins := 0
	var total_fruits := 0
	var total_hearts := 0
	var total_dyn := 0
	var total_platforms := 0
	var moving_platforms := 0

	for entry in levels:
		var n := int(entry.get("number", 0))
		var lvl: Dictionary = catalog.load_level(n)
		if not _expect(not lvl.is_empty(), "level %d JSON loads" % n):
			continue
		var session := FakeSession.new()
		session.auto_reply = true
		var input := FakeInput.new()
		var audio := FakeAudio.new()
		var world = GameWorldScript.new()
		world.name = "World_%d" % n
		var failed_msgs: Array = []
		world.build_failed.connect(func(message): failed_msgs.append(message))
		world.configure(catalog, n, session, input, audio, _waiting_view(n))
		host.add_child(world)
		await process_frame
		await process_frame
		var ok: bool = world.is_level_ready()
		var fail_suffix := "" if failed_msgs.is_empty() else " [" + "; ".join(failed_msgs) + "]"
		if not _expect(ok, "level %d builds without build_failed%s" % [n, fail_suffix]):
			_unmount(world)
			continue

		# --- pickups counts vs JSON and manifest ---
		var lc: int = lvl["pickups"]["coins"].size()
		var lf: int = lvl["pickups"]["fruits"].size()
		var lh: int = lvl["pickups"]["hearts"].size()
		var counts: Dictionary = world.get_pickup_counts()
		_expect(world.coins.size() == lc and int(counts["coins"]) == lc, "level %d coins: %d nodes, remaining %d, JSON %d" % [n, world.coins.size(), int(counts["coins"]), lc])
		_expect(world.fruits.size() == lf and int(counts["fruits"]) == lf, "level %d fruits: %d nodes, remaining %d, JSON %d" % [n, world.fruits.size(), int(counts["fruits"]), lf])
		_expect(world.hearts.size() == lh and int(counts["hearts"]) == lh, "level %d hearts: %d nodes, remaining %d, JSON %d" % [n, world.hearts.size(), int(counts["hearts"]), lh])
		_expect(lc == int(entry.get("coins_total", -1)) and lf == int(entry.get("fruits_total", -1)) and lh == int(entry.get("hearts_total", -1)), "level %d pickup counts match manifest totals" % n)
		total_coins += lc
		total_fruits += lf
		total_hearts += lh

		# --- player ---
		var sp := Vector2(float(lvl["spawn"]["x"]), float(lvl["spawn"]["y"]))
		var p = world.player
		_expect(p != null and p is CharacterBody2D, "level %d has a CharacterBody2D player" % n)
		if p != null:
			_expect(p.position.distance_to(sp) < 0.001, "level %d spawn matches JSON (expected %.3f,%.3f, got %.3f,%.3f)" % [n, sp.x, sp.y, p.position.x, p.position.y])
			_expect(p.collision_layer == Layers.PLAYER and p.collision_mask == Layers.PLAYER_MASK, "level %d player layers: layer=%d mask=%d" % [n, p.collision_layer, p.collision_mask])
			_expect(p.get_node_or_null("BodyShape") != null and p.get_node_or_null("Sprite") != null, "level %d player has BodyShape and Sprite children" % n)
			var sprite = p.get_node_or_null("Sprite")
			_expect(sprite != null and sprite.texture != null and is_equal_approx(sprite.scale.x, float(gameplay_player_scale(catalog))), "level %d player sprite scale from gameplay JSON" % n)
		_expect(world.camera != null and world.camera.zoom.is_equal_approx(Vector2(3, 3)), "level %d camera zoom 3x" % n)
		_expect(world.hud != null and world.minimap != null, "level %d HUD and minimap are children of the world" % n)
		_expect(world.minimap != null and world.hud != null and world.minimap.layer < world.hud.layer, "level %d minimap layer below HUD layer" % n)
		if world.minimap != null:
			_expect(world.minimap.is_open() == false and world.minimap.visible == false, "level %d minimap hidden by default" % n)
			var mm_w: float = world.minimap.minimap_size.x
			var mm_h: float = world.minimap.minimap_size.y
			var exp_w := 432.0
			var exp_h := float(int(exp_w * float(lvl["height_px"]) / float(lvl["width_px"])))
			_expect(is_equal_approx(mm_w, exp_w) and absf(mm_h - exp_h) <= 1.001, "level %d minimap size 432x%d (got %.1fx%.1f)" % [n, int(exp_h), mm_w, mm_h])
			_expect(world.minimap.map_rect.texture != null, "level %d minimap texture loaded" % n)
			_expect(world.minimap.map_rect.stretch_mode == TextureRect.STRETCH_SCALE, "level %d minimap uses STRETCH_SCALE" % n)
			_expect(absf(world.minimap.minimap_position.x + mm_w - 1440.0) < 0.001 and absf(world.minimap.minimap_position.y - 120.0) < 0.001, "level %d minimap at top-right, 120 px from the top (%.1f, %.1f)" % [n, world.minimap.minimap_position.x, world.minimap.minimap_position.y])
			_expect(world.minimap.platform_markers.size() == world.moving_platforms.size(), "level %d minimap has one marker per moving platform" % n)
			_expect(world.minimap.border.color.is_equal_approx(Color(0, 0, 0, 1)), "level %d minimap has black border" % n)

		# --- collision bodies ---
		var per_class := {}
		for rect in lvl["collision"]:
			var cls := str(rect.get("class", "solid"))
			per_class[cls] = int(per_class.get(cls, 0)) + 1
		var static_bodies := 0
		for cls in ["solid", "edge", "ice", "sand"]:
			var count := int(per_class.get(cls, 0))
			if count > 0:
				_expect(world.collision_bodies.has(cls) and world.collision_bodies[cls] is StaticBody2D, "level %d has StaticBody2D for collision class %s" % [n, cls])
				if world.collision_bodies.has(cls):
					var body = world.collision_bodies[cls]
					_expect(body.get_child_count() == count, "level %d class %s has %d polygon shapes (got %d)" % [n, cls, count, body.get_child_count()])
					var polygons_ok := true
					for child in body.get_children():
						if not (child is CollisionShape2D) or not (child.shape is ConvexPolygonShape2D):
							polygons_ok = false
							break
					_expect(polygons_ok, "level %d class %s colliders are visible-pixel ConvexPolygonShape2D shapes" % [n, cls])
					var exp_layer := Layers.WORLD_STATIC
					if cls == "ice":
						exp_layer = Layers.ICE
					elif cls == "sand":
						exp_layer = Layers.SAND
					_expect(body.collision_layer == exp_layer and body.collision_mask == 0, "level %d class %s layer=%d mask=%d" % [n, cls, body.collision_layer, body.collision_mask])
					static_bodies += 1
			else:
				_expect(not world.collision_bodies.has(cls), "level %d has no %s body when collision has none" % [n, cls])
		_expect(static_bodies > 0, "level %d has static collision bodies" % n)
		var wall_rects := int(per_class.get("lvl_wall", 0))
		_expect((world.wall_body != null) == (wall_rects > 0), "level %d wall body presence matches collision data" % n)
		if world.wall_body != null:
			_expect(world.wall_body.collision_layer == Layers.LVL_WALL and world.wall_body.collision_mask == 0, "level %d wall body on lvl_wall layer" % n)
			_expect(world.wall_body.get_child_count() == wall_rects, "level %d wall shapes %d (got %d)" % [n, wall_rects, world.wall_body.get_child_count()])
			var wall_polygons_ok := true
			for child in world.wall_body.get_children():
				if not (child is CollisionShape2D) or not (child.shape is ConvexPolygonShape2D):
					wall_polygons_ok = false
			_expect(wall_polygons_ok, "level %d wall colliders are visible-pixel polygons" % n)
			_expect(world.wall_layer != null, "level %d has baked Lvl Wall render layer" % n)

		# --- render layers ---
		var rl: Array = lvl["render_layers"]
		_expect(world.render_layer_sprites.size() == rl.size(), "level %d render layers: %d sprites for %d entries" % [n, world.render_layer_sprites.size(), rl.size()])
		var fg_order := -1
		var max_regular := -1
		for i in world.render_layer_sprites.size():
			var spr = world.render_layer_sprites[i]
			var er: Dictionary = rl[i]
			var order := int(er.get("order", 0))
			if spr.z_index != order:
				_expect(false, "level %d render layer %d z_index %d != order %d" % [n, i, spr.z_index, order])
			if not (spr is Sprite2D) or spr.texture == null or spr.centered:
				_expect(false, "level %d render layer %d is a Sprite2D with texture, not centered" % [n, i])
			var tint = er.get("tint", [255, 255, 255, 255])
			var exp_a := (float(tint[3]) / 255.0 if typeof(tint) == TYPE_ARRAY and tint.size() >= 4 else 1.0) * float(er.get("opacity", 1.0))
			if absf(spr.modulate.a - exp_a) > 0.001:
				_expect(false, "level %d render layer %d alpha %.3f != %.3f" % [n, i, spr.modulate.a, exp_a])
			if str(er.get("name", "")) == "Foreground":
				fg_order = order
			else:
				max_regular = maxi(max_regular, order)
		if p != null:
			var pz: int = int(p.z_index)
			if fg_order >= 0:
				_expect(pz < fg_order and pz >= max_regular, "level %d player z=%d between regular layers (max %d) and Foreground (%d)" % [n, pz, max_regular, fg_order])
			else:
				_expect(pz > max_regular, "level %d player z=%d above layers (no Foreground)" % [n, pz])

		# --- moving platforms ---
		var mp_json: Array = lvl["moving_platforms"]
		_expect(world.moving_platforms.size() == mp_json.size(), "level %d moving platforms count %d (JSON %d)" % [n, world.moving_platforms.size(), mp_json.size()])
		total_platforms += mp_json.size()
		for i in world.moving_platforms.size():
			var mp = world.moving_platforms[i]
			var mj: Dictionary = mp_json[i]
			if not (mp is AnimatableBody2D):
				_expect(false, "level %d moving platform %d is not AnimatableBody2D" % [n, i])
				continue
			if mp.collision_layer != Layers.MOVING_PLATFORM or mp.collision_mask != 0:
				_expect(false, "level %d platform %d layer/mask mismatch (%d/%d)" % [n, i, mp.collision_layer, mp.collision_mask])
			if mp.sync_to_physics != true:
				_expect(false, "level %d platform %d sync_to_physics is disabled" % [n, i])
			if mp.position.distance_to(Vector2(float(mj["x"]), float(mj["y"]))) > 0.001:
				_expect(false, "level %d platform %d position mismatch" % [n, i])
			var mp_shape = mp.get_node_or_null("PlatformShape")
			if mp_shape == null or not (mp_shape.shape is ConvexPolygonShape2D):
				_expect(false, "level %d platform %d collider is not the visible tile polygon" % [n, i])
			var exp_static: bool = bool(mj.get("static", float(mj["vx"]) == 0.0 and float(mj["vy"]) == 0.0))
			if mp.is_static != exp_static:
				_expect(false, "level %d platform %d static flag mismatch" % [n, i])
			if not exp_static:
				moving_platforms += 1
				if not mp.velocity.is_equal_approx(Vector2(float(mj["vx"]), float(mj["vy"]))):
					_expect(false, "level %d platform %d velocity mismatch" % [n, i])
			var b: Dictionary = mp.bounds
			var bj: Dictionary = mj.get("bounds", {})
			for key in ["left", "right", "top", "bottom"]:
				var exp_b = bj.get(key, null)
				if exp_b == null:
					if b[key] != null:
						_expect(false, "level %d platform %d bound %s should be null" % [n, i, key])
				else:
					if b[key] == null or absf(float(b[key]) - float(exp_b)) > 0.001:
						_expect(false, "level %d platform %d bound %s mismatch" % [n, i, key])

		# --- dynamic items ---
		var di_json: Array = lvl["dynamic_items"]
		_expect(world.dynamic_items.size() == di_json.size(), "level %d dynamic items count %d (JSON %d)" % [n, world.dynamic_items.size(), di_json.size()])
		total_dyn += di_json.size()
		for i in world.dynamic_items.size():
			var di = world.dynamic_items[i]
			if not (di is RigidBody2D):
				_expect(false, "level %d dynamic item %d is not RigidBody2D" % [n, i])
				continue
			if di.collision_layer != Layers.DYNAMIC_ITEM or di.collision_mask != Layers.DYNAMIC_ITEM_MASK:
				_expect(false, "level %d dynamic item %d layer/mask mismatch (%d/%d)" % [n, i, di.collision_layer, di.collision_mask])
			if di.freeze != true or di.is_simulated():
				_expect(false, "level %d dynamic item %d should be frozen while status is waiting_level" % [n, i])
			if absf(di.gravity_scale - 1.0) > 0.001:
				_expect(false, "level %d dynamic item %d gravity_scale != 1" % [n, i])
			var di_shape = di.get_node_or_null("ItemShape")
			if di_shape == null or not (di_shape.shape is ConvexPolygonShape2D):
				_expect(false, "level %d dynamic item %d collider is not the visible tile polygon" % [n, i])
			if di.physics_material_override == null or absf(di.physics_material_override.friction - float(catalog.load_gameplay()["physics"]["friction_item"])) > 0.001:
				_expect(false, "level %d dynamic item %d friction mismatch" % [n, i])

		# --- pickup nodes ---
		for kind in ["coins", "fruits", "hearts"]:
			for pk in world.get(kind):
				if not (pk is Area2D):
					_expect(false, "level %d %s pickup is not Area2D" % [n, kind])
					continue
				if pk.collision_layer != Layers.PICKUPS or pk.collision_mask != 0:
					_expect(false, "level %d %s pickup layers mismatch" % [n, kind])
				if not pk.visible or pk.collected:
					_expect(false, "level %d %s pickup not visible/collected at build" % [n, kind])
				if pk.get_sprite() == null or pk.get_sprite().texture == null:
					_expect(false, "level %d %s pickup has no sprite texture" % [n, kind])

		print("PASS: level %d built (coins %d, fruits %d, hearts %d, platforms %d, dynamic items %d)" % [n, lc, lf, lh, mp_json.size(), di_json.size()])
		_unmount(world)

	_expect(total_coins == 2294 and total_fruits == 646 and total_hearts == 48, "pickup totals: coins %d fruits %d hearts %d (expected 2294/646/48)" % [total_coins, total_fruits, total_hearts])
	_expect(total_platforms == 37 and moving_platforms == 14, "moving platforms total %d with nonzero velocity %d (expected 37/14)" % [total_platforms, moving_platforms])
	_expect(total_dyn == 280, "dynamic item cells total %d (expected 280)" % total_dyn)
	root.remove_child(host)
	host.free()
	_group_pass("all 23 levels: structure, counts, spawn, layers, bodies, platforms, dynamic items, pickups", f0)


func gameplay_player_scale(_catalog) -> float:
	var gp: Dictionary = _catalog.load_gameplay()
	return float(gp.get("player", {}).get("visual_scale", 0.8666666666666667))


# ---------------------------------------------------------------------------
# 2. Player controller (unit level, simple floor scene)
# ---------------------------------------------------------------------------

## Static body with a single convex polygon (absolute points) on the given layer.
func _make_polygon(host: Node2D, points: Array, layer: int) -> StaticBody2D:
	var body := StaticBody2D.new()
	body.collision_layer = layer
	body.collision_mask = 0
	var shape := ConvexPolygonShape2D.new()
	shape.set_point_cloud(PackedVector2Array(points))
	var cs := CollisionShape2D.new()
	cs.shape = shape
	cs.position = Vector2.ZERO
	body.add_child(cs)
	host.add_child(body)
	return body


func _make_floor(host: Node2D, center: Vector2, size: Vector2, layer: int) -> StaticBody2D:
	var body := StaticBody2D.new()
	body.collision_layer = layer
	body.collision_mask = 0
	var cs := CollisionShape2D.new()
	var rect := RectangleShape2D.new()
	rect.size = size
	cs.shape = rect
	cs.position = center
	body.add_child(cs)
	host.add_child(body)
	return body


# Source (Arcade/Pymunk) jump model measured on the Python original: the impulse
# speed (strong 900 px/s, short 128.5714 px/s) moves the body during the jump tick
# itself; from the next tick on the vertical speed is capped to max_vertical and
# gravity is applied. Expected apex = v0*dt + sum(clamped upward speeds)*dt.
func _expected_jump_apex(v0: float, gravity: float, max_v: float, dt: float) -> float:
	var apex := v0 * dt
	var up := minf(v0 - gravity * dt, max_v)
	while up > 0.0:
		apex += up * dt
		up = minf(up - gravity * dt, max_v)
	return apex


func _test_player_controller(gameplay: Dictionary) -> void:
	var f0 := _failures
	var ph: Dictionary = gameplay["physics"]
	var pl: Dictionary = gameplay["player"]
	var gravity := float(ph["gravity"])
	var max_h := float(ph["max_horizontal_speed"])
	var max_v := float(ph["max_vertical_speed"])
	var body_size := float(pl["body_size"])
	var floor_top := 500.0

	var host := Node2D.new()
	host.name = "PlayerTestHost"
	root.add_child(host)
	# normal solid floor: x in [-700, 1300] at y from 500 to 516
	_make_floor(host, Vector2(300, floor_top + 8.0), Vector2(2000, 16), Layers.WORLD_STATIC)
	# ice floor: x in [1300, 1900]
	_make_floor(host, Vector2(1600, floor_top + 8.0), Vector2(600, 16), Layers.ICE)
	# sand floor: x in [1900, 2500]
	_make_floor(host, Vector2(2200, floor_top + 8.0), Vector2(600, 16), Layers.SAND)
	# low ceiling obstacles: 16, 24 and 32 px gaps above the floor
	_make_floor(host, Vector2(900, floor_top - 16.0 - 8.0), Vector2(64, 16), Layers.WORLD_STATIC)
	_make_floor(host, Vector2(975, floor_top - 24.0 - 8.0), Vector2(64, 16), Layers.WORLD_STATIC)
	_make_floor(host, Vector2(1050, floor_top - 32.0 - 8.0), Vector2(64, 16), Layers.WORLD_STATIC)
	# vertical wall on the floor at x = 1200 (for the facing/jitter regression)
	_make_floor(host, Vector2(1200, floor_top - 40.0), Vector2(16, 80), Layers.WORLD_STATIC)
	# thin visible platform (16x9: y 450..459). A full-cell collider would also
	# occupy the transparent rows 459..464 below it; the cat must be able to jump
	# up to the visible underside at y=459 without hitting an invisible edge.
	_make_polygon(host, [Vector2(692, 450), Vector2(708, 450), Vector2(708, 459), Vector2(692, 459)], Layers.WORLD_STATIC)

	var p = PlayerScript.new()
	p.name = "PlayerTest"
	_expect(p.configure(gameplay, Vector2(200, floor_top - body_size - 0.05)), "player.configure loads idle/walk textures: %s" % p.config_error)
	_expect(p.get_node_or_null("BodyShape") != null and p.get_node_or_null("Sprite") != null, "player has BodyShape and Sprite children")
	_expect(p.collision_layer == Layers.PLAYER and p.collision_mask == Layers.PLAYER_MASK, "player collision layer/mask match contract")
	var shape: CollisionShape2D = p.get_node("BodyShape")
	_expect(shape.shape is ConvexPolygonShape2D and shape.position == Vector2.ZERO, "player collider is a visible-pixel ConvexPolygonShape2D at the frame centre")
	var idle_local: Rect2 = Rect2(p.get_body_rect().position - p.position, p.get_body_rect().size)
	_expect(absf(idle_local.size.y - body_size) < 0.01 and absf(idle_local.position.y) < 0.01, "idle collider follows the visible cat vertically (top %.3f, height %.3f)" % [idle_local.position.y, idle_local.size.y])
	_expect(idle_local.size.x > 10.0 and idle_local.size.x < body_size + 3.0, "idle collider width follows the visible cat (%.3f px)" % idle_local.size.x)
	_expect(p.get_node("Sprite").texture != null, "player starts with an idle texture")
	_expect(p.get_node("Sprite").scale.x > 0.5 and p.get_node("Sprite").texture.get_size().x >= 32.0 and p.get_node("Sprite").scale.x < 1.0, "player sprite uses the 32x32 cat frame scaled to native units")
	host.add_child(p)
	await physics_frame
	await physics_frame

	# settle
	for i in 10:
		p.tick(DT, {})
	_expect(p.on_floor, "player settles on the solid floor")
	_expect(p.floor_material == "normal", "floor material on solid = normal")
	_expect(absf(p.velocity.y) < 0.001, "vertical velocity reset on floor (no gravity accumulation)")
	# The visible cat occupies the lower half of the 32x32 frame: its feet (frame
	# bottom) must rest on the tile surface, not half a tile inside it.
	var frame_half := 16.0 * float(pl["visual_scale"])
	_expect(absf(p.position.y + frame_half - floor_top) < 0.1, "visible cat feet rest on the tile surface (feet %.3f, floor %.1f)" % [p.position.y + frame_half, floor_top])
	_expect(absf(p.get_body_rect().end.y - floor_top) < 0.1, "collider bottom rests on the floor surface (%.3f vs %.1f)" % [p.get_body_rect().end.y, floor_top])
	_expect(p.get_body_rect().position.x <= p.position.x and p.get_body_rect().end.x >= p.position.x, "player collider covers the visible cat horizontally around the frame centre")

	# --- strong jump ---
	var start_y: float = p.position.y
	var jumped: bool = p.tick(DT, {"jump_strong": true}, {"jump_strong": true})
	_expect(jumped, "tick returns true when a strong jump starts")
	_expect(p.jump_count == 1, "jump_count increments once per jump")
	_expect(p.velocity.y < 0.0, "jump gives upward velocity (vy=%.3f)" % p.velocity.y)
	var first_tick_rise: float = start_y - p.position.y
	var expected_first_tick := float(ph["jump_impulse_strong"]) * DT
	_expect(absf(first_tick_rise - expected_first_tick) < 0.25, "strong jump uses the full impulse speed on the jump tick (rise %.3f px, expected %.3f px)" % [first_tick_rise, expected_first_tick])
	_expect(absf(p.velocity.y + max_v) < 0.01, "vertical speed is capped to -max_vertical right after the jump tick (vy=%.3f)" % p.velocity.y)
	# The displayed jump frame (walk0) is shorter than the idle frame: the collider
	# must switch to its visible hit box, not keep the taller idle polygon.
	var walk0: Array = pl.get("hitboxes", {}).get("walk", [])[0]
	var walk0_top := 1.0e9
	var walk0_bottom := -1.0e9
	for pt in walk0:
		walk0_top = minf(walk0_top, float(pt[1]))
		walk0_bottom = maxf(walk0_bottom, float(pt[1]))
	var jump_local: Rect2 = Rect2(p.get_body_rect().position - p.position, p.get_body_rect().size)
	_expect(absf(jump_local.position.y - walk0_top * float(pl["visual_scale"])) < 0.02, "jump frame collider follows the visible jump pose: top %.3f px (expected %.3f)" % [jump_local.position.y, walk0_top * float(pl["visual_scale"])])
	_expect(absf(jump_local.size.y - (walk0_bottom - walk0_top) * float(pl["visual_scale"])) < 0.02, "jump frame collider height %.3f px matches the visible jump pose" % jump_local.size.y)
	_expect(jump_local.position.y > idle_local.position.y, "jump-frame collider top is below the idle-frame top (no invisible head room)")
	var min_y := start_y
	var landed := false
	for i in 180:
		var j: bool = p.tick(DT, {})
		if j:
			_expect(false, "jump should not retrigger without input")
			break
		min_y = minf(min_y, p.position.y)
		if p.on_floor and i > 2:
			landed = true
			break
	var apex := start_y - min_y
	var expected_apex := _expected_jump_apex(float(ph["jump_impulse_strong"]), gravity, max_v, DT)
	_expect(absf(apex - expected_apex) < 1.0, "strong jump apex %.2f px matches the source impulse/clamp model %.2f px" % [apex, expected_apex])
	_expect(absf(apex - 38.75) < 1.0, "strong jump apex matches the measured Python/Arcade baseline (%.2f vs 38.75 px)" % apex)
	_expect(landed, "player lands after a strong jump")

	# --- short jump (lower than strong) ---
	for i in 5:
		p.tick(DT, {})
	var start_y2: float = p.position.y
	_expect(p.tick(DT, {"jump_short": true}, {"jump_short": true}), "tick returns true when a short jump starts")
	var min_y2 := start_y2
	for i in 180:
		p.tick(DT, {})
		min_y2 = minf(min_y2, p.position.y)
		if p.on_floor and i > 2:
			break
	var apex_short := start_y2 - min_y2
	var expected_short := _expected_jump_apex(float(ph["jump_impulse_short"]), gravity, max_v, DT)
	_expect(absf(apex_short - expected_short) < 1.0, "short jump apex %.2f px matches the source model %.2f px" % [apex_short, expected_short])
	_expect(absf(apex_short - 17.62) < 0.6, "short jump apex matches the measured Python/Arcade baseline (%.2f vs 17.62 px)" % apex_short)
	_expect(apex_short < apex, "short jump apex (%.2f) is lower than strong jump apex (%.2f)" % [apex_short, apex])

	# --- both jump actions pressed: strong wins ---
	for i in 5:
		p.tick(DT, {})
	var both_rise_before: float = p.position.y
	p.tick(DT, {"jump_strong": true, "jump_short": true}, {"jump_strong": true, "jump_short": true})
	_expect(absf((both_rise_before - p.position.y) - float(ph["jump_impulse_strong"]) * DT) < 0.25, "both pressed on the same tick: the strong impulse drives the jump tick")
	_expect(absf(p.velocity.y + max_v) < 0.01, "both pressed: strong jump wins and is capped to -max_vertical after the jump tick (vy=%.3f)" % p.velocity.y)
	for i in 120:
		p.tick(DT, {})
		if p.on_floor:
			break

	# --- holding jump does NOT auto-repeat: a fresh press is required ---
	for i in 5:
		p.tick(DT, {})
	var first_press: bool = p.tick(DT, {"jump_strong": true}, {"jump_strong": true})
	_expect(first_press and p.on_floor == false, "a fresh jump press starts exactly one jump")
	var repeats: int = 0
	for i in 240:
		if p.tick(DT, {"jump_strong": true}):  # held only, no new press edge
			repeats += 1
	_expect(repeats == 0, "holding jump does not retrigger on landing (repeats=%d)" % repeats)
	_expect(p.on_floor, "player stays on the floor while jump is held after landing")
	var second_press: bool = p.tick(DT, {"jump_strong": true}, {"jump_strong": true})
	_expect(second_press, "a fresh press after landing jumps again")
	for i in 120:
		p.tick(DT, {})
		if p.on_floor and i > 2:
			break
	for i in 5:
		p.tick(DT, {})

	# --- horizontal acceleration and clamp ---
	for i in 60:
		p.tick(DT, {"move_right": true})
	_expect(absf(p.velocity.x - max_h) < 0.01, "horizontal speed reaches max %.4f (got %.4f)" % [max_h, p.velocity.x])
	_expect(absf(p.velocity.x) <= max_h + 0.0001, "horizontal speed never exceeds max")
	_expect(p.facing == 1 and p.get_node("Sprite").flip_h == false, "moving right faces right, sprite not flipped")
	# acceleration time check: vmax/accel ~ 0.0575s; after 4 ticks it should be at max
	for i in 30:
		p.tick(DT, {"move_left": true})
	_expect(p.velocity.x < 0.0 and absf(p.velocity.x) <= max_h + 0.0001, "moving left clamps at -max (vx=%.4f)" % p.velocity.x)
	_expect(p.facing == -1 and p.get_node("Sprite").flip_h == true, "moving left flips the sprite")
	# braking with no input on normal floor
	var v_before: float = absf(p.velocity.x)
	p.tick(DT, {})
	var v_after: float = absf(p.velocity.x)
	var expected_brake := float(ph["friction_wall"]) * gravity * DT
	_expect(v_after < v_before, "releasing input on solid floor brakes")
	_expect(absf((v_before - v_after) - expected_brake) < 0.02, "normal floor brake per tick %.3f near friction*gravity*dt %.3f" % [v_before - v_after, expected_brake])
	# in-air no input keeps vx
	p.position = Vector2(200, 300)
	p.velocity = Vector2(30.0, 0.0)
	p.on_floor = false
	p.tick(DT, {})
	_expect(absf(p.velocity.x - 30.0) < 0.001, "airborne without input keeps vx (%.3f)" % p.velocity.x)
	# vertical speed clamp
	p.velocity = Vector2(0.0, max_v - 1.0)
	p.on_floor = false
	p.tick(DT, {})
	_expect(p.velocity.y <= max_v + 0.001, "falling speed is clamped to max_vertical (%.3f)" % p.velocity.y)

	# --- animation: rising walk0, falling walk1, idle cycles ---
	var walk_tex_0 = load("res://assets/tilesets/cat/cat_walk0.png")
	var walk_tex_1 = load("res://assets/tilesets/cat/cat_walk1.png")
	p.position = Vector2(200, 300)
	p.velocity = Vector2.ZERO
	p.on_floor = false
	p.tick(DT, {})
	# Source/Pymunk tick order: the first airborne tick from rest moves with the
	# previous velocity (0), gravity is applied after the move, so the falling
	# animation appears on the following tick.
	p.tick(DT, {})
	var spr = p.get_node("Sprite")
	if walk_tex_0 != null and walk_tex_1 != null:
		_expect(spr.texture == walk_tex_1, "falling animation uses walk1 frame")
	else:
		_expect(false, "walk textures load from res://assets/tilesets/cat")
	p.velocity = Vector2(0.0, -60.0)
	p.tick(DT, {})
	if walk_tex_0 != null:
		_expect(spr.texture == walk_tex_0, "rising animation uses walk0 frame")

	# --- ice floor: material detection and low friction ---
	for i in 5:
		p.tick(DT, {})
	p.position = Vector2(1450.0, floor_top - body_size - 0.05)
	p.velocity = Vector2.ZERO
	p.on_floor = false
	for i in 12:
		p.tick(DT, {})
	_expect(p.on_floor, "player settles on the ice floor")
	_expect(p.floor_material == "ice", "ice floor material detected from slide collisions (got %s)" % p.floor_material)
	for i in 60:
		p.tick(DT, {"move_right": true})
	var iv_before: float = absf(p.velocity.x)
	p.tick(DT, {})
	var iv_after: float = absf(p.velocity.x)
	var expected_ice_brake := float(ph["friction_ice"]) * gravity * DT
	_expect(absf((iv_before - iv_after) - expected_ice_brake) < 0.02, "ice brake per tick %.3f near %.3f" % [iv_before - iv_after, expected_ice_brake])
	_expect(absf((iv_before - iv_after) - expected_ice_brake) < absf((v_before - v_after) - expected_brake) + 0.5, "ice coasts longer than normal floor")

	# --- sand floor ---
	p.position = Vector2(2050.0, floor_top - body_size - 0.05)
	p.velocity = Vector2.ZERO
	p.on_floor = false
	for i in 12:
		p.tick(DT, {})
	_expect(p.on_floor, "player settles on the sand floor")
	_expect(p.floor_material == "sand", "sand floor material detected from slide collisions (got %s)" % p.floor_material)
	for i in 60:
		p.tick(DT, {"move_right": true})
	var sv_before: float = absf(p.velocity.x)
	p.tick(DT, {})
	var sv_after: float = absf(p.velocity.x)
	var expected_sand_brake := float(ph["friction_sand"]) * gravity * DT
	_expect(absf((sv_before - sv_after) - expected_sand_brake) < 0.02, "sand brake per tick %.3f near %.3f" % [sv_before - sv_after, expected_sand_brake])

	# --- thin visible platform: jump under a 16x9 tile whose cell is 16x16 ---
	p.position = Vector2(700.0, floor_top - body_size - 0.05)
	p.velocity = Vector2.ZERO
	p.on_floor = false
	for i in 15:
		p.tick(DT, {})
	_expect(p.on_floor, "thin platform test: player settles on the floor underneath")
	var thin_start_y: float = p.position.y
	var thin_min_y := thin_start_y
	var thin_jumps := 0
	for i in 90:
		var press_t := {"jump_strong": true} if i == 0 else {}
		if p.tick(DT, {"jump_strong": true}, press_t):
			thin_jumps += 1
		thin_min_y = minf(thin_min_y, p.position.y)
	_expect(thin_jumps == 1, "thin platform test: one jump (got %d)" % thin_jumps)
	var thin_apex := thin_start_y - thin_min_y
	# Visible underside at y = 459; the transparent rows 459..464 of the old full
	# cell would have stopped the cat ~7 px earlier (apex ~23.6 px). With the
	# visible-polygon collider the cat rises until its visible head reaches 459.
	_expect(thin_apex > 27.5, "thin platform: cat rises to the visible underside, not the invisible cell edge (apex %.2f px, full-cell limit would be ~23.6)" % thin_apex)
	_expect(thin_apex < 33.0, "thin platform: visible underside still stops the jump (apex %.2f px, visible limit ~30.6)" % thin_apex)
	_expect(p.on_floor, "thin platform test: player lands back on the floor")
	for i in 5:
		p.tick(DT, {})

	# --- low ceilings (16, 24, 32 px gaps): jump once, bump the visible head, no
	# twitching while the animation hit box switches between frames ---
	var jump_top_px: float = walk0_top * float(pl["visual_scale"])
	for case in [
		{"x": 900.0, "gap": 16.0},
		{"x": 975.0, "gap": 24.0},
		{"x": 1050.0, "gap": 32.0},
	]:
		var gap_x := float(case["x"])
		var gap := float(case["gap"])
		var ceiling_bottom := floor_top - gap
		p.position = Vector2(gap_x, floor_top - body_size - 0.05)
		p.velocity = Vector2.ZERO
		p.on_floor = false
		for i in 15:
			p.tick(DT, {})
		_expect(p.on_floor, "low-ceiling %.0fpx: player settles on the floor under the obstacle" % gap)
		var jumps_before_ceiling: int = p.jump_count
		var start_y3: float = p.position.y
		var min_y3 := start_y3
		var ceiling_jumps := 0
		var prev_y3 := start_y3
		var prev_dy3 := 0.0
		var ceiling_kicks := 0
		var overlap3 := 0
		for i in 120:
			var press3 := {"jump_strong": true} if i == 0 else {}
			if p.tick(DT, {"jump_strong": true}, press3):
				ceiling_jumps += 1
			min_y3 = minf(min_y3, p.position.y)
			var dy3: float = p.position.y - prev_y3
			prev_y3 = p.position.y
			if not p.on_floor:
				# A depenetration push shows up as a sudden increase of the fall
				# step (normal gravity adds only g*dt^2 ~ 0.139 px per tick) or as
				# a large first falling step right after hitting the ceiling.
				if dy3 > 0.0 and prev_dy3 > 0.0 and dy3 - prev_dy3 > 0.2:
					ceiling_kicks += 1
				if dy3 > 0.3 and prev_dy3 < -0.02:
					ceiling_kicks += 1
				if p.get_body_rect().position.y < ceiling_bottom - 0.2:
					overlap3 += 1
			prev_dy3 = dy3
		_expect(ceiling_jumps == 1 and p.jump_count == jumps_before_ceiling + 1, "low-ceiling %.0fpx: holding jump starts exactly one jump (got %d)" % [gap, ceiling_jumps])
		_expect(p.on_floor, "low-ceiling %.0fpx: player lands and stays stable under the obstacle" % gap)
		# During the rise the visible jump pose (walk0) has its top `walk0_top` texture
		# pixels below the frame centre, so the frame centre may pass the ceiling
		# bottom by that amount; the collider top must stop at the obstacle.
		_expect(min_y3 + jump_top_px >= ceiling_bottom - 0.2, "low-ceiling %.0fpx: the visible cat head stops at the obstacle (collider top %.2f, ceiling bottom %.1f)" % [gap, min_y3 + jump_top_px, ceiling_bottom])
		_expect(ceiling_kicks == 0, "low-ceiling %.0fpx: no depenetration kick while the animation hit box changes (kicks=%d)" % [gap, ceiling_kicks])
		_expect(overlap3 == 0, "low-ceiling %.0fpx: collider never grows into the ceiling (overlap ticks=%d)" % [gap, overlap3])
		if gap >= 32.0:
			_expect(start_y3 - min_y3 > 12.0, "low-ceiling %.0fpx: the cat still rises through the visible free space (apex %.2f px)" % [gap, start_y3 - min_y3])
		# no residual movement after landing
		var stable_y: float = p.position.y
		var stable := true
		for i in 20:
			p.tick(DT, {})
			if absf(p.position.y - stable_y) > 0.001:
				stable = false
		_expect(stable, "low-ceiling %.0fpx: player is motionless after landing (no residual jitter)" % gap)
		for i in 5:
			p.tick(DT, {})

	# --- pushing into a wall: facing follows input, the collider must not shove the
	# cat back when animation frames change (regression for the flip-flop bug) ---
	p.position = Vector2(1160.0, floor_top - body_size - 0.05)
	p.velocity = Vector2.ZERO
	p.on_floor = false
	for i in 15:
		p.tick(DT, {})
	_expect(p.on_floor, "wall test: player settles on the floor before the wall")
	var wall_flips := 0
	var last_facing_wall: int = p.facing
	var backs := 0
	var prev_wx: float = p.position.x
	var reached_wall := false
	for i in 150:
		p.tick(DT, {"move_right": true})
		var wdx: float = p.position.x - prev_wx
		prev_wx = p.position.x
		if i > 60 and wdx < -0.05:
			backs += 1
		if p.facing != last_facing_wall:
			wall_flips += 1
			last_facing_wall = p.facing
		if i == 60:
			reached_wall = wdx <= 0.02
	_expect(reached_wall, "wall test: the player reaches the wall and is blocked")
	_expect(wall_flips == 0 and p.facing == 1, "pushing right into a wall keeps facing right (flips=%d)" % wall_flips)
	_expect(backs == 0, "pushing into a wall never shoves the cat backwards (backs=%d)" % backs)
	# jumping while still holding right against the wall keeps the direction
	var wall_jump_flips := 0
	last_facing_wall = p.facing
	for i in 80:
		var press_w := {"jump_strong": true} if i == 0 else {}
		p.tick(DT, {"move_right": true, "jump_strong": true}, press_w)
		if p.facing != last_facing_wall:
			wall_jump_flips += 1
			last_facing_wall = p.facing
	_expect(wall_jump_flips == 0 and p.facing == 1, "jumping while pushing into a wall keeps facing right")
	_expect(p.on_floor, "wall test: player lands after jumping at the wall")
	# releasing the input keeps facing; pressing left flips exactly once (input-driven)
	for i in 10:
		p.tick(DT, {})
	_expect(p.facing == 1 and p.get_node("Sprite").flip_h == false, "facing stays right after releasing the input")
	var turn_flips := 0
	last_facing_wall = p.facing
	for i in 10:
		p.tick(DT, {"move_left": true})
		if p.facing != last_facing_wall:
			turn_flips += 1
			last_facing_wall = p.facing
	_expect(turn_flips == 1 and p.facing == -1 and p.get_node("Sprite").flip_h == true, "pressing left turns the cat left exactly once (flips=%d)" % turn_flips)

	# --- respawn ---
	p.respawn(Vector2(123.0, 45.0))
	_expect(p.position == Vector2(123.0, 45.0) and p.velocity == Vector2.ZERO and p.on_floor == false, "respawn resets position/velocity/floor state")

	root.remove_child(host)
	host.free()
	_group_pass("player controller: jump apex, short jump, clamps, friction on normal/ice/sand, animation, respawn", f0)


# ---------------------------------------------------------------------------
# 3. Wall unlock
# ---------------------------------------------------------------------------

func _test_wall(catalog) -> void:
	var f0 := _failures
	var session := FakeSession.new()
	session.auto_reply = true
	var world = await _mount_world(catalog, 1, session, FakeInput.new(), FakeAudio.new())
	_expect(world.wall_body != null and world.wall_layer != null, "level 1 has wall body and wall render layer")
	_expect(world.is_wall_unlocked() == false, "wall starts locked")
	_expect(world.wall_layer.visible == true, "wall render layer visible before unlock")
	var enabled_before := 0
	if world.wall_body != null:
		for child in world.wall_body.get_children():
			if child is CollisionShape2D and not child.disabled:
				enabled_before += 1
	_expect(enabled_before > 0, "wall has enabled collision shapes before unlock")
	world.unlock_wall()
	_expect(world.is_wall_unlocked(), "unlock_wall sets the unlocked flag")
	_expect(world.wall_layer.visible == false, "unlock_wall hides the baked Lvl Wall layer")
	var all_disabled := true
	if world.wall_body != null:
		for child in world.wall_body.get_children():
			if child is CollisionShape2D and not child.disabled:
				all_disabled = false
	_expect(all_disabled, "unlock_wall disables all wall collision shapes")
	_expect(world.wall_body.collision_layer == 0 and world.wall_body.collision_mask == 0, "unlock_wall clears wall collision layer/mask")
	world.unlock_wall()
	_expect(world.is_wall_unlocked(), "unlock_wall is idempotent")
	_unmount(world)

	# unlocked via view flag
	var w2 = await _mount_world(catalog, 1, FakeSession.new(), FakeInput.new(), FakeAudio.new())
	var v := _running_view(1, 3, 7)
	v["wall_unlocked"] = true
	w2.apply_view(v)
	_expect(w2.is_wall_unlocked() and w2.wall_layer.visible == false, "apply_view with wall_unlocked=true unlocks the wall")
	_unmount(w2)

	# unlocked/respawn via apply_events
	var w3 = await _mount_world(catalog, 1, FakeSession.new(), FakeInput.new(), FakeAudio.new())
	if w3.player != null:
		w3.player.position = Vector2(100, 100)
	w3.apply_events([{"type": "respawn"}, {"type": "unlock_wall"}])
	var lvl1: Dictionary = catalog.load_level(1)
	var sp := Vector2(float(lvl1["spawn"]["x"]), float(lvl1["spawn"]["y"]))
	if w3.player != null:
		_expect(w3.player.position.distance_to(sp) < 0.001, "apply_events respawn returns player to spawn")
		_expect(w3.player.velocity == Vector2.ZERO, "respawn zeroes player velocity")
	_expect(w3.is_wall_unlocked() and w3.wall_layer.visible == false, "apply_events unlock_wall unlocks the wall")
	_unmount(w3)
	_group_pass("wall unlock: hides baked layer, disables separate collision body, view/event paths, idempotent", f0)


# ---------------------------------------------------------------------------
# 4. Moving platform reversal
# ---------------------------------------------------------------------------

func _test_moving_platform(catalog) -> void:
	var f0 := _failures
	var lvl: Dictionary = catalog.load_level(2)
	var mps: Array = lvl.get("moving_platforms", [])
	var chosen := -1
	for i in mps.size():
		var m: Dictionary = mps[i]
		if float(m.get("vy", 0.0)) != 0.0 or float(m.get("vx", 0.0)) != 0.0:
			chosen = i
			break
	_expect(chosen >= 0, "map 2 has a nonzero-velocity moving platform")
	if chosen < 0:
		return
	var data: Dictionary = (mps[chosen] as Dictionary).duplicate(true)
	var mp = MovingPlatformScript.new()
	_expect(mp.configure(data), "map 2 platform configures from JSON")
	_expect(mp is AnimatableBody2D and mp.sync_to_physics, "platform is AnimatableBody2D with sync_to_physics")
	_expect(mp.collision_layer == Layers.MOVING_PLATFORM and mp.collision_mask == 0, "platform collision layer = moving_platform, mask 0")
	var start_v: Vector2 = mp.velocity
	var bounds: Dictionary = mp.bounds
	_expect(start_v.length() > 0.0, "chosen platform moves (v=%s)" % str(start_v))
	var prev_v: Vector2 = mp.velocity
	var flips_x := 0
	var flips_y := 0
	var in_bounds := true
	var overshoot_x := absf(start_v.x) * DT + 0.01
	var overshoot_y := absf(start_v.y) * DT + 0.01
	var vx_abs := absf(start_v.x)
	var vy_abs := absf(start_v.y)
	for i in 60 * 30:
		mp.tick(DT)
		if mp.velocity.x * prev_v.x < 0.0:
			flips_x += 1
		if mp.velocity.y * prev_v.y < 0.0:
			flips_y += 1
		prev_v = mp.velocity
		if absf(mp.velocity.x) > vx_abs + 0.001 or absf(mp.velocity.y) > vy_abs + 0.001:
			_expect(false, "platform speed magnitude changed")
			break
		var half: Vector2 = mp.size * 0.5
		if bounds["top"] != null and mp.position.y - half.y < float(bounds["top"]) - overshoot_y:
			in_bounds = false
		if bounds["bottom"] != null and mp.position.y + half.y > float(bounds["bottom"]) + overshoot_y:
			in_bounds = false
		if bounds["left"] != null and mp.position.x - half.x < float(bounds["left"]) - overshoot_x:
			in_bounds = false
		if bounds["right"] != null and mp.position.x + half.x > float(bounds["right"]) + overshoot_x:
			in_bounds = false
	_expect(in_bounds, "platform edges stay within bounds (overshoot <= one tick of travel)")
	if vy_abs > 0.0 and bounds["top"] != null and bounds["bottom"] != null:
		_expect(flips_y >= 2, "vertical platform reverses at top and bottom bounds (%d sign flips)" % flips_y)
	if vx_abs > 0.0 and bounds["left"] != null and bounds["right"] != null:
		_expect(flips_x >= 2, "horizontal platform reverses at left and right bounds (%d sign flips)" % flips_x)
	_expect(flips_x + flips_y >= 1 and mp.reversals >= 1, "platform reversed at least once (reversals=%d)" % mp.reversals)

	# static entry (if any) never moves
	for i in mps.size():
		var m: Dictionary = mps[i]
		if bool(m.get("static", float(m.get("vx", 0.0)) == 0.0 and float(m.get("vy", 0.0)) == 0.0)):
			var st = MovingPlatformScript.new()
			_expect(st.configure(m) and st.is_static, "static moving-platform entry configures as static")
			var pos0: Vector2 = st.position
			for k in 120:
				st.tick(DT)
			_expect(st.position == pos0, "static platform does not move")
			st.free()
			break

	# map_2 top-edge fact from the contract (top 368, bottom 456, vy -40)
	if lvl.get("number", 0) == 2:
		var found_contract := false
		for m in mps:
			if float(m.get("vy", 0.0)) == -40.0:
				found_contract = true
				var bd: Dictionary = m.get("bounds", {})
				_expect(bd.get("top", null) != null and absf(float(bd["top"]) - 368.0) < 0.001, "map 2 vy=-40 platform bounds.top = 368")
				_expect(bd.get("bottom", null) != null and absf(float(bd["bottom"]) - 456.0) < 0.001, "map 2 vy=-40 platform bounds.bottom = 456")
		_expect(found_contract, "map 2 has the vy=-40 platform")
	mp.free()
	_group_pass("moving platform: AnimatableBody2D, bounds reversal for 30 s simulated, static entries frozen", f0)


func _test_moving_platform_in_world(catalog) -> void:
	var f0 := _failures
	var session := FakeSession.new()
	session.auto_reply = true
	var world = await _mount_world(catalog, 2, session, FakeInput.new(), FakeAudio.new(), _running_view(2, 3, 7))
	if not world.is_level_ready():
		return
	var moved_platforms: Array = []
	for mp in world.moving_platforms:
		if not mp.is_static:
			moved_platforms.append({"node": mp, "start": mp.position, "start_v": mp.velocity})
	_expect(moved_platforms.size() > 0, "map 2 has a moving platform in the world")
	for i in 40:
		await physics_frame
	for entry in moved_platforms:
		var node = entry["node"]
		var start_pos: Vector2 = entry["start"]
		_expect(node.position.distance_to(start_pos) > 1.0, "world physics ticks move the AnimatableBody2D platform (moved %.2f px in 40 ticks)" % node.position.distance_to(start_pos))
		var half: Vector2 = node.size * 0.5
		var b: Dictionary = node.bounds
		if b["top"] != null and b["bottom"] != null and absf(entry["start_v"].y) > 0.0:
			var ok_y: bool = (node.position.y - half.y) >= float(b["top"]) - absf(entry["start_v"].y) * DT - 0.02 and (node.position.y + half.y) <= float(b["bottom"]) + absf(entry["start_v"].y) * DT + 0.02
			_expect(ok_y, "in-world platform stays within its Y bounds")
	# paused view freezes platform movement
	world.apply_view({"status": "paused"})
	var pos_paused: Vector2 = moved_platforms[0]["node"].position
	for i in 20:
		await physics_frame
	_expect(moved_platforms[0]["node"].position.distance_to(pos_paused) < 0.001, "platforms stop moving while the view status is paused")
	_unmount(world)
	_group_pass("moving platform in world: physics ticks move it, paused view freezes it", f0)


# ---------------------------------------------------------------------------
# 5. HUD and minimap
# ---------------------------------------------------------------------------

func _test_hud_minimap(catalog) -> void:
	var f0 := _failures
	var input := FakeInput.new()
	var world = await _mount_world(catalog, 1, FakeSession.new(), input, FakeAudio.new())
	var view := {
		"session_id": "test", "revision": 3, "status": "paused", "reason": "",
		"level": 1, "next_level": 2, "score": 123, "lives": 3, "max_lives": 7,
		"coins": {"collected": 2, "total": 63},
		"fruits": {"collected": 1, "total": 17},
		"timer": {"enabled": true, "remaining_ms": 272000, "display": "04:32"},
		"wall_unlocked": false,
	}
	world.apply_view(view)
	var snap: Dictionary = world.get_hud_snapshot()
	_expect(int(snap.get("score", -1)) == 123 and int(snap.get("lives", -1)) == 3 and int(snap.get("level", -1)) == 1, "HUD snapshot score/lives/level: %s" % str(snap))
	_expect(int(snap.get("coins_collected", -1)) == 2 and int(snap.get("coins_total", -1)) == 63, "HUD snapshot coins 2/63")
	_expect(int(snap.get("fruits_collected", -1)) == 1 and int(snap.get("fruits_total", -1)) == 17, "HUD snapshot fruits 1/17")
	_expect(str(snap.get("timer_text", "")) == "04:32", "HUD snapshot timer text 04:32")
	for key in ["score", "lives", "level", "coins_collected", "coins_total", "fruits_collected", "fruits_total", "timer_text"]:
		_expect(snap.has(key), "HUD snapshot has key '%s'" % key)

	var hud = world.hud
	_expect(hud.score_label.text == "Score: 123", "HUD score label text is 'Score: 123' (got '%s')" % hud.score_label.text)
	_expect(hud.coins_label.text == "2/63", "HUD coins label text is '2/63' (got '%s')" % hud.coins_label.text)
	_expect(hud.level_label.text == "Lvl: 1", "HUD level label text is 'Lvl: 1' (got '%s')" % hud.level_label.text)
	_expect(hud.timer_label.text == "04:32", "HUD timer label text is '04:32' (got '%s')" % hud.timer_label.text)
	_expect(hud.fruits_label.text == "1/17", "HUD fruits label text is '1/17' (got '%s')" % hud.fruits_label.text)
	var visible_hearts := 0
	for icon in hud.heart_icons:
		if icon.visible:
			visible_hearts += 1
	_expect(visible_hearts == 3, "HUD shows 3 heart icons for lives=3 (got %d)" % visible_hearts)
	_expect(hud.heart_icons.size() == 7, "HUD has 7 heart icon slots (max_lives)")
	_expect(hud.coin_icon.texture != null and hud.fruit_icon.texture != null and hud.heart_icons.size() > 0 and hud.heart_icons[0].texture != null \
		and hud.coin_icon.size.is_equal_approx(Vector2(40.0, 40.0)) and hud.fruit_icon.size.is_equal_approx(Vector2(44.0, 44.0)) \
		and hud.root.get_node_or_null("Caption_МОНЕТЫ") == null and hud.root.get_node_or_null("Caption_ФРУКТЫ") == null,
		"HUD uses larger 40/44 px texture coin/fruit icons and has no coin/fruit captions")
	_expect(hud.root.size.is_equal_approx(Vector2(1440, 960)), "HUD logical Control size is 1440x960")
	var score_plate := hud.root.get_node("ScorePlate") as Panel
	var level_plate := hud.root.get_node("LevelPlate") as Panel
	var timer_plate := hud.root.get_node("TimerPlate") as Panel
	var hearts_plate := hud.root.get_node("HeartsPlate") as Panel
	var coins_plate := hud.root.get_node("CoinsPlate") as Panel
	var fruits_plate := hud.root.get_node("FruitsPlate") as Panel
	_expect(score_plate.position.is_equal_approx(Vector2(342.0, 22.0)) and score_plate.size.is_equal_approx(Vector2(260.0, 68.0)) \
		and hud.score_label.position.x == 366.0 and hud.score_label.size.x == 212.0,
		"HUD score plate moved to x=342; its label sits 24 px inside the plate")
	_expect(hud.coins_label.position.x == 102.0 and hud.fruits_label.position.x == 102.0 \
		and hud.coins_label.position.x - (hud.coin_icon.position.x + hud.coin_icon.size.x) >= 20.0 \
		and hud.fruits_label.position.x - (hud.fruit_icon.position.x + hud.fruit_icon.size.x) >= 20.0,
		"HUD coin/fruit counts sit 20+ px after their larger icons in both resource plates")
	_expect(level_plate.position.x == 618.0 and level_plate.size.x == 170.0 \
		and hud.level_label.position.x + hud.level_label.size.x * 0.5 == 703.0,
		"HUD level plate starts 16 px after score and is centred at x = 703")
	_expect(timer_plate.position.x == 804.0 and timer_plate.size.x == 190.0 \
		and hud.timer_label.position.x + hud.timer_label.size.x * 0.5 == 899.0,
		"HUD timer starts 16 px after level and is centred at x = 899")
	_expect(hud.coin_icon.position.is_equal_approx(Vector2(40.0, 36.0)) and hud.fruit_icon.position.is_equal_approx(Vector2(38.0, 114.0)),
		"HUD coin/fruit icons (40/44 px) are vertically centred in 220x68 resource plates")
	_expect(hud.score_label.position.y == 22.0 and hud.score_label.size.y == 68.0 \
		and hud.level_label.position.y == 22.0 and hud.level_label.size.y == 68.0 \
		and hud.timer_label.position.y == 22.0 and hud.timer_label.size.y == 68.0 \
		and hud.score_label.vertical_alignment == VERTICAL_ALIGNMENT_CENTER,
		"HUD top-row labels fill their plates and centre vertically")
	_expect(coins_plate.size.is_equal_approx(Vector2(220.0, 68.0)) and coins_plate.position.is_equal_approx(Vector2(12.0, 22.0)) \
		and fruits_plate.size.is_equal_approx(Vector2(220.0, 68.0)) and fruits_plate.position.is_equal_approx(Vector2(12.0, 102.0)) \
		and hud.fruits_label.position.y == 102.0 and hud.fruits_label.size.y == 68.0,
		"HUD resource plates are 220x68 with a 12 px vertical gap; fruit label is vertically centred")
	_expect(hud.heart_icons.size() == 7 and hud.heart_icons[0].size.is_equal_approx(Vector2(42.0, 42.0)) \
		and hud.heart_icons[1].size.is_equal_approx(Vector2(42.0, 42.0)) \
		and absf(hud.heart_icons[0].position.x - hud.heart_icons[1].position.x - 44.0) < 0.01,
		"HUD heart icons enlarged 1.5x to 42 px with 44 px spacing")
	_expect(hearts_plate.position.is_equal_approx(Vector2(1280.0, 22.0)) and hearts_plate.size.is_equal_approx(Vector2(156.0, 68.0)) \
		and absf(hud.heart_icons[0].position.y + 21.0 - 56.0) < 0.01 \
		and hud.heart_icons[0].position.x + 42.0 <= hearts_plate.position.x + hearts_plate.size.x \
		and hud.heart_icons[2].position.x >= hearts_plate.position.x + 20.0 \
		and hud.heart_icons[3].position.x < hearts_plate.position.x,
		"HUD hearts plate shrinks to 156x68 for 3 visible hearts and keeps its right edge pinned at x=1436")
	var hud_coin_style := coins_plate.get_theme_stylebox("panel") as StyleBoxFlat
	_expect(absf(hud.get_panel_opacity() - 0.92) < 0.001 \
		and hud_coin_style != null and absf(hud_coin_style.bg_color.a - 0.92) < 0.001,
		"HUD plate backgrounds start at 0.92 opacity")
	hud.set_panel_opacity(0.75)
	var hud_coin_style_low := coins_plate.get_theme_stylebox("panel") as StyleBoxFlat
	var hud_score_style_low := score_plate.get_theme_stylebox("panel") as StyleBoxFlat
	_expect(absf(hud.get_panel_opacity() - 0.75) < 0.001 \
		and absf(hud_coin_style_low.bg_color.a - 0.75) < 0.001 and absf(hud_score_style_low.bg_color.a - 0.75) < 0.001,
		"HUD.set_panel_opacity changes every solo plate background together")
	hud.set_panel_opacity(0.0)
	_expect(absf(hud.get_panel_opacity() - 0.2) < 0.001, "HUD panel opacity clamps to the readable 0.2 floor")
	hud.set_panel_opacity(0.92)

	# Dynamic hearts plate: width follows the visible heart count, the right
	# edge stays fixed, and zero hearts hide the plate.
	var view_one: Dictionary = view.duplicate(true)
	view_one["lives"] = 1
	world.apply_view(view_one)
	_expect(hearts_plate.visible and hearts_plate.size.is_equal_approx(Vector2(68.0, 68.0)) \
		and absf(hearts_plate.position.x - 1368.0) < 0.01 \
		and absf(hearts_plate.position.x + hearts_plate.size.x - 1436.0) < 0.01 \
		and hud.heart_icons[0].visible and not hud.heart_icons[1].visible,
		"HUD hearts plate shrinks to 68x68 for one heart and keeps its right edge at x=1436")
	var view_five: Dictionary = view_one.duplicate(true)
	view_five["lives"] = 5
	world.apply_view(view_five)
	_expect(hearts_plate.visible and hearts_plate.size.is_equal_approx(Vector2(244.0, 68.0)) \
		and absf(hearts_plate.position.x - 1192.0) < 0.01 \
		and hud.heart_icons[4].visible and not hud.heart_icons[5].visible,
		"HUD hearts plate follows five hearts (244x68, x=1192)")
	world.apply_view(view)
	_expect(hearts_plate.size.is_equal_approx(Vector2(156.0, 68.0)) and absf(hearts_plate.position.x - 1280.0) < 0.01,
		"HUD hearts plate returns to 156x68 for three hearts")
	var before: int = hud.update_count
	world.apply_view(view)
	_expect(hud.update_count == before, "HUD does not refresh when the view snapshot is unchanged")
	_expect(int(world.get_hud_snapshot().get("score", 0)) == 123, "HUD snapshot unchanged after duplicate view")
	var view2: Dictionary = view.duplicate(true)
	view2["score"] = 173
	view2["lives"] = 7
	world.apply_view(view2)
	_expect(hud.update_count == before + 1, "HUD refreshes exactly once when the view changes")
	_expect(hud.score_label.text == "Score: 173", "HUD score label updated to 173")
	visible_hearts = 0
	for icon in hud.heart_icons:
		if icon.visible:
			visible_hearts += 1
	_expect(visible_hearts == 7, "HUD caps heart icons at 7 (got %d)" % visible_hearts)
	_expect(hearts_plate.visible and hearts_plate.size.is_equal_approx(Vector2(332.0, 68.0)) \
		and hearts_plate.position.is_equal_approx(Vector2(1104.0, 22.0)) \
		and absf((hearts_plate.position.x - (timer_plate.position.x + timer_plate.size.x)) - (score_plate.position.x - (coins_plate.position.x + coins_plate.size.x))) < 0.01,
		"HUD hearts plate grows to 332x68 at 7 hearts and restores symmetric outer gaps (110 px)")
	var view3: Dictionary = view2.duplicate(true)
	view3["lives"] = 0
	world.apply_view(view3)
	visible_hearts = 0
	for icon in hud.heart_icons:
		if icon.visible:
			visible_hearts += 1
	_expect(visible_hearts == 0 and not hearts_plate.visible, "HUD hides all hearts and the hearts plate at lives=0")

	# --- minimap ---
	var mm = world.minimap
	_expect(mm.is_open() == false and mm.visible == false, "minimap hidden by default")
	var lvl: Dictionary = catalog.load_level(1)
	var map_w := float(lvl["width_px"])
	var map_h := float(lvl["height_px"])
	var mm_w: float = mm.minimap_size.x
	var mm_h: float = mm.minimap_size.y
	_expect(mm.map_rect.texture != null and mm.has_texture(), "minimap has baked texture")
	_expect(mm.map_rect.stretch_mode == TextureRect.STRETCH_SCALE and mm.map_rect.expand_mode == TextureRect.EXPAND_IGNORE_SIZE, "minimap TextureRect uses STRETCH_SCALE")
	_expect(mm.border.color.is_equal_approx(Color(0, 0, 0, 1)) and mm.border.size.x > mm_w and mm.border.size.y > mm_h, "minimap has black border around the map")
	_expect(absf(mm.get_panel_opacity() - 0.92) < 0.001 \
		and mm._frame_style != null and absf(mm._frame_style.bg_color.a - 0.92) < 0.001,
		"minimap frame shares the 0.92 default HUD opacity")
	mm.set_panel_opacity(0.65)
	_expect(absf(mm.get_panel_opacity() - 0.65) < 0.001 \
		and absf(mm._frame_style.bg_color.a - 0.65) < 0.001,
		"minimap.set_panel_opacity updates the frame background")
	world.set_hud_opacity(0.6)
	_expect(absf(hud.get_panel_opacity() - 0.6) < 0.001 and absf(mm.get_panel_opacity() - 0.6) < 0.001,
		"GameWorld.set_hud_opacity forwards opacity to HUD and minimap")
	world.set_hud_opacity(0.92)
	mm.set_open(true)
	_expect(mm.is_open() and mm.visible, "minimap set_open(true) shows it")
	var target := Vector2(map_w * 0.25, map_h * 0.75)
	mm.update_player(target)
	var exp_marker: Vector2 = mm.minimap_position + Vector2(target.x / map_w * mm_w, target.y / map_h * mm_h) - Vector2(2, 2)
	_expect(mm.player_marker.position.distance_to(exp_marker) < 0.01, "minimap player marker maps world -> minimap coordinates")
	_expect(mm.player_marker.color.is_equal_approx(Color(1, 0, 1, 1)) and mm.player_marker.size.is_equal_approx(Vector2(4, 4)), "minimap player marker is magenta 4x4")
	_expect(mm.player_marker.color == Color(1, 0, 1, 1), "minimap marker color comes from ui.minimap.marker_color")
	# platform markers follow platforms
	if world.moving_platforms.size() > 0 and mm.platform_markers.size() > 0:
		var plat = world.moving_platforms[0]
		mm.update_platforms(world.moving_platforms)
		var exp_plat: Vector2 = mm.minimap_position + Vector2(plat.position.x / map_w * mm_w, plat.position.y / map_h * mm_h) - Vector2(2, 2)
		_expect(mm.platform_markers[0].position.distance_to(exp_plat) < 0.01, "minimap platform marker matches its platform position")
		# update_platforms maps whatever positions the platform objects have
		var fake_plat := Node2D.new()
		fake_plat.position = Vector2(map_w * 0.25, map_h * 0.75)
		mm.update_platforms([fake_plat])
		var exp_fake: Vector2 = mm.minimap_position + Vector2(map_w * 0.25 / map_w * mm_w, map_h * 0.75 / map_h * mm_h) - Vector2(2, 2)
		_expect(mm.platform_markers[0].position.distance_to(exp_fake) < 0.01, "minimap platform marker follows updated platform positions")
		fake_plat.free()
		mm.update_platforms(world.moving_platforms)
	_expect(mm.layer < hud.layer, "minimap CanvasLayer is below the HUD CanvasLayer")
	mm.set_open(false)
	_expect(mm.is_open() == false and mm.visible == false, "minimap set_open(false) hides it")

	# toggle via input edge
	input.pressed = {&"toggle_map": true}
	await physics_frame
	await physics_frame
	_expect(world.minimap.is_open() == true, "toggle_map pressed opens the minimap")
	await physics_frame
	await physics_frame
	_expect(world.minimap.is_open() == true, "toggle_map edge is consumed once (minimap stays open)")
	input.pressed = {&"toggle_map": true}
	await physics_frame
	await physics_frame
	_expect(world.minimap.is_open() == false, "toggle_map pressed again closes the minimap")
	_unmount(world)
	_group_pass("HUD snapshot/labels/icons/update gating and minimap size, texture, marker, toggle", f0)


# ---------------------------------------------------------------------------
# 6. Fact flow with fake session: pickups, hearts, fall/respawn, exit
# ---------------------------------------------------------------------------

func _test_facts(catalog) -> void:
	var f0 := _failures
	var lvl: Dictionary = catalog.load_level(1)
	var total_coins: int = lvl["pickups"]["coins"].size()
	var total_hearts: int = lvl["pickups"]["hearts"].size()
	var spawn := Vector2(float(lvl["spawn"]["x"]), float(lvl["spawn"]["y"]))

	# ---------------- coin pickup ----------------
	var session := FakeSession.new()
	var input := FakeInput.new()
	var world = await _mount_world(catalog, 1, session, input, FakeAudio.new())
	_expect(world.is_level_ready() and not world.is_awaiting_fact(), "world ready and idle before facts")
	if not world.is_level_ready():
		return
	# Find a coin in open space.
	var coin_pos := Vector2.ZERO
	var found_coin := false
	for c in lvl["pickups"]["coins"]:
		var pos := Vector2(float(c["x"]), float(c["y"]))
		if _free_spot(lvl, pos, 9.0, null):
			coin_pos = pos
			found_coin = true
			break
	_expect(found_coin, "found a coin in open space for the pickup test")
	if found_coin:
		world.player.position = coin_pos
		world.player.velocity = Vector2.ZERO
		world.apply_view(_running_view(1, 3, 7))
		await physics_frame
		await physics_frame
		var n_cmds: int = session.commands.size()
		_expect(n_cmds >= 1 and str(session.last_command().get("type", "")) == "pickups", "overlapping a coin sends a 'pickups' command (commands=%d)" % n_cmds)
		var params: Dictionary = session.last_command().get("params", {})
		var sent_coins := int(params.get("coins", 0))
		_expect(sent_coins >= 1 and int(params.get("fruits", 0)) == 0 and int(params.get("hearts", 0)) == 0, "pickups params counts: %s" % str(params))
		_expect(world.is_awaiting_fact(), "world awaits the pickups reply (one fact in flight)")
		await physics_frame
		await physics_frame
		_expect(session.commands.size() == n_cmds, "no second fact is sent while a pickups command is in flight")
		var counts: Dictionary = world.get_pickup_counts()
		_expect(int(counts["coins"]) == total_coins - sent_coins, "collected coins removed immediately: remaining %d = %d - %d" % [int(counts["coins"]), total_coins, sent_coins])
		var hidden := 0
		for c in world.coins:
			if not c.visible and c.collected:
				hidden += 1
		_expect(hidden == sent_coins, "collected coin nodes are hidden and flagged")
		# reply with accepted counts
		var reply := {"view": _running_view(1, 3, 7), "events": [], "accepted": {"coins": sent_coins, "fruits": 0, "hearts": 0}}
		_expect(session.complete(reply), "pickups command completed by fake session")
		_expect(not world.is_awaiting_fact(), "awaiting cleared after successful pickups reply")
		_expect(int(world.get_pickup_counts()["coins"]) == total_coins - sent_coins, "accepted coins stay removed")
		# move the player away so nothing else is collected during later checks
		world.player.position = spawn
		world.player.velocity = Vector2.ZERO
		session.complete_all_accepted()
		await physics_frame
		await physics_frame

		# ---------------- fall -> respawn ----------------
		session.complete_all_accepted()
		world.player.position = Vector2(100.0, float(lvl["fall_y"]) + 20.0)
		world.player.velocity = Vector2.ZERO
		await physics_frame
		await physics_frame
		_expect(str(session.last_command().get("type", "")) == "player.fell", "falling below fall_y sends 'player.fell' (got '%s')" % str(session.last_command().get("type", "")))
		_expect(world.is_awaiting_fact(), "world awaits the fell reply")
		var fell_reply := {"view": _running_view(1, 2, 7), "events": [{"type": "respawn"}]}
		_expect(session.complete(fell_reply), "fell command completed with respawn event")
		_expect(world.player.position.distance_to(spawn) < 0.001, "respawn event teleports the player to spawn (got %s)" % str(world.player.position))
		_expect(world.player.velocity == Vector2.ZERO, "respawn event zeroes velocity")
		_expect(not world.is_awaiting_fact(), "awaiting cleared after fell reply")
		await physics_frame
		await physics_frame

		# ---------------- exit ----------------
		session.complete_all_accepted()
		var n_before_exit: int = session.commands.size()
		world.player.position = Vector2(float(lvl["end_x"]) + 20.0, spawn.y)
		world.player.velocity = Vector2.ZERO
		await physics_frame
		await physics_frame
		_expect(session.commands.size() == n_before_exit + 1 and str(session.last_command().get("type", "")) == "exit.reached", "crossing end_x sends 'exit.reached' (got '%s')" % str(session.last_command().get("type", "")))
		_expect(world.is_awaiting_fact(), "world awaits exit.reached replacement")
		var exit_reply := {"view": _waiting_view(2), "events": [{"type": "load_level", "level": 2}]}
		session.complete(exit_reply)
		await physics_frame
		await physics_frame
		await physics_frame
		_expect(world.is_awaiting_fact(), "after a successful exit.reached the world keeps awaiting (no more facts)")
		_expect(session.commands.size() == n_before_exit + 1, "no facts after successful exit.reached (commands %d == %d)" % [session.commands.size(), n_before_exit + 1])
	else:
		_unmount(world)
		return
	_unmount(world)
	print("PASS: coin pickup fact -> accepted; one fact in flight; fall -> respawn; exit -> awaiting replacement")

	# ---------------- hearts: full lives, accepted, surplus restore ----------------
	var session_h := FakeSession.new()
	var wh = await _mount_world(catalog, 1, session_h, FakeInput.new(), FakeAudio.new())
	if wh.is_level_ready() and wh.hearts.size() > 0:
		var heart_node = wh.hearts[0]
		var heart_pos: Vector2 = heart_node.home
		# full lives: heart must not be collected
		var before_full: int = int(wh.get_pickup_counts()["hearts"])
		wh.player.position = heart_pos
		wh.player.velocity = Vector2.ZERO
		wh.apply_view(_running_view(1, 7, 7))
		await physics_frame
		await physics_frame
		var hearts_sent_full := 0
		for rec in session_h.commands:
			if str(rec["type"]) == "pickups":
				hearts_sent_full += int(rec["params"].get("hearts", 0))
		_expect(hearts_sent_full == 0, "at max lives no heart is sent in pickups (sent %d)" % hearts_sent_full)
		_expect(int(wh.get_pickup_counts()["hearts"]) == before_full and not heart_node.collected and heart_node.visible, "at max lives the heart stays on the map")
		session_h.complete_all_accepted()
		wh.player.position = spawn
		wh.player.velocity = Vector2.ZERO
		await physics_frame
		await physics_frame
		session_h.complete_all_accepted()

		# lives below max: heart collected and sent
		wh.player.position = heart_pos
		wh.player.velocity = Vector2.ZERO
		wh.apply_view(_running_view(1, 6, 7))
		await physics_frame
		await physics_frame
		var heart_cmd: Dictionary = {}
		for rec in session_h.commands:
			if str(rec["type"]) == "pickups" and int(rec["params"].get("hearts", 0)) >= 1:
				heart_cmd = rec
		_expect(not heart_cmd.is_empty(), "below max lives a heart is collected and sent in pickups")
		_expect(heart_node.collected and not heart_node.visible, "sent heart is hidden immediately")
		_expect(int(wh.get_pickup_counts()["hearts"]) == before_full - 1, "heart count decremented immediately")
		if not heart_cmd.is_empty():
			var hp: Dictionary = heart_cmd["params"]
			# Simulate the Go rule rejecting the heart (cap reached meanwhile): accepted.hearts == 0.
			var reply := {"view": _running_view(1, 7, 7), "events": [], "accepted": {"coins": int(hp.get("coins", 0)), "fruits": int(hp.get("fruits", 0)), "hearts": 0}}
			# complete the specific command (it is the only pending one)
			var ok_complete: bool = false
			while session_h.pending_count() > 0:
				ok_complete = session_h.complete(reply)
				break
			_expect(ok_complete, "heart pickups command completed with accepted.hearts=0")
			_expect(not heart_node.collected and heart_node.visible, "surplus heart node is restored (visible again)")
			_expect(heart_node.position.distance_to(heart_pos) < 0.001, "restored heart is back at its original position")
			_expect(int(wh.get_pickup_counts()["hearts"]) == before_full, "restored heart is counted as remaining again")
			_expect(not wh.is_awaiting_fact(), "awaiting cleared after heart pickups reply")
		wh.apply_view(_running_view(1, 7, 7))
		wh.player.position = spawn
		wh.player.velocity = Vector2.ZERO
		session_h.complete_all_accepted()
	else:
		_expect(false, "level 1 has hearts for the heart restore test")
	_unmount(wh)
	_group_pass("hearts: not collected at max lives, collected below max, surplus restored on accepted.hearts < sent", f0)


# ---------------------------------------------------------------------------
# 7. Input gating, jump sound, back signal, set_active
# ---------------------------------------------------------------------------

func _test_gating_and_input(catalog) -> void:
	var f0 := _failures
	var input := FakeInput.new()
	var audio := FakeAudio.new()
	var session := FakeSession.new()
	session.auto_reply = true
	var world = await _mount_world(catalog, 1, session, input, audio, _running_view(1, 3, 7))
	if not world.is_level_ready():
		return
	# let the player drop from spawn onto the floor
	for i in 40:
		await physics_frame
	session.complete_all_accepted()
	var p = world.player
	_expect(p.on_floor == true, "player lands on the floor after spawn (on_floor=%s)" % str(p.on_floor))

	# camera clamping at map edges (map 1: 800x640 -> visible 480x320 with zoom 3)
	var lvl_for_cam: Dictionary = catalog.load_level(1)
	_expect(world.camera.position.distance_to(Vector2(240.0, 480.0)) < 0.01, "camera clamps at left/bottom edge (expected 240,480, got %s)" % str(world.camera.position))
	var cam_spawn: Vector2 = world.player.position
	world.player.position = Vector2(float(lvl_for_cam["width_px"]) - 5.0, 40.0)
	world.player.velocity = Vector2.ZERO
	await physics_frame
	await physics_frame
	_expect(world.camera.position.distance_to(Vector2(float(lvl_for_cam["width_px"]) - 240.0, 160.0)) < 0.01, "camera clamps at right/top edge (expected %.1f,160, got %s)" % [float(lvl_for_cam["width_px"]) - 240.0, str(world.camera.position)])
	world.player.position = cam_spawn
	world.player.velocity = Vector2.ZERO
	for i in 40:
		await physics_frame
	session.complete_all_accepted()

	# coin 12-frame animation advances over time
	var seen_frames := {}
	var first_coin_sprite = world.coins[0].get_sprite()
	for i in 25:
		seen_frames[first_coin_sprite.texture] = true
		await physics_frame
	_expect(seen_frames.size() >= 2, "coin sprite cycles animation frames over 25 ticks (%d distinct frames)" % seen_frames.size())

	# jump sound once per press; holding the jump button must not auto-repeat
	var jumps_before: int = audio.jump_count
	input.held = {&"jump_strong": true}
	input.pressed = {&"jump_strong": true}
	await physics_frame
	await physics_frame
	_expect(audio.jump_count == jumps_before + 1, "a jump press triggers audio.play_jump() once (got %d new)" % (audio.jump_count - jumps_before))
	_expect(p.velocity.y < 0.0, "player jumped via world tick with a fresh jump press")
	for i in 70:
		await physics_frame
	session.complete_all_accepted()
	_expect(p.on_floor == true, "player lands again while jump stays held")
	_expect(audio.jump_count == jumps_before + 1, "holding jump through landing does not retrigger it (got %d new)" % (audio.jump_count - jumps_before))
	# release and press again -> a new jump
	input.held = {}
	for i in 2:
		await physics_frame
	input.held = {&"jump_strong": true}
	input.pressed = {&"jump_strong": true}
	await physics_frame
	await physics_frame
	_expect(audio.jump_count == jumps_before + 2, "a fresh press after releasing jump jumps again (got %d new)" % (audio.jump_count - jumps_before))
	input.held = {}
	for i in 60:
		await physics_frame
	session.complete_all_accepted()
	_expect(p.on_floor == true, "player lands again after the second jump")

	# back edge -> back_requested signal
	var back_count := [0]
	world.back_requested.connect(func(): back_count[0] += 1)
	input.pressed = {&"back": true}
	await physics_frame
	await physics_frame
	_expect(back_count[0] == 1, "back pressed emits back_requested once (got %d)" % back_count[0])
	await physics_frame
	await physics_frame
	_expect(back_count[0] == 1, "back edge is consumed once (no repeat without a new press)")

	# set_active(false) freezes movement and facts; apply_view(running) / set_active(true) resumes
	input.held = {}
	for i in 3:
		await physics_frame
	session.complete_all_accepted()
	var x_before: float = world.player.position.x
	world.set_active(false)
	input.held = {&"move_right": true}
	for i in 20:
		await physics_frame
	_expect(absf(world.player.position.x - x_before) < 0.001, "set_active(false) freezes player movement (dx=%.3f)" % (world.player.position.x - x_before))
	var frozen_all := true
	for di in world.dynamic_items:
		if not di.freeze:
			frozen_all = false
	_expect(frozen_all, "set_active(false) freezes dynamic items")
	# facts are not emitted while inactive: teleport over a coin and make sure nothing is sent
	var commands_before_inactive: int = session.commands.size()
	var lvl: Dictionary = catalog.load_level(1)
	var target_coin := Vector2.ZERO
	var have_coin := false
	for c in lvl["pickups"]["coins"]:
		var pos := Vector2(float(c["x"]), float(c["y"]))
		if _free_spot(lvl, pos, 9.0, null):
			target_coin = pos
			have_coin = true
			break
	if have_coin:
		world.player.position = target_coin
		for i in 5:
			await physics_frame
		_expect(session.commands.size() == commands_before_inactive, "inactive/running=false world emits no facts")
		_expect(int(world.get_pickup_counts()["coins"]) == world.coins.size(), "inactive world does not collect pickups")
	world.set_active(true)
	for i in 20:
		await physics_frame
	_expect(world.player.position.x > x_before + 0.01 or not have_coin, "set_active(true) resumes player movement")
	session.complete_all_accepted()
	if world.dynamic_items.size() > 0:
		_expect(world.dynamic_items[0].freeze == false, "dynamic items unfreeze while running and active")

	# apply_view with paused status freezes simulation without touching tree pause.
	# Put the player back on the floor at spawn first (the coin spot may be in mid-air).
	world.set_active(true)
	world.apply_view(_running_view(1, 3, 7))
	input.held = {}
	world.player.position = Vector2(float(lvl["spawn"]["x"]), float(lvl["spawn"]["y"]))
	world.player.velocity = Vector2.ZERO
	for i in 30:
		await physics_frame
	session.complete_all_accepted()
	world.apply_view({"status": "paused"})
	if world.dynamic_items.size() > 0:
		_expect(world.dynamic_items[0].freeze == true, "apply_view(paused) freezes dynamic items")
	var x_paused: float = world.player.position.x
	input.held = {&"move_right": true}
	for i in 10:
		await physics_frame
	_expect(absf(world.player.position.x - x_paused) < 0.001, "paused view freezes player movement")
	world.apply_view(_running_view(1, 3, 7))
	for i in 10:
		await physics_frame
	_expect(world.player.position.x > x_paused + 0.01, "apply_view(running) resumes movement (x %.3f -> %.3f)" % [x_paused, world.player.position.x])

	# input.consume() is called exactly once per physics tick by the world
	var c_before: int = input.consume_count
	for i in 10:
		await physics_frame
	_expect(input.consume_count == c_before + 10, "world calls input_router.consume() once per physics tick (%d ticks -> %d calls)" % [10, input.consume_count - c_before])

	_unmount(world)
	_group_pass("input/gating: jump audio once, back signal edge, set_active freeze, paused view freeze, consume once per tick", f0)


# ---------------------------------------------------------------------------
# 7b. Dynamic item push
# ---------------------------------------------------------------------------

func _test_dynamic_item_push(catalog) -> void:
	var f0 := _failures
	var gameplay: Dictionary = catalog.load_gameplay()
	var lvl: Dictionary = catalog.load_level(1)
	if lvl["dynamic_items"].is_empty():
		_expect(false, "level 1 has a dynamic item to use in the push test")
		return
	var sprite_data: Dictionary = lvl["dynamic_items"][0]["sprite"]
	var floor_top := 500.0
	var host := Node2D.new()
	host.name = "PushTestHost"
	root.add_child(host)
	_make_floor(host, Vector2(300, floor_top + 8.0), Vector2(2000, 16), Layers.WORLD_STATIC)
	var item = DynamicItemScript.new()
	var item_data := {"id": 9001, "x": 320.0, "y": floor_top - 8.0 - 0.02, "w": 16.0, "h": 16.0, "sprite": sprite_data}
	_expect(item.configure(item_data, float(gameplay["physics"]["friction_item"])), "dynamic item configures for the push test")
	_expect(item is RigidBody2D and item.freeze == true and item.is_simulated() == false, "dynamic item starts frozen (waiting for a running view)")
	host.add_child(item)
	item.set_simulated(true)
	_expect(item.freeze == false, "set_simulated(true) unfreezes the RigidBody2D")
	var p = PlayerScript.new()
	_expect(p.configure(gameplay, Vector2(270.0, floor_top - float(gameplay["player"]["body_size"]) - 0.05)), "player configures for the push test")
	host.add_child(p)
	await physics_frame
	await physics_frame
	for i in 10:
		p.tick(DT, {})
	_expect(p.on_floor, "push test: player settles on the floor")
	var item_x0: float = item.position.x
	var pushed_any := false
	for i in 150:
		var jumped: bool = p.tick(DT, {"move_right": true})
		if jumped:
			break
		await physics_frame
		if item.linear_velocity.x > 0.0:
			pushed_any = true
	_expect(pushed_any, "player sliding into a dynamic item gives it positive horizontal velocity (controlled impulse)")
	_expect(item.position.x > item_x0 + 5.0, "dynamic item is pushed to the right by the player (dx=%.2f)" % (item.position.x - item_x0))
	_expect(item.position.y < floor_top + 10.0, "pushed item stays on the floor (y=%.2f)" % item.position.y)
	_expect(item.position.x - item_x0 < 300.0, "pushed item speed stays controlled (dx=%.2f)" % (item.position.x - item_x0))
	root.remove_child(host)
	host.free()
	_group_pass("dynamic item push: slide collision applies controlled impulse (push_impulse), item slides on the floor", f0)


# ---------------------------------------------------------------------------
# 7c. Detach / reattach preserves state (PausedRun)
# ---------------------------------------------------------------------------

func _test_detach_reattach(catalog) -> void:
	var f0 := _failures
	var lvl: Dictionary = catalog.load_level(1)
	var session := FakeSession.new()
	session.auto_reply = true
	var input := FakeInput.new()
	var world = await _mount_world(catalog, 1, session, input, FakeAudio.new(), _running_view(1, 3, 7))
	if not world.is_level_ready():
		return
	var spawn := Vector2(float(lvl["spawn"]["x"]), float(lvl["spawn"]["y"]))
	# collect one coin first
	var coin_pos := Vector2.ZERO
	for c in lvl["pickups"]["coins"]:
		var pos := Vector2(float(c["x"]), float(c["y"]))
		if _free_spot(lvl, pos, 9.0, null):
			coin_pos = pos
			break
	world.player.position = coin_pos
	world.player.velocity = Vector2.ZERO
	for i in 6:
		await physics_frame
	session.complete_all_accepted()
	world.player.position = spawn
	world.player.velocity = Vector2.ZERO
	input.held = {}
	for i in 40:
		await physics_frame
	session.complete_all_accepted()
	var coins_before: int = int(world.get_pickup_counts()["coins"])
	var pos_before: Vector2 = world.player.position
	_expect(coins_before < lvl["pickups"]["coins"].size(), "detach test: a coin was collected before detaching")
	world.minimap.set_open(true)
	world.set_active(false)
	var parent = world.get_parent()
	parent.remove_child(world)
	for i in 5:
		await process_frame
	_expect(int(world.get_pickup_counts()["coins"]) == coins_before, "detached world preserves collected pickups")
	_expect(world.player.position == pos_before, "detached world preserves player position")
	_expect(world.minimap.is_open(), "detached world preserves the minimap open state")
	_expect(world.get_status() == "running", "detached world preserves the last view status")
	root.add_child(world)
	await process_frame
	await process_frame
	await physics_frame
	await physics_frame
	_expect(world.camera != null and world.camera.is_current(), "reattached world's Camera2D becomes current again")
	_expect(world.player.position.distance_to(pos_before) < 0.001, "reattached inactive world does not move the player")
	_expect(int(world.get_pickup_counts()["coins"]) == coins_before, "reattached world keeps pickup counts")
	world.set_active(true)
	input.held = {&"move_right": true}
	for i in 12:
		await physics_frame
	_expect(world.player.position.x > pos_before.x + 0.01, "reattached world resumes movement after set_active(true) (x %.3f -> %.3f)" % [pos_before.x, world.player.position.x])
	input.held = {}
	session.complete_all_accepted()
	_unmount(world)
	_group_pass("detach/reattach: pickups, player position, minimap state and view status preserved; camera restored", f0)


# ---------------------------------------------------------------------------
# 8. Build failure with missing/corrupt content
# ---------------------------------------------------------------------------

func _test_build_failure() -> void:
	var f0 := _failures
	# missing level data
	var bad := FakeCatalog.new()
	bad.broken = true
	var world = GameWorldScript.new()
	var messages: Array = []
	world.build_failed.connect(func(message): messages.append(message))
	world.configure(bad, 1, FakeSession.new(), FakeInput.new(), FakeAudio.new(), _waiting_view(1))
	root.add_child(world)
	await process_frame
	await process_frame
	_expect(messages.size() == 1, "missing content emits build_failed once (got %d: %s)" % [messages.size(), str(messages)])
	_expect(world.is_level_ready() == false and world.player == null, "failed build leaves a safe world without player")
	_expect(world.coins.is_empty() and world.fruits.is_empty() and world.hearts.is_empty() and world.dynamic_items.is_empty(), "failed build adds no gameplay children")
	await physics_frame
	await physics_frame
	_unmount(world)

	# corrupt level structure
	var bad2 := FakeCatalog.new()
	bad2.corrupt_levels = true
	var world2 = GameWorldScript.new()
	var messages2: Array = []
	world2.build_failed.connect(func(message): messages2.append(message))
	world2.configure(bad2, 1, FakeSession.new(), FakeInput.new(), FakeAudio.new(), _waiting_view(1))
	root.add_child(world2)
	await process_frame
	await process_frame
	_expect(messages2.size() == 1, "malformed level emits build_failed once (got %d)" % messages2.size())
	_expect(world2.is_level_ready() == false and world2.player == null, "malformed level leaves a safe world without player")
	_unmount(world2)
	_group_pass("build failure path: missing and malformed content emit build_failed, safe node without physics", f0)
