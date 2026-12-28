# Sonya the cat player controller (CharacterBody2D).
# Calibrated to native px/s constants from gameplay.json physics (plan §3.5).
# Only GameWorld calls tick(dt, held); this script has no _physics_process of its own.
extends CharacterBody2D

const Layers = preload("res://world/layers.gd")
const Tex = preload("res://world/texture_util.gd")

# The cat frames are 32x32 pixel-art textures and the visible cat occupies only
# part of each frame (idle0 alpha bounds: x 7..24, y 16..32; the jump frame walk0
# is shorter and wider: x 5..25, y 20..32). gameplay.json carries the per-frame
# visible-pixel hit box of every animation frame (Arcade "simple" hit box), and
# the collider switches to the polygon of the currently displayed frame (mirrored
# when facing left). CAT_HITBOX_PIXELS is only the fallback shape when the
# content has no hit box table.
const SPRITE_FRAME_PIXELS := Vector2(32.0, 32.0)
const CAT_HITBOX_PIXELS := Rect2(7.0, 16.0, 17.0, 16.0)

signal jump_started

# --- tunables (set from gameplay.json in configure) ---
var gravity := 500.0
var max_horizontal := 71.93333333333334
var max_vertical := 150.0
var accel_ground := 1250.0
var accel_air := 150.0
# Jump impulse speeds (source: player_jump_impulse / mass / Arcade tile scale):
# strong = 5400/2/3 = 900 px/s, short = (5400/7)/2/3 = 128.5714 px/s. As in the
# original Pymunk step, the impulse speed drives the displacement of the jump
# tick itself; the vertical speed is capped to max_vertical (150 px/s) afterwards.
var jump_impulse_strong := 900.0
var jump_impulse_short := 128.57142857142858
var friction_wall := 0.7
var friction_ice := 0.07
var friction_sand := 0.17
var push_impulse := 30.0
var dead_zone := 0.1
var walk_distance := 7.0
var idle_frame_seconds := 0.8333333333333334
var idle_frames := 16
var walk_frames := 32
var visual_scale := 0.8666666666666667
var body_size := 13.866666666666667      # height of the visible idle cat, native px
var body_width := 14.733333333333333     # AABB width of the current frame hit box
var body_offset := Vector2(-0.43333333333333335, 6.9333333333333334)  # current collider centre vs frame centre

# --- public state ---
var on_floor := false
var floor_material := "normal"
var facing := 1            # 1 = right, -1 = left
var config_error := ""
var jump_count := 0
var palette_id := "orange"     # resolved palette from gameplay.player.palettes

var _configured := false
var _sprite: Sprite2D = null
var _shape: CollisionShape2D = null
var _idle_textures: Array = []
var _walk_textures: Array = []
var _idle_elapsed := 0.0
var _odometer := 0.0
var _walk_index := 0
# Per-frame hit box tables: one entry per animation frame with
# {"shapes": [shape_right, shape_left], "rects": [aabb_right, aabb_left]}.
var _idle_frame_table: Array = []
var _walk_frame_table: Array = []
var _current_kind := "idle"
var _current_frame := 0
var _applied_kind := ""
var _applied_frame := -1
var _applied_facing := 1
var _hitbox_pending := false
var _hitbox_rect := Rect2()


func configure(gameplay: Dictionary, spawn_pos: Vector2, selected_palette: String = "orange") -> bool:
	config_error = ""
	_configured = false
	if typeof(gameplay) != TYPE_DICTIONARY:
		config_error = "gameplay data is missing"
		return false
	var ph = gameplay.get("physics", {})
	if typeof(ph) != TYPE_DICTIONARY:
		ph = {}
	gravity = float(ph.get("gravity", gravity))
	max_horizontal = float(ph.get("max_horizontal_speed", max_horizontal))
	max_vertical = float(ph.get("max_vertical_speed", max_vertical))
	accel_ground = float(ph.get("move_accel_ground", accel_ground))
	accel_air = float(ph.get("move_accel_air", accel_air))
	jump_impulse_strong = float(ph.get("jump_impulse_strong", jump_impulse_strong))
	jump_impulse_short = float(ph.get("jump_impulse_short", jump_impulse_short))
	if jump_impulse_strong <= 0.0 or jump_impulse_short <= 0.0:
		config_error = "jump impulse speeds must be positive"
		return false
	friction_wall = float(ph.get("friction_wall", friction_wall))
	friction_ice = float(ph.get("friction_ice", friction_ice))
	friction_sand = float(ph.get("friction_sand", friction_sand))
	push_impulse = float(ph.get("push_impulse", push_impulse))
	var pl = gameplay.get("player", {})
	if typeof(pl) != TYPE_DICTIONARY:
		pl = {}
	var prefix := _resolve_palette_prefix(pl, selected_palette)
	if prefix == "":
		config_error = "unknown player palette: %s" % selected_palette
		return false
	walk_frames = int(pl.get("walk_frames", 32))
	idle_frames = int(pl.get("idle_frames", 16))
	idle_frame_seconds = float(pl.get("idle_frame_seconds", 0.8333333333333334))
	walk_distance = float(pl.get("walk_distance", 7.0))
	dead_zone = float(pl.get("dead_zone", 0.1))
	visual_scale = float(pl.get("visual_scale", 0.8666666666666667))
	body_size = float(pl.get("body_size", 13.866666666666667))
	if body_size <= 0.0 or visual_scale <= 0.0:
		config_error = "player body size and visual scale must be positive"
		return false
	if idle_frames <= 0 or walk_frames <= 0:
		config_error = "player frame counts must be positive"
		return false
	# Load animation frames.
	_idle_textures.clear()
	_walk_textures.clear()
	for i in idle_frames:
		var path := "%s_idle%d.png" % [prefix, i]
		var t := Tex.load_texture(path)
		if t == null:
			config_error = "missing player idle texture: %s" % path
			return false
		_idle_textures.append(t)
	for i in walk_frames:
		var path := "%s_walk%d.png" % [prefix, i]
		var t := Tex.load_texture(path)
		if t == null:
			config_error = "missing player walk texture: %s" % path
			return false
		_walk_textures.append(t)
	# Collision shape.
	collision_layer = Layers.PLAYER
	collision_mask = Layers.PLAYER_MASK
	floor_snap_length = 2.0
	floor_max_angle = deg_to_rad(45.0)
	up_direction = Vector2.UP
	if _shape == null:
		_shape = CollisionShape2D.new()
		_shape.name = "BodyShape"
		add_child(_shape)
	# Visible-pixel hit box of every animation frame (texture px relative to the
	# frame centre), scaled to native world pixels. Missing frames fall back to
	# the idle visible bounds rectangle.
	var hitboxes = pl.get("hitboxes", {})
	var idle_polys: Array = []
	var walk_polys: Array = []
	if typeof(hitboxes) == TYPE_DICTIONARY:
		var raw_idle = hitboxes.get("idle", [])
		if typeof(raw_idle) == TYPE_ARRAY:
			idle_polys = raw_idle
		var raw_walk = hitboxes.get("walk", [])
		if typeof(raw_walk) == TYPE_ARRAY:
			walk_polys = raw_walk
	var hb := CAT_HITBOX_PIXELS
	var frame_half := SPRITE_FRAME_PIXELS * 0.5
	var fallback_poly: Array = [
		[hb.position.x - frame_half.x, hb.position.y - frame_half.y],
		[hb.end.x - frame_half.x, hb.position.y - frame_half.y],
		[hb.end.x - frame_half.x, hb.end.y - frame_half.y],
		[hb.position.x - frame_half.x, hb.end.y - frame_half.y],
	]
	_idle_frame_table = _build_frame_table(idle_polys, idle_frames, fallback_poly)
	_walk_frame_table = _build_frame_table(walk_polys, walk_frames, fallback_poly)
	# Sprite.
	if _sprite == null:
		_sprite = Sprite2D.new()
		_sprite.name = "Sprite"
		add_child(_sprite)
	_sprite.scale = Vector2(visual_scale, visual_scale)
	_sprite.centered = true
	_sprite.texture = _idle_textures[0]
	_sprite.flip_h = false
	# State (fresh body).
	position = spawn_pos
	velocity = Vector2.ZERO
	on_floor = false
	floor_material = "normal"
	facing = 1
	_idle_elapsed = 0.0
	_odometer = 0.0
	_walk_index = 0
	_current_kind = "idle"
	_current_frame = 0
	_applied_kind = ""
	_applied_frame = -1
	_applied_facing = 1
	_hitbox_pending = false
	_apply_hitbox(true)
	_configured = true
	return true


# Resolves the sprite prefix of a palette from gameplay.player.palettes. The
# orange palette keeps the legacy prefix ("res://assets/tilesets/cat/cat") and
# is also the default of configure(). Content without a palette list keeps
# supporting orange-only callers. Unknown palettes are a configuration error,
# never a silent fallback (plan-multiplayer §6.2).
func _resolve_palette_prefix(pl: Dictionary, wanted: String) -> String:
	var want := wanted
	if want == "":
		want = "orange"
	var palettes = pl.get("palettes", [])
	if typeof(palettes) == TYPE_ARRAY and not palettes.is_empty():
		for entry in palettes:
			if typeof(entry) != TYPE_DICTIONARY:
				continue
			if str(entry.get("id", "")) != want:
				continue
			var prefix := str(entry.get("sprite_prefix", ""))
			if prefix == "":
				return ""
			palette_id = want
			return prefix
		return ""
	# Legacy content without palettes: only orange is representable.
	if want != "orange":
		return ""
	palette_id = "orange"
	return str(pl.get("sprite_prefix", "res://assets/tilesets/cat/cat"))


# Builds the per-frame collider tables from the content hit boxes. Each polygon
# is stored twice: as drawn (facing right) and mirrored around X (facing left),
# because the visible cat is asymmetric (tail on the left when facing right).
func _build_frame_table(polygons: Array, count: int, fallback: Array) -> Array:
	var table: Array = []
	for i in count:
		var poly: Array = fallback
		if i < polygons.size() and typeof(polygons[i]) == TYPE_ARRAY and polygons[i].size() >= 3:
			poly = polygons[i]
		var shape_right: ConvexPolygonShape2D = Tex.scaled_convex_shape(poly, visual_scale, false)
		var shape_left: ConvexPolygonShape2D = Tex.scaled_convex_shape(poly, visual_scale, true)
		var min_r := Vector2(INF, INF)
		var max_r := Vector2(-INF, -INF)
		for p in poly:
			if typeof(p) == TYPE_ARRAY and p.size() == 2:
				var v := Vector2(float(p[0]), float(p[1])) * visual_scale
				min_r.x = minf(min_r.x, v.x)
				min_r.y = minf(min_r.y, v.y)
				max_r.x = maxf(max_r.x, v.x)
				max_r.y = maxf(max_r.y, v.y)
		var size_r := max_r - min_r
		var rect_r := Rect2(min_r, size_r)
		var rect_l := Rect2(Vector2(-max_r.x, min_r.y), size_r)
		table.append({"shapes": [shape_right, shape_left], "rects": [rect_r, rect_l]})
	return table


# True when the given polygon, placed at the current player position, intersects
# any solid body/area on the player's collision mask (excluding the player itself).
func _shape_overlaps_solids(shape: Shape2D) -> bool:
	if shape == null or not is_inside_tree():
		return false
	var space := get_world_2d().direct_space_state
	if space == null:
		return false
	var params := PhysicsShapeQueryParameters2D.new()
	params.shape = shape
	params.transform = Transform2D(0.0, position)
	params.collision_mask = collision_mask
	params.collide_with_bodies = true
	params.collide_with_areas = false
	params.exclude = [get_rid()]
	return not space.intersect_shape(params, 1).is_empty()


# Switches the collider (and its AABB) to the visible hit box of the currently
# displayed animation frame and facing. The collider is only allowed to grow into
# free space: animation frames have different sizes (the jump pose is shorter
# than the fall pose, the idle pose is taller than both), and swapping to a taller
# polygon while the cat touches a ceiling/wall would make move_and_slide
# depenetrate the body, which looks like twitching at obstacles. If the new
# polygon would overlap a solid while the current one does not, the previous
# shape is kept and _apply_hitbox() is retried every tick until there is room.
func _apply_hitbox(force: bool = false) -> void:
	if _shape == null:
		return
	var table: Array = _walk_frame_table if _current_kind == "walk" else _idle_frame_table
	if table.is_empty():
		return
	var idx := clampi(_current_frame, 0, table.size() - 1)
	var entry: Dictionary = table[idx]
	var facing_idx := 1 if facing == -1 else 0
	var shapes: Array = entry.get("shapes", [])
	var rects: Array = entry.get("rects", [])
	if facing_idx >= shapes.size() or shapes[facing_idx] == null:
		return
	var already := _applied_kind == _current_kind and _applied_frame == idx and _applied_facing == facing
	if already and not force:
		_hitbox_pending = false
		return
	var desired: Shape2D = shapes[facing_idx]
	if not force and is_inside_tree() and desired != _shape.shape:
		if _shape_overlaps_solids(desired) and not _shape_overlaps_solids(_shape.shape):
			_hitbox_pending = true
			return
	_shape.shape = desired
	_shape.position = Vector2.ZERO
	_hitbox_rect = rects[facing_idx]
	body_width = _hitbox_rect.size.x
	body_offset = _hitbox_rect.position + _hitbox_rect.size * 0.5
	_applied_kind = _current_kind
	_applied_frame = idx
	_applied_facing = facing
	_hitbox_pending = false


func _is_held(held: Dictionary, action: String) -> bool:
	if held.has(action):
		return bool(held[action])
	var sn := StringName(action)
	if held.has(sn):
		return bool(held[sn])
	return false


func _friction_coefficient() -> float:
	match floor_material:
		"ice":
			return friction_ice
		"sand":
			return friction_sand
		_:
			return friction_wall


## World-space AABB of the current visible-cat collider, used for pickups and
## other geometric checks. The body origin is the centre of the 32x32 frame.
func get_body_rect() -> Rect2:
	if _hitbox_rect.size.x <= 0.0 or _hitbox_rect.size.y <= 0.0:
		return Rect2(position - Vector2(body_width, body_size) * 0.5, Vector2(body_width, body_size))
	return Rect2(position + _hitbox_rect.position, _hitbox_rect.size)


# Advance one fixed physics tick. Returns true when a jump started this tick.
# Jumping is edge-triggered: `pressed` carries actions that were pressed during
# this tick, so holding the button does not repeatedly restart the jump on landing.
func tick(dt: float, held: Dictionary, pressed: Dictionary = {}) -> bool:
	if not _configured or dt <= 0.0:
		return false
	var left := _is_held(held, "move_left")
	var right := _is_held(held, "move_right")
	var strong_pressed := _is_held(pressed, "jump_strong")
	var short_pressed := _is_held(pressed, "jump_short")
	var direction := (1 if right else 0) - (1 if left else 0)

	var vx := velocity.x
	var vy := velocity.y

	if direction != 0:
		var accel := accel_ground if on_floor else accel_air
		vx += float(direction) * accel * dt
		vx = clampf(vx, -max_horizontal, max_horizontal)
	elif on_floor:
		# Floor braking without input: coefficient * gravity * dt.
		vx = move_toward(vx, 0.0, _friction_coefficient() * gravity * dt)

	if on_floor:
		vy = 0.0
	# Airborne: vy is the value selected at the end of the previous tick
	# (gravity and the vertical speed cap are applied after the move, see below).

	var jumped := false
	if on_floor and (strong_pressed or short_pressed):
		# Strong jump wins when both buttons are pressed on the same tick.
		# The impulse speed is NOT clamped before this move: the original Pymunk
		# step advances the body with the full impulse velocity for one tick and
		# only then applies max_vertical_velocity. Measured on the Python/Arcade
		# original: strong jump apex 38.75 native px, short jump apex 17.62 px.
		vy = -jump_impulse_strong if strong_pressed else -jump_impulse_short
		jumped = true

	vx = clampf(vx, -max_horizontal, max_horizontal)
	velocity = Vector2(vx, vy)

	var prev_x := position.x
	var prev_y := position.y
	move_and_slide()
	var dx := position.x - prev_x
	var dy := position.y - prev_y

	on_floor = is_on_floor()
	if on_floor:
		velocity.y = 0.0
	else:
		# Source order of one Pymunk step: integrate position with the current
		# velocity, then apply gravity and the vertical speed cap for the next
		# tick (strong jump: 900 px/s for one tick, then capped to 150 px/s).
		velocity.y = clampf(velocity.y + gravity * dt, -max_vertical, max_vertical)

	# Floor material detection and controlled pushing of dynamic items.
	var material := "normal"
	var floor_found := false
	var pushed: Array = []
	var count := get_slide_collision_count()
	for i in count:
		var col := get_slide_collision(i)
		if col == null:
			continue
		var collider = col.get_collider()
		if collider == null:
			continue
		if not (collider is CollisionObject2D):
			continue
		var layer: int = collider.collision_layer
		var n := col.get_normal()
		if on_floor and not floor_found and n.y < -0.5:
			floor_found = true
			if layer & Layers.ICE:
				material = "ice"
			elif layer & Layers.SAND:
				material = "sand"
		if absf(n.x) > 0.3 and (layer & Layers.DYNAMIC_ITEM) and collider.has_method("push_from_player"):
			if not pushed.has(collider):
				pushed.append(collider)
				collider.push_from_player(Vector2(-signf(n.x), 0.0), push_impulse, vx)

	if on_floor:
		if floor_found:
			floor_material = material
	else:
		# Remember the material for the next tick: reset while airborne, detect on landing.
		floor_material = "normal"

	_advance_animation(dt, direction, dx, dy)
	if _hitbox_pending:
		# Retry a deferred collider switch now that the cat may have moved away
		# from the obstacle it was touching.
		_apply_hitbox()

	if jumped:
		jump_count += 1
		jump_started.emit()
	return jumped


func _advance_animation(dt: float, direction: int, dx: float, dy: float) -> void:
	if _sprite == null:
		return
	var movement_requested := direction != 0
	# Facing follows the movement input, not the measured displacement: when the
	# cat pushes against a wall the per-frame collider may be shifted back a
	# fraction of a pixel by collision recovery, and a dx-based facing check
	# would flip the cat back and forth at the obstacle.
	var old_facing := facing
	if direction > 0:
		facing = 1
	elif direction < 0:
		facing = -1
	_sprite.flip_h = facing == -1
	if facing != old_facing:
		# The visible cat is asymmetric; mirror its collider together with the sprite.
		_apply_hitbox()

	if not on_floor:
		# Godot Y is down: rising (dy < 0) -> walk0, falling (dy > 0) -> walk1.
		if dy > dead_zone:
			_set_frame("walk", 1)
			return
		if dy < -dead_zone:
			_set_frame("walk", 0)
			return

	if not movement_requested or absf(dx) <= dead_zone:
		_idle_elapsed += dt
		var frame_seconds := idle_frame_seconds if idle_frame_seconds > 0.0 else 0.0001
		var frame := int(_idle_elapsed / frame_seconds) % maxi(1, _idle_textures.size())
		_set_frame("idle", frame)
		return

	_idle_elapsed = 0.0
	_odometer += dx
	if absf(_odometer) > walk_distance:
		_odometer = 0.0
		_walk_index = (_walk_index + 1) % maxi(1, _walk_textures.size())
	_set_frame("walk", _walk_index)


# Displays one animation frame and switches the collider to that frame's visible
# hit box. `kind` is "idle" or "walk" (walk frames are also the jump/fall poses).
func _set_frame(kind: String, index: int) -> void:
	var textures: Array = _walk_textures if kind == "walk" else _idle_textures
	if _sprite == null or textures.is_empty():
		return
	var idx := posmod(index, textures.size())
	_sprite.texture = textures[idx]
	if kind != _current_kind or idx != _current_frame:
		_current_kind = kind
		_current_frame = idx
		_apply_hitbox()


func respawn(pos: Vector2) -> void:
	position = pos
	velocity = Vector2.ZERO
	on_floor = false
	floor_material = "normal"
	# Animation state (facing, idle/walk counters) intentionally persists, like the source.


## Network presentation API (godot/net/network_world.gd):
## the LAN guest never ticks the local Player physics (the host is the
## authority), it only applies the pose/animation from the authoritative
## snapshot. Solo and host paths keep using tick() unchanged.
func get_anim_state() -> Dictionary:
	return {"facing": facing, "anim": _current_kind, "frame": _current_frame}


func apply_network_state(state: Dictionary) -> void:
	if not _configured or _sprite == null:
		return
	var new_facing := int(state.get("facing", facing))
	if new_facing != 0:
		facing = 1 if new_facing > 0 else -1
		_sprite.flip_h = facing == -1
	var kind := str(state.get("anim", "idle"))
	if kind != "walk":
		kind = "idle"
	var textures: Array = _walk_textures if kind == "walk" else _idle_textures
	if textures.is_empty():
		return
	var idx := posmod(int(state.get("frame", 0)), textures.size())
	_sprite.texture = textures[idx]
	_current_kind = kind
	_current_frame = idx
	_applied_kind = kind
	_applied_frame = idx
	_applied_facing = facing
