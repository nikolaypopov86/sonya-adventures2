extends "res://net/net_transport.gd"
## Deterministic in-memory transport for headless tests and the fault-injection
## harness. All transports that should see each other share one Hub:
##
##   var hub := LoopbackTransport.Hub.new()
##   var host := LoopbackTransport.new(); host.hub = hub; host.host(45454, 3)
##   var guest := LoopbackTransport.new(); guest.hub = hub; guest.join("127.0.0.1", 45454)
##   hub.advance(20.0)   # moves time and delivers due messages
##
## Time never advances on its own: only Hub.advance(delta_ms) delivers messages,
## so tests are deterministic with no real timers. Fault injection is driven by
## a seeded RandomNumberGenerator owned by the Hub:
##   reliable channels (0 control, 2 event): FIFO, no loss, no duplicates
##   unreliable channel (1 fast): loss, duplicate, jitter/reordering
## Delivery delays only ever move messages later, never earlier than now.

class Hub extends RefCounted:
	## Base one-way latency in milliseconds.
	var latency_ms := 0.0
	## Extra +/- jitter for unreliable messages (reliable messages keep FIFO).
	var jitter_ms := 0.0
	## Probability [0..1] that an unreliable message is dropped.
	var loss := 0.0
	## Probability [0..1] that an unreliable message is delivered twice.
	var duplicate := 0.0
	## Seed of the fault-injection RNG. Assigning it resets the generator.
	var seed_value := 1:
		set(value):
			seed_value = value
			_rng.seed = value
	## Current virtual time in milliseconds.
	var time_ms := 0.0

	var _rng := RandomNumberGenerator.new()
	var _hosts: Dictionary = {}        # port -> host transport
	var _pending: Array = []          # pending deliveries
	var _seq := 0
	var _next_peer_id := 2
	var _last_reliable_at: Dictionary = {}  # "sender_id>receiver_id" -> deliver_at

	func _init() -> void:
		_rng.seed = seed_value

	## Resets the RNG to seed_value (same seed + same sequence = same faults).
	func reset_rng() -> void:
		_rng.seed = seed_value

	func is_port_used(port: int) -> bool:
		return _hosts.has(port)

	func pending_count() -> int:
		return _pending.size()

	## Advances virtual time and delivers every message whose deliver_at is
	## due, ordered by (deliver_at, insertion sequence).
	func advance(delta_ms: float) -> void:
		if delta_ms > 0.0:
			time_ms += delta_ms
		var due: Array = []
		var keep: Array = []
		for entry in _pending:
			if float(entry["at"]) <= time_ms + 1e-9:
				due.append(entry)
			else:
				keep.append(entry)
		_pending = keep
		due.sort_custom(func(a, b) -> bool:
			if float(a["at"]) == float(b["at"]):
				return int(a["seq"]) < int(b["seq"])
			return float(a["at"]) < float(b["at"]))
		for entry in due:
			var dst = entry["dst"]
			if dst == null or not is_instance_valid(dst):
				continue
			if not dst._accepts_delivery(int(entry["src"])):
				continue
			dst.message_received.emit(int(entry["src"]), int(entry["channel"]), entry["payload"])

	func register_host(transport, port: int, max_clients: int) -> int:
		if port < 1 or port > 65535 or max_clients < 0:
			return ERR_INVALID_PARAMETER
		if transport._active:
			return ERR_ALREADY_IN_USE
		if _hosts.has(port):
			return ERR_ALREADY_IN_USE
		transport._is_hosting = true
		transport.is_host = true
		transport._connected = false
		transport._active = true
		transport._port = port
		transport._max_clients = max_clients
		transport._guests = {}
		transport._host = null
		transport._peer_id = 0
		_hosts[port] = transport
		return OK

	func join(transport, address: String, port: int) -> int:
		if transport._active:
			return ERR_ALREADY_IN_USE
		var host = _hosts.get(port, null)
		if host == null or not is_instance_valid(host) or not host._active or not host._is_hosting:
			transport.connection_failed.emit("connection_refused")
			return ERR_CANT_CONNECT
		var normalised := address.strip_edges()
		if normalised != "127.0.0.1" and normalised != "localhost":
			transport.connection_failed.emit("connection_refused")
			return ERR_CANT_CONNECT
		if host._guests.size() >= host._max_clients:
			transport.connection_failed.emit("lobby_full")
			return ERR_CANT_CONNECT
		var guest_id := _next_peer_id
		_next_peer_id += 1
		transport._is_hosting = false
		transport.is_host = false
		transport._active = true
		transport._connected = true
		transport._port = port
		transport._peer_id = guest_id
		transport._host = host
		transport._guests = {}
		host._guests[guest_id] = transport
		host.peer_connected.emit(guest_id)
		transport.peer_connected.emit(1)
		return OK

	func close_transport(transport) -> void:
		if transport._is_hosting:
			var port: int = transport._port
			var guests: Array = []
			for guest_id in transport._guests.keys():
				guests.append(transport._guests[guest_id])
			transport._guests = {}
			transport._is_hosting = false
			transport.is_host = false
			transport._active = false
			transport._connected = false
			transport._port = 0
			_hosts.erase(port)
			for guest in guests:
				if guest != null and is_instance_valid(guest) and guest._active:
					guest._active = false
					guest._connected = false
					guest._host = null
					guest._port = 0
					guest._peer_id = 0
					guest.peer_disconnected.emit(1)
		elif transport._host != null:
			var host = transport._host
			var guest_id: int = transport._peer_id
			transport._host = null
			transport._active = false
			transport._connected = false
			transport._port = 0
			transport._peer_id = 0
			if host != null and is_instance_valid(host) and host._guests.has(guest_id):
				host._guests.erase(guest_id)
				if host._active:
					host.peer_disconnected.emit(guest_id)


	func send(from, to_peer_id: int, channel: int, payload: PackedByteArray, reliable: bool) -> bool:
		var dst = null
		var src_id := 0
		if from._is_hosting:
			if not from._guests.has(to_peer_id):
				return false
			dst = from._guests[to_peer_id]
			src_id = 1
		else:
			if not from._connected or from._host == null or to_peer_id != 1:
				return false
			dst = from._host
			src_id = int(from._peer_id)
		if dst == null or not is_instance_valid(dst):
			return false
		if not dst._accepts_delivery(src_id):
			return false
		var data: PackedByteArray = payload.duplicate()
		var is_reliable: bool = reliable and channel != 1
		var now := time_ms
		if is_reliable:
			var key := "%s>%s" % [str(from.get_instance_id()), str(dst.get_instance_id())]
			var at := now + latency_ms
			if _last_reliable_at.has(key) and float(_last_reliable_at[key]) > at:
				at = float(_last_reliable_at[key])
			_last_reliable_at[key] = at
			_enqueue(at, src_id, dst, channel, data)
			return true
		if loss > 0.0 and _rng.randf() < loss:
			return true
		var at := now + latency_ms
		if jitter_ms > 0.0:
			at += _rng.randf_range(-jitter_ms, jitter_ms)
		if at < now:
			at = now
		_enqueue(at, src_id, dst, channel, data)
		if duplicate > 0.0 and _rng.randf() < duplicate:
			_enqueue(at + maxf(1.0, latency_ms), src_id, dst, channel, data)
		return true

	func _enqueue(at: float, src_id: int, dst, channel: int, payload: PackedByteArray) -> void:
		_seq += 1
		_pending.append({
			"at": at,
			"seq": _seq,
			"src": src_id,
			"dst": dst,
			"channel": channel,
			"payload": payload,
		})


var hub: Hub = null
var _port := 0
var _max_clients := 0
var _guests: Dictionary = {}   # guest peer id -> transport (on the host)
var _host = null               # host transport (on a guest)
var _peer_id := 0              # this transport's guest id (on a guest)
var _is_hosting := false
var _connected := false
var _active := false


func _ensure_hub() -> void:
	if hub == null:
		hub = Hub.new()


func host(port: int, max_clients: int, _security: Dictionary = {}) -> int:
	if _active:
		return ERR_ALREADY_IN_USE
	_ensure_hub()
	return hub.register_host(self, port, max_clients)


func join(address: String, port: int, _security: Dictionary = {}) -> int:
	if _active:
		return ERR_ALREADY_IN_USE
	_ensure_hub()
	return hub.join(self, address, port)


func close() -> void:
	if hub == null:
		return
	hub.close_transport(self)


func poll(_delta: float) -> void:
	pass


func send(peer_id: int, channel: int, payload: PackedByteArray, reliable: bool = true) -> bool:
	if hub == null or not _active:
		return false
	return hub.send(self, peer_id, channel, payload, reliable)


func connected_peers() -> Array:
	if _is_hosting:
		return _guests.keys()
	if _connected:
		return [1]
	return []


func local_port() -> int:
	return _port


func is_active() -> bool:
	return _active


## True when a message from src_id may still be delivered to this transport.
func _accepts_delivery(src_id: int) -> bool:
	if not _active:
		return false
	if _is_hosting:
		return _guests.has(src_id)
	return _connected and src_id == 1
