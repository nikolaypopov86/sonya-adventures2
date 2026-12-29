extends RefCounted
## Pure player display-name policy shared by the name dialog and the LAN host.
##
## A name is presentation data, not an identity or an account: duplicates are
## allowed and the host remains the authority for every roster label. The policy
## is intentionally narrow (Cyrillic + Latin letters, digits, spaces, hyphen and
## apostrophe) so the name fits the existing fonts, labels and wire limit.

const MAX_LENGTH := 16
const MAX_UTF8_BYTES := 64

const HOST_FALLBACK := "Хозяин"
const GUEST_FALLBACK_PREFIX := "Гость"

const ERROR_EMPTY := "empty"
const ERROR_TOO_LONG := "too_long"
const ERROR_BAD_CHARS := "bad_chars"
const ERROR_NO_LETTER := "no_letter"

const MESSAGE_EMPTY := "Введите имя персонажа"
const MESSAGE_TOO_LONG := "Имя должно быть не длиннее 16 символов"
const MESSAGE_BAD_CHARS := "Используйте буквы, цифры, пробел, дефис или апостроф"
const MESSAGE_NO_LETTER := "В имени должна быть хотя бы одна буква"

const _SPACE := 32
const _HYPHEN := 45
const _APOSTROPHE := 39


## Trims ordinary U+0020 spaces at both ends and collapses runs of ordinary
## spaces inside. Tabs, line breaks and other whitespace are deliberately not
## normalized: validate() rejects them as unsupported characters.
static func normalize(raw: String) -> String:
	var start := 0
	var finish := raw.length()
	while start < finish and raw.unicode_at(start) == _SPACE:
		start += 1
	while finish > start and raw.unicode_at(finish - 1) == _SPACE:
		finish -= 1
	var out := ""
	var previous_was_space := false
	for i in range(start, finish):
		var codepoint := raw.unicode_at(i)
		if codepoint == _SPACE:
			if previous_was_space:
				continue
			previous_was_space = true
			out += " "
		else:
			previous_was_space = false
			out += raw.substr(i, 1)
	return out


## Validates an untrusted value and returns:
## {ok: bool, name: String (normalized when ok), error: String, message: String}.
## The function never throws on non-string JSON values.
static func validate(raw) -> Dictionary:
	if typeof(raw) != TYPE_STRING:
		return _failure(ERROR_BAD_CHARS, MESSAGE_BAD_CHARS)
	var normalized := normalize(str(raw))
	if normalized == "":
		return _failure(ERROR_EMPTY, MESSAGE_EMPTY)
	if normalized.length() > MAX_LENGTH \
			or normalized.to_utf8_buffer().size() > MAX_UTF8_BYTES:
		return _failure(ERROR_TOO_LONG, MESSAGE_TOO_LONG)
	var has_letter := false
	for i in range(normalized.length()):
		var codepoint := normalized.unicode_at(i)
		if _is_latin_letter(codepoint) or _is_cyrillic_letter(codepoint):
			has_letter = true
		elif _is_digit(codepoint) or codepoint == _SPACE \
				or codepoint == _HYPHEN or codepoint == _APOSTROPHE:
			pass
		else:
			return _failure(ERROR_BAD_CHARS, MESSAGE_BAD_CHARS)
	if not has_letter:
		return _failure(ERROR_NO_LETTER, MESSAGE_NO_LETTER)
	return {
		"ok": true,
		"name": normalized,
		"error": "",
		"message": "",
	}


## Returns the normalized valid name or the supplied fallback.
static func validated_or(raw, fallback: String) -> String:
	var result: Dictionary = validate(raw)
	if bool(result["ok"]):
		return str(result["name"])
	return fallback


static func fallback_for_player(player_id: int) -> String:
	return "%s %d" % [GUEST_FALLBACK_PREFIX, player_id]


static func _failure(code: String, message: String) -> Dictionary:
	return {
		"ok": false,
		"name": "",
		"error": code,
		"message": message,
	}


static func _is_digit(codepoint: int) -> bool:
	return codepoint >= 48 and codepoint <= 57


static func _is_latin_letter(codepoint: int) -> bool:
	return (codepoint >= 65 and codepoint <= 90) \
		or (codepoint >= 97 and codepoint <= 122)


static func _is_cyrillic_letter(codepoint: int) -> bool:
	return codepoint == 0x0401 or codepoint == 0x0451 \
		or (codepoint >= 0x0410 and codepoint <= 0x044F)
