# Moving platform: AnimatableBody2D driven by GameWorld (deterministic tick),
# reversing velocity after crossing the configured edge bounds (content-format §4.4).
extends AnimatableBody2D

const Layers = preload("res://world/layers.gd")
const Tex = preload("res://world/texture_util.gd")

var platform_id := 0
var velocity := Vector2.ZERO
var bounds := {"left": null, "right": null, "top": null, "bottom": null}
var size := Vector2(16.0, 16.0)
var is_static := true
var config_error := ""
var reversals := 0

var _sprite: Sprite2D = null
var _shape: CollisionShape2D = null


func _opt_float(value):
	if value == null:
		return null
	if typeof(value) == TYPE_FLOAT or typeof(value) == TYPE_INT:
		return float(value)
	return null


func configure(data: Dictionary) -> bool:
	config_error = ""
	if typeof(data) != TYPE_DICTIONARY:
		config_error = "moving platform data is invalid"
		return false
	for key in ["x", "y", "w", "h", "vx", "vy"]:
		if not data.has(key) or data[key] == null:
			config_error = "moving platform is missing '%s'" % key
			return false
	platform_id = int(data.get("id", 0))
	size = Vector2(float(data.get("w", 16.0)), float(data.get("h", 16.0)))
	if size.x <= 0.0 or size.y <= 0.0:
		config_error = "moving platform %d has an invalid size" % platform_id
		return false
	position = Vector2(float(data.get("x", 0.0)), float(data.get("y", 0.0)))
	velocity = Vector2(float(data.get("vx", 0.0)), float(data.get("vy", 0.0)))
	is_static = bool(data.get("static", velocity == Vector2.ZERO))
	if is_static:
		velocity = Vector2.ZERO
	var b = data.get("bounds", {})
	if typeof(b) != TYPE_DICTIONARY:
		b = {}
	bounds = {
		"left": _opt_float(b.get("left", null)),
		"right": _opt_float(b.get("right", null)),
		"top": _opt_float(b.get("top", null)),
		"bottom": _opt_float(b.get("bottom", null)),
	}

	var sprite_data = data.get("sprite", {})
	if typeof(sprite_data) != TYPE_DICTIONARY:
		config_error = "moving platform %d has no sprite" % platform_id
		return false
	var atlas_tex := Tex.load_texture(str(sprite_data.get("texture", "")))
	if atlas_tex == null:
		config_error = "moving platform %d sprite texture is missing: %s" % [platform_id, str(sprite_data.get("texture", ""))]
		return false
	var tex := Tex.make_atlas(atlas_tex, sprite_data.get("region", []))

	collision_layer = Layers.MOVING_PLATFORM
	collision_mask = 0
	sync_to_physics = true
	if _shape == null:
		_shape = CollisionShape2D.new()
		_shape.name = "PlatformShape"
		add_child(_shape)
	# Collider = visible pixels of the platform tile (content-format §4.4 hitbox,
	# tile pixels relative to the 16x16 frame centre). The thin platform tiles are
	# visible only in their upper 9 px; the transparent lower part is not solid.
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


# Advance by dt and reverse at bounds (checked after moving, like the Python source).
func tick(dt: float) -> void:
	if is_static or velocity == Vector2.ZERO or dt <= 0.0:
		return
	position += velocity * dt
	var half := size * 0.5
	var left_edge := position.x - half.x
	var right_edge := position.x + half.x
	var top_edge := position.y - half.y
	var bottom_edge := position.y + half.y
	var reversed := 0
	if bounds["right"] != null and velocity.x > 0.0 and right_edge > float(bounds["right"]):
		velocity.x = -velocity.x
		reversed += 1
	elif bounds["left"] != null and velocity.x < 0.0 and left_edge < float(bounds["left"]):
		velocity.x = -velocity.x
		reversed += 1
	if bounds["bottom"] != null and velocity.y > 0.0 and bottom_edge > float(bounds["bottom"]):
		velocity.y = -velocity.y
		reversed += 1
	elif bounds["top"] != null and velocity.y < 0.0 and top_edge < float(bounds["top"]):
		velocity.y = -velocity.y
		reversed += 1
	if reversed > 0:
		reversals += reversed
