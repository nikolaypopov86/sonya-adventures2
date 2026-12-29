extends Node
## NetworkFlow: orchestrates the LAN scenario around NetworkSession. It owns
## the transport, the LAN discovery, the host's own Go sidecar client and rules
## adapter, the NetworkWorld and the match FSM integration. There are no
## autoloads; App creates one NetworkFlow for the duration of a network session
## and frees it on return to the menu.
##
## Signals are the UI seam: screens/App react to them and call the host_*/guest_*
## methods. The heavy lifting of phases, generations, filtering and timeouts is
## in NetworkSession (network_session.gd); world simulation is in NetworkWorld;
## Go rule ordering/races are in HostRulesAdapter. This file glues them.

const NetProtocol := preload("res://net/net_protocol.gd")
const ENetTransportScript := preload("res://net/enet_transport.gd")
const LoopbackTransportScript := preload("res://net/loopback_transport.gd")
const LanDiscoveryScript := preload("res://net/lan_discovery.gd")
const LanSecurityScript := preload("res://net/lan_security.gd")
const LanIdentityClientScript := preload("res://net/lan_identity_client.gd")
const NetworkSessionScript := preload("res://net/network_session.gd")
const HostRulesAdapterScript := preload("res://net/host_rules.gd")
const NetworkWorldScript := preload("res://world/network_world.gd")
const ProcessSupervisorScript := preload("res://app/process_supervisor.gd")
const SessionClientScript := preload("res://app/session_client.gd")
const PlayerName := preload("res://net/player_name.gd")

signal lobby_changed(state: Dictionary)
signal status_message(text: String)
signal join_failed(code: String, message: String)
signal world_ready(world: Node, level: int)
signal match_running()
signal paused_for_ui()
signal resumed_for_ui()
signal match_result_for_ui(kind: String, reason: String, players: Array)
signal network_error(message: String)
signal flow_closed(reason: String)
signal discovered_games_changed(games: Array)
## Guest: identity was fetched and the fruit sequence is ready for explicit
## user confirmation. No ENet connection exists at this point.
signal join_identity_ready(sequence: Array, host_label: String, address: String, port: int)

const HOST_LABEL := "Хозяин"

var app = null
var auto_poll := true

var transport_factory: Callable = Callable()     # tests override with Loopback
var discovery_factory: Callable = Callable()     # null Callable -> default LAN discovery
var identity_factory: Callable = Callable()      # tests override the per-lobby identity

var _mode := ""
var _local_player_name := ""
var _transport = null
var _session = null
var _discovery = null
var _discovery_port := NetProtocol.DEFAULT_DISCOVERY_PORT
var _discovery_warning := ""
var _browser_active := false
var _lobby_identity: Dictionary = {}
var _identity_client = null
var _pending_pairing: Dictionary = {}

# host Go sidecar
var _supervisor = null
var _client = null
var _rules = null
var _last_rules_view: Dictionary = {}
var _go_ready := false
var _all_loaded := false
var _all_loaded_gen := -1
var _level_ready_sent := false
var _pause_requested := false
var _resume_requested := false
var _timer_enabled := false
var _port := NetProtocol.DEFAULT_PORT
var _match_closed_emitted := false
var _flow_closed_emitted := false

# guest
var _guest_got_final := false
var _guest_join_failed := false
var _guest_last_level := 0

var _world = null
var _closed := false
var _fatal_guard := false


func setup(p_app) -> void:
	app = p_app


func _exit_tree() -> void:
	# Safety net when the flow is freed without an explicit shutdown (tests,
	# abrupt scene teardown): release sockets, discovery and the sidecar.
	if _closed:
		return
	_closed = true
	if _session != null:
		_session.shutdown()
		_session = null
	if _rules != null:
		_rules = null
	if _client != null and is_instance_valid(_client):
		_client.shutdown()
		_client = null
	if _supervisor != null and is_instance_valid(_supervisor):
		_supervisor.stop()
		_supervisor = null
	_close_identity_client()
	_pending_pairing = {}
	_stop_discovery()
	_close_transport()


func _process(delta: float) -> void:
	if auto_poll and not _closed:
		poll_network(delta * 1000.0)


## Advances session/transport/rules/discovery by delta_ms. In headless tests
## auto_poll is disabled and this is called together with Loopback Hub.advance.
func poll_network(delta_ms: float) -> void:
	var d := delta_ms / 1000.0
	if _session != null:
		_session.poll(d)
	if _rules != null:
		_rules.poll(d)
	if _identity_client != null:
		_identity_client.poll(delta_ms)
	if _discovery != null:
		_discovery.poll(d)


# --- helpers ----------------------------------------------------------------

func _get_local_info() -> Dictionary:
	var info := {
		"protocol": NetProtocol.LAN_PROTOCOL,
		"app_build_id": "",
		"content_fingerprint": "",
	}
	if FileAccess.file_exists("res://content/build_info.json"):
		var parsed = JSON.parse_string(FileAccess.get_file_as_string("res://content/build_info.json"))
		if typeof(parsed) == TYPE_DICTIONARY:
			info["app_build_id"] = str(parsed.get("app_build_id", ""))
			info["content_fingerprint"] = str(parsed.get("content_fingerprint", ""))
	return info


func _new_transport():
	if transport_factory.is_valid():
		return transport_factory.call()
	return ENetTransportScript.new()


func _new_discovery():
	if discovery_factory.is_valid():
		return discovery_factory.call()
	return LanDiscoveryScript.new()


func _new_lobby_identity() -> Dictionary:
	if identity_factory.is_valid():
		var made = identity_factory.call()
		return made if typeof(made) == TYPE_DICTIONARY else {}
	return LanSecurityScript.generate_identity()


## An identity is usable only if it carries a real key/certificate pair and its
## fruit sequence is exactly what the certificate derives. This also guards
## tests and future identity factories from introducing a parallel sequence.
func _valid_lobby_identity(identity: Dictionary) -> bool:
	if typeof(identity) != TYPE_DICTIONARY or identity.is_empty():
		return false
	if not bool(identity.get("ok", true)):
		return false
	if identity.get("key", null) == null or identity.get("cert", null) == null:
		return false
	var pem = identity.get("cert_pem", null)
	if typeof(pem) != TYPE_STRING or str(pem) == "":
		return false
	var sequence = identity.get("sequence", null)
	if not LanSecurityScript.sequence_is_valid(sequence):
		return false
	return LanSecurityScript.fruit_sequence_from_pem(str(pem)) == sequence


func get_host_sequence() -> Array:
	var sequence = _lobby_identity.get("sequence", [])
	return sequence.duplicate() if typeof(sequence) == TYPE_ARRAY else []


func get_host_identity_cert_pem() -> String:
	return str(_lobby_identity.get("cert_pem", ""))


func _catalog():
	return app.catalog if app != null else null


func _audio():
	return app.audio if app != null else null


func _input_router():
	return app.input_router if app != null else null


func _teardown_world() -> void:
	if _world != null and is_instance_valid(_world):
		if _world.has_method("set_active"):
			_world.set_active(false)
		if _world.get_parent() != null:
			_world.get_parent().remove_child(_world)
		_world.queue_free()
	_world = null


func _teardown_host_go() -> void:
	if _rules != null:
		# Drop the local reference without sending close twice; shutdown below
		# stops the process and rejects pending callbacks.
		_rules = null
	if _client != null:
		if is_instance_valid(_client):
			_client.shutdown()
			_client.queue_free()
		_client = null
	if _supervisor != null:
		if is_instance_valid(_supervisor):
			_supervisor.stop()
			_supervisor.queue_free()
		_supervisor = null
	_go_ready = false
	_all_loaded = false
	_all_loaded_gen = -1
	_level_ready_sent = false
	_last_rules_view = {}


func _stop_discovery() -> void:
	if _discovery != null:
		if _discovery.has_method("stop_browser"):
			_discovery.stop_browser()
		if _discovery.has_method("stop_responder"):
			_discovery.stop_responder()
		_discovery = null
	_browser_active = false


func _close_transport() -> void:
	if _transport != null:
		if _transport.has_method("close"):
			_transport.close()
		_transport = null
	_lobby_identity = {}


func _disconnect_transport_session() -> void:
	if _session != null:
		# NetworkSession has no unbind method; shutdown closes transport and
		# drops its signal subscriptions only for the transport. We drop our
		# own connections to its signals in _disconnect_session_signals.
		_session.shutdown()
		_session = null


func _disconnect_session_signals() -> void:
	# Signals from a freed RefCounted session die with it. Signals from the
	# persistent transport are disconnected in NetworkSession.shutdown().
	pass


func _teardown_all(emit_closed: bool = false) -> void:
	_teardown_world()
	_teardown_host_go()
	if _session != null:
		# Host session shutdown closes connections; guest shutdown just closes.
		_session.shutdown()
		_session = null
	_close_identity_client()
	_pending_pairing = {}
	_stop_discovery()
	_close_transport()
	_mode = ""
	_local_player_name = ""
	_go_ready = false
	_all_loaded = false
	_level_ready_sent = false
	_pause_requested = false
	_resume_requested = false
	_match_closed_emitted = false
	_guest_got_final = false
	_guest_join_failed = false
	_fatal_guard = false
	if emit_closed:
		_emit_flow_closed("closed")


func _emit_flow_closed(reason: String) -> void:
	if _flow_closed_emitted:
		return
	_flow_closed_emitted = true
	flow_closed.emit(reason)


func _emit_lobby(state: Dictionary = {}) -> void:
	if state.is_empty() and _session != null:
		state = _session.get_lobby_state()
	lobby_changed.emit(state)


func _is_host() -> bool:
	return _mode == "host"


func _discovery_info() -> Dictionary:
	var connected := 1
	if _session != null:
		connected = _session.get_connected_count()
	var info := _get_local_info()
	info["players"] = connected
	info["max_players"] = NetProtocol.MAX_PLAYERS
	info["timer_enabled"] = _timer_enabled
	info["host_label"] = _local_player_name if _local_player_name != "" else HOST_LABEL
	return info


func _update_discovery_lobby(open: bool) -> void:
	if _discovery == null:
		return
	if _discovery.has_method("set_lobby"):
		_discovery.set_lobby(open, _discovery_info())


# --- host: lobby ------------------------------------------------------------

func create_lobby(port: int = NetProtocol.DEFAULT_PORT, timer_enabled: bool = false, discovery_port: int = NetProtocol.DEFAULT_DISCOVERY_PORT, enable_discovery: bool = true, player_name: String = "") -> Dictionary:
	_closed = false
	_teardown_all(false)
	_flow_closed_emitted = false
	_mode = "host"
	_local_player_name = PlayerName.validated_or(player_name, HOST_LABEL)
	_port = port
	_timer_enabled = timer_enabled
	_discovery_warning = ""
	_discovery_port = discovery_port
	# New ephemeral identity for every lobby. It is never persisted and is
	# released in _close_transport(); the fruit sequence is derived from it.
	var identity: Dictionary = _new_lobby_identity()
	if not _valid_lobby_identity(identity):
		_lobby_identity = {}
		_mode = ""
		return {"ok": false, "error": "lobby_identity_failed"}
	_lobby_identity = identity
	var t = _new_transport()
	if t == null:
		_lobby_identity = {}
		_mode = ""
		return {"ok": false, "error": "transport_unavailable"}
	var err: int = int(t.host(port, NetProtocol.MAX_PLAYERS, _lobby_identity))
	if err != OK:
		_lobby_identity = {}
		_mode = ""
		var error_code := "lobby_create_failed"
		if err == ERR_ALREADY_IN_USE:
			error_code = "port_in_use"
		elif err == ERR_UNAVAILABLE:
			error_code = "encryption_unavailable"
		return {"ok": false, "error": error_code, "code": err}
	_transport = t
	_session = NetworkSessionScript.new()
	_connect_host_signals()
	_session.setup_host(_transport, _get_local_info(), _local_player_name)
	if timer_enabled:
		_session.host_set_timer(true)
	# The responder socket carries both broadcast discovery and the mandatory
	# unicast identity/certificate endpoint. A lobby cannot open without it.
	_discovery = _new_discovery()
	_discovery.port = discovery_port
	if _discovery == null or not _discovery.has_method("start_responder") \
			or not _discovery.has_method("set_host_identity"):
		_teardown_all(false)
		_mode = ""
		return {"ok": false, "error": "identity_service_unavailable"}
	if _discovery.has_method("games_changed"):
		_discovery.games_changed.connect(func(games: Array) -> void: discovered_games_changed.emit(games))
	var derr: int = int(_discovery.start_responder(port, _discovery_info()))
	if derr != OK:
		_teardown_all(false)
		_mode = ""
		return {"ok": false, "error": "identity_port_busy", "code": derr}
	_discovery.set_host_identity(str(_lobby_identity.get("cert_pem", "")))
	# enable_discovery=false turns off broadcast answers only; identity requests
	# continue to be served while the lobby is open.
	_discovery.set_enabled(enable_discovery)
	_discovery.set_lobby(true, _discovery_info())
	return {
		"ok": true,
		"port": port,
		"lobby": _session.get_lobby_state(),
		"discovery_warning": _discovery_warning,
		"addresses": get_local_addresses(),
		"sequence": get_host_sequence(),
	}


func get_local_addresses() -> Array:
	var out: Array = []
	for addr in IP.get_local_addresses():
		var s := str(addr)
		if s.find(":") >= 0:
			continue  # IPv4 only in v1
		if s.begins_with("127.") or s == "0.0.0.0":
			continue
		if not out.has(s):
			out.append(s)
	if out.is_empty():
		out.append("127.0.0.1")
	return out


func get_discovery_warning() -> String:
	return _discovery_warning


func get_lobby_state() -> Dictionary:
	if _session == null:
		return {}
	return _session.get_lobby_state()


func get_mode() -> String:
	return _mode


func get_local_player_name() -> String:
	return _local_player_name


func get_world():
	return _world if _world != null and is_instance_valid(_world) else null


func set_hud_opacity(value: float) -> void:
	if _world != null and is_instance_valid(_world) and _world.has_method("set_hud_opacity"):
		_world.set_hud_opacity(value)


func _hud_panel_opacity() -> float:
	if app != null and app.has_method("hud_panel_opacity"):
		return float(app.hud_panel_opacity())
	return 0.92


func get_session():
	return _session


func get_rules():
	return _rules


func get_transport():
	return _transport


func get_phase() -> String:
	return _session.get_phase() if _session != null else "CLOSED"


func get_generation() -> int:
	return _session.get_generation() if _session != null else -1


func host_set_timer(enabled: bool) -> bool:
	if _session == null or not _is_host():
		return false
	if not _session.host_set_timer(enabled):
		return false
	_timer_enabled = enabled
	_update_discovery_lobby(true)
	return true


func host_request_color(color_id: String) -> Dictionary:
	if _session == null or not _is_host():
		return {"ok": false, "code": "not_in_lobby"}
	var res: Dictionary = _session.host_request_color(color_id)
	if res.is_empty():
		res = {"ok": false, "code": "not_in_lobby"}
	_update_discovery_lobby(true)
	return res


func host_start_match() -> Dictionary:
	if _session == null or not _is_host():
		return {"ok": false, "error": "not_in_lobby"}
	var res: Dictionary = _session.host_start_match()
	if bool(res.get("ok", false)):
		_update_discovery_lobby(false)
	return res


func host_cancel_start() -> bool:
	if _session == null or not _is_host():
		return false
	return _session.host_cancel_start("host_cancelled")


func host_close_lobby() -> bool:
	if _session == null or not _is_host():
		return false
	var ok: bool = _session.host_close_lobby()
	return ok


func host_pause() -> bool:
	if _session == null or not _is_host() or _session.get_phase() != "RUNNING":
		return false
	if _rules == null or _pause_requested:
		return false
	_pause_requested = true
	# Stop local tick/fact generation immediately; the adapter still finishes
	# already queued facts in order.
	if _world != null and is_instance_valid(_world):
		_world.set_active(false)
	_rules.send_pause()
	return true


func host_resume() -> bool:
	if _session == null or not _is_host() or _session.get_phase() != "PAUSED":
		return false
	if _rules == null or _resume_requested:
		return false
	_resume_requested = true
	_rules.send_resume()
	return true


func host_abort_match(reason: String = "host_aborted") -> bool:
	if _session == null or not _is_host():
		return false
	var phase: String = _session.get_phase()
	if not (phase in ["RUNNING", "PAUSED", "LOADING_NEXT", "STARTING"]):
		return false
	if phase == "STARTING":
		return host_cancel_start()
	var rows := _rows_from_rules_view(_rules.get_view() if _rules != null else _last_rules_view)
	var ok: bool = _session.host_finish("cancelled", reason, rows)
	if ok:
		_after_final_sent()
		match_result_for_ui.emit("cancelled", reason, rows)
	return ok


func host_disconnect() -> void:
	# Clean local shutdown without waiting for acks.
	_teardown_all(true)


# --- guest: joining ---------------------------------------------------------

func _connect_identity_client(client) -> void:
	if not client.identity_received.is_connected(_on_identity_received):
		client.identity_received.connect(_on_identity_received)
	if not client.identity_failed.is_connected(_on_identity_failed):
		client.identity_failed.connect(_on_identity_failed)


func _close_identity_client() -> void:
	if _identity_client == null:
		return
	if _identity_client.identity_received.is_connected(_on_identity_received):
		_identity_client.identity_received.disconnect(_on_identity_received)
	if _identity_client.identity_failed.is_connected(_on_identity_failed):
		_identity_client.identity_failed.disconnect(_on_identity_failed)
	_identity_client.cancel()
	_identity_client = null


## Begins a guest join by fetching the lobby certificate only. No ENet session
## or game-port traffic is created until confirm_join() is called explicitly.
func begin_join(
		address: String, port: int, preferred_color: String = "orange",
		player_name: String = "", identity_port: int = -1
) -> Dictionary:
	if _is_host():
		return {"ok": false, "error": "already_hosting"}
	var host := address.strip_edges()
	if host == "" or port < 1 or port > 65535:
		return {"ok": false, "error": "invalid_address"}
	var id_port := identity_port if identity_port >= 0 else _discovery_port
	if id_port < 1 or id_port > 65535:
		return {"ok": false, "error": "invalid_identity_port"}
	# A retry while another ENet session/transport exists tears the old attempt
	# down, but a live browser-only join screen keeps its discovery socket.
	if _session != null or _transport != null:
		_teardown_all(false)
	_close_identity_client()
	_pending_pairing = {}
	_flow_closed_emitted = false
	_mode = "guest"
	_local_player_name = PlayerName.validated_or(player_name, "")
	_guest_got_final = false
	_guest_join_failed = false
	var preferred := preferred_color if NetProtocol.validate_color_id(preferred_color) else "orange"
	var pending := {
		"address": host,
		"port": port,
		"identity_port": id_port,
		"preferred_color": preferred,
		"player_name": _local_player_name,
	}
	var client = LanIdentityClientScript.new()
	_connect_identity_client(client)
	var err: int = int(client.begin(host, port, id_port))
	if err != OK:
		client.cancel()
		if client.identity_received.is_connected(_on_identity_received):
			client.identity_received.disconnect(_on_identity_received)
		if client.identity_failed.is_connected(_on_identity_failed):
			client.identity_failed.disconnect(_on_identity_failed)
		_mode = ""
		return {"ok": false, "error": "identity_send_failed", "code": err}
	_identity_client = client
	_pending_pairing = pending
	return {"ok": true}


func _on_identity_received(result: Dictionary) -> void:
	if _mode != "guest" or _pending_pairing.is_empty():
		return
	_pending_pairing["cert_pem"] = str(result.get("cert_pem", ""))
	_pending_pairing["cert"] = result.get("cert", null)
	_pending_pairing["sequence"] = (result.get("sequence", []) as Array).duplicate()
	_pending_pairing["host_label"] = str(result.get("host_label", HOST_LABEL))
	_pending_pairing["address"] = str(result.get("address", _pending_pairing.get("address", "")))
	_pending_pairing["port"] = int(result.get("port", _pending_pairing.get("port", 0)))
	join_identity_ready.emit(
		(_pending_pairing["sequence"] as Array).duplicate(),
		str(_pending_pairing["host_label"]),
		str(_pending_pairing["address"]),
		int(_pending_pairing["port"])
	)


func _on_identity_failed(reason: String) -> void:
	if _mode != "guest" or _pending_pairing.is_empty():
		return
	_close_identity_client()
	_pending_pairing = {}
	_mode = ""
	join_failed.emit(reason, reason)


func has_pending_join() -> bool:
	if _is_host():
		return false
	if _identity_client != null or not _pending_pairing.is_empty():
		return true
	return _session != null and _session.get_local_player_id() == 0


func get_pairing_sequence() -> Array:
	var seq = _pending_pairing.get("sequence", [])
	return seq.duplicate() if typeof(seq) == TYPE_ARRAY else []


## Starts the pinned DTLS connection after the user explicitly confirmed the
## fruit sequence. The certificate comes only from the fetched identity; no
## sequence/salt from the wire is accepted.
func confirm_join() -> Dictionary:
	if _mode != "guest" or _pending_pairing.is_empty():
		return {"ok": false, "error": "identity_required"}
	var cert_pem := str(_pending_pairing.get("cert_pem", ""))
	var sequence = _pending_pairing.get("sequence", [])
	if cert_pem == "" or not LanSecurityScript.sequence_is_valid(sequence):
		return {"ok": false, "error": "identity_required"}
	var pairing := _pending_pairing.duplicate(true)
	_close_identity_client()
	# Stop the discovery browser/socket and release any prior attempt; the
	# pairing data is kept locally across the reset.
	_teardown_all(false)
	_closed = false
	_flow_closed_emitted = false
	_mode = "guest"
	_local_player_name = str(pairing.get("player_name", ""))
	_guest_got_final = false
	_guest_join_failed = false
	_fatal_guard = false
	var t = _new_transport()
	if t == null:
		_mode = ""
		return {"ok": false, "error": "transport_unavailable"}
	_transport = t
	_session = NetworkSessionScript.new()
	_connect_guest_signals()
	_session.setup_guest(
		_transport, _get_local_info(), str(pairing.get("preferred_color", "orange")), _local_player_name
	)
	var security := {"cert_pem": cert_pem, "sequence": (sequence as Array).duplicate()}
	var err: int = _session.join(str(pairing.get("address", "")), int(pairing.get("port", 0)), security)
	if err != OK:
		_mode = ""
		if _session != null:
			_session.shutdown()
			_session = null
		_close_transport()
		return {"ok": false, "error": "connect_failed", "code": err}
	return {"ok": true}


## Cancels only an unjoined guest attempt (identity fetch or ENet handshake).
## A guest already in a lobby leaves through guest_leave().
func cancel_join() -> void:
	if _is_host():
		return
	if _session != null and _session.get_local_player_id() > 0:
		return
	_close_identity_client()
	if _session != null:
		_session.shutdown()
		_session = null
	_close_transport()
	_pending_pairing = {}
	_mode = ""
	_guest_join_failed = false


func guest_set_ready(ready: bool) -> bool:
	if _session == null or _is_host():
		return false
	return _session.guest_set_ready(ready)


func guest_request_color(color_id: String) -> bool:
	if _session == null or _is_host():
		return false
	return _session.guest_request_color(color_id)


func guest_leave() -> void:
	if _session == null or _is_host():
		return
	_teardown_world()
	_close_identity_client()
	_pending_pairing = {}
	_session.guest_leave()
	_session = null
	_close_transport()
	_stop_discovery()
	_local_player_name = ""
	_emit_flow_closed("left")


func start_browser(discovery_port: int = NetProtocol.DEFAULT_DISCOVERY_PORT) -> int:
	if _discovery == null or not _discovery.has_method("start_browser"):
		_discovery = _new_discovery()
		_discovery.port = discovery_port
		if _discovery.has_method("games_changed"):
			_discovery.games_changed.connect(func(games: Array) -> void: discovered_games_changed.emit(games))
		elif _discovery.has_signal("games_changed"):
			_discovery.games_changed.connect(func(games: Array) -> void: discovered_games_changed.emit(games))
	_discovery.port = discovery_port
	_discovery.enabled = true
	var err: int = int(_discovery.start_browser())
	if err == OK:
		_browser_active = true
	return err


func stop_browser() -> void:
	if _discovery != null and _browser_active:
		_discovery.stop_browser()
	_browser_active = false


func get_discovered_games() -> Array:
	if _discovery == null or not _browser_active:
		return []
	return _discovery.get_games()


func is_browser_active() -> bool:
	return _browser_active


# --- host: signal wiring ----------------------------------------------------

func _connect_host_signals() -> void:
	_session.lobby_updated.connect(_on_session_lobby_updated)
	_session.host_match_started.connect(_on_session_host_match_started)
	_session.start_aborted.connect(_on_session_start_aborted)
	_session.level_load_requested.connect(_on_session_level_load_requested)
	_session.all_loaded.connect(_on_session_all_loaded)
	_session.run_started.connect(_on_session_run_started)
	_session.paused_received.connect(_on_session_paused)
	_session.resumed_received.connect(_on_session_resumed)
	_session.peer_left.connect(_on_session_peer_left)
	_session.match_closed.connect(_on_session_match_closed)
	_session.lobby_closed.connect(_on_session_lobby_closed)
	_session.transport_error.connect(_on_session_transport_error)
	_session.host_error.connect(_on_session_host_error)


func _connect_guest_signals() -> void:
	_session.joined.connect(_on_session_joined)
	_session.join_rejected.connect(_on_session_join_rejected)
	_session.lobby_updated.connect(_on_session_lobby_updated)
	_session.returned_to_lobby.connect(_on_session_returned_to_lobby)
	_session.match_start_received.connect(_on_session_match_start_received)
	_session.level_load_requested.connect(_on_session_level_load_requested)
	_session.run_started.connect(_on_session_run_started)
	_session.snapshot_received.connect(_on_session_snapshot_received)
	_session.game_event_received.connect(_on_session_game_event_received)
	_session.paused_received.connect(_on_session_paused)
	_session.resumed_received.connect(_on_session_resumed)
	_session.match_ended_received.connect(_on_session_match_ended_received)
	_session.match_cancelled_received.connect(_on_session_match_cancelled_received)
	_session.lobby_closed.connect(_on_session_lobby_closed)
	_session.session_closed.connect(_on_session_session_closed)
	_session.host_error.connect(_on_session_host_error)


# --- host: session handlers -------------------------------------------------

func _on_session_lobby_updated(state: Dictionary) -> void:
	if _is_host():
		_update_discovery_lobby(true)
	_emit_lobby(state)


func _on_session_host_match_started(match_id: String, generation: int, roster: Array, timer_enabled: bool, level: int) -> void:
	_timer_enabled = timer_enabled
	_go_ready = false
	_all_loaded = false
	_all_loaded_gen = -1
	_level_ready_sent = false
	_pause_requested = false
	_resume_requested = false
	_last_rules_view = {}
	_start_host_go(timer_enabled, roster)
	_build_host_world(generation, level, roster)


func _start_host_go(timer_enabled: bool, roster: Array) -> void:
	var ids: Array = []
	for entry in roster:
		ids.append(int(entry.get("player_id", 0)))
	_supervisor = ProcessSupervisorScript.new()
	_supervisor.name = "NetworkGoSupervisor"
	add_child(_supervisor)
	_client = SessionClientScript.new()
	_client.name = "NetworkGoClient"
	add_child(_client)
	_client.setup(_supervisor)
	_client.transport_failed.connect(_on_go_transport_failed)
	_rules = HostRulesAdapterScript.new()
	_rules.setup(_client)
	_connect_rules_signals()
	_client.initialize(func(_result: Dictionary, error: Dictionary) -> void:
		if not error.is_empty():
			_fatal("Не удалось запустить игровой сервер: " + str(error.get("message", "")))
			return
		if _rules == null:
			return
		_rules.start(timer_enabled, ids, func(_res: Dictionary, err: Dictionary) -> void:
			if not err.is_empty():
				_fatal("Не удалось создать кооперативную сессию: " + str(err.get("message", "")))
				return
			_go_ready = true
			_host_try_level_ready()
		)
	)


func _connect_rules_signals() -> void:
	_rules.view_changed.connect(_on_rules_view_changed)
	_rules.waiting_level.connect(_on_rules_waiting_level)
	_rules.match_result.connect(_on_rules_match_result)
	_rules.desync.connect(_on_rules_desync)
	_rules.command_failed.connect(_on_rules_command_failed)
	_rules.transport_problem.connect(_on_rules_transport_problem)


func _build_host_world(generation: int, level: int, roster: Array) -> void:
	_teardown_world()
	if _catalog() == null:
		_on_host_world_build_failed("content catalog is missing")
		return
	var world = NetworkWorldScript.new()
	world.name = "NetworkWorld"
	world.build_failed.connect(_on_host_world_build_failed)
	world.snapshot_fields.connect(_on_world_snapshot_fields)
	world.world_event.connect(_on_world_event)
	world.local_eliminated.connect(_on_world_local_status)
	world.local_at_exit.connect(_on_world_local_status)
	_world = world
	world.configure_host(
		_catalog(), level, roster, 1, _input_router(), _rules, _session, _audio(),
		_session.get_match_id(), _hud_panel_opacity()
	)
	add_child(world)
	if _world != world or not is_instance_valid(world):
		return
	if not world.level_ready:
		# The deferred build_failed path reports the error; if the world failed
		# synchronously without emitting, handle it here.
		if str(world.build_error) != "":
			_on_host_world_build_failed(str(world.build_error))
		return
	if _rules != null and not _last_rules_view.is_empty():
		world.apply_rules_view(_last_rules_view)
	world_ready.emit(world, level)
	_session.host_level_loaded(generation, level)


func _on_host_world_build_failed(message: String) -> void:
	if _session == null or not _is_host():
		return
	var phase: String = _session.get_phase()
	if phase == "STARTING":
		# First start is all or nothing: Go closes, the generation changes,
		# the remaining guests return to the lobby (fresh lobby_state).
		_session.host_cancel_start("host_build_failed")
		network_error.emit("Не удалось загрузить уровень: " + message)
	elif phase == "LOADING_NEXT":
		# In a running match the host failure cancels the match for everyone.
		var rows := _rows_from_rules_view(_rules.get_view() if _rules != null else _last_rules_view)
		if _session.host_finish("cancelled", "host_build_failed", rows):
			_after_final_sent()
			network_error.emit("Не удалось загрузить уровень: " + message)
		else:
			_fatal("Не удалось загрузить уровень: " + message)
	else:
		_fatal("Не удалось загрузить уровень: " + message)


func _on_session_start_aborted(reason: String) -> void:
	_teardown_world()
	_teardown_host_go()
	_pause_requested = false
	_resume_requested = false
	_level_ready_sent = false
	_update_discovery_lobby(true)
	status_message.emit(_start_abort_text(reason))
	_emit_lobby(_session.get_lobby_state())


func _start_abort_text(reason: String) -> String:
	match reason:
		"host_cancelled":
			return "Запуск отменён хозяином"
		"host_build_failed":
			return "Не удалось загрузить уровень хозяина"
		"host_error":
			return "Ошибка игрового сервера хозяина"
		"load_timeout":
			return "Гость не успел загрузить уровень"
		_:
			return "Запуск отменён: гость покинул игру"


func _on_session_level_load_requested(generation: int, level: int, roster: Array, timer_enabled: bool) -> void:
	_timer_enabled = timer_enabled
	if _is_host():
		_level_ready_sent = false
		_build_host_world(generation, level, roster)
		return
	# Guest: build the replica level and report level_loaded.
	if _world != null and is_instance_valid(_world):
		_teardown_world()
	_guest_last_level = level
	if _catalog() == null:
		_session.transport_error.emit("content catalog is missing")
		return
	var world = NetworkWorldScript.new()
	world.name = "NetworkWorld"
	world.build_failed.connect(_on_guest_world_build_failed)
	_world = world
	world.configure_guest(
		_catalog(), level, roster, _session.get_local_player_id(), _input_router(),
		_session, _audio(), _hud_panel_opacity()
	)
	add_child(world)
	if _world != world or not is_instance_valid(world):
		return
	if not world.level_ready:
		if str(world.build_error) != "":
			_on_guest_world_build_failed(str(world.build_error))
		return
	world.set_active(false)
	world_ready.emit(world, level)
	_session.guest_level_loaded(generation, level)


func _on_guest_world_build_failed(message: String) -> void:
	# The guest could not build the level; the host excludes it by timeout or
	# a load error. Report locally so the user is not left on a black screen.
	_fatal("Не удалось загрузить уровень: " + message)


func _on_session_all_loaded(generation: int, level: int) -> void:
	_all_loaded = true
	_all_loaded_gen = generation
	_host_try_level_ready()


func _host_try_level_ready() -> void:
	if _session == null or not _is_host() or _rules == null:
		return
	var phase: String = _session.get_phase()
	if phase != "STARTING" and phase != "LOADING_NEXT":
		return
	if not _go_ready or not _all_loaded or _level_ready_sent:
		return
	if _all_loaded_gen != _session.get_generation():
		return
	_level_ready_sent = true
	_rules.send_level_ready()


func _on_session_run_started(generation: int, server_tick: int, phase_revision: int) -> void:
	if _world != null and is_instance_valid(_world):
		_world.set_active(true)
	if _input_router() != null and _input_router().has_method("reset"):
		_input_router().reset()
	_pause_requested = false
	_resume_requested = false
	match_running.emit()


func _on_session_paused(generation: int, server_tick: int, phase_revision: int) -> void:
	if _world != null and is_instance_valid(_world):
		_world.set_active(false)
		if _world.has_method("set_overlay_text"):
			_world.set_overlay_text("Игра приостановлена хозяином")
	if _input_router() != null and _input_router().has_method("reset"):
		_input_router().reset()
	paused_for_ui.emit()


func _on_session_resumed(generation: int, server_tick: int, phase_revision: int) -> void:
	if _world != null and is_instance_valid(_world):
		if _world.has_method("set_overlay_text"):
			_world.set_overlay_text("")
		_world.set_active(true)
	if _input_router() != null and _input_router().has_method("reset"):
		_input_router().reset()
	resumed_for_ui.emit()


func _on_session_peer_left(player_id: int, reason: String) -> void:
	if not _is_host() or _rules == null:
		return
	var phase: String = _session.get_phase()
	if phase == "RUNNING" or phase == "PAUSED" or phase == "LOADING_NEXT":
		_rules.send_player_left(player_id)


func _on_session_match_closed() -> void:
	if _match_closed_emitted:
		return
	_match_closed_emitted = true
	if _is_host():
		_stop_discovery()
		_teardown_host_go()
		_teardown_world()
		_close_transport()
		_emit_flow_closed("match_closed")


func _on_session_lobby_closed(reason: String) -> void:
	if _is_host():
		_stop_discovery()
		_emit_flow_closed(reason)
	else:
		_stop_discovery()
		_emit_flow_closed(reason)


func _on_session_transport_error(message: String) -> void:
	if _is_host():
		_fatal("Сетевая ошибка: " + message)
	else:
		# Guest connection failures surface through session_closed; keep this
		# for non-fatal transport reports.
		status_message.emit(message)


func _on_session_host_error(message: String) -> void:
	_fatal("Сетевая ошибка: " + message)


# --- host: rules adapter handlers -------------------------------------------

func _on_rules_view_changed(view: Dictionary) -> void:
	if not _is_host():
		return
	_last_rules_view = view.duplicate(true)
	if _world != null and is_instance_valid(_world):
		_world.apply_rules_view(view)
	var status := str(view.get("status", ""))
	var phase: String = _session.get_phase() if _session != null else ""
	if status == "running" and (phase == "STARTING" or phase == "LOADING_NEXT") and _level_ready_sent:
		if _session.host_run_started():
			_resume_requested = false
	elif status == "paused" and phase == "RUNNING" and _pause_requested:
		_pause_requested = false
		if _session.host_pause_confirmed():
			if _world != null and is_instance_valid(_world):
				_world.set_active(false)
			if _input_router() != null and _input_router().has_method("reset"):
				_input_router().reset()
			paused_for_ui.emit()
	elif status == "running" and phase == "PAUSED" and _resume_requested:
		_resume_requested = false
		if _session.host_resume_confirmed():
			if _world != null and is_instance_valid(_world):
				_world.set_active(true)
				if _world.has_method("set_overlay_text"):
					_world.set_overlay_text("")
			if _input_router() != null and _input_router().has_method("reset"):
				_input_router().reset()
			resumed_for_ui.emit()


func _on_rules_waiting_level(view: Dictionary) -> void:
	if not _is_host() or _session == null:
		return
	var phase: String = _session.get_phase()
	if phase != "RUNNING" and phase != "PAUSED":
		return
	_pause_requested = false
	_resume_requested = false
	var level := int(view.get("level", 0))
	if level <= 0:
		return
	if _session.host_begin_next_level(level, _timer_enabled):
		status_message.emit("Загрузка уровня %d…" % level)


func _rows_from_rules_view(view: Dictionary) -> Array:
	var rows: Array = []
	var players_arr = view.get("players", [])
	if typeof(players_arr) != TYPE_ARRAY:
		return rows
	var sorted: Array = players_arr.duplicate()
	sorted.sort_custom(func(a, b) -> bool: return int(a.get("id", 0)) < int(b.get("id", 0)))
	var roster_index := {}
	for entry in _session.get_roster() if _session != null else []:
		roster_index[int(entry.get("player_id", 0))] = entry
	for p in sorted:
		if typeof(p) != TYPE_DICTIONARY:
			continue
		var pid := int(p.get("id", 0))
		var r: Dictionary = roster_index.get(pid, {})
		var status_text := "в игре"
		if not bool(p.get("connected", false)):
			status_text = "отключился"
		elif bool(p.get("eliminated", false)):
			status_text = "выбыл"
		elif bool(p.get("at_exit", false)):
			status_text = "на выходе"
		rows.append({
			"player_id": pid,
			"label": str(r.get("label", "Хозяин" if pid == 1 else "Гость %d" % pid)),
			"color": str(r.get("color", "orange")),
			"score": int(p.get("score", 0)),
			"lives": int(p.get("lives", 0)),
			"status": status_text,
		})
	rows.sort_custom(func(a, b) -> bool:
		if int(a["score"]) == int(b["score"]):
			return int(a["player_id"]) < int(b["player_id"])
		return int(a["score"]) > int(b["score"]))
	return rows


func _on_rules_match_result(kind: String, view: Dictionary) -> void:
	if not _is_host() or _session == null:
		return
	_pause_requested = false
	_resume_requested = false
	var reason := str(view.get("reason", ""))
	var rows := _rows_from_rules_view(view)
	var ok: bool = _session.host_finish("ended", reason, rows)
	if ok:
		_after_final_sent()
		match_result_for_ui.emit("victory" if kind == "victory" else "game_over", reason, rows)


func _after_final_sent() -> void:
	# The final event is now in ENet's reliable queue; close the Go session
	# while keeping ENet open until acks (NetworkSession handles the acks).
	if _world != null and is_instance_valid(_world):
		_world.set_active(false)
	if _rules != null:
		_rules.force_terminal("final")
		_rules.close()
	if _client != null and _rules == null:
		_client.close_session()
	# Note: _rules stays referenced until host teardown so no extra signals
	# trigger actions; the process is stopped in _on_session_match_closed.


func _on_rules_desync(message: String) -> void:
	_abort_match_with_error("Рассинхрон правил игры: " + message)


func _on_rules_command_failed(_command_type: String, _error: Dictionary) -> void:
	# Rejected commands are resolved by the adapter through coop.snapshot; a
	# truly unexpected state ends the match via desync(), not here.
	pass


func _on_rules_transport_problem(message: String) -> void:
	_abort_match_with_error("Ошибка связи с игровым сервером: " + message)


func _on_go_transport_failed(message: String) -> void:
	_abort_match_with_error("Ошибка игрового сервера: " + message)


func _abort_match_with_error(message: String) -> void:
	if _session == null or not _is_host():
		_fatal(message)
		return
	var phase: String = _session.get_phase()
	if phase == "STARTING":
		_session.host_cancel_start("host_error")
		network_error.emit(message)
		return
	if phase == "RUNNING" or phase == "PAUSED" or phase == "LOADING_NEXT":
		# Abort the match for everyone with a clean match_cancelled event and
		# keep ENet open until the guests acknowledge it (do not tear the
		# transport down here, otherwise the final event would be lost).
		var rows := _rows_from_rules_view(_rules.get_view() if _rules != null else _last_rules_view)
		if _session.host_finish("cancelled", "host_error", rows):
			_after_final_sent()
			network_error.emit(message)
			return
	_fatal(message)


func _fatal(message: String) -> void:
	if _fatal_guard:
		return
	_fatal_guard = true
	_teardown_world()
	_teardown_host_go()
	_stop_discovery()
	if _session != null:
		# The match is aborted for everyone when possible; on fatal transport
		# errors there is nothing more to deliver.
		_session.shutdown()
		_session = null
	_close_transport()
	_mode = ""
	network_error.emit(message)


func _on_world_snapshot_fields(fields: Dictionary, rules_revision: int) -> void:
	if not _is_host() or _session == null:
		return
	_session.host_publish_snapshot(
		fields.get("players", []), fields.get("platforms", []), fields.get("items", []),
		fields.get("collected", []), fields.get("shared_state", {}),
		fields.get("rules_state", {}), rules_revision)


func _on_world_event(type: String, fields: Dictionary) -> void:
	if not _is_host() or _session == null:
		return
	_session.host_send_event(type, fields)


func _on_world_local_status(_player_id: int) -> void:
	pass  # overlay/labels are owned by NetworkWorld; UI reacts if needed


# --- guest: session handlers ------------------------------------------------

func _on_session_joined(_player_id: int, _assigned_color: String, state: Dictionary) -> void:
	_emit_lobby(state)


func _on_session_join_rejected(code: String, message: String) -> void:
	if _session != null and _session.get_local_player_id() == 0:
		# Rejected during the join handshake: return to the connect screen.
		_guest_join_failed = true
		_mode = ""
		if _session != null:
			_session.shutdown()
			_session = null
		_close_transport()
		join_failed.emit(code, message)
	else:
		# Colour rejection inside the lobby; the fresh lobby_state follows.
		status_message.emit(_join_reject_text(code, message))


func _join_reject_text(code: String, message: String) -> String:
	match code:
		"version_mismatch":
			return "Несовместимая версия игры"
		"build_mismatch":
			return "Несовместимая сборка игры"
		"content_mismatch":
			return "Несовместимый контент игры"
		"lobby_full":
			return "Лобби заполнено"
		"match_started":
			return "Матч уже начался"
		"color_taken":
			return "Цвет уже занят"
		"bad_request":
			return "Некорректный запрос"
		_:
			return message if message != "" else code


func _on_session_returned_to_lobby(reason: String) -> void:
	_teardown_world()
	_guest_got_final = false
	status_message.emit(_start_abort_text(reason))
	_emit_lobby(_session.get_lobby_state())


func _on_session_match_start_received(_match_id: String, _generation: int, _roster: Array, _timer_enabled: bool) -> void:
	status_message.emit("Загрузка уровня…")


func _on_session_snapshot_received(snapshot: Dictionary) -> void:
	if _world != null and is_instance_valid(_world) and _world.has_method("apply_snapshot"):
		_world.apply_snapshot(snapshot)


func _on_session_game_event_received(_event: Dictionary) -> void:
	pass  # snapshots carry the durable state; events speed up local effects


func _on_session_match_ended_received(result: Dictionary) -> void:
	_guest_got_final = true
	var reason := str(result.get("reason", ""))
	var players_rows = result.get("players", [])
	if typeof(players_rows) != TYPE_ARRAY:
		players_rows = []
	var kind := "victory" if reason == "" else "game_over"
	if _world != null and is_instance_valid(_world):
		_world.set_active(false)
	if _input_router() != null and _input_router().has_method("reset"):
		_input_router().reset()
	match_result_for_ui.emit(kind, reason, players_rows)


func _on_session_match_cancelled_received(result: Dictionary) -> void:
	_guest_got_final = true
	var reason := str(result.get("reason", ""))
	var players_rows = result.get("players", [])
	if typeof(players_rows) != TYPE_ARRAY:
		players_rows = []
	if _world != null and is_instance_valid(_world):
		_world.set_active(false)
	if _input_router() != null and _input_router().has_method("reset"):
		_input_router().reset()
	match_result_for_ui.emit("cancelled", reason, players_rows)


func _on_session_session_closed(reason: String) -> void:
	if _guest_got_final:
		return  # the result screen stays even after the host closes ENet
	if _guest_join_failed:
		return
	var was_prejoin = _session != null and _session.get_local_player_id() == 0
	var text := _close_reason_text(reason)
	_teardown_world()
	if _session != null:
		_session.shutdown()
		_session = null
	_close_transport()
	_mode = ""
	if was_prejoin:
		# A failure before join_accepted (including DTLS handshake errors and
		# the join timeout) belongs on the connect screen, not in a fatal game
		# overlay: the user can fetch the identity again and retry.
		_guest_join_failed = true
		join_failed.emit(reason, text)
		return
	network_error.emit(text)


func _close_reason_text(reason: String) -> String:
	match reason:
		"host_timeout":
			return "Связь с хозяином потеряна"
		"host_disconnected":
			return "Хозяин закрыл игру"
		"join_timeout":
			return "Хозяин не отвечает"
		"tls_handshake_failed", "connection_failed":
			return "Не удалось установить защищённое соединение. Возможно, хозяин пересоздал лобби или у него старая версия"
		"level_load_timeout":
			return "Уровень не загрузился вовремя"
		"left":
			return "Вы вышли из игры"
		_:
			return "Сетевая ошибка: " + reason


# --- cleanup ----------------------------------------------------------------

## Called by App when leaving the network scenario for good. Sends a graceful
## leave/cancel when possible and releases sockets, sidecar and world.
func shutdown() -> void:
	if _closed:
		return
	_closed = true
	var was_host := _is_host()
	if was_host and _session != null:
		var phase: String = _session.get_phase()
		if (phase == "RUNNING" or phase == "PAUSED" or phase == "LOADING_NEXT") and _world != null:
			# Best effort: tell guests the match is cancelled.
			_session.host_finish("cancelled", "host_closed", _rows_from_rules_view(_last_rules_view))
		elif phase == "LOBBY":
			_session.host_close_lobby("host_closed")
	if _session != null and not was_host and _session.get_local_player_id() > 0 and _session.get_phase() != "CLOSED":
		_session.guest_leave()
	_teardown_all(false)
	_closed = false
