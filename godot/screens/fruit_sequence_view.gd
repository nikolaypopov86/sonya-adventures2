extends HBoxContainer
## Displays the six-fruit confirmation sequence from LanSecurity as local PNG
## sprites. It never uses Unicode emoji or digits, and it has no fallback that
## could turn the sequence into text: the pictures must come from the same
## bundled atlas on the host and every guest.

const LanSecurity := preload("res://net/lan_security.gd")

const ICON_ATLAS_SIZE := 64

var _icon_size := 48.0
var _sequence: Array = []
var _icons: Array = []
var _atlas: Texture2D = null


func _init() -> void:
	add_theme_constant_override("separation", 8)
	alignment = BoxContainer.ALIGNMENT_BEGIN
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_ensure_icons()


func _ensure_icons() -> void:
	if not _icons.is_empty():
		return
	if _atlas == null:
		_atlas = load(LanSecurity.FRUIT_ATLAS_PATH) as Texture2D
	for i in LanSecurity.FRUIT_POSITIONS:
		var icon := TextureRect.new()
		icon.name = "FruitIcon_%d" % i
		icon.custom_minimum_size = Vector2(_icon_size, _icon_size)
		icon.size = Vector2(_icon_size, _icon_size)
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		icon.visible = false
		add_child(icon)
		_icons.append(icon)


func set_icon_size(value: float) -> void:
	_icon_size = maxf(16.0, value)
	for icon in _icons:
		if icon != null:
			icon.custom_minimum_size = Vector2(_icon_size, _icon_size)
			icon.size = Vector2(_icon_size, _icon_size)


func set_sequence(sequence: Array) -> void:
	_ensure_icons()
	var normalized: Array = []
	if typeof(sequence) == TYPE_ARRAY and sequence.size() == LanSecurity.FRUIT_POSITIONS:
		for value in sequence:
			var index = _as_int(value)
			if index == null or int(index) < 0 or int(index) >= LanSecurity.FRUIT_COUNT:
				normalized.clear()
				break
			normalized.append(int(index))
	_sequence = normalized
	for i in _icons.size():
		var icon: TextureRect = _icons[i]
		if i < _sequence.size():
			icon.texture = _texture_for_index(int(_sequence[i]))
			icon.visible = icon.texture != null
			icon.accessibility_name = LanSecurity.fruit_name(int(_sequence[i]))
			icon.accessibility_description = "Фрукт в последовательности"
		else:
			icon.texture = null
			icon.visible = false
			icon.accessibility_name = ""
			icon.accessibility_description = ""
	_update_accessibility()


func _texture_for_index(index: int) -> Texture2D:
	if _atlas == null or index < 0 or index >= LanSecurity.FRUIT_COUNT:
		return null
	var atlas_tex := AtlasTexture.new()
	atlas_tex.atlas = _atlas
	atlas_tex.region = Rect2(index * ICON_ATLAS_SIZE, 0, ICON_ATLAS_SIZE, ICON_ATLAS_SIZE)
	return atlas_tex


func _update_accessibility() -> void:
	if _sequence.is_empty():
		accessibility_name = "Фрукты для сверки не загружены"
		accessibility_description = "Последовательность подтверждения недоступна."
		tooltip_text = ""
		return
	var names := LanSecurity.sequence_names(_sequence)
	accessibility_name = "Фрукты для сверки: " + names
	accessibility_description = "Сверьте все шесть фруктов и их порядок с экраном хозяина."
	tooltip_text = names


func get_sequence() -> Array:
	return _sequence.duplicate()


func get_icon_count() -> int:
	return _icons.size()


func get_visible_icon_count() -> int:
	var count := 0
	for icon in _icons:
		if icon != null and icon.visible:
			count += 1
	return count


func get_icon_texture(index: int) -> Texture2D:
	if index < 0 or index >= _icons.size() or _icons[index] == null:
		return null
	return _icons[index].texture


func get_accessibility_text() -> String:
	return accessibility_name


func _as_int(value):
	if typeof(value) == TYPE_INT:
		return value
	if typeof(value) == TYPE_FLOAT:
		if is_nan(value) or is_inf(value) or value != floor(value):
			return null
		return int(value)
	return null
