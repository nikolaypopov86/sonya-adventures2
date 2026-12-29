extends RefCounted
## Narrow transport seam for LAN multiplayer.
##
## NetworkSession/NetworkFlow talk only to this interface, so the production
## ENet adapter and the deterministic Loopback adapter are interchangeable.
## The interface is asynchronous: results arrive as signals and are polled.
## Implementations:
##   res://net/enet_transport.gd      production DTLS over ENet/UDP (security required)
##   res://net/loopback_transport.gd  deterministic in-memory network for tests only
##
## Peer ids: the host is always id 1 as seen by clients. On the host, each
## connected guest has its own unique peer id (also id 1 if a loopback host
## connected to itself is not allowed).

signal message_received(peer_id: int, channel: int, payload: PackedByteArray)
signal peer_connected(peer_id: int)
signal peer_disconnected(peer_id: int)
signal connection_failed(reason: String)

var is_host := false


## Starts listening on port. Returns OK or a Godot error code (for example
## ERR_ALREADY_IN_USE when the port is taken). Must not crash on failure.
## The production transport requires security={key, cert} (the ephemeral lobby
## identity) and refuses to start without it. LoopbackTransport ignores this
## argument because it is a deterministic in-memory test double.
func host(_port: int, _max_clients: int, _security: Dictionary = {}) -> int:
	return ERR_UNAVAILABLE


## Starts connecting to address:port. Returns OK when connecting started.
## Success is reported by peer_connected(1); failure by connection_failed.
## The production transport requires security={cert_pem, sequence}: the pinned
## certificate from the identity step. It never falls back to plaintext.
func join(_address: String, _port: int, _security: Dictionary = {}) -> int:
	return ERR_UNAVAILABLE


## Closes the transport and releases the socket/peer. Idempotent.
func close() -> void:
	pass


## Advances protocol state. For LoopbackTransport time is advanced only by
## Hub.advance(); the ENet adapter polls its peer here.
func poll(_delta: float) -> void:
	pass


## Sends one payload to peer_id on channel. reliable=false only affects
## channel 1 (which is always sent unreliable ordered by the ENet adapter).
func send(_peer_id: int, _channel: int, _payload: PackedByteArray, _reliable: bool = true) -> bool:
	return false


## Active guest peer ids on the host, [1] on a connected client, [] otherwise.
func connected_peers() -> Array:
	return []


## Game port the transport is bound/connected to (0 when not active).
func local_port() -> int:
	return 0


## True while hosting or connecting/connected.
func is_active() -> bool:
	return false
