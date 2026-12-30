extends RefCounted
## LAN lobby and match protocol state machine (host and guest), independent of
## the world, rules and rendering. It only speaks through the narrow
## NetTransport interface (CH_CONTROL reliable ordered, CH_FAST unreliable
## ordered, CH_EVENT reliable ordered) and never calls multiplayer.rpc directly.
##
## The host side is authoritative for the roster, colours, readiness,
## generation and phase_revision. The guest side filters everything by the
## current generation/phase_revision and monotonic server_tick/rules_revision/
## event_seq. The world simulation, the Go rules sidecar and screen navigation
## are owned by NetworkFlow, which reacts to this object's signals and calls
## the host_*/guest_* methods when the corresponding local step has succeeded
## (for example host_run_started() only after Go accepted level.ready).
##
## Match phases (host): LOBBY -> STARTING -> RUNNING <-> PAUSED,
## RUNNING/PAUSED -> LOADING_NEXT -> RUNNING, * -> FINISHING -> CLOSED,
## STARTING -> LOBBY on any guest failure/leave/timeout (first start is all or
## nothing), LOBBY -> CLOSED when the host closes the lobby.

const NetProtocol := preload("res://net/net_protocol.gd")
const PlayerName := preload("res://net/player_name.gd")

const PHASE_LOBBY := "LOBBY"
const PHASE_STARTING := "STARTING"
const PHASE_LOADING := "LOADING"      # guest-local: level is being built
const PHASE_RUNNING := "RUNNING"
const PHASE_PAUSED := "PAUSED"
const PHASE_LOADING_NEXT := "LOADING_NEXT"
const PHASE_FINISHING := "FINISHING"
const PHASE_FINISHED := "FINISHED"    # guest: final event received (absorbing)
const PHASE_CLOSED := "CLOSED"

const JOIN_TIMEOUT_MS := 5000.0
const LOAD_TIMEOUT_MS := 10000.0
const INPUT_HOLD_MS := 250.0
const SILENCE_TIMEOUT_MS := 5000.0
const FINAL_ACK_TIMEOUT_MS := 2000.0
const PING_INTERVAL_MS := 1000.0
const JUMP_SEEN_LIMIT := 256

# --- public signals ---------------------------------------------------------
# Lobby / session lifecycle
signal lobby_updated(state: Dictionary)
signal joined(player_id: int, assigned_color: String, lobby_state: Dictionary)
signal join_rejected(code: String, message: String)
signal lobby_closed(reason: String)
signal returned_to_lobby(reason: String)          # guest: first start cancelled
signal start_aborted(reason: String)              # host: first start cancelled
# Match lifecycle
signal host_match_started(match_id: String, generation: int, roster: Array, timer_enabled: bool, level: int)
signal match_start_received(match_id: String, generation: int, roster: Array, timer_enabled: bool)
signal level_load_requested(generation: int, level: int, roster: Array, timer_enabled: bool)
signal all_loaded(generation: int, level: int)    # host: barrier complete -> ask Go level.ready
signal run_started(generation: int, server_tick: int, phase_revision: int)
signal snapshot_received(snapshot: Dictionary)
signal game_event_received(event: Dictionary)
signal paused_received(generation: int, server_tick: int, phase_revision: int)
signal resumed_received(generation: int, server_tick: int, phase_revision: int)
signal match_ended_received(result: Dictionary)
signal match_cancelled_received(result: Dictionary)
signal final_acked(player_id: int)                # host: one guest confirmed the final screen
# Players / errors
signal peer_left(player_id: int, reason: String)
signal loading_timeout(player_id: int)
signal host_error(message: String)                # host detected an inconsistent request/state
signal transport_error(message: String)
signal session_closed(reason: String)             # guest: connection ended / rejected
signal match_closed()                             # host: transport closed after acks/timeout

# --- common state -----------------------------------------------------------
var is_host := false
var _transport = null
var _local_info: Dictionary = {}
var _phase := PHASE_CLOSED
var _now_ms: float = 0.0
var _closed := false
var _bound := false
var _close_at_ms: float = -1.0
var _player_name := ""                    # guest: validated local name for join_request

# --- host state -------------------------------------------------------------
var _host_label := "Хозяин"
var _timer_enabled := false
var _lobby_revision := 0
var _lobby_snapshot: Dictionary = {}
var _match_id := ""
var _generation := 0
var _phase_revision := 0
var _server_tick := 0
var _local_player_id := 0
var _local_color := "orange"
var _local_info_full: Dictionary = {}
# player entries: player_id, peer_id, label, color, ready, connected, host
var _players_by_id: Dictionary = {}     # player_id -> player Dictionary
var _players_by_peer: Dictionary = {}   # peer_id -> player Dictionary
var _peer_connected_ms: Dictionary = {} # peer_id -> ms (unjoined peers)
var _peer_last_seen_ms: Dictionary = {} # peer_id -> ms
var _next_guest_number := 2
var _last_ping_ms: float = 0.0
var _lobby_counter := 0
var _final_counter := 0

# host: level barrier
var _barrier_level := 1
var _host_loaded := false
var _load_pending: Dictionary = {}      # player_id -> bool (guests)
var _barrier_emitted := false
var _load_phase_started_ms: float = 0.0

# host: guest inputs
var _input_last_seq: Dictionary = {}    # player_id -> int
var _input_mask: Dictionary = {}        # player_id -> int
var _input_ms: Dictionary = {}          # player_id -> float (last accepted input)
var _pending_jumps: Dictionary = {}     # player_id -> Array[String]
var _jump_seen: Dictionary = {}         # player_id -> {gen, rev, ids: Dictionary}
var _next_event_seq: int = 0

# host: final delivery
var _final_kind := ""
var _final_payload: Dictionary = {}
var _final_sent_ms: float = 0.0
var _final_acked: Dictionary = {}       # player_id -> true

# --- guest state ------------------------------------------------------------
var _preferred_color := "orange"
var _joining := false
var _join_sent_ms: float = 0.0
var _guest_last_seen_ms: float = 0.0
var _last_snapshot: Dictionary = {}
var _last_snapshot_tick: int = -1
var _last_rules_revision: int = -1
var _last_event_tick: int = -1
var _last_event_seq: int = 0
var _input_seq: int = 0
var _jump_event_id: int = 0
var _final_result: Dictionary = {}
var _expected_level := 0
var _guest_level_sent := false
var _guest_load_started_ms: float = 0.0
var _has_joined := false
var _last_error := ""


# --- numeric helpers (JSON numbers arrive as float) -------------------------

static func _as_int(value, default_value = null):
	if typeof(value) == TYPE_INT:
		return value
	if typeof(value) == TYPE_FLOAT:
		if is_nan(value) or is_inf(value):
			return default_value
		if value != floor(value):
			return default_value
		return int(value)
	return default_value


static func _as_float(value, default_value = 0.0) -> float:
	if typeof(value) == TYPE_FLOAT:
		if is_nan(value) or is_inf(value):
			return default_value
		return value
	if typeof(value) == TYPE_INT:
		return float(value)
	return default_value


static func _as_bool(value, default_value := false) -> bool:
	if typeof(value) == TYPE_BOOL:
		return value
	return default_value


# --- setup ------------------------------------------------------------------

func _reset_state() -> void:
	_phase = PHASE_CLOSED
	_now_ms = 0.0
	_closed = false
	_close_at_ms = -1.0
	_host_label = "Хозяин"
	_player_name = ""
	_timer_enabled = false
	_lobby_revision = 0
	_lobby_snapshot = {}
	_match_id = ""
	_generation = 0
	_phase_revision = 0
	_server_tick = 0
	_local_player_id = 0
	_local_color = "orange"
	_players_by_id.clear()
	_players_by_peer.clear()
	_peer_connected_ms.clear()
	_peer_last_seen_ms.clear()
	_next_guest_number = 2
	_last_ping_ms = 0.0
	_lobby_counter = 0
	_final_counter = 0
	_barrier_level = 1
	_host_loaded = false
	_load_pending.clear()
	_barrier_emitted = false
	_load_phase_started_ms = 0.0
	_input_last_seq.clear()
	_input_mask.clear()
	_input_ms.clear()
	_pending_jumps.clear()
	_jump_seen.clear()
	_next_event_seq = 0
	_final_kind = ""
	_final_payload = {}
	_final_sent_ms = 0.0
	_final_acked.clear()
	_preferred_color = "orange"
	_joining = false
	_join_sent_ms = 0.0
	_guest_last_seen_ms = 0.0
	_last_snapshot = {}
	_last_snapshot_tick = -1
	_last_rules_revision = -1
	_last_event_tick = -1
	_last_event_seq = 0
	_input_seq = 0
	_jump_event_id = 0
	_final_result = {}
	_expected_level = 0
	_guest_level_sent = false
	_guest_load_started_ms = 0.0
	_has_joined = false
	_last_error = ""


func _bind_transport(transport) -> void:
	if _bound and _transport != null:
		_disconnect_transport()
	_transport = transport
	_bound = false
	if _transport == null:
		return
	if _transport.has_signal("message_received"):
		_transport.message_received.connect(_on_message)
	if _transport.has_signal("peer_connected"):
		_transport.peer_connected.connect(_on_peer_connected)
	if _transport.has_signal("peer_disconnected"):
		_transport.peer_disconnected.connect(_on_peer_disconnected)
	if _transport.has_signal("connection_failed"):
		_transport.connection_failed.connect(_on_connection_failed)
	_bound = true


func _disconnect_transport() -> void:
	if _transport == null or not _bound:
		return
	if _transport.message_received.is_connected(_on_message):
		_transport.message_received.disconnect(_on_message)
	if _transport.peer_connected.is_connected(_on_peer_connected):
		_transport.peer_connected.disconnect(_on_peer_connected)
	if _transport.peer_disconnected.is_connected(_on_peer_disconnected):
		_transport.peer_disconnected.disconnect(_on_peer_disconnected)
	if _transport.connection_failed.is_connected(_on_connection_failed):
		_transport.connection_failed.disconnect(_on_connection_failed)
	_bound = false


func setup_host(transport, local_info: Dictionary, host_label: String = "Хозяин") -> void:
	_reset_state()
	is_host = true
	_local_info = _normalize_local_info(local_info)
	_host_label = PlayerName.validated_or(host_label, PlayerName.HOST_FALLBACK)
	_bind_transport(transport)
	_phase = PHASE_LOBBY
	_local_player_id = 1
	_local_color = "orange"
	var host_player := {
		"player_id": 1, "peer_id": 0, "label": _host_label, "color": "orange",
		"ready": true, "connected": true, "host": true,
	}
	_players_by_id[1] = host_player
	_lobby_revision = 0
	# The host UI reads get_lobby_state() immediately after setup, before the
	# first guest or option change causes a broadcast. Keep the snapshot valid
	# from the start so the host sees its own name/colour in the empty lobby.
	_lobby_snapshot = _lobby_state_dict()


func setup_guest(transport, local_info: Dictionary, preferred_color: String = "orange", player_name: String = "") -> void:
	_reset_state()
	is_host = false
	_local_info = _normalize_local_info(local_info)
	_preferred_color = preferred_color if NetProtocol.validate_color_id(preferred_color) else "orange"
	_player_name = PlayerName.validated_or(player_name, "")
	_bind_transport(transport)
	_phase = PHASE_CLOSED


func _normalize_local_info(local_info: Dictionary) -> Dictionary:
	var protocol : int = _as_int(local_info.get("protocol", NetProtocol.LAN_PROTOCOL), NetProtocol.LAN_PROTOCOL)
	return {
		"protocol": protocol,
		"app_build_id": str(local_info.get("app_build_id", "")),
		"content_fingerprint": str(local_info.get("content_fingerprint", "")),
	}


func join(address: String, port: int, security: Dictionary = {}) -> int:
	if is_host or _transport == null:
		return ERR_UNCONFIGURED
	_joining = true
	_join_sent_ms = _now_ms
	_phase = "JOINING"
	var err: int = int(_transport.join(address, port, security))
	if err != OK:
		_joining = false
		_phase = PHASE_CLOSED
		_last_error = "connect_failed"
		transport_error.emit("connect_failed")
		session_closed.emit("connect_failed")
		return err
	return OK


# --- common accessors -------------------------------------------------------

func get_phase() -> String:
	return _phase


func get_local_player_id() -> int:
	return _local_player_id


func get_local_color() -> String:
	return _local_color


func get_generation() -> int:
	return _generation


func get_phase_revision() -> int:
	return _phase_revision


func get_server_tick() -> int:
	return _server_tick


func get_match_id() -> String:
	return _match_id


func get_last_error() -> String:
	return _last_error


func get_last_snapshot() -> Dictionary:
	return _last_snapshot.duplicate(true)


func get_last_final_result() -> Dictionary:
	return _final_result.duplicate(true)


func get_lobby_state() -> Dictionary:
	return _lobby_snapshot.duplicate(true)


func get_connected_count() -> int:
	var n := 0
	for p in _players_by_id.values():
		if bool(p.get("connected", false)):
			n += 1
	return n


func is_active() -> bool:
	return not _closed and _phase != PHASE_CLOSED


# --- transport signal handlers ----------------------------------------------

func _on_peer_connected(peer_id: int) -> void:
	if _closed:
		return
	if is_host:
		_peer_connected_ms[peer_id] = _now_ms
		_peer_last_seen_ms[peer_id] = _now_ms
		return
	# Guest: the host connection is established; start the handshake.
	if peer_id == 1:
		_join_sent_ms = _now_ms
		var fields := {
			"protocol": int(_local_info.get("protocol", NetProtocol.LAN_PROTOCOL)),
			"app_build_id": str(_local_info.get("app_build_id", "")),
			"content_fingerprint": str(_local_info.get("content_fingerprint", "")),
			"preferred_color": _preferred_color,
		}
		if _player_name != "":
			fields["player_name"] = _player_name
		_send(1, NetProtocol.CH_CONTROL, "join_request", fields)


func _on_peer_disconnected(peer_id: int) -> void:
	if _closed:
		return
	if is_host:
		_peer_connected_ms.erase(peer_id)
		_peer_last_seen_ms.erase(peer_id)
		var player = _players_by_peer.get(peer_id, null)
		if player != null and bool(player.get("connected", false)):
			_host_handle_player_leave(int(player["player_id"]), "disconnected")
		return
	if peer_id == 1:
		# A finished guest keeps its final screen even after the host closes ENet.
		if _final_result.size() > 0 or _phase == PHASE_FINISHED or _phase == PHASE_FINISHING:
			return
		if _phase == PHASE_CLOSED and not _joining:
			return
		_joining = false
		_phase = PHASE_CLOSED
		_last_error = "host_disconnected"
		session_closed.emit("host_disconnected")


func _on_connection_failed(reason: String) -> void:
	if _closed:
		return
	if is_host:
		_last_error = reason
		transport_error.emit(reason)
		return
	_joining = false
	_phase = PHASE_CLOSED
	_last_error = reason
	transport_error.emit(reason)
	session_closed.emit(reason)


func _on_message(peer_id: int, channel: int, payload: PackedByteArray) -> void:
	if _closed:
		return
	var msg: Dictionary = NetProtocol.decode(payload)
	if msg.is_empty():
		return
	if is_host:
		_host_on_message(peer_id, channel, msg)
	else:
		_guest_on_message(peer_id, channel, msg)


func _send(peer_id: int, channel: int, type: String, fields: Dictionary = {}) -> bool:
	if _transport == null:
		return false
	var payload: PackedByteArray = NetProtocol.encode(type, fields)
	return bool(_transport.send(peer_id, channel, payload, channel != NetProtocol.CH_FAST))


func _send_to_player(player: Dictionary, channel: int, type: String, fields: Dictionary = {}) -> bool:
	if bool(player.get("host", false)):
		return false  # the host receives its own state directly
	return _send(int(player["peer_id"]), channel, type, fields)


func _broadcast(channel: int, type: String, fields: Dictionary = {}) -> void:
	for player in _players_by_id.values():
		if bool(player.get("host", false)):
			continue
		if not bool(player.get("connected", false)):
			continue
		_send_to_player(player, channel, type, fields)


# --- polling and timeouts ---------------------------------------------------

func poll(delta: float) -> void:
	if _closed:
		return
	if delta > 0.0:
		_now_ms += delta * 1000.0
	if _transport != null and _transport.has_method("poll"):
		# A closed transport (is_active() == false) must not be polled: ENet
		# has already released its peer.
		var active := true
		if _transport.has_method("is_active"):
			active = bool(_transport.is_active())
		if active:
			_transport.poll(delta)
	if _closed:
		return
	if is_host:
		_host_poll_timers()
	else:
		_guest_poll_timers()


func _host_poll_timers() -> void:
	if _close_at_ms >= 0.0:
		if _now_ms >= _close_at_ms:
			_close_at_ms = -1.0
			_host_close_match("lobby_closed")
		return
	# Unjoined connections that never sent join_request.
	for peer_id in _peer_connected_ms.keys():
		if _players_by_peer.has(peer_id):
			continue
		if _now_ms - float(_peer_connected_ms[peer_id]) >= JOIN_TIMEOUT_MS:
			_peer_connected_ms.erase(peer_id)
			_peer_last_seen_ms.erase(peer_id)
			_drop_peer(peer_id)
	# Keepalive: the host pings even while paused, so snapshots are not needed
	# to keep the party alive.
	if _now_ms - _last_ping_ms >= PING_INTERVAL_MS:
		_last_ping_ms = _now_ms
		if not _players_by_id.is_empty():
			for player in _players_by_id.values():
				if bool(player.get("host", false)) or not bool(player.get("connected", false)):
					continue
				_send_to_player(player, NetProtocol.CH_CONTROL, "ping", {"nonce": int(_now_ms)})
	# Silence in the match (or lobby): a guest that stops answering pings and
	# sending anything for 5 s is treated as disconnected.
	for player in _players_by_id.values().duplicate():
		if bool(player.get("host", false)) or not bool(player.get("connected", false)):
			continue
		var peer_id := int(player["peer_id"])
		if not _peer_last_seen_ms.has(peer_id):
			continue
		if _now_ms - float(_peer_last_seen_ms[peer_id]) >= SILENCE_TIMEOUT_MS:
			if _phase == PHASE_LOBBY or _phase == PHASE_STARTING or _phase == PHASE_RUNNING or _phase == PHASE_PAUSED or _phase == PHASE_LOADING_NEXT or _phase == PHASE_FINISHING:
				_host_handle_player_leave(int(player["player_id"]), "timeout")
	# Level load barrier timeout: only pending guests can time out; a slow
	# host build is NetworkFlow's responsibility (it reports success/failure).
	if _phase == PHASE_STARTING or _phase == PHASE_LOADING_NEXT:
		if _now_ms - _load_phase_started_ms >= LOAD_TIMEOUT_MS and _has_pending_guest():
			_handle_load_timeout()
	# Final-screen acks: close after every ack or 2 s.
	if _phase == PHASE_FINISHING:
		if _final_acked.is_empty():
			_host_close_match("all_acked")
		elif _now_ms - _final_sent_ms >= FINAL_ACK_TIMEOUT_MS:
			_host_close_match("ack_timeout")


func _has_pending_guest() -> bool:
	for player in _players_by_id.values():
		if bool(player.get("host", false)) or not bool(player.get("connected", false)):
			continue
		if not bool(_load_pending.get(int(player["player_id"]), false)):
			return true
	return false


func _handle_load_timeout() -> void:
	if _phase == PHASE_STARTING:
		# First start is all or nothing: any guest failure cancels it. The
		# timed-out guests are disconnected; the rest return to the lobby.
		var late: Array = []
		for player in _players_by_id.values():
			if bool(player.get("host", false)) or not bool(player.get("connected", false)):
				continue
			if not bool(_load_pending.get(int(player["player_id"]), false)):
				late.append(int(player["player_id"]))
		for player_id in late:
			loading_timeout.emit(player_id)
			var p: Dictionary = _players_by_id[player_id]
			p["connected"] = false
			_input_mask[player_id] = 0
			_pending_jumps[player_id] = []
			peer_left.emit(player_id, "load_timeout")
		host_cancel_start("load_timeout")
		return
	if _phase == PHASE_LOADING_NEXT:
		var pending: Array = []
		for player in _players_by_id.values():
			if bool(player.get("host", false)) or not bool(player.get("connected", false)):
				continue
			if not bool(_load_pending.get(int(player["player_id"]), false)):
				pending.append(int(player["player_id"]))
		for player_id in pending:
			loading_timeout.emit(player_id)
			_host_handle_player_leave(player_id, "load_timeout")
		# If nothing was pending (e.g. only the host has not loaded yet), the
		# barrier stays with the host; NetworkFlow reports its own failure.


func _guest_poll_timers() -> void:
	if _joining:
		if _now_ms - _join_sent_ms >= JOIN_TIMEOUT_MS:
			_joining = false
			_phase = PHASE_CLOSED
			_last_error = "join_timeout"
			transport_error.emit("join_timeout")
			session_closed.emit("join_timeout")
			_close_transport()
		return
	if not _has_joined or _phase == PHASE_CLOSED:
		return
	if _phase == PHASE_FINISHED or _final_result.size() > 0:
		return
	# Keepalive in both directions.
	if _now_ms - _last_ping_ms >= PING_INTERVAL_MS:
		_last_ping_ms = _now_ms
		_send(1, NetProtocol.CH_CONTROL, "ping", {"nonce": int(_now_ms)})
	# The guest's own level load timeout: once level_loaded was sent, waiting
	# for the other participants is not a guest failure.
	if _phase == PHASE_LOADING and not _guest_level_sent:
		if _now_ms - _guest_load_started_ms >= LOAD_TIMEOUT_MS:
			_last_error = "level_load_timeout"
			_phase = PHASE_CLOSED
			transport_error.emit("level_load_timeout")
			session_closed.emit("level_load_timeout")
			_close_transport()
			return
	if _now_ms - _guest_last_seen_ms >= SILENCE_TIMEOUT_MS:
		_last_error = "host_timeout"
		_phase = PHASE_CLOSED
		session_closed.emit("host_timeout")
		_close_transport()


func _drop_peer(peer_id: int) -> void:
	# Transport disconnect is optional in the seam; a missing implementation
	# just leaves the peer ignored until its own silence timeout.
	if _transport != null and _transport.has_method("disconnect_peer"):
		_transport.disconnect_peer(peer_id)


func _close_transport() -> void:
	if _transport != null and _transport.has_method("close"):
		_transport.close()


# --- host: lobby ------------------------------------------------------------

func _player_lobby_entry(player: Dictionary) -> Dictionary:
	return {
		"player_id": int(player["player_id"]),
		"label": str(player["label"]),
		"color": str(player["color"]),
		"ready": bool(player["ready"]),
		"host": bool(player["host"]),
	}


func _lobby_state_dict(reason: String = "") -> Dictionary:
	var players: Array = []
	var ids: Array = []
	for id in _players_by_id.keys():
		ids.append(int(id))
	ids.sort()
	for id in ids:
		var p: Dictionary = _players_by_id[id]
		if not bool(p.get("connected", false)):
			continue
		players.append(_player_lobby_entry(p))
	var state := {
		"revision": _lobby_revision,
		"players": players,
		"options": {"timer_enabled": _timer_enabled},
		"status": "lobby",
		"host_label": _host_label,
	}
	if reason != "":
		state["reason"] = reason
	return state


func _publish_lobby(reason: String = "") -> void:
	_lobby_revision += 1
	_lobby_snapshot = _lobby_state_dict(reason)
	_broadcast(NetProtocol.CH_CONTROL, "lobby_state", _lobby_snapshot)
	lobby_updated.emit(_lobby_snapshot.duplicate(true))


func _color_taken(color_id: String, exclude_player_id: int = -1) -> bool:
	for player in _players_by_id.values():
		if int(player["player_id"]) == exclude_player_id:
			continue
		if not bool(player.get("connected", false)):
			continue
		if str(player["color"]) == color_id:
			return true
	return false


func _first_free_color(preferred: String, exclude_player_id: int = -1) -> String:
	if NetProtocol.validate_color_id(preferred) and not _color_taken(preferred, exclude_player_id):
		return preferred
	for color_id in NetProtocol.palette_ids():
		if not _color_taken(color_id, exclude_player_id):
			return color_id
	return ""


func _first_free_player_id() -> int:
	for id in [2, 3, 4]:
		if not _players_by_id.has(id):
			return id
	return 0


func host_set_timer(enabled: bool) -> bool:
	if _phase != PHASE_LOBBY:
		return false
	_timer_enabled = enabled
	_publish_lobby()
	return true


func host_request_color(color_id: String) -> Dictionary:
	if _phase != PHASE_LOBBY:
		return {"ok": false, "code": "not_in_lobby"}
	if not NetProtocol.validate_color_id(color_id):
		return {"ok": false, "code": "bad_request"}
	if _color_taken(color_id, 1):
		return {"ok": false, "code": "color_taken"}
	var host: Dictionary = _players_by_id[1]
	host["color"] = color_id
	_local_color = color_id
	_publish_lobby()
	return {"ok": true, "code": ""}


func _apply_guest_color_request(player: Dictionary, color_id: String) -> void:
	if _phase != PHASE_LOBBY:
		return
	if not NetProtocol.validate_color_id(color_id):
		_send_to_player(player, NetProtocol.CH_CONTROL, "join_rejected", {
			"code": NetProtocol.REJECT_BAD, "message": "unknown palette",
			"lobby_state": _lobby_snapshot,
		})
		_send_to_player(player, NetProtocol.CH_CONTROL, "lobby_state", _lobby_snapshot)
		return
	if _color_taken(color_id, int(player["player_id"])):
		_send_to_player(player, NetProtocol.CH_CONTROL, "join_rejected", {
			"code": NetProtocol.REJECT_COLOR, "message": "palette is already taken",
			"lobby_state": _lobby_snapshot,
		})
		_send_to_player(player, NetProtocol.CH_CONTROL, "lobby_state", _lobby_snapshot)
		return
	player["color"] = color_id
	_publish_lobby()


func _host_handle_join(peer_id: int, msg: Dictionary) -> void:
	_peer_last_seen_ms[peer_id] = _now_ms
	if _phase != PHASE_LOBBY:
		_send(peer_id, NetProtocol.CH_CONTROL, "join_rejected", {
			"code": NetProtocol.REJECT_STARTED, "message": "match already started",
		})
		return
	if _players_by_peer.has(peer_id):
		return
	var remote_info := {
		"protocol": _as_int(msg.get("protocol", 0), 0),
		"app_build_id": str(msg.get("app_build_id", "")),
		"content_fingerprint": str(msg.get("content_fingerprint", "")),
	}
	var code: String = NetProtocol.check_compat(_local_info, remote_info)
	if code != "":
		_send(peer_id, NetProtocol.CH_CONTROL, "join_rejected", {
			"code": code, "message": "incompatible game build",
		})
		return
	if get_connected_count() >= NetProtocol.MAX_PLAYERS:
		_send(peer_id, NetProtocol.CH_CONTROL, "join_rejected", {
			"code": NetProtocol.REJECT_FULL, "message": "lobby is full",
		})
		return
	var player_id := _first_free_player_id()
	if player_id <= 0:
		_send(peer_id, NetProtocol.CH_CONTROL, "join_rejected", {
			"code": NetProtocol.REJECT_FULL, "message": "lobby is full",
		})
		return
	var preferred := str(msg.get("preferred_color", ""))
	var assigned := _first_free_color(preferred)
	if assigned == "":
		_send(peer_id, NetProtocol.CH_CONTROL, "join_rejected", {
			"code": NetProtocol.REJECT_FULL, "message": "no free palette",
		})
		return
	var display_name: String = PlayerName.fallback_for_player(player_id)
	var name_result: Dictionary = PlayerName.validate(msg.get("player_name", null))
	if bool(name_result.get("ok", false)):
		display_name = str(name_result.get("name", ""))
	var player := {
		"player_id": player_id,
		"peer_id": peer_id,
		"label": display_name,
		"color": assigned,
		"ready": false,
		"connected": true,
		"host": false,
	}
	_players_by_id[player_id] = player
	_players_by_peer[peer_id] = player
	_peer_connected_ms.erase(peer_id)
	_peer_last_seen_ms[peer_id] = _now_ms
	_lobby_revision += 1
	var state := _lobby_state_dict()
	_lobby_snapshot = state
	_send(peer_id, NetProtocol.CH_CONTROL, "join_accepted", {
		"player_id": player_id,
		"assigned_color": assigned,
		"lobby_state": state,
	})
	_broadcast(NetProtocol.CH_CONTROL, "lobby_state", state)
	lobby_updated.emit(state.duplicate(true))


func _host_set_ready(player: Dictionary, ready: bool) -> void:
	if _phase != PHASE_LOBBY or bool(player.get("host", false)):
		return
	if bool(player.get("ready", false)) == ready:
		return
	player["ready"] = ready
	_publish_lobby()


# --- host: match lifecycle --------------------------------------------------

func get_roster() -> Array:
	var ids: Array = []
	for id in _players_by_id.keys():
		var p: Dictionary = _players_by_id[id]
		if bool(p.get("connected", false)):
			ids.append(int(id))
	ids.sort()
	var roster: Array = []
	for id in ids:
		var p: Dictionary = _players_by_id[id]
		roster.append({
			"player_id": int(p["player_id"]), "label": str(p["label"]),
			"color": str(p["color"]), "host": bool(p["host"]),
		})
	return roster


func host_start_match() -> Dictionary:
	if _phase != PHASE_LOBBY:
		return {"ok": false, "error": "not_in_lobby"}
	if get_connected_count() < NetProtocol.MIN_PLAYERS:
		return {"ok": false, "error": "not_enough_players"}
	for player in _players_by_id.values():
		if bool(player.get("host", false)):
			continue
		if not bool(player.get("connected", false)):
			continue
		if not bool(player.get("ready", false)):
			return {"ok": false, "error": "not_ready"}
	_generation += 1
	_lobby_counter += 1
	_match_id = "match-%d" % _lobby_counter
	_barrier_level = 1
	_host_loaded = false
	_barrier_emitted = false
	_load_phase_started_ms = _now_ms
	_load_pending.clear()
	_input_last_seq.clear()
	_input_mask.clear()
	_input_ms.clear()
	_pending_jumps.clear()
	_jump_seen.clear()
	for player in _players_by_id.values():
		if bool(player.get("host", false)):
			continue
		if bool(player.get("connected", false)):
			_load_pending[int(player["player_id"])] = false
	_phase = PHASE_STARTING
	var roster := get_roster()
	var fields := {
		"match_id": _match_id,
		"generation": _generation,
		"roster": roster,
		"timer_enabled": _timer_enabled,
		"protocol": int(_local_info.get("protocol", NetProtocol.LAN_PROTOCOL)),
	}
	_broadcast(NetProtocol.CH_CONTROL, "start_match", fields)
	_broadcast(NetProtocol.CH_CONTROL, "load_level", {
		"generation": _generation, "level": 1, "roster": roster,
		"timer_enabled": _timer_enabled,
	})
	host_match_started.emit(_match_id, _generation, roster, _timer_enabled, 1)
	return {"ok": true, "error": "", "match_id": _match_id, "generation": _generation, "roster": roster}


func host_level_loaded(generation: int, level: int) -> bool:
	if generation != _generation or level != _barrier_level:
		return false
	if _phase != PHASE_STARTING and _phase != PHASE_LOADING_NEXT:
		return false
	_host_loaded = true
	_check_barrier()
	return true


func _check_barrier() -> void:
	if _phase != PHASE_STARTING and _phase != PHASE_LOADING_NEXT:
		return
	if _barrier_emitted or not _host_loaded:
		return
	for player in _players_by_id.values():
		if bool(player.get("host", false)):
			continue
		if not bool(player.get("connected", false)):
			continue
		if not bool(_load_pending.get(int(player["player_id"]), false)):
			return
	_barrier_emitted = true
	all_loaded.emit(_generation, _barrier_level)


func host_run_started() -> bool:
	if _phase != PHASE_STARTING and _phase != PHASE_LOADING_NEXT:
		return false
	if not _barrier_emitted:
		return false
	_phase = PHASE_RUNNING
	_phase_revision += 1
	_server_tick = 0
	_next_event_seq = 0
	_barrier_emitted = false
	for player in _players_by_id.values():
		if bool(player.get("host", false)) or not bool(player.get("connected", false)):
			continue
		var id := int(player["player_id"])
		_input_last_seq[id] = 0
		_input_mask[id] = 0
		_input_ms[id] = -1000000.0
		_pending_jumps[id] = []
		_jump_seen[id] = {"gen": _generation, "rev": _phase_revision, "ids": {}}
	_broadcast(NetProtocol.CH_CONTROL, "run_started", {
		"generation": _generation, "server_tick": _server_tick,
		"phase_revision": _phase_revision,
	})
	run_started.emit(_generation, _server_tick, _phase_revision)
	return true


func _clear_inputs() -> void:
	for id in _input_mask.keys():
		_input_mask[id] = 0
	for id in _pending_jumps.keys():
		_pending_jumps[id] = []


func host_pause_confirmed() -> bool:
	if _phase != PHASE_RUNNING:
		return false
	_phase = PHASE_PAUSED
	_phase_revision += 1
	_clear_inputs()
	_broadcast(NetProtocol.CH_CONTROL, "paused", {
		"generation": _generation, "server_tick": _server_tick,
		"phase_revision": _phase_revision,
	})
	paused_received.emit(_generation, _server_tick, _phase_revision)
	return true


func host_resume_confirmed() -> bool:
	if _phase != PHASE_PAUSED:
		return false
	_phase = PHASE_RUNNING
	_phase_revision += 1
	_clear_inputs()
	_broadcast(NetProtocol.CH_CONTROL, "resumed", {
		"generation": _generation, "server_tick": _server_tick,
		"phase_revision": _phase_revision,
	})
	resumed_received.emit(_generation, _server_tick, _phase_revision)
	return true


func host_begin_next_level(level: int, timer_enabled: bool) -> bool:
	if _phase != PHASE_RUNNING and _phase != PHASE_PAUSED:
		return false
	if level <= 0:
		return false
	_generation += 1
	_timer_enabled = timer_enabled
	_barrier_level = level
	_host_loaded = false
	_barrier_emitted = false
	_load_phase_started_ms = _now_ms
	_load_pending.clear()
	for player in _players_by_id.values():
		if bool(player.get("host", false)):
			continue
		if bool(player.get("connected", false)):
			_load_pending[int(player["player_id"])] = false
	_phase = PHASE_LOADING_NEXT
	_server_tick = 0
	_next_event_seq = 0
	_clear_inputs()
	var roster := get_roster()
	var fields := {
		"generation": _generation, "level": level, "roster": roster,
		"timer_enabled": _timer_enabled,
	}
	_broadcast(NetProtocol.CH_CONTROL, "load_level", fields)
	level_load_requested.emit(_generation, level, roster, _timer_enabled)
	return true


func host_cancel_start(reason: String) -> bool:
	if _phase != PHASE_STARTING:
		return false
	_generation += 1
	_phase = PHASE_LOBBY
	_match_id = ""
	_host_loaded = false
	_barrier_emitted = false
	_load_pending.clear()
	_clear_inputs()
	# Drop disconnected guests, reset readiness of the rest, free colours of
	# the ones that left (roster is rebuilt from living connections).
	for id in _players_by_id.keys().duplicate():
		var p: Dictionary = _players_by_id[id]
		if bool(p.get("host", false)):
			continue
		if not bool(p.get("connected", false)):
			_players_by_id.erase(id)
			_players_by_peer.erase(int(p["peer_id"]))
		else:
			p["ready"] = false
	_publish_lobby(reason)
	start_aborted.emit(reason)
	return true


func host_publish_snapshot(players: Array, platforms: Array, items: Array, collected: Array, shared_state: Dictionary, rules_state: Dictionary, rules_revision: int = 0) -> bool:
	if _phase != PHASE_RUNNING:
		return false
	_server_tick += 1
	var snap: Dictionary = NetProtocol.build_snapshot(
		_server_tick, _generation, _phase_revision, rules_revision,
		players, platforms, items, collected, shared_state, rules_state
	)
	_last_snapshot = snap
	var payload: PackedByteArray = NetProtocol.encode("snapshot", snap)
	for player in _players_by_id.values():
		if bool(player.get("host", false)) or not bool(player.get("connected", false)):
			continue
		_transport.send(int(player["peer_id"]), NetProtocol.CH_FAST, payload, false)
	return true


func host_send_event(type: String, fields: Dictionary = {}) -> bool:
	if _phase != PHASE_RUNNING or type == "":
		return false
	_next_event_seq += 1
	var event := {
		"event_seq": _next_event_seq,
		"server_tick": _server_tick,
		"generation": _generation,
		"phase_revision": _phase_revision,
		"type": type,
	}
	for key in fields.keys():
		if key == "event_seq" or key == "server_tick" or key == "generation" or key == "phase_revision" or key == "type":
			continue
		event[key] = fields[key]
	_broadcast(NetProtocol.CH_EVENT, "game_event", event)
	return true


func take_host_input(player_id: int) -> Dictionary:
	var result := {"held": {}, "pressed": {}}
	if _phase != PHASE_RUNNING:
		return result
	var last_ms := float(_input_ms.get(player_id, -1000000.0))
	if _now_ms - last_ms <= INPUT_HOLD_MS:
		result["held"] = NetProtocol.held_from_mask(int(_input_mask.get(player_id, 0)))
	var jumps: Array = _pending_jumps.get(player_id, [])
	if not jumps.is_empty():
		var pressed := {}
		for kind in jumps:
			if kind == "jump_strong" or kind == "jump_short":
				pressed[kind] = true
		result["pressed"] = pressed
		_pending_jumps[player_id] = []
	return result


func _host_handle_player_leave(player_id: int, reason: String) -> void:
	var player = _players_by_id.get(player_id, null)
	if player == null or bool(player.get("host", false)):
		return
	if not bool(player.get("connected", false)):
		return
	player["connected"] = false
	_input_mask[player_id] = 0
	_pending_jumps[player_id] = []
	_peer_connected_ms.erase(int(player["peer_id"]))
	if _phase == PHASE_LOBBY:
		_players_by_id.erase(player_id)
		_players_by_peer.erase(int(player["peer_id"]))
		_publish_lobby()
		peer_left.emit(player_id, reason)
		return
	if _phase == PHASE_STARTING:
		peer_left.emit(player_id, reason)
		host_cancel_start(reason)
		return
	if _phase == PHASE_LOADING_NEXT:
		peer_left.emit(player_id, reason)
		_check_barrier()
		return
	if _phase == PHASE_RUNNING or _phase == PHASE_PAUSED:
		peer_left.emit(player_id, reason)
		return
	if _phase == PHASE_FINISHING:
		_final_acked.erase(player_id)
		peer_left.emit(player_id, reason)
		if _final_acked.is_empty():
			_host_close_match("all_acked")
		return


func _host_finalize_payload(kind: String, reason: String, players: Array) -> Dictionary:
	return {
		"match_id": _match_id,
		"generation": _generation,
		"reason": reason,
		"players": players.duplicate(true),
	}


func host_finish(kind: String, reason: String, players: Array) -> bool:
	if _phase == PHASE_CLOSED or _phase == PHASE_LOBBY or _phase == PHASE_FINISHING:
		return false
	if kind != "ended" and kind != "cancelled":
		return false
	_phase = PHASE_FINISHING
	_final_kind = kind
	_final_payload = _host_finalize_payload(kind, reason, players)
	_final_sent_ms = _now_ms
	_final_acked.clear()
	for player in _players_by_id.values():
		if bool(player.get("host", false)) or not bool(player.get("connected", false)):
			continue
		_final_acked[int(player["player_id"])] = true
	var type := "match_ended" if kind == "ended" else "match_cancelled"
	for player in _players_by_id.values():
		if bool(player.get("host", false)) or not bool(player.get("connected", false)):
			continue
		_send_to_player(player, NetProtocol.CH_EVENT, type, _final_payload)
	if _final_acked.is_empty():
		_host_close_match("no_guests")
	return true


func get_final_payload() -> Dictionary:
	return _final_payload.duplicate(true)


func _host_close_match(reason: String) -> void:
	if _phase == PHASE_CLOSED:
		return
	_phase = PHASE_CLOSED
	_closed = true
	_close_transport()
	match_closed.emit()


func host_close_lobby(reason: String = "host_closed_lobby") -> bool:
	if _phase != PHASE_LOBBY:
		return false
	# Guests in the lobby have no match; match_cancelled tells them the lobby
	# is gone so they return to the connection screen.
	for player in _players_by_id.values():
		if bool(player.get("host", false)) or not bool(player.get("connected", false)):
			continue
		_send_to_player(player, NetProtocol.CH_EVENT, "match_cancelled", {
			"match_id": "", "generation": _generation, "reason": reason, "players": [],
		})
	# Keep the transport alive briefly so the reliable cancel messages can be
	# delivered before ENet is closed (the host has no ack for closing a lobby).
	_phase = PHASE_CLOSED
	_close_at_ms = _now_ms + 300.0
	lobby_closed.emit(reason)
	return true


# --- host: incoming messages ------------------------------------------------

func _host_on_message(peer_id: int, channel: int, msg: Dictionary) -> void:
	if _phase == PHASE_CLOSED:
		return
	var type := str(msg.get("t", ""))
	if not _players_by_peer.has(peer_id):
		if type == "join_request" and channel == NetProtocol.CH_CONTROL:
			_host_handle_join(peer_id, msg)
		return
	var player: Dictionary = _players_by_peer[peer_id]
	if not bool(player.get("connected", false)):
		return
	_peer_last_seen_ms[peer_id] = _now_ms
	var player_id := int(player["player_id"])
	if _phase == PHASE_FINISHING:
		_host_on_finishing_message(peer_id, channel, msg, player_id)
		return
	match type:
		"ping":
			if channel == NetProtocol.CH_CONTROL:
				_send(peer_id, NetProtocol.CH_CONTROL, "pong", {"nonce": _as_int(msg.get("nonce", 0), 0)})
		"pong":
			pass
		"leave":
			if channel == NetProtocol.CH_CONTROL:
				_host_handle_player_leave(player_id, "leave")
		"set_ready":
			if channel == NetProtocol.CH_CONTROL:
				_host_set_ready(player, _as_bool(msg.get("ready", false)))
		"request_color":
			if channel == NetProtocol.CH_CONTROL:
				_apply_guest_color_request(player, str(msg.get("color", "")))
		"input_state":
			if channel == NetProtocol.CH_FAST:
				_host_on_input_state(player_id, msg)
		"jump_request":
			if channel == NetProtocol.CH_EVENT:
				_host_on_jump_request(player_id, msg)
		"level_loaded":
			if channel == NetProtocol.CH_CONTROL:
				_host_on_level_loaded(player_id, msg)
		"join_request":
			pass  # already joined
		_:
			pass


func _host_on_finishing_message(peer_id: int, channel: int, msg: Dictionary, player_id: int) -> void:
	var type := str(msg.get("t", ""))
	if type == "result_ack" and channel == NetProtocol.CH_EVENT:
		var gen : int = _as_int(msg.get("generation", -1), -1)
		var mid := str(msg.get("match_id", ""))
		if gen == _generation and mid == _match_id and _final_acked.has(player_id):
			_final_acked.erase(player_id)
			final_acked.emit(player_id)
			if _final_acked.is_empty():
				_host_close_match("all_acked")
	elif type == "ping" and channel == NetProtocol.CH_CONTROL:
		_send(peer_id, NetProtocol.CH_CONTROL, "pong", {"nonce": _as_int(msg.get("nonce", 0), 0)})
	elif type == "leave" and channel == NetProtocol.CH_CONTROL:
		_host_handle_player_leave(player_id, "leave")


func _host_on_input_state(player_id: int, msg: Dictionary) -> void:
	if _phase != PHASE_RUNNING:
		return
	if not bool(_players_by_id.get(player_id, {}).get("connected", false)):
		return
	var gen : int = _as_int(msg.get("generation", -1), -1)
	var rev : int = _as_int(msg.get("phase_revision", -1), -1)
	if gen != _generation or rev != _phase_revision:
		return
	var seq : int = _as_int(msg.get("seq", 0), -1)
	if seq <= int(_input_last_seq.get(player_id, 0)):
		return
	_input_last_seq[player_id] = seq
	_input_mask[player_id] = _as_int(msg.get("held_mask", 0), 0)
	_input_ms[player_id] = _now_ms


func _host_on_jump_request(player_id: int, msg: Dictionary) -> void:
	if _phase != PHASE_RUNNING:
		return
	var player = _players_by_id.get(player_id, null)
	if player == null or not bool(player.get("connected", false)):
		return
	var gen : int = _as_int(msg.get("generation", -1), -1)
	var rev : int = _as_int(msg.get("phase_revision", -1), -1)
	if gen != _generation or rev != _phase_revision:
		return
	var event_id : int = _as_int(msg.get("event_id", 0), 0)
	if event_id <= 0:
		return
	var kind := str(msg.get("kind", ""))
	if kind != "jump_strong" and kind != "jump_short":
		return
	var seen: Dictionary = _jump_seen.get(player_id, {})
	if int(seen.get("gen", -1)) != gen or int(seen.get("rev", -1)) != rev:
		seen = {"gen": gen, "rev": rev, "ids": {}}
	var ids: Dictionary = seen["ids"]
	if ids.has(event_id):
		return
	ids[event_id] = true
	if ids.size() > JUMP_SEEN_LIMIT:
		var keys: Array = ids.keys()
		keys.sort()
		for i in range(keys.size() - JUMP_SEEN_LIMIT):
			ids.erase(keys[i])
	_jump_seen[player_id] = seen
	var jumps: Array = _pending_jumps.get(player_id, [])
	jumps.append(kind)
	_pending_jumps[player_id] = jumps


func _host_on_level_loaded(player_id: int, msg: Dictionary) -> void:
	if _phase != PHASE_STARTING and _phase != PHASE_LOADING_NEXT:
		return
	var gen : int = _as_int(msg.get("generation", -1), -1)
	var level : int = _as_int(msg.get("level", -1), -1)
	if gen != _generation or level != _barrier_level:
		return
	_load_pending[player_id] = true
	_check_barrier()


# --- guest: outgoing requests ----------------------------------------------

func guest_set_ready(ready: bool) -> bool:
	if is_host or _phase != PHASE_LOBBY or not _has_joined:
		return false
	return _send(1, NetProtocol.CH_CONTROL, "set_ready", {"ready": ready})


func guest_request_color(color_id: String) -> bool:
	if is_host or _phase != PHASE_LOBBY or not _has_joined:
		return false
	return _send(1, NetProtocol.CH_CONTROL, "request_color", {"color": color_id})


func guest_level_loaded(generation: int, level: int) -> bool:
	if is_host or generation != _generation or level != _expected_level:
		return false
	if _phase != PHASE_LOADING and _phase != PHASE_STARTING:
		return false
	_guest_level_sent = true
	return _send(1, NetProtocol.CH_CONTROL, "level_loaded", {"generation": generation, "level": level})


func guest_send_input(held: Dictionary) -> bool:
	if is_host or _phase != PHASE_RUNNING:
		return false
	_input_seq += 1
	return _send(1, NetProtocol.CH_FAST, "input_state", {
		"generation": _generation,
		"phase_revision": _phase_revision,
		"seq": _input_seq,
		"held_mask": NetProtocol.make_input_mask(held),
	})


func guest_press_jump(kind: String) -> bool:
	if is_host or _phase != PHASE_RUNNING:
		return false
	if kind != "jump_strong" and kind != "jump_short":
		return false
	_jump_event_id += 1
	return _send(1, NetProtocol.CH_EVENT, "jump_request", {
		"generation": _generation,
		"phase_revision": _phase_revision,
		"event_id": _jump_event_id,
		"kind": kind,
	})


func guest_leave() -> void:
	if is_host:
		return
	if _has_joined and _phase != PHASE_CLOSED:
		_send(1, NetProtocol.CH_CONTROL, "leave", {})
	_phase = PHASE_CLOSED
	_has_joined = false
	_close_transport()
	session_closed.emit("left")


func shutdown() -> void:
	if _closed:
		return
	_closed = true
	_phase = PHASE_CLOSED
	_joining = false
	_close_transport()
	_disconnect_transport()


# --- guest: incoming messages ----------------------------------------------

func _set_lobby_state(state: Dictionary) -> bool:
	if typeof(state) != TYPE_DICTIONARY:
		return false
	var rev : int = _as_int(state.get("revision", -1), -1)
	if rev < 0:
		return false
	if rev <= _lobby_revision:
		return false
	_lobby_revision = rev
	_lobby_snapshot = state.duplicate(true)
	var options = state.get("options", {})
	if typeof(options) == TYPE_DICTIONARY:
		_timer_enabled = _as_bool(options.get("timer_enabled", _timer_enabled), _timer_enabled)
	var players = state.get("players", [])
	if typeof(players) == TYPE_ARRAY:
		for p in players:
			if typeof(p) != TYPE_DICTIONARY:
				continue
			if _as_int(p.get("player_id", -1), -1) == _local_player_id:
				_local_color = str(p.get("color", _local_color))
	return true


func _reset_match_filters() -> void:
	_last_snapshot = {}
	_last_snapshot_tick = -1
	_last_rules_revision = -1
	_last_event_tick = -1
	_last_event_seq = 0


func _guest_on_message(peer_id: int, channel: int, msg: Dictionary) -> void:
	if peer_id != 1:
		return  # only the host is authoritative
	var type := str(msg.get("t", ""))
	# The final event is absorbing: afterwards only a repeated final event is
	# accepted, solely to repeat result_ack. Everything else is ignored.
	if _phase == PHASE_FINISHED or _final_result.size() > 0:
		if type == "match_ended" or type == "match_cancelled":
			_guest_resend_ack()
		return
	_guest_last_seen_ms = _now_ms
	match type:
		"join_accepted":
			if _joining and channel == NetProtocol.CH_CONTROL:
				_guest_on_join_accepted(msg)
		"join_rejected":
			if channel == NetProtocol.CH_CONTROL:
				_guest_on_join_rejected(msg)
		"lobby_state":
			if channel == NetProtocol.CH_CONTROL:
				var was_phase := _phase
				var had_match := _match_id != ""
				if _set_lobby_state(msg.get("lobby_state", msg)):
					if was_phase == PHASE_STARTING or was_phase == PHASE_LOADING or was_phase == PHASE_LOBBY:
						_phase = PHASE_LOBBY
						_match_id = ""
						_guest_level_sent = false
					if _has_joined:
						lobby_updated.emit(_lobby_snapshot.duplicate(true))
						if had_match and was_phase != PHASE_LOBBY:
							returned_to_lobby.emit(str(msg.get("reason", "")))
		"start_match":
			if channel == NetProtocol.CH_CONTROL:
				_guest_on_start_match(msg)
		"load_level":
			if channel == NetProtocol.CH_CONTROL:
				_guest_on_load_level(msg)
		"run_started":
			if channel == NetProtocol.CH_CONTROL:
				_guest_on_run_started(msg)
		"snapshot":
			if channel == NetProtocol.CH_FAST:
				_guest_on_snapshot(msg)
		"game_event":
			if channel == NetProtocol.CH_EVENT:
				_guest_on_game_event(msg)
		"paused":
			if channel == NetProtocol.CH_CONTROL:
				_guest_on_paused(msg)
		"resumed":
			if channel == NetProtocol.CH_CONTROL:
				_guest_on_resumed(msg)
		"match_ended", "match_cancelled":
			if channel == NetProtocol.CH_EVENT:
				_guest_on_final(type, msg)
		"ping":
			if channel == NetProtocol.CH_CONTROL:
				_send(1, NetProtocol.CH_CONTROL, "pong", {"nonce": _as_int(msg.get("nonce", 0), 0)})
		"pong":
			pass
		_:
			pass


func _guest_on_join_accepted(msg: Dictionary) -> void:
	var pid : int = _as_int(msg.get("player_id", 0), 0)
	if pid <= 0:
		return
	var state = msg.get("lobby_state", {})
	if typeof(state) != TYPE_DICTIONARY:
		state = {}
	# join_accepted carries the first lobby_state: force its revision in.
	_lobby_revision = -1
	_set_lobby_state(state)
	if _lobby_snapshot.is_empty():
		_lobby_snapshot = state.duplicate(true)
		_lobby_revision = _as_int(state.get("revision", 0), 0)
	_joining = false
	_has_joined = true
	_local_player_id = pid
	_local_color = str(msg.get("assigned_color", "orange"))
	_phase = PHASE_LOBBY
	_guest_last_seen_ms = _now_ms
	lobby_updated.emit(_lobby_snapshot.duplicate(true))
	joined.emit(pid, _local_color, _lobby_snapshot.duplicate(true))


func _guest_on_join_rejected(msg: Dictionary) -> void:
	var code := str(msg.get("code", "bad_request"))
	var message := str(msg.get("message", ""))
	if _joining:
		_joining = false
		_phase = PHASE_CLOSED
		_last_error = code
		join_rejected.emit(code, message)
		session_closed.emit(code)
		_close_transport()
		return
	# In the lobby this is a rejected colour request: stay in the lobby and
	# apply the attached (or already current) list, even when its revision is
	# equal to the one already known (the list is the authoritative answer to
	# the rejected request and the UI must still refresh).
	var state = msg.get("lobby_state", null)
	if typeof(state) == TYPE_DICTIONARY and not state.is_empty():
		var rev: int = _as_int(state.get("revision", -1), -1)
		if rev >= 0 and rev <= _lobby_revision:
			_lobby_revision = rev - 1
		if _set_lobby_state(state):
			lobby_updated.emit(_lobby_snapshot.duplicate(true))
	join_rejected.emit(code, message)


func _guest_on_start_match(msg: Dictionary) -> void:
	if not _has_joined:
		return
	if _phase != PHASE_LOBBY and _phase != PHASE_STARTING:
		return
	var protocol : int = _as_int(msg.get("protocol", -1), -1)
	if protocol != int(_local_info.get("protocol", NetProtocol.LAN_PROTOCOL)):
		host_error.emit("start_match protocol mismatch")
		return
	var gen : int = _as_int(msg.get("generation", -1), -1)
	var mid := str(msg.get("match_id", ""))
	var roster = msg.get("roster", [])
	if gen <= 0 or mid == "" or typeof(roster) != TYPE_ARRAY:
		return
	_match_id = mid
	_generation = gen
	_timer_enabled = _as_bool(msg.get("timer_enabled", _timer_enabled), _timer_enabled)
	_phase = PHASE_STARTING
	_guest_level_sent = false
	_final_result = {}
	_input_seq = 0
	_jump_event_id = 0
	_reset_match_filters()
	match_start_received.emit(_match_id, _generation, roster.duplicate(true), _timer_enabled)


func _guest_on_load_level(msg: Dictionary) -> void:
	# load_level arrives on the first start (STARTING) and on every next level,
	# where the guest is still RUNNING or PAUSED until it starts loading.
	if _phase != PHASE_STARTING and _phase != PHASE_LOADING and _phase != PHASE_RUNNING and _phase != PHASE_PAUSED:
		return
	var gen : int = _as_int(msg.get("generation", -1), -1)
	var level : int = _as_int(msg.get("level", 0), 0)
	# On a next level the host bumps the generation before sending load_level;
	# the guest adopts it. An older generation is stale and ignored.
	if gen <= 0 or gen < _generation or level <= 0:
		return
	_generation = gen
	var roster = msg.get("roster", [])
	if typeof(roster) != TYPE_ARRAY:
		return
	_expected_level = level
	_guest_level_sent = false
	_guest_load_started_ms = _now_ms
	_timer_enabled = _as_bool(msg.get("timer_enabled", _timer_enabled), _timer_enabled)
	_phase = PHASE_LOADING
	level_load_requested.emit(_generation, level, roster.duplicate(true), _timer_enabled)


func _guest_on_run_started(msg: Dictionary) -> void:
	if _phase != PHASE_LOADING and _phase != PHASE_STARTING:
		return
	var gen : int = _as_int(msg.get("generation", -1), -1)
	if gen != _generation:
		return
	var rev : int = _as_int(msg.get("phase_revision", -1), -1)
	if rev < 0:
		return
	_phase = PHASE_RUNNING
	_phase_revision = rev
	_server_tick = _as_int(msg.get("server_tick", 0), 0)
	_reset_match_filters()
	run_started.emit(_generation, _server_tick, _phase_revision)


func _guest_on_snapshot(msg: Dictionary) -> void:
	if _phase != PHASE_RUNNING:
		return
	if not NetProtocol.validate_snapshot(msg):
		return
	var gen : int = _as_int(msg.get("generation", -1), -1)
	var rev : int = _as_int(msg.get("phase_revision", -1), -1)
	if gen != _generation or rev != _phase_revision:
		return
	var tick : int = _as_int(msg.get("server_tick", -1), -1)
	var rules_rev : int = _as_int(msg.get("rules_revision", -1), -1)
	if tick <= _last_snapshot_tick:
		return
	if rules_rev < _last_rules_revision:
		return
	if tick < _last_event_tick:
		return
	_last_snapshot_tick = tick
	_last_rules_revision = rules_rev
	_server_tick = tick
	_last_snapshot = msg.duplicate(true)
	snapshot_received.emit(msg)


func _guest_on_game_event(msg: Dictionary) -> void:
	if _phase != PHASE_RUNNING:
		return
	var gen : int = _as_int(msg.get("generation", -1), -1)
	var rev : int = _as_int(msg.get("phase_revision", -1), -1)
	if gen != _generation or rev != _phase_revision:
		return
	var seq : int = _as_int(msg.get("event_seq", 0), 0)
	if seq <= 0 or seq <= _last_event_seq:
		return
	var tick : int = _as_int(msg.get("server_tick", 0), 0)
	_last_event_seq = seq
	if tick > _last_event_tick:
		_last_event_tick = tick
	game_event_received.emit(msg)


func _guest_on_paused(msg: Dictionary) -> void:
	if _phase != PHASE_RUNNING:
		return
	var gen : int = _as_int(msg.get("generation", -1), -1)
	if gen != _generation:
		return
	var rev : int = _as_int(msg.get("phase_revision", -1), -1)
	if rev < 0:
		return
	_phase = PHASE_PAUSED
	_phase_revision = rev
	_server_tick = _as_int(msg.get("server_tick", _server_tick), _server_tick)
	paused_received.emit(_generation, _server_tick, _phase_revision)


func _guest_on_resumed(msg: Dictionary) -> void:
	if _phase != PHASE_PAUSED:
		return
	var gen : int = _as_int(msg.get("generation", -1), -1)
	if gen != _generation:
		return
	var rev : int = _as_int(msg.get("phase_revision", -1), -1)
	if rev < 0:
		return
	_phase = PHASE_RUNNING
	_phase_revision = rev
	_server_tick = _as_int(msg.get("server_tick", _server_tick), _server_tick)
	resumed_received.emit(_generation, _server_tick, _phase_revision)


func _guest_on_final(type: String, msg: Dictionary) -> void:
	var gen : int = _as_int(msg.get("generation", -1), -1)
	var mid := str(msg.get("match_id", ""))
	var reason := str(msg.get("reason", ""))
	# A cancelled lobby (no match) simply ends the lobby.
	if (_phase == PHASE_LOBBY or _phase == PHASE_STARTING or _phase == PHASE_LOADING) and (mid == "" or mid != _match_id):
		_phase = PHASE_CLOSED
		_last_error = reason
		lobby_closed.emit(reason)
		session_closed.emit(reason)
		_close_transport()
		return
	if mid != _match_id:
		return
	if _phase != PHASE_STARTING and _phase != PHASE_LOADING and _phase != PHASE_RUNNING and _phase != PHASE_PAUSED:
		return
	# The final event belongs to the current match_id on a reliable channel.
	# During LOADING_NEXT the host may bump the generation before cancelling
	# (host build failure); the guest may not have received load_level yet, so
	# a final for the current match is accepted regardless of that gap.
	if gen > _generation:
		_generation = gen
	_phase = PHASE_FINISHED
	_final_result = msg.duplicate(true)
	_guest_resend_ack()
	if type == "match_ended":
		match_ended_received.emit(_final_result.duplicate(true))
	else:
		match_cancelled_received.emit(_final_result.duplicate(true))


func _guest_resend_ack() -> void:
	_send(1, NetProtocol.CH_EVENT, "result_ack", {
		"generation": _generation, "match_id": _match_id,
	})


# --- guest: accessors -------------------------------------------------------

func get_roster_from_lobby() -> Array:
	var players = _lobby_snapshot.get("players", [])
	return players.duplicate(true) if typeof(players) == TYPE_ARRAY else []
