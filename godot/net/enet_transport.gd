extends "res://net/net_transport.gd"
## Production ENet/UDP transport adapter.
##
## Uses a raw ENetMultiplayerPeer (polled here) and its packet API instead of
## SceneMultiplayer/RPC: the transport owns channel numbers explicitly, never
## touches multiplayer.multiplayer_peer, and every packet is attributed to
## get_packet_peer() (the remote peer id), so a message body can never spoof
## its sender. Channel mapping:
##   0 control -> TRANSFER_MODE_RELIABLE
##   1 fast    -> TRANSFER_MODE_UNRELIABLE_ORDERED (always unreliable ordered)
##   2 event   -> TRANSFER_MODE_RELIABLE
##
## Peer ids: the host is id 1 as seen by clients. On the host, each guest has
## the unique id assigned by ENet (tracked from peer_connected signals).
## IMPORTANT: MultiplayerPeer's getters for peer/channel/mode must be read
## BEFORE get_packet(), which removes the front packet of the queue.

const MODE_RELIABLE := MultiplayerPeer.TRANSFER_MODE_RELIABLE
const MODE_UNRELIABLE := MultiplayerPeer.TRANSFER_MODE_UNRELIABLE_ORDERED

var _peer: ENetMultiplayerPeer = null
var _peers: Array = []                # guest peer ids (on the host)
var _port := 0
var _is_hosting := false
var _connected := false
var _connecting := false
var _active := false
var _closing := false


func host(port: int, max_clients: int) -> int:
	if port < 1 or port > 65535 or max_clients < 0:
		return ERR_INVALID_PARAMETER
	close()
	var peer := ENetMultiplayerPeer.new()
	peer.peer_connected.connect(_on_peer_connected)
	peer.peer_disconnected.connect(_on_peer_disconnected)
	var err := peer.create_server(port, max_clients)
	if err != OK:
		peer.peer_connected.disconnect(_on_peer_connected)
		peer.peer_disconnected.disconnect(_on_peer_disconnected)
		peer.close()
		return err
	_peer = peer
	_is_hosting = true
	is_host = true
	_connected = false
	_connecting = false
	_active = true
	_port = port
	_peers = []
	return OK


func join(address: String, port: int) -> int:
	if port < 1 or port > 65535:
		return ERR_INVALID_PARAMETER
	close()
	var peer := ENetMultiplayerPeer.new()
	peer.peer_connected.connect(_on_peer_connected)
	peer.peer_disconnected.connect(_on_peer_disconnected)
	var err := peer.create_client(address, port)
	if err != OK:
		peer.peer_connected.disconnect(_on_peer_connected)
		peer.peer_disconnected.disconnect(_on_peer_disconnected)
		peer.close()
		return err
	_peer = peer
	_is_hosting = false
	is_host = false
	_connected = false
	_connecting = true
	_active = true
	_port = port
	_peers = []
	return OK


func close() -> void:
	if _peer != null:
		_closing = true
		# A bare peer.close() does not notify guests: disconnect every tracked
		# guest explicitly first so connected clients receive
		# peer_disconnected(1) instead of waiting for their 5 s silence timeout.
		if _is_hosting and not _peers.is_empty():
			for guest_id in _peers:
				_peer.disconnect_peer(int(guest_id), false)
			# Give ENet a moment to flush the disconnect packets before the
			# host socket is destroyed; otherwise guests would only notice via
			# their own silence timeout.
			for i in 4:
				_peer.poll()
				OS.delay_msec(2)
		if _peer.peer_connected.is_connected(_on_peer_connected):
			_peer.peer_connected.disconnect(_on_peer_connected)
		if _peer.peer_disconnected.is_connected(_on_peer_disconnected):
			_peer.peer_disconnected.disconnect(_on_peer_disconnected)
		_peer.close()
		_closing = false
	_peer = null
	_peers = []
	_is_hosting = false
	is_host = false
	_connected = false
	_connecting = false
	_active = false
	_port = 0


func poll(_delta: float) -> void:
	if _peer == null or _closing:
		return
	_peer.poll()
	# Signal handlers (and NetworkSession reacting to them) may close this
	# transport synchronously while we are polling; never touch a freed peer.
	if _peer == null or _closing:
		return
	if not _is_hosting:
		var status := _peer.get_connection_status()
		if _connecting and status == MultiplayerPeer.CONNECTION_CONNECTED:
			_connecting = false
			_mark_connected()
		elif _connecting and status == MultiplayerPeer.CONNECTION_DISCONNECTED:
			_connecting = false
			_active = false
			connection_failed.emit("connection_failed")
		elif _connected and status == MultiplayerPeer.CONNECTION_DISCONNECTED:
			_mark_disconnected_from_host()
		if _peer == null or _closing:
			return
	# Drain incoming packets. Read the metadata BEFORE get_packet() pops it.
	while _peer != null and not _closing and _peer.get_available_packet_count() > 0:
		var sender := _peer.get_packet_peer()
		var channel := _peer.get_packet_channel()
		var payload := _peer.get_packet()
		if payload == null or payload.size() > 16384:
			continue
		if not _is_hosting:
			if not _connected:
				continue
			if sender != 1:
				continue
		else:
			if not _peers.has(sender):
				continue
		if channel < 0 or channel > 2:
			continue
		if payload == null or payload.size() > 16384:
			continue
		message_received.emit(sender, channel, payload)


func send(peer_id: int, channel: int, payload: PackedByteArray, reliable: bool = true) -> bool:
	if _peer == null or not _active or payload == null:
		return false
	if channel < 0 or channel > 2:
		return false
	var target := 1
	if _is_hosting:
		if not _peers.has(peer_id):
			return false
		target = peer_id
	else:
		if not _connected or peer_id != 1:
			return false
		target = 1
	_peer.set_target_peer(target)
	_peer.set_transfer_channel(channel)
	if channel == 1:
		_peer.set_transfer_mode(MODE_UNRELIABLE)
	else:
		_peer.set_transfer_mode(MODE_RELIABLE if reliable else MODE_UNRELIABLE)
	return _peer.put_packet(payload) == OK


func connected_peers() -> Array:
	if _is_hosting:
		return _peers.duplicate()
	if _connected:
		return [1]
	return []


func local_port() -> int:
	return _port


func is_active() -> bool:
	return _active


func is_connected_to_host() -> bool:
	return _connected


func _on_peer_connected(id: int) -> void:
	if _closing or _peer == null:
		return
	if _is_hosting:
		if not _peers.has(id):
			_peers.append(id)
		peer_connected.emit(id)
	else:
		# The client receives peer_connected(1) from the server side of ENet;
		# treat it as the handshake completion.
		if id == 1:
			_mark_connected()


func _on_peer_disconnected(id: int) -> void:
	if _closing or _peer == null:
		return
	if _is_hosting:
		_peers.erase(id)
		peer_disconnected.emit(id)
	elif id == 1:
		_mark_disconnected_from_host()


func _mark_connected() -> void:
	if _connected:
		return
	_connected = true
	_connecting = false
	_active = true
	peer_connected.emit(1)


func _mark_disconnected_from_host() -> void:
	var was_connected := _connected
	_connected = false
	_connecting = false
	_active = false
	if was_connected:
		peer_disconnected.emit(1)
