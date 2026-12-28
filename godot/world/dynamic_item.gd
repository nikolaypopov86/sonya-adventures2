# Dynamic item: RigidBody2D pushed by the player through a controlled impulse.
# Simulation is frozen whenever the world is not running & active, so pausing and
# detaching the world preserve the item's state.
extends RigidBody2D

const Layers = preload("res://world/layers.gd")
const Tex = preload("res://world/texture_util.gd")

var item_id := 0
var size := Vector2(16.0, 16.0)
var config_error := ""

var _simulated := false
var _sprite: Sprite2D = null
var _shape: CollisionShape2D = null


func configure(data: Dictionary, friction: float) -> bool:
	config_error = ""
	if typeof(data) != TYPE_DICTIONARY:
		config_error = "dynamic item data is invalid"
		return false
	for key in ["x", "y", "w", "h"]:
		if not data.has(key) or data[key] == null:
			config_error = "dynamic item is missing '%s'" % key
			return false
	item_id = int(data.get("id", 0))
	size = Vector2(float(data.get("w", 16.0)), float(data.get("h", 16.0)))
	if size.x <= 0.0 or size.y <= 0.0:
		config_error = "dynamic item %d has an invalid size" % item_id
		return false
	position = Vector2(float(data.get("x", 0.0)), float(data.get("y", 0.0)))

	var sprite_data = data.get("sprite", {})
	if typeof(sprite_data) != TYPE_DICTIONARY:
		config_error = "dynamic item %d has no sprite" % item_id
		return false
	var atlas_tex := Tex.load_texture(str(sprite_data.get("texture", "")))
	if atlas_tex == null:
		config_error = "dynamic item %d sprite texture is missing: %s" % [item_id, str(sprite_data.get("texture", ""))]
		return false
	var tex := Tex.make_atlas(atlas_tex, sprite_data.get("region", []))

	collision_layer = Layers.DYNAMIC_ITEM
	collision_mask = Layers.DYNAMIC_ITEM_MASK
	gravity_scale = 1.0
	mass = 1.0
	freeze_mode = RigidBody2D.FREEZE_MODE_STATIC
	freeze = true
	_simulated = false
	linear_damp_mode = RigidBody2D.DAMP_MODE_REPLACE
	linear_damp = 0.0
	angular_damp_mode = RigidBody2D.DAMP_MODE_REPLACE
	angular_damp = 0.0
	can_sleep = true
	contact_monitor = false
	max_contacts_reported = 0
	var mat := PhysicsMaterial.new()
	mat.friction = friction
	mat.bounce = 0.0
	mat.rough = false
	physics_material_override = mat

	if _shape == null:
		_shape = CollisionShape2D.new()
		_shape.name = "ItemShape"
		add_child(_shape)
	# Collider = visible pixels of the item tile (content-format §4.5 hitbox,
	# pixels relative to the item centre); transparent tile pixels do not collide.
	var poly: ConvexPolygonShape2D = Tex.convex_shape(data.get("hitbox", null))
	if poly != null:
		_shape.shape = poly
		_shape.position = Vector2.ZERO
	else:
		# Legacy fallback for content without a hitbox.
		var rect := RectangleShape2D.new()
		rect.size = size
		_shape.shape = rect
		_shape.position = Vector2.ZERO
	if _sprite == null:
		_sprite = Sprite2D.new()
		_sprite.name = "Sprite"
		_sprite.centered = true
		add_child(_sprite)
	_sprite.texture = tex
	return true


func is_simulated() -> bool:
	return _simulated


func set_simulated(enabled: bool) -> void:
	if enabled == _simulated:
		return
	_simulated = enabled
	if enabled:
		freeze = false
		sleeping = false
	else:
		linear_velocity = Vector2.ZERO
		angular_velocity = 0.0
		freeze = true
		sleeping = false


# Called by Player.tick for each side slide collision with this item.
# The impulse is capped by `impulse` and only accelerates the item toward the
# player's horizontal speed, so pushing stays controlled and stable.
func push_from_player(direction: Vector2, impulse: float, source_speed: float = 0.0) -> void:
	if freeze or direction.x == 0.0:
		return
	var target := direction.x * maxf(absf(source_speed), 20.0)
	var delta := target - linear_velocity.x
	if direction.x * delta <= 0.0:
		return
	var amount := clampf(absf(delta) * mass, 0.0, impulse)
	if amount > 0.0:
		sleeping = false
		apply_central_impulse(Vector2(direction.x * amount, 0.0))
