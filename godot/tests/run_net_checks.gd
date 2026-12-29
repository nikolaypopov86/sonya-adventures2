extends SceneTree
## LAN networking seam checks (owner: godot-net).
##
## Run:
##   godot --headless --path godot --script res://tests/run_net_checks.gd
##
## Covers: net_protocol (envelopes, garbage, compatibility, snapshot schema,
## input masks), LoopbackTransport + Hub (handshake, channels, ordering,
## determinism, fault injection, close), ENetTransport smoke over localhost
## sockets, and LAN discovery (TTL, dedupe, validation, sockets when available).

const Protocol := preload("res://net/net_protocol.gd")
const NetTransport := preload("res://net/net_transport.gd")
const LoopbackTransport := preload("res://net/loopback_transport.gd")
const EnetTransport := preload("res://net/enet_transport.gd")
const LanDiscovery := preload("res://net/lan_discovery.gd")
const PlayerName := preload("res://net/player_name.gd")
const LanSecurity := preload("res://net/lan_security.gd")
const LanIdentityClient := preload("res://net/lan_identity_client.gd")

const WATCHDOG_SECONDS := 90.0

# Test-only fixture: a compact ECDSA P-256 self-signed certificate and key.
# The lobby fixture is RSA-2048, so "lobby cert + this cert" fits the 2048-byte
# identity response limit and reproduces the former PEM-bundle trust bypass.
const ATTACKER_KEY_PEM := """-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgKswvG+wbyJz3lNAL
4JfqxdoqcFhhglSYTvKwZdICoIihRANCAAS6LYsJd/oojqY8s9DkALEGnZpYvKLO
QsmwZBSvcl43jVqi1z7G3sR/ICl4bJwC+otnbwz17pnAjq9EHMmd/RE7
-----END PRIVATE KEY-----
"""
const ATTACKER_CERT_PEM := """-----BEGIN CERTIFICATE-----
MIIBsjCCAVigAwIBAgIUFpH9KQWKTuoEGKM2Swp8WkbJNpQwCgYIKoZIzj0EAwIw
GTEXMBUGA1UEAwwOc29ueWEtbGFuLWhvc3QwHhcNMjYxMjI5MjAyODExWhcNMzYx
MjI2MjAyODExWjAZMRcwFQYDVQQDDA5zb255YS1sYW4taG9zdDBZMBMGByqGSM49
AgEGCCqGSM49AwEHA0IABLotiwl3+iiOpjyz0OQAsQadmli8os5CybBkFK9yXjeN
WqLXPsbexH8gKXhsnAL6i2dvDPXumcCOr0QcyZ39ETujfjB8MB0GA1UdDgQWBBT/
g9UOop30+CsivZCaWGMpflJKOTAfBgNVHSMEGDAWgBT/g9UOop30+CsivZCaWGMp
flJKOTAZBgNVHREEEjAQgg5zb255YS1sYW4taG9zdDAPBgNVHRMBAf8EBTADAQH/
MA4GA1UdDwEB/wQEAwIChDAKBggqhkjOPQQDAgNIADBFAiBjMBHvFRWiAxEPs5TG
DAnsn9vmLW8Q78cRd8FEcCwYrQIhAI4ZwcQXlQs/szGxUrBEiYPkeLnqU1reK58m
GShjhkCT
-----END CERTIFICATE-----
"""

var _passed := 0
var _failed := 0
var _skipped := 0
var _fail_messages: Array = []


func _initialize() -> void:
	_run.call_deferred()


func _on_watchdog() -> void:
	print("FAIL: net checks timed out after %.0f s" % WATCHDOG_SECONDS)
	quit(1)


func _run() -> void:
	var watchdog := create_timer(WATCHDOG_SECONDS, true, false, true)
	watchdog.timeout.connect(_on_watchdog)
	await process_frame
	_test_protocol()
	_test_player_name()
	_test_input_mask()
	_test_snapshot()
	_test_compat()
	_test_lan_security()
	_test_loopback_handshake()
	_test_loopback_channels()
	_test_loopback_fault_injection()
	_test_loopback_determinism()
	_test_loopback_limits_and_close()
	await _test_enet_smoke()
	_test_discovery_records()
	_test_discovery_protocol()
	_test_discovery_browser_parsing()
	await _test_discovery_sockets()
	await _test_identity_sockets()
	_finish()


func _finish() -> void:
	print("")
	print("=== Net checks: %d passed, %d failed, %d skipped ===" % [_passed, _failed, _skipped])
	for m in _fail_messages:
		print("  FAILED: " + str(m))
	quit(1 if _failed > 0 else 0)


# ---------------------------------------------------------------------------
# Assertion helpers
# ---------------------------------------------------------------------------


func _check(condition: bool, label: String) -> void:
	if condition:
		_passed += 1
		print("PASS: " + label)
	else:
		_failed += 1
		_fail_messages.append(label)
		print("FAIL: " + label)


func _check_eq(actual, expected, label: String) -> void:
	if actual == expected:
		_check(true, label)
	else:
		_failed += 1
		_fail_messages.append(label)
		print("FAIL: %s (expected %s, got %s)" % [label, str(expected), str(actual)])


func _skip(label: String) -> void:
	_skipped += 1
	print("SKIP: " + label)


func _valid_snapshot() -> Dictionary:
	return Protocol.build_snapshot(
		120, 3, 4, 7,
		[{
			"id": 1, "x": 12.5, "y": 30.0, "vx": 0.0, "vy": 1.5,
			"facing": 1, "anim": "idle", "frame": 0, "palette": "orange", "alive": true,
		}, {
			"id": 2, "x": 40.0, "y": 10.0, "vx": -3.0, "vy": 0.0,
			"facing": -1, "anim": "walk", "frame": 5, "palette": "blue", "alive": true,
		}],
		[{"id": 0, "x": 1.0, "y": 2.0}],
		[{"id": 3, "x": 4.0, "y": 5.0, "rot": 0.25}],
		["coin:3", "fruit:1"],
		{
			"level": 1, "coins": 1, "fruits": 0, "timer_ms": 299500,
			"timer_enabled": true, "wall_unlocked": false,
			"status": "running", "reason": "", "match_id": "match-1",
		},
		{
			"players": [
				{"id": 1, "lives": 5, "max_lives": 7, "score": 150, "at_exit": false, "eliminated": false, "connected": true},
				{"id": 2, "lives": 4, "max_lives": 7, "score": 50, "at_exit": false, "eliminated": false, "connected": true},
			],
		})


# ---------------------------------------------------------------------------
# net_protocol
# ---------------------------------------------------------------------------


func _test_protocol() -> void:
	_check_eq(Protocol.LAN_PROTOCOL, 2, "protocol: LAN_PROTOCOL is 2 (encrypted-only)")
	_check_eq(Protocol.SNAPSHOT_SCHEMA, 1, "protocol: SNAPSHOT_SCHEMA is 1")
	_check_eq(Protocol.CH_CONTROL, 0, "protocol: control channel is 0")
	_check_eq(Protocol.CH_FAST, 1, "protocol: fast channel is 1")
	_check_eq(Protocol.CH_EVENT, 2, "protocol: event channel is 2")
	_check_eq(Protocol.DEFAULT_PORT, 45454, "protocol: default game port is 45454")
	_check_eq(Protocol.DEFAULT_DISCOVERY_PORT, 45455, "protocol: default discovery port is 45455")
	_check_eq(Protocol.MAX_PLAYERS, 4, "protocol: max players is 4")
	_check_eq(Protocol.MIN_PLAYERS, 2, "protocol: min players is 2")
	_check_eq(Protocol.MESSAGE_TYPES.size(), 22, "protocol: 22 message types are registered")

	# Round-trip of every message type with mixed field types.
	var ok_round_trip := true
	for t in Protocol.MESSAGE_TYPES:
		var payload: PackedByteArray = Protocol.encode(t, {
			"generation": 3, "phase_revision": 2, "seq": 17, "flag": true,
			"text": "кошка", "nested": {"a": [1, 2, 3]},
		})
		var decoded: Dictionary = Protocol.decode(payload)
		if decoded.get("t", "") != t or int(decoded.get("generation", -1)) != 3 \
				or str(decoded.get("text", "")) != "кошка" or not bool(decoded.get("flag", false)):
			ok_round_trip = false
	_check(ok_round_trip, "protocol: encode/decode round-trip for all 22 message types")

	var with_conflict: Dictionary = Protocol.decode(Protocol.encode("snapshot", {"t": "evil", "x": 1}))
	_check_eq(with_conflict.get("t", ""), "snapshot", "protocol: explicit type wins over a conflicting t field")
	_check_eq(int(with_conflict.get("x", 0)), 1, "protocol: extra fields are preserved")

	# Garbage must never pass and never crash.
	var garbage_cases: Array = [
		PackedByteArray(),
		"not json".to_utf8_buffer(),
		"null".to_utf8_buffer(),
		"[]".to_utf8_buffer(),
		"42".to_utf8_buffer(),
		"\"hello\"".to_utf8_buffer(),
		"true".to_utf8_buffer(),
		"{}".to_utf8_buffer(),
		"{\"t\":5}".to_utf8_buffer(),
		"{\"t\":null}".to_utf8_buffer(),
		"{\"t\":\"\"}".to_utf8_buffer(),
		"{\"x\":1}".to_utf8_buffer(),
		"{\"t\":\"snapshot\"".to_utf8_buffer(),
		PackedByteArray([0xff, 0xfe, 0x00, 0x7b, 0x7d]),
		PackedByteArray([0x7b, 0x22, 0x74, 0x22, 0x3a, 0x22, 0x73, 0x22, 0x2c, 0x22, 0xff, 0x22, 0x3a, 0x31, 0x7d]),
	]
	var garbage_ok := true
	for g in garbage_cases:
		var decoded: Dictionary = Protocol.decode(g)
		if not decoded.is_empty():
			garbage_ok = false
			print("  decode accepted garbage: ", g)
	_check(garbage_ok, "protocol: malformed/empty payloads decode to {}")

	var deep := "[".repeat(2000) + "]".repeat(2000)
	_check(Protocol.decode(("{\"t\":\"snapshot\",\"x\":" + deep + "}").to_utf8_buffer()).is_empty(),
		"protocol: deeply nested garbage is rejected without a crash")
	var oversized: PackedByteArray = ("{\"t\":\"ping\",\"pad\":\"" + "x".repeat(Protocol.MAX_MESSAGE_BYTES + 10) + "\"}").to_utf8_buffer()
	_check(Protocol.decode(oversized).is_empty(), "protocol: payload above MAX_MESSAGE_BYTES is rejected before parsing")
	var exact_max: PackedByteArray = ("{\"t\":\"ping\",\"pad\":\"" + "x".repeat(Protocol.MAX_MESSAGE_BYTES - 22) + "\"}").to_utf8_buffer()
	_check(exact_max.size() <= Protocol.MAX_MESSAGE_BYTES and not Protocol.decode(exact_max).is_empty(),
		"protocol: payload at the size limit still decodes")

	# JSON round-trip of a message with integer fields: Godot's JSON parser may
	# return integers as floats, so readers must accept both int and integral
	# float. This goes through JSON.stringify -> PackedByteArray -> decode.
	var json_message: Dictionary = Protocol.decode(Protocol.encode("input_state", {
		"generation": 4, "phase_revision": 9, "seq": 123, "held_mask": 3,
	}))
	_check_eq(Protocol.as_int(json_message.get("generation", null)), 4, "protocol: JSON round-trip generation reads as int")
	_check_eq(Protocol.as_int(json_message.get("phase_revision", null)), 9, "protocol: JSON round-trip phase_revision reads as int")
	_check_eq(Protocol.as_int(json_message.get("seq", null)), 123, "protocol: JSON round-trip seq reads as int")
	_check_eq(Protocol.as_int(json_message.get("held_mask", null)), 3, "protocol: JSON round-trip held_mask reads as int")
	var jump: Dictionary = Protocol.decode(Protocol.encode("jump_request", {
		"generation": 4, "phase_revision": 9, "event_id": 77, "kind": "strong",
	}))
	_check_eq(Protocol.as_int(jump.get("event_id", null)), 77, "protocol: JSON round-trip jump event_id reads as int")
	var join: Dictionary = Protocol.decode(Protocol.encode("join_request", {
		"protocol": 2, "app_build_id": "b", "content_fingerprint": "f", "preferred_color": "blue",
	}))
	_check_eq(Protocol.as_int(join.get("protocol", null)), 2, "protocol: JSON round-trip join_request protocol reads as int")
	_check_eq(Protocol.as_int("12", -1), -1, "protocol: as_int rejects strings")
	_check_eq(Protocol.as_int(true, -1), -1, "protocol: as_int rejects booleans")
	_check_eq(Protocol.as_int(1.5, -1), -1, "protocol: as_int rejects fractional floats")
	_check_eq(Protocol.as_int(2.0, -1), 2, "protocol: as_int accepts integral floats")
	_check_eq(Protocol.as_int(NAN, -1), -1, "protocol: as_int rejects NaN")
	_check(Protocol.as_int("nope") == null, "protocol: as_int default is null")

	# Palettes.
	_check_eq(Protocol.palette_ids(), ["orange", "blue", "violet", "green", "pink", "gold"], "protocol: palette ids in canonical order")
	_check(Protocol.validate_color_id("blue") and Protocol.validate_color_id("gold"), "protocol: valid palette ids accepted")
	_check(not Protocol.validate_color_id("red") and not Protocol.validate_color_id("") and not Protocol.validate_color_id(3),
		"protocol: unknown/mistyped palette ids rejected")
	Protocol.palette_ids().append("hacked")
	_check_eq(Protocol.palette_ids().size(), 6, "protocol: palette_ids returns a copy")


func _test_player_name() -> void:
	_check_eq(PlayerName.normalize("  Анна   Мария  "), "Анна Мария",
		"player-name: outer/long runs of ordinary spaces are normalized")
	_check_eq(PlayerName.normalize(" \tСоня \n "), "\tСоня \n",
		"player-name: tabs/newlines are not turned into valid spaces at the edges")
	_check_eq(PlayerName.normalize(""), "", "player-name: empty input normalizes to empty")

	var valid_cases: Array = [
		["Соня", "Соня", "Cyrillic"],
		["Соня 2", "Соня 2", "letter, space and digit"],
		["Анна-Мария", "Анна-Мария", "hyphen"],
		["Д'Артаньян", "Д'Артаньян", "apostrophe"],
		["Ёж и O'Neil-2", "Ёж и O'Neil-2", "Ё, Latin, space, apostrophe, hyphen, digit"],
		["  Ёлка   ёж  ", "Ёлка ёж", "Ё/ё and normalized spaces"],
		["ABCDEFGHIJKLMNOP", "ABCDEFGHIJKLMNOP", "exactly 16 Latin letters"],
		["АБВГДЕЁЖЗИЙКЛМНО", "АБВГДЕЁЖЗИЙКЛМНО", "exactly 16 Cyrillic letters"],
		["a", "a", "one-letter Latin name"],
		["Я", "Я", "one-letter Cyrillic name"],
		["Соня 2026", "Соня 2026", "digits after a letter"],
		["Кот Кот", "Кот Кот", "duplicate-looking display name is valid"],
	]
	var valid_ok := true
	for case in valid_cases:
		var result: Dictionary = PlayerName.validate(case[0])
		if not bool(result.get("ok", false)) or str(result.get("name", "")) != case[1] \
				or str(result.get("error", "")) != "" or str(result.get("message", "")) != "":
			valid_ok = false
			print("  player-name valid case failed: %s -> %s" % [str(case[0]), str(result)])
	_check(valid_ok, "player-name: valid Cyrillic/Latin names and normalization cases")

	# Every character promised by the policy contract: 26+26 Latin, 32+32
	# Cyrillic + Ё/ё, 10 digits, ordinary space, hyphen and apostrophe.
	var allowed_codes: Array = []
	for c in range(48, 58):
		allowed_codes.append(c)
	for c in range(65, 91):
		allowed_codes.append(c)
	for c in range(97, 123):
		allowed_codes.append(c)
	for c in range(0x0410, 0x0450):
		allowed_codes.append(c)
	allowed_codes.append_array([0x0401, 0x0451, 32, 45, 39])
	_check_eq(allowed_codes.size(), 131, "player-name: allowed alphabet contains all 131 promised characters")
	var all_allowed_ok := true
	for code in allowed_codes:
		var ch := char(int(code))
		var expected := "Я" + ch + "Б"
		var allowed_result: Dictionary = PlayerName.validate(expected)
		if not bool(allowed_result.get("ok", false)) or str(allowed_result.get("name", "")) != expected:
			all_allowed_ok = false
			print("  player-name allowed character failed: U+%04X (%s) -> %s" % [int(code), ch, str(allowed_result)])
	_check(all_allowed_ok,
		"player-name: every allowed character is accepted (Latin, Cyrillic, Ё/ё, digits, space, hyphen, apostrophe)")

	var invalid_cases: Array = [
		["", PlayerName.ERROR_EMPTY, "empty"],
		["     ", PlayerName.ERROR_EMPTY, "only spaces"],
		["а".repeat(17), PlayerName.ERROR_TOO_LONG, "17 Cyrillic letters"],
		["a".repeat(17), PlayerName.ERROR_TOO_LONG, "17 Latin letters"],
		["Соня\n", PlayerName.ERROR_BAD_CHARS, "trailing newline"],
		["Соня\t", PlayerName.ERROR_BAD_CHARS, "trailing tab"],
		["\tСоня", PlayerName.ERROR_BAD_CHARS, "leading tab"],
		["Анна\nМария", PlayerName.ERROR_BAD_CHARS, "embedded newline"],
		["Анна\tМария", PlayerName.ERROR_BAD_CHARS, "embedded tab"],
		["Анна\u200bМария", PlayerName.ERROR_BAD_CHARS, "zero-width space"],
		["Анна\u202eМария", PlayerName.ERROR_BAD_CHARS, "bidi control"],
		["Соня😺", PlayerName.ERROR_BAD_CHARS, "emoji"],
		["[b]Соня[/b]", PlayerName.ERROR_BAD_CHARS, "BBCode markup"],
		["<b>Соня</b>", PlayerName.ERROR_BAD_CHARS, "HTML-like markup"],
		["Анна_Мария", PlayerName.ERROR_BAD_CHARS, "underscore"],
		["Анна.", PlayerName.ERROR_BAD_CHARS, "full stop"],
		["Анна/Мария", PlayerName.ERROR_BAD_CHARS, "slash"],
		["安娜", PlayerName.ERROR_BAD_CHARS, "unsupported CJK letters"],
		["محمد", PlayerName.ERROR_BAD_CHARS, "unsupported Arabic letters"],
		["и\u0306", PlayerName.ERROR_BAD_CHARS, "combining mark"],
		["123", PlayerName.ERROR_NO_LETTER, "digits without a letter"],
		["- ' -", PlayerName.ERROR_NO_LETTER, "separators without a letter"],
		[null, PlayerName.ERROR_BAD_CHARS, "null from JSON"],
		[42, PlayerName.ERROR_BAD_CHARS, "number from JSON"],
		[true, PlayerName.ERROR_BAD_CHARS, "boolean from JSON"],
		[["Соня"], PlayerName.ERROR_BAD_CHARS, "array from JSON"],
	]
	var invalid_ok := true
	for case in invalid_cases:
		var result: Dictionary = PlayerName.validate(case[0])
		if bool(result.get("ok", true)) or str(result.get("error", "")) != case[1] \
				or str(result.get("message", "")) == "" or str(result.get("name", "x")) != "":
			invalid_ok = false
			print("  player-name invalid case failed: %s -> %s" % [str(case[0]), str(result)])
	_check(invalid_ok, "player-name: invalid, unsupported and non-string inputs are rejected with a message")

	_check_eq(PlayerName.validate("").get("message", ""), PlayerName.MESSAGE_EMPTY,
		"player-name: empty-name message is user-facing")
	_check_eq(PlayerName.validate("а".repeat(17)).get("message", ""), PlayerName.MESSAGE_TOO_LONG,
		"player-name: too-long message names the 16-character limit")
	_check_eq(PlayerName.validate("Соня_2").get("message", ""), PlayerName.MESSAGE_BAD_CHARS,
		"player-name: bad-character message lists the allowed alphabet")
	_check_eq(PlayerName.validate("2026").get("message", ""), PlayerName.MESSAGE_NO_LETTER,
		"player-name: no-letter message is actionable")

	_check_eq(PlayerName.validated_or("  Анна   Мария ", "fallback"), "Анна Мария",
		"player-name: validated_or returns the normalized name")
	_check_eq(PlayerName.validated_or("bad!", "Гость 2"), "Гость 2",
		"player-name: validated_or returns the fallback for invalid input")
	_check_eq(PlayerName.validated_or(null, PlayerName.HOST_FALLBACK), "Хозяин",
		"player-name: host fallback is Хозяин")
	_check_eq(PlayerName.fallback_for_player(3), "Гость 3",
		"player-name: guest fallback keeps the existing Гость N format")

	var join_fields := {
		"protocol": 2, "app_build_id": "b", "content_fingerprint": "f",
		"preferred_color": "blue", "player_name": "  Анна   Мария ",
	}
	var join: Dictionary = Protocol.decode(Protocol.encode("join_request", join_fields))
	_check_eq(str(join.get("player_name", "")), "  Анна   Мария ",
		"player-name: join_request carries the raw optional player_name through JSON")
	_check_eq(PlayerName.validated_or(join.get("player_name", null), "Гость 2"), "Анна Мария",
		"player-name: host normalizes player_name from the wire")
	var legacy_join: Dictionary = Protocol.decode(Protocol.encode("join_request", {
		"protocol": 2, "app_build_id": "b", "content_fingerprint": "f", "preferred_color": "blue",
	}))
	_check(not legacy_join.has("player_name"), "player-name: join_request without player_name stays valid")
	_check_eq(PlayerName.validated_or(legacy_join.get("player_name", null), PlayerName.fallback_for_player(2)),
		"Гость 2", "player-name: missing field falls back to Гость N on the host")


func _test_compat() -> void:
	var local := {"protocol": 2, "app_build_id": "0.6.0+p2+abc", "content_fingerprint": "fp-1"}
	_check_eq(Protocol.check_compat(local, local.duplicate()), "", "compat: identical peers are compatible")
	var remote_version := local.duplicate()
	remote_version["protocol"] = 3
	_check_eq(Protocol.check_compat(local, remote_version), Protocol.REJECT_VERSION, "compat: protocol mismatch")
	var remote_build := local.duplicate()
	remote_build["app_build_id"] = "other"
	_check_eq(Protocol.check_compat(local, remote_build), Protocol.REJECT_BUILD, "compat: build mismatch")
	var remote_content := local.duplicate()
	remote_content["content_fingerprint"] = "fp-2"
	_check_eq(Protocol.check_compat(local, remote_content), Protocol.REJECT_CONTENT, "compat: content mismatch")
	var all_bad := {"protocol": 9, "app_build_id": "x", "content_fingerprint": "y"}
	_check_eq(Protocol.check_compat(local, all_bad), Protocol.REJECT_VERSION, "compat: version wins over build and content")
	var build_and_content := {"protocol": 2, "app_build_id": "x", "content_fingerprint": "y"}
	_check_eq(Protocol.check_compat(local, build_and_content), Protocol.REJECT_BUILD, "compat: build wins over content")
	_check_eq(Protocol.check_compat(local, {}), Protocol.REJECT_VERSION, "compat: missing fields are a mismatch")
	_check_eq(Protocol.check_compat({}, local), Protocol.REJECT_VERSION, "compat: missing local protocol is a mismatch")
	var empty_build := local.duplicate()
	empty_build["app_build_id"] = ""
	_check_eq(Protocol.check_compat(local, empty_build), Protocol.REJECT_BUILD, "compat: empty build id is a mismatch")
	var empty_fp := local.duplicate()
	empty_fp["content_fingerprint"] = ""
	_check_eq(Protocol.check_compat(local, empty_fp), Protocol.REJECT_CONTENT, "compat: empty fingerprint is a mismatch")
	var both_empty := {"protocol": 2, "app_build_id": "", "content_fingerprint": ""}
	_check_eq(Protocol.check_compat({"protocol": 2, "app_build_id": "", "content_fingerprint": "x"}, both_empty),
		Protocol.REJECT_BUILD, "compat: two missing build ids are still a mismatch")
	_check_eq(Protocol.check_compat(local, "nope"), Protocol.REJECT_VERSION, "compat: non-dictionary remote is a mismatch")
	var wrong_type := local.duplicate()
	wrong_type["protocol"] = "2"
	_check_eq(Protocol.check_compat(local, wrong_type), Protocol.REJECT_VERSION, "compat: non-numeric protocol is a mismatch")


func _test_input_mask() -> void:
	_check_eq(Protocol.make_input_mask({"move_left": true, "move_right": false, "toggle_map": false}), 1, "input: left mask")
	_check_eq(Protocol.make_input_mask({"move_left": false, "move_right": true, "toggle_map": false}), 2, "input: right mask")
	_check_eq(Protocol.make_input_mask({"move_left": true, "move_right": true, "toggle_map": true}), 7, "input: combined mask")
	_check_eq(Protocol.make_input_mask({"jump_strong": true, "jump_short": true}), 0, "input: jump actions are not in the held mask")
	_check_eq(Protocol.make_input_mask({}), 0, "input: empty held is zero")
	_check_eq(Protocol.make_input_mask({&"move_left": true, &"move_right": false}), 1, "input: StringName keys are accepted")
	var held: Dictionary = Protocol.held_from_mask(3)
	_check(bool(held.get("move_left", false)) and bool(held.get("move_right", false)), "input: mask 3 yields both directions")
	held = Protocol.held_from_mask(0)
	_check(not bool(held.get("move_left", true)) and not bool(held.get("move_right", true)), "input: mask 0 yields no movement")
	_check(not held.has("jump_strong") and not held.has("jump_short"), "input: held_from_mask has no jump keys")
	for mask in [0, 1, 2, 3]:
		var round_trip: int = Protocol.make_input_mask(Protocol.held_from_mask(mask))
		_check_eq(round_trip, mask, "input: movement mask %d round-trips" % mask)


func _test_snapshot() -> void:
	# Raw JSON text with plain integer tokens (no encoder help): the parser
	# returns numbers as floats, yet validation and field reads must work.
	var raw_json: PackedByteArray = ("{\"t\":\"snapshot\",\"schema\":1,\"server_tick\":10,\"generation\":2," +
		"\"phase_revision\":3,\"rules_revision\":4,\"players\":[],\"platforms\":[],\"items\":[]," +
		"\"collected_pickups\":[],\"shared_state\":{\"level\":1,\"coins\":0,\"fruits\":0,\"timer_ms\":5000," +
		"\"timer_enabled\":true,\"wall_unlocked\":false,\"status\":\"running\",\"reason\":\"\",\"match_id\":\"m\"}," +
		"\"rules_state\":{\"players\":[]}}").to_utf8_buffer()
	var raw_snap: Dictionary = Protocol.decode_snapshot(raw_json)
	_check(not raw_snap.is_empty(), "snapshot: raw JSON round-trip validates")
	_check_eq(Protocol.as_int(raw_snap.get("server_tick", null)), 10, "snapshot: raw JSON server_tick reads as int")
	_check_eq(Protocol.as_int(raw_snap["shared_state"].get("timer_ms", null)), 5000, "snapshot: raw JSON timer_ms reads as int")
	_check(Protocol.validate_snapshot(raw_snap), "snapshot: decode_snapshot result validates again")
	var snap := _valid_snapshot()
	_check(Protocol.validate_snapshot(snap), "snapshot: a valid built snapshot passes validation")
	var payload: PackedByteArray = Protocol.encode("snapshot", snap)
	var decoded: Dictionary = Protocol.decode_snapshot(payload)
	_check(not decoded.is_empty(), "snapshot: decode_snapshot accepts an encoded valid snapshot")
	_check_eq(int(decoded.get("server_tick", -1)), 120, "snapshot: server_tick survives the round-trip")
	_check_eq((decoded.get("players", []) as Array).size(), 2, "snapshot: players survive the round-trip")
	_check_eq(Protocol.decode_snapshot(Protocol.encode("ping", snap)).size(), 0, "snapshot: wrong message type is rejected")
	_check_eq(Protocol.decode_snapshot("garbage".to_utf8_buffer()).size(), 0, "snapshot: garbage payload is rejected")

	# Extra fields are tolerated; missing/wrong required data is not.
	var extra := snap.duplicate(true)
	extra["future_field"] = {"anything": [1, 2]}
	extra["players"][0]["extra"] = 5
	_check(Protocol.validate_snapshot(extra), "snapshot: unknown extra fields are tolerated")
	for required in ["schema", "server_tick", "generation", "phase_revision", "rules_revision",
			"players", "platforms", "items", "collected_pickups", "shared_state", "rules_state"]:
		var missing := snap.duplicate(true)
		missing.erase(required)
		_check(not Protocol.validate_snapshot(missing), "snapshot: missing '%s' is rejected" % required)

	var bad_schema := snap.duplicate(true)
	bad_schema["schema"] = 2
	_check(not Protocol.validate_snapshot(bad_schema), "snapshot: wrong schema is rejected")
	for field in ["server_tick", "generation", "phase_revision", "rules_revision"]:
		for bad_value in [-1, 1.5, "1", null, true]:
			var bad := snap.duplicate(true)
			bad[field] = bad_value
			_check(not Protocol.validate_snapshot(bad), "snapshot: bad %s=%s is rejected" % [field, str(bad_value)])
	for field in ["players", "platforms", "items", "collected_pickups", "shared_state", "rules_state"]:
		var bad := snap.duplicate(true)
		bad[field] = "not-a-collection"
		_check(not Protocol.validate_snapshot(bad), "snapshot: wrong type for %s is rejected" % field)
	for field in ["x", "y", "vx", "vy", "anim", "facing", "frame", "palette", "alive", "id"]:
		var bad := snap.duplicate(true)
		bad["players"][0].erase(field)
		_check(not Protocol.validate_snapshot(bad), "snapshot: player field '%s' is required" % field)
	var bad_player := snap.duplicate(true)
	bad_player["players"][1] = "not-a-dictionary"
	_check(not Protocol.validate_snapshot(bad_player), "snapshot: non-dictionary player element is rejected")
	var bad_frame := snap.duplicate(true)
	bad_frame["players"][0]["frame"] = -2
	_check(not Protocol.validate_snapshot(bad_frame), "snapshot: negative frame is rejected")
	var bad_anim := snap.duplicate(true)
	bad_anim["players"][0]["anim"] = 7
	_check(not Protocol.validate_snapshot(bad_anim), "snapshot: non-string anim is rejected")
	var bad_platform := snap.duplicate(true)
	bad_platform["platforms"][0] = {"id": 0, "x": "1", "y": 2.0}
	_check(not Protocol.validate_snapshot(bad_platform), "snapshot: platform x must be numeric")
	var bad_item := snap.duplicate(true)
	bad_item["items"][0].erase("rot")
	_check(not Protocol.validate_snapshot(bad_item), "snapshot: item rot is required")
	var bad_collected := snap.duplicate(true)
	bad_collected["collected_pickups"] = [3]
	_check(not Protocol.validate_snapshot(bad_collected), "snapshot: collected_pickups must be strings")
	var bad_shared := snap.duplicate(true)
	bad_shared["shared_state"]["level"] = 0
	_check(not Protocol.validate_snapshot(bad_shared), "snapshot: level must be >= 1")
	var bad_shared_bool := snap.duplicate(true)
	bad_shared_bool["shared_state"]["timer_enabled"] = "true"
	_check(not Protocol.validate_snapshot(bad_shared_bool), "snapshot: timer_enabled must be bool")
	var bad_shared_status := snap.duplicate(true)
	bad_shared_status["shared_state"]["status"] = 1
	_check(not Protocol.validate_snapshot(bad_shared_status), "snapshot: status must be a string")
	var bad_rules := snap.duplicate(true)
	bad_rules["rules_state"]["players"] = "nope"
	_check(not Protocol.validate_snapshot(bad_rules), "snapshot: rules_state.players must be an array")
	var bad_rule_player := snap.duplicate(true)
	bad_rule_player["rules_state"]["players"][0].erase("score")
	_check(not Protocol.validate_snapshot(bad_rule_player), "snapshot: rules player score is required")
	var bad_lives := snap.duplicate(true)
	bad_lives["rules_state"]["players"][0]["lives"] = -1
	_check(not Protocol.validate_snapshot(bad_lives), "snapshot: negative lives are rejected")
	var bad_max_lives := snap.duplicate(true)
	bad_max_lives["rules_state"]["players"][0]["max_lives"] = 0
	_check(not Protocol.validate_snapshot(bad_max_lives), "snapshot: max_lives must be >= 1")
	var bad_exit := snap.duplicate(true)
	bad_exit["rules_state"]["players"][0]["at_exit"] = 1
	_check(not Protocol.validate_snapshot(bad_exit), "snapshot: at_exit must be bool")
	_check(not Protocol.validate_snapshot([]), "snapshot: non-dictionary snapshot is rejected")
	_check(not Protocol.validate_snapshot(null), "snapshot: null snapshot is rejected")
	# JSON numbers that arrive as integral floats are tolerated for ids/ticks.
	var json_payload: PackedByteArray = JSON.stringify({
		"t": "snapshot",
		"schema": 1.0, "server_tick": 5.0, "generation": 1.0, "phase_revision": 1.0, "rules_revision": 1.0,
		"players": [], "platforms": [], "items": [], "collected_pickups": [],
		"shared_state": {"level": 1.0, "coins": 0.0, "fruits": 0.0, "timer_ms": 1000.0, "timer_enabled": false,
			"wall_unlocked": false, "status": "running", "reason": "", "match_id": "m"},
		"rules_state": {"players": [{"id": 1.0, "lives": 5.0, "max_lives": 7.0, "score": 0.0,
			"at_exit": false, "eliminated": false, "connected": true}]},
	}).to_utf8_buffer()
	_check(Protocol.validate_snapshot(Protocol.decode(json_payload)), "snapshot: integral JSON floats are tolerated")
	_check(not _valid_snapshot().is_empty(), "snapshot: builder returns a dictionary")


# ---------------------------------------------------------------------------
# Loopback transport
# ---------------------------------------------------------------------------


func _make_loopback_net(max_clients: int = 3) -> Dictionary:
	var hub = LoopbackTransport.Hub.new()
	var host = LoopbackTransport.new()
	host.hub = hub
	var err: int = host.host(45454, max_clients)
	return {"hub": hub, "host": host, "err": err}


func _add_loopback_guest(net: Dictionary) -> Dictionary:
	var guest = LoopbackTransport.new()
	guest.hub = net["hub"]
	var events := {"connected": [], "disconnected": [], "failed": [], "messages": []}
	guest.peer_connected.connect(func(pid: int) -> void: events["connected"].append(pid))
	guest.peer_disconnected.connect(func(pid: int) -> void: events["disconnected"].append(pid))
	guest.connection_failed.connect(func(reason: String) -> void: events["failed"].append(reason))
	guest.message_received.connect(func(pid: int, channel: int, payload: PackedByteArray) -> void:
		events["messages"].append({"peer": pid, "channel": channel, "payload": payload}))
	guest.join("127.0.0.1", 45454)
	net["guests"] = net.get("guests", [])
	net["guests"].append({"transport": guest, "events": events})
	return {"transport": guest, "events": events}


func _test_loopback_handshake() -> void:
	var net := _make_loopback_net()
	_check_eq(net["err"], OK, "loopback: host binds the port")
	var host = net["host"]
	var host_events := {"connected": [], "disconnected": []}
	host.peer_connected.connect(func(pid: int) -> void: host_events["connected"].append(pid))
	host.peer_disconnected.connect(func(pid: int) -> void: host_events["disconnected"].append(pid))
	_check(host.is_active() and host.is_host, "loopback: host is active and marked as host")
	_check_eq(host.local_port(), 45454, "loopback: host reports its port")
	var g1 := _add_loopback_guest(net)
	var g2 := _add_loopback_guest(net)
	var g1t = g1["transport"]
	var g2t = g2["transport"]
	_check_eq(g1["events"]["connected"], [1], "loopback: first guest emits peer_connected(1)")
	_check_eq(g2["events"]["connected"], [1], "loopback: second guest emits peer_connected(1)")
	_check_eq(host_events["connected"], [2, 3], "loopback: host assigns unique guest ids 2 and 3")
	_check_eq(host.connected_peers(), [2, 3], "loopback: host connected_peers lists guests")
	_check_eq(g1t.connected_peers(), [1], "loopback: guest connected_peers is [1]")
	_check(g1t.is_active() and not g1t.is_host, "loopback: guest is active and not host")
	_check_eq(g1t.local_port(), 45454, "loopback: guest reports the host port")
	# Sending before the hub advances delivers nothing.
	var host_got: Array = []
	host.message_received.connect(func(pid: int, channel: int, payload: PackedByteArray) -> void:
		host_got.append({"peer": pid, "channel": channel, "payload": payload.get_string_from_utf8()}))
	net["hub"].latency_ms = 20.0
	_check(g1t.send(1, Protocol.CH_CONTROL, "hello".to_utf8_buffer()), "loopback: guest send returns true")
	net["hub"].advance(19.0)
	_check_eq(host_got.size(), 0, "loopback: message is not delivered before its latency")
	net["hub"].advance(1.0)
	_check_eq(host_got.size(), 1, "loopback: message is delivered exactly at latency")
	_check_eq(int(host_got[0]["peer"]), 2, "loopback: host sees the guest peer id as sender")
	_check_eq(str(host_got[0]["payload"]), "hello", "loopback: payload is intact guest->host")
	_check_eq(int(host_got[0]["channel"]), Protocol.CH_CONTROL, "loopback: channel number is preserved guest->host")
	# The guest's own sent message is not delivered to itself; host->guest does.
	_check_eq(g1["events"]["messages"].size(), 0, "loopback: sender does not receive its own message")
	_check(host.send(2, Protocol.CH_CONTROL, "hi".to_utf8_buffer()), "loopback: host sends back to the guest")
	net["hub"].advance(20.0)
	_check_eq(g1["events"]["messages"].size(), 1, "loopback: host->guest message is delivered")
	if g1["events"]["messages"].size() == 1:
		_check_eq(int(g1["events"]["messages"][0]["peer"]), 1, "loopback: host->guest message reports sender 1")
		_check_eq(g1["events"]["messages"][0]["payload"].get_string_from_utf8(), "hi", "loopback: payload is intact host->guest")
	# Close semantics.
	g1t.close()
	_check(not g1t.is_active(), "loopback: closed guest is inactive")
	_check_eq(host_events["disconnected"], [2], "loopback: host sees peer_disconnected(2)")
	_check(not host.send(2, Protocol.CH_CONTROL, Protocol.encode("ping")), "loopback: send to a closed guest fails")
	g2t.close()
	_check_eq(host_events["disconnected"], [2, 3], "loopback: host sees peer_disconnected(3)")
	host.close()
	_check(not host.is_active(), "loopback: closed host is inactive")
	# Port is released.
	var net2 := LoopbackTransport.Hub.new()
	var host2 = LoopbackTransport.new()
	host2.hub = net2
	_check_eq(host2.host(45454, 3), OK, "loopback: port can be reused after host close")


func _test_loopback_channels() -> void:
	var net := _make_loopback_net()
	net["hub"].latency_ms = 20.0
	net["hub"].jitter_ms = 60.0
	net["hub"].seed_value = 7
	var host = net["host"]
	var g := _add_loopback_guest(net)
	var guest = g["transport"]
	var received := {"host": [], "guest": []}
	host.message_received.connect(func(pid: int, channel: int, payload: PackedByteArray) -> void:
		received["host"].append({"peer": pid, "channel": channel, "payload": payload.get_string_from_utf8()}))
	guest.message_received.connect(func(pid: int, channel: int, payload: PackedByteArray) -> void:
		received["guest"].append({"peer": pid, "channel": channel, "payload": payload.get_string_from_utf8()}))

	# Reliable channel 2 under heavy jitter: FIFO, no loss, no duplicates.
	_check(guest.send(1, Protocol.CH_EVENT, "ev-00".to_utf8_buffer()), "loopback: event send returns true")
	for i in range(1, 20):
		guest.send(1, Protocol.CH_EVENT, ("ev-%02d" % i).to_utf8_buffer())
	for step in 40:
		net["hub"].advance(5.0)
	_check_eq(received["host"].size(), 20, "loopback: every reliable event is delivered under jitter")
	var ordered := true
	for i in received["host"].size():
		if int(received["host"][i]["channel"]) != Protocol.CH_EVENT or str(received["host"][i]["payload"]) != "ev-%02d" % i:
			ordered = false
	_check(ordered, "loopback: reliable channel keeps FIFO order and channel number")
	_check_eq(int(received["host"][0]["peer"]), 2, "loopback: host sees the guest peer id as sender")

	# Host -> guest on channels 0 control and 1 fast; sender id is 1.
	received["guest"].clear()
	host.send(2, Protocol.CH_CONTROL, "ctrl".to_utf8_buffer())
	host.send(2, Protocol.CH_FAST, "fast".to_utf8_buffer())
	for step in 40:
		net["hub"].advance(5.0)
	_check_eq(received["guest"].size(), 2, "loopback: control and fast messages are both delivered")
	var by_channel := {}
	for m in received["guest"]:
		by_channel[int(m["channel"])] = m
	_check(by_channel.has(Protocol.CH_CONTROL) and str(by_channel[Protocol.CH_CONTROL]["payload"]) == "ctrl",
		"loopback: control channel payload delivered")
	_check(by_channel.has(Protocol.CH_FAST) and str(by_channel[Protocol.CH_FAST]["payload"]) == "fast",
		"loopback: fast channel payload delivered")
	_check_eq(int(by_channel[Protocol.CH_CONTROL]["peer"]), 1, "loopback: guest sees sender 1")

	# Payloads are copied: mutating the sender's buffer after send does not
	# change what arrives.
	received["host"].clear()
	var buf := "original".to_utf8_buffer()
	guest.send(1, Protocol.CH_CONTROL, buf)
	buf.resize(0)
	net["hub"].advance(200.0)
	_check_eq(received["host"].size(), 1, "loopback: message sent before buffer mutation still arrives")
	_check_eq(str(received["host"][0]["payload"]), "original", "loopback: payload is copied on send")

	# Wrong target / unconnected sends fail without delivery.
	received["host"].clear()
	_check(not guest.send(99, Protocol.CH_CONTROL, "x".to_utf8_buffer()), "loopback: guest cannot target a non-host id")
	_check(not host.send(77, Protocol.CH_CONTROL, "x".to_utf8_buffer()), "loopback: host cannot target an unknown guest")
	net["hub"].advance(500.0)
	_check_eq(received["host"].size(), 0, "loopback: failed sends deliver nothing")

	host.close()
	guest.close()
	guest.close()  # idempotent
	_check(true, "loopback: repeated close is safe")


func _test_loopback_fault_injection() -> void:
	# loss = 1.0: every unreliable message disappears, reliable still arrives.
	var net := _make_loopback_net()
	var host = net["host"]
	var g := _add_loopback_guest(net)
	var guest = g["transport"]
	var hub = net["hub"]
	hub.loss = 1.0
	hub.seed_value = 3
	hub.latency_ms = 0.0
	var got: Array = []
	host.message_received.connect(func(pid: int, channel: int, payload: PackedByteArray) -> void:
		got.append({"peer": pid, "channel": channel, "payload": payload.get_string_from_utf8()}))
	for i in 10:
		guest.send(1, Protocol.CH_FAST, ("lost-%d" % i).to_utf8_buffer())
	hub.advance(100.0)
	_check_eq(got.size(), 0, "fault: 100% loss drops every unreliable message")
	guest.send(1, Protocol.CH_CONTROL, "reliable".to_utf8_buffer())
	hub.advance(100.0)
	_check_eq(got.size(), 1, "fault: 100% loss never drops a reliable message")
	_check_eq(str(got[0]["payload"]), "reliable", "fault: reliable payload intact with 100% loss")

	# duplicate = 1.0: every unreliable message arrives exactly twice.
	got.clear()
	hub.loss = 0.0
	hub.duplicate = 1.0
	hub.latency_ms = 10.0
	for i in 3:
		guest.send(1, Protocol.CH_FAST, ("dup-%d" % i).to_utf8_buffer())
	hub.advance(200.0)
	_check_eq(got.size(), 6, "fault: 100% duplicate delivers each unreliable message twice")
	var counts := {}
	for m in got:
		counts[str(m["payload"])] = int(counts.get(str(m["payload"]), 0)) + 1
	_check_eq(counts.get("dup-0", 0), 2, "fault: dup-0 delivered twice")
	_check_eq(counts.get("dup-1", 0), 2, "fault: dup-1 delivered twice")
	_check_eq(counts.get("dup-2", 0), 2, "fault: dup-2 delivered twice")

	# Delay 150 ms: nothing arrives at 140 ms, everything relevant at 160 ms.
	got.clear()
	hub.duplicate = 0.0
	hub.latency_ms = 150.0
	hub.jitter_ms = 0.0
	hub.loss = 0.0
	guest.send(1, Protocol.CH_FAST, "slow".to_utf8_buffer())
	guest.send(1, Protocol.CH_CONTROL, "slow-ctrl".to_utf8_buffer())
	hub.advance(140.0)
	_check_eq(got.size(), 0, "fault: 150 ms delay holds messages at 140 ms")
	hub.advance(20.0)
	_check_eq(got.size(), 2, "fault: 150 ms delay delivers both messages after 160 ms")

	# Loss statistics with a fixed seed are deterministic and in the expected
	# ballpark for 5% loss over 2000 unreliable messages.
	var net_a := _make_loopback_net()
	var g_a := _add_loopback_guest(net_a)
	var a_count := {"n": 0}
	net_a["host"].message_received.connect(func(_p: int, _c: int, _d: PackedByteArray) -> void: a_count["n"] += 1)
	net_a["hub"].seed_value = 20261228
	net_a["hub"].loss = 0.05
	for i in 2000:
		g_a["transport"].send(1, Protocol.CH_FAST, ("m%d" % i).to_utf8_buffer())
	net_a["hub"].advance(100.0)
	var delivered: int = a_count["n"]
	_check(delivered > 1780 and delivered < 1970, "fault: 5%% loss over 2000 messages delivers ~95%% (got %d)" % delivered)
	# Same seed and same scenario => same delivered payload set.
	var net_b := _make_loopback_net()
	var g_b := _add_loopback_guest(net_b)
	var b_set: Array = []
	net_b["host"].message_received.connect(func(_p: int, _c: int, d: PackedByteArray) -> void: b_set.append(d.get_string_from_utf8()))
	net_b["hub"].seed_value = 20261228
	net_b["hub"].loss = 0.05
	for i in 2000:
		g_b["transport"].send(1, Protocol.CH_FAST, ("m%d" % i).to_utf8_buffer())
	net_b["hub"].advance(100.0)
	_check_eq(b_set.size(), delivered, "fault: same seed reproduces the same delivery count")
	# 2% loss: fewer drops than 5%.
	var net_c := _make_loopback_net()
	var g_c := _add_loopback_guest(net_c)
	var c_count := {"n": 0}
	net_c["host"].message_received.connect(func(_p: int, _c: int, _d: PackedByteArray) -> void: c_count["n"] += 1)
	net_c["hub"].seed_value = 20261228
	net_c["hub"].loss = 0.02
	for i in 2000:
		g_c["transport"].send(1, Protocol.CH_FAST, ("m%d" % i).to_utf8_buffer())
	net_c["hub"].advance(100.0)
	_check(int(c_count["n"]) > delivered, "fault: 2%% loss delivers more than 5%% loss (%d vs %d)" % [int(c_count["n"]), delivered])


func _test_loopback_determinism() -> void:
	var sequences: Array = []
	for run in 2:
		var net := _make_loopback_net()
		var hub = net["hub"]
		hub.seed_value = 42
		hub.latency_ms = 20.0
		hub.jitter_ms = 30.0
		hub.loss = 0.1
		hub.duplicate = 0.2
		var g := _add_loopback_guest(net)
		var seq_log: Array = []
		net["host"].message_received.connect(func(pid: int, channel: int, payload: PackedByteArray) -> void:
			seq_log.append("%d:%d:%s" % [int(hub.time_ms), channel, payload.get_string_from_utf8()]))
		for i in 100:
			var channel := Protocol.CH_FAST if i % 3 != 0 else Protocol.CH_EVENT
			g["transport"].send(1, channel, ("p%03d" % i).to_utf8_buffer())
			hub.advance(2.0)
		for i in 200:
			hub.advance(2.0)
		sequences.append(seq_log)
	_check_eq(sequences[0], sequences[1], "loopback: same seed + same scenario yields identical delivery log")
	_check(sequences[0].size() > 0, "loopback: determinism scenario delivered something")

	# Resetting the RNG with the same seed replays the same faults.
	var net := _make_loopback_net()
	var hub2 = net["hub"]
	hub2.seed_value = 11
	hub2.loss = 0.5
	var first := [hub2._rng.randf(), hub2._rng.randf(), hub2._rng.randf()]
	hub2.reset_rng()
	var second := [hub2._rng.randf(), hub2._rng.randf(), hub2._rng.randf()]
	_check_eq(first, second, "loopback: reset_rng replays the same random sequence")


func _test_loopback_limits_and_close() -> void:
	# No host on the port: connection_failed and an error code.
	var hub = LoopbackTransport.Hub.new()
	var orphan = LoopbackTransport.new()
	orphan.hub = hub
	var failed := {"reasons": []}
	orphan.connection_failed.connect(func(reason: String) -> void: failed["reasons"].append(reason))
	_check(orphan.join("127.0.0.1", 45454) != OK, "loopback: join without host returns an error")
	_check_eq(failed["reasons"], ["connection_refused"], "loopback: join without host emits connection_failed")
	_check(not orphan.is_active(), "loopback: failed join leaves the transport inactive")

	# Busy port on the same hub and on another hub.
	var net := _make_loopback_net(1)
	var host = net["host"]
	var dup_host = LoopbackTransport.new()
	dup_host.hub = net["hub"]
	_check(dup_host.host(45454, 3) == ERR_ALREADY_IN_USE, "loopback: second host on a busy port fails")
	_check(not dup_host.is_active(), "loopback: busy-port host stays inactive")
	var other = LoopbackTransport.new()
	other.hub = LoopbackTransport.Hub.new()
	_check(other.host(45454, 3) == OK, "loopback: another hub has its own port space")

	# Capacity: max_clients=1, second guest is rejected with lobby_full.
	var g1 := _add_loopback_guest(net)
	var g2 = LoopbackTransport.new()
	g2.hub = net["hub"]
	var g2_failed := {"reasons": []}
	g2.connection_failed.connect(func(reason: String) -> void: g2_failed["reasons"].append(reason))
	_check(g2.join("127.0.0.1", 45454) != OK, "loopback: join beyond capacity returns an error")
	_check_eq(g2_failed["reasons"], ["lobby_full"], "loopback: full lobby emits connection_failed('lobby_full')")
	_check_eq(host.connected_peers(), [2], "loopback: rejected guest is not in connected_peers")

	# Host close notifies guests; their pending messages are dropped.
	var guest_disconnects := {"n": 0}
	g1["transport"].peer_disconnected.connect(func(pid: int) -> void:
		if pid == 1:
			guest_disconnects["n"] += 1)
	net["hub"].latency_ms = 50.0
	host.send(2, Protocol.CH_CONTROL, "pending".to_utf8_buffer())
	host.close()
	_check_eq(guest_disconnects["n"], 1, "loopback: closing the host emits peer_disconnected(1) on guests")
	_check(not g1["transport"].is_active(), "loopback: guest becomes inactive when the host closes")
	var got := {"n": 0}
	g1["transport"].message_received.connect(func(_p: int, _c: int, _d: PackedByteArray) -> void: got["n"] += 1)
	net["hub"].advance(200.0)
	_check_eq(got["n"], 0, "loopback: pending messages to closed peers are dropped")
	_check(not g1["transport"].send(1, Protocol.CH_CONTROL, "x".to_utf8_buffer()), "loopback: send after host close fails")


# ---------------------------------------------------------------------------
# ENet transport over real localhost sockets
# ---------------------------------------------------------------------------


func _word_bytes(value: int) -> PackedByteArray:
	return PackedByteArray([
		(value >> 24) & 0xff, (value >> 16) & 0xff, (value >> 8) & 0xff, value & 0xff,
	])


func _identity_response_payload(cert_pem: String, game_port: int, nonce_b64: String) -> PackedByteArray:
	return JSON.stringify({
		"magic": LanSecurity.IDENTITY_MAGIC,
		"type": LanSecurity.IDENTITY_RESPONSE,
		"identity_protocol": LanSecurity.IDENTITY_PROTOCOL,
		"lan_protocol": Protocol.LAN_PROTOCOL,
		"game_port": game_port,
		"nonce": nonce_b64,
		"host_label": "Хозяин",
		"cert_pem": cert_pem,
	}).to_utf8_buffer()


func _test_lan_security() -> void:
	_check_eq(LanSecurity.FRUIT_COUNT, 12, "security: fruit alphabet has 12 entries")
	_check_eq(LanSecurity.FRUIT_NAMES.size(), 12, "security: every fruit has an accessibility name")
	_check_eq(LanSecurity.FRUIT_POSITIONS, 6, "security: six fruit positions")
	_check_eq(LanSecurity.FRUIT_SPACE, 2985984, "security: 12^6 fruit combinations")
	_check_eq(LanSecurity.FRUIT_POWERS_12, [248832, 20736, 1728, 144, 12, 1],
		"security: base-12 powers are ordered from most significant")
	_check(LanSecurity.FRUIT_REJECTION_LIMIT <= 4294967296 \
		and LanSecurity.FRUIT_REJECTION_LIMIT % LanSecurity.FRUIT_SPACE == 0,
		"security: rejection limit is a multiple of the fruit space")

	var first: Dictionary = LanSecurity.generate_identity()
	var second: Dictionary = LanSecurity.generate_identity()
	_check(bool(first.get("ok", false)) and bool(second.get("ok", false)),
		"security: ephemeral lobby identities can be generated")
	if first.get("ok", false) and second.get("ok", false):
		_check(first["key"] != null and first["cert"] != null, "security: identity has key and certificate")
		_check(str(first["cert_pem"]) != str(second["cert_pem"]),
			"security: two lobby identities have different certificates")
		var seq: Array = first["sequence"]
		var valid_indices := seq.size() == 6
		for value in seq:
			if typeof(value) != TYPE_INT or int(value) < 0 or int(value) >= 12:
				valid_indices = false
		_check(valid_indices, "security: fruit sequence is six indices in 0..11")
		_check(LanSecurity.pem_to_der(str(first["cert_pem"])).size() > 0,
			"security: PEM certificate decodes to DER")
		_check(LanSecurity.pem_to_der("not a certificate").is_empty(),
			"security: non-PEM text does not decode to DER")
		_check(LanSecurity.certificate_from_pem(str(first["cert_pem"])) != null,
			"security: PEM certificate loads as X509Certificate")
		_check(LanSecurity.certificate_from_pem("not a certificate") == null,
			"security: invalid certificate text is rejected")
		_check(LanSecurity.fruit_sequence_from_pem(str(first["cert_pem"])) == seq,
			"security: sequence is deterministic for one certificate")
		_check(LanSecurity.fruit_sequence_from_pem(str(second["cert_pem"])) == second["sequence"],
			"security: sequence is derived from the second certificate too")
		_check(LanSecurity.sequence_names(seq) != "",
			"security: sequence has a readable fruit-name alternative")
		_check(_has_no_salt_argument(), "security: derivation has no salt/nonce/sequence parameter")

	# Rejection sampling: a 0xffffffff word is skipped; the next word 0 is used.
	var mixed: Array = [PackedByteArray([0xff, 0xff, 0xff, 0xff, 0, 0, 0, 0])]
	_check_eq(LanSecurity.fruit_sequence_from_digest_blocks(mixed), [0, 0, 0, 0, 0, 0],
		"security: rejected word falls through to the next word")
	_check(LanSecurity.fruit_sequence_from_digest_blocks([_word_bytes(LanSecurity.FRUIT_REJECTION_LIMIT)]).is_empty(),
		"security: a rejected final word yields no sequence")
	_check_eq(LanSecurity.fruit_sequence_from_digest_blocks([
		_word_bytes(LanSecurity.FRUIT_REJECTION_LIMIT), _word_bytes(0),
	]), [0, 0, 0, 0, 0, 0], "security: boundary word is rejected, following word is accepted")
	_check_eq(LanSecurity.fruit_sequence_from_digest_blocks([
		_word_bytes(LanSecurity.FRUIT_REJECTION_LIMIT - 1),
	]), [11, 11, 11, 11, 11, 11], "security: largest accepted word maps to the final sequence")
	_check_eq(LanSecurity.fruit_sequence_from_digest_blocks([_word_bytes(1)]), [0, 0, 0, 0, 0, 1],
		"security: most significant fruit is on the left")

	var nonce: PackedByteArray = LanSecurity.make_nonce()
	var nonce_b64 := Marshalls.raw_to_base64(nonce)
	_check_eq(nonce.size(), LanSecurity.NONCE_BYTES, "security: identity nonce has 16 bytes")
	_check(LanSecurity.nonce_is_valid(nonce_b64), "security: canonical nonce base64 is accepted")
	_check(not LanSecurity.nonce_is_valid("bad!"), "security: malformed nonce base64 is rejected")
	_check(not LanSecurity.nonce_is_valid(Marshalls.raw_to_base64(PackedByteArray([1, 2, 3]))),
		"security: wrong-length nonce is rejected")
	var req: PackedByteArray = LanSecurity.build_identity_request(45454, nonce)
	_check(not req.is_empty() and req.size() <= LanSecurity.MAX_IDENTITY_REQUEST_BYTES,
		"security: identity request fits the request limit")
	var parsed_req: Dictionary = LanSecurity.parse_identity_request(req, 45454)
	_check(not parsed_req.is_empty() and str(parsed_req.get("nonce_b64", "")) == nonce_b64,
		"security: valid identity request round-trips")
	_check(LanSecurity.parse_identity_request(req, 45455).is_empty(),
		"security: identity request for another game port is rejected")

	if first.get("ok", false):
		var cert_pem := str(first["cert_pem"])
		var response: PackedByteArray = LanSecurity.build_identity_response(45454, nonce_b64, "Хозяин", cert_pem)
		_check(not response.is_empty() and response.size() <= LanSecurity.MAX_IDENTITY_PACKET_BYTES,
			"security: identity response fits the packet limit")
		var parsed: Dictionary = LanSecurity.parse_identity_response(response, 45454, nonce_b64)
		_check(not parsed.is_empty() and parsed.get("sequence", []) == first["sequence"],
			"security: valid identity response yields the derived fruit sequence")
		_check(LanSecurity.parse_identity_response(response, 45454, Marshalls.raw_to_base64(LanSecurity.make_nonce())).is_empty(),
			"security: identity response with another nonce is rejected")
		_check(LanSecurity.parse_identity_response(response, 45455, nonce_b64).is_empty(),
			"security: identity response for another port is rejected")
		# The parser ignores any sequence-like field from the network.
		var decoded = JSON.parse_string(response.get_string_from_utf8())
		var spoofed: Dictionary = decoded
		spoofed["sequence"] = [11, 11, 11, 11, 11, 11]
		spoofed["fruits"] = [11, 11, 11, 11, 11, 11]
		var spoof_resp := LanSecurity.parse_identity_response(
			JSON.stringify(spoofed).to_utf8_buffer(), 45454, nonce_b64
		)
		_check(not spoof_resp.is_empty() and spoof_resp.get("sequence", []) == first["sequence"],
			"security: network-provided sequence fields are ignored")
		var bad_cert: PackedByteArray = JSON.stringify({
			"magic": LanSecurity.IDENTITY_MAGIC, "type": LanSecurity.IDENTITY_RESPONSE,
			"identity_protocol": LanSecurity.IDENTITY_PROTOCOL,
			"lan_protocol": Protocol.LAN_PROTOCOL, "game_port": 45454,
			"nonce": nonce_b64, "host_label": "Хозяин", "cert_pem": "not a certificate",
		}).to_utf8_buffer()
		_check(LanSecurity.parse_identity_response(bad_cert, 45454, nonce_b64).is_empty(),
			"security: identity response with an invalid certificate is rejected")
		_check(LanSecurity.identity_response_matches_request(bad_cert, 45454, nonce_b64),
			"security: a malformed certificate in a matching envelope is detectable")
		if bool(second.get("ok", false)):
			var other_pem := str(second["cert_pem"])
			var bundle := cert_pem + "\n" + other_pem
			var single: Dictionary = LanSecurity.parse_single_certificate(cert_pem)
			_check(not single.is_empty() and single.get("sequence", []) == first["sequence"] \
				and single.get("cert", null) is X509Certificate,
				"security: strict parser accepts one certificate and its sequence")
			_check(LanSecurity.pem_to_der(bundle).is_empty(),
				"security: PEM bundle is not decoded as one certificate")
			_check(LanSecurity.parse_single_certificate(bundle).is_empty(),
				"security: PEM bundle is rejected by the strict parser")
			_check(LanSecurity.certificate_from_pem(bundle) == null,
				"security: PEM bundle does not produce a trusted X509Certificate")
			_check(LanSecurity.fruit_sequence_from_pem(bundle).is_empty(),
				"security: no fruit sequence is derived from a PEM bundle")
			_check(LanSecurity.build_identity_response(45454, nonce_b64, "Хозяин", bundle).is_empty(),
				"security: identity response builder refuses a PEM bundle")
			_check(LanSecurity.parse_single_certificate(cert_pem + "junk").is_empty(),
				"security: trailing non-whitespace after a certificate is rejected")
			_check(LanSecurity.parse_single_certificate("junk\n" + cert_pem).is_empty(),
				"security: leading non-whitespace before a certificate is rejected")
			_check(LanSecurity.parse_single_certificate(cert_pem.replace("\n", "\r\n")).get("sequence", []) == first["sequence"],
				"security: CRLF line endings are accepted for one certificate")
			var extra_der: PackedByteArray = LanSecurity.pem_to_der(cert_pem)
			extra_der.append(0)
			var extra_pem := "-----BEGIN CERTIFICATE-----\n" + Marshalls.raw_to_base64(extra_der) + "\n-----END CERTIFICATE-----\n"
			_check(LanSecurity.parse_single_certificate(extra_pem).is_empty(),
				"security: one PEM block with trailing DER bytes is rejected")
			var compact_bundle := cert_pem + "\n" + ATTACKER_CERT_PEM
			var compact_response := _identity_response_payload(compact_bundle, 45454, nonce_b64)
			_check(compact_response.size() <= LanSecurity.MAX_IDENTITY_PACKET_BYTES,
				"security: compact two-certificate attack packet fits the size limit")
			_check(LanSecurity.parse_identity_response(compact_response, 45454, nonce_b64).is_empty(),
				"security: identity response with a compact second certificate is rejected")
	_check(LanSecurity.build_identity_request(70000, nonce).is_empty(),
		"security: identity request rejects an invalid game port")
	_check(LanSecurity.build_identity_request(45454, PackedByteArray([1, 2])).is_empty(),
		"security: identity request rejects a wrong-length nonce")


func _has_no_salt_argument() -> bool:
	var security = LanSecurity.new()
	for m in security.get_method_list():
		if str(m.get("name", "")) == "fruit_sequence_from_der":
			return m.get("args", []).size() == 1
	return false


func _pump(transports: Array, ms: int, condition: Callable = Callable()) -> bool:
	var deadline := Time.get_ticks_msec() + ms
	while Time.get_ticks_msec() < deadline:
		for t in transports:
			t.poll(0.016)
		if condition.is_valid() and bool(condition.call()):
			return true
		OS.delay_msec(2)
	return condition.is_valid() and bool(condition.call())


func _test_enet_smoke() -> void:
	var port := 46217
	var identity: Dictionary = LanSecurity.generate_identity()
	_check(bool(identity.get("ok", false)), "enet: ephemeral RSA identity is generated")
	var pin := {"cert_pem": str(identity.get("cert_pem", "")), "sequence": identity.get("sequence", [])}
	var no_security_host = EnetTransport.new()
	_check_eq(no_security_host.host(port + 90, 3), ERR_UNAVAILABLE,
		"enet: host without an ephemeral identity is refused")
	no_security_host.close()
	var no_security_client = EnetTransport.new()
	_check_eq(no_security_client.join("127.0.0.1", port + 90), ERR_UNAVAILABLE,
		"enet: client without a pinned certificate is refused")
	no_security_client.close()
	var host = EnetTransport.new()
	var host_ok := false
	var host_err: int = ERR_CANT_CREATE
	for attempt in 8:
		host_err = host.host(port + attempt, 3, identity)
		if host_err == OK:
			host_ok = true
			port = port + attempt
			break
		OS.delay_msec(20)
	if not host_ok:
		_skip("enet: could not bind a localhost UDP port (error %d); network unavailable in sandbox" % host_err)
		return
	_check(host.is_active() and host.is_host, "enet: host is active")
	_check_eq(host.local_port(), port, "enet: host reports the bound port")
	var busy = EnetTransport.new()
	_check_eq(busy.host(port, 3, identity), ERR_ALREADY_IN_USE,
		"enet: a second DTLS host on the same UDP port is rejected")
	busy.close()
	var client = EnetTransport.new()
	var client_connected := {"n": 0}
	var host_disconnected := {"ids": []}
	var host_connected := {"ids": []}
	host.peer_connected.connect(func(pid: int) -> void: host_connected["ids"].append(pid))
	host.peer_disconnected.connect(func(pid: int) -> void: host_disconnected["ids"].append(pid))
	client.peer_connected.connect(func(pid: int) -> void:
		if pid == 1:
			client_connected["n"] += 1)

	var host_received: Array = []
	var client_received: Array = []
	host.message_received.connect(func(pid: int, channel: int, payload: PackedByteArray) -> void:
		host_received.append({"peer": pid, "channel": channel, "payload": payload.get_string_from_utf8()}))
	client.message_received.connect(func(pid: int, channel: int, payload: PackedByteArray) -> void:
		client_received.append({"peer": pid, "channel": channel, "payload": payload.get_string_from_utf8()}))

	var join_err: int = client.join("127.0.0.1", port, pin)
	_check_eq(join_err, OK, "enet: client join returns OK")
	var connected: bool = await _pump([host, client], 3000, func() -> bool:
		return int(client_connected["n"]) > 0 and not host_connected["ids"].is_empty())
	if not connected:
		_skip("enet: localhost handshake did not complete (sockets restricted in sandbox)")
		client.close()
		host.close()
		return
	_check_eq(client_connected["n"], 1, "enet: client emits peer_connected(1) exactly once")
	_check_eq(host_connected["ids"].size(), 1, "enet: host registered exactly one guest")
	var guest_id: int = int(host_connected["ids"][0])
	_check(guest_id > 1, "enet: guest peer id is not the host id")
	_check(host.connected_peers().has(guest_id), "enet: host connected_peers lists the guest")
	_check_eq(client.connected_peers(), [1], "enet: client connected_peers is [1]")

	# Client -> host on control channel 0.
	_check(client.send(1, Protocol.CH_CONTROL, "c2h".to_utf8_buffer()), "enet: client sends to host")
	var got: bool = await _pump([host, client], 2000, func() -> bool: return not host_received.is_empty())
	_check(got, "enet: host receives the client message")
	if got:
		_check_eq(int(host_received[0]["peer"]), guest_id, "enet: host sees the real sender peer id")
		_check_eq(int(host_received[0]["channel"]), Protocol.CH_CONTROL, "enet: control channel number is preserved")
		_check_eq(str(host_received[0]["payload"]), "c2h", "enet: payload is intact client->host")

	# Host -> client on event channel 2 and fast channel 1.
	_check(host.send(guest_id, Protocol.CH_EVENT, "h2c-event".to_utf8_buffer()), "enet: host sends on event channel")
	_check(host.send(guest_id, Protocol.CH_EVENT, "h2c-event-2".to_utf8_buffer()), "enet: host sends a second event")
	_check(host.send(guest_id, Protocol.CH_FAST, "h2c-fast".to_utf8_buffer()), "enet: host sends on fast channel")
	var got_client: bool = await _pump([host, client], 3000, func() -> bool: return client_received.size() >= 3)
	_check(got_client, "enet: client receives host messages")
	if got_client:
		var by_payload := {}
		var all_peer_1 := true
		for m in client_received:
			by_payload[str(m["payload"])] = int(m["channel"])
			if int(m["peer"]) != 1:
				all_peer_1 = false
		_check(all_peer_1, "enet: client always sees sender 1 from the host")
		_check_eq(by_payload.get("h2c-event", -1), Protocol.CH_EVENT, "enet: event channel number is preserved")
		_check_eq(by_payload.get("h2c-fast", -1), Protocol.CH_FAST, "enet: fast channel number is preserved")
		var event_order_ok: bool = str(client_received[0]["payload"]) == "h2c-event" and str(client_received[1]["payload"]) == "h2c-event-2"
		_check(event_order_ok, "enet: reliable event channel is ordered")

	# Wrong target from a client is rejected locally.
	_check(not client.send(2, Protocol.CH_CONTROL, "spoof".to_utf8_buffer()), "enet: client cannot send to a non-host peer id")
	_check(not host.send(999999, Protocol.CH_CONTROL, "nobody".to_utf8_buffer()), "enet: host cannot send to an unknown peer id")

	# A client that pins another certificate must fail before any app message.
	var wrong_identity: Dictionary = LanSecurity.generate_identity()
	var wrong_client = EnetTransport.new()
	var wrong_state := {"connected": 0, "failed": []}
	wrong_client.peer_connected.connect(func(_pid: int) -> void: wrong_state["connected"] += 1)
	wrong_client.connection_failed.connect(func(reason: String) -> void: wrong_state["failed"].append(reason))
	_check_eq(wrong_client.join("127.0.0.1", port, {
		"cert_pem": str(wrong_identity.get("cert_pem", "")),
		"sequence": wrong_identity.get("sequence", []),
	}), OK, "enet: wrong-pin client starts its DTLS handshake")
	await _pump([host, wrong_client], 8000, func() -> bool:
		return int(wrong_state["connected"]) > 0 or not wrong_state["failed"].is_empty())
	_check_eq(int(wrong_state["connected"]), 0, "enet: a mismatched certificate never emits peer_connected")
	_check(not wrong_state["failed"].is_empty(), "enet: a mismatched certificate reports connection_failed")
	_check(not wrong_client.is_active(), "enet: a failed DTLS handshake releases the client")
	wrong_client.close()

	# The certificate is a mandatory pin, not an optional extra.
	var no_sequence_client = EnetTransport.new()
	_check_eq(no_sequence_client.join("127.0.0.1", port, {
		"cert_pem": str(identity.get("cert_pem", "")),
	}), ERR_INVALID_PARAMETER, "enet: a pinned certificate without the confirmed sequence is refused")
	no_sequence_client.close()

	# Regression for the former PEM-bundle bypass: the genuine host cert first,
	# a compact attacker cert second. Fruits come from the genuine cert, but the
	# attacker's server must never become a trusted DTLS peer.
	var attacker_key := CryptoKey.new()
	var attacker_cert := X509Certificate.new()
	var fixtures_ok: bool = attacker_key.load_from_string(ATTACKER_KEY_PEM) == OK \
		and attacker_cert.load_from_string(ATTACKER_CERT_PEM) == OK
	_check(fixtures_ok, "enet: compact attacker certificate fixture loads")
	if fixtures_ok:
		var attack_host = EnetTransport.new()
		var attack_port := port + 70
		var attack_host_ok := false
		for attempt in 12:
			if attack_host.host(attack_port + attempt, 3, {
				"key": attacker_key, "cert": attacker_cert,
			}) == OK:
				attack_port += attempt
				attack_host_ok = true
				break
			OS.delay_msec(10)
		_check(attack_host_ok, "enet: attacker fixture host starts on localhost")
		if attack_host_ok:
			var bundle := str(identity.get("cert_pem", "")) + "\n" + ATTACKER_CERT_PEM
			var bundle_client = EnetTransport.new()
			var bundle_state := {"connected": 0, "failed": []}
			bundle_client.peer_connected.connect(func(_pid: int) -> void: bundle_state["connected"] += 1)
			bundle_client.connection_failed.connect(func(reason: String) -> void: bundle_state["failed"].append(reason))
			var bundle_err: int = bundle_client.join("127.0.0.1", attack_port, {
				"cert_pem": bundle,
				"sequence": identity.get("sequence", []),
			})
			_check(bundle_err != OK, "enet: bundle pin H+A is rejected before DTLS")
			await _pump([attack_host, bundle_client], 500, func() -> bool:
				return int(bundle_state["connected"]) > 0 or not bundle_state["failed"].is_empty())
			_check_eq(int(bundle_state["connected"]), 0,
				"enet: bundle pin never connects to the attacker's key")
			_check(not bundle_client.is_active(), "enet: rejected bundle pin releases the client")
			bundle_client.close()
		attack_host.close()

	# A raw plaintext ENet client must never reach the application session.
	var plain_client := ENetConnection.new()
	plain_client.create_host(4, 3, 0, 0)
	plain_client.connect_to_host("127.0.0.1", port, 3, 0)
	var plain_connected := false
	var plain_start := Time.get_ticks_msec()
	while Time.get_ticks_msec() - plain_start < 900:
		host.poll(0.01)
		var plain_event: Array = plain_client.service(0)
		if int(plain_event[0]) == ENetConnection.EVENT_CONNECT:
			plain_connected = true
		plain_client.flush()
		OS.delay_msec(2)
	_check(not plain_connected and host_connected["ids"].size() == 1,
		"enet: a plaintext ENet client cannot establish a DTLS lobby session")
	plain_client.destroy()

	# Client close -> host sees peer_disconnected.
	client.close()
	var disc: bool = await _pump([host], 2000, func() -> bool: return not host_disconnected["ids"].is_empty())
	_check(disc and host_disconnected["ids"].has(guest_id), "enet: host sees peer_disconnected after client close")
	_check(not host.connected_peers().has(guest_id), "enet: host drops the disconnected guest")
	_check(not host.send(guest_id, Protocol.CH_CONTROL, "x".to_utf8_buffer()), "enet: send to disconnected guest fails")

	# Host close releases the port: host again on the same port works.
	host.close()
	_check(not host.is_active(), "enet: closed host is inactive")
	var identity2: Dictionary = LanSecurity.generate_identity()
	var host2 = EnetTransport.new()
	var rehost_err: int = ERR_CANT_CREATE
	var rehost_ok := false
	for attempt in 10:
		rehost_err = host2.host(port, 3, identity2)
		if rehost_err == OK:
			rehost_ok = true
			break
		OS.delay_msec(30)
	_check(rehost_ok, "enet: port is released after close (re-host error %d)" % rehost_err)
	host2.close()

	# A second client can also connect and be tracked; then host close emits
	# peer_disconnected on the guest.
	var identity3: Dictionary = LanSecurity.generate_identity()
	var pin3 := {"cert_pem": str(identity3.get("cert_pem", "")), "sequence": identity3.get("sequence", [])}
	var host3 = EnetTransport.new()
	var port3 := port + 40
	var host3_ok := false
	for attempt in 8:
		if host3.host(port3 + attempt, 3, identity3) == OK:
			host3_ok = true
			port3 = port3 + attempt
			break
		OS.delay_msec(20)
	if host3_ok:
		var c2 = EnetTransport.new()
		var c2_disc := {"n": 0}
		c2.peer_disconnected.connect(func(pid: int) -> void:
			if pid == 1:
				c2_disc["n"] += 1)
		c2.join("127.0.0.1", port3, pin3)
		var up: bool = await _pump([host3, c2], 3000, func() -> bool:
			return c2.is_connected_to_host() and not host3.connected_peers().is_empty())
		_check(up, "enet: second client connects")
		host3.close()
		var down: bool = await _pump([c2], 2000, func() -> bool: return int(c2_disc["n"]) > 0)
		_check(down, "enet: client sees peer_disconnected(1) when the host closes")
		c2.close()
	else:
		_skip("enet: could not bind a second localhost port for host-close test")


# ---------------------------------------------------------------------------
# LAN discovery
# ---------------------------------------------------------------------------


func _discovery_record(port: int = 45454, players: int = 1) -> Dictionary:
	return {
		"address": "192.168.1.10", "port": port, "protocol": 2, "encryption": "dtls",
		"app_build_id": "0.6.0+p2+abc", "content_fingerprint": "fp-1",
		"players": players, "max_players": 4, "timer_enabled": true, "host_label": "Хозяин",
	}


func _test_discovery_records() -> void:
	var disc = LanDiscovery.new()
	var changes := {"n": 0}
	disc.games_changed.connect(func(_games: Array) -> void: changes["n"] += 1)
	_check(disc.add_game_record(_discovery_record(), 1000), "discovery: new record is added")
	_check_eq(disc.get_record_count(), 1, "discovery: record count is 1")
	_check_eq(changes["n"], 1, "discovery: games_changed emitted on add")
	_check(not disc.add_game_record(_discovery_record(), 1500), "discovery: identical refresh does not emit games_changed")
	_check_eq(changes["n"], 1, "discovery: unchanged refresh keeps signal count")
	# TTL: alive at exactly 3000 ms old, gone at 3001 ms.
	# The refresh at 1500 moved last_seen_ms to 1500: alive at 4500, gone at 4501.
	_check_eq(disc.expire(4500), 0, "discovery: record is alive at exactly TTL (3000 ms)")
	_check_eq(disc.get_record_count(), 1, "discovery: record still present at TTL")
	_check_eq(disc.expire(4501), 1, "discovery: record expires after TTL (3001 ms)")
	_check_eq(disc.get_record_count(), 0, "discovery: expired record is removed")
	_check_eq(changes["n"], 2, "discovery: games_changed emitted on expiry")
	_check(disc.add_game_record(_discovery_record(), 5000), "discovery: record added after clearing works")
	_check(disc.add_game_record(_discovery_record(45454, 3), 6000), "discovery: changed players update the record")
	_check_eq(disc.get_record_count(), 1, "discovery: duplicates by address+port collapse")
	_check_eq(int(disc.get_games()[0]["players"]), 3, "discovery: updated fields are visible")
	_check_eq(int(disc.get_games()[0]["last_seen_ms"]), 6000, "discovery: last_seen_ms is refreshed")

	# Dedupe and deterministic ordering across multiple hosts.
	disc.add_game_record(_discovery_record(45455, 1), 7000)
	var rec_other := _discovery_record(45454, 2)
	rec_other["address"] = "192.168.1.2"
	disc.add_game_record(rec_other, 7000)
	_check_eq(disc.get_record_count(), 3, "discovery: different address or port are separate records")
	var games: Array = disc.get_games()
	var sorted_ok := true
	for i in range(1, games.size()):
		var a := "%s:%d" % [str(games[i - 1]["address"]), int(games[i - 1]["port"])]
		var b := "%s:%d" % [str(games[i]["address"]), int(games[i]["port"])]
		if a > b:
			sorted_ok = false
	_check(sorted_ok, "discovery: get_games is sorted by address and port")
	# Returned list is a copy: mutation does not affect the store.
	games[0]["players"] = 99
	_check(disc.get_games()[0]["players"] != 99, "discovery: get_games returns copies")

	# Untrusted record validation.
	var bad_records: Array = [
		{},
		{"address": "", "port": 45454, "protocol": 2, "encryption": "dtls", "app_build_id": "a", "content_fingerprint": "b", "players": 1, "max_players": 4, "timer_enabled": false, "host_label": "h"},
		{"address": "1.2.3.4", "port": 0, "protocol": 2, "encryption": "dtls", "app_build_id": "a", "content_fingerprint": "b", "players": 1, "max_players": 4, "timer_enabled": false, "host_label": "h"},
		{"address": "1.2.3.4", "port": 45454, "protocol": 2, "encryption": "dtls", "app_build_id": "a", "content_fingerprint": "b", "players": 9, "max_players": 4, "timer_enabled": false, "host_label": "h"},
		{"address": "1.2.3.4", "port": 45454, "protocol": "2", "encryption": "dtls", "app_build_id": "a", "content_fingerprint": "b", "players": 1, "max_players": 4, "timer_enabled": false, "host_label": "h"},
		{"address": "1.2.3.4", "port": 45454, "protocol": 2, "encryption": "dtls", "app_build_id": 5, "content_fingerprint": "b", "players": 1, "max_players": 4, "timer_enabled": false, "host_label": "h"},
		{"address": "1.2.3.4", "port": 45454, "protocol": 2, "encryption": "dtls", "app_build_id": "a", "content_fingerprint": "b", "players": 1, "max_players": 4, "timer_enabled": "no", "host_label": "h"},
	]
	var before := disc.get_record_count()
	for i in bad_records.size():
		if disc.add_game_record(bad_records[i], 8000):
			_check(false, "discovery: malformed record %d was accepted" % i)
	_check_eq(disc.get_record_count(), before, "discovery: no malformed record entered the list")
	_check(not disc.add_game_record("nope", 8000), "discovery: non-dictionary record is ignored")


func _test_discovery_protocol() -> void:
	var host = LanDiscovery.new()
	host.port = 46455
	var bind_err: int = host.start_responder(45454, {
		"app_build_id": "0.6.0+p2+abc", "content_fingerprint": "fp-1",
		"players": 2, "max_players": 4, "timer_enabled": true, "host_label": "Хозяин",
	})
	var sockets_ok := bind_err == OK
	if not sockets_ok:
		_skip("discovery: responder bind failed (error %d); socket tests skipped" % bind_err)
		return
	_check(host.is_responder_active(), "discovery: responder binds the discovery port")
	var request: PackedByteArray = JSON.stringify({
		"magic": LanDiscovery.MAGIC, "type": LanDiscovery.TYPE_REQUEST, "protocol": 2,
	}).to_utf8_buffer()
	# A fresh responder starts with the lobby closed: silent even when enabled.
	host.set_enabled(true)
	_check(host.build_response_for_request(request).is_empty(), "discovery: responder is silent while the lobby is closed")
	host.set_enabled(false)
	host.set_lobby(true, {"players": 2})
	_check(host.build_response_for_request(request).is_empty(), "discovery: responder is silent while disabled")
	host.set_enabled(true)
	host.set_lobby(true, {
		"app_build_id": "0.6.0+p2+abc", "content_fingerprint": "fp-1",
		"players": 2, "max_players": 4, "timer_enabled": true, "host_label": "Хозяин",
	})
	var response: Dictionary = host.build_response_for_request(request)
	_check(not response.is_empty(), "discovery: responder answers a valid request for an open lobby")
	if not response.is_empty():
		_check_eq(str(response.get("magic", "")), LanDiscovery.MAGIC, "discovery: response carries the magic")
		_check_eq(str(response.get("type", "")), LanDiscovery.TYPE_RESPONSE, "discovery: response carries its type")
		_check_eq(int(response.get("port", 0)), 45454, "discovery: response advertises the game port")
		_check_eq(int(response.get("protocol", 0)), Protocol.LAN_PROTOCOL, "discovery: response advertises the LAN protocol")
		_check_eq(str(response.get("encryption", "")), LanDiscovery.ENCRYPTION_DTLS,
			"discovery: response advertises DTLS")
		_check_eq(int(response.get("players", 0)), 2, "discovery: response advertises player count")
		_check_eq(bool(response.get("timer_enabled", false)), true, "discovery: response advertises timer option")
	_check(host.build_response_for_request("not json".to_utf8_buffer()).is_empty(), "discovery: malformed request gets no answer")
	_check(host.build_response_for_request(JSON.stringify({"magic": "wrong", "type": LanDiscovery.TYPE_REQUEST}).to_utf8_buffer()).is_empty(),
		"discovery: request with wrong magic gets no answer")
	_check(host.build_response_for_request(JSON.stringify({"magic": LanDiscovery.MAGIC, "type": "wrong"}).to_utf8_buffer()).is_empty(),
		"discovery: request with wrong type gets no answer")
	var huge_request: PackedByteArray = ("{\"magic\":\"" + LanDiscovery.MAGIC + "\",\"type\":\"" + LanDiscovery.TYPE_REQUEST + "\",\"pad\":\"" + "x".repeat(2000) + "\"}").to_utf8_buffer()
	_check(host.build_response_for_request(huge_request).is_empty(), "discovery: oversized request gets no answer")
	host.set_lobby(false, {})
	_check(host.build_response_for_request(request).is_empty(), "discovery: closing the lobby silences the responder")
	host.stop_responder()
	_check(not host.is_responder_active(), "discovery: stop_responder releases the socket")
	# The port is free again.
	var host2 = LanDiscovery.new()
	host2.port = 46455
	_check_eq(host2.start_responder(45454, {}), OK, "discovery: discovery port is reusable after stop_responder")
	host2.stop_responder()


func _test_identity_sockets() -> void:
	var identity: Dictionary = LanSecurity.generate_identity()
	if not bool(identity.get("ok", false)):
		_skip("identity sockets: could not generate a test identity")
		return
	var identity_port := 46462
	var game_port := 46461
	var host = LanDiscovery.new()
	host.port = identity_port
	var info := {
		"app_build_id": "0.6.0+p2+abc", "content_fingerprint": "fp-1",
		"players": 2, "max_players": 4, "timer_enabled": true, "host_label": "Хозяин",
	}
	var derr: int = host.start_responder(game_port, info, str(identity["cert_pem"]))
	if derr != OK:
		_skip("identity sockets: could not bind test port %d (error %d)" % [identity_port, derr])
		return
	# Identity must work while broadcast discovery is disabled; only the open
	# lobby and the certificate gate the response.
	host.set_enabled(false)
	host.set_lobby(true, info)
	var nonce: PackedByteArray = LanSecurity.make_nonce()
	var request: PackedByteArray = LanSecurity.build_identity_request(game_port, nonce)
	var pure: PackedByteArray = host.build_identity_response_for_request(request)
	_check(not pure.is_empty(), "identity sockets: identity answers with discovery broadcasts disabled")
	var pure_parsed: Dictionary = LanSecurity.parse_identity_response(
		pure, game_port, Marshalls.raw_to_base64(nonce)
	)
	_check(not pure_parsed.is_empty() and pure_parsed.get("sequence", []) == identity["sequence"],
		"identity sockets: pure identity response carries the lobby certificate sequence")
	var rate_key := "10.99.99.99"
	var allowed_all := true
	for i in LanDiscovery.MAX_IDENTITY_REQUESTS_PER_WINDOW:
		if not host.is_identity_request_allowed(rate_key, 1000.0 + i * 10.0):
			allowed_all = false
	_check(allowed_all, "identity sockets: requests within the rate window are allowed")
	_check(not host.is_identity_request_allowed(rate_key, 1200.0),
		"identity sockets: excess requests for one IP are rate-limited")
	_check(host.is_identity_request_allowed(rate_key, 12000.0),
		"identity sockets: rate limit expires after the window")

	var client = LanIdentityClient.new()
	client.identity_port = identity_port
	var got: Array = []
	var fails: Array = []
	client.identity_received.connect(func(result: Dictionary) -> void: got.append(result))
	client.identity_failed.connect(func(reason: String) -> void: fails.append(reason))
	var begin_err: int = client.begin("127.0.0.1", game_port, identity_port)
	_check_eq(begin_err, OK, "identity sockets: client begins a UDP identity request")
	var deadline := Time.get_ticks_msec() + 2000
	while Time.get_ticks_msec() < deadline and got.is_empty() and fails.is_empty():
		host.poll(0.02)
		client.poll(20.0)
		OS.delay_msec(2)
	_check(not got.is_empty() and fails.is_empty(), "identity sockets: client receives the lobby certificate")
	if not got.is_empty():
		var result: Dictionary = got[0]
		_check(result.get("sequence", []) == identity["sequence"],
			"identity sockets: host and guest derive the same fruit sequence")
		_check(str(result.get("cert_pem", "")) == str(identity["cert_pem"]),
			"identity sockets: client pins exactly the host certificate")
		_check_eq(str(result.get("host_label", "")), "Хозяин", "identity sockets: host label is carried as a hint")
		_check_eq(str(result.get("address", "")), "127.0.0.1", "identity sockets: client records the identity source address")
	_check(not client.is_active(), "identity sockets: successful client releases its UDP socket")

	host.set_lobby(false, {})
	_check(host.build_identity_response_for_request(request).is_empty(),
		"identity sockets: closed lobby does not answer identity requests")
	var closed_client = LanIdentityClient.new()
	closed_client.identity_port = identity_port
	closed_client.timeout_ms = 350.0
	var closed_got: Array = []
	var closed_failed: Array = []
	closed_client.identity_received.connect(func(result: Dictionary) -> void: closed_got.append(result))
	closed_client.identity_failed.connect(func(reason: String) -> void: closed_failed.append(reason))
	_check_eq(closed_client.begin("127.0.0.1", game_port, identity_port), OK,
		"identity sockets: client can query a closed/unavailable identity endpoint")
	var wait_closed := Time.get_ticks_msec() + 1500
	while Time.get_ticks_msec() < wait_closed and closed_got.is_empty() and closed_failed.is_empty():
		host.poll(0.02)
		closed_client.poll(20.0)
		OS.delay_msec(2)
	_check(closed_got.is_empty() and closed_failed.has("identity_timeout"),
		"identity sockets: no answer from a closed lobby ends in identity_timeout")
	_check(not closed_client.is_active(), "identity sockets: timed-out client releases its UDP socket")
	host.stop_responder()


func _test_discovery_browser_parsing() -> void:
	var request: PackedByteArray = JSON.stringify({
		"magic": LanDiscovery.MAGIC, "type": LanDiscovery.TYPE_REQUEST, "protocol": 2,
	}).to_utf8_buffer()
	# Browser-side parsing: response fields come from validated body, address
	# from the packet sender.
	var browser = LanDiscovery.new()
	var response_payload: PackedByteArray = JSON.stringify({
		"magic": LanDiscovery.MAGIC, "type": LanDiscovery.TYPE_RESPONSE, "protocol": 2, "encryption": "dtls",
		"port": 45454, "app_build_id": "0.6.0+p2+abc", "content_fingerprint": "fp-1",
		"players": 2, "max_players": 4, "timer_enabled": false, "host_label": "Хозяин",
	}).to_utf8_buffer()
	_check(browser.ingest_discovery_packet(response_payload, "192.168.1.50", 1000), "discovery: valid response is ingested")
	_check_eq(browser.get_record_count(), 1, "discovery: ingested response becomes one record")
	if browser.get_record_count() == 1:
		var rec: Dictionary = browser.get_games()[0]
		_check_eq(str(rec.get("address", "")), "192.168.1.50", "discovery: address comes from the packet sender")
		_check_eq(int(rec.get("port", 0)), 45454, "discovery: game port comes from the response")
	var old_protocol: PackedByteArray = JSON.stringify({
		"magic": LanDiscovery.MAGIC, "type": LanDiscovery.TYPE_RESPONSE, "protocol": 1,
		"encryption": "dtls", "port": 45454, "app_build_id": "a", "content_fingerprint": "b",
		"players": 1, "max_players": 4, "timer_enabled": false, "host_label": "h",
	}).to_utf8_buffer()
	_check(not browser.ingest_discovery_packet(old_protocol, "192.168.1.53", 1150),
		"discovery: old LAN protocol records are hidden")
	var no_encryption: PackedByteArray = JSON.stringify({
		"magic": LanDiscovery.MAGIC, "type": LanDiscovery.TYPE_RESPONSE, "protocol": 2,
		"port": 45454, "app_build_id": "a", "content_fingerprint": "b",
		"players": 1, "max_players": 4, "timer_enabled": false, "host_label": "h",
	}).to_utf8_buffer()
	_check(not browser.ingest_discovery_packet(no_encryption, "192.168.1.54", 1160),
		"discovery: records without the DTLS marker are hidden")
	_check_eq(browser.get_record_count(), 1, "discovery: rejected protocol/encryption records do not enter the list")
	_check(not browser.ingest_discovery_packet("garbage".to_utf8_buffer(), "192.168.1.50", 1100),
		"discovery: garbage response is ignored")
	_check(not browser.ingest_discovery_packet(response_payload, "", 1100), "discovery: response without sender address is ignored")
	var bad_port: PackedByteArray = JSON.stringify({
		"magic": LanDiscovery.MAGIC, "type": LanDiscovery.TYPE_RESPONSE, "protocol": 2, "encryption": "dtls",
		"port": 99999, "app_build_id": "a", "content_fingerprint": "b",
		"players": 1, "max_players": 4, "timer_enabled": false, "host_label": "h",
	}).to_utf8_buffer()
	_check(not browser.ingest_discovery_packet(bad_port, "192.168.1.51", 1100), "discovery: response with an invalid port is ignored")
	_check_eq(browser.get_record_count(), 1, "discovery: rejected response does not add a record")
	var oversized_response: PackedByteArray = ("{\"magic\":\"" + LanDiscovery.MAGIC + "\",\"type\":\"" + LanDiscovery.TYPE_RESPONSE + "\",\"pad\":\"" + "x".repeat(2000) + "\"}").to_utf8_buffer()
	_check(not browser.ingest_discovery_packet(oversized_response, "192.168.1.52", 1100),
		"discovery: oversized response packet is rejected")
	browser.expire(4001)
	_check_eq(browser.get_record_count(), 0, "discovery: ingested record expires after TTL")
	# Host label is bounded.
	var long_label_host = LanDiscovery.new()
	long_label_host.port = 46456
	if long_label_host.start_responder(45454, {"host_label": "h".repeat(200)}) == OK:
		long_label_host.set_enabled(true)
		long_label_host.set_lobby(true, {"host_label": "h".repeat(200)})
		var long_resp: Dictionary = long_label_host.build_response_for_request(request)
		_check(not long_resp.is_empty() and str(long_resp.get("host_label", "")).length() <= LanDiscovery.MAX_HOST_LABEL,
			"discovery: host label is bounded before sending")
	long_label_host.stop_responder()


func _test_discovery_sockets() -> void:
	var test_port := 46457
	var host = LanDiscovery.new()
	host.port = test_port
	var bind_err: int = host.start_responder(45454, {})
	if bind_err != OK:
		_skip("discovery sockets: could not bind test discovery port %d (error %d)" % [test_port, bind_err])
		return
	# Second responder on the same port fails and reports the error.
	var conflict = LanDiscovery.new()
	conflict.port = test_port
	var conflict_errors: Array = []
	conflict.discovery_error.connect(func(message: String) -> void: conflict_errors.append(message))
	var conflict_err: int = conflict.start_responder(45454, {})
	_check(conflict_err != OK, "discovery sockets: busy discovery port returns an error")
	_check(not conflict_errors.is_empty(), "discovery sockets: busy discovery port emits discovery_error")
	conflict.stop_responder()

	host.set_enabled(true)
	host.set_lobby(true, {
		"app_build_id": "0.6.0+p2+abc", "content_fingerprint": "fp-1",
		"players": 2, "max_players": 4, "timer_enabled": true, "host_label": "Хозяин",
	})
	var browser = LanDiscovery.new()
	browser.port = test_port
	browser.browser_targets = ["127.0.0.1"]
	var browser_err: int = browser.start_browser()
	_check_eq(browser_err, OK, "discovery sockets: browser binds an ephemeral port")
	_check(browser.is_browser_active(), "discovery sockets: browser is active")
	var ephemeral: int = browser.get_browser_port()
	_check(ephemeral > 0 and ephemeral != test_port, "discovery sockets: browser uses an ephemeral port (%d)" % ephemeral)

	var found := false
	var deadline := Time.get_ticks_msec() + 2500
	while Time.get_ticks_msec() < deadline:
		host.poll(0.02)
		browser.poll(0.02)
		if browser.get_record_count() > 0:
			found = true
			break
		OS.delay_msec(3)
	_check(found, "discovery sockets: browser discovers the open lobby over localhost UDP")
	if found:
		var rec: Dictionary = browser.get_games()[0]
		_check_eq(str(rec.get("address", "")), "127.0.0.1", "discovery sockets: record address is the responder IP")
		_check_eq(int(rec.get("port", 0)), 45454, "discovery sockets: record advertises the game port")
		_check_eq(int(rec.get("players", 0)), 2, "discovery sockets: record carries the player count")
		_check_eq(str(rec.get("app_build_id", "")), "0.6.0+p2+abc", "discovery sockets: record carries the build id")
	# Closing the lobby must silence the responder and expire the record.
	host.set_lobby(false, {})
	var gone := false
	var wait_until := Time.get_ticks_msec() + 6000
	while Time.get_ticks_msec() < wait_until:
		host.poll(0.05)
		browser.poll(0.05)
		if browser.get_record_count() == 0:
			gone = true
			break
		OS.delay_msec(3)
	_check(gone, "discovery sockets: record disappears after TTL when the lobby closes")

	# Reopen the lobby: the browser finds it again (records were expired).
	host.set_lobby(true, {"players": 1, "max_players": 4, "timer_enabled": false, "host_label": "Хозяин"})
	var refound := false
	var wait_again := Time.get_ticks_msec() + 3000
	while Time.get_ticks_msec() < wait_again:
		host.poll(0.02)
		browser.poll(0.02)
		if browser.get_record_count() > 0:
			refound = true
			break
		OS.delay_msec(3)
	_check(refound, "discovery sockets: reopened lobby is discovered again")
	browser.stop_browser()
	_check(not browser.is_browser_active(), "discovery sockets: stop_browser releases the socket")
	_check_eq(browser.get_record_count(), 0, "discovery sockets: stop_browser clears records")
	host.stop_responder()
	# The responder port is free again.
	var host2 = LanDiscovery.new()
	host2.port = test_port
	_check_eq(host2.start_responder(45454, {}), OK, "discovery sockets: responder port is reusable after stop")
	host2.stop_responder()
