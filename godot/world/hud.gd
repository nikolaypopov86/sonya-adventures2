# HUD: CanvasLayer with a 1440x960 logical Control tree (Night Forest).
#
# Layout: one top row of compact dark plates — left: coins, fruits, score;
# centre: level, timer; right: hearts (solo only). Every plate is a
# PanelContainer sized by its content (dynamic width) on a shared 40 px row,
# so numbers growing from "0/63" to "12/63" never collide with neighbours.
# Coin and fruit icons share one 24 px size. In cooperative mode the personal
# score/hearts plates are hidden and each player gets a compact dark plate
# under the top row (no single large backdrop). Plate background alpha is the
# user's "Прозрачность HUD" preference (0.2..1.0, default 0.86); text and
# icons stay fully opaque so readability does not depend on the setting.
extends CanvasLayer

const Tex = preload("res://world/texture_util.gd")

const LOGICAL_W := 1440.0
const LOGICAL_H := 960.0
const MAX_HEARTS := 7

const PLATE_RADIUS := 4
const PLATE_PAD_H := 12.0
const PLATE_PAD_V := 6.0
const PLATE_HEIGHT := 40.0
const PLATE_GAP := 8.0
const EDGE_MARGIN := 16.0
const TOP_MARGIN := 12.0
const ICON_SIZE := 24.0
const ICON_GAP := 8.0
const HEART_GAP := 2.0

const HUD_INK := Color("f6f1e5")
const HUD_GOLD := Color("ffc857")
const HUD_SURFACE_RGB := Color(10.0 / 255.0, 26.0 / 255.0, 28.0 / 255.0)
const PLATE_ALPHA_DEFAULT := 0.86
const PLATE_ALPHA_MIN := 0.2
const PLATE_ALPHA_MAX := 1.0

var root: Control = null
var score_label: Label = null
var coins_label: Label = null
var level_label: Label = null
var timer_label: Label = null
var fruits_label: Label = null
var coin_icon: TextureRect = null
var fruit_icon: TextureRect = null
var heart_icons: Array = []
var update_count := 0

# Named plates (ui.md §6.9); also used by tests and by set_opacity().
var coin_plate: PanelContainer = null
var fruit_plate: PanelContainer = null
var score_plate: PanelContainer = null
var level_plate: PanelContainer = null
var timer_plate: PanelContainer = null
var hearts_plate: PanelContainer = null

var _snapshot: Dictionary = {}
var _font: Font = null
var _font_size := 19
var _text_color := HUD_INK
var _width := LOGICAL_W
var _height := LOGICAL_H
var _plate_alpha := PLATE_ALPHA_DEFAULT
var _plates: Array = []
var _top_left: HBoxContainer = null
var _top_center: CenterContainer = null
var _top_right: HBoxContainer = null


func setup(gameplay: Dictionary, _level: Dictionary, defaults: Dictionary) -> void:
	layer = 10
	var vp = gameplay.get("viewport", {})
	if typeof(vp) != TYPE_DICTIONARY:
		vp = {}
	_width = float(vp.get("width", LOGICAL_W))
	_height = float(vp.get("height", LOGICAL_H))
	var ui = gameplay.get("ui", {})
	if typeof(ui) != TYPE_DICTIONARY:
		ui = {}

	_font_size = maxi(1, int(_height) * 2 / 100)
	_font = Tex.load_font(str(ui.get("font_hud", "")))
	if _font == null:
		_font = ThemeDB.fallback_font
	# HUD text always uses the readable light ink of the dark plates, never
	# the level's default_text_color (which is usually black on bright tiles).
	_text_color = HUD_INK

	_snapshot = {
		"score": 0,
		"lives": 0,
		"level": int(defaults.get("level", 1)),
		"coins_collected": 0,
		"coins_total": int(defaults.get("coins_total", 0)),
		"fruits_collected": 0,
		"fruits_total": int(defaults.get("fruits_total", 0)),
		"timer_text": "--:--",
	}
	for key in _snapshot.keys():
		if defaults.has(key):
			_snapshot[key] = defaults[key]

	root = Control.new()
	root.name = "HudRoot"
	root.position = Vector2.ZERO
	root.size = Vector2(_width, _height)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	_plates.clear()
	_build_top_row(_level)
	_layout_top_right()
	_refresh(true)


# ---------------------------------------------------------------------------
# Top row: left / centre / right groups of dynamic plates
# ---------------------------------------------------------------------------

func _build_top_row(level: Dictionary) -> void:
	var pickups: Dictionary = level.get("pickups", {}) if typeof(level.get("pickups", {})) == TYPE_DICTIONARY else {}

	# --- left group: coins, fruits, score ------------------------------
	_top_left = HBoxContainer.new()
	_top_left.name = "TopLeft"
	_top_left.position = Vector2(EDGE_MARGIN, TOP_MARGIN)
	_top_left.add_theme_constant_override("separation", int(PLATE_GAP))
	_top_left.alignment = BoxContainer.ALIGNMENT_BEGIN
	_top_left.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(_top_left)

	coin_icon = _make_icon(_first_sprite(pickups.get("coins", [])), "res://assets/tilesets/coins/coin_0.png", [0, 0, 16, 16], ICON_SIZE)
	coin_icon.name = "CoinIcon"
	coins_label = _make_label("0/0", HORIZONTAL_ALIGNMENT_LEFT)
	coins_label.name = "CoinsLabel"
	coin_plate = _make_icon_plate("CoinsPlate", coin_icon, coins_label)
	_top_left.add_child(coin_plate)

	fruit_icon = _make_icon(_first_sprite(pickups.get("fruits", [])), "res://assets/tilesets/fruit.png", [0, 0, 16, 16], ICON_SIZE)
	fruit_icon.name = "FruitIcon"
	fruits_label = _make_label("0/0", HORIZONTAL_ALIGNMENT_LEFT)
	fruits_label.name = "FruitsLabel"
	fruit_plate = _make_icon_plate("FruitsPlate", fruit_icon, fruits_label)
	_top_left.add_child(fruit_plate)

	score_label = _make_label("Score: 0", HORIZONTAL_ALIGNMENT_LEFT)
	score_label.name = "ScoreLabel"
	score_plate = _make_label_plate("ScorePlate", score_label)
	_top_left.add_child(score_plate)

	# --- centre group: level, timer ------------------------------------
	_top_center = CenterContainer.new()
	_top_center.name = "TopCenter"
	_top_center.position = Vector2(0.0, TOP_MARGIN)
	_top_center.size = Vector2(_width, PLATE_HEIGHT)
	_top_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(_top_center)
	var center_box := HBoxContainer.new()
	center_box.name = "CenterGroup"
	center_box.add_theme_constant_override("separation", int(PLATE_GAP))
	center_box.alignment = BoxContainer.ALIGNMENT_CENTER
	center_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_top_center.add_child(center_box)

	level_label = _make_label("Lvl: 1", HORIZONTAL_ALIGNMENT_CENTER)
	level_label.name = "LevelLabel"
	level_plate = _make_label_plate("LevelPlate", level_label)
	center_box.add_child(level_plate)

	timer_label = _make_label("--:--", HORIZONTAL_ALIGNMENT_CENTER)
	timer_label.name = "TimerLabel"
	timer_plate = _make_label_plate("TimerPlate", timer_label)
	center_box.add_child(timer_plate)

	# --- right group: hearts -------------------------------------------
	_top_right = HBoxContainer.new()
	_top_right.name = "TopRight"
	_top_right.position = Vector2(_width - EDGE_MARGIN, TOP_MARGIN)
	_top_right.alignment = BoxContainer.ALIGNMENT_END
	_top_right.add_theme_constant_override("separation", int(PLATE_GAP))
	_top_right.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(_top_right)

	hearts_plate = _make_plate("HeartsPlate")
	var heart_row := HBoxContainer.new()
	heart_row.name = "HeartsRow"
	heart_row.add_theme_constant_override("separation", int(HEART_GAP))
	heart_row.alignment = BoxContainer.ALIGNMENT_END
	heart_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hearts_plate.add_child(heart_row)
	var heart_sprite := _first_sprite(pickups.get("hearts", []))
	for i in MAX_HEARTS:
		var icon := _make_icon(heart_sprite, "res://assets/tilesets/heart_16x16.png", [0, 0, 16, 16], ICON_SIZE)
		icon.name = "HeartIcon_%d" % i
		icon.visible = false
		heart_row.add_child(icon)
		heart_icons.append(icon)
	_top_right.add_child(hearts_plate)


func _plate_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(HUD_SURFACE_RGB.r, HUD_SURFACE_RGB.g, HUD_SURFACE_RGB.b, _plate_alpha)
	sb.set_corner_radius_all(PLATE_RADIUS)
	sb.content_margin_left = PLATE_PAD_H
	sb.content_margin_right = PLATE_PAD_H
	sb.content_margin_top = PLATE_PAD_V
	sb.content_margin_bottom = PLATE_PAD_V
	return sb


func _make_plate(plate_name: String, height: float = PLATE_HEIGHT) -> PanelContainer:
	var plate := PanelContainer.new()
	plate.name = plate_name
	plate.custom_minimum_size = Vector2(0.0, height)
	plate.mouse_filter = Control.MOUSE_FILTER_IGNORE
	plate.add_theme_stylebox_override("panel", _plate_style())
	_plates.append(plate)
	return plate


func _make_icon_plate(plate_name: String, icon: TextureRect, label: Label) -> PanelContainer:
	var plate := _make_plate(plate_name)
	var row := HBoxContainer.new()
	row.name = "Content"
	row.add_theme_constant_override("separation", int(ICON_GAP))
	row.alignment = BoxContainer.ALIGNMENT_BEGIN
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(icon)
	row.add_child(label)
	plate.add_child(row)
	return plate


func _make_label_plate(plate_name: String, label: Label) -> PanelContainer:
	var plate := _make_plate(plate_name)
	var row := HBoxContainer.new()
	row.name = "Content"
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(label)
	plate.add_child(row)
	return plate


# ---------------------------------------------------------------------------
# Content helpers
# ---------------------------------------------------------------------------

func _first_sprite(entries) -> Dictionary:
	if typeof(entries) == TYPE_ARRAY and entries.size() > 0:
		var entry = entries[0]
		if typeof(entry) == TYPE_DICTIONARY:
			var sprite = entry.get("sprite", null)
			if typeof(sprite) == TYPE_DICTIONARY:
				return sprite
	return {}


func _make_label(text: String, align: int = HORIZONTAL_ALIGNMENT_LEFT) -> Label:
	var label := Label.new()
	label.text = text
	label.horizontal_alignment = align
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.clip_text = false
	if _font != null:
		label.add_theme_font_override("font", _font)
	label.add_theme_font_size_override("font_size", _font_size)
	label.add_theme_color_override("font_color", _text_color)
	return label


func _make_icon(sprite: Dictionary, fallback_path: String, fallback_region: Array, icon_size: float) -> TextureRect:
	var tex: Texture2D = null
	if not sprite.is_empty():
		var path := str(sprite.get("texture", ""))
		var base := Tex.load_texture(path if path != "" else fallback_path)
		if base != null:
			var region = sprite.get("region", [])
			if typeof(region) == TYPE_ARRAY and region.size() == 4:
				tex = Tex.make_atlas(base, region)
			else:
				tex = base
	if tex == null:
		var base2 := Tex.load_texture(fallback_path)
		if base2 != null:
			tex = Tex.make_atlas(base2, fallback_region)
	var rect := TextureRect.new()
	rect.texture = tex
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	rect.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	rect.custom_minimum_size = Vector2(icon_size, icon_size)
	rect.size = Vector2(icon_size, icon_size)
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return rect


# ---------------------------------------------------------------------------
# Opacity preference ("Прозрачность HUD", 0.2..1.0)
# ---------------------------------------------------------------------------

## Applies the user's opacity to every HUD plate background (solo and coop).
## Values outside 0.2..1.0 are clamped. Text and icons keep full opacity.
func set_opacity(value: float) -> void:
	_plate_alpha = clampf(value, PLATE_ALPHA_MIN, PLATE_ALPHA_MAX)
	_apply_plate_opacity()


func get_hud_opacity() -> float:
	return _plate_alpha


func _apply_plate_opacity() -> void:
	for plate in _plates:
		if plate == null or not is_instance_valid(plate):
			continue
		var sb = plate.get_theme_stylebox("panel")
		if sb is StyleBoxFlat:
			(sb as StyleBoxFlat).bg_color = Color(HUD_SURFACE_RGB.r, HUD_SURFACE_RGB.g, HUD_SURFACE_RGB.b, _plate_alpha)


# ---------------------------------------------------------------------------
# View updates
# ---------------------------------------------------------------------------

# Update from a Go View dictionary; only changed values cause a refresh.
func apply_view(view: Dictionary) -> void:
	if typeof(view) != TYPE_DICTIONARY:
		return
	var snap := _snapshot.duplicate(true)
	if view.has("score"):
		snap["score"] = int(view.get("score", snap.get("score", 0)))
	if view.has("lives"):
		snap["lives"] = int(view.get("lives", snap.get("lives", 0)))
	if view.has("level"):
		snap["level"] = int(view.get("level", snap.get("level", 0)))
	var c = view.get("coins", null)
	if typeof(c) == TYPE_DICTIONARY:
		snap["coins_collected"] = int(c.get("collected", snap.get("coins_collected", 0)))
		snap["coins_total"] = int(c.get("total", snap.get("coins_total", 0)))
	var f = view.get("fruits", null)
	if typeof(f) == TYPE_DICTIONARY:
		snap["fruits_collected"] = int(f.get("collected", snap.get("fruits_collected", 0)))
		snap["fruits_total"] = int(f.get("total", snap.get("fruits_total", 0)))
	var t = view.get("timer", null)
	if typeof(t) == TYPE_DICTIONARY:
		snap["timer_text"] = str(t.get("display", snap.get("timer_text", "--:--")))
	if snap == _snapshot:
		return
	_snapshot = snap
	update_count += 1
	_refresh(false)


func _refresh(_force: bool) -> void:
	if score_label != null:
		score_label.text = "Score: %d" % int(_snapshot.get("score", 0))
	if coins_label != null:
		coins_label.text = "%d/%d" % [int(_snapshot.get("coins_collected", 0)), int(_snapshot.get("coins_total", 0))]
	if level_label != null:
		level_label.text = "Lvl: %d" % int(_snapshot.get("level", 0))
	if timer_label != null:
		timer_label.text = str(_snapshot.get("timer_text", "--:--"))
	if fruits_label != null:
		fruits_label.text = "%d/%d" % [int(_snapshot.get("fruits_collected", 0)), int(_snapshot.get("fruits_total", 0))]
	var lives := clampi(int(_snapshot.get("lives", 0)), 0, MAX_HEARTS)
	for i in heart_icons.size():
		heart_icons[i].visible = i < lives
	_layout_top_right()


## Right-aligns the hearts group to the top-right edge. Its width follows the
## number of visible hearts because the plate is sized by its content.
func _layout_top_right() -> void:
	if _top_right == null or not is_instance_valid(_top_right):
		return
	_top_right.reset_size()
	_top_right.position = Vector2(_width - EDGE_MARGIN - _top_right.size.x, TOP_MARGIN)


func get_snapshot() -> Dictionary:
	return _snapshot.duplicate(true)


# --- cooperative mode (LAN): shared top row + per-player plates -------------
# Solo setup()/apply_view() keep working unchanged. In LAN mode the single
# score/hearts plates are hidden; under the shared top row each player gets a
# compact dark plate with colour swatch, name, personal hearts/score and
# status. The local player's row carries a "▶" marker as well as the palette
# colour, so rows are distinguishable without relying on colour alone.

var coop_mode := false
var coop_panel: VBoxContainer = null
var _coop_rows: Dictionary = {}            # player_id -> {row, plate, label, swatch}
var _coop_palette_colors: Dictionary = {}  # palette id -> Color
var _coop_local_id := 0


func setup_coop(gameplay: Dictionary, level: Dictionary, defaults: Dictionary) -> void:
	setup(gameplay, level, defaults)
	coop_mode = true
	# Personal score/hearts move into the per-player plates.
	if score_plate != null:
		score_plate.visible = false
	if score_label != null:
		score_label.visible = false
	if hearts_plate != null:
		hearts_plate.visible = false
	for icon in heart_icons:
		icon.visible = false
	var pl = gameplay.get("player", {})
	if typeof(pl) == TYPE_DICTIONARY:
		var palettes = pl.get("palettes", [])
		if typeof(palettes) == TYPE_ARRAY:
			for entry in palettes:
				if typeof(entry) != TYPE_DICTIONARY:
					continue
				var colors = entry.get("colors", {})
				if typeof(colors) == TYPE_DICTIONARY:
					var rgb = colors.get("main", null)
					if typeof(rgb) == TYPE_ARRAY and rgb.size() >= 3:
						_coop_palette_colors[str(entry.get("id", ""))] = Color(
							float(rgb[0]) / 255.0, float(rgb[1]) / 255.0, float(rgb[2]) / 255.0, 1.0)
	coop_panel = VBoxContainer.new()
	coop_panel.name = "CoopPlayers"
	coop_panel.position = Vector2(EDGE_MARGIN, TOP_MARGIN + PLATE_HEIGHT + PLATE_GAP)
	coop_panel.add_theme_constant_override("separation", 4)
	coop_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(coop_panel)


func _coop_row_for(player_id: int) -> Dictionary:
	if _coop_rows.has(player_id):
		return _coop_rows[player_id]
	var row := HBoxContainer.new()
	row.name = "PlayerRow_%d" % player_id
	row.alignment = BoxContainer.ALIGNMENT_BEGIN
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# A wrapper with expand-fill keeps the plate at its content width
	# (left-aligned) instead of stretching it across the whole panel.
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var plate := _make_plate("RowPlate", 34.0)
	plate.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	row.add_child(plate)

	var content := HBoxContainer.new()
	content.name = "RowContent"
	content.add_theme_constant_override("separation", 8)
	content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	plate.add_child(content)

	var swatch := ColorRect.new()
	swatch.name = "Swatch"
	swatch.custom_minimum_size = Vector2(14, 14)
	swatch.size = Vector2(14, 14)
	swatch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	swatch.mouse_filter = Control.MOUSE_FILTER_IGNORE
	content.add_child(swatch)

	var label := Label.new()
	label.name = "Label"
	label.add_theme_font_override("font", _font)
	label.add_theme_font_size_override("font_size", _font_size)
	label.add_theme_color_override("font_color", HUD_INK)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	content.add_child(label)

	coop_panel.add_child(row)
	var entry := {"row": row, "plate": plate, "label": label, "swatch": swatch}
	_coop_rows[player_id] = entry
	return entry


static func _coop_status_text(p: Dictionary) -> String:
	if not bool(p.get("connected", true)):
		return "отключился"
	if bool(p.get("eliminated", false)):
		return "выбыл до следующего уровня"
	if bool(p.get("at_exit", false)):
		return "на выходе"
	return "в игре"


static func _coop_timer_text(timer: Dictionary) -> String:
	if not bool(timer.get("enabled", false)):
		return "--:--"
	var display := str(timer.get("display", ""))
	if display != "":
		return display
	var ms := int(timer.get("remaining_ms", 0))
	var seconds := int(ceil(float(maxi(ms, 0)) / 1000.0))
	return "%02d:%02d" % [seconds / 60, seconds % 60]


func apply_coop_view(view: Dictionary, local_player_id: int) -> void:
	if typeof(view) != TYPE_DICTIONARY:
		return
	_coop_local_id = local_player_id
	# Shared top row: level, timer, shared coins/fruits via the solo layout
	# (personal score/hearts stay hidden).
	var top := {}
	if view.has("level"):
		top["level"] = int(view.get("level", 1))
	for key in ["coins", "fruits"]:
		if view.has(key):
			top[key] = view[key]
	if view.has("timer"):
		var timer = view.get("timer", {})
		if typeof(timer) == TYPE_DICTIONARY:
			top["timer_text"] = _coop_timer_text(timer)
	apply_view(top)
	var players = view.get("players", [])
	if typeof(players) != TYPE_ARRAY:
		return
	var seen := {}
	for p in players:
		if typeof(p) != TYPE_DICTIONARY:
			continue
		var pid := int(p.get("id", 0))
		if pid <= 0:
			continue
		seen[pid] = true
		var entry := _coop_row_for(pid)
		var color_id := str(p.get("palette", ""))
		var swatch: ColorRect = entry["swatch"]
		if _coop_palette_colors.has(color_id):
			swatch.color = _coop_palette_colors[color_id]
		else:
			swatch.color = _COOP_FALLBACK_COLOR
		var label: Label = entry["label"]
		var marker := "▶ " if pid == local_player_id else "  "
		var name := str(p.get("label", "Гость %d" % pid))
		if name == "":
			name = "Игрок %d" % pid
		label.text = "%s%s   ♥ %d/%d   Очки: %d   %s" % [
			marker, name, int(p.get("lives", 0)), int(p.get("max_lives", 0)),
			int(p.get("score", 0)), _coop_status_text(p),
		]
	for pid in _coop_rows.keys():
		if not seen.has(pid):
			(_coop_rows[pid]["row"] as Control).visible = false
	if coop_panel != null and is_instance_valid(coop_panel):
		coop_panel.reset_size()


const _COOP_FALLBACK_COLOR := Color(0.81, 0.39, 0.11, 1.0)


func get_coop_row(player_id: int) -> Control:
	if not _coop_rows.has(player_id):
		return null
	return _coop_rows[player_id]["row"]


func get_coop_label_text(player_id: int) -> String:
	if not _coop_rows.has(player_id):
		return ""
	return (_coop_rows[player_id]["label"] as Label).text


func get_coop_local_id() -> int:
	return _coop_local_id
