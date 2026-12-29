# Builds the Godot node tree for one level from the converted JSON (content-format §4).
# Returns raw references; GameWorld owns behaviour and the Go session.
extends RefCounted

const Layers = preload("res://world/layers.gd")
const Tex = preload("res://world/texture_util.gd")
const PlayerScript = preload("res://world/player.gd")
const PickupScript = preload("res://world/pickup.gd")
const MovingPlatformScript = preload("res://world/moving_platform.gd")
const DynamicItemScript = preload("res://world/dynamic_item.gd")

const CLASS_LAYERS := {
	"solid": Layers.WORLD_STATIC,
	"edge": Layers.WORLD_STATIC,
	"ice": Layers.ICE,
	"sand": Layers.SAND,
	"lvl_wall": Layers.LVL_WALL,
}

var error_message := ""
var level_root: Node2D = null
var player = null
var coins: Array = []
var fruits: Array = []
var hearts: Array = []
var moving_platforms: Array = []
var dynamic_items: Array = []
var collision_bodies: Dictionary = {}
var wall_body = null
var wall_layer = null
var render_layer_sprites: Array = []
var coin_textures: Array = []
var minimap_texture: Texture2D = null
var player_z := 0
var spawn := Vector2.ZERO


func _fail(message: String) -> bool:
	if error_message == "":
		error_message = message
	return false


func _is_num(value) -> bool:
	return typeof(value) == TYPE_FLOAT or typeof(value) == TYPE_INT


func dispose() -> void:
	if level_root != null and is_instance_valid(level_root):
		if level_root.is_inside_tree():
			level_root.queue_free()
		else:
			level_root.free()
	level_root = null
	player = null


func _sprite_texture(entry: Dictionary, what: String) -> Texture2D:
	var sprite = entry.get("sprite", null)
	if typeof(sprite) != TYPE_DICTIONARY:
		_fail("%s has no sprite" % what)
		return null
	var path := str(sprite.get("texture", ""))
	if path == "":
		_fail("%s sprite texture path is empty" % what)
		return null
	var base := Tex.load_texture(path)
	if base == null:
		_fail("%s sprite texture is missing: %s" % [what, path])
		return null
	return Tex.make_atlas(base, sprite.get("region", []))


## Builds the level nodes. palette_id selects the player's sprite palette;
## create_player=false lets the network world create its own roster of cats
## (the solo world keeps the default single player).
func build(level: Dictionary, gameplay: Dictionary, palette_id: String = "orange", create_player: bool = true) -> bool:
	error_message = ""
	if typeof(level) != TYPE_DICTIONARY or level.is_empty():
		return _fail("level data is missing or invalid")
	if typeof(gameplay) != TYPE_DICTIONARY or gameplay.is_empty():
		return _fail("gameplay data is missing or invalid")

	# --- structural validation (graceful build_failed on malformed content) ---
	for key in ["width_px", "height_px", "end_x", "fall_y"]:
		if not _is_num(level.get(key, null)):
			return _fail("level field '%s' is missing or invalid" % key)
	if float(level["width_px"]) <= 0.0 or float(level["height_px"]) <= 0.0:
		return _fail("level size is invalid")
	var spawn_data = level.get("spawn", null)
	if typeof(spawn_data) != TYPE_DICTIONARY or not _is_num(spawn_data.get("x", null)) or not _is_num(spawn_data.get("y", null)):
		return _fail("level spawn is missing or invalid")
	var pickups_data = level.get("pickups", null)
	if typeof(pickups_data) != TYPE_DICTIONARY:
		return _fail("level pickups data is missing")
	for kind in ["coins", "fruits", "hearts"]:
		if typeof(pickups_data.get(kind, null)) != TYPE_ARRAY:
			return _fail("level pickups.%s is missing" % kind)
	for key in ["render_layers", "collision", "moving_platforms", "dynamic_items"]:
		if typeof(level.get(key, null)) != TYPE_ARRAY:
			return _fail("level field '%s' is missing or invalid" % key)
	var minimap_path := str(level.get("minimap_texture", ""))
	if minimap_path == "":
		return _fail("level minimap_texture is missing")
	if typeof(gameplay.get("physics", null)) != TYPE_DICTIONARY:
		return _fail("gameplay physics data is missing")
	if typeof(gameplay.get("player", null)) != TYPE_DICTIONARY:
		return _fail("gameplay player data is missing")
	if typeof(gameplay.get("coins", null)) != TYPE_DICTIONARY:
		return _fail("gameplay coins data is missing")
	if typeof(gameplay.get("viewport", null)) != TYPE_DICTIONARY:
		return _fail("gameplay viewport data is missing")
	if typeof(gameplay.get("ui", null)) != TYPE_DICTIONARY:
		return _fail("gameplay ui data is missing")

	minimap_texture = Tex.load_texture(minimap_path)
	if minimap_texture == null:
		return _fail("minimap texture is missing: %s" % minimap_path)

	level_root = Node2D.new()
	level_root.name = "Level"
	spawn = Vector2(float(spawn_data["x"]), float(spawn_data["y"]))

	# --- 1. baked render layers as Sprite2D ---
	var foreground_order := -1
	var max_order := -1
	for entry in level["render_layers"]:
		if typeof(entry) != TYPE_DICTIONARY:
			return _fail("render layer entry is not an object")
		var layer_name := str(entry.get("name", ""))
		var path := str(entry.get("texture", ""))
		var tex := Tex.load_texture(path)
		if tex == null:
			return _fail("render layer '%s' texture is missing: %s" % [layer_name, path])
		var sp := Sprite2D.new()
		sp.name = "Layer_%s" % layer_name
		sp.texture = tex
		sp.centered = false
		sp.position = Vector2.ZERO
		var order := int(entry.get("order", 0))
		sp.z_index = order
		var col := Tex.color_from_rgba(entry.get("tint", [255, 255, 255, 255]), Color.WHITE)
		col.a = col.a * float(entry.get("opacity", 1.0))
		sp.modulate = col
		level_root.add_child(sp)
		render_layer_sprites.append(sp)
		if layer_name == "Foreground":
			foreground_order = order
		if layer_name == "Lvl Wall":
			wall_layer = sp
		if order > max_order:
			max_order = order

	# Player (and all gameplay objects) draw above regular layers and below Foreground.
	if foreground_order > 0:
		player_z = foreground_order - 1
	elif foreground_order == 0:
		player_z = 0
	else:
		player_z = max_order + 1

	# --- 2. collision: one StaticBody2D per class; each tile contributes its
	# visible-pixel polygon (content-format §4.2). Transparent tile pixels are
	# not part of the polygon, so thin 16x9 platforms no longer block the cat
	# with an invisible 16x16 cell. A rectangle fallback is kept for old content.
	var bodies: Dictionary = {}
	for entry in level["collision"]:
		if typeof(entry) != TYPE_DICTIONARY:
			return _fail("collision entry is not an object")
		for key in ["x", "y", "w", "h"]:
			if not _is_num(entry.get(key, null)):
				return _fail("collision shape has invalid '%s'" % key)
		var w := float(entry["w"])
		var h := float(entry["h"])
		if w <= 0.0 or h <= 0.0:
			continue
		var cls := str(entry.get("class", "solid"))
		if not CLASS_LAYERS.has(cls):
			cls = "solid"
		var body = null
		if cls == "lvl_wall":
			if wall_body == null or not is_instance_valid(wall_body):
				wall_body = StaticBody2D.new()
				wall_body.name = "LvlWallBody"
				wall_body.collision_layer = Layers.LVL_WALL
				wall_body.collision_mask = 0
				level_root.add_child(wall_body)
			body = wall_body
		else:
			if not bodies.has(cls):
				var b := StaticBody2D.new()
				b.name = "Collision_%s" % cls
				b.collision_layer = int(CLASS_LAYERS[cls])
				b.collision_mask = 0
				level_root.add_child(b)
				bodies[cls] = b
			body = bodies[cls]
		var shape_node := CollisionShape2D.new()
		var poly_shape: ConvexPolygonShape2D = Tex.convex_shape(entry.get("points", null))
		if poly_shape != null:
			# Polygon points are absolute level coordinates (Godot Y down).
			shape_node.shape = poly_shape
			shape_node.position = Vector2.ZERO
		else:
			var rs := RectangleShape2D.new()
			rs.size = Vector2(w, h)
			shape_node.shape = rs
			shape_node.position = Vector2(float(entry["x"]) + w * 0.5, float(entry["y"]) + h * 0.5)
		body.add_child(shape_node)
	collision_bodies = bodies

	# --- 3. moving platforms ---
	for data in level["moving_platforms"]:
		var mp = MovingPlatformScript.new()
		var mp_id := int(data.get("id", moving_platforms.size())) if typeof(data) == TYPE_DICTIONARY else -1
		mp.name = "MovingPlatform_%d" % mp_id
		if not mp.configure(data):
			var msg: String = mp.config_error if mp.config_error != "" else "moving platform could not be built"
			mp.free()
			return _fail(msg)
		mp.z_index = player_z
		level_root.add_child(mp)
		moving_platforms.append(mp)

	# --- 4. dynamic items ---
	var friction_item := float(gameplay["physics"].get("friction_item", 0.6))
	for data in level["dynamic_items"]:
		var di = DynamicItemScript.new()
		var di_id := int(data.get("id", dynamic_items.size())) if typeof(data) == TYPE_DICTIONARY else -1
		di.name = "DynamicItem_%d" % di_id
		if not di.configure(data, friction_item):
			var msg: String = di.config_error if di.config_error != "" else "dynamic item could not be built"
			di.free()
			return _fail(msg)
		di.z_index = player_z
		level_root.add_child(di)
		dynamic_items.append(di)

	# --- 5. pickups (Area2D nodes) ---
	var pickup_root := Node2D.new()
	pickup_root.name = "Pickups"
	pickup_root.z_index = 0
	level_root.add_child(pickup_root)

	var coin_cfg: Dictionary = gameplay["coins"]
	var coin_frame_count := int(coin_cfg.get("frames", 12))
	var coin_pattern := str(coin_cfg.get("texture_pattern", "res://assets/tilesets/coins/coin_%d.png"))
	var coin_entries: Array = pickups_data["coins"]
	if coin_entries.size() > 0 and coin_frame_count <= 0:
		return _fail("gameplay.coins.frames must be positive")
	if coin_entries.size() > 0:
		for i in coin_frame_count:
			var frame_path := coin_pattern % i
			var frame_tex := Tex.load_texture(frame_path)
			if frame_tex == null:
				return _fail("coin frame texture is missing: %s" % frame_path)
			coin_textures.append(frame_tex)

	for data in coin_entries:
		if typeof(data) != TYPE_DICTIONARY or not _is_num(data.get("x", null)) or not _is_num(data.get("y", null)):
			return _fail("coin pickup entry is invalid")
		var pk = PickupScript.new()
		pk.name = "Coin_%d" % int(data.get("id", coins.size()))
		var coin_tex: Texture2D = coin_textures[0] if coin_textures.size() > 0 else null
		if coin_tex == null:
			return _fail("coin pickup has no animation frame texture")
		if not pk.configure("coin", data, coin_tex):
			return _fail("coin pickup %d could not be built" % int(data.get("id", 0)))
		pk.z_index = player_z
		pickup_root.add_child(pk)
		coins.append(pk)

	for kind in ["fruits", "hearts"]:
		var entries: Array = pickups_data[kind]
		for data in entries:
			if typeof(data) != TYPE_DICTIONARY or not _is_num(data.get("x", null)) or not _is_num(data.get("y", null)):
				return _fail("%s pickup entry is invalid" % kind)
			var tex := _sprite_texture(data, "%s pickup %d" % [kind, int(data.get("id", 0))])
			if tex == null:
				return _fail(error_message if error_message != "" else "%s pickup asset is missing" % kind)
			var pk = PickupScript.new()
			pk.name = "%s_%d" % ["Fruit" if kind == "fruits" else "Heart", int(data.get("id", 0))]
			if not pk.configure("fruit" if kind == "fruits" else "heart", data, tex):
				return _fail("%s pickup %d could not be built" % [kind, int(data.get("id", 0))])
			pk.z_index = player_z
			pickup_root.add_child(pk)
			if kind == "fruits":
				fruits.append(pk)
			else:
				hearts.append(pk)

	# --- 6. player (added last so it draws above pickups at equal z) ---
	if create_player:
		var p = PlayerScript.new()
		p.name = "Player"
		if not p.configure(gameplay, spawn, palette_id):
			var perr: String = p.config_error if p.config_error != "" else "player could not be configured"
			p.free()
			return _fail(perr)
		p.z_index = player_z
		level_root.add_child(p)
		player = p
	else:
		player = null
	return true
