extends Control
## Result screen for game over / victory / LAN finish. Solo shows a gold score
## badge; cooperative play shows a structured table with a highlighted local
## row, "▶" marker and "вы" badge. configure()/configure_coop() remain the API.

const UiKit := preload("res://screens/ui_kit.gd")

const BUTTON_SIZE := Vector2(360, 64)
const SOLO_CARD_WIDTH := 760.0
const COOP_CARD_WIDTH := 1080.0
const BUTTON_COLUMN_WIDTH := 380.0

var app = null
var heading: String = ""
var reason: String = ""
var score: int = 0

var _heading_label: Label = null
var _reason_label: Label = null
var _score_label: Label = null
var _menu_button: Button = null
var _card: PanelContainer = null
var _solo_box: VBoxContainer = null
var _coop_box: VBoxContainer = null

# Cooperative result table (LAN): all players that started the match, sorted
# by score; solo configure() keeps the single "Ваш результат" view unchanged.
var _coop_mode := false
var _coop_players: Array = []
var _coop_local_id := 0
var _coop_rows_box: VBoxContainer = null
var _coop_row_texts: Array = []
var _palette_titles: Dictionary = {}
var _palette_colors: Dictionary = {}


func _ready() -> void:
	_build()


## Public API from the implementation contract. Safe to call before the node
## enters the tree (values are picked up by _ready) or after it is built.
func configure(p_heading: String, p_reason: String, p_score: int) -> void:
	heading = p_heading
	reason = p_reason
	score = p_score
	_coop_mode = false
	_refresh_texts()
	_apply_mode_layout()


## Cooperative result: heading/reason plus a table of all players sorted by
## score. configure() (solo) remains the default and is not affected.
func configure_coop(p_heading: String, p_reason: String, p_players: Array, p_local_player_id: int = 0) -> void:
	_coop_mode = true
	heading = p_heading
	reason = p_reason
	_coop_local_id = p_local_player_id
	_coop_players = []
	for p in p_players:
		if typeof(p) == TYPE_DICTIONARY:
			_coop_players.append(p.duplicate(true))
	_coop_players.sort_custom(func(a, b) -> bool:
		if int(a.get("score", 0)) == int(b.get("score", 0)):
			return int(a.get("player_id", 0)) < int(b.get("player_id", 0))
		return int(a.get("score", 0)) > int(b.get("score", 0)))
	_refresh_texts()
	_apply_mode_layout()
	if _coop_rows_box != null and is_instance_valid(_coop_rows_box):
		_fill_coop_table()


func _refresh_texts() -> void:
	if _heading_label != null and is_instance_valid(_heading_label):
		_heading_label.text = heading
		_style_heading()
	if _reason_label != null and is_instance_valid(_reason_label):
		_reason_label.text = reason
		_reason_label.visible = reason != ""
	if _score_label != null and is_instance_valid(_score_label):
		_score_label.text = "Ваш результат: %d" % score


func _style_heading() -> void:
	if _heading_label == null:
		return
	var short_heading := heading.length() <= 24
	if short_heading:
		_heading_label.add_theme_font_override("font", UiKit._font(UiKit.FONT_DISPLAY))
		_heading_label.add_theme_font_size_override("font_size", 48)
		_heading_label.autowrap_mode = TextServer.AUTOWRAP_OFF
	else:
		_heading_label.add_theme_font_override("font", UiKit._font(UiKit.FONT_BOLD))
		_heading_label.add_theme_font_size_override("font_size", 40)
		_heading_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART


func _apply_mode_layout() -> void:
	if _card == null:
		return
	_card.custom_minimum_size = Vector2(COOP_CARD_WIDTH if _coop_mode else SOLO_CARD_WIDTH, 0.0)
	if _solo_box != null:
		_solo_box.visible = not _coop_mode
	if _coop_box != null:
		_coop_box.visible = _coop_mode


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	var gameplay: Dictionary = app.catalog.load_gameplay() if app != null else {}
	theme = UiKit.make_theme(gameplay)
	UiKit.add_background(self, gameplay)
	_load_palettes(gameplay)

	var center := CenterContainer.new()
	center.name = "Center"
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	_card = UiKit.make_panel(UiKit.card_style(36.0), "ResultCard")
	_card.custom_minimum_size = Vector2(COOP_CARD_WIDTH if _coop_mode else SOLO_CARD_WIDTH, 0.0)
	center.add_child(_card)

	var content := VBoxContainer.new()
	content.name = "Content"
	content.add_theme_constant_override("separation", 0)
	_card.add_child(content)

	var eyebrow := UiKit.make_text("ИТОГИ ПУТЕШЕСТВИЯ", "caption_label", UiKit.SECONDARY,
		HORIZONTAL_ALIGNMENT_CENTER)
	eyebrow.custom_minimum_size = Vector2(0.0, 24.0)
	content.add_child(eyebrow)
	content.add_child(UiKit.make_space(8.0))

	_heading_label = UiKit.make_text(heading, "h1", UiKit.INK, HORIZONTAL_ALIGNMENT_CENTER)
	_heading_label.name = "Heading"
	_heading_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_heading_label.custom_minimum_size = Vector2(0.0, 50.0)
	content.add_child(_heading_label)
	_style_heading()

	_reason_label = UiKit.make_text(reason, "body", UiKit.MUTED, HORIZONTAL_ALIGNMENT_CENTER)
	_reason_label.name = "Reason"
	_reason_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_reason_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_reason_label.visible = reason != ""
	content.add_child(_reason_label)
	content.add_child(UiKit.make_space(22.0))

	_build_solo_box(content)
	_build_coop_box(content)
	content.add_child(UiKit.make_space(24.0))

	var button_holder := HBoxContainer.new()
	button_holder.name = "MenuButtonHolder"
	button_holder.alignment = BoxContainer.ALIGNMENT_CENTER
	_menu_button = UiKit.make_button("В меню", gameplay, BUTTON_SIZE, "primary")
	_menu_button.name = "MenuButton"
	_menu_button.pressed.connect(_on_menu_pressed)
	button_holder.add_child(_menu_button)
	content.add_child(button_holder)

	_apply_mode_layout()
	_refresh_texts()
	if _coop_mode:
		_fill_coop_table()
	call_deferred("_safe_grab_focus", _menu_button)


func _build_solo_box(content: VBoxContainer) -> void:
	_solo_box = VBoxContainer.new()
	_solo_box.name = "SoloResult"
	_solo_box.add_theme_constant_override("separation", 0)
	content.add_child(_solo_box)

	var badge_holder := HBoxContainer.new()
	badge_holder.alignment = BoxContainer.ALIGNMENT_CENTER
	_solo_box.add_child(badge_holder)
	var badge := UiKit.make_panel(UiKit.panel_style(UiKit.GOLD, UiKit.LINE, 2, 12, 0.0),
		"ScoreBadge")
	badge.custom_minimum_size = Vector2(540.0, 92.0)
	var badge_style := UiKit.panel_style(UiKit.GOLD, UiKit.LINE, 2, 12, 0.0)
	badge_style.content_margin_left = 28.0
	badge_style.content_margin_right = 28.0
	badge_style.content_margin_top = 12.0
	badge_style.content_margin_bottom = 12.0
	badge.add_theme_stylebox_override("panel", badge_style)
	badge_holder.add_child(badge)
	_score_label = UiKit.make_text("Ваш результат: %d" % score, "display", UiKit.INK,
		HORIZONTAL_ALIGNMENT_CENTER)
	_score_label.name = "Score"
	_score_label.add_theme_font_size_override("font_size", 42)
	_score_label.custom_minimum_size = Vector2(0.0, 64.0)
	_score_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	badge.add_child(_score_label)


func _build_coop_box(content: VBoxContainer) -> void:
	_coop_box = VBoxContainer.new()
	_coop_box.name = "CoopTable"
	_coop_box.add_theme_constant_override("separation", 0)
	content.add_child(_coop_box)

	var header_margin := MarginContainer.new()
	header_margin.name = "CoopHeader"
	header_margin.add_theme_constant_override("margin_left", 14)
	header_margin.add_theme_constant_override("margin_right", 14)
	header_margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_coop_box.add_child(header_margin)
	var header := HBoxContainer.new()
	header.name = "Row"
	header.add_theme_constant_override("separation", 10)
	header_margin.add_child(header)

	var marker_space := Control.new()
	marker_space.custom_minimum_size = Vector2(22.0, 0.0)
	header.add_child(marker_space)
	var swatch_space := Control.new()
	swatch_space.custom_minimum_size = Vector2(20.0, 0.0)
	header.add_child(swatch_space)
	var player_header := UiKit.make_text("ИГРОК", "caption_label", UiKit.SECONDARY)
	player_header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(player_header)
	var score_header := UiKit.make_text("ОЧКИ", "caption_label", UiKit.SECONDARY,
		HORIZONTAL_ALIGNMENT_RIGHT)
	score_header.custom_minimum_size = Vector2(110.0, 0.0)
	header.add_child(score_header)
	var status_holder := HBoxContainer.new()
	status_holder.custom_minimum_size = Vector2(170.0, 0.0)
	status_holder.alignment = BoxContainer.ALIGNMENT_END
	header.add_child(status_holder)
	var status_header := UiKit.make_text("СТАТУС", "caption_label", UiKit.SECONDARY,
		HORIZONTAL_ALIGNMENT_RIGHT)
	status_holder.add_child(status_header)
	_coop_box.add_child(UiKit.make_space(8.0))

	_coop_rows_box = VBoxContainer.new()
	_coop_rows_box.name = "CoopRows"
	_coop_rows_box.add_theme_constant_override("separation", 8)
	_coop_box.add_child(_coop_rows_box)


func _load_palettes(gameplay: Dictionary) -> void:
	var pl = gameplay.get("player", {})
	if typeof(pl) != TYPE_DICTIONARY:
		return
	var palettes = pl.get("palettes", [])
	if typeof(palettes) != TYPE_ARRAY:
		return
	for entry in palettes:
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var id := str(entry.get("id", ""))
		_palette_titles[id] = str(entry.get("title", id))
		var color := Color(0.81, 0.39, 0.11, 1.0)
		var colors = entry.get("colors", {})
		if typeof(colors) == TYPE_DICTIONARY:
			var rgb = colors.get("main", null)
			if typeof(rgb) == TYPE_ARRAY and rgb.size() >= 3:
				color = Color(float(rgb[0]) / 255.0, float(rgb[1]) / 255.0,
					float(rgb[2]) / 255.0, 1.0)
		_palette_colors[id] = color


func _fill_coop_table() -> void:
	if _coop_rows_box == null or not is_instance_valid(_coop_rows_box):
		return
	for child in _coop_rows_box.get_children():
		_coop_rows_box.remove_child(child)
		child.queue_free()
	_coop_row_texts.clear()
	for p in _coop_players:
		var pid := int(p.get("player_id", p.get("id", 0)))
		var label_text := str(p.get("label", "Игрок %d" % pid))
		var color_id := str(p.get("color", ""))
		var color_title := str(_palette_titles.get(color_id, color_id))
		var color: Color = _palette_colors.get(color_id, Color(0.81, 0.39, 0.11, 1.0))
		var status := str(p.get("status", ""))
		if status == "":
			status = "выбыл" if bool(p.get("eliminated", false)) else "в игре"
		var is_local := pid == _coop_local_id
		var marker := "▶ " if is_local else "  "
		var summary := "%s%s — %s — %d — %s" % [
			marker, label_text, color_title, int(p.get("score", 0)), status,
		]
		_coop_row_texts.append(summary)

		var row := UiKit.make_panel(_coop_row_style(is_local), "CoopRow_%d" % pid)
		row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_coop_rows_box.add_child(row)
		var line := HBoxContainer.new()
		line.name = "Row"
		line.add_theme_constant_override("separation", 10)
		line.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(line)

		var marker_label := UiKit.make_text("▶" if is_local else "", "label", UiKit.SECONDARY,
			HORIZONTAL_ALIGNMENT_CENTER)
		marker_label.name = "LocalMarker"
		marker_label.custom_minimum_size = Vector2(22.0, 0.0)
		line.add_child(marker_label)

		var swatch := UiKit.make_swatch(color, 20)
		line.add_child(swatch)

		var name_column := VBoxContainer.new()
		name_column.name = "PlayerColumn"
		name_column.add_theme_constant_override("separation", 0)
		name_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_column.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		name_column.mouse_filter = Control.MOUSE_FILTER_IGNORE
		line.add_child(name_column)

		var name_row := HBoxContainer.new()
		name_row.name = "NameRow"
		name_row.add_theme_constant_override("separation", 8)
		name_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		name_column.add_child(name_row)
		var name_label := UiKit.make_text(label_text, "label", UiKit.INK)
		name_label.name = "PlayerName"
		name_label.clip_text = true
		name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_label.custom_minimum_size = Vector2(0.0, 28.0)
		name_row.add_child(name_label)
		if is_local:
			var you_badge := UiKit.make_badge("вы", "info")
			you_badge.name = "YouBadge"
			name_row.add_child(you_badge)
		var color_label := UiKit.make_text(color_title, "caption", UiKit.MUTED)
		color_label.name = "ColorLabel"
		color_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		color_label.custom_minimum_size = Vector2(0.0, 20.0)
		name_column.add_child(color_label)

		var score_label := UiKit.make_text(str(int(p.get("score", 0))), "h2", UiKit.INK,
			HORIZONTAL_ALIGNMENT_RIGHT)
		score_label.name = "ScoreValue"
		score_label.custom_minimum_size = Vector2(110.0, 0.0)
		score_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		line.add_child(score_label)

		var status_holder := HBoxContainer.new()
		status_holder.name = "StatusHolder"
		status_holder.custom_minimum_size = Vector2(170.0, 0.0)
		status_holder.alignment = BoxContainer.ALIGNMENT_END
		status_holder.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		line.add_child(status_holder)
		var status_badge := UiKit.make_badge(status, _status_tone(status))
		status_badge.name = "StatusBadge"
		status_holder.add_child(status_badge)


func _coop_row_style(is_local: bool) -> StyleBoxFlat:
	if is_local:
		return UiKit.panel_style(Color("f8e4b5"), UiKit.LINE, 2, 8, 14.0)
	return UiKit.panel_style(UiKit.FIELD, Color(UiKit.LINE, 0.35), 2, 8, 14.0)


func _status_tone(status: String) -> String:
	if status.begins_with("выбыл"):
		return "muted"
	if status.begins_with("отключ"):
		return "danger"
	if status.begins_with("в игре") or status.begins_with("побед") or status.begins_with("финиш"):
		return "success"
	return "gold"


func get_coop_rows() -> Array:
	return _coop_row_texts.duplicate()


func is_coop_mode() -> bool:
	return _coop_mode


func _on_menu_pressed() -> void:
	if app != null:
		app.open_main_menu()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_on_menu_pressed()


func get_heading_text() -> String:
	return heading


func get_reason_text() -> String:
	return reason


func get_score_text() -> String:
	return _score_label.text if _score_label != null else ""


func get_menu_button() -> Button:
	return _menu_button


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree():
		control.grab_focus()
