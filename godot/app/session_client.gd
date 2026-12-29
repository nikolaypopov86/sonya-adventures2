class_name SessionClient
extends Node
## JSONL client for the Go sidecar (protocol v3: solo session.* and coop.*).
##
## One request is in flight at a time, commands are queued FIFO (max 64),
## snapshots are dropped unless the client is idle. Every callback and signal
## runs on the main thread. After a transport failure nothing is retried
## automatically; initialize() can be called again to start a fresh supervisor
## + hello handshake.

signal view_received(view: Dictionary)
signal transport_failed(message: String)
signal command_rejected(command_type: String, error: Dictionary)

const PROTOCOL_VERSION := 3
const REQUEST_TIMEOUT_MSEC := 3000
const HELLO_TIMEOUT_MSEC := 5000
const QUEUE_LIMIT := 64
const STDERR_TAIL_LIMIT := 40

## The supervisor is assigned with setup(); it is typed loosely to keep this
## script independent from the global class cache.
var supervisor = null

var _next_id: int = 1
var _session_id: String = ""
var _seq: int = 0
var _last_view: Dictionary = {}
var _initialized: bool = false
var _failed: bool = false
var _failure_message: String = ""
var _init_in_progress: bool = false
var _init_waiters: Array = []
var _shutting_down: bool = false
var _protocol: int = 0
var _server_version: String = ""
var _content_fingerprint: String = ""
var _app_build_id: String = ""
var _stderr_tail: Array = []

var _pending: Dictionary = {}  # request id -> request dictionary
var _queue: Array = []         # FIFO of queued requests
var _in_flight_id: int = 0
var _pumping: bool = false


func setup(p_supervisor) -> void:
	if supervisor == p_supervisor:
		return
	if supervisor != null:
		_disconnect_supervisor()
	supervisor = p_supervisor
	if supervisor != null:
		supervisor.line_received.connect(_on_line)
		supervisor.stderr_line.connect(_on_stderr_line)
		supervisor.process_exited.connect(_on_process_exited)
		supervisor.start_failed.connect(_on_start_failed)


func _disconnect_supervisor() -> void:
	if supervisor == null:
		return
	if supervisor.line_received.is_connected(_on_line):
		supervisor.line_received.disconnect(_on_line)
	if supervisor.stderr_line.is_connected(_on_stderr_line):
		supervisor.stderr_line.disconnect(_on_stderr_line)
	if supervisor.process_exited.is_connected(_on_process_exited):
		supervisor.process_exited.disconnect(_on_process_exited)
	if supervisor.start_failed.is_connected(_on_start_failed):
		supervisor.start_failed.disconnect(_on_start_failed)


func initialize(callback: Callable = Callable()) -> void:
	if _shutting_down:
		_shutting_down = false
	if _initialized and not _failed:
		_callback(callback, {
			"protocol": _protocol,
			"server_version": _server_version,
			"content_fingerprint": _content_fingerprint,
			"app_build_id": _app_build_id,
		}, {})
		return
	if callback.is_valid():
		_init_waiters.append(callback)
	if _init_in_progress:
		return
	_init_in_progress = true
	_failed = false
	_failure_message = ""
	_initialized = false
	_session_id = ""
	_seq = 0
	_last_view = {}
	_protocol = 0
	_server_version = ""
	_content_fingerprint = ""
	_app_build_id = ""
	_in_flight_id = 0
	_pending.clear()
	_queue.clear()
	if supervisor == null:
		_fail_transport("no process supervisor configured")
		return
	supervisor.stop()
	if not supervisor.start():
		if not _failed:
			var msg := "failed to start sidecar"
			if str(supervisor.last_error) != "":
				msg = str(supervisor.last_error)
			_fail_transport(msg)
		return
	_send_request({
		"method": "hello",
		"params": {},
		"kind": "hello",
		"command_type": "",
		"callback": Callable(),
		"deadline_ms": Time.get_ticks_msec() + HELLO_TIMEOUT_MSEC,
	})


func create_session(timer_enabled: bool, callback: Callable = Callable(), checkpoint: Dictionary = {}) -> void:
	if _shutting_down or _failed:
		_callback(callback, {}, _transport_error())
		return
	if not _initialized:
		_callback(callback, {}, {"code": "not_ready", "message": "session client is not initialized"})
		return
	# Commands still waiting from a previous session must never reach the new one.
	_drop_queued_commands()
	var req := {
		"method": "session.create",
		"kind": "create",
		"timer_enabled": timer_enabled,
		"checkpoint": checkpoint.duplicate(true),
		"callback": callback,
		"deadline_ms": 0,
	}
	if _in_flight_id == 0 and _queue.is_empty():
		_send_request(req)
	else:
		_queue.append(req)


func send_command(type: String, params: Dictionary = {}, callback: Callable = Callable()) -> void:
	if _shutting_down or _failed:
		_callback(callback, {}, _transport_error())
		return
	if not _initialized or _session_id == "":
		_callback(callback, {}, {"code": "not_ready", "message": "no active session"})
		return
	var command: Dictionary = params.duplicate()
	command["type"] = type
	_seq += 1
	var req := {
		"method": "session.command",
		"kind": "command",
		"command_type": type,
		"command": command,
		"seq": _seq,
		"session_id": _session_id,
		"callback": callback,
		"deadline_ms": 0,
	}
	if _in_flight_id == 0 and _queue.is_empty():
		_send_request(req)
		return
	if _queue.size() >= QUEUE_LIMIT:
		_fail_transport("command queue overflow")
		_callback(callback, {}, {"code": "transport", "message": "command queue overflow"})
		return
	_queue.append(req)


func send_snapshot(callback: Callable = Callable()) -> void:
	if _shutting_down or _failed:
		_callback(callback, {}, _transport_error())
		return
	if not _initialized or _session_id == "":
		_callback(callback, {}, {"code": "not_ready", "message": "no active session"})
		return
	if _in_flight_id != 0 or not _queue.is_empty():
		_callback(callback, {}, {"code": "busy", "message": "snapshot dropped: session is busy"})
		return
	_send_request({
		"method": "session.snapshot",
		"kind": "snapshot",
		"callback": callback,
		"deadline_ms": 0,
	})


## Creates a cooperative session on the sidecar (LAN host). Replaces any
## previous session, like create_session, and drops queued commands.
func create_coop(timer_enabled: bool, player_ids: Array, callback: Callable = Callable()) -> void:
	if _shutting_down or _failed:
		_callback(callback, {}, _transport_error())
		return
	if not _initialized:
		_callback(callback, {}, {"code": "not_ready", "message": "session client is not initialized"})
		return
	_drop_queued_commands()
	var req := {
		"method": "coop.create",
		"kind": "coop_create",
		"timer_enabled": timer_enabled,
		"player_ids": player_ids.duplicate(),
		"callback": callback,
		"deadline_ms": 0,
	}
	if _in_flight_id == 0 and _queue.is_empty():
		_send_request(req)
	else:
		_queue.append(req)


## Sends one cooperative command through the shared seq counter. The caller
## owns the mutation ordering; the server's seq cache makes replays harmless.
func send_coop_command(command: Dictionary, callback: Callable = Callable()) -> void:
	if _shutting_down or _failed:
		_callback(callback, {}, _transport_error())
		return
	if not _initialized or _session_id == "":
		_callback(callback, {}, {"code": "not_ready", "message": "no active session"})
		return
	_seq += 1
	var req := {
		"method": "coop.command",
		"kind": "coop_command",
		"command_type": "coop." + str(command.get("type", "")),
		"command": command.duplicate(true),
		"seq": _seq,
		"session_id": _session_id,
		"callback": callback,
		"deadline_ms": 0,
		"priority": 0,
	}
	if _in_flight_id == 0 and _queue.is_empty():
		_send_request(req)
		return
	if _queue.size() >= QUEUE_LIMIT:
		_fail_transport("command queue overflow")
		_callback(callback, {}, {"code": "transport", "message": "command queue overflow"})
		return
	_queue.append(req)


## Read-only cooperative snapshot with priority over queued mutations: after
## the in-flight request completes, a queued snapshot is sent before any
## queued command. It never interrupts an already sent request. At most one
## snapshot is queued; further calls get "busy" until it is picked up.
func send_coop_snapshot(callback: Callable = Callable()) -> void:
	if _shutting_down or _failed:
		_callback(callback, {}, _transport_error())
		return
	if not _initialized or _session_id == "":
		_callback(callback, {}, {"code": "not_ready", "message": "no active session"})
		return
	for req in _queue:
		if str(req.get("kind", "")) == "coop_snapshot":
			_callback(callback, {}, {"code": "busy", "message": "coop snapshot already queued"})
			return
	var req := {
		"method": "coop.snapshot",
		"kind": "coop_snapshot",
		"callback": callback,
		"deadline_ms": 0,
		"priority": 1,
	}
	if _in_flight_id == 0 and _queue.is_empty():
		_send_request(req)
		return
	_queue.append(req)


func close_session(callback: Callable = Callable()) -> void:
	if _shutting_down or _failed:
		_callback(callback, {}, _transport_error())
		return
	if not _initialized or _session_id == "":
		_callback(callback, {}, {"code": "no_session", "message": "no active session"})
		return
	var req := {
		"method": "session.close",
		"kind": "close",
		"callback": callback,
		"deadline_ms": 0,
	}
	if _in_flight_id == 0 and _queue.is_empty():
		_send_request(req)
	else:
		_queue.append(req)


func is_idle() -> bool:
	return _in_flight_id == 0 and _queue.is_empty()


func has_session() -> bool:
	return _initialized and not _failed and _session_id != ""


func current_session_id() -> String:
	return _session_id


func last_view() -> Dictionary:
	return _last_view.duplicate(true)


# --- extras (diagnostics / tests) -----------------------------------------


func is_initialized() -> bool:
	return _initialized and not _failed


func is_failed() -> bool:
	return _failed


func failure_message() -> String:
	return _failure_message


func server_version() -> String:
	return _server_version


func content_fingerprint() -> String:
	return _content_fingerprint


func app_build_id() -> String:
	return _app_build_id


func stderr_tail() -> Array:
	return _stderr_tail.duplicate()


## Stops the child process and fails anything pending without emitting
## transport_failed. Used when the application quits.
func shutdown() -> void:
	_shutting_down = true
	_initialized = false
	_failed = false
	_init_in_progress = false
	_in_flight_id = 0
	_session_id = ""
	_seq = 0
	_last_view = {}
	_content_fingerprint = ""
	_app_build_id = ""
	var pending := _pending.values()
	pending.append_array(_queue)
	_pending.clear()
	_queue.clear()
	var waiters := _init_waiters.duplicate()
	_init_waiters.clear()
	if supervisor != null:
		supervisor.stop()
	var err := {"code": "transport", "message": "session client shut down"}
	for req in pending:
		_callback(req.get("callback", Callable()), {}, err.duplicate())
	for w in waiters:
		_callback(w, {}, err.duplicate())


func _process(_delta: float) -> void:
	if _in_flight_id == 0 or _shutting_down:
		return
	var req: Dictionary = _pending.get(_in_flight_id, {})
	if req.is_empty():
		return
	if Time.get_ticks_msec() >= int(req.get("deadline_ms", 0)):
		_fail_transport("request timed out: %s" % str(req.get("method", "?")))


# ---------------------------------------------------------------------------
# Transport internals
# ---------------------------------------------------------------------------


func _transport_error() -> Dictionary:
	if _failed:
		return {"code": "transport", "message": _failure_message}
	if _shutting_down:
		return {"code": "transport", "message": "session client shut down"}
	return {"code": "transport", "message": "transport is not available"}


func _callback(cb: Callable, result: Dictionary, error: Dictionary) -> void:
	if cb.is_valid():
		cb.call(result, error)


func _drop_queued_commands() -> void:
	if _queue.is_empty():
		return
	var kept: Array = []
	var dropped: Array = []
	for req in _queue:
		var qkind := str(req.get("kind", ""))
		if qkind == "command" or qkind == "coop_command":
			dropped.append(req)
		else:
			kept.append(req)
	_queue = kept
	for req in dropped:
		_callback(req.get("callback", Callable()), {}, {"code": "superseded", "message": "superseded by session.create"})


func _send_request(req: Dictionary) -> bool:
	if _failed or supervisor == null:
		return false
	var kind := str(req.get("kind", ""))
	var method := str(req.get("method", ""))
	if kind == "create" or kind == "coop_create":
		_seq = 0
		_session_id = ""
	var req_params: Dictionary = {}
	match kind:
		"hello":
			req_params = {}
		"create":
			req_params = {"timer_enabled": bool(req.get("timer_enabled", false))}
			var checkpoint = req.get("checkpoint", {})
			if typeof(checkpoint) == TYPE_DICTIONARY and not (checkpoint as Dictionary).is_empty():
				req_params["checkpoint"] = checkpoint
		"command":
			req_params = {
				"session_id": str(req.get("session_id", "")),
				"seq": int(req.get("seq", 0)),
				"command": req.get("command", {}),
			}
		"coop_create":
			req_params = {
				"timer_enabled": bool(req.get("timer_enabled", false)),
				"player_ids": req.get("player_ids", []),
			}
		"coop_command":
			req_params = {
				"session_id": str(req.get("session_id", "")),
				"seq": int(req.get("seq", 0)),
				"command": req.get("command", {}),
			}
		"coop_snapshot", "snapshot", "close":
			req_params = {"session_id": _session_id}
		_:
			req_params = {}
	var id := _next_id
	_next_id += 1
	var deadline := int(req.get("deadline_ms", 0))
	if deadline == 0:
		deadline = Time.get_ticks_msec() + REQUEST_TIMEOUT_MSEC
	req["deadline_ms"] = deadline
	req["id"] = id
	_pending[id] = req
	_in_flight_id = id
	var payload := {"v": PROTOCOL_VERSION, "id": id, "method": method, "params": req_params}
	var ok := bool(supervisor.send_line(JSON.stringify(payload)))
	if not ok:
		_pending.erase(id)
		if _in_flight_id == id:
			_in_flight_id = 0
		_fail_transport("failed to write to sidecar")
		return false
	return true


func _pump() -> void:
	if _pumping:
		return
	_pumping = true
	while _in_flight_id == 0 and not _queue.is_empty() and not _failed and not _shutting_down:
		# Priority requests (coop.snapshot) jump ahead of queued mutations;
		# within one priority the FIFO order is preserved.
		var best := 0
		for i in range(1, _queue.size()):
			if int(_queue[i].get("priority", 0)) > int(_queue[best].get("priority", 0)):
				best = i
		var req: Dictionary = _queue[best]
		_queue.remove_at(best)
		if not _send_request(req):
			break
	_pumping = false


func _on_line(line: String) -> void:
	if _shutting_down:
		return
	var trimmed := line.strip_edges()
	if trimmed == "":
		return
	var parsed = JSON.parse_string(trimmed)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("SessionClient: ignoring malformed sidecar line")
		return
	var id := int(parsed.get("id", 0))
	if id == 0 or not _pending.has(id):
		return
	var req: Dictionary = _pending[id]
	_pending.erase(id)
	if _in_flight_id == id:
		_in_flight_id = 0
	if bool(parsed.get("ok", false)):
		var result = parsed.get("result", {})
		if typeof(result) != TYPE_DICTIONARY:
			result = {}
		_handle_success(req, result)
	else:
		var err = parsed.get("error", {})
		if typeof(err) != TYPE_DICTIONARY:
			err = {}
		_handle_error(req, {"code": str(err.get("code", "internal")), "message": str(err.get("message", ""))})
	_pump()


func _handle_success(req: Dictionary, result: Dictionary) -> void:
	var kind := str(req.get("kind", ""))
	var cb: Callable = req.get("callback", Callable())
	match kind:
		"hello":
			var proto := int(result.get("protocol", 0))
			if proto != PROTOCOL_VERSION:
				_fail_transport("unsupported protocol version: %s" % str(proto))
				return
			_protocol = proto
			_server_version = str(result.get("server_version", ""))
			_content_fingerprint = str(result.get("content_fingerprint", ""))
			_app_build_id = str(result.get("app_build_id", ""))
			_initialized = true
			_init_in_progress = false
			var waiters := _init_waiters.duplicate()
			_init_waiters.clear()
			_callback(cb, result, {})
			for w in waiters:
				_callback(w, result, {})
		"create", "coop_create":
			_session_id = str(result.get("session_id", ""))
			_seq = 0
			_last_view = {}
			_emit_view(result)
			_callback(cb, result, {})
		"command", "coop_command", "snapshot", "coop_snapshot":
			_emit_view(result)
			_callback(cb, result, {})
		"close":
			_session_id = ""
			_seq = 0
			_last_view = {}
			_callback(cb, result, {})
		_:
			_callback(cb, result, {})


func _handle_error(req: Dictionary, error: Dictionary) -> void:
	var kind := str(req.get("kind", ""))
	var cb: Callable = req.get("callback", Callable())
	if kind == "hello":
		_fail_transport("handshake failed: %s" % str(error.get("message", error.get("code", ""))))
		return
	if kind == "command" or kind == "coop_command":
		command_rejected.emit(str(req.get("command_type", "")), error)
	_callback(cb, {}, error)


func _emit_view(result: Dictionary) -> void:
	var view = result.get("view", null)
	if typeof(view) != TYPE_DICTIONARY or view.is_empty():
		return
	var v: Dictionary = view
	_last_view = v.duplicate(true)
	view_received.emit(v)


func _fail_transport(message: String) -> void:
	if _failed:
		return
	_failed = true
	_failure_message = message
	_initialized = false
	_init_in_progress = false
	_in_flight_id = 0
	_session_id = ""
	_content_fingerprint = ""
	_app_build_id = ""
	var pending := _pending.values()
	pending.append_array(_queue)
	_pending.clear()
	_queue.clear()
	var waiters := _init_waiters.duplicate()
	_init_waiters.clear()
	if supervisor != null:
		supervisor.stop()
	var err := {"code": "transport", "message": message}
	transport_failed.emit(message)
	for req in pending:
		_callback(req.get("callback", Callable()), {}, err.duplicate())
	for w in waiters:
		_callback(w, {}, err.duplicate())


func _on_process_exited(code: int) -> void:
	if _shutting_down or _failed:
		return
	_fail_transport("sidecar process exited (code %d)" % code)


func _on_start_failed(message: String) -> void:
	_fail_transport(message)


func _on_stderr_line(line: String) -> void:
	_stderr_tail.append(line)
	while _stderr_tail.size() > STDERR_TAIL_LIMIT:
		_stderr_tail.pop_front()
