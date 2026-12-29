extends RefCounted
## Unauthenticated UDP helper that fetches a host's ephemeral lobby certificate.
##
## This class does not create ENet, does not decide whether to connect, and
## never treats the certificate as trusted: it validates the packet envelope,
## derives the fruit sequence from the certificate, and lets the UI obtain
## explicit user confirmation before NetworkFlow starts DTLS.

const LanSecurity := preload("res://net/lan_security.gd")
const NetProtocol := preload("res://net/net_protocol.gd")

signal identity_received(result: Dictionary)
signal identity_failed(reason: String)

var identity_port := NetProtocol.DEFAULT_DISCOVERY_PORT
var timeout_ms := 3000.0
var retry_ms := 500.0

var _udp: PacketPeerUDP = null
var _active := false
var _target_ip := ""
var _game_port := 0
var _nonce_b64 := ""
var _request: PackedByteArray = PackedByteArray()
var _last_send_ms := 0
var _started_ms := 0


## Starts a UDP identity request. Returns OK or a Godot error code. Results are
## delivered asynchronously by poll(): identity_received or identity_failed.
func begin(address: String, game_port: int, port: int = -1) -> int:
	cancel()
	var host := address.strip_edges()
	if host == "" or game_port < 1 or game_port > 65535:
		return ERR_INVALID_PARAMETER
	var identity_socket_port := identity_port if port < 0 else port
	if identity_socket_port < 1 or identity_socket_port > 65535:
		return ERR_INVALID_PARAMETER
	var udp := PacketPeerUDP.new()
	var err := udp.bind(0, "0.0.0.0")
	if err != OK:
		udp.close()
		return err
	err = udp.set_dest_address(host, identity_socket_port)
	if err != OK:
		udp.close()
		return err
	var nonce := LanSecurity.make_nonce()
	var request := LanSecurity.build_identity_request(game_port, nonce)
	if request.is_empty():
		udp.close()
		return ERR_INVALID_PARAMETER
	_udp = udp
	_target_ip = host
	_game_port = game_port
	_nonce_b64 = Marshalls.raw_to_base64(nonce)
	_request = request
	identity_port = identity_socket_port
	_started_ms = Time.get_ticks_msec()
	_last_send_ms = _started_ms - int(retry_ms)
	_active = true
	if not _send_request():
		cancel()
		return ERR_CANT_CONNECT
	return OK


func is_active() -> bool:
	return _active


func get_target_address() -> String:
	return _target_ip


func get_game_port() -> int:
	return _game_port


## Advances retries, timeout, and incoming UDP packets. Safe to call every
## frame; a successful/failed result is emitted at most once per begin().
func poll(_delta_ms: float) -> void:
	if not _active or _udp == null:
		return
	while _active and _udp != null and _udp.get_available_packet_count() > 0:
		var payload := _udp.get_packet()
		var from_ip := _udp.get_packet_ip()
		if from_ip != _target_ip:
			continue
		var result := LanSecurity.parse_identity_response(payload, _game_port, _nonce_b64)
		if not result.is_empty():
			result["address"] = _target_ip
			result["port"] = _game_port
			result["identity_port"] = identity_port
			_finish_success(result)
			return
		if LanSecurity.identity_response_matches_request(payload, _game_port, _nonce_b64):
			_finish_failure("identity_invalid")
			return
	var now := Time.get_ticks_msec()
	if now - _started_ms >= int(timeout_ms):
		_finish_failure("identity_timeout")
		return
	if now - _last_send_ms >= int(retry_ms):
		_send_request()


## Stops waiting and releases the UDP socket without emitting a signal.
func cancel() -> void:
	if _udp != null:
		_udp.close()
	_udp = null
	_active = false
	_target_ip = ""
	_game_port = 0
	_nonce_b64 = ""
	_request = PackedByteArray()
	_last_send_ms = 0
	_started_ms = 0


func _send_request() -> bool:
	if _udp == null or _request.is_empty():
		return false
	_last_send_ms = Time.get_ticks_msec()
	return _udp.put_packet(_request) == OK


func _finish_success(result: Dictionary) -> void:
	cancel()
	identity_received.emit(result)


func _finish_failure(reason: String) -> void:
	cancel()
	identity_failed.emit(reason)
