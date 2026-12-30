extends RefCounted
## Pure security helpers for LAN multiplayer.
##
## No Node, no sockets, no persistence: ephemeral lobby identity generation,
## PEM/DER conversion, SHA-256, the 12-fruit confirmation sequence, and strict
## parsing/building of the identity wire messages. The fruit sequence is a
## function of the lobby certificate DER only; no network-supplied salt or
## sequence can influence it.

const NetProtocol := preload("res://net/net_protocol.gd")

const IDENTITY_PROTOCOL := 1
const IDENTITY_MAGIC := "SONYA_LAN_IDENTITY"
const IDENTITY_REQUEST := "sonya_identity_request"
const IDENTITY_RESPONSE := "sonya_identity_response"
const MAX_IDENTITY_REQUEST_BYTES := 512
const MAX_IDENTITY_PACKET_BYTES := 2048
const MAX_HOST_LABEL_LENGTH := 64

const HOST_CN := "sonya-lan-host"
const NONCE_BYTES := 16
const IDENTITY_NOT_BEFORE := "20200101000000"
const IDENTITY_NOT_AFTER := "21000101000000"
const RSA_BITS := 2048
const PEM_BEGIN_MARKER := "-----BEGIN CERTIFICATE-----"
const PEM_END_MARKER := "-----END CERTIFICATE-----"

const FRUIT_POSITIONS := 6
const FRUIT_COUNT := 12
## 12^6. Keep in sync with FRUIT_POWERS_12; tests pin the constants.
const FRUIT_SPACE := 2985984
## floor(2^32 / FRUIT_SPACE) * FRUIT_SPACE. Values >= this are rejected so the
## accepted 32-bit words are uniform over [0, restriction * FRUIT_SPACE).
const FRUIT_REJECTION_LIMIT := 4293844992
const FRUIT_POWERS_12 := [248832, 20736, 1728, 144, 12, 1]
const FRUIT_NAMES := [
	"яблоко", "груша", "апельсин", "лимон", "банан", "арбуз",
	"виноград", "клубника", "вишня", "персик", "киви", "ананас",
]
## Own stickerbook-style artwork. Never Unicode emoji: the host and every
## guest must see exactly the same pictures on every platform.
## UI-owned artwork lives outside res://assets (that tree is content-managed
## by the Go converter and must be byte-identical to its generated output).
const FRUIT_ATLAS_PATH := "res://ui/fruit_sas.png"
const FRUIT_ICON_SIZE := 64


# --- certificate/PEM helpers -------------------------------------------------

## Generates a fresh RSA-2048 key and self-signed certificate for one lobby.
## Nothing is written to disk; the caller owns the returned objects and should
## drop them when the lobby closes. Returns {ok, key, cert, cert_pem, sequence}
## or {ok: false, error}.
static func generate_identity() -> Dictionary:
	var crypto := Crypto.new()
	var key: CryptoKey = crypto.generate_rsa(RSA_BITS)
	if key == null:
		return {"ok": false, "error": "key_generation_failed"}
	var cert: X509Certificate = crypto.generate_self_signed_certificate(
		key, "CN=" + HOST_CN, IDENTITY_NOT_BEFORE, IDENTITY_NOT_AFTER
	)
	if cert == null:
		return {"ok": false, "error": "certificate_generation_failed"}
	var pem: String = cert.save_to_string()
	var sequence := fruit_sequence_from_pem(pem)
	if sequence.size() != FRUIT_POSITIONS:
		return {"ok": false, "error": "identity_invalid"}
	return {
		"ok": true,
		"key": key,
		"cert": cert,
		"cert_pem": pem,
		"sequence": sequence,
	}


## Decodes exactly one PEM certificate. Any second block, non-whitespace
## prefix/suffix, non-canonical base64, or trailing DER bytes are rejected.
static func pem_to_der(pem: String) -> PackedByteArray:
	if pem == null:
		return PackedByteArray()
	var text := str(pem).replace("\r\n", "\n").replace("\r", "\n").strip_edges()
	if text == "" or not text.begins_with(PEM_BEGIN_MARKER) or not text.ends_with(PEM_END_MARKER):
		return PackedByteArray()
	if text.count(PEM_BEGIN_MARKER) != 1 or text.count(PEM_END_MARKER) != 1:
		return PackedByteArray()
	var body_start := PEM_BEGIN_MARKER.length()
	var body_end := text.length() - PEM_END_MARKER.length()
	if body_end <= body_start:
		return PackedByteArray()
	var body := text.substr(body_start, body_end - body_start)
	body = body.replace("\n", "").replace(" ", "").replace("\t", "")
	if body == "" or body.length() % 4 != 0 or not _is_base64_alphabet(body):
		return PackedByteArray()
	var der: PackedByteArray = Marshalls.base64_to_raw(body)
	if der.is_empty() or Marshalls.raw_to_base64(der) != body:
		return PackedByteArray()
	if not _is_single_der_sequence(der):
		return PackedByteArray()
	return der


## True when DER is exactly one ASN.1 SEQUENCE that consumes the whole buffer.
## X.509 certificates are a single DER SEQUENCE; this blocks appended DER
## objects that X509Certificate.load_from_string() might otherwise ignore.
static func _is_single_der_sequence(der: PackedByteArray) -> bool:
	if der == null or der.size() < 2 or int(der[0]) != 0x30:
		return false
	var first := int(der[1])
	var header_len := 2
	var content_len := 0
	if first < 0x80:
		content_len = first
	else:
		var count := first & 0x7f
		if count == 0 or count > 4 or der.size() < 2 + count:
			return false
		if int(der[2]) == 0:
			return false
		for i in count:
			content_len = (content_len << 8) | int(der[2 + i])
		if content_len < 0x80:
			return false
		header_len += count
	return header_len + content_len == der.size()


static func _pem_from_der(der: PackedByteArray) -> String:
	var body := Marshalls.raw_to_base64(der)
	var lines := PackedStringArray([PEM_BEGIN_MARKER])
	for offset in range(0, body.length(), 64):
		lines.append(body.substr(offset, 64))
	lines.append(PEM_END_MARKER)
	return "\n".join(lines) + "\n"


## Parses and validates the one lobby certificate used for both the fruit
## sequence and TLSOptions.client(). Returns {cert_pem, der, cert, sequence}
## with canonical single-certificate PEM, or {} on any failure.
static func parse_single_certificate(pem: String) -> Dictionary:
	var der := pem_to_der(pem)
	if der.is_empty():
		return {}
	var cert_pem := _pem_from_der(der)
	var cert := X509Certificate.new()
	if cert.load_from_string(cert_pem) != OK:
		return {}
	# load_from_string() can return OK even when MbedTLS skipped the block.
	if cert.save_to_string() == "":
		return {}
	var sequence := fruit_sequence_from_der(der)
	if not sequence_is_valid(sequence):
		return {}
	return {
		"cert_pem": cert_pem,
		"der": der,
		"cert": cert,
		"sequence": sequence,
	}


## Loads one X509Certificate from PEM. Bundles and malformed input return null.
static func certificate_from_pem(pem: String) -> X509Certificate:
	var parsed := parse_single_certificate(pem)
	if parsed.is_empty():
		return null
	var cert = parsed.get("cert", null)
	if cert == null or not (cert is X509Certificate):
		return null
	return cert


static func sha256_bytes(data: PackedByteArray) -> PackedByteArray:
	if data == null:
		return PackedByteArray()
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(data)
	return ctx.finish()


static func certificate_fingerprint(pem: String) -> PackedByteArray:
	var der := pem_to_der(pem)
	if der.is_empty():
		return PackedByteArray()
	return sha256_bytes(der)


# --- fruit confirmation sequence --------------------------------------------

## Converts a digest block into six fruit indices, or [] if every 32-bit word
## falls into the rejection tail. This helper is pure and takes blocks as a
## parameter so rejection behaviour can be unit-tested without certificates.
static func fruit_sequence_from_digest_blocks(blocks: Array) -> Array:
	for block in blocks:
		if typeof(block) != TYPE_PACKED_BYTE_ARRAY:
			continue
		var bytes: PackedByteArray = block
		var offset := 0
		while offset + 4 <= bytes.size():
			var word: int = (int(bytes[offset]) << 24) \
				| (int(bytes[offset + 1]) << 16) \
				| (int(bytes[offset + 2]) << 8) \
				| int(bytes[offset + 3])
			offset += 4
			if word >= FRUIT_REJECTION_LIMIT:
				continue
			return _decode_fruit_value(word % FRUIT_SPACE)
	return []


## Deterministic 6-fruit sequence from a certificate DER. The function takes
## only the certificate bytes: there is intentionally no salt/nonce/sequence
## argument. If all 8 words of SHA-256(der) hit the rejection tail, subsequent
## blocks are SHA-256(der || counter) with a one-byte counter (1..255).
static func fruit_sequence_from_der(der: PackedByteArray) -> Array:
	if der == null or der.is_empty():
		return []
	var counter := 0
	while counter < 256:
		var input := der
		if counter > 0:
			input = der.duplicate()
			input.append(counter)
		var digest := sha256_bytes(input)
		var seq := fruit_sequence_from_digest_blocks([digest])
		if seq.size() == FRUIT_POSITIONS:
			return seq
		counter += 1
	return []


static func fruit_sequence_from_pem(pem: String) -> Array:
	return fruit_sequence_from_der(pem_to_der(pem))


static func _decode_fruit_value(value: int) -> Array:
	var out: Array = []
	var remaining := value
	for divisor in FRUIT_POWERS_12:
		var digit := int(remaining / int(divisor))
		remaining -= digit * int(divisor)
		out.append(clampi(digit, 0, FRUIT_COUNT - 1))
	return out


static func fruit_name(index: int) -> String:
	if index < 0 or index >= FRUIT_NAMES.size():
		return ""
	return str(FRUIT_NAMES[index])


## Human-readable fruit names in display order. Used for accessibility text;
## this is not a numeric confirmation code.
static func sequence_names(sequence: Array) -> String:
	var names: Array = []
	for value in sequence:
		var index = _as_int(value)
		if index == null or int(index) < 0 or int(index) >= FRUIT_COUNT:
			return ""
		names.append(fruit_name(int(index)))
	return ", ".join(names)


# --- identity wire messages --------------------------------------------------

static func make_nonce() -> PackedByteArray:
	return Crypto.new().generate_random_bytes(NONCE_BYTES)


static func nonce_is_valid(nonce_b64: String) -> bool:
	if nonce_b64 == null or nonce_b64.length() != 24 or not nonce_b64.ends_with("=="):
		return false
	if not _is_base64_alphabet(nonce_b64.substr(0, 22)):
		return false
	var raw := Marshalls.base64_to_raw(nonce_b64)
	return raw.size() == NONCE_BYTES and Marshalls.raw_to_base64(raw) == nonce_b64


## True when value is exactly six fruit indices in 0..FRUIT_COUNT-1.
static func sequence_is_valid(sequence) -> bool:
	if typeof(sequence) != TYPE_ARRAY or sequence.size() != FRUIT_POSITIONS:
		return false
	for value in sequence:
		if typeof(value) != TYPE_INT or int(value) < 0 or int(value) >= FRUIT_COUNT:
			return false
	return true


static func build_identity_request(game_port: int, nonce: PackedByteArray) -> PackedByteArray:
	if game_port < 1 or game_port > 65535:
		return PackedByteArray()
	if nonce == null or nonce.size() != NONCE_BYTES:
		return PackedByteArray()
	var message := {
		"magic": IDENTITY_MAGIC,
		"type": IDENTITY_REQUEST,
		"identity_protocol": IDENTITY_PROTOCOL,
		"lan_protocol": NetProtocol.LAN_PROTOCOL,
		"game_port": game_port,
		"nonce": Marshalls.raw_to_base64(nonce),
	}
	var data := JSON.stringify(message).to_utf8_buffer()
	if data.size() > MAX_IDENTITY_REQUEST_BYTES:
		return PackedByteArray()
	return data


## Validates an identity request and returns {game_port, nonce_b64, nonce}, or {}
## for anything malformed, oversized, or addressed to a different lobby port.
static func parse_identity_request(payload: PackedByteArray, expected_game_port: int) -> Dictionary:
	if payload == null or payload.is_empty() or payload.size() > MAX_IDENTITY_REQUEST_BYTES:
		return {}
	var text := payload.get_string_from_utf8()
	if text == "" or text.to_utf8_buffer() != payload:
		return {}
	var parsed = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return {}
	var req: Dictionary = parsed
	if str(req.get("magic", "")) != IDENTITY_MAGIC:
		return {}
	if str(req.get("type", "")) != IDENTITY_REQUEST:
		return {}
	var id_protocol = _as_int(req.get("identity_protocol", null))
	if id_protocol == null or int(id_protocol) != IDENTITY_PROTOCOL:
		return {}
	var lan_protocol = _as_int(req.get("lan_protocol", null))
	if lan_protocol == null or int(lan_protocol) != NetProtocol.LAN_PROTOCOL:
		return {}
	var game_port = _as_int(req.get("game_port", null))
	if game_port == null or int(game_port) < 1 or int(game_port) > 65535:
		return {}
	if int(game_port) != expected_game_port:
		return {}
	var nonce_b64 = req.get("nonce", null)
	if typeof(nonce_b64) != TYPE_STRING or not nonce_is_valid(str(nonce_b64)):
		return {}
	return {
		"game_port": int(game_port),
		"nonce_b64": str(nonce_b64),
		"nonce": Marshalls.base64_to_raw(str(nonce_b64)),
	}


static func build_identity_response(
		game_port: int, nonce_b64: String, host_label: String, cert_pem: String
) -> PackedByteArray:
	if game_port < 1 or game_port > 65535:
		return PackedByteArray()
	if not nonce_is_valid(nonce_b64):
		return PackedByteArray()
	if cert_pem == null or cert_pem == "" or pem_to_der(cert_pem).is_empty():
		return PackedByteArray()
	var label := host_label.strip_edges()
	if label.length() > MAX_HOST_LABEL_LENGTH:
		label = label.substr(0, MAX_HOST_LABEL_LENGTH)
	var message := {
		"magic": IDENTITY_MAGIC,
		"type": IDENTITY_RESPONSE,
		"identity_protocol": IDENTITY_PROTOCOL,
		"lan_protocol": NetProtocol.LAN_PROTOCOL,
		"game_port": game_port,
		"nonce": nonce_b64,
		"host_label": label,
		"cert_pem": cert_pem,
	}
	var data := JSON.stringify(message).to_utf8_buffer()
	if data.size() > MAX_IDENTITY_PACKET_BYTES:
		return PackedByteArray()
	return data


## Validates an identity response against the pending request. Returns
## {cert_pem, cert, sequence, host_label} or {}; network-provided sequences are
## never read: the sequence is always re-derived from the pinned certificate.
static func parse_identity_response(
		payload: PackedByteArray, expected_game_port: int, expected_nonce_b64: String
) -> Dictionary:
	if payload == null or payload.is_empty() or payload.size() > MAX_IDENTITY_PACKET_BYTES:
		return {}
	var text := payload.get_string_from_utf8()
	if text == "" or text.to_utf8_buffer() != payload:
		return {}
	var parsed = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return {}
	var resp: Dictionary = parsed
	if str(resp.get("magic", "")) != IDENTITY_MAGIC:
		return {}
	if str(resp.get("type", "")) != IDENTITY_RESPONSE:
		return {}
	var id_protocol = _as_int(resp.get("identity_protocol", null))
	if id_protocol == null or int(id_protocol) != IDENTITY_PROTOCOL:
		return {}
	var lan_protocol = _as_int(resp.get("lan_protocol", null))
	if lan_protocol == null or int(lan_protocol) != NetProtocol.LAN_PROTOCOL:
		return {}
	var game_port = _as_int(resp.get("game_port", null))
	if game_port == null or int(game_port) != expected_game_port:
		return {}
	var nonce_b64 = resp.get("nonce", null)
	if typeof(nonce_b64) != TYPE_STRING or str(nonce_b64) != expected_nonce_b64:
		return {}
	var cert_pem = resp.get("cert_pem", null)
	if typeof(cert_pem) != TYPE_STRING or str(cert_pem) == "":
		return {}
	var parsed_cert := parse_single_certificate(str(cert_pem))
	if parsed_cert.is_empty():
		return {}
	var host_label = resp.get("host_label", "Хозяин")
	if typeof(host_label) != TYPE_STRING:
		host_label = "Хозяин"
	return {
		"cert_pem": str(parsed_cert["cert_pem"]),
		"cert": parsed_cert["cert"],
		"sequence": parsed_cert["sequence"],
		"host_label": str(host_label).substr(0, MAX_HOST_LABEL_LENGTH),
	}


## True when a packet is an identity-response envelope for this pending
## request, regardless of certificate validity. The client uses this to report
## a malformed certificate as identity_invalid instead of waiting for timeout.
static func identity_response_matches_request(
		payload: PackedByteArray, expected_game_port: int, expected_nonce_b64: String
) -> bool:
	if payload == null or payload.is_empty() or payload.size() > MAX_IDENTITY_PACKET_BYTES:
		return false
	var parsed = JSON.parse_string(payload.get_string_from_utf8())
	if typeof(parsed) != TYPE_DICTIONARY:
		return false
	var resp: Dictionary = parsed
	if str(resp.get("magic", "")) != IDENTITY_MAGIC or str(resp.get("type", "")) != IDENTITY_RESPONSE:
		return false
	if _as_int(resp.get("identity_protocol", null)) != IDENTITY_PROTOCOL:
		return false
	if _as_int(resp.get("lan_protocol", null)) != NetProtocol.LAN_PROTOCOL:
		return false
	if _as_int(resp.get("game_port", null)) != expected_game_port:
		return false
	return str(resp.get("nonce", "")) == expected_nonce_b64


static func _as_int(value):
	if typeof(value) == TYPE_INT:
		return value
	if typeof(value) == TYPE_FLOAT:
		if is_nan(value) or is_inf(value) or value != floor(value):
			return null
		return int(value)
	return null


static func _is_base64_alphabet(text: String) -> bool:
	for i in text.length():
		var code := text.unicode_at(i)
		if (code >= 65 and code <= 90) or (code >= 97 and code <= 122) \
				or (code >= 48 and code <= 57) or code == 43 or code == 47 or code == 61:
			continue
		return false
	return true
