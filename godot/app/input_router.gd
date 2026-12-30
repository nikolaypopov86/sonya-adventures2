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
## While a modal network overlay is open the world must not receive gameplay
## input (slider arrows, space/confirm, etc.).
var _blocked: bool = false


func reset() -> void:
	_suppressed.clear()
	_previous.clear()
	for action in ACTIONS:
		if Input.is_action_pressed(action):
			_suppressed[action] = true


## Blocks or unblocks gameplay actions. Both edges reset the held state, so
## opening and closing an overlay never leaks a pressed key into the world.
func set_blocked(blocked: bool) -> void:
	if _blocked == blocked:
		return
	_blocked = blocked
	reset()


func is_blocked() -> bool:
	return _blocked


func consume() -> Dictionary:
	if _blocked:
		_previous.clear()
		return {"held": {}, "pressed": {}}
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
	if _blocked:
		return false
	if _suppressed.has(action):
		return false
	return Input.is_action_pressed(action)
