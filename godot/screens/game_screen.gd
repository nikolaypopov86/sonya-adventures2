extends Node
## Host for the active GameWorld. Contains no game rules: it only mounts and
## unmounts the world node and relays its back_requested signal.
##
## This is a plain Node (not a CanvasLayer): the world and its Camera2D live in
## the viewport's default canvas, while menu-style screens live in App's
## CanvasLayer above it.

signal back_requested

var app = null

var _world: Node = null


func attach_world(world: Node) -> void:
	if world == null:
		return
	if _world != null and is_instance_valid(_world) and _world != world:
		detach_world()
	_world = world
	if world.get_parent() != self:
		if world.get_parent() != null:
			world.get_parent().remove_child(world)
		add_child(world)
	if world.has_signal("back_requested") and not world.back_requested.is_connected(_on_world_back_requested):
		world.back_requested.connect(_on_world_back_requested)


func detach_world() -> Node:
	var world := _world
	_world = null
	if world != null and is_instance_valid(world):
		if world.has_signal("back_requested") and world.back_requested.is_connected(_on_world_back_requested):
			world.back_requested.disconnect(_on_world_back_requested)
		if world.get_parent() == self:
			remove_child(world)
	return world


func get_world() -> Node:
	if _world != null and is_instance_valid(_world):
		return _world
	return null


func _on_world_back_requested() -> void:
	back_requested.emit()
