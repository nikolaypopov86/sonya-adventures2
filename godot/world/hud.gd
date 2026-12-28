# HUD: CanvasLayer with a 1440x960 logical Control tree.
# The top counter strip is laid out explicitly (no coin/fruit captions, larger
# icons, wider gaps); solo hearts/minimap keep their original positions.
# Emoji glyphs are replaced by texture icons (coin_0, fruit atlas region,
# heart atlas region) — documented deviation.
extends CanvasLayer

const Tex = preload("res://world/texture_util.gd")

const LOGICAL_W := 1440.0
const LOGICAL_H := 960.0
const MAX_HEARTS := 7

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

var _snapshot: Dictionary = {}
var _font: Font = null
var _font_size := 22
var _text_color := Color.BLACK
var _panel_opacity := 0.92
var _solo_score_plate: Panel = null
var _solo_hearts_plate: Panel = null
var _coins_plate: Panel = null
var _fruits_plate: Panel = null
var _level_plate: Panel = null
var _timer_plate: Panel = null
var _coop_font: Font = null

const HUD_INK := Color(1.0, 0.972549, 0.905882, 1.0)
const HUD_PANEL_BG := Color(0.039216, 0.137255, 0.196078, 0.94)
const HUD_PANEL_BORDER := Color(0.207843, 0.407843, 0.466667, 1.0)
const HUD_SUN := Color(1.0, 0.788235, 0.301961, 1.0)
const HUD_MINT := Color(0.274510, 0.721569, 0.541176, 1.0)
const HUD_CORAL := Color(0.788235, 0.250980, 0.196078, 1.0)
const HUD_VIOLET := Color(0.721569, 0.654902, 0.909804, 1.0)
const DEFAULT_PANEL_OPACITY := 0.92
const MIN_PANEL_OPACITY := 0.2

# Top counter strip geometry. Resource plates hold an icon and a count only:
# there are no "МОНЕТЫ"/"ФРУКТЫ" captions. Icons grew from 26/32 px to 40/44 px,
# the icon-to-count gap is about 20 px, and neighbouring plates are 16 px apart.
const TOP_ROW_Y := 22.0
const TOP_ROW_H := 68.0
const HUD_LEFT := 12.0
const RESOURCE_PLATE_W := 220.0
const RESOURCE_GAP := 16.0
const RESOURCE_STACK_GAP := 12.0
const RESOURCE_ICON_LEFT := 26.0
const RESOURCE_ICON_BOX_W := 44.0
const RESOURCE_LABEL_LEFT := 90.0
const RESOURCE_LABEL_W := 108.0
const COIN_ICON_SIZE := 40.0
const FRUIT_ICON_SIZE := 44.0
const TOP_GROUP_GAP := 16.0
const SOLO_SCORE_X := 342.0
const SOLO_SCORE_W := 260.0
const SOLO_SCORE_PAD_X := 24.0
const SOLO_LEVEL_X := 618.0
const SOLO_LEVEL_W := 170.0
const SOLO_TIMER_X := 804.0
const SOLO_TIMER_W := 190.0
const HEARTS_X := 1104.0
const HEARTS_W := 332.0
const HEART_ICON_SIZE := 42.0
const HEART_SPACING := 44.0
## Solo hearts plate: fixed right edge, width follows the visible heart count.
## One heart = 23 px left pad + 42 px icon + 3 px right pad = 68 px; every
## additional heart adds HEART_SPACING (44 px), so 7 hearts give 332 px.
const HEARTS_PLATE_RIGHT := 1436.0
const HEARTS_PLATE_ONE_W := 68.0


func setup(gameplay: Dictionary, level: Dictionary, defaults: Dictionary) -> void:
	layer = 10
	var vp = gameplay.get("viewport", {})
	if typeof(vp) != TYPE_DICTIONARY:
		vp = {}
	var width := float(vp.get("width", LOGICAL_W))
	var height := float(vp.get("height", LOGICAL_H))
	var ui = gameplay.get("ui", {})
	if typeof(ui) != TYPE_DICTIONARY:
		ui = {}
	var rules = gameplay.get("rules", {})
	if typeof(rules) != TYPE_DICTIONARY:
		rules = {}

	_font_size = maxi(22, int(height) * 2 / 100 + 3)
	_font = Tex.load_font("res://assets/fonts/PixelOperator8-Bold.ttf")
	if _font == null:
		_font = Tex.load_font(str(ui.get("font_hud", "")))
	if _font == null:
		_font = ThemeDB.fallback_font
	# The level's legacy text color stays readable in gameplay.json, but HUD
	# text always sits on the dark glass plates with a verified light ink.
	_text_color = HUD_INK

	_snapshot = {
		"score": 0,
		"lives": 0,
		"level": int(defaults.get("level", level.get("number", 1))),
		"coins_collected": 0,
		"coins_total": int(defaults.get("coins_total", 0)),
		"fruits_collected": 0,
		"fruits_total": int(defaults.get("fruits_total", 0)),
		"timer_text": "--:--",
	}
	for key in _snapshot.keys():
		if defaults.has(key):
			_snapshot[key] = defaults[key]

	_panel_opacity = clampf(
		float(defaults.get("panel_opacity", DEFAULT_PANEL_OPACITY)), MIN_PANEL_OPACITY, 1.0
	)

	root = Control.new()
	root.name = "HudRoot"
	root.position = Vector2.ZERO
	root.size = Vector2(width, height)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	# Top strip geometry is explicit (see the TOP_ROW_* / RESOURCE_* constants);
	# lives_right anchors the solo heart row to the right edge.
	var lives_right := width - width / 200.0          # 1433

	_build_top_plates()

	var pickups: Dictionary = level.get("pickups", {}) if typeof(level.get("pickups", {})) == TYPE_DICTIONARY else {}
	var heart_rect_size := HEART_ICON_SIZE

	# --- coin icon + "collected/total" (no caption) ---
	var coin_sprite := _first_sprite(pickups.get("coins", []))
	coin_icon = _make_icon(coin_sprite, "res://assets/tilesets/coins/coin_0.png", [0, 0, 16, 16], COIN_ICON_SIZE)
	coin_icon.name = "CoinIcon"
	root.add_child(coin_icon)

	coins_label = _make_label("0/0", Vector2.ZERO, RESOURCE_LABEL_W, HORIZONTAL_ALIGNMENT_LEFT)
	coins_label.name = "CoinsLabel"
	root.add_child(coins_label)

	# --- score ---
	score_label = _make_label("Score: 0", Vector2.ZERO, 200.0, HORIZONTAL_ALIGNMENT_LEFT)
	score_label.name = "ScoreLabel"
	root.add_child(score_label)

	# --- level (centered) ---
	level_label = _make_label("Lvl: 1", Vector2.ZERO, 200.0, HORIZONTAL_ALIGNMENT_CENTER)
	level_label.name = "LevelLabel"
	root.add_child(level_label)

	# --- timer (centered) ---
	timer_label = _make_label("--:--", Vector2.ZERO, 200.0, HORIZONTAL_ALIGNMENT_CENTER)
	timer_label.name = "TimerLabel"
	root.add_child(timer_label)

	# --- fruit icon + "collected/total" (no caption) ---
	var fruit_sprite := _first_sprite(pickups.get("fruits", []))
	fruit_icon = _make_icon(fruit_sprite, "res://assets/tilesets/fruit.png", [0, 0, 16, 16], FRUIT_ICON_SIZE)
	fruit_icon.name = "FruitIcon"
	root.add_child(fruit_icon)

	fruits_label = _make_label("0/0", Vector2.ZERO, RESOURCE_LABEL_W, HORIZONTAL_ALIGNMENT_LEFT)
	fruits_label.name = "FruitsLabel"
	root.add_child(fruits_label)

	_apply_solo_top_layout()

	# --- lives as red heart icons, right-aligned at x ~ 1433 ---
	var heart_sprite := _first_sprite(pickups.get("hearts", []))
	var heart_spacing := HEART_SPACING
	for i in MAX_HEARTS:
		var icon := _make_icon(heart_sprite, "res://assets/tilesets/heart_16x16.png", [0, 0, 16, 16], heart_rect_size)
		icon.name = "HeartIcon_%d" % i
		icon.position = Vector2(
			lives_right - heart_rect_size - float(i) * heart_spacing,
			TOP_ROW_Y + (TOP_ROW_H - heart_rect_size) * 0.5
		)
		icon.visible = false
		root.add_child(icon)
		heart_icons.append(icon)

	_refresh(true)


func _build_top_plates() -> void:
	# Left: coin + fruit plates. Solo stacks them with a 12 px gap; setup_coop
	# later moves the fruit plate beside the coin plate.
	_coins_plate = _make_plate("CoinsPlate", Rect2(HUD_LEFT, TOP_ROW_Y, RESOURCE_PLATE_W, TOP_ROW_H), HUD_SUN)
	_fruits_plate = _make_plate(
		"FruitsPlate",
		Rect2(HUD_LEFT, TOP_ROW_Y + TOP_ROW_H + RESOURCE_STACK_GAP, RESOURCE_PLATE_W, TOP_ROW_H),
		HUD_MINT
	)
	# Centre: score, level and timer each own a compact plate. 16 px gaps sit
	# between these three plates; the group is centred between resources/hearts.
	_solo_score_plate = _make_plate("ScorePlate", Rect2(SOLO_SCORE_X, TOP_ROW_Y, SOLO_SCORE_W, TOP_ROW_H), HUD_CORAL)
	_level_plate = _make_plate("LevelPlate", Rect2(SOLO_LEVEL_X, TOP_ROW_Y, SOLO_LEVEL_W, TOP_ROW_H), HUD_VIOLET)
	_timer_plate = _make_plate("TimerPlate", Rect2(SOLO_TIMER_X, TOP_ROW_Y, SOLO_TIMER_W, TOP_ROW_H), HUD_MINT)
	_solo_hearts_plate = _make_plate("HeartsPlate", Rect2(HEARTS_X, TOP_ROW_Y, HEARTS_W, TOP_ROW_H), HUD_CORAL)


func _make_plate(plate_name: String, rect: Rect2, accent_color: Color) -> Panel:
	var plate := Panel.new()
	plate.name = plate_name
	plate.position = rect.position
	plate.size = rect.size
	plate.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var style := StyleBoxFlat.new()
	style.bg_color = Color(HUD_PANEL_BG.r, HUD_PANEL_BG.g, HUD_PANEL_BG.b, _panel_opacity)
	style.border_color = HUD_PANEL_BORDER
	style.set_border_width_all(2)
	style.set_corner_radius_all(16)
	style.shadow_color = Color(0.0, 0.035, 0.063, 0.36)
	style.shadow_size = 4
	style.shadow_offset = Vector2(0.0, 3.0)
	plate.add_theme_stylebox_override("panel", style)
	root.add_child(plate)
	var accent := Panel.new()
	accent.name = "Accent"
	accent.position = Vector2(10.0, 12.0)
	accent.size = Vector2(5.0, rect.size.y - 24.0)
	accent.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var accent_style := StyleBoxFlat.new()
	accent_style.bg_color = accent_color
	accent_style.set_border_width_all(0)
	accent_style.set_corner_radius_all(3)
	accent.add_theme_stylebox_override("panel", accent_style)
	plate.add_child(accent)
	return plate


func _first_sprite(entries) -> Dictionary:
	if typeof(entries) == TYPE_ARRAY and entries.size() > 0:
		var entry = entries[0]
		if typeof(entry) == TYPE_DICTIONARY:
			var sprite = entry.get("sprite", null)
			if typeof(sprite) == TYPE_DICTIONARY:
				return sprite
	return {}


func _make_label(text: String, pos: Vector2, width: float, align: int) -> Label:
	var label := Label.new()
	label.text = text
	label.position = pos
	label.size = Vector2(width, float(_font_size) + 8.0)
	label.horizontal_alignment = align
	label.vertical_alignment = VERTICAL_ALIGNMENT_TOP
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
	rect.size = Vector2(icon_size, icon_size)
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return rect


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
		heart_icons[i].visible = (not coop_mode) and i < lives
	_layout_hearts_plate(lives)


func get_snapshot() -> Dictionary:
	return _snapshot.duplicate(true)


func _set_plate_rect(plate: Panel, rect: Rect2) -> void:
	if plate == null:
		return
	plate.position = rect.position
	plate.size = rect.size
	var accent := plate.get_node_or_null("Accent") as Control
	if accent != null:
		accent.size.y = rect.size.y - 24.0


## Width of the solo hearts plate follows the number of visible hearts while
## its right edge stays pinned at HEARTS_PLATE_RIGHT (x=1436). The plate is
## hidden in coop mode (personal hearts live in the team panel) and at zero
## hearts.
func _layout_hearts_plate(lives: int) -> void:
	if _solo_hearts_plate == null:
		return
	var visible_hearts := clampi(lives, 0, MAX_HEARTS)
	if coop_mode or visible_hearts <= 0:
		_solo_hearts_plate.visible = false
		return
	var plate_w := HEARTS_PLATE_ONE_W + float(visible_hearts - 1) * HEART_SPACING
	_solo_hearts_plate.visible = true
	_set_plate_rect(_solo_hearts_plate, Rect2(HEARTS_PLATE_RIGHT - plate_w, TOP_ROW_Y, plate_w, TOP_ROW_H))


## Opacity applies to plate backgrounds only (top counters, team plate and the
## minimap frame). Icons, text, accent bars and menu cards stay opaque.
func set_panel_opacity(value: float) -> void:
	_panel_opacity = clampf(value, MIN_PANEL_OPACITY, 1.0)
	_apply_panel_opacity()


func get_panel_opacity() -> float:
	return _panel_opacity


func _apply_panel_opacity() -> void:
	for plate in [
		_coins_plate, _fruits_plate, _level_plate, _timer_plate,
		_solo_score_plate, _solo_hearts_plate, _coop_plate_bg,
	]:
		_set_plate_alpha(plate)


func _set_plate_alpha(plate: Panel) -> void:
	if plate == null:
		return
	var style := plate.get_theme_stylebox("panel") as StyleBoxFlat
	if style == null:
		return
	var background := style.bg_color
	background.a = _panel_opacity
	style.bg_color = background


func _place_resource_counter(plate: Panel, icon: TextureRect, label: Label, icon_size: float) -> void:
	if plate == null:
		return
	if icon != null:
		icon.size = Vector2(icon_size, icon_size)
		icon.position = Vector2(
			plate.position.x + RESOURCE_ICON_LEFT + (RESOURCE_ICON_BOX_W - icon_size) * 0.5,
			plate.position.y + (plate.size.y - icon_size) * 0.5
		)
	if label != null:
		label.position = Vector2(plate.position.x + RESOURCE_LABEL_LEFT, plate.position.y)
		label.size = Vector2(RESOURCE_LABEL_W, plate.size.y)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
		label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER


func _place_pill_label(label: Label, plate: Panel, horizontal_pad: float, alignment: int) -> void:
	if label == null or plate == null:
		return
	label.position = Vector2(plate.position.x + horizontal_pad, plate.position.y)
	label.size = Vector2(plate.size.x - horizontal_pad * 2.0, plate.size.y)
	label.horizontal_alignment = alignment
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER


## Solo top strip. Resource plates are stacked at the left with a 12 px gap and
## contain only a large icon + count. Score, level and timer are a centred group
## with 16 px gaps; hearts keep their original top-right plate.
func _apply_solo_top_layout() -> void:
	if _coins_plate == null or _fruits_plate == null or _solo_score_plate == null \
			or _level_plate == null or _timer_plate == null or _solo_hearts_plate == null:
		return
	_set_plate_rect(_coins_plate, Rect2(HUD_LEFT, TOP_ROW_Y, RESOURCE_PLATE_W, TOP_ROW_H))
	_set_plate_rect(_fruits_plate, Rect2(
		HUD_LEFT, TOP_ROW_Y + TOP_ROW_H + RESOURCE_STACK_GAP, RESOURCE_PLATE_W, TOP_ROW_H
	))
	_place_resource_counter(_coins_plate, coin_icon, coins_label, COIN_ICON_SIZE)
	_place_resource_counter(_fruits_plate, fruit_icon, fruits_label, FRUIT_ICON_SIZE)
	_set_plate_rect(_solo_score_plate, Rect2(SOLO_SCORE_X, TOP_ROW_Y, SOLO_SCORE_W, TOP_ROW_H))
	_place_pill_label(score_label, _solo_score_plate, SOLO_SCORE_PAD_X, HORIZONTAL_ALIGNMENT_LEFT)
	_set_plate_rect(_level_plate, Rect2(SOLO_LEVEL_X, TOP_ROW_Y, SOLO_LEVEL_W, TOP_ROW_H))
	_place_pill_label(level_label, _level_plate, 0.0, HORIZONTAL_ALIGNMENT_CENTER)
	_set_plate_rect(_timer_plate, Rect2(SOLO_TIMER_X, TOP_ROW_Y, SOLO_TIMER_W, TOP_ROW_H))
	_place_pill_label(timer_label, _timer_plate, 0.0, HORIZONTAL_ALIGNMENT_CENTER)
	_layout_hearts_plate(clampi(int(_snapshot.get("lives", 0)), 0, MAX_HEARTS))


## Cooperative top strip: all four shared counters share one baseline and one
## height. Resource plates use the same icon/count placement as solo; level and
## timer are centred on the canvas, leaving the top-right corner for the minimap.
func _apply_coop_top_layout() -> void:
	if _coins_plate == null or _fruits_plate == null or _level_plate == null or _timer_plate == null:
		return
	var fruits_x := HUD_LEFT + RESOURCE_PLATE_W + RESOURCE_GAP
	_set_plate_rect(_coins_plate, Rect2(HUD_LEFT, TOP_ROW_Y, RESOURCE_PLATE_W, TOP_ROW_H))
	_set_plate_rect(_fruits_plate, Rect2(fruits_x, TOP_ROW_Y, RESOURCE_PLATE_W, TOP_ROW_H))
	_place_resource_counter(_coins_plate, coin_icon, coins_label, COIN_ICON_SIZE)
	_place_resource_counter(_fruits_plate, fruit_icon, fruits_label, FRUIT_ICON_SIZE)
	_set_plate_rect(_level_plate, Rect2(COOP_LEVEL_X, TOP_ROW_Y, COOP_LEVEL_W, TOP_ROW_H))
	_place_pill_label(level_label, _level_plate, 0.0, HORIZONTAL_ALIGNMENT_CENTER)
	_set_plate_rect(_timer_plate, Rect2(COOP_TIMER_X, TOP_ROW_Y, COOP_TIMER_W, TOP_ROW_H))
	_place_pill_label(timer_label, _timer_plate, 0.0, HORIZONTAL_ALIGNMENT_CENTER)


func _layout_coop_panel() -> void:
	if _coop_plate_bg == null or coop_panel == null:
		return
	var column_keys := ["label", "lives", "score", "status"]
	var column_widths := {"label": 0.0, "lives": 0.0, "score": 0.0, "status": 0.0}
	var visible_rows := 0
	for player_id in _coop_rows.keys():
		var entry: Dictionary = _coop_rows[player_id]
		var row = entry.get("row", null)
		if row == null or not is_instance_valid(row) or not (row as Control).visible:
			continue
		visible_rows += 1
		for key in column_keys:
			var cell := entry.get(key, null) as Label
			if cell != null:
				column_widths[key] = maxf(float(column_widths[key]), _coop_text_width(cell))
	# Every row shares the widest measured cell in each column, so columns stay
	# aligned; hidden rows must not inflate the plate.
	for player_id in _coop_rows.keys():
		var entry: Dictionary = _coop_rows[player_id]
		for key in column_keys:
			var cell := entry.get(key, null) as Label
			if cell != null:
				cell.custom_minimum_size.x = float(column_widths[key])
	# Keep a small valid plate before the first view arrives.
	var rows := maxi(1, visible_rows)
	var inner_h := float(rows) * COOP_ROW_H + float(rows - 1) * float(COOP_ROW_GAP)
	var panel_h := COOP_PAD_TOP + inner_h + COOP_PAD_BOTTOM
	var inner_w := COOP_COL_MARKER_W + float(COOP_COL_GAP) + COOP_COL_SWATCH_W
	for key in column_keys:
		inner_w += float(COOP_COL_GAP) + float(column_widths[key])
	var panel_w := COOP_PAD_LEFT + inner_w + COOP_PAD_RIGHT
	_coop_plate_bg.position = Vector2(COOP_PANEL_X, COOP_PANEL_Y)
	_coop_plate_bg.size = Vector2(panel_w, panel_h)
	if _coop_accent != null:
		_coop_accent.position = Vector2(COOP_PANEL_X + 9.0, COOP_PANEL_Y + 14.0)
		_coop_accent.size = Vector2(4.0, panel_h - 28.0)
	coop_panel.position = Vector2(COOP_PANEL_X + COOP_PAD_LEFT, COOP_PANEL_Y + COOP_PAD_TOP)
	coop_panel.size = Vector2(inner_w, inner_h)


func _coop_text_width(cell: Label) -> float:
	if cell == null or cell.text == "":
		return 0.0
	var font: Font = cell.get_theme_font("font")
	if font == null:
		return 0.0
	var font_size: int = cell.get_theme_font_size("font_size")
	return ceilf(font.get_string_size(cell.text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x)


# --- cooperative mode (LAN): shared top row + per-player list ---------------
# Solo setup()/apply_view() keep working unchanged. In LAN mode the single
# score/hearts row is hidden and a compact list under the top row shows each
# player's colour swatch, label, personal lives/score and status. The local
# player's row carries a "▶" marker as well as the palette colour, so rows are
# distinguishable without relying on colour alone.

var coop_mode := false
var coop_panel: Control = null
var _coop_rows: Dictionary = {}            # player_id -> {row, marker, swatch, label, lives, score, status}
var _coop_palette_colors: Dictionary = {}  # palette id -> Color
var _coop_local_id := 0
var _coop_plate_bg: Panel = null
var _coop_accent: ColorRect = null
var _coop_row_font_size := 18

# Shared one-row strip: [coins] [fruits] ... [level] [timer]. Resource plates
# use the common RESOURCE_* geometry (220 px wide, 16 px apart, no captions).
# Level and timer are centred on the 1440 px canvas; the top-right stays free
# for the minimap.
const COOP_LEVEL_X := 552.0
const COOP_LEVEL_W := 150.0
const COOP_TIMER_X := 718.0
const COOP_TIMER_W := 170.0
# Compact team panel under the shared counters. Height is derived from the
# number of visible players; width follows the widest measured cell in each
# column (name, hearts, score, status) plus fixed 20 px edge padding. Short
# names therefore get a narrow plate, while longer rows expand without clipping.
const COOP_PANEL_X := HUD_LEFT
const COOP_PANEL_Y := 102.0
const COOP_PAD_TOP := 12.0
const COOP_PAD_BOTTOM := 12.0
const COOP_PAD_LEFT := 20.0
const COOP_PAD_RIGHT := 20.0
const COOP_ROW_H := 26.0
const COOP_ROW_GAP := 2
const COOP_COL_GAP := 10
const COOP_COL_MARKER_W := 16.0
const COOP_COL_SWATCH_W := 14.0


func setup_coop(gameplay: Dictionary, level: Dictionary, defaults: Dictionary) -> void:
	setup(gameplay, level, defaults)
	coop_mode = true
	_coop_font = Tex.load_font("res://assets/fonts/Roboto/Roboto-SemiBold.ttf")
	if _coop_font == null:
		_coop_font = _font
	_coop_row_font_size = maxi(16, _font_size - 4)
	# The single-player score and heart icons move into the per-player list.
	if score_label != null:
		score_label.visible = false
	if _solo_score_plate != null:
		_solo_score_plate.visible = false
	if _solo_hearts_plate != null:
		_solo_hearts_plate.visible = false
	for icon in heart_icons:
		icon.visible = false
	_apply_coop_top_layout()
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
	# A single rounded dark-glass team plate. The old square CoopBackdrop layer
	# is intentionally gone; the soft, rounded shadow belongs to this plate.
	_coop_plate_bg = Panel.new()
	_coop_plate_bg.name = "CoopPlateBg"
	_coop_plate_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var plate_style := StyleBoxFlat.new()
	plate_style.bg_color = Color(0.047059, 0.152941, 0.211765, _panel_opacity)
	plate_style.border_color = HUD_PANEL_BORDER
	plate_style.set_border_width_all(2)
	plate_style.set_corner_radius_all(16)
	plate_style.shadow_color = Color(0.0, 0.035, 0.063, 0.36)
	plate_style.shadow_size = 4
	plate_style.shadow_offset = Vector2(0.0, 3.0)
	_coop_plate_bg.add_theme_stylebox_override("panel", plate_style)
	root.add_child(_coop_plate_bg)
	_coop_accent = ColorRect.new()
	_coop_accent.name = "CoopAccent"
	_coop_accent.color = HUD_MINT
	_coop_accent.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(_coop_accent)
	coop_panel = VBoxContainer.new()
	coop_panel.name = "CoopPlayers"
	coop_panel.add_theme_constant_override("separation", COOP_ROW_GAP)
	coop_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(coop_panel)
	_layout_coop_panel()


func _make_coop_cell(cell_name: String, width: float, alignment: int = HORIZONTAL_ALIGNMENT_LEFT, expand: bool = false) -> Label:
	var cell := Label.new()
	cell.name = cell_name
	cell.add_theme_font_override("font", _coop_font if _coop_font != null else _font)
	cell.add_theme_font_size_override("font_size", _coop_row_font_size)
	cell.add_theme_color_override("font_color", HUD_INK)
	cell.horizontal_alignment = alignment
	cell.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	cell.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	cell.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cell.clip_text = true
	cell.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	if expand:
		cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	else:
		cell.custom_minimum_size = Vector2(width, 0.0)
		cell.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	return cell


func _coop_row_for(player_id: int) -> Dictionary:
	if _coop_rows.has(player_id):
		return _coop_rows[player_id]
	var row := HBoxContainer.new()
	row.name = "PlayerRow_%d" % player_id
	row.add_theme_constant_override("separation", COOP_COL_GAP)
	row.custom_minimum_size = Vector2(0.0, COOP_ROW_H)
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# The marker occupies its own fixed column, so every name starts at the
	# same x even when the local "▶" marker is present on only one row.
	var marker := _make_coop_cell("LocalMarker", COOP_COL_MARKER_W, HORIZONTAL_ALIGNMENT_CENTER)
	marker.add_theme_color_override("font_color", HUD_SUN)
	var swatch := ColorRect.new()
	swatch.name = "Swatch"
	swatch.custom_minimum_size = Vector2(COOP_COL_SWATCH_W, COOP_COL_SWATCH_W)
	swatch.size = Vector2(COOP_COL_SWATCH_W, COOP_COL_SWATCH_W)
	swatch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	swatch.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var label := _make_coop_cell("Label", 0.0)
	var lives := _make_coop_cell("Lives", 0.0)
	var score := _make_coop_cell("Score", 0.0)
	var status := _make_coop_cell("Status", 0.0, HORIZONTAL_ALIGNMENT_LEFT, true)
	row.add_child(marker)
	row.add_child(swatch)
	row.add_child(label)
	row.add_child(lives)
	row.add_child(score)
	row.add_child(status)
	coop_panel.add_child(row)
	var entry := {
		"row": row, "marker": marker, "swatch": swatch, "label": label,
		"lives": lives, "score": score, "status": status,
	}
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
		var name := str(p.get("label", "Гость %d" % pid))
		if name == "":
			name = "Игрок %d" % pid
		(entry["marker"] as Label).text = "▶" if pid == local_player_id else ""
		label.text = name
		(entry["lives"] as Label).text = "♥ %d/%d" % [int(p.get("lives", 0)), int(p.get("max_lives", 0))]
		(entry["score"] as Label).text = "Очки: %d" % int(p.get("score", 0))
		(entry["status"] as Label).text = _coop_status_text(p)
		(entry["row"] as Control).visible = true
	for pid in _coop_rows.keys():
		if not seen.has(pid):
			(_coop_rows[pid]["row"] as Control).visible = false
	_layout_coop_panel()


const _COOP_FALLBACK_COLOR := Color(0.81, 0.39, 0.11, 1.0)


func get_coop_row(player_id: int) -> Control:
	if not _coop_rows.has(player_id):
		return null
	return _coop_rows[player_id]["row"]


func get_coop_label_text(player_id: int) -> String:
	if not _coop_rows.has(player_id):
		return ""
	var entry: Dictionary = _coop_rows[player_id]
	var marker := (entry["marker"] as Label).text
	var prefix := (marker + " ") if marker != "" else ""
	return "%s%s   %s   %s   %s" % [
		prefix, (entry["label"] as Label).text, (entry["lives"] as Label).text,
		(entry["score"] as Label).text, (entry["status"] as Label).text,
	]


func get_coop_local_id() -> int:
	return _coop_local_id
