extends RefCounted
## LAN multiplayer wire contract (separate from the Go sidecar JSONL protocol).
##
## Plain script (no class_name) so it can be preloaded without the global class
## cache. Everything here is pure: constants, message envelopes, validation of
## untrusted messages and the snapshot schema. No network, no Node, no state.
##
## LAN protocol v2 is encrypted-only: peers must establish DTLS with the
## pinned ephemeral lobby certificate before any of these messages are sent.
## Envelope: UTF-8 JSON object {"t": "<type>", ...fields}. Channels:
##   0 control  reliable ordered   handshake, lobby, match lifecycle
##   1 fast     unreliable ordered 60 Hz input_state / snapshot
##   2 event    reliable ordered   jump_request, game events, final result

const LAN_PROTOCOL := 2
const SNAPSHOT_SCHEMA := 1

const CH_CONTROL := 0
const CH_FAST := 1
const CH_EVENT := 2

const MAX_MESSAGE_BYTES := 16384
const MAX_PLAYERS := 4
const MIN_PLAYERS := 2
const DEFAULT_PORT := 45454
const DEFAULT_DISCOVERY_PORT := 45455

const INPUT_MOVE_LEFT := 1
const INPUT_MOVE_RIGHT := 2
const INPUT_TOGGLE_MAP := 4

## Join rejection codes.
const REJECT_VERSION := "version_mismatch"
const REJECT_BUILD := "build_mismatch"
const REJECT_CONTENT := "content_mismatch"
const REJECT_FULL := "lobby_full"
const REJECT_STARTED := "match_started"
const REJECT_COLOR := "color_taken"
const REJECT_BAD := "bad_request"

## Message types.
const MSG_JOIN_REQUEST := "join_request"
const MSG_JOIN_ACCEPTED := "join_accepted"
const MSG_JOIN_REJECTED := "join_rejected"
const MSG_SET_READY := "set_ready"
const MSG_REQUEST_COLOR := "request_color"
const MSG_INPUT_STATE := "input_state"
const MSG_JUMP_REQUEST := "jump_request"
const MSG_LEVEL_LOADED := "level_loaded"
const MSG_LEAVE := "leave"
const MSG_PING := "ping"
const MSG_PONG := "pong"
const MSG_RESULT_ACK := "result_ack"
const MSG_LOBBY_STATE := "lobby_state"
const MSG_START_MATCH := "start_match"
const MSG_LOAD_LEVEL := "load_level"
const MSG_RUN_STARTED := "run_started"
const MSG_SNAPSHOT := "snapshot"
const MSG_GAME_EVENT := "game_event"
const MSG_PAUSED := "paused"
const MSG_RESUMED := "resumed"
const MSG_MATCH_ENDED := "match_ended"
const MSG_MATCH_CANCELLED := "match_cancelled"

## Palette ids in gameplay.json order (orange is the default and reuses cat_*).
const PALETTE_IDS := ["orange", "blue", "violet", "green", "pink", "gold"]

const MESSAGE_TYPES := [
	MSG_JOIN_REQUEST, MSG_JOIN_ACCEPTED, MSG_JOIN_REJECTED,
	MSG_SET_READY, MSG_REQUEST_COLOR, MSG_INPUT_STATE, MSG_JUMP_REQUEST,
	MSG_LEVEL_LOADED, MSG_LEAVE, MSG_PING, MSG_PONG, MSG_RESULT_ACK,
	MSG_LOBBY_STATE, MSG_START_MATCH, MSG_LOAD_LEVEL, MSG_RUN_STARTED,
	MSG_SNAPSHOT, MSG_GAME_EVENT, MSG_PAUSED, MSG_RESUMED,
	MSG_MATCH_ENDED, MSG_MATCH_CANCELLED,
]


## Compact wire aliases for the high-frequency messages only. The 64-byte
## input budget (plan §5.2) is not reachable with the long canonical field
## names, so input_state/jump_request travel with one-letter keys and are
## expanded back to the canonical fields by decode(). Every other message keeps
## its canonical names unchanged on the wire.
const COMPACT_FIELDS := {
	"input_state": {"generation": "g", "phase_revision": "r", "seq": "s", "held_mask": "m"},
	"jump_request": {"generation": "g", "phase_revision": "r", "event_id": "e", "kind": "k"},
}
const COMPACT_SHORT_TYPES := {"input_state": "i", "jump_request": "j"}
const COMPACT_TYPES := {"i": "input_state", "j": "jump_request"}


static func _compact_encode(type: String, fields: Dictionary) -> Dictionary:
	var aliases: Dictionary = COMPACT_FIELDS[type]
	var out: Dictionary = {"t": COMPACT_SHORT_TYPES[type]}
	for canonical in fields.keys():
		var key := str(canonical)
		if key == "t":
			continue
		out[str(aliases.get(key, key))] = fields[canonical]
	return out


static func _expand_compact(message: Dictionary) -> Dictionary:
	var short_type := str(message.get("t", ""))
	var type := str(COMPACT_TYPES[short_type])
	var aliases: Dictionary = COMPACT_FIELDS[type]
	var reverse: Dictionary = {}
	for canonical in aliases.keys():
		reverse[str(aliases[canonical])] = str(canonical)
	var out := {"t": type}
	for key in message.keys():
		var k := str(key)
		if k == "t":
			continue
		out[str(reverse.get(k, k))] = message[key]
	return out


## Encodes one message as compact UTF-8 JSON. The type always wins over a
## conflicting "t" field in fields.
static func encode(type: String, fields: Dictionary = {}) -> PackedByteArray:
	var message: Dictionary
	if COMPACT_SHORT_TYPES.has(type):
		message = _compact_encode(type, fields)
	else:
		message = fields.duplicate()
		message["t"] = type
	return JSON.stringify(message).to_utf8_buffer()


## Decodes one message payload. Returns {} for anything that is not a bounded
## JSON object with a non-empty string "t". Never throws on malformed input.
static func decode(payload: PackedByteArray) -> Dictionary:
	if payload == null or payload.is_empty() or payload.size() > MAX_MESSAGE_BYTES:
		return {}
	var text := payload.get_string_from_utf8()
	if text == "":
		return {}
	# Reject invalid UTF-8: Godot replaces bad byte sequences with U+FFFD, so
	# a round-trip check is the cheap way to detect a corrupted payload.
	if text.to_utf8_buffer() != payload:
		return {}
	var parsed = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return {}
	var message: Dictionary = parsed
	var type_value = message.get("t", null)
	if typeof(type_value) != TYPE_STRING or str(type_value) == "":
		return {}
	if COMPACT_TYPES.has(str(type_value)):
		return _expand_compact(message)
	return message


static func palette_ids() -> Array:
	return PALETTE_IDS.duplicate()


static func validate_color_id(id) -> bool:
	return typeof(id) == TYPE_STRING and PALETTE_IDS.has(str(id))


## Compares compatibility information of two peers. Both dictionaries carry
## protocol (int), app_build_id (String) and content_fingerprint (String).
## Returns "" when compatible or the join rejection code. Priority:
## version -> build -> content. Missing/empty fields are never compatible.
static func check_compat(local, remote) -> String:
	if typeof(local) != TYPE_DICTIONARY or typeof(remote) != TYPE_DICTIONARY:
		return REJECT_VERSION
	var local_protocol = local.get("protocol", null)
	var remote_protocol = remote.get("protocol", null)
	if not _is_intlike(local_protocol) or not _is_intlike(remote_protocol):
		return REJECT_VERSION
	if int(local_protocol) != LAN_PROTOCOL or int(local_protocol) != int(remote_protocol):
		return REJECT_VERSION
	for key in ["app_build_id", "content_fingerprint"]:
		var a = local.get(key, null)
		var b = remote.get(key, null)
		if typeof(a) != TYPE_STRING or typeof(b) != TYPE_STRING:
			return REJECT_BUILD if key == "app_build_id" else REJECT_CONTENT
		if str(a) == "" or str(b) == "":
			return REJECT_BUILD if key == "app_build_id" else REJECT_CONTENT
		if str(a) != str(b):
			return REJECT_BUILD if key == "app_build_id" else REJECT_CONTENT
	return ""


static func build_snapshot(
		server_tick: int,
		generation: int,
		phase_revision: int,
		rules_revision: int,
		players: Array,
		platforms: Array,
		items: Array,
		collected: Array,
		shared_state: Dictionary,
		rules_state: Dictionary) -> Dictionary:
	return {
		"schema": SNAPSHOT_SCHEMA,
		"server_tick": server_tick,
		"generation": generation,
		"phase_revision": phase_revision,
		"rules_revision": rules_revision,
		"players": players,
		"platforms": platforms,
		"items": items,
		"collected_pickups": collected,
		"shared_state": shared_state,
		"rules_state": rules_state,
	}


## Decodes a "snapshot" message and validates the schema. Returns {} when the
## payload is not a valid snapshot. Extra fields are allowed.
static func decode_snapshot(payload: PackedByteArray) -> Dictionary:
	var message := decode(payload)
	if message.is_empty() or str(message.get("t", "")) != MSG_SNAPSHOT:
		return {}
	if not validate_snapshot(message):
		return {}
	return message


## Validates the full snapshot structure before any index/field is accessed.
## Never mutates snap.
static func validate_snapshot(snap) -> bool:
	if typeof(snap) != TYPE_DICTIONARY:
		return false
	var s: Dictionary = snap
	if not _is_intlike(s.get("schema", null)) or int(s["schema"]) != SNAPSHOT_SCHEMA:
		return false
	for key in ["server_tick", "generation", "phase_revision", "rules_revision"]:
		var v = s.get(key, null)
		if not _is_intlike(v) or int(v) < 0:
			return false
	for key in ["players", "platforms", "items", "collected_pickups"]:
		if typeof(s.get(key, null)) != TYPE_ARRAY:
			return false
	if typeof(s.get("shared_state", null)) != TYPE_DICTIONARY:
		return false
	if typeof(s.get("rules_state", null)) != TYPE_DICTIONARY:
		return false
	for p in s["players"]:
		if not _valid_snapshot_player(p):
			return false
	for p in s["platforms"]:
		if typeof(p) != TYPE_DICTIONARY:
			return false
		if not _is_intlike(p.get("id", null)):
			return false
		if not _is_number(p.get("x", null)) or not _is_number(p.get("y", null)):
			return false
	for it in s["items"]:
		if typeof(it) != TYPE_DICTIONARY:
			return false
		if not _is_intlike(it.get("id", null)):
			return false
		for key in ["x", "y", "rot"]:
			if not _is_number(it.get(key, null)):
				return false
	for cid in s["collected_pickups"]:
		if typeof(cid) != TYPE_STRING:
			return false
	var shared: Dictionary = s["shared_state"]
	if not _is_intlike(shared.get("level", null)) or int(shared["level"]) < 1:
		return false
	for key in ["coins", "fruits"]:
		if not _is_intlike(shared.get(key, null)) or int(shared[key]) < 0:
			return false
	if not _is_number(shared.get("timer_ms", null)):
		return false
	for key in ["timer_enabled", "wall_unlocked"]:
		if typeof(shared.get(key, null)) != TYPE_BOOL:
			return false
	for key in ["status", "reason", "match_id"]:
		if typeof(shared.get(key, null)) != TYPE_STRING:
			return false
	var rules: Dictionary = s["rules_state"]
	if typeof(rules.get("players", null)) != TYPE_ARRAY:
		return false
	for rp in rules["players"]:
		if typeof(rp) != TYPE_DICTIONARY:
			return false
		for key in ["id", "lives", "max_lives", "score"]:
			if not _is_intlike(rp.get(key, null)):
				return false
		if int(rp["lives"]) < 0 or int(rp["max_lives"]) < 1:
			return false
		for key in ["at_exit", "eliminated", "connected"]:
			if typeof(rp.get(key, null)) != TYPE_BOOL:
				return false
	return true


static func _valid_snapshot_player(p) -> bool:
	if typeof(p) != TYPE_DICTIONARY:
		return false
	if not _is_intlike(p.get("id", null)) or int(p["id"]) < 0:
		return false
	for key in ["x", "y", "vx", "vy"]:
		if not _is_number(p.get(key, null)):
			return false
	if not _is_intlike(p.get("facing", null)):
		return false
	if typeof(p.get("anim", null)) != TYPE_STRING:
		return false
	if not _is_intlike(p.get("frame", null)) or int(p["frame"]) < 0:
		return false
	if typeof(p.get("palette", null)) != TYPE_STRING:
		return false
	if typeof(p.get("alive", null)) != TYPE_BOOL:
		return false
	return true


## Builds the held-movement bit mask. Only move_left, move_right and
## toggle_map participate; jump actions are reliable edge events, not mask bits.
static func make_input_mask(held: Dictionary) -> int:
	var mask := 0
	if _held(held, "move_left"):
		mask |= INPUT_MOVE_LEFT
	if _held(held, "move_right"):
		mask |= INPUT_MOVE_RIGHT
	if _held(held, "toggle_map"):
		mask |= INPUT_TOGGLE_MAP
	return mask


## Returns the held movement actions for a mask (the toggle_map bit is an edge
## action and is intentionally not returned as held).
static func held_from_mask(mask: int) -> Dictionary:
	return {
		"move_left": (mask & INPUT_MOVE_LEFT) != 0,
		"move_right": (mask & INPUT_MOVE_RIGHT) != 0,
	}


static func _held(held: Dictionary, action: String) -> bool:
	if held.has(action):
		return bool(held[action])
	var sn := StringName(action)
	if held.has(sn):
		return bool(held[sn])
	return false


## Reads an integer that may have arrived from JSON as a float. Returns
## default (null by default) when the value is not an integral number.
## Booleans are never accepted as integers.
static func as_int(value, default = null):
	if typeof(value) == TYPE_INT:
		return value
	if typeof(value) == TYPE_FLOAT:
		if is_nan(value) or is_inf(value) or value != floor(value):
			return default
		if value < -9007199254740992.0 or value > 9007199254740992.0:
			return default
		return int(value)
	return default


## Reads a finite number as float, or returns default.
static func as_number(value, default = null):
	if typeof(value) == TYPE_INT:
		return float(value)
	if typeof(value) == TYPE_FLOAT and not is_nan(value) and not is_inf(value):
		return value
	return default


static func _is_number(value) -> bool:
	if typeof(value) == TYPE_INT:
		return true
	if typeof(value) == TYPE_FLOAT:
		return not is_nan(value) and not is_inf(value)
	return false


## JSON numbers may arrive as int or as an integral float depending on the
## producer; both are accepted for ids, ticks and revision counters.
static func _is_intlike(value) -> bool:
	if typeof(value) == TYPE_INT:
		return true
	if typeof(value) == TYPE_FLOAT:
		return not is_nan(value) and not is_inf(value) and value == floor(value)
	return false
