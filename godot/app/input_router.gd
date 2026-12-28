class_name InputRouter
extends RefCounted
## Polls the gameplay actions once per physics tick and derives held/pressed.
## reset() makes everything currently held invisible until it is released, so
## a key used to leave a screen cannot leak into the next one.

const ACTIONS: Array[StringName] = [
	&"move_left", &"move_right", &"jump_strong", &"jump_short",
	&"toggle_map", &"confirm", &"back",
]

## Actions that were held at reset() time and must stay ignored until released.
var _suppressed: Dictionary = {}
## Actions considered held at the previous consume().
var _previous: Dictionary = {}


func reset() -> void:
	_suppressed.clear()
	_previous.clear()
	for action in ACTIONS:
		if Input.is_action_pressed(action):
			_suppressed[action] = true


func consume() -> Dictionary:
	var held: Dictionary = {}
	var pressed: Dictionary = {}
	for action in ACTIONS:
		var down := Input.is_action_pressed(action)
		if _suppressed.has(action):
			if down:
				_previous.erase(action)
				continue
			_suppressed.erase(action)
		if down:
			held[action] = true
			if not _previous.has(action):
				pressed[action] = true
		if held.has(action):
			_previous[action] = true
		else:
			_previous.erase(action)
	return {"held": held, "pressed": pressed}


func is_held(action: StringName) -> bool:
	if _suppressed.has(action):
		return false
	return Input.is_action_pressed(action)
