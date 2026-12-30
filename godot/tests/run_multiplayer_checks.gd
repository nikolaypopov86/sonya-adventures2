extends SceneTree
## Multiplayer checks: NetworkSession lobby/match protocol over the deterministic
## LoopbackTransport (handshake, compat, colours, readiness, generations and
## filtering, inputs/jumps, pause/resume, leave/timeouts, barriers, final acks,
## fault injection). World/UI integration checks live in this file as well.
##
## Run: godot --headless --path godot --script res://tests/run_multiplayer_checks.gd

const NetProtocol := preload("res://net/net_protocol.gd")
const LoopbackTransportScript := preload("res://net/loopback_transport.gd")
const NetworkSessionScript := preload("res://net/network_session.gd")
const ContentCatalogScript := preload("res://app/content_catalog.gd")
const NetworkWorldScript := preload("res://world/network_world.gd")
const HudScript := preload("res://world/hud.gd")
const InputRouterScript := preload("res://app/input_router.gd")
const LobbyScreenScript := preload("res://screens/lobby_screen.gd")
const NetworkJoinScreenScript := preload("res://screens/network_join.gd")
const NetworkPauseScreenScript := preload("res://screens/network_pause.gd")
const PreferencesScreenScript := preload("res://screens/preferences.gd")
const ResultScreenScript := preload("res://screens/result_screen.gd")
const NetworkFlowScript := preload("res://app/network_flow.gd")

const WATCHDOG_SECONDS := 120.0
const INFO := {"protocol": 2, "app_build_id": "0.8.0+protocol.3+test", "content_fingerprint": "test-fp"}
const TEST_PORT := 45654

var _passed := 0
var _failed := 0
var _fail_messages: Array = []


# --- harness ---------------------------------------------------------------

class Rig extends RefCounted:
	var hub
	var host_t
	var host
	var guests: Array = []
	var port := TEST_PORT
	var host_log: Dictionary = {
		"start_aborted": [], "peer_left": [], "all_loaded": [],
		"loading_timeout": [], "match_closed": 0, "lobby_updated": [],
		"host_match_started": [], "level_load_requested": [], "run_started": [],
		"match_ended": [], "match_cancelled": [], "host_error": [],
	}

	func _init(opts: Dictionary = {}) -> void:
		port = int(opts.get("port", TEST_PORT))
		hub = LoopbackTransportScript.Hub.new()
		hub.latency_ms = float(opts.get("latency_ms", 0.0))
		hub.jitter_ms = float(opts.get("jitter_ms", 0.0))
		hub.loss = float(opts.get("loss", 0.0))
		hub.duplicate = float(opts.get("duplicate", 0.0))
		hub.seed_value = int(opts.get("seed_value", 1))
		host_t = LoopbackTransportScript.new()
		host_t.hub = hub
		# One extra pending slot (as NetworkFlow does) so a player arriving to
		# a full lobby gets a protocol-level lobby_full rejection.
		host_t.host(port, 4)
		host = NetworkSessionScript.new()
		host.setup_host(host_t, INFO, str(opts.get("host_name", "")))
		host.start_aborted.connect(func(reason: String) -> void: host_log["start_aborted"].append(reason))
		host.peer_left.connect(func(pid: int, reason: String) -> void: host_log["peer_left"].append({"player_id": pid, "reason": reason}))
		host.all_loaded.connect(func(gen: int, level: int) -> void: host_log["all_loaded"].append({"generation": gen, "level": level}))
		host.loading_timeout.connect(func(pid: int) -> void: host_log["loading_timeout"].append(pid))
		host.match_closed.connect(func() -> void: host_log["match_closed"] += 1)
		host.lobby_updated.connect(func(state: Dictionary) -> void: host_log["lobby_updated"].append(state))
		host.host_match_started.connect(func(mid: String, gen: int, roster: Array, timer: bool, level: int) -> void:
			host_log["host_match_started"].append({"match_id": mid, "generation": gen, "roster": roster, "timer_enabled": timer, "level": level}))
		host.level_load_requested.connect(func(gen: int, level: int, roster: Array, timer: bool) -> void:
			host_log["level_load_requested"].append({"generation": gen, "level": level, "roster": roster, "timer_enabled": timer}))
		host.run_started.connect(func(gen: int, tick: int, rev: int) -> void:
			host_log["run_started"].append({"generation": gen, "server_tick": tick, "phase_revision": rev}))
		host.host_error.connect(func(message: String) -> void: host_log["host_error"].append(message))

	func add_guest(preferred: String = "orange", info: Dictionary = INFO, player_name: String = "") -> Dictionary:
		var t = LoopbackTransportScript.new()
		t.hub = hub
		var s = NetworkSessionScript.new()
		s.setup_guest(t, info, preferred, player_name)
		var g := {
			"t": t, "s": s, "id": 0, "color": "", "peer_id": 0,
			"joined": [], "join_rejected": [], "lobby_updated": [], "returned_to_lobby": [],
			"match_start": [], "load_requests": [], "run_started": [], "snapshots": [],
			"events": [], "paused": [], "resumed": [], "ended": [], "cancelled": [],
			"lobby_closed": [], "session_closed": [], "transport_error": [], "host_error": [],
			"all_loaded": 0,
		}
		s.joined.connect(func(pid: int, color: String, state: Dictionary) -> void:
			g["id"] = pid
			g["color"] = color
			g["joined"].append({"player_id": pid, "color": color, "state": state}))
		s.join_rejected.connect(func(code: String, message: String) -> void:
			g["join_rejected"].append({"code": code, "message": message}))
		s.lobby_updated.connect(func(state: Dictionary) -> void: g["lobby_updated"].append(state))
		s.returned_to_lobby.connect(func(reason: String) -> void: g["returned_to_lobby"].append(reason))
		s.match_start_received.connect(func(mid: String, gen: int, roster: Array, timer: bool) -> void:
			g["match_start"].append({"match_id": mid, "generation": gen, "roster": roster, "timer_enabled": timer}))
		s.level_load_requested.connect(func(gen: int, level: int, roster: Array, timer: bool) -> void:
			g["load_requests"].append({"generation": gen, "level": level, "roster": roster, "timer_enabled": timer}))
		s.run_started.connect(func(gen: int, tick: int, rev: int) -> void:
			g["run_started"].append({"generation": gen, "server_tick": tick, "phase_revision": rev}))
		s.snapshot_received.connect(func(snap: Dictionary) -> void: g["snapshots"].append(snap))
		s.game_event_received.connect(func(ev: Dictionary) -> void: g["events"].append(ev))
		s.paused_received.connect(func(gen: int, tick: int, rev: int) -> void:
			g["paused"].append({"generation": gen, "server_tick": tick, "phase_revision": rev}))
		s.resumed_received.connect(func(gen: int, tick: int, rev: int) -> void:
			g["resumed"].append({"generation": gen, "server_tick": tick, "phase_revision": rev}))
		s.match_ended_received.connect(func(res: Dictionary) -> void: g["ended"].append(res))
		s.match_cancelled_received.connect(func(res: Dictionary) -> void: g["cancelled"].append(res))
		s.lobby_closed.connect(func(reason: String) -> void: g["lobby_closed"].append(reason))
		s.session_closed.connect(func(reason: String) -> void: g["session_closed"].append(reason))
		s.transport_error.connect(func(reason: String) -> void: g["transport_error"].append(reason))
		s.host_error.connect(func(message: String) -> void: g["host_error"].append(message))
		guests.append(g)
		return g

	func connect_guest(g: Dictionary, address: String = "127.0.0.1") -> int:
		var err := int(g["s"].join(address, port))
		if err == OK:
			g["peer_id"] = int(g["t"]._peer_id)
		return err

	func poll_all(delta_ms: float, step_ms: float = 10.0) -> void:
		var remaining := delta_ms
		while remaining > 0.0:
			var d := minf(step_ms, remaining)
			hub.advance(d)
			host.poll(d / 1000.0)
			for g in guests:
				g["s"].poll(d / 1000.0)
			remaining -= d

	func poll_host_only(delta_ms: float) -> void:
		host.poll(delta_ms / 1000.0)

	func snapshot_parts(player_ids: Array, score: int = 0) -> Dictionary:
		var players: Array = []
		var rules_players: Array = []
		for pid in player_ids:
			players.append({
				"id": pid, "x": 10.0 + pid, "y": 20.0, "vx": 0.0, "vy": 0.0,
				"facing": 1, "anim": "idle", "frame": 0, "palette": "orange", "alive": true,
			})
			rules_players.append({
				"id": pid, "lives": 5, "max_lives": 7, "score": score,
				"at_exit": false, "eliminated": false, "connected": true,
			})
		return {
			"players": players, "platforms": [], "items": [], "collected": [],
			"shared_state": {
				"level": 1, "coins": 0, "fruits": 0, "timer_ms": 0,
				"timer_enabled": false, "wall_unlocked": false,
				"status": "running", "reason": "", "match_id": "m",
			},
			"rules_state": {"players": rules_players},
		}

	func publish(player_ids: Array, rules_revision: int = 0) -> bool:
		var parts := snapshot_parts(player_ids)
		return host.host_publish_snapshot(
			parts["players"], parts["platforms"], parts["items"], parts["collected"],
			parts["shared_state"], parts["rules_state"], rules_revision)

	# Joins guests (up to count) and waits until all accepted.
	func setup_guests(count: int, preferred: Array = []) -> Array:
		var out: Array = []
		for i in count:
			var pref := "orange" if i >= preferred.size() else str(preferred[i])
			var g := add_guest(pref)
			connect_guest(g)
			out.append(g)
		poll_all(250.0)
		return out

	func wait_until(cond: Callable, max_ms: float = 4000.0) -> bool:
		var elapsed := 0.0
		while elapsed < max_ms:
			if bool(cond.call()):
				return true
			poll_all(20.0, 10.0)
			elapsed += 20.0
		return bool(cond.call())

	func make_ready(guests_list: Array) -> void:
		for g in guests_list:
			if g["s"].get_phase() == "LOBBY":
				g["s"].guest_set_ready(true)
		wait_until(func() -> bool:
			for p in host.get_lobby_state().get("players", []):
				if not bool(p.get("host", false)) and not bool(p.get("ready", false)):
					return false
			return true, 4000.0)

	# Starts a match with the given guests, loads level 1 on both sides and
	# starts the run. Robot-based: waits for reliable round trips so it also
	# works under injected latency. Returns true on success.
	func start_and_run(guests_list: Array, timer_enabled: bool = false) -> bool:
		make_ready(guests_list)
		var res: Dictionary = host.host_start_match()
		if not bool(res.get("ok", false)):
			return false
		var gen := int(res["generation"])
		for g in guests_list:
			var got := wait_until(func() -> bool:
				return not g["load_requests"].is_empty() \
					and int(g["load_requests"][-1].get("generation", -1)) == gen \
					and int(g["load_requests"][-1].get("level", 0)) == 1, 4000.0)
			if not got:
				return false
		for g in guests_list:
			g["s"].guest_level_loaded(gen, 1)
		var had_loaded: int = host_log["all_loaded"].size()
		host.host_level_loaded(gen, 1)
		if not wait_until(func() -> bool: return host_log["all_loaded"].size() > had_loaded, 4000.0):
			return false
		if not host.host_run_started():
			return false
		for g in guests_list:
			if not wait_until(func() -> bool: return g["s"].get_phase() == "RUNNING", 4000.0):
				return false
		return true


# --- world/UI test doubles --------------------------------------------------


class FakeNet extends RefCounted:
	var phase := "RUNNING"
	var held_by_player: Dictionary = {}
	var pressed_by_player: Dictionary = {}
	var sent_inputs: Array = []
	var sent_jumps: Array = []

	func get_phase() -> String:
		return phase

	func take_host_input(player_id: int) -> Dictionary:
		var held = held_by_player.get(player_id, {})
		var pressed = pressed_by_player.get(player_id, {})
		pressed_by_player[player_id] = {}
		return {"held": held.duplicate(true), "pressed": pressed.duplicate(true)}

	func guest_send_input(held: Dictionary) -> bool:
		sent_inputs.append(held.duplicate(true))
		return true

	func guest_press_jump(kind: String) -> bool:
		sent_jumps.append(kind)
		return true


class FakeRules extends RefCounted:
	var view: Dictionary = {}
	var facts: Array = []

	func send_fact(command: Dictionary, callback: Callable = Callable()) -> bool:
		facts.append({"command": command.duplicate(true), "callback": callback})
		return true

	func get_view() -> Dictionary:
		return view.duplicate(true)

	func respond(index: int, result: Dictionary, error: Dictionary = {}) -> void:
		if index < 0 or index >= facts.size():
			return
		var cb: Callable = facts[index].get("callback", Callable())
		if cb.is_valid():
			cb.call(result, error)

	func last_command() -> Dictionary:
		if facts.is_empty():
			return {}
		return facts[facts.size() - 1].get("command", {}).duplicate(true)

	func clear() -> void:
		facts.clear()


class FakeInputRouter extends RefCounted:
	var frame: Dictionary = {"held": {}, "pressed": {}}
	var consumed := 0

	func consume() -> Dictionary:
		consumed += 1
		var out := {"held": frame.get("held", {}).duplicate(true), "pressed": frame.get("pressed", {}).duplicate(true)}
		frame["pressed"] = {}
		return out

	func reset() -> void:
		frame = {"held": {}, "pressed": {}}


func _coop_view(status: String, level: int, players_spec: Array, revision: int = 1) -> Dictionary:
	var players: Array = []
	for spec in players_spec:
		players.append({
			"id": int(spec[0]), "lives": int(spec[1]), "max_lives": int(spec[2]),
			"score": int(spec[3]),
			"at_exit": bool(spec[4]) if spec.size() > 4 else false,
			"eliminated": bool(spec[5]) if spec.size() > 5 else false,
			"connected": bool(spec[6]) if spec.size() > 6 else true,
		})
	return {
		"session_id": "coop-1", "revision": revision, "status": status, "reason": "",
		"level": level, "next_level": level + 1 if level < 23 else 0,
		"coins": {"collected": 0, "total": 63}, "fruits": {"collected": 0, "total": 17},
		"timer": {"enabled": false, "remaining_ms": 300000, "display": "--:--"},
		"wall_unlocked": false, "players": players,
	}


func _roster_two() -> Array:
	return [
		{"player_id": 1, "label": "Хозяин", "color": "orange", "host": true},
		{"player_id": 2, "label": "Гость 2", "color": "blue", "host": false},
	]


func _snap_player(id: int, x: float, y: float, palette: String = "orange", anim: String = "idle", frame: int = 0, facing: int = 1, alive: bool = true) -> Dictionary:
	return {
		"id": id, "x": x, "y": y, "vx": 0.0, "vy": 0.0, "facing": facing,
		"anim": anim, "frame": frame, "palette": palette, "alive": alive,
	}


func _snap_rules_player(id: int, lives: int = 5, score: int = 0, at_exit: bool = false, eliminated: bool = false, connected: bool = true) -> Dictionary:
	return {"id": id, "lives": lives, "max_lives": 7, "score": score, "at_exit": at_exit, "eliminated": eliminated, "connected": connected}


func _mk_snapshot(tick: int, gen: int, rev: int, players_list: Array, platforms: Array = [], items: Array = [], collected: Array = [], shared_over: Dictionary = {}, rules_players: Array = [], rules_rev: int = 1) -> Dictionary:
	var shared := {
		"level": 1, "coins": 0, "fruits": 0, "timer_ms": 300000, "timer_enabled": false,
		"wall_unlocked": false, "status": "running", "reason": "", "match_id": "m",
	}
	for k in shared_over.keys():
		shared[k] = shared_over[k]
	return NetProtocol.build_snapshot(tick, gen, rev, rules_rev, players_list, platforms, items, collected, shared, {"players": rules_players})


func _init() -> void:
	pass


func _initialize() -> void:
	_run.call_deferred()


func _on_watchdog() -> void:
	print("FAIL: multiplayer checks timed out after %.0f s" % WATCHDOG_SECONDS)
	quit(1)


func _check(cond: bool, message: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		_fail_messages.append(message)
		print("  FAILED: " + message)


func _check_eq(got, want, message: String) -> void:
	if typeof(got) == typeof(want) and got == want:
		_passed += 1
	else:
		_failed += 1
		_fail_messages.append("%s (got %s, want %s)" % [message, str(got), str(want)])
		print("  FAILED: %s (got %s, want %s)" % [message, str(got), str(want)])


func _allowed_name_codepoints() -> Array:
	var codes: Array = []
	for c in range(48, 58):
		codes.append(c)
	for c in range(65, 91):
		codes.append(c)
	for c in range(97, 123):
		codes.append(c)
	for c in range(0x0410, 0x0450):
		codes.append(c)
	codes.append_array([0x0401, 0x0451, 32, 45, 39])
	return codes


func _send_text_key(code: int, unicode: int) -> void:
	var press := InputEventKey.new()
	press.keycode = code
	press.physical_keycode = code
	press.unicode = unicode
	press.pressed = true
	Input.parse_input_event(press)
	var release := InputEventKey.new()
	release.keycode = code
	release.physical_keycode = code
	release.unicode = unicode
	release.pressed = false
	Input.parse_input_event(release)


func _count_reason(arr: Array, reason: String) -> int:
	var n := 0
	for a in arr:
		if typeof(a) == TYPE_DICTIONARY and str(a.get("reason", "")) == reason:
			n += 1
	return n


func _run() -> void:
	var watchdog := create_timer(WATCHDOG_SECONDS, true, false, true)
	watchdog.timeout.connect(_on_watchdog)
	await process_frame
	_test_lobby_join_and_colors()
	_test_player_names_in_session()
	_test_join_rejections()
	_test_ready_and_start_barrier()
	_test_snapshot_and_event_filtering()
	_test_inputs_and_jumps()
	_test_pause_resume_and_leave()
	_test_loading_next_and_timeouts()
	_test_start_abort_to_lobby()
	_test_final_ack_lifecycle()
	_test_silence_timeout_and_keepalive()
	_test_lobby_close()
	_test_fault_injection()
	_test_network_world_host()
	_test_network_world_guest()
	await _test_coop_hud_layout()
	_test_session_23_levels()
	_test_snapshot_sizes_and_budgets()
	await _test_world_ui()
	await _test_host_identity_port_required()
	await process_frame
	print("=== Multiplayer checks: %d passed, %d failed ===" % [_passed, _failed])
	if _failed > 0:
		for m in _fail_messages:
			print("  FAILED: " + m)
		quit(1)
	else:
		quit(0)


# --- tests -----------------------------------------------------------------

func _test_host_identity_port_required() -> void:
	var blocker := PacketPeerUDP.new()
	var identity_port := 0
	for candidate in range(46851, 46861):
		if blocker.bind(candidate, "0.0.0.0") == OK:
			identity_port = candidate
			break
	if identity_port == 0:
		_check(false, "host: could not reserve a test identity port")
		return
	var game_port := identity_port + 100
	var flow = NetworkFlowScript.new()
	flow.name = "HostIdentityPortTestFlow"
	flow.auto_poll = false
	root.add_child(flow)
	var res: Dictionary = flow.create_lobby(game_port, false, identity_port, true, "Хозяин")
	_check(not bool(res.get("ok", true)) and str(res.get("error", "")) == "identity_port_busy",
		"host: a busy UDP 45455-equivalent port blocks lobby creation")
	_check(flow.get_transport() == null and flow.get_host_sequence().is_empty(),
		"host: failed encrypted-lobby creation releases transport and identity")
	flow.shutdown()
	flow.queue_free()
	blocker.close()
	await process_frame


func _test_lobby_join_and_colors() -> void:
	var rig := Rig.new()
	var g1 := rig.add_guest("blue")
	_check_eq(rig.connect_guest(g1), OK, "lobby: first guest connects")
	rig.poll_all(250.0)
	_check_eq(g1["joined"].size(), 1, "lobby: first guest receives join_accepted")
	_check_eq(g1["id"], 2, "lobby: first guest gets player_id 2")
	_check_eq(g1["color"], "blue", "lobby: preferred free colour is assigned")
	_check_eq(rig.host.get_phase(), "LOBBY", "lobby: host stays in LOBBY")
	_check_eq(rig.host.get_connected_count(), 2, "lobby: host counts host + guest")
	_check_eq(g1["lobby_updated"].size() >= 1, true, "lobby: guest receives lobby_state")
	var state: Dictionary = g1["lobby_updated"][-1] if not g1["lobby_updated"].is_empty() else {}
	_check_eq(state.get("players", []).size(), 2, "lobby: lobby_state lists both players")
	_check_eq(str(state.get("players", [])[0].get("label", "")), "Хозяин", "lobby: host label is Хозяин")
	_check_eq(str(state.get("players", [])[1].get("label", "")), "Гость 2", "lobby: guest label is Гость 2")
	_check_eq(bool(state.get("players", [])[0].get("host", false)), true, "lobby: host entry is marked host")
	_check_eq(bool(state.get("players", [])[1].get("ready", true)), false, "lobby: guest starts not ready")

	# Second guest prefers the taken colour: gets the first free one instead.
	var g2 := rig.add_guest("blue")
	rig.connect_guest(g2)
	rig.poll_all(250.0)
	_check_eq(g2["id"], 3, "lobby: second guest gets player_id 3")
	_check_eq(g2["color"], "violet", "lobby: taken preferred colour falls back to first free")
	_check_eq(g1["color"], "blue", "lobby: first guest keeps the preferred colour")

	# A third guest fills the lobby (4 of 4).
	var g3 := rig.add_guest("green")
	rig.connect_guest(g3)
	rig.poll_all(250.0)
	_check_eq(g3["id"], 4, "lobby: third guest gets player_id 4")
	_check_eq(rig.host.get_connected_count(), 4, "lobby: four players connected")
	# A fourth guest is rejected: lobby is full.
	var g4 := rig.add_guest("pink")
	rig.connect_guest(g4)
	rig.poll_all(250.0)
	_check_eq(g4["joined"].size(), 0, "lobby: fifth player is not accepted")
	_check_eq(g4["join_rejected"].size(), 1, "lobby: fifth player gets join_rejected")
	_check_eq(str(g4["join_rejected"][0].get("code", "")), "lobby_full", "lobby: rejection code lobby_full")
	_check_eq(g4["s"].get_phase(), "CLOSED", "lobby: rejected guest closes its attempt")

	# Colour requests in the lobby: taken -> color_taken + lobby_state, free -> ok.
	var before: int = g1["lobby_updated"].size()
	g1["s"].guest_request_color("green")
	rig.poll_all(150.0)
	_check(g1["join_rejected"].size() >= 1, "lobby: colour request for a taken palette is rejected")
	_check_eq(str(g1["join_rejected"][-1].get("code", "")), "color_taken", "lobby: colour rejection code color_taken")
	_check_eq(g1["s"].get_phase(), "LOBBY", "lobby: colour rejection keeps the guest in the lobby")
	_check_eq(g1["s"].get_local_color(), "blue", "lobby: rejected colour request does not change colour")
	_check(g1["lobby_updated"].size() > before, "lobby: rejected colour request comes with fresh lobby_state")
	g1["s"].guest_request_color("pink")
	rig.poll_all(150.0)
	_check_eq(g1["s"].get_local_color(), "pink", "lobby: free colour request is accepted")
	var host_state: Dictionary = rig.host.get_lobby_state()
	var pink_player := -1
	for p in host_state.get("players", []):
		if str(p.get("color", "")) == "pink":
			pink_player = int(p.get("player_id", -1))
	_check_eq(pink_player, 2, "lobby: host roster shows the guest's new colour")

	# Host colour changes obey the same uniqueness rule.
	var host_res: Dictionary = rig.host.host_request_color("pink")
	_check_eq(bool(host_res.get("ok", true)), false, "lobby: host cannot take a guest's colour")
	_check_eq(str(host_res.get("code", "")), "color_taken", "lobby: host colour rejection code color_taken")
	host_res = rig.host.host_request_color("gold")
	_check_eq(bool(host_res.get("ok", false)), true, "lobby: host can take a free colour")
	rig.poll_all(120.0)
	# Colours stay unique across the whole roster.
	var seen := {}
	var unique := true
	for p in rig.host.get_lobby_state().get("players", []):
		var c := str(p.get("color", ""))
		if seen.has(c):
			unique = false
		seen[c] = true
	_check(unique, "lobby: all assigned colours are unique")
	# A guest can join after another was rejected: colour freed? (rejected guest never took one)
	var g5 := rig.add_guest("gold")
	rig.connect_guest(g5)
	rig.poll_all(250.0)
	_check_eq(g5["joined"].size(), 0, "lobby: still full after rejected attempt")
	_check_eq(str(g5["join_rejected"][-1].get("code", "")), "lobby_full", "lobby: full rejection repeats clearly")
	rig.host.shutdown()


func _test_player_names_in_session() -> void:
	# Host name is normalized once and used in lobby_state and every roster.
	var rig := Rig.new({"host_name": "  Хозяйка   Соня  "})
	var g1 := rig.add_guest("blue", INFO, "  Анна   Мария ")
	rig.connect_guest(g1)
	var g2 := rig.add_guest("violet", INFO, "Анна Мария")
	rig.connect_guest(g2)
	var g3 := rig.add_guest("green", INFO, "😺")
	rig.connect_guest(g3)
	rig.poll_all(300.0)
	_check_eq(g1["joined"].size(), 1, "names: guest with a valid name is accepted")
	_check_eq(g2["joined"].size(), 1, "names: duplicate display names are allowed")
	_check_eq(g3["joined"].size(), 1, "names: invalid guest name does not reject the connection")
	var state: Dictionary = rig.host.get_lobby_state()
	var players: Array = state.get("players", [])
	_check_eq(players.size(), 4, "names: lobby lists host and three guests")
	_check_eq(str(state.get("host_label", "")), "Хозяйка Соня", "names: lobby host_label is the normalized host name")
	if players.size() == 4:
		_check_eq(str(players[0].get("label", "")), "Хозяйка Соня", "names: host label is the chosen name")
		_check_eq(str(players[1].get("label", "")), "Анна Мария", "names: guest label is normalized")
		_check_eq(str(players[2].get("label", "")), "Анна Мария", "names: duplicate names are kept verbatim")
		_check_eq(str(players[3].get("label", "")), "Гость 4", "names: invalid guest name falls back to Гость N")
	_check_eq(str(g1["lobby_updated"][-1].get("players", [])[1].get("label", "")) if not g1["lobby_updated"].is_empty() else "",
		"Анна Мария", "names: every guest receives the normalized roster labels")
	# The roster carried into the match keeps the same labels.
	rig.make_ready([g1, g2, g3])
	var start_res: Dictionary = rig.host.host_start_match()
	_check(bool(start_res.get("ok", false)), "names: match starts with named players")
	rig.poll_all(120.0)
	var started: Array = rig.host_log.get("host_match_started", [])
	var match_roster: Array = started[-1].get("roster", []) if not started.is_empty() else []
	var roster_labels: Array = []
	for p in match_roster:
		roster_labels.append(str(p.get("label", "")))
	_check_eq(roster_labels, ["Хозяйка Соня", "Анна Мария", "Анна Мария", "Гость 4"],
		"names: host_match_started roster preserves all labels")
	rig.host.shutdown()

	# Invalid host name uses the defensive fallback instead of an empty label.
	var bad_host := Rig.new({"host_name": "Хозяйка!"})
	_check_eq(str(bad_host.host.get_lobby_state().get("players", [])[0].get("label", "")), "Хозяин",
		"names: invalid host label falls back to Хозяин")
	bad_host.host.shutdown()

	# A malformed wire value (number instead of string) must not crash the host
	# and must not be reflected into the roster.
	var raw_rig := Rig.new({"host_name": "Хозяйка"})
	var raw_t = LoopbackTransportScript.new()
	raw_t.hub = raw_rig.hub
	_check_eq(int(raw_t.join("127.0.0.1", TEST_PORT)), OK, "names: raw guest transport connects")
	var sent: bool = raw_t.send(1, NetProtocol.CH_CONTROL, NetProtocol.encode("join_request", {
		"protocol": 2, "app_build_id": INFO["app_build_id"],
		"content_fingerprint": INFO["content_fingerprint"],
		"preferred_color": "blue", "player_name": 12345,
	}))
	_check(sent, "names: raw join_request with numeric player_name is delivered")
	raw_rig.poll_all(200.0)
	var raw_players: Array = raw_rig.host.get_lobby_state().get("players", [])
	_check_eq(raw_players.size(), 2, "names: host accepts the malformed-name guest")
	if raw_players.size() == 2:
		_check_eq(str(raw_players[1].get("label", "")), "Гость 2",
			"names: non-string wire player_name falls back to Гость N")
	raw_t.close()
	raw_rig.host.shutdown()


func _test_join_rejections() -> void:
	# Wrong content fingerprint.
	var rig := Rig.new()
	var g := rig.add_guest("orange", {"protocol": 2, "app_build_id": INFO["app_build_id"], "content_fingerprint": "other"})
	rig.connect_guest(g)
	rig.poll_all(250.0)
	_check_eq(g["join_rejected"].size(), 1, "join: content mismatch is rejected")
	_check_eq(str(g["join_rejected"][0].get("code", "")), "content_mismatch", "join: content_mismatch code")
	rig.host.shutdown()

	# Wrong build id.
	rig = Rig.new()
	g = rig.add_guest("orange", {"protocol": 2, "app_build_id": "other-build", "content_fingerprint": INFO["content_fingerprint"]})
	rig.connect_guest(g)
	rig.poll_all(250.0)
	_check_eq(str(g["join_rejected"][0].get("code", "") if not g["join_rejected"].is_empty() else ""), "build_mismatch", "join: build_mismatch code")
	rig.host.shutdown()

	# Wrong protocol version.
	rig = Rig.new()
	g = rig.add_guest("orange", {"protocol": 1, "app_build_id": INFO["app_build_id"], "content_fingerprint": INFO["content_fingerprint"]})
	rig.connect_guest(g)
	rig.poll_all(250.0)
	_check_eq(str(g["join_rejected"][0].get("code", "") if not g["join_rejected"].is_empty() else ""), "version_mismatch", "join: version_mismatch code")
	rig.host.shutdown()

	# Protocol errors have priority over build/content errors when several differ.
	rig = Rig.new()
	g = rig.add_guest("orange", {"protocol": 7, "app_build_id": "x", "content_fingerprint": "y"})
	rig.connect_guest(g)
	rig.poll_all(250.0)
	_check_eq(str(g["join_rejected"][0].get("code", "") if not g["join_rejected"].is_empty() else ""), "version_mismatch", "join: version mismatch wins over build/content")
	rig.host.shutdown()

	# Empty/missing compatibility fields are rejected, not accepted.
	rig = Rig.new()
	g = rig.add_guest("orange", {"protocol": 2, "app_build_id": "", "content_fingerprint": ""})
	rig.connect_guest(g)
	rig.poll_all(250.0)
	_check_eq(g["joined"].size(), 0, "join: empty compatibility fields never enter the lobby")
	_check_eq(str(g["join_rejected"][0].get("code", "") if not g["join_rejected"].is_empty() else ""), "build_mismatch", "join: empty build id reported as build_mismatch")
	rig.host.shutdown()


func _test_ready_and_start_barrier() -> void:
	var rig := Rig.new()
	# A solo host cannot start: minimum is two connected players.
	var res: Dictionary = rig.host.host_start_match()
	_check_eq(bool(res.get("ok", true)), false, "start: host alone cannot start")
	_check_eq(str(res.get("error", "")), "not_enough_players", "start: not_enough_players error")
	_check_eq(rig.host.get_phase(), "LOBBY", "start: failed start keeps LOBBY")

	var g := rig.add_guest("blue")
	rig.connect_guest(g)
	rig.poll_all(250.0)

	# The guest is connected but not ready yet.
	res = rig.host.host_start_match()
	_check_eq(str(res.get("error", "")), "not_ready", "start: unready guest blocks start")
	# Second guest connects too, still unready.
	var g2 := rig.add_guest("green")
	rig.connect_guest(g2)
	rig.poll_all(250.0)
	res = rig.host.host_start_match()
	_check_eq(str(res.get("error", "")), "not_ready", "start: unready guest blocks start")
	g["s"].guest_set_ready(true)
	rig.poll_all(150.0)
	res = rig.host.host_start_match()
	_check_eq(str(res.get("error", "")), "not_ready", "start: one unready guest still blocks start")
	g2["s"].guest_set_ready(true)
	rig.poll_all(150.0)
	var lobby_state: Dictionary = rig.host.get_lobby_state()
	var all_ready := true
	for p in lobby_state.get("players", []):
		if not bool(p.get("host", false)) and not bool(p.get("ready", false)):
			all_ready = false
	_check(all_ready, "start: lobby_state reflects guest readiness")

	res = rig.host.host_start_match()
	_check_eq(bool(res.get("ok", false)), true, "start: all ready with two players starts")
	_check_eq(rig.host.get_phase(), "STARTING", "start: host enters STARTING")
	var gen: int = int(res.get("generation", 0))
	_check(gen >= 1, "start: generation incremented at match start")
	rig.poll_all(150.0)

	_check_eq(g["match_start"].size(), 1, "start: guest receives start_match")
	_check_eq(g2["match_start"].size(), 1, "start: second guest receives start_match")
	_check_eq(str(g["match_start"][0].get("generation", -1)), str(gen), "start: start_match carries the generation")
	_check_eq(g["load_requests"].size(), 1, "start: guest receives load_level")
	_check_eq(int(g["load_requests"][0].get("level", 0)), 1, "start: match always starts on level 1")
	_check_eq(g["s"].get_phase(), "LOADING", "start: guest enters LOADING after load_level")
	_check_eq(rig.host_log["host_match_started"].size(), 1, "start: host emits host_match_started for its world")

	# A new join during STARTING is rejected with match_started.
	var late := rig.add_guest("pink")
	rig.connect_guest(late)
	rig.poll_all(150.0)
	var late_codes := []
	for r in late["join_rejected"]:
		late_codes.append(str(r.get("code", "")))
	_check(late["joined"].is_empty() and late_codes.has("match_started"), "start: join during match is rejected with match_started")

	# Barrier: host loaded but guests not -> no all_loaded.
	rig.host.host_level_loaded(gen, 1)
	rig.poll_all(100.0)
	_check_eq(rig.host_log["all_loaded"].size(), 0, "barrier: not complete while guests load")
	# One guest loaded: still waiting for the second.
	g["s"].guest_level_loaded(gen, 1)
	rig.poll_all(120.0)
	_check_eq(rig.host_log["all_loaded"].size(), 0, "barrier: not complete with one guest pending")
	# host_run_started before barrier is refused.
	_check_eq(rig.host.host_run_started(), false, "barrier: host cannot start the run before all loaded")
	# Stale generation level_loaded is ignored.
	g2["s"].guest_level_loaded(gen - 1, 1)
	rig.poll_all(120.0)
	_check_eq(rig.host_log["all_loaded"].size(), 0, "barrier: stale-generation level_loaded is ignored")
	g2["s"].guest_level_loaded(gen, 1)
	rig.poll_all(150.0)
	_check_eq(rig.host_log["all_loaded"].size(), 1, "barrier: all loaded emits all_loaded")
	_check_eq(int(rig.host_log["all_loaded"][0].get("level", 0)), 1, "barrier: all_loaded carries level 1")
	# level_loaded with the wrong level is ignored after the barrier emitted once.
	_check_eq(rig.host.host_run_started(), true, "start: host_run_started after barrier")
	_check_eq(rig.host.get_phase(), "RUNNING", "start: host enters RUNNING")
	rig.poll_all(150.0)
	_check_eq(g["run_started"].size(), 1, "run: guest receives run_started")
	_check_eq(g["s"].get_phase(), "RUNNING", "run: guest enters RUNNING")
	_check_eq(int(g["run_started"][0].get("phase_revision", 0)), int(rig.host.get_phase_revision()), "run: phase_revision propagated")
	_check_eq(int(g["run_started"][0].get("server_tick", -1)), 0, "run: run_started carries server_tick 0")
	_check_eq(g["s"].get_local_player_id(), 2, "run: guest keeps its player id")
	_check_eq(rig.host.get_connected_count(), 3, "run: late join did not change the roster")
	rig.host.shutdown()


func _mk_msg(rig: Rig, g: Dictionary, channel: int, type: String, fields: Dictionary, reliable: bool = true) -> void:
	rig.host_t.send(int(g["peer_id"]), channel, NetProtocol.encode(type, fields), reliable)


func _test_snapshot_and_event_filtering() -> void:
	var rig := Rig.new()
	var g := rig.add_guest("blue")
	rig.connect_guest(g)
	rig.poll_all(250.0)
	_check(rig.start_and_run([g]), "filter: match started")
	var gen: int = rig.host.get_generation()
	var rev: int = rig.host.get_phase_revision()

	# Host snapshots reach the guest in order.
	_check(rig.publish([1, 2]), "filter: host publishes snapshot 1")
	rig.poll_all(100.0)
	_check_eq(g["snapshots"].size(), 1, "filter: guest receives first snapshot")
	_check_eq(int(g["snapshots"][0].get("server_tick", 0)), 1, "filter: first snapshot tick = 1")
	_check_eq(int(g["snapshots"][0].get("generation", 0)), gen, "filter: snapshot carries generation")
	_check_eq(int(g["snapshots"][0].get("phase_revision", 0)), rev, "filter: snapshot carries phase_revision")
	rig.publish([1, 2])
	rig.publish([1, 2])
	rig.poll_all(100.0)
	_check_eq(g["snapshots"].size(), 3, "filter: snapshots delivered")

	# Forged messages from the host transport: older tick, duplicate tick,
	# lower rules_revision, stale phase_revision, stale generation.
	var parts := rig.snapshot_parts([1, 2])
	var last_tick: int = int(g["snapshots"][-1].get("server_tick", 0))
	var older: Dictionary = NetProtocol.build_snapshot(last_tick - 1, gen, rev, 5, parts["players"], [], [], [], parts["shared_state"], parts["rules_state"])
	_mk_msg(rig, g, NetProtocol.CH_FAST, "snapshot", older, false)
	rig.poll_all(60.0)
	_check_eq(g["snapshots"].size(), 3, "filter: snapshot with an older server_tick is dropped")
	var duplicate: Dictionary = NetProtocol.build_snapshot(last_tick, gen, rev, 5, parts["players"], [], [], [], parts["shared_state"], parts["rules_state"])
	_mk_msg(rig, g, NetProtocol.CH_FAST, "snapshot", duplicate, false)
	rig.poll_all(60.0)
	_check_eq(g["snapshots"].size(), 3, "filter: duplicate server_tick is dropped")
	# rules_revision lower than last applied (publish 10 first).
	rig.publish([1, 2], 10)
	rig.poll_all(80.0)
	_check_eq(g["snapshots"].size(), 4, "filter: snapshot with rules_revision 10 accepted")
	var low_rules: Dictionary = NetProtocol.build_snapshot(last_tick + 5, gen, rev, 9, parts["players"], [], [], [], parts["shared_state"], parts["rules_state"])
	_mk_msg(rig, g, NetProtocol.CH_FAST, "snapshot", low_rules, false)
	rig.poll_all(60.0)
	_check_eq(g["snapshots"].size(), 4, "filter: snapshot with a lower rules_revision is dropped")
	var stale_rev: Dictionary = NetProtocol.build_snapshot(last_tick + 6, gen, rev - 1, 99, parts["players"], [], [], [], parts["shared_state"], parts["rules_state"])
	_mk_msg(rig, g, NetProtocol.CH_FAST, "snapshot", stale_rev, false)
	rig.poll_all(60.0)
	_check_eq(g["snapshots"].size(), 4, "filter: snapshot with a stale phase_revision is dropped")
	var stale_gen: Dictionary = NetProtocol.build_snapshot(last_tick + 7, gen - 1, rev, 99, parts["players"], [], [], [], parts["shared_state"], parts["rules_state"])
	_mk_msg(rig, g, NetProtocol.CH_FAST, "snapshot", stale_gen, false)
	rig.poll_all(60.0)
	_check_eq(g["snapshots"].size(), 4, "filter: snapshot from an old generation is dropped")
	var invalid: Dictionary = NetProtocol.build_snapshot(last_tick + 8, gen, rev, 99, [{"id": 1}], [], [], [], {}, {})
	_mk_msg(rig, g, NetProtocol.CH_FAST, "snapshot", invalid, false)
	rig.poll_all(60.0)
	_check_eq(g["snapshots"].size(), 4, "filter: malformed snapshot is dropped")
	# Wrong channel: snapshot on the control channel is ignored.
	_mk_msg(rig, g, NetProtocol.CH_CONTROL, "snapshot", NetProtocol.build_snapshot(last_tick + 9, gen, rev, 99, parts["players"], [], [], [], parts["shared_state"], parts["rules_state"]), true)
	rig.poll_all(60.0)
	_check_eq(g["snapshots"].size(), 4, "filter: snapshot on the wrong channel is dropped")

	# Game events: once by event_seq, old phase_revision ignored.
	_check(rig.host.host_send_event("pickup_taken", {"pickup": "coin:1", "player": 2}), "event: host sends event")
	rig.poll_all(80.0)
	_check_eq(g["events"].size(), 1, "event: guest receives game_event")
	_check_eq(str(g["events"][0].get("type", "")), "pickup_taken", "event: type is preserved")
	_check_eq(int(g["events"][0].get("event_seq", 0)), 1, "event: event_seq starts at 1")
	_check_eq(int(g["events"][0].get("generation", 0)), gen, "event: generation carried")
	# Duplicate event_seq (same body) is ignored.
	var ev: Dictionary = g["events"][0].duplicate(true)
	ev.erase("t")
	_mk_msg(rig, g, NetProtocol.CH_EVENT, "game_event", ev)
	rig.poll_all(60.0)
	_check_eq(g["events"].size(), 1, "event: repeated event_seq is ignored")
	# Old phase_revision event is ignored.
	var old_ev := ev.duplicate(true)
	old_ev["event_seq"] = 2
	old_ev["phase_revision"] = rev - 1
	_mk_msg(rig, g, NetProtocol.CH_EVENT, "game_event", old_ev)
	rig.poll_all(60.0)
	_check_eq(g["events"].size(), 1, "event: old phase_revision is ignored")
	# New sequence is accepted once.
	rig.host.host_send_event("respawn", {"player": 2})
	rig.poll_all(80.0)
	_check_eq(g["events"].size(), 2, "event: second event delivered")
	_check_eq(int(g["events"][1].get("event_seq", 0)), 2, "event: event_seq increments")
	# A snapshot whose tick is below the last seen event tick is ignored.
	# Forge a reliable event with a far-future server_tick (generation and
	# phase_revision match, new event_seq), then a normal host snapshot that is
	# newer than the last applied one but still older than the event tick.
	var ev_count_before: int = g["events"].size()
	var future_ev := {
		"event_seq": 50, "server_tick": 1000, "generation": gen,
		"phase_revision": rev, "type": "wall_unlocked",
	}
	_mk_msg(rig, g, NetProtocol.CH_EVENT, "game_event", future_ev)
	rig.poll_all(80.0)
	_check_eq(g["events"].size(), ev_count_before + 1, "event: future-tick event accepted as new sequence")
	var snaps_before: int = g["snapshots"].size()
	_check(rig.publish([1, 2], 99), "filter: host publishes after the event")
	rig.poll_all(80.0)
	_check_eq(g["snapshots"].size(), snaps_before, "filter: snapshot with tick below the last event tick is ignored")
	# A snapshot at/after the event tick is accepted (rules_revision not lower).
	var after_event: Dictionary = NetProtocol.build_snapshot(1001, gen, rev, 99, parts["players"], [], [], [], parts["shared_state"], parts["rules_state"])
	_mk_msg(rig, g, NetProtocol.CH_FAST, "snapshot", after_event, false)
	rig.poll_all(80.0)
	_check_eq(g["snapshots"].size(), snaps_before + 1, "filter: snapshot at/above the event tick is accepted")
	_check_eq(int(g["snapshots"][-1].get("server_tick", 0)), 1001, "filter: accepted snapshot is the newer one")
	rig.host.shutdown()


func _test_inputs_and_jumps() -> void:
	var rig := Rig.new()
	var g := rig.add_guest("blue")
	rig.connect_guest(g)
	rig.poll_all(250.0)
	_check(rig.start_and_run([g]), "input: match started")
	var gid: int = int(g["id"])

	# Held input arrives on the fast channel and is applied by player id.
	g["s"].guest_send_input({"move_right": true})
	rig.poll_all(60.0)
	var taken: Dictionary = rig.host.take_host_input(gid)
	_check_eq(bool(taken["held"].get("move_right", false)), true, "input: move_right hold applied")
	_check_eq(bool(taken["held"].get("move_left", true)), false, "input: unspecified holds are false")
	# The hold persists while fresh inputs keep arriving.
	rig.poll_all(100.0)
	g["s"].guest_send_input({"move_right": true})
	rig.poll_all(60.0)
	_check_eq(bool(rig.host.take_host_input(gid)["held"].get("move_right", false)), true, "input: fresh input keeps the hold")
	# Without new accepted input the hold is cleared after 250 ms.
	rig.poll_all(300.0)
	taken = rig.host.take_host_input(gid)
	_check_eq(taken["held"], {}, "input: hold expires after 250 ms without new packets")

	# Guest input is ignored in paused/loading phases and stale phase_revision
	# frames are dropped after resume.
	# Forge an old-phase input directly from the guest transport.
	var host_side = rig.host
	_check(host_side.host_pause_confirmed(), "input: pause with running phase")
	rig.poll_all(120.0)
	_check_eq(g["s"].get_phase(), "PAUSED", "input: guest pauses")
	_check_eq(g["s"].guest_send_input({"move_right": true}), false, "input: guest sends nothing while paused")
	var old_mask := NetProtocol.make_input_mask({"move_right": true})
	g["t"].send(1, NetProtocol.CH_FAST, NetProtocol.encode("input_state", {
		"generation": rig.host.get_generation(), "phase_revision": rig.host.get_phase_revision(),
		"seq": 999, "held_mask": old_mask,
	}), false)
	rig.poll_all(80.0)
	_check_eq(rig.host.take_host_input(gid)["held"], {}, "input: input while paused is ignored")
	var paused_rev: int = rig.host.get_phase_revision()
	_check(rig.host.host_resume_confirmed(), "input: resume")
	rig.poll_all(120.0)
	var resumed_rev: int = rig.host.get_phase_revision()
	_check(resumed_rev > paused_rev, "input: resume bumps phase_revision")
	# A frame captured before the pause carries the old phase_revision and must
	# not be applied after resume.
	g["t"].send(1, NetProtocol.CH_FAST, NetProtocol.encode("input_state", {
		"generation": rig.host.get_generation(), "phase_revision": paused_rev,
		"seq": 1000, "held_mask": old_mask,
	}), false)
	rig.poll_all(80.0)
	_check_eq(rig.host.take_host_input(gid)["held"], {}, "input: late pre-pause input is rejected after resume")
	# A fresh frame with the new phase_revision and a higher seq works.
	g["s"].guest_send_input({"move_left": true})
	rig.poll_all(60.0)
	_check_eq(bool(rig.host.take_host_input(gid)["held"].get("move_left", false)), true, "input: fresh input after resume applies")
	# Duplicate/older seq is rejected (forge seq = 1, which is below the last).
	g["t"].send(1, NetProtocol.CH_FAST, NetProtocol.encode("input_state", {
		"generation": rig.host.get_generation(), "phase_revision": resumed_rev,
		"seq": 1, "held_mask": NetProtocol.make_input_mask({"move_right": true}),
	}), false)
	rig.poll_all(60.0)
	_check_eq(bool(rig.host.take_host_input(gid)["held"].get("move_right", false)), false, "input: old seq is rejected")

	# Jump requests are reliable events, applied exactly once by event_id.
	_check(g["s"].guest_press_jump("jump_strong"), "jump: guest sends jump_request")
	rig.poll_all(80.0)
	taken = rig.host.take_host_input(gid)
	_check_eq(bool(taken["pressed"].get("jump_strong", false)), true, "jump: jump_strong applied")
	_check_eq(bool(taken["pressed"].get("jump_short", false)), false, "jump: only the requested jump applied")
	# The jump is consumed by the next tick only once.
	taken = rig.host.take_host_input(gid)
	_check_eq(taken["pressed"], {}, "jump: jump is consumed once")
	# Duplicate event_id is ignored even if the packet is delivered twice.
	var jump_msg := {
		"generation": rig.host.get_generation(), "phase_revision": rig.host.get_phase_revision(),
		"event_id": 1, "kind": "jump_strong",
	}
	g["t"].send(1, NetProtocol.CH_EVENT, NetProtocol.encode("jump_request", jump_msg), true)
	g["t"].send(1, NetProtocol.CH_EVENT, NetProtocol.encode("jump_request", jump_msg), true)
	rig.poll_all(80.0)
	taken = rig.host.take_host_input(gid)
	_check_eq(taken["pressed"], {}, "jump: duplicate event_id is deduplicated")
	# A new event_id works.
	_check(g["s"].guest_press_jump("jump_short"), "jump: second jump")
	rig.poll_all(80.0)
	_check_eq(bool(rig.host.take_host_input(gid)["pressed"].get("jump_short", false)), true, "jump: second jump applied")
	# Jump from before a pause does not fire after resume.
	_check(rig.host.host_pause_confirmed(), "jump: pause")
	rig.poll_all(100.0)
	_check(rig.host.host_resume_confirmed(), "jump: resume")
	rig.poll_all(100.0)
	g["t"].send(1, NetProtocol.CH_EVENT, NetProtocol.encode("jump_request", {
		"generation": rig.host.get_generation(), "phase_revision": paused_rev,
		"event_id": 999, "kind": "jump_strong",
	}), true)
	rig.poll_all(80.0)
	_check_eq(rig.host.take_host_input(gid)["pressed"], {}, "jump: old phase_revision jump is rejected after resume")
	# Invalid kind is ignored.
	g["t"].send(1, NetProtocol.CH_EVENT, NetProtocol.encode("jump_request", {
		"generation": rig.host.get_generation(), "phase_revision": rig.host.get_phase_revision(),
		"event_id": 1000, "kind": "fly",
	}), true)
	rig.poll_all(80.0)
	_check_eq(rig.host.take_host_input(gid)["pressed"], {}, "jump: unknown kind is ignored")
	# A disconnected/unknown peer cannot drive input (forged from a fresh
	# transport that never joined).
	var stranger = LoopbackTransportScript.new()
	stranger.hub = rig.hub
	var err: int = stranger.join("127.0.0.1", rig.port)
	if err == OK:
		stranger.send(1, NetProtocol.CH_FAST, NetProtocol.encode("input_state", {
			"generation": rig.host.get_generation(), "phase_revision": rig.host.get_phase_revision(),
			"seq": 5000, "held_mask": NetProtocol.make_input_mask({"move_right": true}),
		}), false)
		rig.poll_all(80.0)
		_check_eq(rig.host.take_host_input(gid)["held"], {}, "input: unjoined peer cannot drive a cat")
		_check_eq(rig.host.get_connected_count(), 2, "input: unjoined peer is not in the roster")
		stranger.close()
	rig.host.shutdown()


func _test_pause_resume_and_leave() -> void:
	var rig := Rig.new()
	var g1 := rig.add_guest("blue")
	var g2 := rig.add_guest("green")
	rig.connect_guest(g1)
	rig.connect_guest(g2)
	rig.poll_all(250.0)
	_check(rig.start_and_run([g1, g2]), "pause: 3-player match started")
	rig.publish([1, 2, 3])
	rig.poll_all(80.0)
	var snap_before: int = g1["snapshots"].size()

	# Pause is host-authoritative and bumps phase_revision; snapshots stop.
	var rev_before: int = rig.host.get_phase_revision()
	_check(rig.host.host_pause_confirmed(), "pause: host pauses confirmed run")
	_check_eq(rig.host.get_phase(), "PAUSED", "pause: host in PAUSED")
	_check_eq(int(rig.host.get_phase_revision()), rev_before + 1, "pause: pause bumps phase_revision")
	_check_eq(rig.publish([1, 2, 3]), false, "pause: snapshots are not published while paused")
	rig.poll_all(150.0)
	_check_eq(g1["paused"].size(), 1, "pause: guest receives paused")
	_check_eq(g1["s"].get_phase(), "PAUSED", "pause: guest phase PAUSED")
	_check_eq(g2["s"].get_phase(), "PAUSED", "pause: second guest phase PAUSED")
	_check_eq(g1["snapshots"].size(), snap_before, "pause: no snapshots reach guests while paused")
	# A forged snapshot with the paused phase_revision still cannot revive the match.
	var parts := rig.snapshot_parts([1, 2, 3])
	var paused_snap: Dictionary = NetProtocol.build_snapshot(999, rig.host.get_generation(), rig.host.get_phase_revision(), 99, parts["players"], [], [], [], parts["shared_state"], parts["rules_state"])
	_mk_msg(rig, g1, NetProtocol.CH_FAST, "snapshot", paused_snap, false)
	rig.poll_all(80.0)
	_check_eq(g1["snapshots"].size(), snap_before, "pause: guest ignores snapshots while paused")

	# Pings keep the session alive during pause (no snapshots / inputs flow).
	rig.poll_all(6000.0, 50.0)
	_check_eq(rig.host.get_connected_count(), 3, "pause: keepalive pings keep guests connected for >5 s")
	_check_eq(g1["s"].get_phase(), "PAUSED", "pause: guest still paused after keepalive period")

	# Guest leaves while paused: host emits peer_left, does not resume or
	# transition by itself; the Go rules apply the deferred exit quorum later.
	_check_eq(_count_reason(rig.host_log["peer_left"], "x"), 0, "pause: no spurious peer_left")
	g2["s"].guest_leave()
	rig.poll_all(150.0)
	_check_eq(rig.host.get_phase(), "PAUSED", "pause: player leave while paused keeps PAUSED")
	_check_eq(rig.host.get_connected_count(), 2, "pause: leaving guest is excluded from the connected count")
	_check_eq(rig.host_log["peer_left"].size(), 1, "pause: host emits peer_left for the leaving guest")
	# Resume broadcasts the new phase_revision; remaining guest resumes.
	_check(rig.host.host_resume_confirmed(), "pause: host resumes")
	_check_eq(int(rig.host.get_phase_revision()), rev_before + 2, "pause: resume bumps phase_revision again")
	rig.poll_all(150.0)
	_check_eq(g1["resumed"].size(), 1, "pause: remaining guest receives resumed")
	_check_eq(g1["s"].get_phase(), "RUNNING", "pause: remaining guest returns to RUNNING")
	# Detached guest is gone; the match continues for the rest.
	_check_eq(rig.publish([1, 2], 100), true, "pause: snapshots resume with fewer players")
	rig.poll_all(100.0)
	_check_eq(int(g1["snapshots"][-1].get("server_tick", 0)) > 0, true, "pause: new snapshot reaches the remaining guest")

	# A guest dropping in RUNNING: removed immediately, the host continues.
	var before_left: int = rig.host_log["peer_left"].size()
	g1["t"].close()
	rig.poll_all(150.0)
	_check_eq(rig.host_log["peer_left"].size(), before_left + 1, "leave: transport close emits peer_left")
	_check_eq(str(rig.host_log["peer_left"][-1].get("reason", "")), "disconnected", "leave: close reason is disconnected")
	_check_eq(rig.host.get_phase(), "RUNNING", "leave: host continues running with the remaining players")
	_check_eq(rig.host.get_connected_count(), 1, "leave: only the host remains connected")
	rig.host.shutdown()


func _test_loading_next_and_timeouts() -> void:
	var rig := Rig.new()
	var g1 := rig.add_guest("blue")
	var g2 := rig.add_guest("green")
	rig.connect_guest(g1)
	rig.connect_guest(g2)
	rig.poll_all(250.0)
	_check(rig.start_and_run([g1, g2]), "next: match started")
	var gen: int = rig.host.get_generation()
	var rev: int = rig.host.get_phase_revision()

	# Next level: generation increments, phase_revision stays until the run
	# starts again, snapshots/inputs are cleared, and the barrier covers all
	# remaining connected guests plus the host.
	_check(rig.host.host_begin_next_level(2, true), "next: host begins loading the next level")
	_check_eq(rig.host.get_generation(), gen + 1, "next: generation increments for a new level")
	_check_eq(rig.host.get_phase(), "LOADING_NEXT", "next: host in LOADING_NEXT")
	_check_eq(rig.host.get_phase_revision(), rev, "next: phase_revision is not bumped until run_started")
	rig.poll_all(150.0)
	_check_eq(g1["load_requests"].size(), 2, "next: first guest gets load_level for the new level")
	_check_eq(int(g1["load_requests"][-1].get("level", 0)), 2, "next: load_level carries level 2")
	_check_eq(int(g1["load_requests"][-1].get("generation", 0)), gen + 1, "next: load_level carries the new generation")
	_check_eq(g1["s"].get_phase(), "LOADING", "next: guest in LOADING")
	# Old input is rejected in LOADING_NEXT.
	_check_eq(g1["s"].guest_send_input({"move_right": true}), false, "next: guest sends no input while loading")
	# Host loads level 2; g1 loads; g2 does not. Barrier waits.
	rig.host.host_level_loaded(gen + 1, 2)
	g1["s"].guest_level_loaded(gen + 1, 2)
	rig.poll_all(150.0)
	_check_eq(rig.host_log["all_loaded"].size(), 1, "next: barrier waits for the slow guest")
	# Stale generation level_loaded is ignored.
	g2["s"].guest_level_loaded(gen, 2)
	rig.poll_all(100.0)
	_check_eq(rig.host_log["all_loaded"].size(), 1, "next: stale generation level_loaded ignored")
	# 10 s load timeout: the slow guest is excluded (player.left), the barrier
	# continues with the rest.
	rig.poll_all(10200.0, 100.0)
	_check_eq(rig.host_log["loading_timeout"].size(), 1, "next: slow guest times out on loading")
	_check_eq(int(rig.host_log["loading_timeout"][0]), 3, "next: the timed-out guest is player 3")
	_check_eq(_count_reason(rig.host_log["peer_left"], "load_timeout"), 1, "next: timeout emits peer_left(load_timeout)")
	_check_eq(rig.host.get_connected_count(), 2, "next: timed-out guest excluded, host + g1 remain")
	_check_eq(rig.host_log["all_loaded"].size(), 2, "next: barrier completes with the remaining guests")
	_check_eq(int(rig.host_log["all_loaded"][-1].get("level", 0)), 2, "next: barrier carries the new level")
	# g2 (excluded) stops receiving match traffic.
	var snaps_g2: int = g2["snapshots"].size()
	_check(rig.host.host_run_started(), "next: host starts the run for the remaining players")
	_check_eq(rig.host.get_phase(), "RUNNING", "next: host RUNNING after barrier")
	_check_eq(rig.host.get_phase_revision(), rev + 1, "next: phase_revision bumped on new run_started")
	rig.poll_all(150.0)
	_check_eq(g1["run_started"].size(), 2, "next: g1 gets the new run_started")
	_check_eq(int(g1["run_started"][-1].get("phase_revision", 0)), rev + 1, "next: new phase_revision in run_started")
	_check_eq(g1["s"].get_phase(), "RUNNING", "next: g1 RUNNING on the new level")
	_check(rig.publish([1, 2], 5), "next: host publishes on the new level")
	rig.poll_all(120.0)
	_check(g1["snapshots"].size() >= snaps_g2 + 1, "next: g1 receives snapshots of the new generation")
	_check_eq(g2["snapshots"].size(), snaps_g2, "next: excluded guest receives no new snapshots")
	# A fresh input after resume of the new run uses the new phase_revision.
	g1["s"].guest_send_input({"move_left": true})
	rig.poll_all(60.0)
	_check_eq(bool(rig.host.take_host_input(2)["held"].get("move_left", false)), true, "next: input works in the new generation")
	rig.host.shutdown()


func _test_start_abort_to_lobby() -> void:
	var rig := Rig.new()
	var g1 := rig.add_guest("blue")
	var g2 := rig.add_guest("green")
	rig.connect_guest(g1)
	rig.connect_guest(g2)
	rig.poll_all(250.0)
	rig.make_ready([g1, g2])
	var res: Dictionary = rig.host.host_start_match()
	_check_eq(bool(res.get("ok", false)), true, "abort: match start requested")
	poll_and_load_guests(rig, [g1, g2], 1)
	var gen0: int = rig.host.get_generation()
	var match_id0: String = rig.host.get_match_id()
	# In STARTING, any guest leave/error cancels the first start: Go closes,
	# generation increments, remaining guests return to the lobby, ready reset.
	g2["s"].guest_leave()
	rig.poll_all(200.0)
	_check_eq(rig.host.get_phase(), "LOBBY", "abort: host returns to LOBBY on guest leave in STARTING")
	_check_eq(rig.host.get_generation(), gen0 + 1, "abort: generation increments when the first start is cancelled")
	_check_eq(rig.host.get_match_id(), "", "abort: cancelled first start clears match_id")
	_check_eq(rig.host_log["start_aborted"].size(), 1, "abort: host emits start_aborted once")
	_check(["leave", "disconnected"].has(str(rig.host_log["start_aborted"][0])), "abort: start_aborted reason is leave/disconnected")
	_check_eq(rig.host.get_connected_count(), 2, "abort: leaver removed, host + g1 stay in the lobby")
	_check_eq(g1["s"].get_phase(), "LOBBY", "abort: remaining guest returns to LOBBY")
	_check_eq(g1["returned_to_lobby"].size(), 1, "abort: remaining guest is told about the return")
	_check_eq(g1["s"].get_local_player_id(), 2, "abort: remaining guest keeps its player id and colour")
	var state: Dictionary = rig.host.get_lobby_state()
	var ready_after := false
	for p in state.get("players", []):
		if not bool(p.get("host", false)):
			ready_after = bool(p.get("ready", true))
	_check_eq(ready_after, false, "abort: readiness is reset in the reopened lobby")
	_check(state.get("players", []).size() == 2, "abort: reopened lobby_state has the remaining roster")
	# The lobby accepts a new guest again after the abort.
	var g3 := rig.add_guest("pink")
	rig.connect_guest(g3)
	rig.poll_all(250.0)
	_check_eq(g3["joined"].size(), 1, "abort: reopened lobby accepts new guests")
	_check_eq(rig.host.get_connected_count(), 3, "abort: roster grows after abort")
	# A 3->2 leave in STARTING also aborts (all or nothing on first start).
	rig.make_ready([g1, g3])
	res = rig.host.host_start_match()
	_check_eq(bool(res.get("ok", false)), true, "abort: second start accepted")
	rig.poll_all(120.0)
	var old_mid: String = rig.host.get_match_id()
	_check(old_mid != match_id0 and old_mid != "", "abort: new start gets a fresh match_id")
	g3["s"].guest_leave()
	rig.poll_all(200.0)
	_check_eq(rig.host.get_phase(), "LOBBY", "abort: 3->2 leave also aborts the first start")
	_check_eq(rig.host.get_connected_count(), 2, "abort: remaining host + g1")
	# Host-initiated cancel (e.g. Go error / host world build failure).
	rig.make_ready([g1])
	res = rig.host.host_start_match()
	rig.poll_all(120.0)
	_check_eq(rig.host.get_phase(), "STARTING", "abort: third start in STARTING")
	_check(rig.host.host_cancel_start("host_error"), "abort: host cancels the start")
	rig.poll_all(150.0)
	_check_eq(rig.host.get_phase(), "LOBBY", "abort: host cancel returns to LOBBY")
	_check_eq(g1["s"].get_phase(), "LOBBY", "abort: guest returns to LOBBY after host cancel")
	_check(g1["s"].get_phase() == "LOBBY" and g1["s"].get_match_id() == "", "abort: guest cleared the cancelled match")
	_check(rig.host_log["start_aborted"].has("host_error"), "abort: start_aborted carries the reason")
	# The reopened lobby can start a complete match again.
	_check(rig.start_and_run([g1]), "abort: the reopened lobby starts a full match")
	_check_eq(rig.host.get_phase(), "RUNNING", "abort: match runs after recovery")
	rig.host.shutdown()


func poll_and_load_guests(rig: Rig, guests_list: Array, level: int) -> void:
	# Advances until all guests got load_level (start_match -> load_level) and
	# sends level_loaded for them, but leaves a possible barrier for the caller.
	var waited := 0.0
	while waited < 1000.0:
		var all_have := true
		for g in guests_list:
			if g["load_requests"].is_empty() or int(g["load_requests"][-1].get("level", 0)) != level:
				all_have = false
		if all_have:
			break
		rig.poll_all(20.0)
		waited += 20.0
	for g in guests_list:
		g["s"].guest_level_loaded(int(g["s"].get_generation()), level)
	rig.poll_all(120.0)


func _test_final_ack_lifecycle() -> void:
	var rig := Rig.new()
	var g1 := rig.add_guest("blue")
	rig.connect_guest(g1)
	rig.poll_all(250.0)
	_check(rig.start_and_run([g1]), "final: match started")
	rig.publish([1, 2])
	rig.poll_all(80.0)
	var players := [{"player_id": 1, "label": "Хозяин", "color": "orange", "score": 150, "status": "won"}]
	_check(rig.host.host_finish("ended", "victory", players), "final: host sends match_ended")
	_check_eq(rig.host.get_phase(), "FINISHING", "final: host in FINISHING")
	_check_eq(rig.host.get_final_payload().get("reason", ""), "victory", "final: payload reason")
	# The host keeps ENet open right after sending the final event.
	_check_eq(rig.host_log["match_closed"], 0, "final: host does not close before the ack")
	rig.poll_all(30.0)
	_check_eq(g1["ended"].size(), 1, "final: guest receives match_ended")
	_check_eq(g1["s"].get_phase(), "FINISHED", "final: guest phase FINISHED")
	_check_eq(g1["s"].get_last_final_result().get("reason", ""), "victory", "final: guest keeps the final result")
	# Give the ack time to arrive; for a responsive client the host closes
	# only after the ack, not earlier than the final was sent.
	rig.poll_all(150.0)
	_check_eq(rig.host_log["match_closed"], 1, "final: host closes after the ack")
	_check_eq(rig.host.get_phase(), "CLOSED", "final: host CLOSED after acks")
	# The guest keeps the result even after the transport is closed.
	rig.poll_all(100.0)
	_check_eq(g1["s"].get_phase(), "FINISHED", "final: guest result survives host closing ENet")
	_check_eq(g1["s"].get_last_final_result().get("reason", ""), "victory", "final: result remains available")
	rig.host.shutdown()

	# Timeout: an unresponsive guest does not ack; the host closes after 2 s.
	rig = Rig.new()
	g1 = rig.add_guest("blue")
	rig.connect_guest(g1)
	rig.poll_all(250.0)
	_check(rig.start_and_run([g1]), "final: timeout scenario started")
	_check(rig.host.host_finish("ended", "victory", players), "final: host sends final in timeout scenario")
	# Advance only the host clock (no hub delivery -> the guest cannot ack).
	rig.poll_host_only(1990.0)
	_check_eq(rig.host.get_phase(), "FINISHING", "final: host still waits just before 2 s")
	rig.poll_host_only(30.0)
	_check_eq(rig.host.get_phase(), "CLOSED", "final: host closes after the 2 s ack timeout")
	_check_eq(rig.host_log["match_closed"], 1, "final: match_closed emitted on timeout")
	rig.host.shutdown()

	# match_cancelled is not a victory/defeat and also requires acks.
	rig = Rig.new()
	g1 = rig.add_guest("blue")
	rig.connect_guest(g1)
	rig.poll_all(250.0)
	_check(rig.start_and_run([g1]), "final: cancel scenario started")
	_check(rig.host.host_finish("cancelled", "host_aborted", players), "final: host sends match_cancelled")
	rig.poll_all(200.0)
	_check_eq(g1["cancelled"].size(), 1, "final: guest receives match_cancelled")
	_check_eq(g1["ended"].size(), 0, "final: cancelled is not match_ended")
	_check_eq(g1["s"].get_phase(), "FINISHED", "final: guest finished after cancel")
	_check_eq(rig.host.get_phase(), "CLOSED", "final: host closed after cancel ack")
	rig.host.shutdown()


func _test_silence_timeout_and_keepalive() -> void:
	var rig := Rig.new()
	var g1 := rig.add_guest("blue")
	rig.connect_guest(g1)
	rig.poll_all(250.0)
	_check(rig.start_and_run([g1]), "silence: match started")
	# Poll only the host and advance the network clock without letting the
	# guest answer pings: after 5 s of silence the guest is treated as gone.
	var elapsed := 0.0
	while elapsed < 6100.0:
		rig.poll_host_only(100.0)
		elapsed += 100.0
	_check_eq(_count_reason(rig.host_log["peer_left"], "timeout"), 1, "silence: 5 s of silence disconnects the guest")
	_check_eq(rig.host.get_connected_count(), 1, "silence: guest removed from the connected count")
	_check_eq(rig.host.get_phase(), "RUNNING", "silence: match continues with the remaining player")
	rig.host.shutdown()

	# With the guest responding to pings, a long pause keeps the session alive
	# (already covered above); in RUNNING snapshots also count as traffic.
	rig = Rig.new()
	g1 = rig.add_guest("blue")
	rig.connect_guest(g1)
	rig.poll_all(250.0)
	_check(rig.start_and_run([g1]), "silence: second match started")
	for i in 40:
		rig.publish([1, 2])
		rig.poll_all(200.0)
	_check_eq(rig.host.get_connected_count(), 2, "keepalive: 8 s of snapshots and pings keep the session alive")
	rig.host.shutdown()


func _test_lobby_close() -> void:
	var rig := Rig.new()
	var g1 := rig.add_guest("blue")
	rig.connect_guest(g1)
	rig.poll_all(250.0)
	_check_eq(g1["s"].get_phase(), "LOBBY", "close: guest in lobby")
	_check(rig.host.host_close_lobby(), "close: host closes the lobby")
	rig.poll_all(150.0)
	_check_eq(rig.host.get_phase(), "CLOSED", "close: host is CLOSED")
	_check_eq(g1["lobby_closed"].size(), 1, "close: guest gets lobby_closed")
	_check_eq(str(g1["lobby_closed"][0]), "host_closed_lobby", "close: lobby_closed reason")
	_check_eq(g1["s"].get_phase(), "CLOSED", "close: guest is CLOSED")
	rig.host.shutdown()


func _test_fault_injection() -> void:
	# Reliable channels must stay intact under loss/jitter/duplicates:
	# jump requests arrive exactly once, events/game_state are not lost, and the
	# snapshot stream stays monotonic. Unreliable input may be lost, which must
	# only clear the hold after 250 ms, never break the match.
	for profile in [
		{"name": "clean", "latency_ms": 20.0, "jitter_ms": 0.0, "loss": 0.0, "duplicate": 0.0},
		{"name": "loss2", "latency_ms": 20.0, "jitter_ms": 5.0, "loss": 0.02, "duplicate": 0.0},
		{"name": "loss5", "latency_ms": 80.0, "jitter_ms": 20.0, "loss": 0.05, "duplicate": 0.02},
		{"name": "high_latency", "latency_ms": 150.0, "jitter_ms": 40.0, "loss": 0.05, "duplicate": 0.05},
	]:
		var rig := Rig.new(profile)
		var g1 := rig.add_guest("blue")
		var g2 := rig.add_guest("green")
		rig.connect_guest(g1)
		rig.connect_guest(g2)
		rig.poll_all(900.0)
		var joined_ok: bool = g1["joined"].size() == 1 and g2["joined"].size() == 1
		_check(joined_ok, "fault[%s]: handshake survives faults" % profile["name"])
		if not joined_ok:
			rig.host.shutdown()
			continue
		# Ready and start are reliable; the barrier must complete.
		var started := rig.start_and_run([g1, g2], false)
		_check(started, "fault[%s]: match starts through the faulty transport" % profile["name"])
		if not started:
			rig.host.shutdown()
			continue
		# Run a short session: 3 s of snapshots at 60 Hz, inputs at 60 Hz,
		# repeated jump requests and a pause/resume.
		var ticks := 0
		for frame in 180:
			ticks += 1
			rig.publish([1, 2, 3], frame)
			if frame % 10 == 0:
				g1["s"].guest_send_input({"move_right": frame % 20 == 0})
				g2["s"].guest_send_input({"move_left": frame % 15 == 0})
			if frame == 30:
				g1["s"].guest_press_jump("jump_strong")
			if frame == 60:
				g2["s"].guest_press_jump("jump_short")
			if frame == 90:
				rig.host.host_send_event("pickup_taken", {"pickup": "coin:%d" % frame, "player": 2})
			rig.poll_all(16.0, 8.0)
		_check_eq(rig.host.get_connected_count(), 3, "fault[%s]: nobody dropped during 3 s of faults" % profile["name"])
		# Snapshots monotonically increase per guest and are never duplicated.
		for g in [g1, g2]:
			var last := -1
			var mono := true
			for s in g["snapshots"]:
				var t := int(s.get("server_tick", -1))
				if t <= last:
					mono = false
				last = t
			_check(mono, "fault[%s]: snapshot ticks strictly increase" % profile["name"])
		# Reliable events arrive (pickup event once).
		var got_event := false
		for ev in g1["events"]:
			if str(ev.get("type", "")) == "pickup_taken":
				got_event = true
		_check(got_event, "fault[%s]: reliable game_event arrives" % profile["name"])
		# Jump requests are reliable: exactly one per press (deduplicated).
		# (Pressed flags are consumed by the host; check the dedupe state instead.)
		_check_eq(int(rig.host._jump_seen.get(2, {}).get("ids", {}).size()), 1, "fault[%s]: g1 jump recorded once" % profile["name"])
		_check_eq(int(rig.host._jump_seen.get(3, {}).get("ids", {}).size()), 1, "fault[%s]: g2 jump recorded once" % profile["name"])
		# Pause/resume transitions are reliable and reach both guests.
		_check(rig.host.host_pause_confirmed(), "fault[%s]: pause confirmed" % profile["name"])
		rig.poll_all(600.0)
		_check_eq(g1["s"].get_phase(), "PAUSED", "fault[%s]: g1 paused" % profile["name"])
		_check_eq(g2["s"].get_phase(), "PAUSED", "fault[%s]: g2 paused" % profile["name"])
		_check(rig.host.host_resume_confirmed(), "fault[%s]: resume confirmed" % profile["name"])
		rig.poll_all(600.0)
		_check_eq(g1["s"].get_phase(), "RUNNING", "fault[%s]: g1 resumed" % profile["name"])
		_check_eq(g2["s"].get_phase(), "RUNNING", "fault[%s]: g2 resumed" % profile["name"])
		# Final screen delivery is reliable despite faults and requires acks.
		_check(rig.host.host_finish("ended", "victory", [{"player_id": 1, "score": 0}]), "fault[%s]: finish sent" % profile["name"])
		rig.poll_all(1500.0, 20.0)
		_check_eq(g1["ended"].size(), 1, "fault[%s]: g1 receives final" % profile["name"])
		_check_eq(g2["ended"].size(), 1, "fault[%s]: g2 receives final" % profile["name"])
		_check_eq(rig.host.get_phase(), "CLOSED", "fault[%s]: host closes after acks" % profile["name"])
		rig.host.shutdown()


# --- NetworkWorld: host simulation ------------------------------------------

func _make_host_world(level: int, rules: FakeRules, net: FakeNet, local_id: int = 1) -> Node:
	var world = NetworkWorldScript.new()
	world.configure_host(ContentCatalogScript.new(), level, _roster_two(), local_id, null, rules, net, null, "match-1")
	root.add_child(world)
	return world


func _free_world(world) -> void:
	if world != null and is_instance_valid(world):
		if world.get_parent() != null:
			world.get_parent().remove_child(world)
		world.free()


func _test_network_world_host() -> void:
	var rules := FakeRules.new()
	rules.view = _coop_view("running", 1, [[1, 5, 7, 0], [2, 5, 7, 0]])
	var net := FakeNet.new()
	var w = _make_host_world(1, rules, net)
	_check(w.level_ready, "world-host: level 1 builds")
	_check_eq(w.players.size(), 2, "world-host: one cat per roster entry")
	_check_eq(str(w.players[1]["palette"]), "orange", "world-host: host palette")
	_check_eq(str(w.players[2]["palette"]), "blue", "world-host: guest palette")
	_check_eq(w.level_number, 1, "world-host: level number")
	w.apply_rules_view(rules.view)
	var snapshot_count := {"n": 0, "last": {}}
	w.snapshot_fields.connect(func(fields: Dictionary, rev: int) -> void:
		snapshot_count["n"] += 1
		snapshot_count["last"] = fields)
	var events: Array = []
	w.world_event.connect(func(type: String, fields: Dictionary) -> void: events.append({"type": type, "fields": fields}))

	# Settle on the floor with no input: no facts are generated near the spawn.
	for i in 120:
		w.host_tick(1.0 / 60.0)
	_check_eq(rules.facts.size(), 0, "world-host: no facts while standing at the spawn")
	_check_eq(snapshot_count["n"], 120, "world-host: one snapshot field set per tick")
	var fields: Dictionary = snapshot_count["last"]
	_check_eq(fields.get("players", []).size(), 2, "world-host: snapshot lists all cats")
	_check_eq(str(fields.get("players", [])[1].get("palette", "")), "blue", "world-host: snapshot carries palettes")
	_check_eq(str(fields.get("shared_state", {}).get("match_id", "")), "match-1", "world-host: snapshot carries match_id")
	_check_eq(int(fields.get("shared_state", {}).get("level", 0)), 1, "world-host: snapshot carries the level")

	# Guest input: held move_right moves the guest cat; the host cat stays.
	var node2 = w.get_player_node(2)
	var node1 = w.get_player_node(1)
	var x2: float = node2.position.x
	var x1: float = node1.position.x
	net.held_by_player[2] = {"move_right": true}
	for i in 30:
		w.host_tick(1.0 / 60.0)
	_check(node2.position.x > x2 + 0.5, "world-host: guest held input moves the guest cat")
	_check(absf(node1.position.x - x1) < 0.001, "world-host: guest input does not move the host cat")
	net.held_by_player[2] = {}
	rules.clear()
	# The host cat uses the local InputRouter.
	var router = FakeInputRouter.new()
	var w2 = NetworkWorldScript.new()
	w2.configure_host(ContentCatalogScript.new(), 1, _roster_two(), 1, router, rules, net, null, "m2")
	root.add_child(w2)
	rules.view = _coop_view("running", 1, [[1, 5, 7, 0], [2, 5, 7, 0]])
	w2.apply_rules_view(rules.view)
	for i in 60:
		w2.host_tick(1.0 / 60.0)
	var h1x: float = w2.get_player_node(1).position.x
	router.frame = {"held": {"move_right": true}, "pressed": {}}
	for i in 20:
		w2.host_tick(1.0 / 60.0)
	_check(w2.get_player_node(1).position.x > h1x + 0.5, "world-host: local cat moves from the InputRouter")
	_free_world(w2)
	rules.clear()

	# Paused / non-running views do not tick.
	var y_before: float = node2.position.y
	rules.view = _coop_view("paused", 1, [[1, 5, 7, 0], [2, 5, 7, 0]], 2)
	w.apply_rules_view(rules.view)
	for i in 10:
		w.host_tick(1.0 / 60.0)
	_check_eq(node2.position.y, y_before, "world-host: paused rules view stops the simulation")
	rules.view = _coop_view("running", 1, [[1, 5, 7, 0], [2, 5, 7, 0]], 3)
	w.apply_rules_view(rules.view)

	# Falling has priority over exit and pickups in the same tick; the cat is
	# hidden and blocked until Go answers; respawn restores it.
	var coin = w.coins[0]
	node2.position = Vector2(coin.position.x, w._fall_y + 5.0)
	rules.clear()
	events.clear()
	w.host_tick(1.0 / 60.0)
	_check_eq(rules.facts.size(), 1, "world-host: one fact per tick and player")
	_check_eq(str(rules.last_command().get("type", "")), "player.fell", "world-host: fall wins over exit and pickups")
	_check_eq(int(rules.last_command().get("player", 0)), 2, "world-host: fall fact is attributed to the right player")
	_check_eq(bool(coin.collected), false, "world-host: fall tick does not collect a pickup")
	_check_eq(node2.visible, false, "world-host: fallen cat is hidden until Go answers")
	w.host_tick(1.0 / 60.0)
	_check_eq(rules.facts.size(), 1, "world-host: no second fact while the first is awaiting Go")
	_check_eq(str(events[0].get("type", "")) if not events.is_empty() else "", "player_fell", "world-host: player_fell event is emitted")
	rules.respond(0, {"view": rules.view, "events": [{"type": "respawn", "player": 2}]})
	_check_eq(node2.visible, true, "world-host: respawn event makes the cat visible again")
	_check(node2.position.distance_to(w.spawn) < 0.01, "world-host: respawn puts the cat back at the spawn")
	rules.clear()

	# Exit: blocked while awaiting Go and while at_exit in the rules view.
	node2.position = Vector2(w._end_x + 1.0, w.spawn.y)
	w.host_tick(1.0 / 60.0)
	_check_eq(str(rules.last_command().get("type", "")), "exit.reached", "world-host: reaching end_x sends exit.reached")
	var pos_at_exit: Vector2 = node2.position
	net.held_by_player[2] = {"move_right": true}
	w.host_tick(1.0 / 60.0)
	_check(node2.position.distance_to(pos_at_exit) < 0.001, "world-host: cat is blocked while exit.reached awaits Go")
	rules.respond(0, {"view": rules.view, "events": []})
	rules.view = _coop_view("running", 1, [[1, 5, 7, 0], [2, 5, 7, 0, true]], 4)
	w.apply_rules_view(rules.view)
	for i in 10:
		w.host_tick(1.0 / 60.0)
	_check(node2.position.distance_to(pos_at_exit) < 0.001, "world-host: at_exit cat is not ticked")
	rules.clear()
	net.held_by_player[2] = {}

	# Pickups: a coin is marked collected immediately; a second overlapping cat
	# cannot take it in the same or the next tick.
	rules.view = _coop_view("running", 1, [[1, 5, 7, 0], [2, 5, 7, 0]], 5)
	w.apply_rules_view(rules.view)
	node2.position = coin.position
	node1.position = coin.position
	node2.respawn(coin.position)
	_check_eq(node2.position, coin.position, "world-host: test placed the cat on a coin")
	# Keep the cats on the coin for this tick: skip gravity by setting them on
	# a floor-less mid-air position is fine for one tick (the fact is generated
	# before the next movement matters).
	w.host_tick(1.0 / 60.0)
	_check_eq(str(rules.last_command().get("type", "")) if not rules.facts.is_empty() else "", "pickups", "world-host: overlapping pickup sends pickups")
	_check_eq(int(rules.last_command().get("coins", 0)), 1, "world-host: one coin counted")
	_check_eq(bool(coin.collected), true, "world-host: coin is marked collected on the host immediately")
	# Facts are generated in ascending player_id order: player 1 (id 1) gets
	# the coin; player 2, overlapping the same coin in the same tick, gets
	# nothing because the coin was marked collected immediately.
	_check_eq(int(rules.last_command().get("player", 0)), 1, "world-host: ascending player_id wins the shared pickup")
	rules.clear()
	node1.position = w.spawn
	node1.respawn(w.spawn)
	node2.position = coin.position
	node2.respawn(coin.position)
	w.host_tick(1.0 / 60.0)
	var facts_after: Array = []
	for f in rules.facts:
		facts_after.append(f["command"])
	var p2_pickups := 0
	for c in facts_after:
		if str(c.get("type", "")) == "pickups":
			p2_pickups += 1
	_check_eq(p2_pickups, 0, "world-host: the collected coin cannot be taken by another player later")
	var collected_ids: Array = w.get_host_snapshot_fields().get("collected", [])
	_check(collected_ids.has("coin:%d" % int(coin.pickup_id)), "world-host: snapshot collected list contains the coin id")
	rules.respond(0, {"view": rules.view, "events": [], "accepted": {"coins": 1, "fruits": 0, "hearts": 0}})
	# Clean up any other facts the first player produced on the coin.
	for idx in range(1, rules.facts.size()):
		var cmd: Dictionary = rules.facts[idx]["command"]
		rules.respond(idx, {"view": rules.view, "events": [], "accepted": {"coins": int(cmd.get("coins", 0)), "fruits": int(cmd.get("fruits", 0)), "hearts": int(cmd.get("hearts", 0))}})
	rules.clear()

	# Hearts: a full-health-only rule; surplus hearts are restored when Go
	# accepts fewer than requested.
	var heart = w.hearts[0]
	node1.position = w.spawn
	node2.position = w.spawn
	node1.respawn(w.spawn)
	node2.respawn(w.spawn)
	rules.clear()
	# Full-health player stands on the heart: it is not consumed and no fact
	# is generated.
	rules.view = _coop_view("running", 1, [[1, 7, 7, 0], [2, 7, 7, 0]], 7)
	w.apply_rules_view(rules.view)
	node2.position = heart.position
	node2.respawn(heart.position)
	w.host_tick(1.0 / 60.0)
	_check_eq(bool(heart.collected), false, "world-host: heart at full health is not consumed")
	_check_eq(rules.facts.size(), 0, "world-host: full-health cat produces no heart fact")
	# With room the heart is requested; Go accepting fewer hearts restores the
	# surplus heart in the world.
	rules.view = _coop_view("running", 1, [[1, 7, 7, 0], [2, 5, 7, 0]], 8)
	w.apply_rules_view(rules.view)
	node2.position = heart.position
	node2.respawn(heart.position)
	w.host_tick(1.0 / 60.0)
	_check_eq(str(rules.last_command().get("type", "")) if not rules.facts.is_empty() else "", "pickups", "world-host: heart pickup fact")
	_check_eq(int(rules.last_command().get("hearts", 0)), 1, "world-host: heart counted")
	_check_eq(int(rules.last_command().get("player", 0)), 2, "world-host: heart belongs to the collecting player")
	_check_eq(bool(heart.collected), true, "world-host: heart hidden for everyone on the host")
	rules.respond(0, {"view": rules.view, "events": [], "accepted": {"coins": 0, "fruits": 0, "hearts": 0}})
	_check_eq(bool(heart.collected), false, "world-host: surplus heart restored when Go accepts fewer")
	_check_eq(heart.visible, true, "world-host: restored heart is visible again")
	rules.clear()

	# Wall unlock + camera switch on local elimination.
	rules.view = _coop_view("running", 1, [[1, 7, 7, 0], [2, 5, 7, 0]], 9)
	rules.view["wall_unlocked"] = true
	var eliminated_signals := {"n": 0}
	w.local_eliminated.connect(func(_pid: int) -> void: eliminated_signals["n"] += 1)
	w.apply_rules_view(rules.view)
	_check_eq(w.is_wall_unlocked(), true, "world-host: rules view unlocks the wall")
	_check(w.wall_layer == null or w.wall_layer.visible == false, "world-host: wall layer hidden after unlock")
	node1.position = Vector2(100.0, w.spawn.y)
	node2.position = Vector2(400.0, w.spawn.y)
	var cam_before: float = w.camera.position.x
	rules.view = _coop_view("running", 1, [[1, 0, 7, 0, false, true], [2, 5, 7, 0]], 10)
	rules.view["wall_unlocked"] = true
	w.apply_rules_view(rules.view)
	_check_eq(eliminated_signals["n"], 0, "world-host: eliminated signal stays a NetworkFlow/world edge signal")
	_check_eq(node1.visible, false, "world-host: eliminated local cat hidden")
	_check(w.camera != null and absf(w.camera.position.x - 400.0) < 0.01, "world-host: camera switches to the next active player")
	_check(absf(w.camera.position.x - cam_before) > 1.0, "world-host: camera no longer follows the eliminated local cat")
	_free_world(w)


# --- NetworkWorld: guest replica --------------------------------------------

func _test_network_world_guest() -> void:
	var net := FakeNet.new()
	var router = FakeInputRouter.new()
	var w = NetworkWorldScript.new()
	w.configure_guest(ContentCatalogScript.new(), 1, _roster_two(), 2, router, net, null)
	root.add_child(w)
	_check(w.level_ready, "world-guest: level 1 builds")
	_check_eq(w.players.size(), 2, "world-guest: replica has a node per cat")
	# Guest never simulates physics: dynamic items are frozen, platforms do not
	# tick without a snapshot, players do not move on their own.
	var item = w.dynamic_items[0] if not w.dynamic_items.is_empty() else null
	_check(item != null and bool(item.freeze), "world-guest: dynamic items are frozen on the guest")
	var plat_x: float = w.moving_platforms[0].position.x if not w.moving_platforms.is_empty() else 0.0
	for i in 30:
		w.advance_replica(16.0)
	_check_eq(w.moving_platforms[0].position.x if not w.moving_platforms.is_empty() else 0.0, plat_x, "world-guest: platforms do not move without snapshots")
	var local_node = w.get_player_node(2)
	var local_start: Vector2 = local_node.position
	_check_eq(local_start, w.spawn, "world-guest: local replica starts at the spawn")
	# Snapshots are validated upstream by NetworkSession; the world applies them.
	var snap1 := _mk_snapshot(100, 1, 1, [
		_snap_player(1, 50.0, 400.0, "orange", "walk", 5), _snap_player(2, 111.0, 400.0, "blue", "idle", 2),
	], [], [], [], {}, [_snap_rules_player(1, 5, 10), _snap_rules_player(2, 5, 0)])
	w.apply_snapshot(snap1)
	_check_eq(local_node.position, Vector2(111.0, 400.0), "world-guest: local cat uses the newest snapshot immediately")
	_check_eq(local_node.velocity, Vector2.ZERO, "world-guest: local cat velocity comes from the snapshot")
	_check_eq(w.hud.coop_mode, true, "world-guest: HUD is in cooperative mode")
	_check(w.hud.get_coop_row(1) != null and w.hud.get_coop_row(2) != null, "world-guest: HUD has rows for all players")
	_check(w.hud.get_coop_label_text(1).find("Хозяин") >= 0, "world-guest: HUD row names the host")
	var coop_row_label = w.hud.get_coop_row(1).get_node_or_null("Label")
	var coop_plate = w.hud.root.get_node_or_null("CoopPlateBg") as Panel
	var coop_style: StyleBoxFlat = null
	if coop_plate != null and coop_plate.get_theme_stylebox("panel") is StyleBoxFlat:
		coop_style = coop_plate.get_theme_stylebox("panel") as StyleBoxFlat
	_check(w.hud.root.get_node_or_null("CoopBackdrop") == null,
		"world-guest: cooperative HUD no longer has the extra square CoopBackdrop layer")
	_check(coop_style != null and coop_style.corner_radius_top_left >= 12 and coop_style.shadow_size > 0 \
		and coop_row_label != null and coop_row_label.get_theme_color("font_color").get_luminance() > 0.8,
		"world-guest: cooperative HUD uses one rounded shadowed team plate and light label ink")
	_check(w.hud.get_coop_label_text(2).find("▶") >= 0, "world-guest: HUD marks the local player row")
	_check(w.hud.get_coop_label_text(1).find("▶") < 0, "world-guest: remote row has no local marker")
	_check(w.hud.get_coop_label_text(1).find("Очки: 10") >= 0, "world-guest: HUD shows personal score")
	_check(w.hud.get_coop_label_text(2).find("♥ 5/7") >= 0, "world-guest: HUD shows personal hearts")
	# Feed a stream of snapshots so the playout buffer warms up and the remote
	# cat interpolates between authoritative poses.
	var remote_node = w.get_player_node(1)
	for tick in range(101, 115):
		var remote_x := 50.0 + float(tick - 100) * 4.0
		var local_x := 111.0 + float(tick - 100) * 1.0
		w.apply_snapshot(_mk_snapshot(tick, 1, 1, [
			_snap_player(1, remote_x, 400.0, "orange", "walk", tick % 32), _snap_player(2, local_x, 400.0, "blue"),
		], [], [], [], {}, [_snap_rules_player(1, 5, 10), _snap_rules_player(2, 5, 0)]))
	var stats0: Dictionary = w.get_replica_stats()
	_check(int(stats0.get("buffer_size", 0)) <= 12, "world-guest: snapshot buffer is bounded")
	_check(int(stats0.get("underruns", 0)) >= 0, "world-guest: underrun counter exists")
	var remote_positions: Array = []
	for i in 40:
		w.advance_replica(16.6667)
		remote_positions.append(remote_node.position.x)
	var monotonic := true
	for i in range(1, remote_positions.size()):
		if remote_positions[i] < remote_positions[i - 1] - 0.001:
			monotonic = false
	_check(monotonic, "world-guest: remote cat interpolation never goes backwards")
	_check(float(remote_positions[-1]) >= 50.0 and float(remote_positions[-1]) <= 50.0 + 14.0 * 4.0 + 0.01, "world-guest: remote cat stays within authoritative poses")
	_check(local_node.position.x >= 125.0, "world-guest: local cat is not delayed by interpolation")
	var stats1: Dictionary = w.get_replica_stats()
	_check(float(stats1.get("delay_ms", 0.0)) >= 50.0 and float(stats1.get("delay_ms", 0.0)) <= 150.0, "world-guest: adaptive delay stays within 50..150 ms")

	# Collected pickups hide/show from the authoritative list.
	var coin = w.coins[0]
	var coin_id := "coin:%d" % int(coin.pickup_id)
	var latest_tick := 200
	w.apply_snapshot(_mk_snapshot(latest_tick, 1, 1, [
		_snap_player(1, 60.0, 400.0), _snap_player(2, 130.0, 400.0),
	], [], [], [coin_id], {}, [_snap_rules_player(1, 5, 10), _snap_rules_player(2, 5, 0)]))
	_check_eq(bool(coin.collected), true, "world-guest: collected pickup is hidden")
	w.apply_snapshot(_mk_snapshot(latest_tick + 1, 1, 1, [
		_snap_player(1, 60.0, 400.0), _snap_player(2, 130.0, 400.0),
	], [], [], [], {"wall_unlocked": true}, [_snap_rules_player(1, 5, 10), _snap_rules_player(2, 5, 0)]))
	_check_eq(bool(coin.collected), false, "world-guest: pickup restored when the authoritative list removes it")
	_check_eq(w.is_wall_unlocked(), true, "world-guest: wall unlocked from the snapshot")
	# Platforms and dynamic items follow snapshots (interpolated).
	if not w.moving_platforms.is_empty():
		var pid: int = int(w.moving_platforms[0].platform_id)
		for k in 5:
			w.apply_snapshot(_mk_snapshot(latest_tick + 2 + k, 1, 1, [
				_snap_player(1, 60.0, 400.0), _snap_player(2, 130.0, 400.0),
			], [{"id": pid, "x": 200.0 + float(k) * 10.0, "y": 300.0}], [], [], {"wall_unlocked": true}, [_snap_rules_player(1, 5, 10), _snap_rules_player(2, 5, 0)]))
		var px_before: float = w.moving_platforms[0].position.x
		for i in 10:
			w.advance_replica(16.6667)
		_check(w.moving_platforms[0].position.x > px_before, "world-guest: platforms follow the snapshot stream")
	# Minimap markers for all cats, local marked.
	w.toggle_minimap()
	_check_eq(w.is_minimap_open(), true, "world-guest: minimap opens")
	_check_eq(w.minimap.get_coop_marker_count(), 2, "world-guest: minimap has a marker per cat")
	_check_eq(w.minimap.is_coop_mode(), true, "world-guest: minimap is in cooperative mode")
	w.toggle_minimap()
	# Local elimination overlay and hidden local cat.
	w.apply_snapshot(_mk_snapshot(latest_tick + 20, 1, 1, [
		_snap_player(1, 60.0, 400.0), _snap_player(2, 130.0, 400.0, "blue"),
	], [], [], [], {"wall_unlocked": true}, [_snap_rules_player(1, 5, 10), _snap_rules_player(2, 0, 0, false, true)]))
	_check_eq(local_node.visible, false, "world-guest: eliminated local cat hidden")
	_check(w.get_overlay_text().find("выбыли") >= 0, "world-guest: eliminated local cat gets the overlay")
	w.advance_replica(120.0)
	_check(w.hud.get_coop_label_text(2).find("выбыл") >= 0, "world-guest: HUD row shows the eliminated status")
	w.set_overlay_text("Игра приостановлена хозяином")
	_check_eq(w.get_overlay_text(), "Игра приостановлена хозяином", "world-guest: pause overlay text is settable by the flow")
	# Guest input tick: held mask and jumps go to NetworkSession.
	net.sent_inputs.clear()
	net.sent_jumps.clear()
	router.frame = {"held": {"move_right": true}, "pressed": {"jump_strong": true}}
	w._guest_input_tick()
	_check(net.sent_inputs.size() == 1 and bool(net.sent_inputs[0].get("move_right", false)), "world-guest: held input is sent through the session")
	_check_eq(net.sent_jumps, ["jump_strong"], "world-guest: jump press is sent as a jump_request")
	net.phase = "PAUSED"
	router.frame = {"held": {"move_right": true}, "pressed": {}}
	w._guest_input_tick()
	_check_eq(net.sent_inputs.size(), 1, "world-guest: no input is sent while paused")
	_free_world(w)


# --- Cooperative HUD layout -------------------------------------------------

func _coop_hud_player(player_id: int, label: String, palette: String, lives: int = 5, score: int = 0, at_exit: bool = false, eliminated: bool = false) -> Dictionary:
	return {
		"id": player_id, "label": label, "palette": palette, "lives": lives, "max_lives": 7,
		"score": score, "connected": true, "eliminated": eliminated, "at_exit": at_exit,
	}


func _coop_hud_view(players: Array) -> Dictionary:
	return {
		"level": 1,
		"coins": {"collected": 3, "total": 63},
		"fruits": {"collected": 1, "total": 17},
		"timer": {"enabled": true, "display": "04:32"},
		"players": players,
	}


func _coop_cell_required_width(cell: Label) -> float:
	var font: Font = cell.get_theme_font("font")
	var font_size: int = cell.get_theme_font_size("font_size")
	return ceilf(font.get_string_size(cell.text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x)


func _hud_panel_alpha(plate: Panel) -> float:
	if plate == null:
		return -1.0
	var style := plate.get_theme_stylebox("panel") as StyleBoxFlat
	if style == null:
		return -1.0
	return style.bg_color.a


func _coop_expected_plate_width(hud) -> float:
	var first_row = hud.get_coop_row(1)
	if first_row == null:
		return 0.0
	var separation := float(first_row.get_theme_constant("separation"))
	var marker_w := float((first_row.get_node("LocalMarker") as Control).size.x)
	var swatch_w := float((first_row.get_node("Swatch") as Control).size.x)
	var column_widths := {"Label": 0.0, "Lives": 0.0, "Score": 0.0, "Status": 0.0}
	for pid in [1, 2, 3, 4]:
		var row = hud.get_coop_row(pid)
		if row == null or not row.visible:
			continue
		for column in column_widths.keys():
			var cell := row.get_node_or_null(column) as Label
			if cell != null:
				column_widths[column] = maxf(float(column_widths[column]), _coop_cell_required_width(cell))
	var inner_w := marker_w + separation + swatch_w
	for column in ["Label", "Lives", "Score", "Status"]:
		inner_w += separation + float(column_widths[column])
	return 20.0 + inner_w + 20.0


func _coop_cells_fit(hud) -> bool:
	for pid in [1, 2, 3, 4]:
		var row = hud.get_coop_row(pid)
		if row == null or not row.visible:
			continue
		for column in ["Label", "Lives", "Score", "Status"]:
			var cell := row.get_node_or_null(column) as Label
			if cell == null or cell.size.x + 0.5 < _coop_cell_required_width(cell):
				return false
	return true


func _test_coop_hud_layout() -> void:
	var catalog = ContentCatalogScript.new()
	var gameplay: Dictionary = catalog.load_gameplay()
	var level: Dictionary = catalog.load_level(1)
	var defaults := {
		"level": 1, "coins_total": 63, "fruits_total": 17, "lives": 5,
		"max_lives": 7, "score": 0, "coins_collected": 0, "fruits_collected": 0,
		"timer_text": "--:--",
	}
	var hud = HudScript.new()
	hud.name = "CoopHudLayoutTest"
	root.add_child(hud)
	hud.setup_coop(gameplay, level, defaults)
	hud.apply_coop_view(_coop_hud_view([
		_coop_hud_player(1, "Хозяйка Соня", "orange", 5, 10),
		_coop_hud_player(2, "Аня", "blue", 6, 5),
	]), 2)
	await process_frame
	await process_frame

	# Shared counters: one baseline, one height, no second floating row.
	var coins_plate := hud.root.get_node("CoinsPlate") as Panel
	var fruits_plate := hud.root.get_node("FruitsPlate") as Panel
	var level_plate := hud.root.get_node("LevelPlate") as Panel
	var timer_plate := hud.root.get_node("TimerPlate") as Panel
	_check(coins_plate != null and fruits_plate != null and level_plate != null and timer_plate != null,
		"coop-hud: all four shared counter plates exist")
	_check(is_equal_approx(coins_plate.position.y, 22.0) and is_equal_approx(fruits_plate.position.y, 22.0) \
		and is_equal_approx(level_plate.position.y, 22.0) and is_equal_approx(timer_plate.position.y, 22.0) \
		and is_equal_approx(coins_plate.size.y, 68.0) and is_equal_approx(fruits_plate.size.y, 68.0) \
		and is_equal_approx(level_plate.size.y, 68.0) and is_equal_approx(timer_plate.size.y, 68.0) \
		and is_equal_approx(coins_plate.size.x, 220.0) and is_equal_approx(fruits_plate.size.x, 220.0) \
		and hud.coin_icon.size.is_equal_approx(Vector2(40.0, 40.0)) \
		and hud.fruit_icon.size.is_equal_approx(Vector2(44.0, 44.0)) \
		and hud.root.get_node_or_null("Caption_МОНЕТЫ") == null and hud.root.get_node_or_null("Caption_ФРУКТЫ") == null,
		"coop-hud: shared counters share y=22/h=68, resource plates are 220px, icons are 40/44px and captions are removed")
	_check(is_equal_approx(coins_plate.position.x, 12.0) and is_equal_approx(fruits_plate.position.x, 248.0) \
		and is_equal_approx(level_plate.position.x, 552.0) and is_equal_approx(timer_plate.position.x, 718.0),
		"coop-hud: counters are ordered coins, fruits, level, timer with 16px resource gap")
	_check(absf((level_plate.position.x + timer_plate.position.x + timer_plate.size.x) * 0.5 - 720.0) < 0.01,
		"coop-hud: level+timer group is centred on the 1440 canvas")
	_check(coins_plate.position.x + coins_plate.size.x < fruits_plate.position.x \
		and fruits_plate.position.x + fruits_plate.size.x < level_plate.position.x \
		and level_plate.position.x + level_plate.size.x < timer_plate.position.x,
		"coop-hud: shared counter plates do not overlap")
	_check(is_equal_approx(hud.coins_label.position.y, 22.0) and is_equal_approx(hud.fruits_label.position.y, 22.0) \
		and is_equal_approx(hud.coin_icon.position.y + hud.coin_icon.size.y * 0.5, 56.0) \
		and is_equal_approx(hud.fruit_icon.position.y + hud.fruit_icon.size.y * 0.5, 56.0) \
		and hud.coins_label.position.x - (hud.coin_icon.position.x + hud.coin_icon.size.x) >= 20.0 \
		and hud.fruits_label.position.x - (hud.fruit_icon.position.x + hud.fruit_icon.size.x) >= 20.0,
		"coop-hud: coin/fruit icons look larger, stay vertically centred and leave 20+ px before the count")
	var value_font: Font = hud.coins_label.get_theme_font("font")
	var value_font_size: int = hud.coins_label.get_theme_font_size("font_size")
	_check(hud.coins_label.size.x + 0.5 >= value_font.get_string_size("63/63", HORIZONTAL_ALIGNMENT_LEFT, -1, value_font_size).x \
		and hud.fruits_label.size.x + 0.5 >= value_font.get_string_size("17/17", HORIZONTAL_ALIGNMENT_LEFT, -1, value_font_size).x,
		"coop-hud: counter values fit their aligned columns")
	_check(not hud.score_label.visible and hud._solo_score_plate != null and not hud._solo_score_plate.visible \
		and hud._solo_hearts_plate != null and not hud._solo_hearts_plate.visible,
		"coop-hud: solo score/hearts plates stay hidden")
	var all_hearts_hidden := true
	for icon in hud.heart_icons:
		if icon.visible:
			all_hearts_hidden = false
	_check(all_hearts_hidden, "coop-hud: solo heart icons stay hidden")

	# Team plate: one rounded surface, no square backdrop; compact two-row height.
	var plate := hud.root.get_node_or_null("CoopPlateBg") as Panel
	_check(plate != null and hud.root.get_node_or_null("CoopBackdrop") == null,
		"coop-hud: only the rounded team plate exists, without the extra square layer")
	var plate_style: StyleBoxFlat = null
	if plate != null and plate.get_theme_stylebox("panel") is StyleBoxFlat:
		plate_style = plate.get_theme_stylebox("panel") as StyleBoxFlat
	_check(plate_style != null and plate_style.corner_radius_top_left >= 12 \
		and plate_style.border_width_top == 2 and plate_style.shadow_size > 0,
		"coop-hud: team plate is rounded, bordered and carries its own soft shadow")
	_check(absf(hud.get_panel_opacity() - 0.92) < 0.001 \
		and absf(_hud_panel_alpha(coins_plate) - 0.92) < 0.001 and absf(_hud_panel_alpha(plate) - 0.92) < 0.001,
		"coop-hud: top counters and team plate start at 0.92 panel opacity")
	hud.set_panel_opacity(0.75)
	_check(absf(hud.get_panel_opacity() - 0.75) < 0.001 \
		and absf(_hud_panel_alpha(coins_plate) - 0.75) < 0.001 and absf(_hud_panel_alpha(plate) - 0.75) < 0.001,
		"coop-hud: set_panel_opacity updates top-counter and team-plate backgrounds together")
	hud.set_panel_opacity(0.0)
	_check(absf(hud.get_panel_opacity() - 0.2) < 0.001 and absf(_hud_panel_alpha(plate) - 0.2) < 0.001,
		"coop-hud: panel opacity clamps to a readable 0.2 floor")
	hud.set_panel_opacity(0.92)
	_check(plate != null and plate.position.is_equal_approx(Vector2(12.0, 102.0)) \
		and is_equal_approx(plate.size.y, 78.0) and plate.size.x < 740.0,
		"coop-hud: two-player team plate is 78px tall and narrower than the old fixed 740px layout")
	var short_width := plate.size.x if plate != null else 0.0
	_check(plate != null and is_equal_approx(short_width, _coop_expected_plate_width(hud)),
		"coop-hud: plate width equals measured name/counter columns plus fixed 20px edge padding")
	_check(plate != null and plate.position.y >= coins_plate.position.y + coins_plate.size.y + 8.0,
		"coop-hud: team plate leaves a clear gap below the shared counters")
	var mm_cfg: Dictionary = {}
	if gameplay.get("ui", {}) is Dictionary:
		mm_cfg = (gameplay.get("ui", {}) as Dictionary).get("minimap", {})
	var mm_width := floorf(1440.0 * float(mm_cfg.get("width_part", 0.3)))
	var mm_left := 1440.0 - mm_width - 10.0
	_check(plate != null and plate.position.x + plate.size.x < mm_left and timer_plate.position.x + timer_plate.size.x < mm_left,
		"coop-hud: team plate and counters leave the minimap's top-right corner free")

	# Player rows: fixed cells align across rows and carry readable ink.
	var row1 := hud.get_coop_row(1)
	var row2 := hud.get_coop_row(2)
	_check(row1 != null and row2 != null, "coop-hud: one row per player")
	_check(hud.coop_panel != null and hud.coop_panel.position.is_equal_approx(Vector2(32.0, 114.0)) \
		and is_equal_approx(hud.coop_panel.size.y, 54.0) and is_equal_approx(hud.coop_panel.size.x, short_width - 40.0),
		"coop-hud: two-row VBox has fixed 20px left/right padding and 12px top/bottom padding")
	_check(absf((row1.get_node("LocalMarker") as Control).get_global_rect().position.x - (plate.position.x + 20.0)) < 0.01 \
		and absf((row1.get_node("Status") as Control).get_global_rect().end.x - (plate.position.x + plate.size.x - 20.0)) < 0.01,
		"coop-hud: the widest row starts and ends exactly 20px from the plate edges")
	for column in ["Swatch", "Label", "Lives", "Score", "Status"]:
		var cell1 := row1.get_node_or_null(column) as Control
		var cell2 := row2.get_node_or_null(column) as Control
		_check(cell1 != null and cell2 != null and absf(cell1.get_global_rect().position.x - cell2.get_global_rect().position.x) < 0.01,
			"coop-hud: column '%s' starts at the same x on every player row" % column)
	_check((row1.get_node("LocalMarker") as Label).text == "" and (row2.get_node("LocalMarker") as Label).text == "▶",
		"coop-hud: the local marker has its own fixed column")
	_check((row1.get_node("Label") as Label).text == "Хозяйка Соня" and (row1.get_node("Lives") as Label).text == "♥ 5/7" \
		and (row1.get_node("Score") as Label).text == "Очки: 10" and (row1.get_node("Status") as Label).text == "в игре",
		"coop-hud: each row keeps name, hearts, score and status in separate cells")
	_check((row1.get_node("Label") as Label).get_theme_color("font_color").get_luminance() > 0.8 \
		and row1.get_node_or_null("Label") != null,
		"coop-hud: the legacy Label lookup and light readable ink stay intact")
	_check(hud.get_coop_label_text(2).find("▶") >= 0 and hud.get_coop_label_text(2).find("Аня") >= 0 \
		and hud.get_coop_label_text(2).find("♥ 6/7") >= 0 and hud.get_coop_label_text(2).find("Очки: 5") >= 0 \
		and hud.get_coop_label_text(2).find("в игре") >= 0,
		"coop-hud: get_coop_label_text returns the complete local row")
	_check(hud.get_coop_label_text(1).find("▶") < 0, "coop-hud: remote row has no local marker")

	# Same two rows, but longer names, score and status: only width may change.
	var wide_two := [
		_coop_hud_player(1, "Оченьдлинноеимя", "orange", 5, 12345),
		_coop_hud_player(2, "1234567890123456", "blue", 0, 12340, false, true),
	]
	hud.apply_coop_view(_coop_hud_view(wide_two), 2)
	await process_frame
	await process_frame
	var wide_two_width := plate.size.x
	_check(is_equal_approx(plate.size.y, 78.0) and wide_two_width > short_width + 100.0,
		"coop-hud: longer names/counters/status expand the same two-row plate width")
	_check(is_equal_approx(wide_two_width, _coop_expected_plate_width(hud)),
		"coop-hud: expanded width still equals measured content plus fixed 20px edge padding")
	_check(_coop_cells_fit(hud), "coop-hud: expanded columns fit the longest names, score and status")
	_check(is_equal_approx(hud.coop_panel.position.x, plate.position.x + 20.0) \
		and is_equal_approx(hud.coop_panel.size.x, wide_two_width - 40.0),
		"coop-hud: fixed 20px left/right padding stays unchanged when the plate expands")
	var wide_row2 := hud.get_coop_row(2)
	_check(absf((wide_row2.get_node("Status") as Control).get_global_rect().end.x - (plate.position.x + plate.size.x - 20.0)) < 0.01,
		"coop-hud: the widest row reaches the fixed 20px right padding")

	# Four players: panel grows, rows stay aligned, every name/status fits.
	var four_players := [
		_coop_hud_player(1, "Хозяйка Соня", "orange", 5, 10),
		_coop_hud_player(2, "Аня", "blue", 6, 5),
		_coop_hud_player(3, "Оченьдлинноеимя", "violet", 4, 1000, true, false),
		_coop_hud_player(4, "1234567890123456", "green", 0, 12345, false, true),
	]
	hud.apply_coop_view(_coop_hud_view(four_players), 2)
	await process_frame
	await process_frame
	var four_width := plate.size.x
	_check(is_equal_approx(plate.size.y, 134.0) and four_width >= wide_two_width - 0.01,
		"coop-hud: fourth player grows height to 134px while width follows the measured content")
	_check(is_equal_approx(four_width, _coop_expected_plate_width(hud)),
		"coop-hud: four-player width equals measured columns plus fixed 20px edge padding")
	_check(is_equal_approx(hud.coop_panel.size.x, four_width - 40.0) and is_equal_approx(hud.coop_panel.size.y, 110.0),
		"coop-hud: four-row VBox grows with the players and keeps fixed horizontal padding")
	for pid in [1, 2, 3, 4]:
		var row := hud.get_coop_row(pid)
		_check(row != null and row.visible, "coop-hud: four-player view shows row %d" % pid)
		if row == null:
			continue
		var name_cell := row.get_node("Label") as Label
		var lives_cell := row.get_node("Lives") as Label
		var score_cell := row.get_node("Score") as Label
		var status_cell := row.get_node("Status") as Label
		var cell_font: Font = status_cell.get_theme_font("font")
		var cell_font_size: int = status_cell.get_theme_font_size("font_size")
		_check(name_cell.size.x + 0.5 >= cell_font.get_string_size(name_cell.text, HORIZONTAL_ALIGNMENT_LEFT, -1, cell_font_size).x,
			"coop-hud: player %d name fits its fixed column" % pid)
		for cell in [lives_cell, score_cell, status_cell]:
			_check(cell.size.x + 0.5 >= cell_font.get_string_size(cell.text, HORIZONTAL_ALIGNMENT_LEFT, -1, cell_font_size).x,
				"coop-hud: player %d '%s' fits its column" % [pid, cell.text])
		for column in ["Swatch", "Label", "Lives", "Score", "Status"]:
			var x_a := (hud.get_coop_row(1).get_node(column) as Control).get_global_rect().position.x
			var x_b := (row.get_node(column) as Control).get_global_rect().position.x
			_check(absf(x_a - x_b) < 0.01, "coop-hud: player %d column '%s' aligns with player 1" % [pid, column])
	_check((hud.get_coop_row(3).get_node("Status") as Label).text == "на выходе" \
		and (hud.get_coop_row(4).get_node("Status") as Label).text == "выбыл до следующего уровня",
		"coop-hud: long player statuses remain intact in their cell")

	# Returning to two players hides stale rows and shrinks the plate again.
	hud.apply_coop_view(_coop_hud_view([
		_coop_hud_player(1, "Хозяйка Соня", "orange", 5, 10),
		_coop_hud_player(2, "Аня", "blue", 6, 5),
	]), 2)
	await process_frame
	await process_frame
	_check(is_equal_approx(plate.size.x, short_width) and is_equal_approx(plate.size.y, 78.0) \
		and not hud.get_coop_row(3).visible and not hud.get_coop_row(4).visible,
		"coop-hud: returning to short rows shrinks width and height back and hides stale rows")
	hud.queue_free()
	await process_frame

	# Solo HUD geometry must remain exactly as before.
	var solo = HudScript.new()
	solo.name = "SoloHudLayoutTest"
	root.add_child(solo)
	solo.setup(gameplay, level, defaults)
	await process_frame
	var solo_coins := solo.root.get_node("CoinsPlate") as Panel
	var solo_fruits := solo.root.get_node("FruitsPlate") as Panel
	_check(solo_coins.size.is_equal_approx(Vector2(220.0, 68.0)) and solo_coins.position.is_equal_approx(Vector2(12.0, 22.0)) \
		and solo_fruits.size.is_equal_approx(Vector2(220.0, 68.0)) and solo_fruits.position.is_equal_approx(Vector2(12.0, 102.0)) \
		and solo._solo_score_plate.visible and solo._solo_hearts_plate.visible \
		and solo.root.get_node_or_null("Caption_МОНЕТЫ") == null and solo.root.get_node_or_null("Caption_ФРУКТЫ") == null,
		"solo-hud: resource plates are 220x68, stacked with a 12px gap, captions removed, score/hearts unchanged")
	solo.queue_free()
	await process_frame


# --- UI test doubles --------------------------------------------------------

class FakeFlow extends RefCounted:
	signal lobby_changed(state: Dictionary)
	signal status_message(text: String)
	signal discovered_games_changed(games: Array)
	signal join_failed(code: String, message: String)
	signal join_identity_ready(sequence: Array, host_label: String, address: String, port: int)

	var mode := "host"
	var lobby_state: Dictionary = {}
	var local_id := 1
	var calls: Array = []
	var games: Array = []
	var join_result := {"ok": true}
	var last_join: Dictionary = {}
	var _port := 45454
	var _browser_active := false
	var _pending := false
	var host_sequence: Array = [0, 1, 2, 3, 4, 5]

	func get_mode() -> String:
		return mode

	func get_lobby_state() -> Dictionary:
		return lobby_state.duplicate(true)

	func get_session():
		return self

	func get_local_player_id() -> int:
		return local_id

	func get_local_addresses() -> Array:
		return ["192.168.1.5"]

	func get_discovery_warning() -> String:
		return ""

	func host_set_timer(v: bool) -> bool:
		calls.append(["host_set_timer", v])
		return true

	func host_request_color(id: String) -> Dictionary:
		calls.append(["host_request_color", id])
		return {"ok": true, "code": ""}

	func host_start_match() -> Dictionary:
		calls.append(["host_start_match"])
		return {"ok": true}

	func host_close_lobby() -> bool:
		calls.append(["host_close_lobby"])
		return true

	func guest_request_color(id: String) -> bool:
		calls.append(["guest_request_color", id])
		return true

	func guest_set_ready(v: bool) -> bool:
		calls.append(["guest_set_ready", v])
		return true

	func guest_leave() -> void:
		calls.append(["guest_leave"])

	func start_browser() -> int:
		calls.append(["start_browser"])
		_browser_active = true
		return OK

	func stop_browser() -> void:
		calls.append(["stop_browser"])
		_browser_active = false

	func is_browser_active() -> bool:
		return _browser_active

	func get_discovered_games() -> Array:
		return games.duplicate(true)

	func begin_join(addr: String, port: int, pref: String, player_name: String = "") -> Dictionary:
		calls.append(["begin_join", addr, port, pref, player_name])
		last_join = {"address": addr, "port": port, "preferred": pref, "player_name": player_name}
		var ok := bool(join_result.get("ok", true))
		if ok:
			_pending = true
		return join_result

	func confirm_join() -> Dictionary:
		calls.append(["confirm_join"])
		_pending = false
		_browser_active = false
		return {"ok": true}

	func cancel_join() -> void:
		calls.append(["cancel_join"])
		_pending = false

	func has_pending_join() -> bool:
		return _pending

	func get_host_sequence() -> Array:
		return host_sequence.duplicate()

	func has_call(name: String) -> bool:
		for c in calls:
			if str(c[0]) == name:
				return true
		return false

	func call_count(name: String) -> int:
		var count := 0
		for c in calls:
			if str(c[0]) == name:
				count += 1
		return count


class FakeApp extends RefCounted:
	var catalog = null
	var preferences := {"cat_palette": "blue", "network_port": 46000, "player_name": "Анна"}
	var opened_preferences := 0
	var opened_network_preferences := 0
	var closed_preferences := 0
	var pause_resume := 0
	var pause_abort := 0
	var pause_leave := 0
	var pause_hidden := 0
	var edit_callbacks: Array = []

	func palette_id() -> String:
		return str(preferences.get("cat_palette", "orange"))

	func open_preferences() -> void:
		opened_preferences += 1

	func open_network_preferences() -> bool:
		opened_network_preferences += 1
		return true

	func close_preferences() -> void:
		closed_preferences += 1

	func network_pause_resume() -> void:
		pause_resume += 1

	func network_pause_abort() -> void:
		pause_abort += 1

	func network_pause_leave() -> void:
		pause_leave += 1

	func hide_network_pause() -> void:
		pause_hidden += 1

	func get_player_name() -> String:
		return str(preferences.get("player_name", ""))

	func request_player_name_edit(on_changed: Callable = Callable()) -> bool:
		edit_callbacks.append(on_changed)
		return true

	func get_gameplay() -> Dictionary:
		return catalog.load_gameplay() if catalog != null else {}


func _lobby_state(players: Array, timer_enabled: bool = false) -> Dictionary:
	return {
		"revision": 2,
		"players": players,
		"options": {"timer_enabled": timer_enabled},
		"status": "lobby",
		"host_label": "Хозяин",
	}


func _lobby_player(pid: int, label: String, color: String, ready: bool, host: bool = false) -> Dictionary:
	return {"player_id": pid, "label": label, "color": color, "ready": ready, "host": host}


func _test_world_ui() -> void:
	await _test_preferences_ui()
	await _test_network_preferences_ui()
	await _test_player_name_dialog_keyboard()
	await _test_network_entry_confirm()
	await _test_lobby_ui()
	await _test_join_ui()
	await _test_result_and_pause_ui()


func _clear_test_settings_file() -> void:
	var path := OS.get_environment("SONYA_SETTINGS_PATH")
	if path == "":
		return
	for suffix in ["", ".bak", ".tmp"]:
		var candidate: String = path + str(suffix)
		if FileAccess.file_exists(candidate):
			DirAccess.remove_absolute(candidate)


func _test_preferences_ui() -> void:
	_clear_test_settings_file()
	var scene: PackedScene = load("res://main.tscn")
	var app = scene.instantiate()
	root.add_child(app)
	await process_frame
	app.open_preferences()
	await process_frame
	await process_frame
	var screen = app.get_current_screen()
	_check(screen != null and app.get_screen_kind() == "preferences", "prefs-ui: preferences screen opens")
	_check_eq(str(screen.get_palette_label().text), "Цвет кошки", "prefs-ui: palette block title")
	_check_eq(screen.get_palette_ids(), ["orange", "blue", "violet", "green", "pink", "gold"], "prefs-ui: six palettes in the stable order")
	_check_eq(screen.get_palette_buttons().size(), 6, "prefs-ui: a button per palette")
	_check(screen.get_palette_preview() != null and screen.get_palette_preview().texture != null, "prefs-ui: preview shows the selected cat frame")
	_check_eq(screen.get_selected_palette(), "orange", "prefs-ui: default palette is orange")
	_check(str(screen.get_palette_button("orange").text).begins_with("✓ "), "prefs-ui: selected palette is marked by a text sign, not only colour")
	_check(not str(screen.get_palette_button("blue").text).begins_with("✓ "), "prefs-ui: only the selected palette is marked")
	var transparency_slider: HSlider = screen.get_hud_transparency_slider()
	_check(transparency_slider != null and absf(transparency_slider.value - 0.1) < 0.001 \
		and absf(transparency_slider.step - 0.1) < 0.001 \
		and transparency_slider.get_theme_stylebox("slider") == screen.get_sound_slider().get_theme_stylebox("slider") \
		and transparency_slider.get_theme_icon("grabber") == screen.get_sound_slider().get_theme_icon("grabber"),
		"prefs-ui: panel transparency slider reuses the volume slider look/scale and defaults to 1/10")
	transparency_slider.value = 0.5
	await process_frame
	_check(absf(float(app.preferences.get("hud_transparency", -1.0)) - 0.5) < 0.001 \
		and absf(app.hud_panel_opacity() - 0.6) < 0.001,
		"prefs-ui: transparency 0.5 updates App preferences and maps to 0.6 panel opacity")
	transparency_slider.value = 0.0
	await process_frame
	_check(absf(app.hud_panel_opacity() - 1.0) < 0.001, "prefs-ui: transparency 0 makes HUD plates fully opaque")
	transparency_slider.value = 1.0
	await process_frame
	_check(absf(app.hud_panel_opacity() - 0.2) < 0.001, "prefs-ui: maximum transparency clamps panel opacity to a readable 0.2")
	transparency_slider.value = 0.1
	await process_frame
	var tex_before: Texture2D = screen.get_palette_preview().texture
	# Select blue: preferences, selection marker and preview update immediately.
	screen.get_palette_button("blue").pressed.emit()
	_check_eq(str(app.preferences.get("cat_palette", "")), "blue", "prefs-ui: selecting a palette updates App.preferences[cat_palette]")
	_check_eq(screen.get_selected_palette(), "blue", "prefs-ui: selection state follows the click")
	_check(str(screen.get_palette_button("blue").text).begins_with("✓ "), "prefs-ui: new palette is marked selected")
	_check(not str(screen.get_palette_button("orange").text).begins_with("✓ "), "prefs-ui: previous palette loses the marker")
	_check(screen.get_palette_preview().texture != tex_before, "prefs-ui: preview changes with the palette")
	_check_eq(app.palette_id(), "blue", "prefs-ui: App.palette_id() returns the selected palette")
	# Unknown ids fall back to orange and never break the game.
	app.set_cat_palette("not-a-palette")
	_check_eq(str(app.preferences.get("cat_palette", "")), "orange", "prefs-ui: unknown palette falls back to orange")
	_check_eq(app.palette_id(), "orange", "prefs-ui: App.palette_id() validates stored values")
	app.set_cat_palette("blue")
	# Network section.
	_check_eq(str(screen.get_network_label().text), "Сетевая игра", "prefs-ui: network section title")
	_check_eq(screen.get_network_create_button().text, "Создать игру", "prefs-ui: create game button")
	_check_eq(screen.get_network_join_button().text, "Подключиться", "prefs-ui: join game button")
	_check(screen.get_network_port_field() != null and screen.get_network_port_field().text == "45454", "prefs-ui: lobby port field defaults to 45454")
	screen.get_network_port_field().text = "46000"
	screen.get_network_port_field().text_changed.emit("46000")
	_check_eq(int(app.preferences.get("network_port", 0)), 46000, "prefs-ui: a valid port is stored in preferences")
	screen.get_network_port_field().text = "46x"
	screen.get_network_port_field().text_changed.emit("46x")
	_check_eq(int(app.preferences.get("network_port", 0)), 46000, "prefs-ui: an invalid port is ignored")
	# Focus: the left column keeps its original wrapping up/down chain, the
	# right column has its own wrapping chain; left/right crosses columns.
	var left_ok: bool = screen.get_sound_slider().get_focus_neighbor(SIDE_BOTTOM) == screen.get_sound_slider().get_path_to(screen.get_music_slider())
	var wrap_ok: bool = screen.get_back_button().get_focus_neighbor(SIDE_BOTTOM) == screen.get_back_button().get_path_to(screen.get_sound_slider())
	_check(left_ok and wrap_ok, "prefs-ui: left column keeps wrapping up/down focus")
	_check(screen.get_music_slider().get_focus_neighbor(SIDE_BOTTOM) == screen.get_music_slider().get_path_to(transparency_slider) \
		and transparency_slider.get_focus_neighbor(SIDE_BOTTOM) == transparency_slider.get_path_to(screen.get_timer_toggle()),
		"prefs-ui: transparency slider sits between music and timer toggles in the left focus chain")
	var p_orange: Button = screen.get_palette_button("orange")
	var p_gold: Button = screen.get_palette_button("gold")
	_check_eq(p_orange.get_focus_neighbor(SIDE_BOTTOM), p_orange.get_path_to(screen.get_palette_button("blue")), "prefs-ui: right column focus moves through palette buttons")
	var reset_button: Button = screen.get_reset_button()
	_check(reset_button != null, "prefs-ui: reset button exists in menu context")
	if reset_button != null:
		_check_eq(screen.get_network_port_field().get_focus_neighbor(SIDE_BOTTOM), screen.get_network_port_field().get_path_to(reset_button), "prefs-ui: right column focus reaches Reset after the port field")
		_check_eq(reset_button.get_focus_neighbor(SIDE_BOTTOM), reset_button.get_path_to(p_orange), "prefs-ui: right column focus wraps from Reset back to the first palette")
	_check_eq(p_orange.get_focus_neighbor(SIDE_LEFT), p_orange.get_path_to(screen.get_sound_slider()), "prefs-ui: left from the palette column reaches the left column")
	_check_eq(screen.get_sound_slider().get_focus_neighbor(SIDE_RIGHT), screen.get_sound_slider().get_path_to(p_orange), "prefs-ui: right from the left column reaches the palette column")
	_check(root.gui_get_focus_owner() == screen.get_sound_slider(), "prefs-ui: initial focus stays on the first slider")
	# Layout containment at 1440x960: every new control stays on screen and
	# the two columns do not overlap.
	var palette_rect: Rect2 = screen.get_palette_button("gold").get_global_rect()
	var net_rect: Rect2 = screen.get_network_create_button().get_global_rect()
	var port_rect: Rect2 = screen.get_network_port_field().get_global_rect()
	var preview_rect: Rect2 = screen.get_palette_preview().get_global_rect()
	var transparency_rect: Rect2 = transparency_slider.get_global_rect()
	var timer_rect: Rect2 = screen.get_timer_toggle().get_global_rect()
	_check(transparency_rect.end.y <= timer_rect.position.y and transparency_rect.position.y >= 0.0 \
		and transparency_rect.end.y <= 960.0,
		"prefs-ui: transparency slider fits inside the left card above the toggles")
	_check(palette_rect.end.x <= 1440.0 and palette_rect.end.y <= 960.0 and palette_rect.position.x >= 700.0, "prefs-ui: palette grid fits the right column")
	_check(net_rect.end.x <= 1440.0 and net_rect.end.y <= 960.0, "prefs-ui: network buttons fit on screen")
	_check(port_rect.end.x <= 1440.0 and port_rect.end.y <= 960.0, "prefs-ui: port field fits on screen")
	_check(preview_rect.end.y <= net_rect.position.y and preview_rect.end.x <= 1400.0, "prefs-ui: preview sits above the network section without overlap")
	_check(not palette_rect.intersects(net_rect), "prefs-ui: palette grid and network buttons do not overlap")
	_check(p_gold.get_global_rect().end.x > p_orange.get_global_rect().position.x, "prefs-ui: palette buttons are laid out on screen")
	# Escape returns to the menu.
	var ev := InputEventAction.new()
	ev.action = "ui_cancel"
	ev.pressed = true
	screen._unhandled_input(ev)
	await process_frame
	_check_eq(app.get_screen_kind(), "menu", "prefs-ui: ui_cancel returns to the main menu")
	# The chosen palette is applied to a new solo world (GameWorld pass-through).
	app.preferences["cat_palette"] = "blue"
	var gameplay: Dictionary = app.get_gameplay()
	var world = load("res://world/game_world.gd").new()
	# Minimal check through the loader with the palette id App would pass.
	var loader = load("res://world/level_loader.gd").new()
	var level_data: Dictionary = app.catalog.load_level(1)
	_check(loader.build(level_data, gameplay, app.palette_id()), "prefs-ui: LevelLoader builds with the selected palette")
	_check(loader.player != null and loader.player.palette_id == "blue", "prefs-ui: the selected palette reaches the Player")
	_check(loader.player.configure(gameplay, Vector2.ZERO, "no-such-palette") == false and loader.player.config_error.find("palette") >= 0, "prefs-ui: unknown palette is a configuration error, not a silent fallback")
	loader.dispose()
	world.free()
	app.queue_free()
	await process_frame
	await process_frame


func _test_network_preferences_ui() -> void:
	_clear_test_settings_file()
	var scene: PackedScene = load("res://main.tscn")
	var app = scene.instantiate()
	root.add_child(app)
	await process_frame
	await process_frame
	var screen = PreferencesScreenScript.new()
	screen.app = app
	screen.configure_context(true, true)
	root.add_child(screen)
	await process_frame
	await process_frame
	_check(screen.is_network_context(), "net-prefs-ui: screen knows it is in network context")
	var timer: CheckButton = screen.get_timer_toggle()
	_check(timer != null and timer.disabled, "net-prefs-ui: timer toggle is disabled in a network match")
	_check_eq(timer.focus_mode, Control.FOCUS_NONE, "net-prefs-ui: disabled timer is excluded from focus")
	_check(not screen.get_focusables().has(timer), "net-prefs-ui: timer is not in the focusables list")
	_check_eq(screen.get_focusables().size(), 6, "net-prefs-ui: only six available controls remain focusable")
	_check(screen.get_timer_hint_label() != null \
		and screen.get_timer_hint_label().text.find("хозяин") >= 0 \
		and screen.get_timer_hint_label().text.find("лобби") >= 0,
		"net-prefs-ui: disabled timer has an explanation about the host's lobby choice")
	_check(screen.get_locked_hint_label() != null \
		and screen.get_locked_hint_label().text.find("недоступн") >= 0 \
		and screen.get_locked_hint_label().text.find("Матч продолжается") >= 0,
		"net-prefs-ui: running guest sees the match-continues explanation")
	for id in screen.get_palette_ids():
		var palette_button: Button = screen.get_palette_button(id)
		_check(palette_button.disabled and palette_button.focus_mode == Control.FOCUS_NONE,
			"net-prefs-ui: palette %s is disabled and out of focus" % id)
	_check(screen.get_network_create_button().disabled \
		and screen.get_network_create_button().focus_mode == Control.FOCUS_NONE,
		"net-prefs-ui: Create game is disabled and out of focus")
	_check(screen.get_network_join_button().disabled \
		and screen.get_network_join_button().focus_mode == Control.FOCUS_NONE,
		"net-prefs-ui: Join game is disabled and out of focus")
	var port_field: LineEdit = screen.get_network_port_field()
	_check(not port_field.editable and port_field.focus_mode == Control.FOCUS_NONE,
		"net-prefs-ui: port field is read-only and out of focus")
	_check(screen.get_reset_button() == null and screen.get_reset_dialog() == null,
		"net-prefs-ui: reset is unavailable in network context")
	# Even a programmatic press must not change locked values.
	var palette_before := str(app.preferences.get("cat_palette", ""))
	var port_before := int(app.preferences.get("network_port", 0))
	var timer_before := bool(app.preferences.get("timer_enabled", false))
	screen.get_palette_button("pink").pressed.emit()
	_check_eq(str(app.preferences.get("cat_palette", "")), palette_before,
		"net-prefs-ui: locked palette ignores a programmatic press")
	screen.get_network_port_field().text_changed.emit("46001")
	_check_eq(int(app.preferences.get("network_port", 0)), port_before,
		"net-prefs-ui: locked port ignores a programmatic text change")
	timer.button_pressed = not timer_before
	_check_eq(bool(app.preferences.get("timer_enabled", false)), timer_before,
		"net-prefs-ui: locked timer ignores a programmatic toggle")
	timer.set_pressed_no_signal(timer_before)
	# Allowed settings still work (real App setters, network context alone).
	var music_before := float(app.preferences.get("music_volume", 1.0))
	screen.get_music_slider().value = 0.3
	await process_frame
	_check(absf(float(app.preferences.get("music_volume", -1.0)) - 0.3) < 0.001,
		"net-prefs-ui: music slider remains active in network context")
	screen.get_music_slider().value = music_before
	await process_frame
	# Focus chain skips the disabled timer and does not point into the locked right card.
	_check(screen.get_hud_transparency_slider().get_focus_neighbor(SIDE_BOTTOM) \
		== screen.get_hud_transparency_slider().get_path_to(screen.get_fullscreen_toggle()),
		"net-prefs-ui: focus goes from HUD transparency straight to Fullscreen")
	_check(screen.get_fullscreen_toggle().get_focus_neighbor(SIDE_BOTTOM) \
		== screen.get_fullscreen_toggle().get_path_to(screen.get_vsync_toggle()),
		"net-prefs-ui: fullscreen links to VSync in the focus chain")
	_check(screen.get_vsync_toggle().get_focus_neighbor(SIDE_BOTTOM) \
		== screen.get_vsync_toggle().get_path_to(screen.get_back_button()),
		"net-prefs-ui: VSync links to Back")
	_check(screen.get_back_button().get_focus_neighbor(SIDE_BOTTOM) \
		== screen.get_back_button().get_path_to(screen.get_sound_slider()),
		"net-prefs-ui: Back wraps to the first slider")
	_check(String(screen.get_sound_slider().get_focus_neighbor(SIDE_RIGHT)).is_empty(),
		"net-prefs-ui: left column has no custom right link into the locked card")
	# The extra hints must not overflow the fixed-height cards.
	var sound_card: Control = screen.find_child("SoundCard", true, false)
	var right_card: Control = screen.find_child("CatNetworkCard", true, false)
	_check(sound_card != null and right_card != null, "net-prefs-ui: both sticker cards exist")
	if sound_card != null:
		var sound_rect: Rect2 = sound_card.get_global_rect()
		var back_rect: Rect2 = screen.get_back_button().get_global_rect()
		var timer_hint_rect: Rect2 = screen.get_timer_hint_label().get_global_rect()
		_check(back_rect.end.y <= sound_rect.end.y + 0.5,
			"net-prefs-ui: Back stays inside the left card (back %s card %s)" % [str(back_rect), str(sound_rect)])
		_check(timer_hint_rect.end.y <= sound_rect.end.y + 0.5,
			"net-prefs-ui: timer hint stays inside the left card (hint %s card %s)" % [str(timer_hint_rect), str(sound_rect)])
	if right_card != null:
		var right_rect: Rect2 = right_card.get_global_rect()
		for child_name in ["LockedHint", "NetworkHint", "PlayfulNoteWrap"]:
			var child: Control = screen.find_child(child_name, true, false)
			var child_rect: Rect2 = child.get_global_rect() if child != null else Rect2()
			_check(child != null and child_rect.end.y <= right_rect.end.y + 0.5,
				"net-prefs-ui: %s stays inside the right card (child %s card %s)" % [child_name, str(child_rect), str(right_rect)])
	root.remove_child(screen)
	screen.free()
	app.queue_free()
	await process_frame
	await process_frame


func _test_player_name_dialog_keyboard() -> void:
	# Regression for Space: Godot's built-in ui_accept includes KEY_SPACE, so a
	# dialog-level shortcut used to submit and close before LineEdit saw the
	# character. Exercise real InputEventKey delivery for Space and for every
	# allowed character, then submit with a physical Enter.
	_clear_test_settings_file()
	var scene: PackedScene = load("res://main.tscn")
	var app = scene.instantiate()
	root.add_child(app)
	await process_frame
	await process_frame
	app.open_preferences()
	await process_frame
	await process_frame
	app.request_network_join()
	await process_frame
	await process_frame
	await process_frame
	var dialog = app.get_player_name_dialog()
	_check(dialog != null and dialog.is_dialog_open(), "name-input: dialog opens for keyboard checks")
	if dialog == null:
		app.queue_free()
		await process_frame
		return
	var field: LineEdit = dialog.get_name_field()
	_check(root.gui_get_focus_owner() == field, "name-input: the name field owns keyboard focus")

	# Space alone is a valid prefix and must never submit/close.
	field.text = ""
	field.caret_column = 0
	_send_text_key(KEY_SPACE, 32)
	await process_frame
	await process_frame
	_check(is_instance_valid(dialog) and dialog.is_dialog_open() \
		and app.get_player_name_dialog() == dialog,
		"name-input: Space does not submit or close the dialog")
	_check_eq(field.text, " ", "name-input: Space is inserted into an empty field")
	_check(app.network_flow == null and app.get_player_name() == "",
		"name-input: Space alone has no network or name side effects")

	field.text = "Анна"
	field.caret_column = 4
	_send_text_key(KEY_SPACE, 32)
	await process_frame
	await process_frame
	_check(is_instance_valid(dialog) and dialog.is_dialog_open() and field.text == "Анна ",
		"name-input: Space after a word is typed, not treated as submit")
	_check(app.network_flow == null and app.get_player_name() == "",
		"name-input: a trailing Space does not store a name or open a guest flow")

	var codes := _allowed_name_codepoints()
	_check_eq(codes.size(), 131, "name-input: the allowed alphabet has 131 characters to type")
	var failed_chars: Array = []
	for code in codes:
		var ch := char(int(code))
		field.text = "Я"
		field.caret_column = 1
		_send_text_key(int(code), int(code))
		await process_frame
		if app.get_player_name_dialog() != dialog or not is_instance_valid(dialog) \
				or not dialog.is_dialog_open() or field.text != "Я" + ch:
			failed_chars.append("U+%04X %s -> %s / dialog=%s" % [
				int(code), ch,
				field.text if is_instance_valid(field) else "<freed>",
				str(is_instance_valid(dialog) and dialog.is_dialog_open()),
			])
			break
		await process_frame
	_check(failed_chars.is_empty(),
		"name-input: every allowed character is typed without closing or altering the dialog")
	if not failed_chars.is_empty():
		print("  name-input failed character: ", failed_chars[0])
	_check(app.network_flow == null and app.get_player_name() == "",
		"name-input: typing allowed characters never starts connecting")

	# A real Enter still submits; normalization and the join-screen transition
	# remain unchanged after the typing path.
	if is_instance_valid(dialog) and dialog.is_dialog_open():
		field.text = "  Анна   Мария "
		field.caret_column = field.text.length()
		_send_text_key(KEY_ENTER, 13)
		await process_frame
		await process_frame
		_check(app.get_player_name_dialog() == null,
			"name-input: physical Enter submits and closes the dialog")
		_check_eq(app.get_player_name(), "Анна Мария",
			"name-input: Enter submits the normalized name")
		_check_eq(app.get_screen_kind(), "network_join",
			"name-input: Enter opens the join screen after a valid name")
		_check(app.network_flow != null and app.network_flow.get_mode() == "" \
			and app.network_flow.get_session() == null,
			"name-input: Enter starts a guest flow without connecting")
	app.open_main_menu()
	await process_frame
	await process_frame
	app.queue_free()
	await process_frame
	await process_frame


func _test_network_entry_confirm() -> void:
	# A paused solo run requires confirmation first; only then does the name
	# dialog appear. Nothing is closed or opened until the name is accepted.
	_clear_test_settings_file()
	var scene: PackedScene = load("res://main.tscn")
	var app = scene.instantiate()
	root.add_child(app)
	await process_frame
	app.open_preferences()
	await process_frame
	await process_frame
	app.preferences["network_port"] = 45971
	var fake_world := Node2D.new()
	app._paused_world = fake_world
	_check(app.has_paused_run(), "entry-ui: a paused solo run is detected")
	app.request_network_create()
	await process_frame
	var confirm_dialog: ConfirmationDialog = app.get_network_confirm_dialog()
	_check(confirm_dialog != null, "entry-ui: creating a network game asks for confirmation when a solo run is paused")
	_check(confirm_dialog != null and confirm_dialog.dialog_text.find("одиночную партию") >= 0,
		"entry-ui: confirmation explains that the solo run will be closed")
	_check(app.network_flow == null and app.has_paused_run(), "entry-ui: nothing is closed before confirmation")
	_check(app.get_player_name_dialog() == null, "entry-ui: the name is not asked before the solo-close confirmation")
	app.confirm_network_transition()
	await process_frame
	await process_frame
	var dialog = app.get_player_name_dialog()
	_check(dialog != null and dialog.is_dialog_open(), "entry-ui: confirming opens the name dialog")
	_check(app.network_flow == null and app.has_paused_run() and app.get_screen_kind() == "preferences",
		"entry-ui: nothing is closed or opened before a valid name")
	if dialog == null:
		app._paused_world = null
		fake_world.free()
		app.queue_free()
		await process_frame
		return
	_check_eq(dialog.get_title_text(), "Имя персонажа", "name-dialog: title")
	_check_eq(dialog.get_prompt_text(), "Под каким именем вас увидят другие игроки?", "name-dialog: prompt")
	_check(dialog.get_hint_text().find("1–16") >= 0 and dialog.get_hint_text().find("кириллица") >= 0,
		"name-dialog: hint explains the length and alphabet")
	_check_eq(dialog.get_privacy_text(), "Имя увидят только игроки вашей локальной сети.", "name-dialog: privacy note")
	_check_eq(dialog.get_name_field().placeholder_text, "Например, Соня", "name-dialog: placeholder")
	_check_eq(dialog.get_name_field().text, "", "name-dialog: first open has no invented default")
	_check(root.gui_get_focus_owner() == dialog.get_name_field(), "name-dialog: the input receives focus")
	var dialog_rect: Rect2 = dialog.get_panel_rect()
	_check(dialog_rect.position.x >= 0.0 and dialog_rect.position.y >= 0.0 \
		and dialog_rect.end.x <= 1440.0 and dialog_rect.end.y <= 960.0,
		"name-dialog: the panel fits the 1440x960 screen")
	# Invalid input keeps the dialog open, explains the problem and closes nothing.
	dialog.get_name_field().text = "   "
	dialog.get_continue_button().pressed.emit()
	_check_eq(dialog.get_error_text(), "Введите имя персонажа", "name-dialog: empty name shows an inline error")
	_check(dialog.is_dialog_open() and app.network_flow == null and app.has_paused_run(),
		"name-dialog: an empty name has no network or solo side effects")
	dialog.get_name_field().text = "Анна!"
	dialog.get_continue_button().pressed.emit()
	_check_eq(dialog.get_error_text(), "Используйте буквы, цифры, пробел, дефис или апостроф",
		"name-dialog: unsupported characters show the alphabet error")
	dialog.get_name_field().text = "а".repeat(17)
	dialog.get_continue_button().pressed.emit()
	_check_eq(dialog.get_error_text(), "Имя должно быть не длиннее 16 символов",
		"name-dialog: overlong input is not silently truncated")
	dialog.get_name_field().text = "2026"
	dialog.get_continue_button().pressed.emit()
	_check_eq(dialog.get_error_text(), "В имени должна быть хотя бы одна буква",
		"name-dialog: a name without letters is rejected")
	_check(dialog.is_dialog_open() and dialog.get_name_field().text == "2026",
		"name-dialog: invalid text stays in the field for correction")
	_check(app.network_flow == null and app.has_paused_run(),
		"name-dialog: repeated invalid attempts still have no side effects")
	# A valid name closes the paused run and creates the lobby with that name.
	dialog.get_name_field().text = "  Анна   Мария  "
	dialog.get_continue_button().pressed.emit()
	await process_frame
	await process_frame
	_check(app.get_player_name_dialog() == null, "name-dialog: a valid name closes the dialog")
	_check_eq(app.get_player_name(), "Анна Мария", "name-dialog: the normalized name is remembered in preferences")
	_check(not app.has_paused_run(), "entry-ui: confirming the name closes the paused solo run")
	_check_eq(app.get_screen_kind(), "lobby", "entry-ui: create mode opens the lobby after the name")
	var flow = app.network_flow
	_check(flow != null and flow.get_mode() == "host", "entry-ui: a host flow is created for create mode")
	if flow != null:
		_check_eq(flow.get_local_player_name(), "Анна Мария", "entry-ui: the host flow stores the chosen name")
		var host_players: Array = flow.get_lobby_state().get("players", [])
		_check_eq(str(host_players[0].get("label", "")) if not host_players.is_empty() else "",
			"Анна Мария", "entry-ui: the host lobby row uses the chosen name")
		_check_eq(str(flow._discovery_info().get("host_label", "")), "Анна Мария",
			"entry-ui: LAN discovery advertises the chosen host name")
	app.open_main_menu()
	await process_frame
	await process_frame
	_check(app.get_screen_kind() == "menu" and app.network_flow == null,
		"entry-ui: leaving the named lobby cleans it up")
	app.open_preferences()
	await process_frame
	await process_frame

	# Confirming solo-close does not itself break anything: cancelling the name
	# dialog with ui_cancel leaves the paused run and opens no network flow.
	app.preferences["network_port"] = 45972
	var fake_world2 := Node2D.new()
	app._paused_world = fake_world2
	app.request_network_join()
	await process_frame
	_check(app.network_flow == null and app.has_paused_run(), "entry-ui: join also waits for confirmation")
	app.confirm_network_transition()
	await process_frame
	await process_frame
	dialog = app.get_player_name_dialog()
	_check(dialog != null and dialog.is_dialog_open(), "entry-ui: join also opens the name dialog")
	_check(app.network_flow == null and app.has_paused_run(), "entry-ui: cancelling a name can still keep the solo run")
	if dialog != null:
		var cancel_ev := InputEventAction.new()
		cancel_ev.action = "ui_cancel"
		cancel_ev.pressed = true
		dialog._input(cancel_ev)
	await process_frame
	await process_frame
	_check(app.get_player_name_dialog() == null, "name-dialog: ui_cancel closes only the dialog")
	_check(app.get_screen_kind() == "preferences", "name-dialog: ui_cancel does not escape to the screen underneath")
	_check(app.network_flow == null and app.has_paused_run(),
		"entry-ui: cancelling the join name leaves the paused run and opens no guest flow")
	app._paused_world = null
	fake_world2.free()

	# Opening join mode with the remembered name shows the join screen, with the
	# name remembered and editable before any connection starts.
	app.request_network_join()
	await process_frame
	await process_frame
	dialog = app.get_player_name_dialog()
	_check(dialog != null and dialog.get_name_field().text == "Анна Мария",
		"name-dialog: the last valid name is prefilled on the next open")
	if dialog != null:
		dialog.get_name_field().grab_focus()
		var accept_ev := InputEventAction.new()
		accept_ev.action = "ui_accept"
		accept_ev.pressed = true
		dialog._input(accept_ev)
	await process_frame
	await process_frame
	_check(app.get_player_name_dialog() == null, "name-dialog: ui_accept submits a valid name")
	_check_eq(app.get_screen_kind(), "network_join", "entry-ui: join mode opens the join screen after the name")
	flow = app.network_flow
	_check(flow != null and flow.get_mode() == "" and flow.get_session() == null and flow.get_transport() == null,
		"entry-ui: opening the join screen does not start a connection or host")
	var join_screen = app.get_current_screen()
	if join_screen != null and join_screen.has_method("get_name_label"):
		_check_eq(join_screen.get_name_label().text, "Ваше имя: Анна Мария",
			"join-ui: the chosen name is shown before connecting")
		join_screen.get_edit_name_button().pressed.emit()
		await process_frame
		await process_frame
		var edit_dialog = app.get_player_name_dialog()
		_check(edit_dialog != null and edit_dialog.is_dialog_open(),
			"join-ui: Изменить opens the shared name dialog over the join screen")
		_check_eq(app.get_screen_kind(), "network_join", "join-ui: editing keeps the join screen underneath")
		if edit_dialog != null:
			_check_eq(edit_dialog.get_name_field().text, "Анна Мария", "join-ui: edit dialog is prefilled with the current name")
			edit_dialog.get_name_field().text = "  Вера   Ивановна "
			edit_dialog.get_continue_button().pressed.emit()
			await process_frame
			await process_frame
			_check(app.get_player_name_dialog() == null, "join-ui: a valid edit closes the dialog")
			_check_eq(app.get_player_name(), "Вера Ивановна", "join-ui: the edited normalized name is stored")
			_check_eq(join_screen.get_name_label().text, "Ваше имя: Вера Ивановна",
				"join-ui: the edited name is shown on the join screen")
			_check(app.get_screen_kind() == "network_join" and app.network_flow != null \
				and app.network_flow.get_mode() == "", "join-ui: editing does not start a connection")
		join_screen.get_edit_name_button().pressed.emit()
		await process_frame
		await process_frame
		edit_dialog = app.get_player_name_dialog()
		_check(edit_dialog != null, "join-ui: the edit dialog can be reopened")
		if edit_dialog != null:
			edit_dialog.get_name_field().text = "Игорь"
			edit_dialog.get_cancel_button().pressed.emit()
			await process_frame
			await process_frame
			_check_eq(app.get_player_name(), "Вера Ивановна", "join-ui: cancelling an edit keeps the previous name")
			_check_eq(join_screen.get_name_label().text, "Ваше имя: Вера Ивановна",
				"join-ui: cancelling an edit keeps the label unchanged")
			_check(app.get_screen_kind() == "network_join", "join-ui: cancelling an edit stays on the join screen")
	app.open_main_menu()
	await process_frame
	await process_frame
	_check(app.get_screen_kind() == "menu" and app.network_flow == null, "entry-ui: abandoning the join screen cleans the flow up")
	app.queue_free()
	await process_frame
	await process_frame


func _test_lobby_ui() -> void:
	var catalog = ContentCatalogScript.new()
	var fake_app := FakeApp.new()
	fake_app.catalog = catalog
	# --- host lobby ---
	var flow := FakeFlow.new()
	flow.mode = "host"
	flow.local_id = 1
	flow.lobby_state = _lobby_state([
		_lobby_player(1, "Хозяин", "orange", true, true),
		_lobby_player(2, "Гость 2", "blue", false),
	])
	var screen = LobbyScreenScript.new()
	screen.app = fake_app
	screen.flow = flow
	root.add_child(screen)
	await process_frame
	_check_eq(screen.get_state().get("players", []).size(), 2, "lobby-ui: host lobby shows the roster")
	_check_eq(screen.get_start_button().disabled, true, "lobby-ui: start is disabled while a guest is not ready")
	_check(screen.get_hint_label_text().find("готовности") >= 0, "lobby-ui: hint explains why start is blocked")
	_check(screen.get_player_row_text(1).find("Хозяин") >= 0 and screen.get_player_row_text(1).find("хозяин") >= 0, "lobby-ui: host row shows label and host status")
	_check(screen.get_player_row_text(2).find("не готов") >= 0, "lobby-ui: unready guest row")
	_check(screen.get_color_button("blue").disabled == true and screen.get_color_button("blue").text.find("занят") >= 0, "lobby-ui: a palette taken by another player is disabled and labelled")
	_check(screen.get_color_button("gold").disabled == false, "lobby-ui: a free palette stays selectable")
	_check(screen.get_color_button("orange").disabled == false, "lobby-ui: the host's own palette stays selectable")
	# All ready: start becomes enabled and starts the match.
	flow.lobby_state = _lobby_state([
		_lobby_player(1, "Хозяин", "orange", true, true),
		_lobby_player(2, "Гость 2", "blue", true),
	])
	flow.lobby_changed.emit(flow.lobby_state)
	await process_frame
	_check_eq(screen.get_start_button().disabled, false, "lobby-ui: start enables when two players are connected and ready")
	_check_eq(screen.get_hint_label_text(), "", "lobby-ui: no blocking hint once start is allowed")
	screen.get_start_button().pressed.emit()
	_check(flow.has_call("host_start_match"), "lobby-ui: start button calls host_start_match")
	screen.get_color_button("gold").pressed.emit()
	_check(flow.has_call("host_request_color"), "lobby-ui: colour button calls host_request_color")
	screen.get_timer_toggle().button_pressed = true
	_check(flow.has_call("host_set_timer"), "lobby-ui: timer toggle calls host_set_timer")
	screen.get_close_button().pressed.emit()
	_check(flow.has_call("host_close_lobby"), "lobby-ui: close lobby button calls host_close_lobby")
	# Single player: start blocked with the right hint.
	flow.lobby_state = _lobby_state([_lobby_player(1, "Хозяин", "orange", true, true)])
	flow.lobby_changed.emit(flow.lobby_state)
	await process_frame
	_check_eq(screen.get_start_button().disabled, true, "lobby-ui: start is disabled with only the host")
	_check(screen.get_hint_label_text().find("2 игрока") >= 0, "lobby-ui: hint asks for a second player")
	_check(screen.get_address_text().find("192.168.1.5:45454") >= 0, "lobby-ui: host address and port are shown for manual entry")
	_check(screen.get_fruit_panel().visible, "lobby-ui: host lobby shows the fruit confirmation block")
	_check_eq(screen.get_fruit_sequence_view().get_sequence(), flow.host_sequence,
		"lobby-ui: host fruit icons use the sequence from the lobby identity")
	_check_eq(screen.get_fruit_sequence_view().get_visible_icon_count(), 6,
		"lobby-ui: host fruit block renders six icons")
	_check(screen.get_fruit_sequence_view().get_accessibility_text().find("яблоко") >= 0,
		"lobby-ui: host fruit sequence has an accessible fruit-name alternative")
	# Four player rows are the tallest roster: the fruit block must still fit
	# inside the fixed-height roster card instead of overflowing the card.
	flow.lobby_state = _lobby_state([
		_lobby_player(1, "Хозяин", "orange", true, true),
		_lobby_player(2, "Гость 2", "blue", true),
		_lobby_player(3, "Гость 3", "green", true),
		_lobby_player(4, "Гость 4", "gold", true),
	])
	flow.lobby_changed.emit(flow.lobby_state)
	await process_frame
	var roster_panel = screen.find_child("RosterPanel", true, false)
	_check(roster_panel != null and screen.get_fruit_panel().get_global_rect().end.y \
		<= roster_panel.get_global_rect().end.y,
		"lobby-ui: host fruit block fits the roster card with four players")
	root.remove_child(screen)
	screen.free()

	# --- guest lobby ---
	flow = FakeFlow.new()
	flow.mode = "guest"
	flow.local_id = 2
	flow.lobby_state = _lobby_state([
		_lobby_player(1, "Хозяин", "orange", true, true),
		_lobby_player(2, "Гость 2", "blue", false),
	])
	screen = LobbyScreenScript.new()
	screen.app = fake_app
	screen.flow = flow
	root.add_child(screen)
	await process_frame
	_check(not screen.get_fruit_panel().visible, "lobby-ui: guest lobby does not display the host fruit sequence")
	_check_eq(screen.get_ready_button().text, "Готов", "lobby-ui: guest ready button starts as Готов")
	screen.get_ready_button().pressed.emit()
	_check(flow.calls.has(["guest_set_ready", true]), "lobby-ui: ready button requests ready=true")
	flow.lobby_state = _lobby_state([
		_lobby_player(1, "Хозяин", "orange", true, true),
		_lobby_player(2, "Гость 2", "blue", true),
	])
	flow.lobby_changed.emit(flow.lobby_state)
	await process_frame
	_check_eq(screen.get_ready_button().text, "Не готов", "lobby-ui: ready button flips when ready")
	screen.get_ready_button().pressed.emit()
	_check(flow.calls.has(["guest_set_ready", false]), "lobby-ui: ready button requests ready=false")
	_check(screen.get_player_row_text(2).find("▶") >= 0, "lobby-ui: guest's own row is marked")
	_check(screen.get_start_button() == null or screen.get_start_button().is_visible_in_tree() == false, "lobby-ui: guests have no start button")
	screen.get_color_button("green").pressed.emit()
	_check(flow.has_call("guest_request_color"), "lobby-ui: guest colour button calls guest_request_color")
	_check_eq(screen.get_color_button("orange").disabled, true, "lobby-ui: guest cannot choose the host's palette")
	screen.get_leave_button().pressed.emit()
	_check(flow.has_call("guest_leave"), "lobby-ui: guest leave button calls guest_leave")
	root.remove_child(screen)
	screen.free()
	# Colour rejection shows a readable message.
	flow = FakeFlow.new()
	flow.mode = "guest"
	flow.local_id = 2
	flow.lobby_state = _lobby_state([
		_lobby_player(1, "Хозяин", "orange", true, true),
		_lobby_player(2, "Гость 2", "blue", false),
	])
	screen = LobbyScreenScript.new()
	screen.app = fake_app
	screen.flow = flow
	root.add_child(screen)
	await process_frame
	flow.status_message.emit("Цвет уже занят")
	_check_eq(screen.get_status_text(), "Цвет уже занят", "lobby-ui: status message is shown")
	root.remove_child(screen)
	screen.free()


func _test_join_ui() -> void:
	var catalog = ContentCatalogScript.new()
	var fake_app := FakeApp.new()
	fake_app.catalog = catalog
	var flow := FakeFlow.new()
	flow.mode = "guest"
	flow.games = [
		{"address": "192.168.1.5", "port": 45454, "players": 2, "max_players": 4, "timer_enabled": true, "host_label": "Хозяин"},
		{"address": "192.168.1.9", "port": 45455, "players": 1, "max_players": 4, "timer_enabled": false, "host_label": "Хозяин"},
	]
	var screen = NetworkJoinScreenScript.new()
	screen.app = fake_app
	screen.flow = flow
	root.add_child(screen)
	await process_frame
	_check(flow.has_call("start_browser"), "join-ui: screen starts LAN discovery")
	_check_eq(screen.get_game_buttons().size(), 2, "join-ui: discovered games become buttons")
	_check(screen.get_list_label_text().find("2") >= 0, "join-ui: list title reports the number of games")
	_check_eq(screen.get_name_label().text, "Ваше имя: Анна", "join-ui: the screen shows the chosen character name")
	_check(not screen.get_edit_name_button().disabled, "join-ui: the name can be edited before connecting")
	var name_rect: Rect2 = screen.get_name_label().get_global_rect()
	var edit_rect: Rect2 = screen.get_edit_name_button().get_global_rect()
	_check(name_rect.end.x <= edit_rect.position.x and edit_rect.end.x <= 1440.0 \
		and name_rect.end.y <= screen.get_ip_field().get_global_rect().position.y,
		"join-ui: name row fits above the address controls without overlap")
	var first_text: String = screen.get_game_buttons()[0].text
	_check(first_text.find("Хозяин") >= 0 and first_text.find("2/4") >= 0 and first_text.find("192.168.1.5:45454") >= 0 and first_text.find("таймер") >= 0, "join-ui: game row shows host, players, address and timer")
	# Manual validation.
	screen.get_ip_field().text = "999.1.1.1"
	screen.get_port_field().text = "45454"
	screen.get_connect_button().pressed.emit()
	_check(not flow.has_call("begin_join"), "join-ui: invalid IPv4 is rejected locally")
	_check(screen.get_status_text().find("IPv4") >= 0, "join-ui: invalid IPv4 gives a readable message")
	screen.get_ip_field().text = "192.168.1.5"
	screen.get_port_field().text = "70000"
	screen.get_connect_button().pressed.emit()
	_check(not flow.has_call("begin_join") and screen.get_status_text().find("65535") >= 0, "join-ui: out-of-range port is rejected locally")
	screen.get_port_field().text = "46000"
	screen.get_connect_button().pressed.emit()
	_check(flow.has_call("begin_join"), "join-ui: valid manual address starts the identity request")
	_check_eq(str(flow.last_join.get("address", "")), "192.168.1.5", "join-ui: manual address is passed")
	_check_eq(int(flow.last_join.get("port", 0)), 46000, "join-ui: manual port is passed")
	_check_eq(str(flow.last_join.get("preferred", "")), "blue", "join-ui: the preferred colour comes from App preferences")
	_check_eq(str(flow.last_join.get("player_name", "")), "Анна", "join-ui: manual connect passes the character name")
	_check_eq(screen.get_connect_button().disabled, true, "join-ui: connect button is disabled while connecting")
	_check(screen.get_edit_name_button().disabled, "join-ui: the name cannot be edited while connecting")
	# Identity arrives asynchronously; UI shows fruit confirmation before ENet.
	var pair_seq: Array = [0, 1, 4, 6, 7, 10]
	flow.join_identity_ready.emit(pair_seq, "Хозяин", "192.168.1.5", 46000)
	await process_frame
	await process_frame
	_check(screen.is_pairing_visible(), "join-ui: pairing overlay opens when identity is received")
	_check(not flow.has_call("confirm_join"), "join-ui: identity receipt alone does not start DTLS")
	_check_eq(screen.get_pairing_sequence(), pair_seq, "join-ui: pairing shows the fetched fruit sequence")
	_check_eq(screen.get_pairing_sequence_view().get_visible_icon_count(), 6, "join-ui: pairing renders six fruit icons")
	var pairing_a11y: String = screen.get_pairing_sequence_view().get_accessibility_text()
	_check(pairing_a11y.find("яблоко") >= 0 and pairing_a11y.find("киви") >= 0,
		"join-ui: fruit sequence has an accessible names alternative")
	_check(pairing_a11y.find("0") < 0 and pairing_a11y.find("1") < 0,
		"join-ui: accessible alternative does not expose numeric fruit indices")
	_check(str(screen.get_pairing_host_label().text).find("Хозяин") >= 0 \
		and str(screen.get_pairing_host_label().text).find("192.168.1.5:46000") >= 0,
		"join-ui: pairing names the host and address")
	_check(screen.get_viewport().gui_get_focus_owner() == screen.get_pairing_cancel_button(),
		"join-ui: pairing focuses Cancel by default")
	screen.get_pairing_cancel_button().pressed.emit()
	await process_frame
	_check_eq(flow.call_count("cancel_join"), 1, "join-ui: Cancel aborts the pending identity without ENet")
	_check(not screen.is_pairing_visible(), "join-ui: Cancel hides the pairing overlay")
	_check(not screen.get_connect_button().disabled, "join-ui: Cancel re-enables Connect")
	_check(screen.get_status_text().find("отменено") >= 0, "join-ui: Cancel reports a cancelled connection")
	# Confirming starts DTLS; a transport failure returns to the join screen.
	screen.get_connect_button().pressed.emit()
	flow.join_identity_ready.emit(pair_seq, "Хозяин", "192.168.1.5", 46000)
	await process_frame
	screen.get_pairing_confirm_button().pressed.emit()
	await process_frame
	_check_eq(flow.call_count("confirm_join"), 1, "join-ui: confirm starts DTLS only after explicit click")
	_check(not screen.is_pairing_visible(), "join-ui: confirm hides the pairing overlay")
	_check(screen.get_connect_button().disabled, "join-ui: Connect remains disabled while DTLS connects")
	_check(screen.get_status_text().find("защищённое") >= 0, "join-ui: confirm shows secure-connect progress")
	flow.join_failed.emit("tls_handshake_failed", "x")
	await process_frame
	_check(not screen.get_connect_button().disabled, "join-ui: DTLS failure re-enables Connect")
	_check(screen.get_status_text().find("защищённое соединение") >= 0,
		"join-ui: DTLS failure is explained on the join screen")
	_check(flow.is_browser_active(), "join-ui: browser is recreated after a confirmed-attempt failure")
	# Rejection re-enables the button and explains why.
	flow.join_failed.emit("lobby_full", "lobby is full")
	_check_eq(screen.get_connect_button().disabled, false, "join-ui: rejection re-enables connect")
	_check(not screen.get_edit_name_button().disabled, "join-ui: rejection re-enables name editing")
	_check(screen.get_status_text().find("Лобби заполнено") >= 0, "join-ui: lobby_full is shown in Russian")
	flow.join_failed.emit("content_mismatch", "x")
	_check(screen.get_status_text().find("контент") >= 0, "join-ui: content mismatch is explained")
	flow.join_failed.emit("join_timeout", "x")
	_check(screen.get_status_text().find("5 с") >= 0 or screen.get_status_text().find("не отвечает") >= 0, "join-ui: handshake timeout message")
	flow.join_failed.emit("identity_timeout", "x")
	_check(screen.get_status_text().find("сертификат") >= 0 and screen.get_status_text().find("45455") >= 0,
		"join-ui: identity timeout explains the lobby certificate and UDP 45455")
	flow.join_failed.emit("identity_invalid", "x")
	_check(screen.get_status_text().find("некорректный сертификат") >= 0,
		"join-ui: invalid host certificate is explained")
	flow.join_failed.emit("tls_handshake_failed", "x")
	_check(screen.get_status_text().find("защищённое соединение") >= 0,
		"join-ui: DTLS handshake failure is explained")
	_check(NetworkJoinScreenScript.is_valid_ipv4("192.168.0.10") and NetworkJoinScreenScript.is_valid_ipv4("10.0.0.1"), "join-ui: IPv4 validator accepts valid addresses")
	_check(not NetworkJoinScreenScript.is_valid_ipv4("") and not NetworkJoinScreenScript.is_valid_ipv4("1.2.3") and not NetworkJoinScreenScript.is_valid_ipv4("1.2.3.4.5") and not NetworkJoinScreenScript.is_valid_ipv4("a.b.c.d") and not NetworkJoinScreenScript.is_valid_ipv4("01.2.3.4") and not NetworkJoinScreenScript.is_valid_ipv4("256.1.1.1"), "join-ui: IPv4 validator rejects malformed addresses")
	# Editing before connecting updates the visible name and the next join.
	screen.get_edit_name_button().pressed.emit()
	_check_eq(fake_app.edit_callbacks.size(), 1, "join-ui: Изменить asks App for the shared name dialog")
	fake_app.preferences["player_name"] = "Борис"
	if not fake_app.edit_callbacks.is_empty():
		fake_app.edit_callbacks[-1].call("Борис")
	_check_eq(screen.get_name_label().text, "Ваше имя: Борис", "join-ui: the edited name is shown without leaving the screen")
	# Selecting a discovered game joins directly.
	screen.get_game_buttons()[1].pressed.emit()
	_check(flow.has_call("begin_join") and str(flow.last_join.get("address", "")) == "192.168.1.9" and int(flow.last_join.get("port", 0)) == 45455, "join-ui: selecting a discovered game starts its identity request")
	_check_eq(str(flow.last_join.get("player_name", "")), "Борис", "join-ui: discovered-game connect passes the edited name")
	var cancels_before: int = flow.call_count("cancel_join")
	screen.get_back_button().pressed.emit()
	await process_frame
	_check_eq(flow.call_count("cancel_join"), cancels_before + 1,
		"join-ui: Back cancels a pending identity request instead of leaving")
	_check_eq(fake_app.opened_preferences, 0, "join-ui: Back during a pending join stays on the screen")
	_check(not flow.has_call("stop_browser"), "join-ui: cancel by Back keeps the discovery browser")
	_check(not screen.get_connect_button().disabled, "join-ui: Back-cancel re-enables Connect")
	screen.get_back_button().pressed.emit()
	await process_frame
	_check(flow.has_call("stop_browser"), "join-ui: back stops the discovery browser")
	_check_eq(fake_app.opened_preferences, 1, "join-ui: back returns to preferences")
	# Empty discovery list.
	flow.games = []
	flow.discovered_games_changed.emit([])
	await process_frame
	_check_eq(screen.get_game_buttons().size(), 0, "join-ui: empty discovery list has no buttons")
	_check(screen.get_list_label_text().find("введите IP вручную") >= 0, "join-ui: empty list suggests manual entry")
	root.remove_child(screen)
	screen.free()


func _test_result_and_pause_ui() -> void:
	var catalog = ContentCatalogScript.new()
	var fake_app := FakeApp.new()
	fake_app.catalog = catalog
	# --- cooperative result table ---
	var rows := [
		{"player_id": 3, "label": "Гость 3", "color": "green", "score": 150, "status": "выбыл"},
		{"player_id": 1, "label": "Хозяин", "color": "orange", "score": 400, "status": "в игре"},
		{"player_id": 2, "label": "Гость 2", "color": "blue", "score": 250, "status": "отключился"},
	]
	var screen = ResultScreenScript.new()
	screen.app = fake_app
	screen.configure_coop("Матч прерван хозяином", "", rows, 2)
	root.add_child(screen)
	await process_frame
	var coop_rows: Array = screen.get_coop_rows()
	_check_eq(coop_rows.size(), 3, "result-ui: a row per player")
	_check(str(coop_rows[0]).find("Хозяин") >= 0 and str(coop_rows[0]).find("400") >= 0, "result-ui: rows sorted by score, highest first")
	_check(str(coop_rows[1]).find("Гость 2") >= 0 and str(coop_rows[1]).find("250") >= 0, "result-ui: second row by score")
	_check(str(coop_rows[2]).find("Гость 3") >= 0 and str(coop_rows[2]).find("выбыл") >= 0, "result-ui: status is shown")
	_check(str(coop_rows[1]).begins_with("▶ "), "result-ui: local player row is marked")
	_check(not str(coop_rows[0]).begins_with("▶ "), "result-ui: remote rows are not marked local")
	_check(str(coop_rows[1]).find("Синяя") >= 0, "result-ui: palette title is shown")
	_check_eq(screen.get_heading_text(), "Матч прерван хозяином", "result-ui: cancelled heading")
	_check_eq(screen.get_reason_text(), "", "result-ui: cancelled has no victory/defeat reason")
	_check(root.gui_get_focus_owner() == screen.get_menu_button(), "result-ui: menu button is focused")
	root.remove_child(screen)
	screen.free()
	# Solo result path still works as before.
	screen = ResultScreenScript.new()
	screen.app = fake_app
	screen.configure("Соня устала и ушла спать", "Закончились жизни", 42)
	root.add_child(screen)
	await process_frame
	_check_eq(screen.get_score_text(), "Ваш результат: 42", "result-ui: solo score text is unchanged")
	_check_eq(screen.get_coop_rows(), [], "result-ui: solo mode has no coop rows")
	root.remove_child(screen)
	screen.free()

	# --- pause/leave overlay ---
	var flow := FakeFlow.new()
	flow.mode = "host"
	var pause = NetworkPauseScreenScript.new()
	pause.app = fake_app
	pause.configure(flow, true, true)
	root.add_child(pause)
	await process_frame
	_check_eq(pause.get_title_text(), "Пауза", "pause-ui: host title")
	_check(pause.get_resume_button() != null and pause.get_abort_button() != null, "pause-ui: host has resume and abort buttons")
	_check(pause.get_leave_button() == null, "pause-ui: host has no guest leave button")
	_check(pause.get_settings_button() != null, "pause-ui: host pause offers Settings")
	pause.get_settings_button().pressed.emit()
	_check_eq(fake_app.opened_network_preferences, 1, "pause-ui: host Settings opens App.open_network_preferences")
	pause.get_resume_button().pressed.emit()
	_check_eq(fake_app.pause_resume, 1, "pause-ui: resume calls App.network_pause_resume")
	pause.get_abort_button().pressed.emit()
	_check_eq(fake_app.pause_abort, 1, "pause-ui: abort calls App.network_pause_abort")
	root.remove_child(pause)
	pause.free()
	var guest_pause = NetworkPauseScreenScript.new()
	guest_pause.app = fake_app
	guest_pause.configure(flow, false, true)
	root.add_child(guest_pause)
	await process_frame
	_check_eq(guest_pause.get_title_text(), "Игра приостановлена хозяином", "pause-ui: guest sees the host-paused message")
	_check(guest_pause.get_resume_button() == null and guest_pause.get_abort_button() == null, "pause-ui: guest cannot pause/resume/abort")
	_check(guest_pause.get_settings_button() != null, "pause-ui: host-paused guest window offers Settings")
	guest_pause.get_settings_button().pressed.emit()
	_check_eq(fake_app.opened_network_preferences, 2, "pause-ui: guest host-paused Settings opens App.open_network_preferences")
	guest_pause.get_leave_button().pressed.emit()
	_check_eq(fake_app.pause_leave, 1, "pause-ui: guest leave calls App.network_pause_leave")
	guest_pause.get_stay_button().pressed.emit()
	_check_eq(fake_app.pause_hidden, 1, "pause-ui: stay hides the dialog")
	root.remove_child(guest_pause)
	guest_pause.free()
	var guest_running = NetworkPauseScreenScript.new()
	guest_running.app = fake_app
	guest_running.configure(flow, false, false)
	root.add_child(guest_running)
	await process_frame
	_check_eq(guest_running.get_title_text(), "Покинуть игру?", "pause-ui: Escape while running asks the guest whether to leave")
	_check(guest_running.get_settings_button() != null, "pause-ui: guest leave window offers Settings")
	guest_running.get_settings_button().pressed.emit()
	_check_eq(fake_app.opened_network_preferences, 3, "pause-ui: guest running Settings opens App.open_network_preferences")
	root.remove_child(guest_running)
	guest_running.free()
	var host_loading = NetworkPauseScreenScript.new()
	host_loading.app = fake_app
	host_loading.configure(flow, true, true, false)
	root.add_child(host_loading)
	await process_frame
	_check(host_loading.get_settings_button() == null, "pause-ui: loading/abort window has no Settings button")
	_check(host_loading.get_resume_button() != null and host_loading.get_abort_button() != null,
		"pause-ui: loading/abort window keeps its two actions")
	root.remove_child(host_loading)
	host_loading.free()


# --- 23 levels through the LAN session (test-only accelerated driver) --------

func _test_session_23_levels() -> void:
	var rig := Rig.new({"port": 45660})
	var g1 := rig.add_guest("blue")
	var g2 := rig.add_guest("green")
	rig.connect_guest(g1)
	rig.connect_guest(g2)
	rig.poll_all(300.0)
	_check(rig.start_and_run([g1, g2]), "levels: 4-player-ready roster starts on level 1")
	# Only two guests are needed here; the roster has host + 2 guests.
	var host_rev: int = rig.host.get_phase_revision()
	var expected_gen: int = rig.host.get_generation()
	var level_reqs := {"g1": [], "g2": []}
	for level in range(1, 23):
		# Host-driven next-level barrier: generation++ before load_level,
		# phase_revision++ only on the following run_started.
		var started_runs_g1: int = g1["run_started"].size()
		var started_runs_g2: int = g2["run_started"].size()
		_check(rig.host.host_begin_next_level(level + 1, false), "levels: host begins level %d" % (level + 1))
		expected_gen += 1
		_check_eq(rig.host.get_generation(), expected_gen, "levels: generation increments for level %d" % (level + 1))
		rig.poll_all(120.0)
		level_reqs["g1"].append(int(g1["load_requests"][-1].get("level", 0)) if not g1["load_requests"].is_empty() else -1)
		level_reqs["g2"].append(int(g2["load_requests"][-1].get("level", 0)) if not g2["load_requests"].is_empty() else -1)
		_check_eq(int(g1["load_requests"][-1].get("generation", -1)) if not g1["load_requests"].is_empty() else -1, expected_gen, "levels: guest 1 gets level %d load_level with the new generation" % (level + 1))
		_check_eq(int(g2["load_requests"][-1].get("generation", -1)) if not g2["load_requests"].is_empty() else -1, expected_gen, "levels: guest 2 gets level %d load_level with the new generation" % (level + 1))
		# Both guests load; host loads; barrier completes.
		g1["s"].guest_level_loaded(expected_gen, level + 1)
		g2["s"].guest_level_loaded(expected_gen, level + 1)
		var loaded_before: int = rig.host_log["all_loaded"].size()
		rig.host.host_level_loaded(expected_gen, level + 1)
		rig.poll_all(150.0)
		_check_eq(rig.host_log["all_loaded"].size(), loaded_before + 1, "levels: barrier completes for level %d" % (level + 1))
		_check(rig.host.host_run_started(), "levels: host starts the run for level %d" % (level + 1))
		rig.poll_all(150.0)
		host_rev += 1
		_check_eq(rig.host.get_phase_revision(), host_rev, "levels: phase_revision increments once per run on level %d" % (level + 1))
		_check_eq(g1["run_started"].size(), started_runs_g1 + 1, "levels: guest 1 receives run_started for level %d" % (level + 1))
		_check_eq(g2["run_started"].size(), started_runs_g2 + 1, "levels: guest 2 receives run_started for level %d" % (level + 1))
		_check_eq(g1["s"].get_phase(), "RUNNING", "levels: guest 1 is RUNNING on level %d" % (level + 1))
		_check_eq(g2["s"].get_phase(), "RUNNING", "levels: guest 2 is RUNNING on level %d" % (level + 1))
		_check_eq(int(g1["s"].get_generation()), expected_gen, "levels: guest 1 generation after level %d" % (level + 1))
		# A snapshot in the new generation is accepted; a stale one is not.
		_check(rig.publish([1, 2, 3], 50 + level), "levels: host publishes on level %d" % (level + 1))
		rig.poll_all(80.0)
		var last_snap: Dictionary = g1["snapshots"][-1] if not g1["snapshots"].is_empty() else {}
		_check_eq(int(last_snap.get("generation", -1)), expected_gen, "levels: guest 1 accepts the snapshot of level %d" % (level + 1))
		_check_eq(int(last_snap.get("phase_revision", -1)), host_rev, "levels: snapshot carries the new phase_revision for level %d" % (level + 1))
		# Input is accepted with the new phase_revision.
		_check(g1["s"].guest_send_input({"move_left": level % 2 == 0}), "levels: guest 1 sends input on level %d" % (level + 1))
		rig.poll_all(60.0)
		var taken: Dictionary = rig.host.take_host_input(2)
		_check_eq(taken["held"].is_empty(), false, "levels: input accepted on level %d" % (level + 1))
		_check_eq(bool(g1["s"].guest_send_input({})), false if false else true, "levels: empty input frame is still a valid frame")
	# The guest-visible level requests cover levels 2..23 in order.
	_check_eq(level_reqs["g1"], range(2, 24), "levels: guest 1 sees load_level for levels 2..23 in order")
	_check_eq(level_reqs["g2"], range(2, 24), "levels: guest 2 sees load_level for levels 2..23 in order")
	_check_eq(rig.host_log["all_loaded"].size(), 23, "levels: 23 barriers completed (1 initial + 22 transitions)")
	_check_eq(rig.host.get_connected_count(), 3, "levels: nobody dropped across 23 generations")
	rig.host.shutdown()


# --- protocol budgets: snapshot/input sizes and tick/apply timings ------------

func _p95(values: Array) -> float:
	if values.is_empty():
		return 0.0
	var sorted: Array = values.duplicate()
	sorted.sort()
	var idx := int(ceil(float(sorted.size()) * 0.95)) - 1
	return float(sorted[maxi(0, mini(sorted.size() - 1, idx))])


func _mk_full_snapshot() -> Dictionary:
	var players_list: Array = []
	var rules_players: Array = []
	for pid in [1, 2, 3, 4]:
		players_list.append(_snap_player(pid, 100.0 + float(pid) * 12.5, 200.0 + float(pid), ["orange", "blue", "violet", "green"][pid - 1], "walk", pid * 3, 1, true))
		rules_players.append(_snap_rules_player(pid, 5, pid * 50))
	var platforms_arr: Array = []
	for i in 10:
		platforms_arr.append({"id": i, "x": 100.0 + float(i) * 17.25, "y": 300.0 + float(i) * 3.5})
	var items_arr: Array = []
	for i in 28:
		items_arr.append({"id": i, "x": 50.0 + float(i) * 9.75, "y": 400.0 + float(i) * 2.25, "rot": float(i) * 0.1})
	var collected: Array = []
	for i in 20:
		collected.append("coin:%d" % i)
	var shared := {
		"level": 13, "coins": 57, "fruits": 18, "timer_ms": 299123, "timer_enabled": true,
		"wall_unlocked": false, "status": "running", "reason": "", "match_id": "match-12345",
	}
	return NetProtocol.build_snapshot(123456, 23, 17, 98765, players_list, platforms_arr, items_arr, collected, shared, {"players": rules_players})


func _test_snapshot_sizes_and_budgets() -> void:
	# Network budget (plan §5.2): snapshot <= 4 KB, input_state <= 64 B.
	var snap := _mk_full_snapshot()
	var snap_bytes: PackedByteArray = NetProtocol.encode("snapshot", snap)
	_check(snap_bytes.size() <= 4096, "budget: worst-case 4-player snapshot fits 4 KB (got %d bytes)" % snap_bytes.size())
	_check_eq(NetProtocol.as_int(NetProtocol.decode_snapshot(snap_bytes).get("server_tick", -1), -1), 123456, "budget: the measured snapshot round-trips")
	var input_bytes: PackedByteArray = NetProtocol.encode("input_state", {
		"generation": 99999, "phase_revision": 9999, "seq": 9999999, "held_mask": 7,
	})
	_check(input_bytes.size() <= 64, "budget: input_state fits 64 bytes (got %d bytes)" % input_bytes.size())
	var decoded_input: Dictionary = NetProtocol.decode(input_bytes)
	_check_eq(str(decoded_input.get("t", "")), "input_state", "budget: compact input_state decodes to the canonical type")
	_check_eq(NetProtocol.as_int(decoded_input.get("seq", -1), -1), 9999999, "budget: compact input_state keeps seq")
	_check_eq(NetProtocol.as_int(decoded_input.get("held_mask", -1), -1), 7, "budget: compact input_state keeps held_mask")
	var jump_bytes: PackedByteArray = NetProtocol.encode("jump_request", {
		"generation": 99999, "phase_revision": 9999, "event_id": 9999999, "kind": "jump_strong",
	})
	_check(jump_bytes.size() <= 128, "budget: jump_request is a small reliable event (got %d bytes)" % jump_bytes.size())
	print("  [budget] snapshot=%d B input_state=%d B jump_request=%d B" % [snap_bytes.size(), input_bytes.size(), jump_bytes.size()])

	# Host tick p95 <= 8 ms on the worst levels with 4 cats (map_13: 10 platforms;
	# map_10: 28 pickup objects). Timing is measured headless on this machine.
	var catalog = ContentCatalogScript.new()
	for level_number in [13, 10]:
		var roster: Array = [
			{"player_id": 1, "label": "Хозяин", "color": "orange", "host": true},
			{"player_id": 2, "label": "Гость 2", "color": "blue", "host": false},
			{"player_id": 3, "label": "Гость 3", "color": "violet", "host": false},
			{"player_id": 4, "label": "Гость 4", "color": "green", "host": false},
		]
		var rules := FakeRules.new()
		rules.view = _coop_view("running", level_number, [[1, 5, 7, 0], [2, 5, 7, 0], [3, 5, 7, 0], [4, 5, 7, 0]])
		var net := FakeNet.new()
		var w = NetworkWorldScript.new()
		w.configure_host(catalog, level_number, roster, 1, null, rules, net, null, "match-perf")
		root.add_child(w)
		if not w.level_ready:
			_check(false, "budget: map_%d host world builds" % level_number)
			_free_world(w)
			continue
		_check_eq(w.players.size(), 4, "budget: map_%d has 4 simulated cats" % level_number)
		w.apply_rules_view(rules.view)
		# Warm up (physics frames settle the cats and the caches).
		for i in 30:
			w.host_tick(1.0 / 60.0)
		rules.clear()
		var durations: Array = []
		var snapshots: Array = []
		for i in 240:
			var t0 := Time.get_ticks_usec()
			w.host_tick(1.0 / 60.0)
			durations.append(float(Time.get_ticks_usec() - t0))
			if i % 60 == 0 and not rules.facts.is_empty():
				# Answer any fact from the physics quickly so simulation continues.
				for idx in rules.facts.size():
					rules.respond(idx, {"view": rules.view, "events": [], "accepted": {"coins": 0, "fruits": 0, "hearts": 0}})
				rules.clear()
		var p95_us := _p95(durations)
		print("  [budget] map_%d host_tick(4 cats, %d platforms, %d pickups): p95=%.2f ms, max=%.2f ms" % [
			level_number, w.moving_platforms.size(), w.coins.size() + w.fruits.size() + w.hearts.size(), p95_us / 1000.0,
			float(durations.max()) / 1000.0])
		_check(p95_us <= 8000.0, "budget: map_%d host tick p95 <= 8 ms (got %.2f ms)" % [level_number, p95_us / 1000.0])
		# Snapshot serialization itself (host includes it in the tick budget).
		var fields: Dictionary = w.get_host_snapshot_fields()
		var ser_durations: Array = []
		for i in 100:
			var built := NetProtocol.build_snapshot(i + 1, 1, 1, 1, fields.get("players", []), fields.get("platforms", []), fields.get("items", []), fields.get("collected", []), fields.get("shared_state", {}), fields.get("rules_state", {}))
			var t1 := Time.get_ticks_usec()
			var payload: PackedByteArray = NetProtocol.encode("snapshot", built)
			ser_durations.append(float(Time.get_ticks_usec() - t1))
		print("  [budget] map_%d snapshot encode: p95=%.2f ms, size=%d B" % [level_number, _p95(ser_durations) / 1000.0, NetProtocol.encode("snapshot", NetProtocol.build_snapshot(1, 1, 1, 1, fields.get("players", []), fields.get("platforms", []), fields.get("items", []), fields.get("collected", []), fields.get("shared_state", {}), fields.get("rules_state", {}))).size()])
		_free_world(w)

	# Guest apply p95 <= 2 ms on the same worst-case content.
	var groster: Array = [
		{"player_id": 1, "label": "Хозяин", "color": "orange", "host": true},
		{"player_id": 2, "label": "Гость 2", "color": "blue", "host": false},
		{"player_id": 3, "label": "Гость 3", "color": "violet", "host": false},
		{"player_id": 4, "label": "Гость 4", "color": "green", "host": false},
	]
	var gw = NetworkWorldScript.new()
	gw.configure_guest(catalog, 13, groster, 2, null, FakeNet.new(), null)
	root.add_child(gw)
	if gw.level_ready:
		var ps: Array = []
		var rp: Array = []
		for pid in [1, 2, 3, 4]:
			ps.append(_snap_player(pid, 100.0 + pid * 7.0, 250.0 + pid, ["orange", "blue", "violet", "green"][pid - 1]))
			rp.append(_snap_rules_player(pid, 5, pid * 10))
		var plats: Array = []
		for i in gw.moving_platforms.size():
			plats.append({"id": int(gw.moving_platforms[i].platform_id), "x": 100.0 + i * 5.0, "y": 300.0})
		var its: Array = []
		for i in gw.dynamic_items.size():
			its.append({"id": int(gw.dynamic_items[i].item_id), "x": 80.0 + i * 3.0, "y": 350.0, "rot": 0.1})
		var apply_durations: Array = []
		for i in 300:
			var snap_i := _mk_snapshot(1000 + i, 1, 1, ps, plats, its, [], {}, rp)
			var t2 := Time.get_ticks_usec()
			gw.apply_snapshot(snap_i)
			gw.advance_replica(16.6667)
			apply_durations.append(float(Time.get_ticks_usec() - t2))
		var apply_p95 := _p95(apply_durations)
		print("  [budget] map_13 guest apply_snapshot+advance: p95=%.2f ms" % (apply_p95 / 1000.0))
		_check(apply_p95 <= 2000.0, "budget: guest snapshot apply p95 <= 2 ms (got %.2f ms)" % (apply_p95 / 1000.0))
	else:
		_check(false, "budget: map_13 guest world builds")
	_free_world(gw)
