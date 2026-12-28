class_name InputSetup
extends RefCounted
## Registers the gameplay actions at runtime (the project has no autoloads and
## no hand-written [input] section). install() is idempotent.

const ACTIONS := {
	&"move_left": {"keys": [KEY_A, KEY_LEFT], "buttons": [JOY_BUTTON_DPAD_LEFT]},
	&"move_right": {"keys": [KEY_D, KEY_RIGHT], "buttons": [JOY_BUTTON_DPAD_RIGHT]},
	&"jump_strong": {"keys": [KEY_W, KEY_UP], "buttons": [JOY_BUTTON_DPAD_UP, JOY_BUTTON_A]},
	&"jump_short": {"keys": [KEY_SPACE], "buttons": [JOY_BUTTON_B]},
	&"toggle_map": {"keys": [KEY_N], "buttons": [JOY_BUTTON_Y]},
	&"confirm": {"keys": [KEY_ENTER], "buttons": [JOY_BUTTON_START]},
	&"back": {"keys": [KEY_ESCAPE], "buttons": [JOY_BUTTON_BACK]},
}

const ACTION_NAMES: Array[StringName] = [
	&"move_left", &"move_right", &"jump_strong", &"jump_short",
	&"toggle_map", &"confirm", &"back",
]


static func install() -> void:
	for action in ACTIONS.keys():
		var spec: Dictionary = ACTIONS[action]
		if InputMap.has_action(action):
			InputMap.action_erase_events(action)
		else:
			InputMap.add_action(action, 0.2)
		for keycode in spec["keys"]:
			InputMap.action_add_event(action, make_key_event(int(keycode)))
		for button in spec["buttons"]:
			InputMap.action_add_event(action, make_joy_event(int(button)))
	# Menus: Start == ui_accept, Back == ui_cancel. Enter/Escape are already
	# part of Godot's built-in ui_accept/ui_cancel defaults.
	add_joy_if_missing(&"ui_accept", JOY_BUTTON_START)
	add_joy_if_missing(&"ui_cancel", JOY_BUTTON_BACK)


static func make_key_event(keycode: int) -> InputEventKey:
	var ev := InputEventKey.new()
	ev.physical_keycode = keycode
	return ev


static func make_joy_event(button: int) -> InputEventJoypadButton:
	var ev := InputEventJoypadButton.new()
	ev.button_index = button
	ev.device = -1  # any connected joypad
	return ev


static func add_joy_if_missing(action: StringName, button: int) -> void:
	if not InputMap.has_action(action):
		InputMap.add_action(action, 0.2)
	for ev in InputMap.action_get_events(action):
		if ev is InputEventJoypadButton and (ev as InputEventJoypadButton).button_index == button:
			return
	InputMap.action_add_event(action, make_joy_event(button))
