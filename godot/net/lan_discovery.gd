extends RefCounted
## LAN discovery (IPv4 UDP broadcast) for open lobbies.
##
## Host role (responder): binds UDP port 45455 (or a configured one), answers
## discovery queries unicast while the lobby is open, and never answers when
## the lobby is closed or the match has started. Discovery is only a hint:
## nothing in a discovery packet is trusted until the certificate is compared
## by the user and pinned in DTLS.
##
## The same UDP socket also answers unicast identity requests for the current
## lobby certificate. That service is independent of the broadcast-discovery
## `enabled` flag and is mandatory while the lobby is open.
##
## Guest role (browser): uses an ephemeral UDP port, queries the broadcast
## address once per second, keeps records for 3 s without a response, drops
## duplicates by (address, port).
##
## The socket part is isolated from the record/parse logic: parse helpers are
## public and deterministic so they can be tested without real sockets, and
## poll(delta) uses an accumulated clock so tests can advance time explicitly.

const Preload := preload("res://net/net_protocol.gd")
const LanSecurity := preload("res://net/lan_security.gd")

signal games_changed(games: Array)
signal discovery_error(message: String)

const MAGIC := "SONYA_LAN_DISCOVERY"
const TYPE_REQUEST := "sonya_discovery_request"
const TYPE_RESPONSE := "sonya_discovery_response"
const TTL_MS := 3000
const QUERY_INTERVAL_MS := 1000
const MAX_PACKET_BYTES := 1024
const MAX_HOST_LABEL := 64
const DEFAULT_PORT := 45455
const ENCRYPTION_DTLS := "dtls"
const IDENTITY_WINDOW_MS := 5000.0
const MAX_IDENTITY_REQUESTS_PER_WINDOW := 10
const MAX_IDENTITY_RATE_KEYS := 64

## Responder answers only when enabled AND the lobby is open.
var enabled := false
var port := DEFAULT_PORT
## Broadcast targets for the browser. Tests replace this with ["127.0.0.1"].
var browser_targets: Array = ["255.255.255.255"]

var _clock_ms := 0.0
var _last_query_ms := -QUERY_INTERVAL_MS
var _records: Dictionary = {}   # "<address>:<port>" -> record
var _responder: PacketPeerUDP = null
var _browser: PacketPeerUDP = null
var _lobby_open := false
var _lobby_info: Dictionary = {}
var _game_port := 0
var _host_cert_pem := ""
var _identity_requests: Dictionary = {}   # requester IP -> Array of request times (ms)


# ---------------------------------------------------------------------------
# Record bookkeeping (pure, testable without sockets)
# ---------------------------------------------------------------------------


## Adds or refreshes one discovered lobby. Invalid records are ignored.
## Returns true when the visible list changed (new entry or changed fields).
func add_game_record(rec, now_ms: int) -> bool:
	var validated := _validate_record(rec)
	if validated.is_empty():
		return false
	validated["last_seen_ms"] = now_ms
	var key := "%s:%d" % [str(validated["address"]), int(validated["port"])]
	var previous: Dictionary = _records.get(key, {})
	var changed := previous.is_empty()
	if not changed:
		for field in ["address", "port", "protocol", "app_build_id", "content_fingerprint",
				"players", "max_players", "timer_enabled", "host_label", "encryption"]:
			if previous.get(field, null) != validated.get(field, null):
				changed = true
				break
	_records[key] = validated
	if changed:
		games_changed.emit(get_games())
	return changed


## Removes records without a response for more than TTL_MS. A record received
## exactly TTL_MS ago is still alive; at TTL_MS + 1 it is gone.
func expire(now_ms: int) -> int:
	var removed: Array = []
	for key in _records.keys():
		var rec: Dictionary = _records[key]
		if now_ms - int(rec.get("last_seen_ms", 0)) > TTL_MS:
			removed.append(key)
	for key in removed:
		_records.erase(key)
	if not removed.is_empty():
		games_changed.emit(get_games())
	return removed.size()


func get_games() -> Array:
	var keys: Array = _records.keys()
	keys.sort()
	var games: Array = []
	for key in keys:
		games.append(_records[key].duplicate(true))
	return games


func get_record_count() -> int:
	return _records.size()


func clear_records() -> void:
	var had := not _records.is_empty()
	_records.clear()
	if had:
		games_changed.emit([])


func get_clock_ms() -> int:
	return int(_clock_ms)


# ---------------------------------------------------------------------------
# Host responder
# ---------------------------------------------------------------------------


## Binds the discovery responder on `port`. Returns OK or a Godot error code;
## a busy port is reported through discovery_error as well (the lobby itself
## keeps working: the caller shows "auto-discovery unavailable").
func start_responder(game_port: int, info: Dictionary, host_cert_pem: String = "") -> int:
	if game_port < 1 or game_port > 65535:
		return ERR_INVALID_PARAMETER
	stop_responder()
	var udp := PacketPeerUDP.new()
	var err := udp.bind(port, "0.0.0.0")
	if err != OK:
		udp.close()
		discovery_error.emit("discovery port %d is unavailable (error %d)" % [port, err])
		return err
	_responder = udp
	_game_port = game_port
	_lobby_info = info.duplicate(true) if typeof(info) == TYPE_DICTIONARY else {}
	_host_cert_pem = host_cert_pem if host_cert_pem != null else ""
	_identity_requests.clear()
	_lobby_open = false
	return OK


## Sets/clears the PEM certificate served by the identity endpoint. Discovery
## records never contain the certificate or the fruit sequence.
func set_host_identity(cert_pem: String) -> void:
	_host_cert_pem = cert_pem if cert_pem != null else ""


## Enables/disables answering. While false the responder socket stays bound
## but is silent.
func set_enabled(value: bool) -> void:
	enabled = value


## Marks the lobby open/closed and updates the advertised information. The
## host stops answering as soon as the match starts (open = false).
func set_lobby(open: bool, info: Dictionary) -> void:
	_lobby_open = open
	if typeof(info) == TYPE_DICTIONARY:
		_lobby_info = info.duplicate(true)
	if not open:
		disable_lobby()


## Convenience for "lobby closed": no answers until set_lobby(true, ...).
func disable_lobby() -> void:
	_lobby_open = false


func stop_responder() -> void:
	if _responder != null:
		_responder.close()
	_responder = null
	_lobby_open = false
	_game_port = 0
	_host_cert_pem = ""
	_identity_requests.clear()


func is_responder_active() -> bool:
	return _responder != null


## Pure request handling: given a raw request payload, returns the response
## dictionary the host would send, or {} when it must stay silent.
func build_response_for_request(payload: PackedByteArray) -> Dictionary:
	if not enabled or not _lobby_open or _game_port <= 0:
		return {}
	if payload == null or payload.is_empty() or payload.size() > MAX_PACKET_BYTES:
		return {}
	var parsed = JSON.parse_string(payload.get_string_from_utf8())
	if typeof(parsed) != TYPE_DICTIONARY:
		return {}
	var request: Dictionary = parsed
	if str(request.get("magic", "")) != MAGIC or str(request.get("type", "")) != TYPE_REQUEST:
		return {}
	var request_protocol = request.get("protocol", null)
	if not _is_intlike(request_protocol) or int(request_protocol) != Preload.LAN_PROTOCOL:
		return {}
	var info := _lobby_info
	var label := str(info.get("host_label", "Хозяин"))
	if label.length() > MAX_HOST_LABEL:
		label = label.substr(0, MAX_HOST_LABEL)
	var response := {
		"magic": MAGIC,
		"type": TYPE_RESPONSE,
		"protocol": Preload.LAN_PROTOCOL,
		"port": _game_port,
		"app_build_id": str(info.get("app_build_id", "")),
		"content_fingerprint": str(info.get("content_fingerprint", "")),
		"players": clampi(int(info.get("players", 1)), 0, Preload.MAX_PLAYERS),
		"max_players": clampi(int(info.get("max_players", Preload.MAX_PLAYERS)), 1, Preload.MAX_PLAYERS),
		"timer_enabled": bool(info.get("timer_enabled", false)),
		"host_label": label,
		"encryption": ENCRYPTION_DTLS,
	}
	if JSON.stringify(response).to_utf8_buffer().size() > MAX_PACKET_BYTES:
		return {}
	return response


# ---------------------------------------------------------------------------
# Guest browser
# ---------------------------------------------------------------------------


func start_browser() -> int:
	stop_browser()
	var udp := PacketPeerUDP.new()
	# Port 0 = ephemeral: several clients on one machine never conflict.
	var err := udp.bind(0, "0.0.0.0")
	if err != OK:
		udp.close()
		discovery_error.emit("discovery browser could not bind (error %d)" % err)
		return err
	udp.set_broadcast_enabled(true)
	_browser = udp
	_last_query_ms = -QUERY_INTERVAL_MS
	return OK


func stop_browser() -> void:
	if _browser != null:
		_browser.close()
	_browser = null
	clear_records()


func is_browser_active() -> bool:
	return _browser != null


func get_browser_port() -> int:
	if _browser == null:
		return 0
	return _browser.get_local_port()


## Parses one discovery response (from real sockets or tests) and records it.
## Returns true when a valid response was accepted. Untrusted: all fields are
## validated, the source address comes from the packet sender, not the body.
func ingest_discovery_packet(payload: PackedByteArray, from_ip: String, now_ms: int) -> bool:
	if payload == null or payload.is_empty() or payload.size() > MAX_PACKET_BYTES:
		return false
	if from_ip == "":
		return false
	var parsed = JSON.parse_string(payload.get_string_from_utf8())
	if typeof(parsed) != TYPE_DICTIONARY:
		return false
	var d: Dictionary = parsed
	if str(d.get("magic", "")) != MAGIC or str(d.get("type", "")) != TYPE_RESPONSE:
		return false
	var protocol_value = d.get("protocol", null)
	if not _is_intlike(protocol_value) or int(protocol_value) != Preload.LAN_PROTOCOL:
		return false
	if str(d.get("encryption", "")) != ENCRYPTION_DTLS:
		return false
	var record := {
		"address": from_ip,
		"port": d.get("port", null),
		"protocol": d.get("protocol", null),
		"encryption": ENCRYPTION_DTLS,
		"app_build_id": d.get("app_build_id", null),
		"content_fingerprint": d.get("content_fingerprint", null),
		"players": d.get("players", null),
		"max_players": d.get("max_players", null),
		"timer_enabled": d.get("timer_enabled", null),
		"host_label": d.get("host_label", null),
	}
	var accepted: bool = add_game_record(record, now_ms)
	expire(now_ms)
	return accepted


# ---------------------------------------------------------------------------
# Polling
# ---------------------------------------------------------------------------


## Advances the discovery clock by delta seconds, sends the periodic query and
## processes incoming packets. Must be called every frame while discovery is on.
func poll(delta: float) -> void:
	if delta < 0.0:
		delta = 0.0
	_clock_ms += delta * 1000.0
	if _browser != null:
		_poll_browser()
	if _responder != null:
		_poll_responder()


func _poll_browser() -> void:
	if _clock_ms - _last_query_ms >= float(QUERY_INTERVAL_MS):
		_last_query_ms = _clock_ms
		send_query()
	while _browser.get_available_packet_count() > 0:
		var payload := _browser.get_packet()
		var from_ip := _browser.get_packet_ip()
		if payload != null and payload.size() <= MAX_PACKET_BYTES:
			ingest_discovery_packet(payload, from_ip, int(_clock_ms))
	expire(int(_clock_ms))


## Sends one discovery query to every browser target. Public so tests can
## trigger it deterministically.
func send_query() -> void:
	if _browser == null:
		return
	var query := JSON.stringify({
		"magic": MAGIC,
		"type": TYPE_REQUEST,
		"protocol": Preload.LAN_PROTOCOL,
	}).to_utf8_buffer()
	for target in browser_targets:
		var address := str(target)
		if address == "":
			continue
		_browser.set_dest_address(address, port)
		_browser.put_packet(query)


## Pure identity responder: returns the PEM-certificate response bytes for a
## valid unicast request while the lobby is open and the host identity is set.
## The discovery `enabled` flag intentionally does not gate this endpoint.
func build_identity_response_for_request(payload: PackedByteArray) -> PackedByteArray:
	if not _lobby_open or _host_cert_pem == "" or _game_port <= 0:
		return PackedByteArray()
	var request := LanSecurity.parse_identity_request(payload, _game_port)
	if request.is_empty():
		return PackedByteArray()
	var label := str(_lobby_info.get("host_label", "Хозяин"))
	return LanSecurity.build_identity_response(
		_game_port, str(request.get("nonce_b64", "")), label, _host_cert_pem
	)


## Sliding-window rate limit for identity replies (per requester IP). Pure and
## deterministic in now_ms so tests can drive it without sleeping.
func is_identity_request_allowed(requester_ip: String, now_ms: float) -> bool:
	if requester_ip == "":
		return false
	var has_key := _identity_requests.has(requester_ip)
	if not has_key and _identity_requests.size() >= MAX_IDENTITY_RATE_KEYS:
		var cutoff := now_ms - IDENTITY_WINDOW_MS
		for key in _identity_requests.keys():
			var old_times: Array = _identity_requests[key]
			var has_recent := false
			for t in old_times:
				if float(t) > cutoff:
					has_recent = true
					break
			if not has_recent:
				_identity_requests.erase(key)
		if _identity_requests.size() >= MAX_IDENTITY_RATE_KEYS:
			return false
	var times: Array = _identity_requests.get(requester_ip, [])
	var recent: Array = []
	for t in times:
		if now_ms - float(t) <= IDENTITY_WINDOW_MS:
			recent.append(float(t))
	if recent.size() >= MAX_IDENTITY_REQUESTS_PER_WINDOW:
		_identity_requests[requester_ip] = recent
		return false
	recent.append(now_ms)
	_identity_requests[requester_ip] = recent
	return true


func _poll_responder() -> void:
	while _responder != null and _responder.get_available_packet_count() > 0:
		var payload := _responder.get_packet()
		var requester_ip := _responder.get_packet_ip()
		var requester_port := _responder.get_packet_port()
		var identity := build_identity_response_for_request(payload)
		if not identity.is_empty():
			if is_identity_request_allowed(requester_ip, _clock_ms):
				_responder.set_dest_address(requester_ip, requester_port)
				_responder.put_packet(identity)
			continue
		var response := build_response_for_request(payload)
		if response.is_empty():
			continue
		var data := JSON.stringify(response).to_utf8_buffer()
		if data.size() > MAX_PACKET_BYTES:
			continue
		_responder.set_dest_address(requester_ip, requester_port)
		_responder.put_packet(data)


# ---------------------------------------------------------------------------
# Validation helpers
# ---------------------------------------------------------------------------


func _validate_record(rec) -> Dictionary:
	if typeof(rec) != TYPE_DICTIONARY:
		return {}
	var address = rec.get("address", null)
	if typeof(address) != TYPE_STRING or str(address).strip_edges() == "":
		return {}
	var port = rec.get("port", null)
	if not _is_intlike(port) or int(port) < 1 or int(port) > 65535:
		return {}
	var protocol = rec.get("protocol", null)
	if not _is_intlike(protocol) or int(protocol) != Preload.LAN_PROTOCOL:
		return {}
	var encryption = rec.get("encryption", null)
	if typeof(encryption) != TYPE_STRING or str(encryption) != ENCRYPTION_DTLS:
		return {}
	var players = rec.get("players", null)
	if not _is_intlike(players) or int(players) < 0 or int(players) > Preload.MAX_PLAYERS:
		return {}
	var max_players = rec.get("max_players", null)
	if not _is_intlike(max_players) or int(max_players) < 1 or int(max_players) > Preload.MAX_PLAYERS:
		return {}
	if typeof(rec.get("timer_enabled", null)) != TYPE_BOOL:
		return {}
	var label = rec.get("host_label", null)
	if typeof(label) != TYPE_STRING:
		return {}
	var build_id = rec.get("app_build_id", null)
	if typeof(build_id) != TYPE_STRING:
		return {}
	var fingerprint = rec.get("content_fingerprint", null)
	if typeof(fingerprint) != TYPE_STRING:
		return {}
	return {
		"address": str(address).strip_edges(),
		"port": int(port),
		"protocol": int(protocol),
		"app_build_id": str(build_id),
		"content_fingerprint": str(fingerprint),
		"players": int(players),
		"max_players": int(max_players),
		"timer_enabled": bool(rec["timer_enabled"]),
		"host_label": str(label).substr(0, MAX_HOST_LABEL),
		"encryption": ENCRYPTION_DTLS,
	}


static func _is_intlike(value) -> bool:
	if typeof(value) == TYPE_INT:
		return true
	if typeof(value) == TYPE_FLOAT:
		return not is_nan(value) and not is_inf(value) and value == floor(value)
	return false
