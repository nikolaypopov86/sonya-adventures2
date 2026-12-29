# HUD: CanvasLayer with a 1440x960 logical Control tree.
# Layout follows ui/hud.py formulas. Emoji glyphs are replaced by texture icons
# (coin_0, fruit atlas region, heart atlas region) — documented deviation.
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
var _font_size := 19
var _text_color := Color.BLACK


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

	_font_size = maxi(1, int(height) * 2 / 100)
	_font = Tex.load_font(str(ui.get("font_hud", "")))
	if _font == null:
		_font = ThemeDB.fallback_font
	_text_color = Tex.color_from_rgba(level.get("text_color", ui.get("default_text_color", [0, 0, 0, 255])), Color.BLACK)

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

	root = Control.new()
	root.name = "HudRoot"
	root.position = Vector2.ZERO
	root.size = Vector2(width, height)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	# Source ui/hud.py uses Arcade's Y-up screen coordinates (baselines measured
	# from the bottom). Godot is Y-down, so convert every baseline:
	#   godot_baseline = height - source_y
	# top_y=892 -> 68, fruit symbol 816 -> 144, fruit text 825 -> 135.
	var top_y := height - float(int(height) * 93 / 100)
	var fruit_symbol_y := height - float(int(height) * 85 / 100)
	var fruit_text_y := height - float(int(height) * 86 / 100)
	var score_x := width * 10.0 / 40.0                # 360
	var coins_x := width * 4.0 / 42.0                 # 137
	var level_x := width * 19.0 / 40.0                # 684
	var timer_x := width * 24.0 / 40.0                # 864
	var lives_right := width - width / 200.0          # 1433
	var coin_symbol_x := width / 48.0                 # 30
	var fruit_symbol_x := width / 66.0                # 21.8
	var ascent := 15.0
	if _font != null:
		ascent = _font.get_ascent(_font_size)

	var pickups: Dictionary = level.get("pickups", {}) if typeof(level.get("pickups", {})) == TYPE_DICTIONARY else {}
	var coin_rect_size := 26.0
	var fruit_rect_size := 32.0
	var heart_rect_size := 28.0

	# --- coin icon + "collected/total" ---
	var coin_sprite := _first_sprite(pickups.get("coins", []))
	coin_icon = _make_icon(coin_sprite, "res://assets/tilesets/coins/coin_0.png", [0, 0, 16, 16], coin_rect_size)
	coin_icon.name = "CoinIcon"
	coin_icon.position = Vector2(coin_symbol_x, top_y - coin_rect_size)
	root.add_child(coin_icon)

	coins_label = _make_label("0/0", Vector2(coins_x, top_y - ascent), 220.0, HORIZONTAL_ALIGNMENT_LEFT)
	coins_label.name = "CoinsLabel"
	root.add_child(coins_label)

	# --- score ---
	score_label = _make_label("Score: 0", Vector2(score_x, top_y - ascent), 300.0, HORIZONTAL_ALIGNMENT_LEFT)
	score_label.name = "ScoreLabel"
	root.add_child(score_label)

	# --- level (centered) ---
	level_label = _make_label("Lvl: 1", Vector2(level_x - 100.0, top_y - ascent), 200.0, HORIZONTAL_ALIGNMENT_CENTER)
	level_label.name = "LevelLabel"
	root.add_child(level_label)

	# --- timer (centered) ---
	timer_label = _make_label("--:--", Vector2(timer_x - 100.0, top_y - ascent), 200.0, HORIZONTAL_ALIGNMENT_CENTER)
	timer_label.name = "TimerLabel"
	root.add_child(timer_label)

	# --- fruit icon + "collected/total" ---
	var fruit_sprite := _first_sprite(pickups.get("fruits", []))
	fruit_icon = _make_icon(fruit_sprite, "res://assets/tilesets/fruit.png", [0, 0, 16, 16], fruit_rect_size)
	fruit_icon.name = "FruitIcon"
	fruit_icon.position = Vector2(fruit_symbol_x, fruit_symbol_y - fruit_rect_size)
	root.add_child(fruit_icon)

	fruits_label = _make_label("0/0", Vector2(coins_x, fruit_text_y - ascent), 220.0, HORIZONTAL_ALIGNMENT_LEFT)
	fruits_label.name = "FruitsLabel"
	root.add_child(fruits_label)

	# --- lives as red heart icons, right-aligned at x ~ 1433 ---
	var heart_sprite := _first_sprite(pickups.get("hearts", []))
	var heart_spacing := heart_rect_size + 2.0
	for i in MAX_HEARTS:
		var icon := _make_icon(heart_sprite, "res://assets/tilesets/heart_16x16.png", [0, 0, 16, 16], heart_rect_size)
		icon.name = "HeartIcon_%d" % i
		icon.position = Vector2(lives_right - heart_rect_size - float(i) * heart_spacing, top_y - heart_rect_size)
		icon.visible = false
		root.add_child(icon)
		heart_icons.append(icon)

	_refresh(true)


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
		heart_icons[i].visible = i < lives


func get_snapshot() -> Dictionary:
	return _snapshot.duplicate(true)


# --- cooperative mode (LAN): shared top row + per-player list ---------------
# Solo setup()/apply_view() keep working unchanged. In LAN mode the single
# score/hearts row is hidden and a compact list under the top row shows each
# player's colour swatch, label, personal lives/score and status. The local
# player's row carries a "▶" marker as well as the palette colour, so rows are
# distinguishable without relying on colour alone.

var coop_mode := false
var coop_panel: Control = null
var _coop_rows: Dictionary = {}            # player_id -> {row, label, swatch}
var _coop_palette_colors: Dictionary = {}  # palette id -> Color
var _coop_local_id := 0


func setup_coop(gameplay: Dictionary, level: Dictionary, defaults: Dictionary) -> void:
	setup(gameplay, level, defaults)
	coop_mode = true
	# The single-player score and heart icons move into the per-player list.
	if score_label != null:
		score_label.visible = false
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
	# Keep names and personal stats readable over bright world tiles and moving
	# pickups; the rest of the HUD stays transparent.
	var coop_backdrop := ColorRect.new()
	coop_backdrop.name = "CoopBackdrop"
	coop_backdrop.position = Vector2(20.0, 82.0)
	coop_backdrop.size = Vector2(640.0, 172.0)
	coop_backdrop.color = Color(0.04, 0.10, 0.11, 0.86)
	coop_backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(coop_backdrop)
	coop_panel = VBoxContainer.new()
	coop_panel.name = "CoopPlayers"
	coop_panel.position = Vector2(30.0, 92.0)
	coop_panel.size = Vector2(620.0, 160.0)
	coop_panel.add_theme_constant_override("separation", 4)
	coop_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(coop_panel)


func _coop_row_for(player_id: int) -> Dictionary:
	if _coop_rows.has(player_id):
		return _coop_rows[player_id]
	var row := HBoxContainer.new()
	row.name = "PlayerRow_%d" % player_id
	row.add_theme_constant_override("separation", 8)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var swatch := ColorRect.new()
	swatch.name = "Swatch"
	swatch.custom_minimum_size = Vector2(16, 16)
	swatch.size = Vector2(16, 16)
	swatch.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var label := Label.new()
	label.name = "Label"
	label.add_theme_font_override("font", _font)
	label.add_theme_font_size_override("font_size", _font_size)
	# The cooperative rows sit on the dark CoopBackdrop, so use light ink
	# instead of the solo HUD's level-dependent (usually black) text colour.
	label.add_theme_color_override("font_color", Color(0.96, 0.98, 0.98, 1.0))
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(swatch)
	row.add_child(label)
	coop_panel.add_child(row)
	var entry := {"row": row, "label": label, "swatch": swatch}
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
