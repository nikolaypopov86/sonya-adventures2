extends SceneTree
## Rules-side checks for the LAN host.
##
##  * HostRulesAdapter (godot/net/host_rules.gd) against a fake SessionClient:
##    FIFO facts with one mutation in flight, periodic priority coop.snapshot,
##    terminal/waiting_level queue cleanup, invalid_state/invalid_params race
##    resolution through a fresh snapshot and desync detection.
##  * SessionClient v3 (godot/app/session_client.gd) against a fake supervisor:
##    hello v2 fields, coop.create/coop.command/coop.snapshot/close_session,
##    monotonically increasing seq, priority of a queued snapshot over queued
##    mutations (never interrupting the in-flight request), busy snapshot,
##    create_coop dropping queued commands, error paths.
##  * One short integration run against the real Go sidecar (coop.* v2).
##
## Run: godot --headless --path godot --script res://tests/run_rules_checks.gd

const HostRulesScript := preload("res://net/host_rules.gd")
const SessionClientScript := preload("res://app/session_client.gd")
const ProcessSupervisorScript := preload("res://app/process_supervisor.gd")

const WATCHDOG_SECONDS := 90.0

var _passed := 0
var _failed := 0
var _fail_messages: Array = []


# ---------------------------------------------------------------------------
# Fakes
# ---------------------------------------------------------------------------


class FakeRulesClient extends RefCounted:
	## Mirrors the coop.* surface of SessionClient. Every call is recorded and
	## answered manually with respond(index, result, error).
	var calls: Array = []

	func create_coop(timer_enabled: bool, player_ids: Array, callback: Callable = Callable()) -> void:
		calls.append({
			"kind": "create", "timer_enabled": timer_enabled,
			"player_ids": player_ids.duplicate(), "callback": callback,
		})

	func send_coop_command(command: Dictionary, callback: Callable = Callable()) -> void:
		calls.append({"kind": "command", "command": command.duplicate(true), "callback": callback})

	func send_coop_snapshot(callback: Callable = Callable()) -> void:
		calls.append({"kind": "snapshot", "callback": callback})

	func close_session(callback: Callable = Callable()) -> void:
		calls.append({"kind": "close", "callback": callback})

	func respond(index: int, result: Dictionary, error: Dictionary = {}) -> void:
		if index < 0 or index >= calls.size():
			push_error("FakeRulesClient.respond: bad index %d (calls=%d)" % [index, calls.size()])
			return
		var cb: Callable = calls[index].get("callback", Callable())
		if cb.is_valid():
			cb.call(result, error)

	func indices(kind: String) -> Array:
		var out: Array = []
		for i in calls.size():
			if str(calls[i].get("kind", "")) == kind:
				out.append(i)
		return out

	func count(kind: String) -> int:
		return indices(kind).size()

	func last_index(kind: String) -> int:
		var idx := indices(kind)
		if idx.is_empty():
			return -1
		return int(idx[-1])

	func commands() -> Array:
		var out: Array = []
		for c in calls:
			if str(c.get("kind", "")) == "command":
				out.append(c.get("command", {}))
		return out

	func command_types() -> Array:
		var out: Array = []
		for c in commands():
			out.append(str(c.get("type", "")))
		return out


class FakeSupervisor extends RefCounted:
	## Mirrors what SessionClient needs from ProcessSupervisor. Sent requests
	## are captured (parsed) and answered synchronously with reply().
	signal line_received(line: String)
	signal stderr_line(line: String)
	signal process_exited(code: int)
	signal start_failed(message: String)

	var last_error: String = ""
	var sent: Array = []
	var start_calls: int = 0
	var stop_calls: int = 0
	var running: bool = false

	func start() -> bool:
		start_calls += 1
		running = true
		return true

	func stop() -> void:
		stop_calls += 1
		running = false

	func is_running() -> bool:
		return running

	func send_line(line: String) -> bool:
		var parsed = JSON.parse_string(line)
		if typeof(parsed) != TYPE_DICTIONARY:
			return false
		sent.append(parsed)
		return true

	func reply(index: int, result: Dictionary, ok: bool = true, error: Dictionary = {}) -> void:
		if index < 0 or index >= sent.size():
			push_error("FakeSupervisor.reply: bad index %d (sent=%d)" % [index, sent.size()])
			return
		var obj := {"id": int(sent[index].get("id", 0)), "ok": ok}
		if ok:
			obj["result"] = result
		else:
			obj["error"] = error
		line_received.emit(JSON.stringify(obj))

	func methods() -> Array:
		var out: Array = []
		for s in sent:
			out.append(str(s.get("method", "")))
		return out


# ---------------------------------------------------------------------------
# Harness
# ---------------------------------------------------------------------------


func _initialize() -> void:
	_run.call_deferred()


func _on_watchdog() -> void:
	print("FAIL: rules checks timed out after %.0f s" % WATCHDOG_SECONDS)
	quit(1)


func _check(cond: bool, message: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		_fail_messages.append(message)
		print("  FAILED: " + message)


func _check_eq(got, want, message: String) -> void:
	if got == want:
		_passed += 1
	else:
		_failed += 1
		var text := "%s (got %s, want %s)" % [message, str(got), str(want)]
		_fail_messages.append(text)
		print("  FAILED: " + text)


func _err(code: String, message: String = "rejected") -> Dictionary:
	return {"code": code, "message": message}


func _players(ids: Array = [], overrides: Dictionary = {}) -> Array:
	var use_ids: Array = [1, 2] if ids.is_empty() else ids
	var out: Array = []
	for id in use_ids:
		var p := {
			"id": int(id), "lives": 5, "max_lives": 7, "score": 0,
			"at_exit": false, "eliminated": false, "connected": true,
		}
		if overrides.has(id):
			for key in overrides[id].keys():
				p[key] = overrides[id][key]
		out.append(p)
	return out


func _view(status: String = "waiting_level", revision: int = 1, players: Array = [], opts: Dictionary = {}) -> Dictionary:
	return {
		"session_id": "coop-1",
		"revision": revision,
		"status": status,
		"reason": str(opts.get("reason", "")),
		"level": int(opts.get("level", 1)),
		"next_level": int(opts.get("next_level", 2)),
		"coins": opts.get("coins", {"collected": 0, "total": 10}),
		"fruits": opts.get("fruits", {"collected": 0, "total": 5}),
		"timer": opts.get("timer", {"enabled": false, "remaining_ms": 300000, "display": "--:--"}),
		"wall_unlocked": bool(opts.get("wall_unlocked", false)),
		"players": _players() if players.is_empty() else players,
	}


func _result(view: Dictionary, events: Array = [], accepted = null) -> Dictionary:
	var r := {"view": view, "events": events}
	if accepted != null:
		r["accepted"] = accepted
	return r


func _make_adapter(interval: float = 0.1) -> Dictionary:
	var client := FakeRulesClient.new()
	var adapter = HostRulesScript.new()
	adapter.setup(client, interval)
	var log := {
		"view_changed": [], "command_result": [], "waiting_level": [],
		"match_result": [], "desync": [], "command_failed": [],
		"transport_problem": [], "callbacks": [],
	}
	adapter.view_changed.connect(func(v: Dictionary) -> void: log["view_changed"].append(v))
	adapter.command_result.connect(func(r: Dictionary) -> void: log["command_result"].append(r))
	adapter.waiting_level.connect(func(v: Dictionary) -> void: log["waiting_level"].append(v))
	adapter.match_result.connect(func(kind: String, v: Dictionary) -> void:
		log["match_result"].append({"kind": kind, "view": v}))
	adapter.desync.connect(func(message: String) -> void: log["desync"].append(message))
	adapter.command_failed.connect(func(t: String, e: Dictionary) -> void:
		log["command_failed"].append({"type": t, "error": e}))
	adapter.transport_problem.connect(func(message: String) -> void: log["transport_problem"].append(message))
	return {"adapter": adapter, "client": client, "log": log}


func _cb(h: Dictionary, tag: String) -> Callable:
	return func(result: Dictionary, error: Dictionary) -> void:
		h["log"]["callbacks"].append({"tag": tag, "result": result, "error": error})


func _callbacks(h: Dictionary, tag: String) -> Array:
	var out: Array = []
	for c in h["log"]["callbacks"]:
		if str(c.get("tag", "")) == tag:
			out.append(c)
	return out


## Starts the adapter, answers create_coop and sends a successful level.ready
## so that the adapter is in the running state (view revision 1).
func _start_running(h: Dictionary, timer_enabled: bool = false, roster: Array = [1, 2]) -> void:
	var adapter = h["adapter"]
	var client: FakeRulesClient = h["client"]
	adapter.start(timer_enabled, roster, _cb(h, "start"))
	client.respond(client.last_index("create"), {
		"session_id": "coop-1", "view": _view("waiting_level", 0), "events": [],
	})
	adapter.send_level_ready(_cb(h, "level_ready"))
	client.respond(client.last_index("command"), _result(_view("running", 1)))


func _count_types(commands: Array, type_name: String) -> int:
	var n := 0
	for c in commands:
		if typeof(c) == TYPE_DICTIONARY and str(c.get("type", "")) == type_name:
			n += 1
	return n


func _run() -> void:
	var watchdog := create_timer(WATCHDOG_SECONDS, true, false, true)
	watchdog.timeout.connect(_on_watchdog)
	await process_frame
	_test_start_and_initial_state()
	_test_fifo_single_inflight()
	_test_snapshot_polling()
	_test_successful_fact_events_and_hearts()
	_test_terminal_from_command_and_snapshot()
	_test_waiting_level_transitions()
	_test_invalid_state_race_table()
	_test_invalid_params_race()
	_test_force_terminal_and_close()
	_test_clear_queue_and_view_copies()
	_test_session_client_handshake_and_coop()
	_test_session_client_priority_queue()
	_test_session_client_busy_and_errors()
	_test_session_client_create_coop_drops_queue()
	_test_session_client_hello_mismatch()
	await _test_real_sidecar_coop()
	await process_frame
	print("=== Rules checks: %d passed, %d failed ===" % [_passed, _failed])
	if _failed > 0:
		for m in _fail_messages:
			print("  FAILED: " + m)
		quit(1)
	else:
		quit(0)


# ---------------------------------------------------------------------------
# HostRulesAdapter
# ---------------------------------------------------------------------------


func _test_start_and_initial_state() -> void:
	# Not configured at all.
	var bare = HostRulesScript.new()
	var bare_cb := {"called": 0, "error": {}}
	bare.start(false, [1, 2], func(_r: Dictionary, e: Dictionary) -> void:
		bare_cb["called"] += 1
		bare_cb["error"] = e)
	_check_eq(int(bare_cb["called"]), 1, "start: callback fires when no client is configured")
	_check_eq(str(bare_cb["error"].get("code", "")), "transport", "start: unconfigured adapter reports transport error")
	var bare_fact := {"called": 0, "error": {}}
	var bare_ok: bool = bare.send_fact({"type": "pause"}, func(_r: Dictionary, e: Dictionary) -> void:
		bare_fact["called"] += 1
		bare_fact["error"] = e)
	_check_eq(bare_ok, false, "send_fact: unconfigured adapter refuses facts")
	_check_eq(str(bare_fact["error"].get("code", "")), "not_ready", "send_fact: unconfigured error code not_ready")
	_check_eq(int(bare_fact["called"]), 1, "send_fact: unconfigured callback fires")

	var h := _make_adapter()
	var adapter = h["adapter"]
	var client: FakeRulesClient = h["client"]
	var log: Dictionary = h["log"]

	adapter.start(true, [2, 1], _cb(h, "start"))
	_check_eq(client.calls.size(), 1, "start: exactly one create_coop call")
	_check_eq(str(client.calls[0].get("kind", "")), "create", "start: call kind is create")
	_check_eq(bool(client.calls[0].get("timer_enabled", false)), true, "start: timer_enabled is forwarded")
	_check_eq(client.calls[0].get("player_ids", []), [2, 1], "start: player_ids are forwarded unchanged")
	_check_eq(adapter.get_status(), "", "start: no view before the create response")

	# Facts before the create response are refused and never reach the client.
	var early := {"called": 0, "error": {}}
	var early_ok: bool = adapter.send_fact({"type": "pickups", "player": 1, "coins": 1}, func(_r: Dictionary, e: Dictionary) -> void:
		early["called"] += 1
		early["error"] = e)
	_check_eq(early_ok, false, "start: fact before create response is refused")
	_check_eq(str(early["error"].get("code", "")), "not_ready", "start: early fact error is not_ready")
	_check_eq(int(early["called"]), 1, "start: early fact callback fires")
	_check_eq(client.count("command"), 0, "start: early fact never reaches send_coop_command")
	_check_eq(adapter.has_pending(), false, "start: early fact is not queued")
	_check_eq(adapter.pending_count(), 0, "start: early fact pending count is 0")

	# Answer create_coop with the initial waiting_level view.
	client.respond(0, {"session_id": "coop-1", "view": _view("waiting_level", 0), "events": []})
	_check_eq(_callbacks(h, "start").size(), 1, "start: start callback fired once")
	_check(_callbacks(h, "start")[0]["error"].is_empty(), "start: start callback has no error")
	_check_eq(str(_callbacks(h, "start")[0]["result"].get("session_id", "")), "coop-1", "start: start callback receives the session id")
	_check_eq(log["view_changed"].size(), 1, "start: view_changed emitted for the initial view")
	_check_eq(log["waiting_level"].size(), 0, "start: waiting_level is NOT emitted for the initial state")
	_check_eq(log["match_result"].size(), 0, "start: no match_result on start")
	_check_eq(adapter.get_status(), "waiting_level", "start: status is waiting_level")
	_check_eq(adapter.get_rules_revision(), 0, "start: rules revision mirrors view.revision")
	_check_eq(adapter.is_idle(), true, "start: adapter is idle after create")
	_check_eq(adapter.is_terminal(), false, "start: adapter is not terminal")

	# Factual commands are refused while waiting_level (level.ready is not a fact).
	var wf := {"called": 0, "error": {}}
	var wf_ok: bool = adapter.send_fact({"type": "pickups", "player": 1, "coins": 1}, func(_r: Dictionary, e: Dictionary) -> void:
		wf["called"] += 1
		wf["error"] = e)
	_check_eq(wf_ok, false, "waiting_level: pickups fact is refused")
	_check_eq(str(wf["error"].get("code", "")), "invalid_state", "waiting_level: pickups error is invalid_state")
	_check_eq(int(wf["called"]), 1, "waiting_level: refused pickups callback fires")
	_check_eq(client.count("command"), 0, "waiting_level: refused pickups never reaches the client")
	_check_eq(adapter.pending_count(), 0, "waiting_level: refused pickups is not queued")
	for fact_type in ["player.fell", "exit.reached"]:
		var f := {"called": 0, "error": {}}
		var ok: bool = adapter.send_fact({"type": fact_type, "player": 1}, func(_r: Dictionary, e: Dictionary) -> void:
			f["called"] += 1
			f["error"] = e)
		_check_eq(ok, false, "waiting_level: %s fact is refused" % fact_type)
		_check_eq(str(f["error"].get("code", "")), "invalid_state", "waiting_level: %s error is invalid_state" % fact_type)

	# A command without a type is a local bad_request.
	var tf := {"called": 0, "error": {}}
	var tf_ok: bool = adapter.send_fact({"player": 1}, func(_r: Dictionary, e: Dictionary) -> void:
		tf["called"] += 1
		tf["error"] = e)
	_check_eq(tf_ok, false, "send_fact: command without type is refused")
	_check_eq(str(tf["error"].get("code", "")), "bad_request", "send_fact: missing type error is bad_request")
	_check_eq(client.count("command"), 0, "send_fact: missing type never reaches the client")

	# level.ready is allowed in waiting_level and goes out immediately.
	_check_eq(adapter.send_level_ready(_cb(h, "lr")), true, "level.ready: accepted in waiting_level")
	_check_eq(client.count("command"), 1, "level.ready: sent through send_coop_command")
	_check_eq(str(client.commands()[0].get("type", "")), "level.ready", "level.ready: command type preserved")
	_check_eq(adapter.get_pending_types(), ["level.ready"], "level.ready: reported as the pending command")
	_check_eq(adapter.is_idle(), false, "level.ready: adapter is busy while it is in flight")

	client.respond(client.last_index("command"), _result(_view("running", 1)))
	_check_eq(adapter.get_status(), "running", "level.ready: status becomes running")
	_check_eq(_callbacks(h, "lr").size(), 1, "level.ready: callback fired once")
	_check(_callbacks(h, "lr")[0]["error"].is_empty(), "level.ready: callback has no error")
	_check_eq(log["command_result"].size(), 1, "level.ready: command_result emitted once")
	_check_eq(log["waiting_level"].size(), 0, "level.ready: no waiting_level transition emitted")
	_check_eq(log["view_changed"].size(), 2, "level.ready: view_changed emitted for the running view")
	_check_eq(adapter.is_idle(), true, "level.ready: adapter is idle afterwards")
	_check_eq(adapter.get_rules_revision(), 1, "level.ready: revision is 1")

	# A failed create does not start the adapter.
	var h2 := _make_adapter()
	h2["adapter"].start(false, [1, 2], _cb(h2, "start"))
	h2["client"].respond(0, {}, _err("internal", "boom"))
	_check_eq(_callbacks(h2, "start").size(), 1, "start failure: callback fires once")
	_check_eq(str(_callbacks(h2, "start")[0]["error"].get("code", "")), "internal", "start failure: error code preserved")
	_check_eq(h2["adapter"].get_status(), "", "start failure: no view installed")
	var f2 := {"error": {}}
	_check_eq(h2["adapter"].send_fact({"type": "pause"}, func(_r: Dictionary, e: Dictionary) -> void: f2["error"] = e), false, "start failure: facts refused")
	_check_eq(str(f2["error"].get("code", "")), "not_ready", "start failure: fact error not_ready")
	_check_eq(h2["client"].count("command"), 0, "start failure: nothing sent to the client")


func _test_fifo_single_inflight() -> void:
	var h := _make_adapter()
	_start_running(h)
	var adapter = h["adapter"]
	var client: FakeRulesClient = h["client"]
	var log: Dictionary = h["log"]
	var base_commands: int = client.count("command")

	adapter.send_fact({"type": "pickups", "player": 2, "coins": 1, "fruits": 0, "hearts": 0}, _cb(h, "a"))
	adapter.send_fact({"type": "player.fell", "player": 2}, _cb(h, "b"))
	adapter.send_fact({"type": "exit.reached", "player": 2}, _cb(h, "c"))

	_check_eq(client.count("command"), base_commands + 1, "fifo: only the first fact is sent")
	_check_eq(str(client.commands()[-1].get("type", "")), "pickups", "fifo: first fact is pickups")
	_check_eq(adapter.pending_count(), 3, "fifo: pending count includes in-flight and queued")
	_check_eq(adapter.get_pending_types(), ["pickups", "player.fell", "exit.reached"], "fifo: pending order is preserved")
	_check_eq(adapter.is_idle(), false, "fifo: busy while facts are pending")
	_check_eq(adapter.has_pending(), true, "fifo: has_pending is true")

	client.respond(client.last_index("command"), _result(_view("running", 2, _players([1, 2], {1: {"score": 50}}))))
	_check_eq(client.count("command"), base_commands + 2, "fifo: second fact is sent after the first response")
	_check_eq(str(client.commands()[-1].get("type", "")), "player.fell", "fifo: second fact is player.fell")
	_check_eq(adapter.get_pending_types(), ["player.fell", "exit.reached"], "fifo: pending list shrinks from the front")
	_check_eq(_callbacks(h, "a").size(), 1, "fifo: first callback fired once")
	_check(_callbacks(h, "a")[0]["error"].is_empty(), "fifo: first callback has no error")
	_check_eq(int(_callbacks(h, "a")[0]["result"].get("view", {}).get("revision", -1)), 2, "fifo: first callback got its own result")
	_check_eq(log["command_result"].size(), 2, "fifo: command_result for create-ready and pickups (total 2)")

	client.respond(client.last_index("command"), _result(
		_view("running", 3, _players([1, 2], {2: {"lives": 4}})),
		[{"type": "respawn", "player": 2}]))
	_check_eq(client.count("command"), base_commands + 3, "fifo: third fact is sent after the second response")
	_check_eq(str(client.commands()[-1].get("type", "")), "exit.reached", "fifo: third fact is exit.reached")
	_check_eq(adapter.get_pending_types(), ["exit.reached"], "fifo: third fact is the only pending one")
	_check_eq(_callbacks(h, "b").size(), 1, "fifo: second callback fired once")
	_check_eq(int(_callbacks(h, "b")[0]["result"].get("view", {}).get("players", [])[1].get("lives", 0)), 4, "fifo: second callback got 4 lives")
	_check_eq(_callbacks(h, "b")[0]["result"].get("events", []).size(), 1, "fifo: second callback got the respawn event")
	_check_eq(str(_callbacks(h, "b")[0]["result"]["events"][0].get("type", "")), "respawn", "fifo: respawn event type preserved")

	client.respond(client.last_index("command"), _result(
		_view("waiting_level", 4, _players(), {"level": 2, "next_level": 3}),
		[{"type": "load_level", "level": 2}]))
	_check_eq(_callbacks(h, "c").size(), 1, "fifo: third callback fired once")
	_check(_callbacks(h, "c")[0]["error"].is_empty(), "fifo: third callback has no error")
	_check_eq(adapter.get_status(), "waiting_level", "fifo: third result moved to waiting_level")
	_check_eq(int(adapter.get_view().get("level", 0)), 2, "fifo: view carries the new level")
	_check_eq(log["waiting_level"].size(), 1, "fifo: waiting_level emitted once at the transition")
	_check_eq(adapter.pending_count(), 0, "fifo: queue is empty after the transition")
	_check_eq(adapter.is_idle(), true, "fifo: adapter is idle after all facts")
	_check_eq(adapter.is_terminal(), false, "fifo: waiting_level is not terminal")

	# Every sent mutation was sent exactly once, in the exact order.
	_check_eq(client.command_types(), ["level.ready", "pickups", "player.fell", "exit.reached"], "fifo: sent order")
	for t in ["pickups", "player.fell", "exit.reached"]:
		_check_eq(_count_types(client.commands(), t), 1, "fifo: %s sent exactly once (no retry)" % t)
	_check_eq(_count_types(client.commands(), "level.ready"), 1, "fifo: level.ready sent exactly once")


func _test_snapshot_polling() -> void:
	var h := _make_adapter()
	_start_running(h)
	var adapter = h["adapter"]
	var client: FakeRulesClient = h["client"]
	var log: Dictionary = h["log"]
	var snaps0: int = client.count("snapshot")
	var cmds0: int = client.count("command")

	adapter.poll(0.05)
	_check_eq(client.count("snapshot"), snaps0, "poll: no snapshot before the 0.1 s interval")
	adapter.poll(0.05)
	_check_eq(client.count("snapshot"), snaps0 + 1, "poll: one snapshot after 0.1 s")
	var snap_idx: int = client.last_index("snapshot")
	_check_eq(str(client.calls[snap_idx].get("kind", "")), "snapshot", "poll: request kind is snapshot")
	adapter.poll(1.0)
	_check_eq(client.count("snapshot"), snaps0 + 1, "poll: no second snapshot while one is in flight")

	# Snapshot is requested independently of the fact queue: a command is
	# in flight and another one is queued while the snapshot is answered.
	adapter.send_fact({"type": "pickups", "player": 1, "coins": 1}, _cb(h, "p1"))
	adapter.send_fact({"type": "pickups", "player": 2, "coins": 1}, _cb(h, "p2"))
	var inflight_idx: int = client.last_index("command")
	_check_eq(client.count("command"), cmds0 + 1, "poll: only the first fact is in flight during the snapshot")
	client.respond(snap_idx, _result(_view("running", 2)))
	_check_eq(adapter.get_rules_revision(), 2, "poll: snapshot applied while a command is in flight")
	_check_eq(adapter.pending_count(), 2, "poll: snapshot does not disturb the pending facts")
	_check_eq(client.count("command"), cmds0 + 1, "poll: snapshot does not interrupt the in-flight command")
	_check_eq(adapter.is_idle(), false, "poll: still busy with facts")

	adapter.poll(0.1)
	_check_eq(client.count("snapshot"), snaps0 + 2, "poll: next snapshot is scheduled even with facts in flight")
	client.respond(client.last_index("snapshot"), {}, _err("busy", "coop snapshot already queued"))
	_check_eq(log["transport_problem"].size(), 0, "poll: busy snapshot is not reported as a transport problem")
	_check_eq(adapter.is_desynced(), false, "poll: busy snapshot does not desync")
	adapter.poll(0.1)
	_check_eq(client.count("snapshot"), snaps0 + 3, "poll: snapshot is retried after busy")
	client.respond(client.last_index("snapshot"), {}, _err("internal", "boom"))
	_check_eq(log["transport_problem"].size(), 1, "poll: non-busy snapshot error is reported")
	_check_eq(adapter.is_desynced(), false, "poll: snapshot error does not desync")

	# The queued commands continue normally.
	client.respond(inflight_idx, _result(_view("running", 3)))
	_check_eq(client.count("command"), cmds0 + 2, "poll: second command is sent after the first response")
	_check_eq(adapter.is_idle(), false, "poll: one command still in flight")
	client.respond(client.last_index("command"), _result(_view("running", 4)))
	_check_eq(adapter.is_idle(), true, "poll: adapter is idle after all facts")
	_check_eq(_callbacks(h, "p1").size(), 1, "poll: first callback fired")
	_check_eq(_callbacks(h, "p2").size(), 1, "poll: second callback fired")
	_check_eq(int(adapter.get_rules_revision()), 4, "poll: last applied revision is 4")


func _test_successful_fact_events_and_hearts() -> void:
	var h := _make_adapter()
	_start_running(h)
	var adapter = h["adapter"]
	var client: FakeRulesClient = h["client"]
	var log: Dictionary = h["log"]
	var commands_before: int = client.count("command")
	var results_before: int = log["command_result"].size()

	# Pickups with accepted hearts and coins for player 2.
	adapter.send_fact({"type": "pickups", "player": 2, "coins": 1, "fruits": 1, "hearts": 1}, _cb(h, "pick"))
	_check_eq(client.count("command"), commands_before + 1, "pickups: sent once")
	_check_eq(str(client.commands()[-1].get("player", 0)), "2", "pickups: player id preserved in the command")
	client.respond(client.last_index("command"), _result(
		_view("running", 2, _players([1, 2], {2: {"lives": 6, "score": 150}})),
		[], {"coins": 1, "fruits": 1, "hearts": 1}))
	_check_eq(_callbacks(h, "pick").size(), 1, "pickups: callback fired once")
	_check(_callbacks(h, "pick")[0]["error"].is_empty(), "pickups: no error")
	var pick_result: Dictionary = _callbacks(h, "pick")[0]["result"]
	_check_eq(pick_result.get("accepted", {}).get("hearts", -1), 1, "pickups: accepted hearts reach the callback")
	_check_eq(pick_result.get("accepted", {}).get("coins", -1), 1, "pickups: accepted coins reach the callback")
	_check_eq(pick_result.get("accepted", {}).get("fruits", -1), 1, "pickups: accepted fruits reach the callback")
	_check_eq(int(adapter.get_view().get("players", [])[1].get("lives", 0)), 6, "pickups: view has the healed lives")
	_check_eq(int(adapter.get_view().get("players", [])[1].get("score", 0)), 150, "pickups: view has the personal score")
	_check_eq(adapter.get_rules_revision(), 2, "pickups: rules revision updated")
	_check_eq(log["command_result"].size(), results_before + 1, "pickups: command_result emitted once")
	_check_eq(str(log["command_result"][-1].get("view", {}).get("status", "")), "running", "pickups: command_result carries the view")
	_check_eq(int(log["command_result"][-1].get("accepted", {}).get("hearts", -1)), 1, "pickups: command_result carries accepted hearts")

	# Fall: respawn event with player id.
	adapter.send_fact({"type": "player.fell", "player": 2}, _cb(h, "fell"))
	client.respond(client.last_index("command"), _result(
		_view("running", 3, _players([1, 2], {2: {"lives": 5, "score": 150}})),
		[{"type": "respawn", "player": 2}]))
	_check_eq(_callbacks(h, "fell").size(), 1, "fall: callback fired once")
	_check(_callbacks(h, "fell")[0]["error"].is_empty(), "fall: no error")
	var fell_events: Array = _callbacks(h, "fell")[0]["result"].get("events", [])
	_check_eq(fell_events.size(), 1, "fall: one event returned")
	_check_eq(str(fell_events[0].get("type", "")), "respawn", "fall: event type respawn")
	_check_eq(int(fell_events[0].get("player", 0)), 2, "fall: event player is 2")
	_check_eq(int(adapter.get_view().get("players", [])[1].get("lives", 0)), 5, "fall: view has 5 lives")
	_check_eq(int(log["command_result"][-1].get("events", [])[0].get("player", 0)), 2, "fall: command_result carries the event")
	_check_eq(log["match_result"].size(), 0, "fall: a respawn is not a terminal")
	_check_eq(log["waiting_level"].size(), 0, "fall: a respawn is not a level transition")

	# Trimmed hearts: accepted.hearts = 0 at full health still reaches the callback.
	adapter.send_fact({"type": "pickups", "player": 1, "coins": 0, "fruits": 0, "hearts": 2}, _cb(h, "full"))
	client.respond(client.last_index("command"), _result(
		_view("running", 4), [], {"coins": 0, "fruits": 0, "hearts": 0}))
	_check_eq(_callbacks(h, "full").size(), 1, "hearts at full: callback fired")
	_check_eq(_callbacks(h, "full")[0]["result"].get("accepted", {}).get("hearts", -1), 0, "hearts at full: accepted hearts 0")
	_check_eq(log["match_result"].size(), 0, "hearts at full: not terminal")


func _test_terminal_from_command_and_snapshot() -> void:
	# --- terminal in a command response ---
	var h := _make_adapter()
	_start_running(h)
	var adapter = h["adapter"]
	var client: FakeRulesClient = h["client"]
	var log: Dictionary = h["log"]
	adapter.send_fact({"type": "pickups", "player": 1, "coins": 1}, _cb(h, "a"))
	adapter.send_fact({"type": "player.fell", "player": 2}, _cb(h, "b"))
	adapter.send_fact({"type": "exit.reached", "player": 2}, _cb(h, "c"))
	_check_eq(adapter.pending_count(), 3, "terminal: three facts pending")
	var commands_after_send: int = client.count("command")
	var first_idx: int = client.last_index("command")
	client.respond(first_idx, _result(
		_view("game_over", 2, _players(), {"reason": "no_lives"}),
		[{"type": "game_over", "reason": "no_lives"}]))
	_check_eq(log["match_result"].size(), 1, "terminal: match_result emitted exactly once")
	_check_eq(str(log["match_result"][0].get("kind", "")), "game_over", "terminal: kind is game_over")
	_check_eq(str(log["match_result"][0].get("view", {}).get("reason", "")), "no_lives", "terminal: reason is no_lives")
	_check_eq(_callbacks(h, "a").size(), 1, "terminal: the answered fact's callback fired")
	_check(_callbacks(h, "a")[0]["error"].is_empty(), "terminal: the answered fact's callback has no error")
	_check_eq(_callbacks(h, "b").size(), 1, "terminal: queued fact b callback fired")
	_check_eq(str(_callbacks(h, "b")[0]["error"].get("code", "")), "superseded", "terminal: queued fact b got superseded")
	_check_eq(_callbacks(h, "c").size(), 1, "terminal: queued fact c callback fired")
	_check_eq(str(_callbacks(h, "c")[0]["error"].get("code", "")), "superseded", "terminal: queued fact c got superseded")
	_check_eq(adapter.pending_count(), 0, "terminal: queue is cleared")
	_check_eq(adapter.is_idle(), true, "terminal: adapter is idle")
	_check_eq(adapter.is_terminal(), true, "terminal: adapter reports terminal")
	_check_eq(adapter.is_desynced(), false, "terminal: not a desync")
	_check_eq(client.count("command"), commands_after_send, "terminal: no queued command was sent")

	var cmd_count: int = client.count("command")
	var nf := {"called": 0, "error": {}}
	var nf_ok: bool = adapter.send_fact({"type": "pause"}, func(_r: Dictionary, e: Dictionary) -> void:
		nf["called"] += 1
		nf["error"] = e)
	_check_eq(nf_ok, false, "terminal: send_fact returns false after the match ended")
	_check_eq(int(nf["called"]), 1, "terminal: send_fact callback fires after the match ended")
	_check_eq(str(nf["error"].get("code", "")), "superseded", "terminal: post-terminal send_fact error is superseded")
	_check_eq(client.count("command"), cmd_count, "terminal: post-terminal send_fact never reaches the client")
	var snaps_before: int = client.count("snapshot")
	adapter.poll(1.0)
	_check_eq(client.count("snapshot"), snaps_before, "terminal: poll does not send snapshots after the match ended")
	_check_eq(adapter.is_terminal(), true, "terminal: remains terminal")

	# --- terminal discovered through a periodic snapshot ---
	var h2 := _make_adapter()
	_start_running(h2)
	var adapter2 = h2["adapter"]
	var client2: FakeRulesClient = h2["client"]
	var log2: Dictionary = h2["log"]
	adapter2.send_fact({"type": "pickups", "player": 2, "coins": 1}, _cb(h2, "inflight"))
	adapter2.send_fact({"type": "player.fell", "player": 1}, _cb(h2, "queued"))
	var commands2_after_send: int = client2.count("command")
	var inflight_idx: int = client2.last_index("command")
	adapter2.poll(0.1)
	_check_eq(client2.count("snapshot"), 1, "terminal-snapshot: snapshot requested while a fact is in flight")
	client2.respond(client2.last_index("snapshot"), _result(
		_view("game_over", 2, _players(), {"reason": "time_up"})))
	_check_eq(log2["match_result"].size(), 1, "terminal-snapshot: match_result emitted once")
	_check_eq(str(log2["match_result"][0].get("kind", "")), "game_over", "terminal-snapshot: kind game_over")
	_check_eq(_callbacks(h2, "queued").size(), 1, "terminal-snapshot: queued fact callback fired")
	_check_eq(str(_callbacks(h2, "queued")[0]["error"].get("code", "")), "superseded", "terminal-snapshot: queued fact got superseded")
	_check_eq(adapter2.is_terminal(), true, "terminal-snapshot: adapter reports terminal")
	_check_eq(adapter2.is_idle(), false, "terminal-snapshot: in-flight request still pending")
	# The already sent fact answers afterwards; it must not duplicate match_result
	# nor send queued commands.
	client2.respond(inflight_idx, _result(
		_view("game_over", 2, _players(), {"reason": "time_up"}),
		[{"type": "game_over", "reason": "time_up"}]))
	_check_eq(log2["match_result"].size(), 1, "terminal-snapshot: late command response does not duplicate match_result")
	_check_eq(str(log2["match_result"][0].get("view", {}).get("reason", "")), "time_up", "terminal-snapshot: first terminal view kept")
	_check_eq(_callbacks(h2, "inflight").size(), 1, "terminal-snapshot: in-flight callback still called")
	_check_eq(client2.count("command"), commands2_after_send, "terminal-snapshot: no queued command was sent after terminal")
	_check_eq(adapter2.pending_count(), 0, "terminal-snapshot: pending count is 0")

	# --- victory through a command ---
	var h3 := _make_adapter()
	_start_running(h3)
	h3["adapter"].send_fact({"type": "exit.reached", "player": 2}, _cb(h3, "v"))
	h3["client"].respond(h3["client"].last_index("command"), _result(
		_view("victory", 2, _players([1, 2], {2: {"at_exit": true}}), {"next_level": 0}),
		[{"type": "victory"}]))
	_check_eq(h3["log"]["match_result"].size(), 1, "victory: match_result emitted once")
	_check_eq(str(h3["log"]["match_result"][0].get("kind", "")), "victory", "victory: kind is victory")
	_check_eq(h3["adapter"].is_terminal(), true, "victory: adapter reports terminal")
	_check_eq(_callbacks(h3, "v").size(), 1, "victory: callback fired")


func _test_waiting_level_transitions() -> void:
	var h := _make_adapter()
	_start_running(h)
	var adapter = h["adapter"]
	var client: FakeRulesClient = h["client"]
	var log: Dictionary = h["log"]
	var base_commands: int = client.count("command")

	adapter.send_fact({"type": "exit.reached", "player": 1}, _cb(h, "e1"))
	adapter.send_fact({"type": "player.fell", "player": 2}, _cb(h, "queued_old"))
	adapter.send_fact({"type": "exit.reached", "player": 2}, _cb(h, "e2"))
	# Answer the first exit with running (still waiting for the other player).
	client.respond(client.last_index("command"), _result(_view("running", 2, _players([1, 2], {1: {"at_exit": true}}))))
	_check_eq(client.count("command"), base_commands + 2, "waiting: player.fell is sent after exit 1")
	_check_eq(log["waiting_level"].size(), 0, "waiting: no waiting_level while another player is active")
	# Answer the fell: success, then the second exit is sent.
	client.respond(client.last_index("command"), _result(_view("running", 3, _players([1, 2], {1: {"at_exit": true}, 2: {"lives": 4}}))))
	_check_eq(client.count("command"), base_commands + 3, "waiting: exit 2 is sent after player.fell")
	_check_eq(str(client.commands()[-1].get("type", "")), "exit.reached", "waiting: last command is exit.reached")
	# Answer exit 2 with waiting_level: waiting_level emitted once, view is level 2.
	client.respond(client.last_index("command"), _result(
		_view("waiting_level", 4, _players(), {"level": 2, "next_level": 3}),
		[{"type": "player_at_exit", "player": 2}, {"type": "load_level", "level": 2}]))
	_check_eq(log["waiting_level"].size(), 1, "waiting: waiting_level emitted once")
	_check_eq(int(log["waiting_level"][0].get("level", 0)), 2, "waiting: waiting_level carries the next level")
	_check_eq(adapter.get_status(), "waiting_level", "waiting: status waiting_level")
	_check_eq(adapter.pending_count(), 0, "waiting: queue is empty")
	_check_eq(_callbacks(h, "e2").size(), 1, "waiting: exit 2 callback fired")
	_check(_callbacks(h, "e2")[0]["error"].is_empty(), "waiting: exit 2 callback has no error")

	# Old-level facts are refused while waiting_level; level.ready is allowed.
	for fact_type in ["pickups", "player.fell", "exit.reached"]:
		var f := {"called": 0, "error": {}}
		var ok: bool = adapter.send_fact({"type": fact_type, "player": 1}, func(_r: Dictionary, e: Dictionary) -> void:
			f["called"] += 1
			f["error"] = e)
		_check_eq(ok, false, "waiting: %s is refused on the new level before level.ready" % fact_type)
		_check_eq(str(f["error"].get("code", "")), "invalid_state", "waiting: %s error is invalid_state" % fact_type)
	_check_eq(adapter.send_level_ready(_cb(h, "lr2")), true, "waiting: level.ready is allowed")
	_check_eq(str(client.commands()[-1].get("type", "")), "level.ready", "waiting: level.ready sent")
	client.respond(client.last_index("command"), _result(_view("running", 5, _players(), {"level": 2, "next_level": 3})))
	_check_eq(log["waiting_level"].size(), 1, "waiting: running does not re-emit waiting_level")
	_check_eq(adapter.get_status(), "running", "waiting: running again after level.ready")
	adapter.send_fact({"type": "pickups", "player": 1, "coins": 1}, _cb(h, "ok_fact"))
	_check_eq(str(client.commands()[-1].get("type", "")), "pickups", "waiting: facts work again after level.ready")
	client.respond(client.last_index("command"), _result(_view("running", 6, _players([1, 2], {1: {"score": 50}}), {"level": 2, "next_level": 3})))
	_check_eq(_callbacks(h, "ok_fact").size(), 1, "waiting: fact callback fired")
	_check(_callbacks(h, "ok_fact")[0]["error"].is_empty(), "waiting: fact callback has no error")

	# --- waiting_level discovered through a snapshot (race) clears the queue ---
	var h2 := _make_adapter()
	_start_running(h2)
	var adapter2 = h2["adapter"]
	var client2: FakeRulesClient = h2["client"]
	var log2: Dictionary = h2["log"]
	adapter2.send_fact({"type": "pickups", "player": 1, "coins": 1}, _cb(h2, "inflight"))
	adapter2.send_fact({"type": "player.fell", "player": 2}, _cb(h2, "old_fact"))
	var waiting_commands_after_send: int = client2.count("command")
	var inflight_idx: int = client2.last_index("command")
	adapter2.poll(0.1)
	client2.respond(client2.last_index("snapshot"), _result(
		_view("waiting_level", 2, _players(), {"level": 2, "next_level": 3})))
	_check_eq(log2["waiting_level"].size(), 1, "waiting-snapshot: waiting_level emitted once")
	_check_eq(str(_callbacks(h2, "old_fact")[0]["error"].get("code", "")), "superseded", "waiting-snapshot: queued old fact got superseded")
	_check_eq(client2.count("command"), waiting_commands_after_send, "waiting-snapshot: old queued fact was never sent")
	_check_eq(adapter2.pending_count(), 1, "waiting-snapshot: only the in-flight command remains")
	# Answer the in-flight command with the same waiting_level: no duplicate signal.
	client2.respond(inflight_idx, _result(
		_view("waiting_level", 2, _players(), {"level": 2, "next_level": 3}),
		[{"type": "load_level", "level": 2}]))
	_check_eq(log2["waiting_level"].size(), 1, "waiting-snapshot: late command response does not duplicate waiting_level")
	_check_eq(adapter2.pending_count(), 0, "waiting-snapshot: no pending commands")
	# A later periodic snapshot with the same waiting_level view does not re-emit.
	adapter2.poll(0.1)
	client2.respond(client2.last_index("snapshot"), _result(
		_view("waiting_level", 2, _players(), {"level": 2, "next_level": 3})))
	_check_eq(log2["waiting_level"].size(), 1, "waiting-snapshot: repeated waiting_level snapshot is ignored")
	_check_eq(adapter2.is_idle(), true, "waiting-snapshot: adapter idle")
	_check_eq(adapter2.is_terminal(), false, "waiting-snapshot: waiting_level is not terminal")
	_check_eq(log2["match_result"].size(), 0, "waiting-snapshot: no match_result")


func _race_case(c: Dictionary) -> void:
	var h := _make_adapter()
	_start_running(h)
	var adapter = h["adapter"]
	var client: FakeRulesClient = h["client"]
	var log: Dictionary = h["log"]
	var name := str(c.get("name", "race"))
	var cmd: Dictionary = c.get("command", {})
	var cmd_type := str(cmd.get("type", ""))
	var error_code := str(c.get("error_code", "invalid_state"))
	var status := str(c.get("snapshot_status", "running"))
	var snapshot_players: Array = c.get("snapshot_players", _players())
	var snapshot_opts: Dictionary = c.get("snapshot_opts", {})
	var expected_desync := bool(c.get("desync", false))
	var queue_next = c.get("queue_next", null)
	var expect_next_sent := bool(c.get("next_sent", false))

	var cmds_before: int = client.count("command")
	var snaps_before: int = client.count("snapshot")
	_check_eq(adapter.send_fact(cmd.duplicate(true), _cb(h, "rejected")), true, "%s: rejected command is queued" % name)
	if queue_next != null:
		_check_eq(adapter.send_fact(queue_next.duplicate(true), _cb(h, "next")), true, "%s: following command is queued" % name)
	_check_eq(client.count("command"), cmds_before + 1, "%s: only the first command is sent" % name)
	var first_idx: int = client.last_index("command")
	client.respond(first_idx, {}, _err(error_code, "rejected"))
	_check_eq(_callbacks(h, "rejected").size(), 1, "%s: rejected callback fired once" % name)
	_check_eq(str(_callbacks(h, "rejected")[0]["error"].get("code", "")), error_code, "%s: rejected callback got the error" % name)
	_check_eq(log["command_failed"].size(), 1, "%s: command_failed emitted once" % name)
	_check_eq(str(log["command_failed"][0].get("type", "")), cmd_type, "%s: command_failed carries the command type" % name)
	_check_eq(adapter.is_desynced(), false, "%s: not desynced before the snapshot answer" % name)
	_check_eq(client.count("snapshot"), snaps_before + 1, "%s: a fresh snapshot is requested to explain the rejection" % name)
	_check_eq(_count_types(client.commands().slice(cmds_before), cmd_type), 1, "%s: the rejected mutation is NOT retried" % name)
	_check_eq(client.count("command"), cmds_before + 1, "%s: no next command is sent while the race is unresolved" % name)

	# Answer the explanatory snapshot.
	client.respond(client.last_index("snapshot"), _result(_view(status, 2, snapshot_players, snapshot_opts)))

	if expected_desync:
		_check_eq(log["desync"].size(), 1, "%s: desync emitted exactly once" % name)
		_check_eq(adapter.is_desynced(), true, "%s: adapter reports desync" % name)
		_check_eq(adapter.is_terminal(), false, "%s: desync is not a terminal result" % name)
		if queue_next != null:
			_check_eq(_callbacks(h, "next").size(), 1, "%s: queued command callback fired on desync" % name)
			_check_eq(str(_callbacks(h, "next")[0]["error"].get("code", "")), "superseded", "%s: queued command got superseded on desync" % name)
		_check_eq(client.count("command"), cmds_before + 1, "%s: queued command is not sent after desync" % name)
		var nf := {"called": 0, "error": {}}
		var nf_ok: bool = adapter.send_fact({"type": "pause"}, func(_r: Dictionary, e: Dictionary) -> void:
			nf["called"] += 1
			nf["error"] = e)
		_check_eq(nf_ok, false, "%s: send_fact returns false after desync" % name)
		_check_eq(str(nf["error"].get("code", "")), "not_ready", "%s: send_fact error after desync is not_ready" % name)
		_check_eq(client.count("command"), cmds_before + 1, "%s: no new command reaches the client after desync" % name)
		# A second desync-triggering snapshot cannot happen: no more snapshots.
		var snaps_after: int = client.count("snapshot")
		adapter.poll(1.0)
		_check_eq(client.count("snapshot"), snaps_after, "%s: polling stops after desync" % name)
		return

	_check_eq(log["desync"].size(), 0, "%s: explained rejection is not a desync" % name)
	_check_eq(adapter.is_desynced(), false, "%s: adapter is not desynced" % name)
	var expect_match := str(c.get("expect_match", ""))
	if expect_match != "":
		_check_eq(log["match_result"].size(), 1, "%s: match_result emitted once" % name)
		if not log["match_result"].is_empty():
			_check_eq(str(log["match_result"][0].get("kind", "")), expect_match, "%s: match_result kind" % name)
			_check_eq(str(log["match_result"][0].get("view", {}).get("status", "")), status, "%s: match_result view status" % name)
		_check_eq(adapter.is_terminal(), true, "%s: terminal after the result" % name)
	else:
		_check_eq(log["match_result"].size(), 0, "%s: no match_result for a non-terminal race" % name)
	var expect_waiting := bool(c.get("expect_waiting", false))
	if expect_waiting:
		_check_eq(log["waiting_level"].size(), 1, "%s: waiting_level emitted once" % name)
		if not log["waiting_level"].is_empty():
			_check_eq(int(log["waiting_level"][0].get("level", 0)), 2, "%s: waiting_level view is the new level" % name)
	else:
		_check_eq(log["waiting_level"].size(), 0, "%s: no waiting_level for this race" % name)
	_check_eq(log["view_changed"].size() >= 1, true, "%s: snapshot view was applied" % name)
	_check_eq(int(adapter.get_rules_revision()), 2, "%s: rules revision follows the snapshot" % name)
	_check_eq(adapter.get_status(), status, "%s: status follows the snapshot" % name)

	if queue_next != null:
		if expect_next_sent:
			_check_eq(client.count("command"), cmds_before + 2, "%s: queued command continues after the explained race" % name)
			if client.count("command") >= cmds_before + 2:
				_check_eq(str(client.commands()[-1].get("type", "")), str(queue_next.get("type", "")), "%s: the queued command sent is the next one" % name)
			_check_eq(_callbacks(h, "next").size(), 0, "%s: next callback waits for its own response" % name)
		else:
			_check_eq(client.count("command"), cmds_before + 1, "%s: queued command is not sent" % name)
	# The rejected mutation was never re-sent, whatever happened next.
	_check_eq(_count_types(client.commands().slice(cmds_before), cmd_type), 1, "%s: rejected mutation count stays 1" % name)


func _test_invalid_state_race_table() -> void:
	var cases: Array = [
		# --- explained by terminal / level / pause / roster change ---
		{"name": "pickups→game_over", "command": {"type": "pickups", "player": 2, "coins": 1},
			"snapshot_status": "game_over", "snapshot_opts": {"reason": "time_up"},
			"expect_match": "game_over", "queue_next": {"type": "player.fell", "player": 2}},
		{"name": "pickups→victory", "command": {"type": "pickups", "player": 2, "coins": 1},
			"snapshot_status": "victory", "snapshot_opts": {"next_level": 0},
			"expect_match": "victory"},
		{"name": "pickups→waiting_level", "command": {"type": "pickups", "player": 2, "coins": 1},
			"snapshot_status": "waiting_level", "snapshot_opts": {"level": 2, "next_level": 3},
			"expect_waiting": true, "queue_next": {"type": "player.fell", "player": 2}},
		{"name": "pickups→waiting_level (player connected)", "command": {"type": "pickups", "player": 2, "coins": 1},
			"snapshot_status": "waiting_level", "snapshot_opts": {"level": 2, "next_level": 3},
			"expect_waiting": true},
		{"name": "pickups→paused", "command": {"type": "pickups", "player": 2, "coins": 1},
			"snapshot_status": "paused"},
		{"name": "pickups→disconnected player", "command": {"type": "pickups", "player": 2, "coins": 1},
			"snapshot_players": _players([1, 2], {2: {"connected": false}})},
		{"name": "pickups→eliminated player", "command": {"type": "pickups", "player": 2, "coins": 1},
			"snapshot_players": _players([1, 2], {2: {"eliminated": true}})},
		{"name": "pickups→player at exit", "command": {"type": "pickups", "player": 2, "coins": 1},
			"snapshot_players": _players([1, 2], {2: {"at_exit": true}})},
		{"name": "player.fell→disconnected player", "command": {"type": "player.fell", "player": 2},
			"snapshot_players": _players([1, 2], {2: {"connected": false}})},
		{"name": "player.fell→eliminated player", "command": {"type": "player.fell", "player": 2},
			"snapshot_players": _players([1, 2], {2: {"eliminated": true}})},
		{"name": "exit.reached→player at exit", "command": {"type": "exit.reached", "player": 2},
			"snapshot_players": _players([1, 2], {2: {"at_exit": true}})},
		{"name": "exit.reached→victory", "command": {"type": "exit.reached", "player": 2},
			"snapshot_status": "victory", "expect_match": "victory"},
		{"name": "pause→paused", "command": {"type": "pause"},
			"snapshot_status": "paused", "queue_next": {"type": "resume"}, "next_sent": true},
		{"name": "pause→waiting_level", "command": {"type": "pause"},
			"snapshot_status": "waiting_level", "snapshot_opts": {"level": 2, "next_level": 3}, "expect_waiting": true},
		{"name": "pause→game_over", "command": {"type": "pause"},
			"snapshot_status": "game_over", "expect_match": "game_over"},
		{"name": "resume→running", "command": {"type": "resume"},
			"snapshot_status": "running", "queue_next": {"type": "pause"}, "next_sent": true},
		{"name": "resume→waiting_level", "command": {"type": "resume"},
			"snapshot_status": "waiting_level", "snapshot_opts": {"level": 2, "next_level": 3}, "expect_waiting": true},
		{"name": "resume→game_over", "command": {"type": "resume"},
			"snapshot_status": "game_over", "expect_match": "game_over"},
		{"name": "level.ready→running", "command": {"type": "level.ready"},
			"snapshot_status": "running", "queue_next": {"type": "pickups", "player": 1, "coins": 1}, "next_sent": true},
		{"name": "level.ready→paused", "command": {"type": "level.ready"},
			"snapshot_status": "paused"},
		{"name": "player.left→already disconnected", "command": {"type": "player.left", "player": 2},
			"snapshot_players": _players([1, 2], {2: {"connected": false}})},
		{"name": "player.left→game_over", "command": {"type": "player.left", "player": 2},
			"snapshot_status": "game_over", "expect_match": "game_over"},
		{"name": "player.left→victory", "command": {"type": "player.left", "player": 2},
			"snapshot_status": "victory", "expect_match": "victory"},
		# --- NOT explained: the snapshot still shows the state in which the command must be valid ---
		{"name": "pickups→still running", "command": {"type": "pickups", "player": 2, "coins": 1},
			"desync": true, "queue_next": {"type": "player.fell", "player": 2}},
		{"name": "player.fell→still running", "command": {"type": "player.fell", "player": 2},
			"desync": true},
		{"name": "exit.reached→still running", "command": {"type": "exit.reached", "player": 2},
			"desync": true},
		{"name": "pause→still running", "command": {"type": "pause"}, "desync": true},
		{"name": "resume→still paused", "command": {"type": "resume"},
			"snapshot_status": "paused", "desync": true},
		{"name": "level.ready→still waiting_level", "command": {"type": "level.ready"},
			"snapshot_status": "waiting_level", "desync": true},
		{"name": "player.left→connected in running", "command": {"type": "player.left", "player": 2},
			"desync": true, "queue_next": {"type": "pause"}},
		{"name": "player.left→connected in paused", "command": {"type": "player.left", "player": 2},
			"snapshot_status": "paused", "desync": true},
		{"name": "player.left→connected in waiting_level", "command": {"type": "player.left", "player": 2},
			"snapshot_status": "waiting_level", "desync": true},
	]
	for c in cases:
		_race_case(c)


func _test_invalid_params_race() -> void:
	# invalid_params is handled exactly like invalid_state: never retried,
	# resolved through a fresh snapshot; a consistent snapshot means desync.
	_race_case({
		"name": "invalid_params pickups→game_over",
		"command": {"type": "pickups", "player": 2, "coins": 1},
		"error_code": "invalid_params",
		"snapshot_status": "game_over", "snapshot_opts": {"reason": "no_lives"},
		"expect_match": "game_over",
		"queue_next": {"type": "player.fell", "player": 2},
	})
	_race_case({
		"name": "invalid_params player.fell→still running",
		"command": {"type": "player.fell", "player": 2},
		"error_code": "invalid_params",
		"desync": true,
		"queue_next": {"type": "pause"},
	})


func _test_force_terminal_and_close() -> void:
	var h := _make_adapter()
	_start_running(h)
	var adapter = h["adapter"]
	var client: FakeRulesClient = h["client"]
	var log: Dictionary = h["log"]
	adapter.send_fact({"type": "pickups", "player": 1, "coins": 1}, _cb(h, "inflight"))
	adapter.send_fact({"type": "player.fell", "player": 2}, _cb(h, "queued"))
	adapter.force_terminal("cancelled")
	_check_eq(log["match_result"].size(), 1, "force_terminal: match_result emitted once")
	_check_eq(str(log["match_result"][0].get("kind", "")), "cancelled", "force_terminal: kind cancelled")
	_check_eq(str(log["match_result"][0].get("view", {}).get("status", "")), "running", "force_terminal: view is the last known view")
	_check_eq(adapter.is_terminal(), true, "force_terminal: adapter reports terminal")
	_check_eq(_callbacks(h, "queued").size(), 1, "force_terminal: queued callback fired")
	_check_eq(str(_callbacks(h, "queued")[0]["error"].get("code", "")), "superseded", "force_terminal: queued callback got superseded")
	_check_eq(adapter.pending_count(), 1, "force_terminal: only the in-flight command remains")
	adapter.force_terminal("cancelled")
	_check_eq(log["match_result"].size(), 1, "force_terminal: second call does not duplicate match_result")
	var nf := {"called": 0, "error": {}}
	_check_eq(adapter.send_fact({"type": "pause"}, func(_r: Dictionary, e: Dictionary) -> void:
		nf["called"] += 1
		nf["error"] = e), false, "force_terminal: send_fact refused")
	_check_eq(str(nf["error"].get("code", "")), "superseded", "force_terminal: refused fact error superseded")
	# The already sent command still answers; no duplicate terminal signal.
	client.respond(client.last_index("command"), _result(_view("running", 2)))
	_check_eq(log["match_result"].size(), 1, "force_terminal: late response does not duplicate match_result")
	_check_eq(_callbacks(h, "inflight").size(), 1, "force_terminal: in-flight callback fired")
	_check_eq(adapter.pending_count(), 0, "force_terminal: queue empty afterwards")

	# close(): clears queued callbacks as "closed" and calls close_session.
	var h2 := _make_adapter()
	_start_running(h2)
	var adapter2 = h2["adapter"]
	var client2: FakeRulesClient = h2["client"]
	adapter2.send_fact({"type": "pickups", "player": 1, "coins": 1}, _cb(h2, "inflight"))
	adapter2.send_fact({"type": "player.fell", "player": 2}, _cb(h2, "queued"))
	var closes_before: int = client2.count("close")
	adapter2.close(_cb(h2, "closed"))
	_check_eq(client2.count("close"), closes_before + 1, "close: close_session called once")
	_check_eq(_callbacks(h2, "queued").size(), 1, "close: queued callback fired")
	_check_eq(str(_callbacks(h2, "queued")[0]["error"].get("code", "")), "closed", "close: queued callback error is closed")
	_check_eq(adapter2.pending_count(), 1, "close: in-flight command remains pending")
	client2.respond(client2.last_index("close"), {"closed": true})
	_check_eq(_callbacks(h2, "closed").size(), 1, "close: callback fired once")
	_check(_callbacks(h2, "closed")[0]["error"].is_empty(), "close: callback has no error")
	var cf := {"called": 0, "error": {}}
	_check_eq(adapter2.send_fact({"type": "pause"}, func(_r: Dictionary, e: Dictionary) -> void:
		cf["called"] += 1
		cf["error"] = e), false, "close: send_fact refused after close")
	_check_eq(str(cf["error"].get("code", "")), "not_ready", "close: refused fact error is not_ready")


func _test_clear_queue_and_view_copies() -> void:
	var h := _make_adapter()
	_start_running(h)
	var adapter = h["adapter"]
	var client: FakeRulesClient = h["client"]
	adapter.send_fact({"type": "pickups", "player": 1, "coins": 1}, _cb(h, "inflight"))
	adapter.send_fact({"type": "player.fell", "player": 2}, _cb(h, "q1"))
	adapter.send_fact({"type": "exit.reached", "player": 2}, _cb(h, "q2"))
	_check_eq(adapter.pending_count(), 3, "clear_queue: three pending")
	var clear_commands_after_send: int = client.count("command")
	_check_eq(adapter.get_pending_types(), ["pickups", "player.fell", "exit.reached"], "clear_queue: pending types include in-flight first")
	_check_eq(adapter.has_pending(), true, "clear_queue: has_pending true")
	var dropped: int = adapter.clear_queue()
	_check_eq(dropped, 2, "clear_queue: returns the number of dropped queued commands")
	_check_eq(str(_callbacks(h, "q1")[0]["error"].get("code", "")), "superseded", "clear_queue: q1 callback superseded")
	_check_eq(str(_callbacks(h, "q2")[0]["error"].get("code", "")), "superseded", "clear_queue: q2 callback superseded")
	_check_eq(adapter.pending_count(), 1, "clear_queue: in-flight command is never cancelled")
	_check_eq(adapter.get_pending_types(), ["pickups"], "clear_queue: pending types keep the in-flight command")
	_check_eq(client.count("command"), clear_commands_after_send, "clear_queue: no queued command was sent")
	client.respond(client.last_index("command"), _result(_view("running", 2)))
	_check_eq(_callbacks(h, "inflight").size(), 1, "clear_queue: in-flight callback still fired")
	_check_eq(adapter.is_idle(), true, "clear_queue: idle afterwards")

	# get_view returns a copy of the internal view.
	var v: Dictionary = adapter.get_view()
	v["status"] = "hacked"
	(v.get("players", []) as Array)[0]["lives"] = 999
	_check_eq(adapter.get_status(), "running", "get_view: mutating the returned copy does not change the adapter status")
	_check_eq(int(adapter.get_view().get("players", [])[0].get("lives", 0)), 5, "get_view: mutating the returned players does not change the view")


# ---------------------------------------------------------------------------
# SessionClient v3 with a fake supervisor
# ---------------------------------------------------------------------------


func _hellof_result(protocol: int = 3) -> Dictionary:
	return {
		"protocol": protocol,
		"server_version": "0.2.0",
		"methods": ["hello", "ping", "session.create", "session.command", "session.snapshot", "session.close", "coop.create", "coop.command", "coop.snapshot"],
		"content_format": 1,
		"content_fingerprint": "fp-1",
		"app_build_id": "build-1",
	}


func _new_fake_client() -> Dictionary:
	var sup := FakeSupervisor.new()
	var client = SessionClientScript.new()
	root.add_child(client)
	client.setup(sup)
	return {"sup": sup, "client": client}


func _free_fake_client(h: Dictionary) -> void:
	var client = h["client"]
	if client != null and is_instance_valid(client):
		client.shutdown()
		client.queue_free()


func _init_client(h: Dictionary, protocol: int = 3) -> void:
	var client = h["client"]
	var state := {"done": false, "result": {}, "error": {}}
	client.initialize(func(result: Dictionary, error: Dictionary) -> void:
		state["done"] = true
		state["result"] = result
		state["error"] = error)
	_check_eq(bool(state["done"]), false, "client: initialize callback waits for the hello response")
	_check_eq(int(h["sup"].sent.size()), 1, "client: hello is the first request")
	_check_eq(str(h["sup"].sent[0].get("method", "")), "hello", "client: first request method is hello")
	_check_eq(int(h["sup"].sent[0].get("v", 0)), 3, "client: request envelope v == 3")
	h["sup"].reply(0, _hellof_result(protocol))
	h["last_init"] = state


func _test_session_client_handshake_and_coop() -> void:
	var h := _new_fake_client()
	var sup: FakeSupervisor = h["sup"]
	var client = h["client"]
	var signals := {"transport_failed": [], "view_received": [], "command_rejected": []}
	client.transport_failed.connect(func(m: String) -> void: signals["transport_failed"].append(m))
	client.view_received.connect(func(v: Dictionary) -> void: signals["view_received"].append(v))
	client.command_rejected.connect(func(t: String, e: Dictionary) -> void: signals["command_rejected"].append({"type": t, "error": e}))

	_init_client(h, 3)
	var init_state: Dictionary = h["last_init"]
	_check_eq(bool(init_state["done"]), true, "client: initialize callback fired")
	_check(bool(init_state["error"].is_empty()), "client: initialize callback has no error")
	_check_eq(int(init_state["result"].get("protocol", 0)), 3, "client: hello result protocol is 3")
	_check_eq(str(init_state["result"].get("content_fingerprint", "")), "fp-1", "client: hello result exposes content_fingerprint")
	_check_eq(str(init_state["result"].get("app_build_id", "")), "build-1", "client: hello result exposes app_build_id")
	_check_eq(client.content_fingerprint(), "fp-1", "client: content_fingerprint() getter")
	_check_eq(client.app_build_id(), "build-1", "client: app_build_id() getter")
	_check_eq(client.is_initialized(), true, "client: initialized after hello v2")
	_check_eq(int(sup.start_calls), 1, "client: supervisor started once")

	# create_coop
	var create_state := {"done": false, "result": {}, "error": {}}
	client.create_coop(true, [1, 2], func(result: Dictionary, error: Dictionary) -> void:
		create_state["done"] = true
		create_state["result"] = result
		create_state["error"] = error)
	_check_eq(sup.sent.size(), 2, "client: create_coop sends coop.create immediately")
	var create_req: Dictionary = sup.sent[1]
	_check_eq(str(create_req.get("method", "")), "coop.create", "client: create_coop method")
	_check_eq(int(create_req.get("v", 0)), 3, "client: coop.create envelope v == 3")
	var create_params: Dictionary = create_req.get("params", {})
	_check_eq(bool(create_params.get("timer_enabled", false)), true, "client: create_coop timer_enabled param")
	var ids: Array = create_params.get("player_ids", [])
	_check_eq(ids.size(), 2, "client: create_coop player_ids length")
	if ids.size() == 2:
		_check_eq(int(ids[0]), 1, "client: create_coop player_ids[0]")
		_check_eq(int(ids[1]), 2, "client: create_coop player_ids[1]")
	sup.reply(1, {
		"session_id": "coop-3",
		"view": _view("waiting_level", 0),
		"events": [],
	})
	_check_eq(bool(create_state["done"]), true, "client: create_coop callback fired")
	_check(bool(create_state["error"].is_empty()), "client: create_coop callback has no error")
	_check_eq(client.has_session(), true, "client: has_session after create_coop")
	_check_eq(client.current_session_id(), "coop-3", "client: current_session_id is coop-3")
	_check_eq(signals["view_received"].size(), 1, "client: view_received emitted for create_coop")

	# Coop command: seq starts at 1, session_id is attached.
	client.send_coop_command({"type": "pause"})
	_check_eq(sup.sent.size(), 3, "client: first coop command is sent immediately")
	var c1: Dictionary = sup.sent[2]
	_check_eq(str(c1.get("method", "")), "coop.command", "client: coop command method")
	var c1p: Dictionary = c1.get("params", {})
	_check_eq(str(c1p.get("session_id", "")), "coop-3", "client: coop command carries session_id")
	_check_eq(int(c1p.get("seq", 0)), 1, "client: first coop command seq == 1")
	_check_eq(str(c1p.get("command", {}).get("type", "")), "pause", "client: coop command type preserved")
	_check_eq(client.is_idle(), false, "client: busy after first coop command")
	sup.reply(2, _result(_view("paused", 2)))
	_check_eq(client.is_idle(), true, "client: idle after the command response")
	_check_eq(signals["view_received"].size(), 2, "client: view_received for coop command")
	_free_fake_client(h)
	await process_frame


func _test_session_client_priority_queue() -> void:
	var h := _new_fake_client()
	var sup: FakeSupervisor = h["sup"]
	var client = h["client"]
	_init_client(h, 3)
	var create_state := {"done": false}
	client.create_coop(false, [1, 2], func(_r: Dictionary, _e: Dictionary) -> void: create_state["done"] = true)
	sup.reply(1, {"session_id": "coop-3", "view": _view("waiting_level", 0), "events": []})
	_check_eq(bool(create_state["done"]), true, "priority: coop session created")
	_check_eq(sup.sent.size(), 2, "priority: two requests so far (hello, coop.create)")

	# In-flight pause, then queued resume, queued snapshot, queued level.ready.
	var pause_cb := {"called": 0, "result": {}, "error": {}}
	var resume_cb := {"called": 0, "result": {}, "error": {}}
	var snap_cb := {"called": 0, "result": {}, "error": {}}
	var lr_cb := {"called": 0, "result": {}, "error": {}}
	client.send_coop_command({"type": "pause"}, func(r: Dictionary, e: Dictionary) -> void:
		pause_cb["called"] += 1
		pause_cb["result"] = r
		pause_cb["error"] = e)
	client.send_coop_command({"type": "resume"}, func(r: Dictionary, e: Dictionary) -> void:
		resume_cb["called"] += 1
		resume_cb["result"] = r
		resume_cb["error"] = e)
	client.send_coop_snapshot(func(r: Dictionary, e: Dictionary) -> void:
		snap_cb["called"] += 1
		snap_cb["result"] = r
		snap_cb["error"] = e)
	client.send_coop_command({"type": "level.ready"}, func(r: Dictionary, e: Dictionary) -> void:
		lr_cb["called"] += 1
		lr_cb["result"] = r
		lr_cb["error"] = e)
	_check_eq(sup.sent.size(), 3, "priority: only pause is sent (one request in flight)")
	_check_eq(str(sup.sent[2].get("method", "")), "coop.command", "priority: in-flight request is coop.command")
	_check_eq(int(sup.sent[2].get("params", {}).get("seq", 0)), 1, "priority: pause has seq 1")
	_check_eq(int(pause_cb["called"]), 0, "priority: pause callback waits for its response")

	# Answer pause: the queued snapshot must jump ahead of resume and level.ready.
	sup.reply(2, _result(_view("paused", 2)))
	_check_eq(int(pause_cb["called"]), 1, "priority: pause callback fired")
	_check_eq(sup.sent.size(), 4, "priority: exactly one more request sent after pause response")
	_check_eq(str(sup.sent[3].get("method", "")), "coop.snapshot", "priority: queued coop.snapshot is sent before queued mutations")
	_check_eq(str(sup.sent[3].get("params", {}).get("session_id", "")), "coop-3", "priority: snapshot carries the coop session id")
	_check_eq(int(resume_cb["called"]), 0, "priority: resume still waiting after pause response")
	_check_eq(int(lr_cb["called"]), 0, "priority: level.ready still waiting after pause response")
	_check_eq(int(snap_cb["called"]), 0, "priority: snapshot callback waits for its response")

	# Answer the snapshot: resume (seq 2) is next, then level.ready (seq 3).
	sup.reply(3, {"view": _view("paused", 2)})
	_check_eq(int(snap_cb["called"]), 1, "priority: snapshot callback fired")
	_check(snap_cb["error"].is_empty(), "priority: snapshot callback has no error")
	_check_eq(sup.sent.size(), 5, "priority: one request after the snapshot response")
	_check_eq(str(sup.sent[4].get("method", "")), "coop.command", "priority: queued resume is sent after the snapshot")
	var resume_params: Dictionary = sup.sent[4].get("params", {})
	_check_eq(int(resume_params.get("seq", 0)), 2, "priority: resume has seq 2")
	_check_eq(str(resume_params.get("command", {}).get("type", "")), "resume", "priority: seq 2 is the resume command")
	_check_eq(str(resume_params.get("session_id", "")), "coop-3", "priority: resume carries the coop session id")
	# Answer resume: level.ready (seq 3) is next.
	sup.reply(4, _result(_view("running", 3)))
	_check_eq(int(resume_cb["called"]), 1, "priority: resume callback fired")
	_check_eq(sup.sent.size(), 6, "priority: one request after the resume response")
	var lr_params: Dictionary = sup.sent[5].get("params", {})
	_check_eq(str(sup.sent[5].get("method", "")), "coop.command", "priority: level.ready method")
	_check_eq(int(lr_params.get("seq", 0)), 3, "priority: level.ready has seq 3")
	_check_eq(str(lr_params.get("command", {}).get("type", "")), "level.ready", "priority: seq 3 is level.ready")
	sup.reply(5, _result(_view("running", 4)))
	_check_eq(int(lr_cb["called"]), 1, "priority: level.ready callback fired")
	_check_eq(client.is_idle(), true, "priority: queue is empty and nothing is in flight")
	# Seq grew monotonically 1,2,3 across the coop commands.
	var seqs: Array = []
	for s in sup.sent:
		if str(s.get("method", "")) == "coop.command":
			seqs.append(int(s.get("params", {}).get("seq", 0)))
	_check_eq(seqs, [1, 2, 3], "priority: coop.command seq values grow monotonically 1,2,3")
	# The snapshot did not carry a seq and did not consume one.
	for s in sup.sent:
		if str(s.get("method", "")) == "coop.snapshot":
			_check_eq(s.get("params", {}).has("seq"), false, "priority: coop.snapshot has no seq")
	_free_fake_client(h)
	await process_frame


func _test_session_client_busy_and_errors() -> void:
	var h := _new_fake_client()
	var sup: FakeSupervisor = h["sup"]
	var client = h["client"]
	var signals := {"command_rejected": [], "transport_failed": []}
	client.command_rejected.connect(func(t: String, e: Dictionary) -> void:
		signals["command_rejected"].append({"type": t, "error": e}))
	client.transport_failed.connect(func(m: String) -> void: signals["transport_failed"].append(m))
	_init_client(h, 3)
	client.create_coop(false, [1, 2])
	sup.reply(1, {"session_id": "coop-3", "view": _view("waiting_level", 0), "events": []})
	_check_eq(sup.sent.size(), 2, "busy: two requests so far")

	# In-flight pause; two snapshot requests while one snapshot is queued.
	client.send_coop_command({"type": "pause"})
	_check_eq(sup.sent.size(), 3, "busy: pause is in flight")
	var snap_a := {"called": 0, "error": {}}
	var snap_b := {"called": 0, "error": {}}
	client.send_coop_snapshot(func(_r: Dictionary, e: Dictionary) -> void:
		snap_a["called"] += 1
		snap_a["error"] = e)
	client.send_coop_snapshot(func(_r: Dictionary, e: Dictionary) -> void:
		snap_b["called"] += 1
		snap_b["error"] = e)
	_check_eq(int(snap_a["called"]), 0, "busy: first snapshot waits in the queue")
	_check_eq(int(snap_b["called"]), 1, "busy: second snapshot call is answered immediately")
	_check_eq(str(snap_b["error"].get("code", "")), "busy", "busy: second snapshot gets code busy")
	_check_eq(sup.sent.size(), 3, "busy: busy snapshot adds no request")
	sup.reply(2, _result(_view("paused", 2)))
	_check_eq(sup.sent.size(), 4, "busy: queued snapshot is sent after the pause response")
	_check_eq(str(sup.sent[3].get("method", "")), "coop.snapshot", "busy: the one queued snapshot is coop.snapshot")
	_check_eq(int(snap_a["called"]), 0, "busy: first snapshot callback waits for its response")
	# While that snapshot is in flight, another snapshot call is queued (not
	# busy: the queue has no snapshot, only the in-flight request is one).
	var snap_c := {"called": 0, "error": {}, "result": {}}
	client.send_coop_snapshot(func(r: Dictionary, e: Dictionary) -> void:
		snap_c["called"] += 1
		snap_c["result"] = r
		snap_c["error"] = e)
	_check_eq(int(snap_c["called"]), 0, "in-flight snapshot: second snapshot call waits in the queue")
	_check_eq(sup.sent.size(), 4, "in-flight snapshot: queued snapshot adds no request yet")
	sup.reply(3, {"view": _view("paused", 2)})
	_check_eq(int(snap_a["called"]), 1, "busy: first snapshot callback fired")
	_check(snap_a["error"].is_empty(), "busy: first snapshot callback has no error")
	_check_eq(sup.sent.size(), 5, "in-flight snapshot: queued snapshot is sent right after the response")
	_check_eq(str(sup.sent[4].get("method", "")), "coop.snapshot", "in-flight snapshot: next request is coop.snapshot")
	_check_eq(int(snap_c["called"]), 0, "in-flight snapshot: queued snapshot callback waits for its own response")
	sup.reply(4, {"view": _view("paused", 2)})
	_check_eq(int(snap_c["called"]), 1, "in-flight snapshot: queued snapshot callback fired")
	_check(snap_c["error"].is_empty(), "in-flight snapshot: queued snapshot has no error")
	_check_eq(str(snap_c["result"].get("view", {}).get("status", "")), "paused", "in-flight snapshot: queued snapshot got its own result")
	_check_eq(client.is_idle(), true, "busy: idle after the snapshot responses")

	# Error path: rejected command emits command_rejected and the queue continues.
	var err_cb := {"called": 0, "error": {}}
	var next_cb := {"called": 0, "error": {}}
	client.send_coop_command({"type": "pause"}, func(_r: Dictionary, e: Dictionary) -> void:
		err_cb["called"] += 1
		err_cb["error"] = e)
	client.send_coop_command({"type": "resume"}, func(r: Dictionary, e: Dictionary) -> void:
		next_cb["called"] += 1
		next_cb["error"] = e)
	_check_eq(sup.sent.size(), 6, "error: pause is sent immediately")
	_check_eq(int(sup.sent[5].get("params", {}).get("seq", 0)), 2, "error: seq continues after the snapshots (2)")
	sup.reply(5, {}, false, {"code": "invalid_state", "message": "pause not allowed"})
	_check_eq(int(err_cb["called"]), 1, "error: rejected command callback fired")
	_check_eq(str(err_cb["error"].get("code", "")), "invalid_state", "error: rejected callback got the error")
	_check_eq(signals["command_rejected"].size(), 1, "error: command_rejected signal emitted once")
	if not signals["command_rejected"].is_empty():
		_check_eq(str(signals["command_rejected"][0].get("type", "")), "coop.pause", "error: command_rejected type is coop.pause")
		_check_eq(str(signals["command_rejected"][0].get("error", {}).get("code", "")), "invalid_state", "error: command_rejected error code")
	_check_eq(sup.sent.size(), 7, "error: queue continues after the rejected command")
	_check_eq(str(sup.sent[6].get("method", "")), "coop.command", "error: next request is coop.command")
	_check_eq(str(sup.sent[6].get("params", {}).get("command", {}).get("type", "")), "resume", "error: next queued command is resume")
	_check_eq(int(sup.sent[6].get("params", {}).get("seq", 0)), 3, "error: next command gets seq 3")
	sup.reply(6, _result(_view("running", 3)))
	_check_eq(int(next_cb["called"]), 1, "error: queued command callback fired")
	_check(next_cb["error"].is_empty(), "error: queued command succeeded")
	_check_eq(client.is_idle(), true, "error: idle afterwards")
	_check_eq(signals["transport_failed"].size(), 0, "error: command error is not a transport failure")
	_free_fake_client(h)
	await process_frame


func _test_session_client_create_coop_drops_queue() -> void:
	var h := _new_fake_client()
	var sup: FakeSupervisor = h["sup"]
	var client = h["client"]
	_init_client(h, 3)
	client.create_coop(false, [1, 2])
	sup.reply(1, {"session_id": "coop-3", "view": _view("waiting_level", 0), "events": []})
	# In-flight command + queued coop command.
	client.send_coop_command({"type": "pause"})
	var queued_cb := {"called": 0, "error": {}}
	client.send_coop_command({"type": "resume"}, func(_r: Dictionary, e: Dictionary) -> void:
		queued_cb["called"] += 1
		queued_cb["error"] = e)
	_check_eq(sup.sent.size(), 3, "create_coop: pause in flight, resume queued")
	var new_create := {"called": 0, "error": {}, "result": {}}
	client.create_coop(true, [1, 2, 3], func(r: Dictionary, e: Dictionary) -> void:
		new_create["called"] += 1
		new_create["result"] = r
		new_create["error"] = e)
	_check_eq(int(queued_cb["called"]), 1, "create_coop: queued coop command callback is called immediately")
	_check_eq(str(queued_cb["error"].get("code", "")), "superseded", "create_coop: queued coop command gets superseded")
	_check_eq(int(new_create["called"]), 0, "create_coop: new create waits behind the in-flight pause")
	_check_eq(sup.sent.size(), 3, "create_coop: dropping queued commands sends nothing yet")
	# Answer the in-flight pause: the next request must be the new coop.create.
	sup.reply(2, _result(_view("paused", 2)))
	_check_eq(sup.sent.size(), 4, "create_coop: coop.create is sent after the in-flight response")
	_check_eq(str(sup.sent[3].get("method", "")), "coop.create", "create_coop: next method is coop.create")
	var params: Dictionary = sup.sent[3].get("params", {})
	_check_eq(bool(params.get("timer_enabled", false)), true, "create_coop: timer_enabled forwarded")
	_check_eq(params.get("player_ids", []).size(), 3, "create_coop: player_ids forwarded")
	sup.reply(3, {"session_id": "coop-5", "view": _view("waiting_level", 0), "events": []})
	_check_eq(int(new_create["called"]), 1, "create_coop: new create callback fired")
	_check(new_create["error"].is_empty(), "create_coop: new create has no error")
	_check_eq(client.current_session_id(), "coop-5", "create_coop: session id replaced")
	# The new session starts its own seq at 1.
	client.send_coop_command({"type": "level.ready"})
	_check_eq(sup.sent.size(), 5, "create_coop: first command of the new session is sent")
	_check_eq(int(sup.sent[4].get("params", {}).get("seq", 0)), 1, "create_coop: new session restarts seq at 1")
	_check_eq(str(sup.sent[4].get("params", {}).get("session_id", "")), "coop-5", "create_coop: new command uses the new session id")
	sup.reply(4, _result(_view("running", 1)))
	# close_session works for the coop session.
	var close_cb := {"called": 0, "error": {}, "result": {}}
	client.close_session(func(r: Dictionary, e: Dictionary) -> void:
		close_cb["called"] += 1
		close_cb["result"] = r
		close_cb["error"] = e)
	_check_eq(sup.sent.size(), 6, "close: session.close sent immediately")
	_check_eq(str(sup.sent[5].get("method", "")), "session.close", "close: method session.close")
	_check_eq(str(sup.sent[5].get("params", {}).get("session_id", "")), "coop-5", "close: carries the coop session id")
	sup.reply(5, {"closed": true})
	_check_eq(int(close_cb["called"]), 1, "close: callback fired")
	_check(close_cb["error"].is_empty(), "close: callback has no error")
	_check_eq(client.has_session(), false, "close: has_session false after close")
	_free_fake_client(h)
	await process_frame


func _test_session_client_hello_mismatch() -> void:
	var h := _new_fake_client()
	var sup: FakeSupervisor = h["sup"]
	var client = h["client"]
	var failed_signals: Array = []
	client.transport_failed.connect(func(m: String) -> void: failed_signals.append(m))
	_init_client(h, 1)
	var init_state: Dictionary = h["last_init"]
	_check_eq(bool(init_state["done"]), true, "hello mismatch: initialize callback fired")
	_check_eq(str(init_state["error"].get("code", "")), "transport", "hello mismatch: callback error code transport")
	_check_eq(failed_signals.size(), 1, "hello mismatch: transport_failed emitted once")
	if not failed_signals.is_empty():
		_check(str(failed_signals[0]).find("unsupported protocol version") >= 0, "hello mismatch: transport_failed message mentions the protocol")
	_check_eq(client.is_initialized(), false, "hello mismatch: client is not initialized")
	_check_eq(client.has_session(), false, "hello mismatch: no session")
	_check_eq(int(sup.stop_calls) >= 1, true, "hello mismatch: supervisor is stopped")
	# A queued create after the failure is answered with a transport error.
	var c_cb := {"called": 0, "error": {}}
	client.create_coop(false, [1, 2], func(_r: Dictionary, e: Dictionary) -> void:
		c_cb["called"] += 1
		c_cb["error"] = e)
	_check_eq(int(c_cb["called"]), 1, "hello mismatch: create after failure calls back")
	_check_eq(str(c_cb["error"].get("code", "")), "transport", "hello mismatch: create after failure error transport")
	_free_fake_client(h)
	await process_frame


# ---------------------------------------------------------------------------
# Real sidecar integration (coop.* v2)
# ---------------------------------------------------------------------------


func _wait_until(predicate: Callable, timeout_s: float = 5.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while true:
		if predicate.call():
			return true
		if Time.get_ticks_msec() >= deadline:
			return false
		await process_frame
	return false


func _request(starter: Callable, timeout_s: float = 6.0) -> Array:
	var state := {"done": false, "result": {}, "error": {}}
	var cb := func(result: Dictionary, error: Dictionary) -> void:
		state["done"] = true
		state["result"] = result
		state["error"] = error
	starter.call(cb)
	if not state["done"]:
		await _wait_until(func() -> bool: return bool(state["done"]), timeout_s)
	if not state["done"]:
		return [{}, {"code": "test_timeout", "message": "callback was not called"}]
	return [state["result"], state["error"]]


func _test_real_sidecar_coop() -> void:
	var sup = ProcessSupervisorScript.new()
	sup.name = "RulesChecksSupervisor"
	root.add_child(sup)
	var client = SessionClientScript.new()
	client.name = "RulesChecksClient"
	root.add_child(client)
	client.setup(sup)

	var init_res: Array = await _request(client.initialize, 8.0)
	_check(init_res[1].is_empty(), "real: initialize succeeds against sonya-server v3 (%s)" % str(init_res[1]))
	if not init_res[1].is_empty():
		client.shutdown()
		client.queue_free()
		sup.queue_free()
		await process_frame
		return
	_check_eq(int(init_res[0].get("protocol", 0)), 3, "real: hello reports protocol 3")
	_check(client.content_fingerprint() != "", "real: hello carries content_fingerprint")
	_check(client.app_build_id() != "", "real: hello carries app_build_id")

	var create_res: Array = await _request(func(cb: Callable) -> void: client.create_coop(false, [1, 2], cb), 6.0)
	_check(create_res[1].is_empty(), "real: coop.create succeeds (%s)" % str(create_res[1]))
	var view: Dictionary = create_res[0].get("view", {}) if typeof(create_res[0]) == TYPE_DICTIONARY else {}
	_check_eq(str(view.get("status", "")), "waiting_level", "real: coop.create starts in waiting_level")
	_check_eq(int(view.get("level", 0)), 1, "real: coop.create starts on level 1")
	_check_eq(view.get("players", []).size(), 2, "real: coop.create returns both players")
	if not create_res[1].is_empty():
		client.shutdown()
		client.queue_free()
		sup.queue_free()
		await process_frame
		return

	var ready_res: Array = await _request(func(cb: Callable) -> void: client.send_coop_command({"type": "level.ready"}, cb), 6.0)
	_check(ready_res[1].is_empty(), "real: level.ready succeeds (%s)" % str(ready_res[1]))
	_check_eq(str(ready_res[0].get("view", {}).get("status", "")), "running", "real: level.ready switches to running")

	var pick_res: Array = await _request(func(cb: Callable) -> void:
		client.send_coop_command({"type": "pickups", "player": 1, "coins": 2, "fruits": 1, "hearts": 0}, cb), 6.0)
	_check(pick_res[1].is_empty(), "real: pickups succeeds (%s)" % str(pick_res[1]))
	var pv: Dictionary = pick_res[0].get("view", {}) if typeof(pick_res[0]) == TYPE_DICTIONARY else {}
	_check_eq(int(pv.get("coins", {}).get("collected", -1)), 2, "real: coins.collected == 2")
	_check_eq(int(pv.get("fruits", {}).get("collected", -1)), 1, "real: fruits.collected == 1")
	_check_eq(int(pv.get("players", [])[0].get("score", -1)), 200, "real: player 1 score == 200")
	_check_eq(int(pv.get("players", [])[1].get("score", -1)), 0, "real: player 2 score is isolated")

	var snap_res: Array = await _request(func(cb: Callable) -> void: client.send_coop_snapshot(cb), 6.0)
	_check(snap_res[1].is_empty(), "real: coop.snapshot succeeds (%s)" % str(snap_res[1]))
	_check_eq(str(snap_res[0].get("view", {}).get("status", "")), "running", "real: coop.snapshot reports running")
	_check_eq(int(snap_res[0].get("view", {}).get("coins", {}).get("collected", -1)), 2, "real: coop.snapshot reflects the pickups")

	var fell_res: Array = await _request(func(cb: Callable) -> void: client.send_coop_command({"type": "player.fell", "player": 2}, cb), 6.0)
	_check(fell_res[1].is_empty(), "real: player.fell succeeds (%s)" % str(fell_res[1]))
	var fv: Dictionary = fell_res[0].get("view", {}) if typeof(fell_res[0]) == TYPE_DICTIONARY else {}
	_check_eq(int(fv.get("players", [])[1].get("lives", -1)), 4, "real: player 2 lost exactly one life")
	var fevents: Array = fell_res[0].get("events", []) if typeof(fell_res[0]) == TYPE_DICTIONARY else []
	_check_eq(fevents.size(), 1, "real: player.fell returns one event")
	if not fevents.is_empty():
		_check_eq(str(fevents[0].get("type", "")), "respawn", "real: fall event is respawn")
		_check_eq(int(fevents[0].get("player", 0)), 2, "real: fall event carries player 2")

	var exit1: Array = await _request(func(cb: Callable) -> void: client.send_coop_command({"type": "exit.reached", "player": 1}, cb), 6.0)
	_check(exit1[1].is_empty(), "real: first exit succeeds (%s)" % str(exit1[1]))
	_check_eq(str(exit1[0].get("view", {}).get("status", "")), "running", "real: first exit does not transition while player 2 plays")
	var exit2: Array = await _request(func(cb: Callable) -> void: client.send_coop_command({"type": "exit.reached", "player": 2}, cb), 6.0)
	_check(exit2[1].is_empty(), "real: second exit succeeds (%s)" % str(exit2[1]))
	var ev: Dictionary = exit2[0].get("view", {}) if typeof(exit2[0]) == TYPE_DICTIONARY else {}
	_check_eq(str(ev.get("status", "")), "waiting_level", "real: both at exit -> waiting_level")
	_check_eq(int(ev.get("level", 0)), 2, "real: next level is 2")
	_check_eq(int(ev.get("players", [])[0].get("score", -1)), 200, "real: score survives the transition")
	_check_eq(int(ev.get("players", [])[1].get("lives", -1)), 5, "real: lives reset on the next level")

	var close_res: Array = await _request(func(cb: Callable) -> void: client.close_session(cb), 6.0)
	_check(close_res[1].is_empty(), "real: session.close succeeds (%s)" % str(close_res[1]))
	_check_eq(client.has_session(), false, "real: session is closed")

	client.shutdown()
	await process_frame
	client.queue_free()
	sup.queue_free()
	await process_frame
	await process_frame
