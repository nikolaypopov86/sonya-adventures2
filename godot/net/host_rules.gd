extends RefCounted
## HostRulesAdapter: the single ordered channel between the LAN host world and
## the host's own Go sidecar cooperative session (coop.* protocol v3).
##
## Rules of the adapter (plan-multiplayer §5.1):
##  * Every mutation (facts, pause/resume, level.ready, player.left) goes
##    through one FIFO queue; exactly one mutation is in flight at a time and a
##    mutation is never re-sent automatically.
##  * coop.snapshot is polled at ~10 Hz independently of the queue. It is sent
##    through SessionClient.send_coop_snapshot(), which gives the read-only
##    request priority over queued mutations after the in-flight request
##    completes (it never interrupts an in-flight request).
##  * After EVERY Go response (command or snapshot) the CoopView is inspected:
##    terminal status stops fact generation and clears the old queue;
##    waiting_level clears old-level facts and signals the next barrier;
##    paused/running/composition changes simply update the view.
##  * If a sent fact is rejected with invalid_state/invalid_params the mutation
##    is NOT retried: a fresh snapshot is requested. If the snapshot explains
##    the rejection (terminal, level transition, pause, roster change) the
##    normal result is applied; otherwise it is a real desync and the adapter
##    emits desync(), which makes the host abort the match for everyone.
##
## The adapter has no knowledge of world geometry, network players or screens.
## It only translates CoopView/events into signals for NetworkFlow.

signal view_changed(view: Dictionary)
signal command_result(result: Dictionary)   # successful mutation response (view + events + accepted)
signal waiting_level(view: Dictionary)      # entering waiting_level after exit (next barrier)
signal match_result(kind: String, view: Dictionary)  # kind = "victory" | "game_over"
signal desync(message: String)
signal command_failed(command_type: String, error: Dictionary)
signal transport_problem(message: String)

const SNAPSHOT_INTERVAL := 0.1
const FACT_COMMANDS := ["pickups", "player.fell", "exit.reached"]

var _client = null            # SessionClient
var _queue: Array = []        # FIFO of {command, callback}
var _inflight: Dictionary = {}
var _view: Dictionary = {}
var _last_status := ""
var _waiting_notified_revision := -1
var _terminal_notified := false
var _snapshot_accum := 0.0
var _snapshot_pending := false
var _snapshot_interval := SNAPSHOT_INTERVAL
var _race: Dictionary = {}    # pending rejection explanation: {command, error, callback}
var _started := false
var _closed := false
var _desynced := false
var _last_callback_error: Dictionary = {}


func setup(session_client, snapshot_interval: float = SNAPSHOT_INTERVAL) -> void:
	_client = session_client
	_snapshot_interval = snapshot_interval if snapshot_interval > 0.0 else SNAPSHOT_INTERVAL


func start(timer_enabled: bool, player_ids: Array, callback: Callable = Callable()) -> void:
	if _client == null:
		_callback(callback, {}, {"code": "transport", "message": "rules client is not configured"})
		return
	_queue.clear()
	_inflight = {}
	_view = {}
	_last_status = ""
	_waiting_notified_revision = -1
	_terminal_notified = false
	_race = {}
	_desynced = false
	_closed = false
	_snapshot_accum = 0.0
	_snapshot_pending = false
	_client.create_coop(timer_enabled, player_ids, func(result: Dictionary, error: Dictionary) -> void:
		if not error.is_empty():
			_callback(callback, {}, error)
			return
		_started = true
		_apply_result(result, false)
		_callback(callback, result, {})
	)


func send_fact(command: Dictionary, callback: Callable = Callable()) -> bool:
	if _client == null or _closed or _desynced or not _started:
		_callback(callback, {}, {"code": "not_ready", "message": "rules adapter is not ready"})
		return false
	var ctype := str(command.get("type", ""))
	if ctype == "":
		_callback(callback, {}, {"code": "bad_request", "message": "command type is required"})
		return false
	if _terminal_notified:
		_callback(callback, {}, {"code": "superseded", "message": "match is over"})
		return false
	if str(_view.get("status", "")) == "waiting_level" and FACT_COMMANDS.has(ctype):
		_callback(callback, {}, {"code": "invalid_state", "message": "level is not running"})
		return false
	_queue.append({"command": command.duplicate(true), "callback": callback})
	_send_next()
	return true


## Convenience wrappers for the host flow.
func send_pause(callback: Callable = Callable()) -> bool:
	return send_fact({"type": "pause"}, callback)


func send_resume(callback: Callable = Callable()) -> bool:
	return send_fact({"type": "resume"}, callback)


func send_level_ready(callback: Callable = Callable()) -> bool:
	return send_fact({"type": "level.ready"}, callback)


func send_player_left(player_id: int, callback: Callable = Callable()) -> bool:
	return send_fact({"type": "player.left", "player": player_id}, callback)


func poll(delta: float) -> void:
	if _client == null or _closed or not _started or _desynced or _terminal_notified:
		return
	_snapshot_accum += delta
	if _snapshot_pending or _snapshot_accum < _snapshot_interval:
		return
	_snapshot_accum = 0.0
	_snapshot_pending = true
	_client.send_coop_snapshot(_on_snapshot_response)


func get_view() -> Dictionary:
	return _view.duplicate(true)


func get_rules_revision() -> int:
	return int(_view.get("revision", 0))


func get_status() -> String:
	return str(_view.get("status", ""))


func is_idle() -> bool:
	return _inflight.is_empty() and _queue.is_empty()


func is_terminal() -> bool:
	return _terminal_notified


func is_desynced() -> bool:
	return _desynced


func has_pending() -> bool:
	return not _inflight.is_empty() or not _queue.is_empty() or not _race.is_empty()


func pending_count() -> int:
	return _queue.size() + (1 if not _inflight.is_empty() else 0)


func get_pending_types() -> Array:
	var out: Array = []
	if not _inflight.is_empty():
		out.append(str(_inflight.get("command", {}).get("type", "")))
	for item in _queue:
		out.append(str(item.get("command", {}).get("type", "")))
	return out


## Drops every queued (not yet sent) mutation. Their callbacks get a
## "superseded" error. The in-flight request is never cancelled (ES never
## interrupts an already sent request) and its callback still runs.
func clear_queue(reason: String = "superseded") -> int:
	var dropped := _queue.size()
	var old := _queue
	_queue = []
	for item in old:
		_callback(item.get("callback", Callable()), {}, {"code": reason, "message": "command queue cleared"})
	return dropped


func close(callback: Callable = Callable()) -> void:
	_closed = true
	clear_queue("closed")
	if _client != null:
		_client.close_session(callback)
	else:
		_callback(callback, {}, {"code": "no_session", "message": "no active session"})


func force_terminal(reason: String = "cancelled") -> void:
	# Host-initiated cancellation: keep the CoopView as informational data,
	# but stop generating facts and drop everything not yet sent.
	clear_queue("superseded")
	if not _terminal_notified:
		_terminal_notified = true
		match_result.emit("cancelled", _view.duplicate(true))


# --- queue / transport ------------------------------------------------------

func _send_next() -> void:
	if _inflight.size() > 0 or _queue.is_empty() or _desynced or _closed or _client == null:
		return
	var item: Dictionary = _queue.pop_front()
	var command: Dictionary = item.get("command", {})
	_inflight = item
	var ctype := str(command.get("type", ""))
	_client.send_coop_command(command, func(result: Dictionary, error: Dictionary) -> void:
		_on_command_response(ctype, result, error)
	)


func _on_command_response(command_type: String, result: Dictionary, error: Dictionary) -> void:
	var finished := _inflight
	_inflight = {}
	if not error.is_empty():
		var code := str(error.get("code", ""))
		_callback(finished.get("callback", Callable()), {}, error)
		command_failed.emit(command_type, error)
		if code == "invalid_state" or code == "invalid_params":
			# Never retry the mutation. Ask Go for the authoritative view and
			# decide whether the rejection is a legitimate race or a bug.
			_race = {"command": finished.get("command", {}), "error": error}
			_request_snapshot_now()
			return
		if code == "transport" or code == "not_ready" or code == "closed" or code == "superseded":
			transport_problem.emit(str(error.get("message", code)))
		_send_next()
		return
	# _apply_result inspects the view: terminal stops fact generation and
	# clears the queue; a transition to waiting_level clears old-level facts
	# and emits waiting_level; paused/running just refresh the view.
	_apply_result(result, true)
	_callback(finished.get("callback", Callable()), result, {})
	command_result.emit(result)
	_send_next()


func _on_snapshot_response(result: Dictionary, error: Dictionary) -> void:
	_snapshot_pending = false
	if not error.is_empty():
		if str(error.get("code", "")) not in ["busy", "transport", "not_ready", "closed"]:
			transport_problem.emit(str(error.get("message", "")))
		if not _race.is_empty():
			# Still no explanation: the next poll asks again; three failed
			# snapshots in a row mean we cannot resolve the race at all.
			_race["snapshot_attempts"] = int(_race.get("snapshot_attempts", 0)) + 1
			if int(_race["snapshot_attempts"]) >= 3:
				_abort_desync("coop.snapshot failed while resolving a rejected command: " + str(error.get("message", "")))
		return
	if typeof(result.get("view", null)) != TYPE_DICTIONARY:
		return
	_apply_result(result, false)
	if not _race.is_empty():
		_resolve_race()
	# A snapshot may have resolved a rejected command (or arrived while the
	# queue was waiting behind nothing): continue with the queued mutations
	# unless the view made them obsolete or the session is desynced.
	_send_next()


func _request_snapshot_now() -> void:
	if _client == null or _closed:
		return
	if _snapshot_pending:
		return
	_snapshot_pending = true
	_snapshot_accum = 0.0
	_client.send_coop_snapshot(_on_snapshot_response)


func _resolve_race() -> void:
	var race := _race
	_race = {}
	var command: Dictionary = race.get("command", {})
	var ctype := str(command.get("type", ""))
	var view := _view
	if _explained_by_snapshot(ctype, command, view):
		# Normal result of the race: the snapshot already drove view_changed /
		# waiting_level / match_result through _apply_result.
		return
	_abort_desync("command %s was rejected (%s) but coop.snapshot still shows status=%s" % [
		ctype, str(race.get("error", {}).get("code", "")), str(view.get("status", "")),
	])


func _find_view_player(view: Dictionary, player_id: int) -> Dictionary:
	var players = view.get("players", [])
	if typeof(players) != TYPE_ARRAY:
		return {}
	for p in players:
		if typeof(p) == TYPE_DICTIONARY and int(p.get("id", -1)) == player_id:
			return p
	return {}


func _explained_by_snapshot(ctype: String, command: Dictionary, view: Dictionary) -> bool:
	# True when the fresh snapshot explains why the command was rejected as a
	# legitimate race (terminal, level transition, pause, roster change). If the
	# snapshot shows the very state in which the command must be allowed, the
	# rejection is a real inconsistency and the caller aborts with desync.
	var status := str(view.get("status", ""))
	var player_id := int(command.get("player", 0))
	var player := _find_view_player(view, player_id) if player_id > 0 else {}
	match ctype:
		"level.ready":
			# Valid only in waiting_level.
			return status != "waiting_level"
		"pause":
			# Valid only in running.
			return status != "running"
		"resume":
			# Valid only in paused.
			return status != "paused"
		"player.left":
			# Valid in waiting_level, running and paused; an already
			# disconnected/missing player or a finished match explains it.
			if player_id > 0 and (player.is_empty() or not bool(player.get("connected", true))):
				return true
			return status == "game_over" or status == "victory"
		"pickups", "player.fell", "exit.reached":
			# Valid only for a playing player in running.
			if status != "running":
				return true
			if player.is_empty():
				return true
			if not bool(player.get("connected", true)):
				return true
			if bool(player.get("eliminated", false)):
				return true
			if bool(player.get("at_exit", false)):
				return true
			return false
		_:
			return false


func _abort_desync(message: String) -> void:
	if _desynced:
		return
	_desynced = true
	clear_queue("superseded")
	_race = {}
	desync.emit(message)


# --- view application -------------------------------------------------------

func _apply_result(result: Dictionary, from_command: bool) -> void:
	var view = result.get("view", null)
	if typeof(view) != TYPE_DICTIONARY or view.is_empty():
		return
	var previous_status := _last_status
	_view = view.duplicate(true)
	var status := str(view.get("status", ""))
	_last_status = status
	_snapshot_accum = 0.0
	view_changed.emit(_view.duplicate(true))
	if status == "victory" or status == "game_over":
		if not _terminal_notified:
			_terminal_notified = true
			clear_queue("superseded")
			match_result.emit(status, _view.duplicate(true))
		return
	if status == "waiting_level":
		var rev := int(view.get("revision", 0))
		if previous_status == "running" or previous_status == "paused":
			clear_queue("superseded")
			if _waiting_notified_revision != rev:
				_waiting_notified_revision = rev
				waiting_level.emit(_view.duplicate(true))
		return


func _callback(cb: Callable, result: Dictionary, error: Dictionary) -> void:
	_last_callback_error = error
	if cb.is_valid():
		cb.call(result, error)
