# Collectible pickup (Area2D kept for structure; overlap is checked deterministically
# by GameWorld with Rect2 tests, never via physics signals).
extends Area2D

const Layers = preload("res://world/layers.gd")

const PICKUP_RECT_SIZE := 16.0

var kind := ""              # "coin" | "fruit" | "heart"
var pickup_id := 0
var home := Vector2.ZERO
var collected := false

var _sprite: Sprite2D = null
var _shape: CollisionShape2D = null


func configure(p_kind: String, data: Dictionary, texture: Texture2D) -> bool:
	if typeof(data) != TYPE_DICTIONARY or texture == null:
		return false
	kind = p_kind
	pickup_id = int(data.get("id", 0))
	home = Vector2(float(data.get("x", 0.0)), float(data.get("y", 0.0)))
	position = home
	collision_layer = Layers.PICKUPS
	collision_mask = 0
	monitoring = false
	monitorable = false
	if _shape == null:
		_shape = CollisionShape2D.new()
		_shape.name = "PickupShape"
		var rect := RectangleShape2D.new()
		rect.size = Vector2(PICKUP_RECT_SIZE, PICKUP_RECT_SIZE)
		_shape.shape = rect
		add_child(_shape)
	if _sprite == null:
		_sprite = Sprite2D.new()
		_sprite.name = "Sprite"
		_sprite.centered = true
		add_child(_sprite)
	_sprite.texture = texture
	visible = true
	collected = false
	return true


func set_coin_texture(tex: Texture2D) -> void:
	if _sprite != null and tex != null:
		_sprite.texture = tex


func set_collected(value: bool) -> void:
	collected = value
	visible = not value


func restore() -> void:
	collected = false
	visible = true
	position = home


func get_sprite() -> Sprite2D:
	return _sprite
