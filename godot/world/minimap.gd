# Minimap: CanvasLayer below the HUD. Uses the baked minimap PNG (never
# Texture2D.get_image()), sized 432 x 432*map_h/map_w, top-right by config.
extends CanvasLayer

const Tex = preload("res://world/texture_util.gd")

const MARKER_SIZE := 4.0
const PLATFORM_MARKER_SIZE := 4.0
const BORDER_WIDTH := 2.0
const PLATFORM_MARKER_COLOR := Color(1.0, 0.5, 0.0, 1.0)
const DEFAULT_PANEL_OPACITY := 0.92
const MIN_PANEL_OPACITY := 0.2

var root: Control = null
var map_rect: TextureRect = null
var border: ColorRect = null
var player_marker: ColorRect = null
var platform_markers: Array = []
var minimap_size := Vector2.ZERO
var minimap_position := Vector2.ZERO
var map_size := Vector2(800.0, 640.0)

var _open := false
var _marker_color := Color(1.0, 0.0, 1.0, 1.0)
var _platform_refs: Array = []
var _has_texture := false
var _frame_style: StyleBoxFlat = null
var _panel_opacity := DEFAULT_PANEL_OPACITY


func setup(
		gameplay: Dictionary, level: Dictionary, platforms: Array, texture: Texture2D,
		p_panel_opacity: float = DEFAULT_PANEL_OPACITY
) -> void:
	layer = 5
	visible = false
	_open = false
	_panel_opacity = clampf(p_panel_opacity, MIN_PANEL_OPACITY, 1.0)
	map_size = Vector2(float(level.get("width_px", 800.0)), float(level.get("height_px", 640.0)))
	if map_size.x <= 0.0:
		map_size.x = 1.0
	if map_size.y <= 0.0:
		map_size.y = 1.0
	_platform_refs = platforms.duplicate()

	var vp = gameplay.get("viewport", {})
	if typeof(vp) != TYPE_DICTIONARY:
		vp = {}
	var view_w := float(vp.get("width", 1440.0))
	var view_h := float(vp.get("height", 960.0))
	var ui = gameplay.get("ui", {})
	if typeof(ui) != TYPE_DICTIONARY:
		ui = {}
	var mm = ui.get("minimap", {})
	if typeof(mm) != TYPE_DICTIONARY:
		mm = {}
	var width_part := float(mm.get("width_part", 0.3))
	var pos_right := bool(mm.get("pos_right", true))
	var pos_top := bool(mm.get("pos_top", true))
	_marker_color = Tex.color_from_rgba(mm.get("marker_color", [255, 0, 255, 255]), Color(1.0, 0.0, 1.0, 1.0))

	var w := int(view_w * width_part)      # 1440 * 0.3 = 432
	if w < 1:
		w = 1
	var aspect := map_size.x / map_size.y
	var h := int(float(w) / aspect)        # 432 * map_h / map_w, truncated like the source
	if h < 1:
		h = 1
	minimap_size = Vector2(float(w), float(h))
	# Source game/minimap.py places the map in Arcade Y-up coordinates
	# (centre_y = H*7/8 - h/2 for the top position). Converted to Godot Y-down:
	# top position -> top edge at H - H*7/8 (= 120 for a 960-high viewport),
	# bottom position -> top edge at H - h. X is unchanged (right edge flush).
	var x := (view_w - float(w)) if pos_right else 0.0
	var y := (view_h - floorf(view_h * 7.0 / 8.0)) if pos_top else (view_h - float(h))
	minimap_position = Vector2(x, y)

	root = Control.new()
	root.name = "MinimapRoot"
	root.position = Vector2.ZERO
	root.size = Vector2(view_w, view_h)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	# Dark rounded frame + title, so the minimap does not float as a raw crop
	# over bright sky. The black Border below stays for the compatibility test.
	var frame_left := maxf(4.0, x - 10.0)
	var frame_top := maxf(4.0, y - 30.0)
	var frame_right := minf(view_w, x + float(w) + 10.0)
	var frame_bottom := minf(view_h, y + float(h) + 10.0)
	var frame := Panel.new()
	frame.name = "Frame"
	frame.position = Vector2(frame_left, frame_top)
	frame.size = Vector2(maxf(1.0, frame_right - frame_left), maxf(1.0, frame_bottom - frame_top))
	frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var frame_style := StyleBoxFlat.new()
	frame_style.bg_color = Color(0.039216, 0.137255, 0.196078, _panel_opacity)
	frame_style.border_color = Color(0.207843, 0.407843, 0.466667, 1.0)
	frame_style.set_border_width_all(2)
	frame_style.set_corner_radius_all(16)
	_frame_style = frame_style
	frame.add_theme_stylebox_override("panel", frame_style)
	root.add_child(frame)
	var title := Label.new()
	title.name = "MinimapTitle"
	title.text = "КАРТА ПРИКЛЮЧЕНИЙ"
	title.position = Vector2(frame_left + 12.0, frame_top + 2.0)
	title.size = Vector2(maxf(80.0, float(w) - 24.0), 24.0)
	title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var title_font := Tex.load_font("res://assets/fonts/Roboto/Roboto-Bold.ttf")
	if title_font != null:
		title.add_theme_font_override("font", title_font)
	title.add_theme_font_size_override("font_size", 16)
	title.add_theme_color_override("font_color", Color(1.0, 0.972549, 0.905882, 1.0))
	root.add_child(title)

	border = ColorRect.new()
	border.name = "Border"
	border.color = Color(0.0, 0.0, 0.0, 1.0)
	border.position = minimap_position - Vector2(BORDER_WIDTH, BORDER_WIDTH)
	border.size = minimap_size + Vector2(BORDER_WIDTH * 2.0, BORDER_WIDTH * 2.0)
	border.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(border)

	map_rect = TextureRect.new()
	map_rect.name = "Map"
	map_rect.texture = texture
	_has_texture = texture != null
	map_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	map_rect.stretch_mode = TextureRect.STRETCH_SCALE
	map_rect.position = minimap_position
	map_rect.size = minimap_size
	map_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(map_rect)

	for i in _platform_refs.size():
		var p = _platform_refs[i]
		var marker := ColorRect.new()
		marker.name = "PlatformMarker_%d" % i
		marker.color = PLATFORM_MARKER_COLOR
		marker.size = Vector2(PLATFORM_MARKER_SIZE, PLATFORM_MARKER_SIZE)
		marker.mouse_filter = Control.MOUSE_FILTER_IGNORE
		root.add_child(marker)
		platform_markers.append(marker)

	player_marker = ColorRect.new()
	player_marker.name = "PlayerMarker"
	player_marker.color = _marker_color
	player_marker.size = Vector2(MARKER_SIZE, MARKER_SIZE)
	player_marker.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(player_marker)

	update_platforms(_platform_refs)
	update_player(Vector2.ZERO)


func _map_point(world_pos: Vector2) -> Vector2:
	return minimap_position + Vector2(
		world_pos.x / map_size.x * minimap_size.x,
		world_pos.y / map_size.y * minimap_size.y
	)


func update_player(world_pos: Vector2) -> void:
	if player_marker == null:
		return
	player_marker.position = _map_point(world_pos) - Vector2(MARKER_SIZE, MARKER_SIZE) * 0.5


func update_platforms(platforms: Array = []) -> void:
	var refs: Array = platforms if platforms.size() > 0 else _platform_refs
	var count := mini(platform_markers.size(), refs.size())
	for i in count:
		var p = refs[i]
		if p == null or not is_instance_valid(p):
			continue
		platform_markers[i].position = _map_point(p.position) - Vector2(PLATFORM_MARKER_SIZE, PLATFORM_MARKER_SIZE) * 0.5


func set_panel_opacity(value: float) -> void:
	_panel_opacity = clampf(value, MIN_PANEL_OPACITY, 1.0)
	if _frame_style == null:
		return
	var background := _frame_style.bg_color
	background.a = _panel_opacity
	_frame_style.bg_color = background


func get_panel_opacity() -> float:
	return _panel_opacity


func set_open(open: bool) -> void:
	_open = open
	visible = open


func is_open() -> bool:
	return _open


func has_texture() -> bool:
	return _has_texture


# --- cooperative mode: markers for every living cat -------------------------
# Each marker has its palette colour, the local player's marker is larger and
# carries a "▶" label; every marker also shows the slot number, so the minimap
# does not depend on colour alone.

var coop_mode := false
var _coop_markers: Dictionary = {}   # player_id -> {marker: ColorRect, label: Label}
var _coop_local_id := 0


func setup_coop_markers(local_player_id: int) -> void:
	coop_mode = true
	_coop_local_id = local_player_id
	if player_marker != null:
		player_marker.visible = false


func _coop_marker_for(player_id: int, color: Color) -> Dictionary:
	if _coop_markers.has(player_id):
		var existing: Dictionary = _coop_markers[player_id]
		(existing["marker"] as ColorRect).color = color
		return existing
	var is_local := player_id == _coop_local_id
	var size := 8.0 if is_local else 5.0
	var marker := ColorRect.new()
	marker.name = "CoopMarker_%d" % player_id
	marker.color = color
	marker.size = Vector2(size, size)
	marker.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(marker)
	var label := Label.new()
	label.name = "CoopLabel_%d" % player_id
	label.text = ("▶%d" if is_local else "%d") % player_id
	label.add_theme_font_size_override("font_size", 10)
	label.add_theme_color_override("font_color", Color.WHITE)
	label.add_theme_color_override("font_outline_color", Color.BLACK)
	label.add_theme_constant_override("outline_size", 2)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(label)
	var entry := {"marker": marker, "label": label}
	_coop_markers[player_id] = entry
	return entry


## players: [{id:int, pos:Vector2, color:Color, alive:bool}]
func update_coop_players(players: Array) -> void:
	for entry in players:
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var pid := int(entry.get("id", 0))
		if pid <= 0:
			continue
		var color: Color = entry.get("color", _marker_color) if typeof(entry.get("color", _marker_color)) == TYPE_COLOR else _marker_color
		var m := _coop_marker_for(pid, color)
		var marker: ColorRect = m["marker"]
		var label: Label = m["label"]
		var alive := bool(entry.get("alive", true))
		marker.visible = alive
		label.visible = alive
		if not alive:
			continue
		var p := _map_point(entry.get("pos", Vector2.ZERO))
		var sz := marker.size.x
		marker.position = p - Vector2(sz, sz) * 0.5
		label.position = p + Vector2(sz * 0.5 + 1.0, -sz * 0.5 - 2.0)


func get_coop_marker_count() -> int:
	return _coop_markers.size()


func is_coop_mode() -> bool:
	return coop_mode
