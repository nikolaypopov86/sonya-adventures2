extends "res://net/net_transport.gd"
## Production ENet/UDP transport with mandatory DTLS.
##
## ENetMultiplayerPeer has no DTLS hooks in Godot 4.8, so this adapter uses
## ENetConnection/ENetPacketPeer directly. The host must pass its ephemeral
## lobby identity {key, cert}; the guest must pass the pinned certificate
## {cert_pem, sequence}. There is no plaintext path and no client_unsafe()
## fallback. Every packet belongs to a DTLS-authenticated ENet peer.
##
## Channel mapping (unchanged from LAN v1):
##   0 control -> reliable
##   1 fast    -> unreliable sequenced (flags 0, never FLAG_UNSEQUENCED)
##   2 event   -> reliable
##
## Peer ids are transport-local: the host is id 1 as seen by clients; on the
## host each connected guest gets a monotonic id starting at 2. The mapping
## is assigned only after the DTLS/ENet connection event, never from packet
## content.

const LanSecurity := preload("res://net/lan_security.gd")

const MAX_CHANNELS := 3
const MAX_PACKET_BYTES := 16384
const CONNECT_TIMEOUT_MS := 7000
const FLAG_RELIABLE := ENetPacketPeer.FLAG_RELIABLE
const FLAG_UNRELIABLE_SEQUENCED := 0

var _conn: ENetConnection = null
var _host_peer: ENetPacketPeer = null       # client: the peer representing the host
var _peers: Dictionary = {}                 # host: transport_peer_id -> ENetPacketPeer
var _peer_ids: Dictionary = {}              # ENetPacketPeer instance id -> transport peer id
var _next_peer_id := 2
var _port := 0
var _is_hosting := false
var _connected := false
var _connecting := false
var _active := false
var _closing := false
var _in_service := false
var _connect_started_ms := 0
var _security: Dictionary = {}


## Starts a DTLS server. `security` must contain the ephemeral lobby identity:
## {key: CryptoKey, cert: X509Certificate}. Returns OK or a Godot error code;
## missing/invalid security is rejected, never downgraded to plaintext.
func host(port: int, max_clients: int, security: Dictionary = {}) -> int:
	if port < 1 or port > 65535 or max_clients < 0:
		return ERR_INVALID_PARAMETER
	close()
	var host_key = security.get("key", null)
	var host_cert = security.get("cert", null)
	if host_key == null or host_cert == null:
		return ERR_UNAVAILABLE
	# ENet enables address reuse on its host sockets, so two ENetConnection
	# servers on the same UDP port can both bind successfully on some systems.
	# A short-lived plain UDP probe detects an existing host (including an ENet
	# one) and gives the caller the expected "port is busy" result. The probe is
	# closed before ENet binds; the window between them is only this process's
	# lobby-creation step.
	var probe := PacketPeerUDP.new()
	var probe_err: int = int(probe.bind(port, "0.0.0.0"))
	probe.close()
	if probe_err != OK:
		return ERR_ALREADY_IN_USE
	var conn := ENetConnection.new()
	var err: int = int(conn.create_host_bound(
		"0.0.0.0", port, max_clients, MAX_CHANNELS, 0, 0
	))
	if err != OK:
		conn.destroy()
		return err
	err = int(conn.dtls_server_setup(TLSOptions.server(host_key, host_cert)))
	if err != OK:
		conn.destroy()
		return ERR_CANT_CREATE
	_conn = conn
	_host_peer = null
	_peers.clear()
	_peer_ids.clear()
	_next_peer_id = 2
	_port = port
	_is_hosting = true
	is_host = true
	_connected = false
	_connecting = false
	_active = true
	_closing = false
	_in_service = false
	_security = {"key": host_key, "cert": host_cert}
	return OK


## Starts a DTLS client pinned to the lobby certificate in `security`
## ({cert_pem, sequence}). The PEM must contain exactly one certificate and the
## six-fruit sequence must match it; both are mandatory. Success is
## peer_connected(1); failure or timeout is connection_failed(...). No open
## ENet connection is ever started.
func join(address: String, port: int, security: Dictionary = {}) -> int:
	if port < 1 or port > 65535 or address.strip_edges() == "":
		return ERR_INVALID_PARAMETER
	close()
	var cert_pem := str(security.get("cert_pem", ""))
	var parsed_cert := LanSecurity.parse_single_certificate(cert_pem)
	if parsed_cert.is_empty():
		return ERR_UNAVAILABLE
	var expected_sequence = security.get("sequence", null)
	if not LanSecurity.sequence_is_valid(expected_sequence):
		return ERR_INVALID_PARAMETER
	if parsed_cert["sequence"] != expected_sequence:
		return ERR_INVALID_PARAMETER
	var conn := ENetConnection.new()
	var err: int = int(conn.create_host(4, MAX_CHANNELS, 0, 0))
	if err != OK:
		conn.destroy()
		return err
	err = int(conn.dtls_client_setup(
		LanSecurity.HOST_CN, TLSOptions.client(parsed_cert["cert"], LanSecurity.HOST_CN)
	))
	if err != OK:
		conn.destroy()
		return ERR_CANT_CREATE
	var peer := conn.connect_to_host(address.strip_edges(), port, MAX_CHANNELS, 0)
	if peer == null:
		conn.destroy()
		return ERR_CANT_CONNECT
	_conn = conn
	_host_peer = peer
	_peers.clear()
	_peer_ids.clear()
	_port = port
	_is_hosting = false
	is_host = false
	_connected = false
	_connecting = true
	_active = true
	_closing = false
	_in_service = false
	_connect_started_ms = Time.get_ticks_msec()
	_security = {
		"cert_pem": str(parsed_cert["cert_pem"]),
		"sequence": (expected_sequence as Array).duplicate(),
	}
	return OK


func close() -> void:
	if _conn == null:
		_reset_transport_state()
		return
	_closing = true
	# Best effort: tell connected guests before destroying the host. If close()
	# was called re-entrantly from a message handler, do not service the same
	# ENetConnection recursively; the peer still times out on the remote side.
	if _is_hosting and not _peers.is_empty():
		for peer in _peers.values():
			if peer != null:
				peer.peer_disconnect(0)
		if not _in_service:
			for i in 4:
				_conn.service(0)
				_conn.flush()
				OS.delay_msec(2)
	elif not _is_hosting and _host_peer != null:
		_host_peer.peer_disconnect(0)
		if not _in_service:
			for i in 4:
				_conn.service(0)
				_conn.flush()
				OS.delay_msec(2)
	_conn.destroy()
	_closing = false
	_reset_transport_state()


func poll(_delta: float) -> void:
	if _conn == null or _closing:
		return
	_in_service = true
	var events_processed := 0
	while _conn != null and not _closing and events_processed < 256:
		var ev: Array = _conn.service(0)
		var etype := int(ev[0])
		if etype == ENetConnection.EVENT_NONE:
			break
		events_processed += 1
		_handle_event(etype, ev)
		if _conn == null or _closing:
			break
	_in_service = false
	if _conn == null or _closing:
		return
	if _connecting and not _connected:
		if Time.get_ticks_msec() - _connect_started_ms >= CONNECT_TIMEOUT_MS:
			_fail_connect("tls_handshake_failed")
			return
	_conn.flush()


func send(peer_id: int, channel: int, payload: PackedByteArray, reliable: bool = true) -> bool:
	if _conn == null or not _active or payload == null:
		return false
	if channel < 0 or channel >= MAX_CHANNELS:
		return false
	var peer: ENetPacketPeer = null
	if _is_hosting:
		peer = _peers.get(peer_id, null)
	else:
		if not _connected or peer_id != 1:
			return false
		peer = _host_peer
	if peer == null:
		return false
	var flags := FLAG_UNRELIABLE_SEQUENCED
	if channel != 1 and reliable:
		flags = FLAG_RELIABLE
	return int(peer.send(channel, payload, flags)) == OK


func connected_peers() -> Array:
	if _is_hosting:
		var ids: Array = _peers.keys()
		ids.sort()
		return ids
	if _connected:
		return [1]
	return []


func local_port() -> int:
	return _port


func is_active() -> bool:
	return _active


func is_connected_to_host() -> bool:
	return _connected


# --- ENet events -----------------------------------------------------------

func _handle_event(etype: int, ev: Array) -> void:
	var peer = ev[1]
	match etype:
		ENetConnection.EVENT_CONNECT:
			_on_connect_peer(peer)
		ENetConnection.EVENT_DISCONNECT:
			_on_disconnect_peer(peer)
		ENetConnection.EVENT_RECEIVE:
			_on_receive(peer, int(ev[3]))
		ENetConnection.EVENT_ERROR:
			_on_transport_error()


func _on_connect_peer(peer) -> void:
	if peer == null or peer is not ENetPacketPeer:
		return
	if _is_hosting:
		var instance_id := int(peer.get_instance_id())
		if _peer_ids.has(instance_id):
			return
		var peer_id := _next_peer_id
		_next_peer_id += 1
		_peer_ids[instance_id] = peer_id
		_peers[peer_id] = peer
		peer_connected.emit(peer_id)
		return
	if _host_peer != null and int(peer.get_instance_id()) != int(_host_peer.get_instance_id()):
		return
	_host_peer = peer
	_peer_ids[int(peer.get_instance_id())] = 1
	if _connected:
		return
	_connected = true
	_connecting = false
	_active = true
	peer_connected.emit(1)


func _on_disconnect_peer(peer) -> void:
	if peer == null or peer is not ENetPacketPeer:
		return
	var instance_id := int(peer.get_instance_id())
	if _is_hosting:
		if not _peer_ids.has(instance_id):
			return
		var peer_id := int(_peer_ids[instance_id])
		_peer_ids.erase(instance_id)
		_peers.erase(peer_id)
		peer_disconnected.emit(peer_id)
		return
	if _host_peer == null or instance_id != int(_host_peer.get_instance_id()):
		return
	# ENet emits DISCONNECT for both a failed in-progress connection and a
	# closed established connection. Never leave a dead client "active".
	_fail_connect("tls_handshake_failed")


func _on_receive(peer, channel: int) -> void:
	if peer == null or peer is not ENetPacketPeer:
		return
	var peer_id := -1
	if _is_hosting:
		var instance_id := int(peer.get_instance_id())
		if not _peer_ids.has(instance_id):
			return
		peer_id = int(_peer_ids[instance_id])
	elif _connected and _host_peer != null and int(peer.get_instance_id()) == int(_host_peer.get_instance_id()):
		peer_id = 1
	else:
		return
	if channel < 0 or channel >= MAX_CHANNELS:
		return
	# One service() event corresponds to one received packet; channel comes
	# from the event. ENet flags belong to the next queued packet and must be
	# read before get_packet() pops it.
	if peer.get_available_packet_count() <= 0:
		return
	peer.get_packet_flags()
	var payload: PackedByteArray = peer.get_packet()
	if payload == null or payload.is_empty() or payload.size() > MAX_PACKET_BYTES:
		return
	message_received.emit(peer_id, channel, payload)


func _on_transport_error() -> void:
	if _is_hosting:
		if not _closing:
			connection_failed.emit("transport_error")
		return
	if _connecting:
		_fail_connect("tls_handshake_failed")
		return
	if _connected:
		_fail_connect("connection_failed")
	else:
		_fail_connect("transport_error")


func _fail_connect(reason: String) -> void:
	if not _connecting and not _connected:
		return
	var was_connecting := _connecting
	_connecting = false
	_connected = false
	_active = false
	_clear_connection()
	if was_connecting:
		connection_failed.emit(reason)
	else:
		peer_disconnected.emit(1)


func _clear_connection() -> void:
	if _conn != null:
		_conn.destroy()
	_conn = null
	_host_peer = null
	_peers.clear()
	_peer_ids.clear()


func _reset_transport_state() -> void:
	_conn = null
	_host_peer = null
	_peers.clear()
	_peer_ids.clear()
	_next_peer_id = 2
	_port = 0
	_is_hosting = false
	is_host = false
	_connected = false
	_connecting = false
	_active = false
	_closing = false
	_in_service = false
	_security.clear()
