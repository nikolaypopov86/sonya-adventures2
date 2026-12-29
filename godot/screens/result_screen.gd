extends Control
## Result screen for game over, victory and cancelled LAN matches — a bright
## result page in the Stickerbook. Solo keeps "Ваш результат: N"; co-op shows
## a scan-friendly sticker table sorted by score.

const UiKit := preload("res://screens/ui_kit.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const CARD_X := 172.0
const CARD_WIDTH := 1096.0
const MENU_BUTTON_SIZE := Vector2(330, 64)

var app = null
var heading: String = ""
var reason: String = ""
var score: int = 0
var save_warning: String = ""
var palette_override: String = ""
var cat_name: String = ""

var _gameplay: Dictionary = {}
var _heading_label: Label = null
var _reason_label: Label = null
var _score_label: Label = null
var _score_caption: Label = null
var _save_warning_label: Label = null
var _menu_button: Button = null
var _card: PanelContainer = null

# Cooperative result table (LAN): all players that started the match, sorted
# by score. Solo configure() keeps the single "Ваш результат" view.
var _coop_mode := false
var _coop_players: Array = []
var _coop_local_id := 0
var _coop_box: VBoxContainer = null
var _coop_rows: Array = []
var _palette_titles: Dictionary = {}


func _ready() -> void:
	_build()


## Public API from the implementation contract. Safe to call before the node
## enters the tree (values are picked up by _ready) or after it is built.
func configure(p_heading: String, p_reason: String, p_score: int) -> void:
	heading = p_heading
	reason = p_reason
	score = p_score
	if _heading_label != null and is_instance_valid(_heading_label):
		_heading_label.text = heading
	if _reason_label != null and is_instance_valid(_reason_label):
		_reason_label.text = reason
		_reason_label.visible = reason != ""
	if _score_label != null and is_instance_valid(_score_label):
		_score_label.text = "Ваш результат: %d" % score
	if _score_caption != null and is_instance_valid(_score_caption):
		_score_caption.text = _caption_for_kind(_visual_kind())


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
	if _heading_label != null and is_instance_valid(_heading_label):
		_heading_label.text = heading
	if _reason_label != null and is_instance_valid(_reason_label):
		_reason_label.text = reason
		_reason_label.visible = reason != ""
	if _coop_box != null and is_instance_valid(_coop_box):
		_fill_coop_table()


func configure_save_warning(text: String) -> void:
	save_warning = text
	if _save_warning_label != null and is_instance_valid(_save_warning_label):
		_save_warning_label.text = save_warning
		_save_warning_label.visible = save_warning != ""


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	_gameplay = app.catalog.load_gameplay() if app != null else {}
	theme = UiKit.make_theme(_gameplay)
	UiKit.add_background(self, _gameplay, "cards")
	_load_palette_titles(_gameplay)

	_card = UiKit.make_card(36, UiKit.CARD, UiKit.INK, 5, 40.0, 26.0, Vector2(9.0, 9.0))
	_card.name = "ResultCard"
	var card_height := 700.0
	if _coop_mode:
		var row_count := clampi(_coop_players.size(), 2, 4)
		card_height = 616.0 + float(row_count - 2) * 58.0
	_card.position = Vector2(CARD_X, (LOGICAL_HEIGHT - card_height) * 0.5)
	_card.size = Vector2(CARD_WIDTH, card_height)
	add_child(_card)

	var column := VBoxContainer.new()
	column.name = "ResultColumn"
	column.add_theme_constant_override("separation", 10)
	_card.add_child(column)

	# Header: result icon, decorative stickers and a text label for the state.
	var header := HBoxContainer.new()
	header.name = "ResultHeader"
	header.add_theme_constant_override("separation", 12)
	header.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(header)
	header.add_child(_make_header_icon())
	var header_spacer := Control.new()
	header_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	header.add_child(header_spacer)
	header.add_child(UiKit.make_badge(
		_badge_text(_visual_kind()), _badge_tone(_visual_kind()), _badge_glyph(_visual_kind()), 18
	))
	header.add_child(UiKit.make_icon_tile("sparkle", UiKit.SUN, UiKit.INK, 42.0, 13))
	header.add_child(UiKit.make_icon_tile("star", UiKit.VIOLET_LIGHT, UiKit.INK, 42.0, 13))

	_heading_label = UiKit.make_label(heading, 46, UiKit.INK, "display")
	_heading_label.name = "Heading"
	_heading_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_heading_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_heading_label.custom_minimum_size = Vector2(0.0, 56.0)
	_heading_label.add_theme_constant_override("line_spacing", -8)
	column.add_child(_heading_label)

	_reason_label = UiKit.make_label(reason, 23, UiKit.INK_SOFT, "regular")
	_reason_label.name = "Reason"
	_reason_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_reason_label.visible = reason != ""
	column.add_child(_reason_label)
	column.add_child(UiKit.make_divider(2.0, UiKit.muted(UiKit.INK, 0.12)))

	if _coop_mode:
		_build_coop_table(column)
		_build_coop_decor(column)
	else:
		_build_solo_body(column)

	_save_warning_label = UiKit.make_label(save_warning, 19, UiKit.DANGER, "semi")
	_save_warning_label.name = "SaveWarning"
	_save_warning_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_save_warning_label.visible = save_warning != ""
	column.add_child(_save_warning_label)

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(spacer)

	_menu_button = UiKit.make_button("В меню", _gameplay, MENU_BUTTON_SIZE, "primary", "back", 23)
	_menu_button.name = "MenuButton"
	_menu_button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_menu_button.pressed.connect(_on_menu_pressed)
	column.add_child(_menu_button)
	call_deferred("_safe_grab_focus", _menu_button)


func _make_header_icon() -> PanelContainer:
	var kind := _visual_kind()
	var icon_kind := "paw"
	var icon_fill := UiKit.MINT
	match kind:
		"victory":
			icon_kind = "trophy"
			icon_fill = UiKit.SUN
		"cancelled":
			icon_kind = "flag"
			icon_fill = UiKit.VIOLET_LIGHT
	return UiKit.make_icon_tile(icon_kind, icon_fill, UiKit.INK, 62.0, 20)


func _visual_kind() -> String:
	var lower := heading.to_lower()
	if lower.find("ура") >= 0 or lower.find("пройден") >= 0 or lower.find("прошла") >= 0:
		return "victory"
	if lower.find("прерван") >= 0 or lower.find("завершён") >= 0:
		return "cancelled"
	return "defeat"


func _badge_text(kind: String) -> String:
	match kind:
		"victory": return "ПОБЕДА"
		"cancelled": return "МАТЧ ЗАВЕРШЁН"
		_: return "РЕЗУЛЬТАТ"


func _badge_tone(kind: String) -> String:
	match kind:
		"victory": return "sun"
		"cancelled": return "violet_light"
		_: return "mint"


func _badge_glyph(kind: String) -> String:
	match kind:
		"victory": return "trophy"
		"cancelled": return "flag"
		_: return "heart"


func _caption_for_kind(kind: String) -> String:
	match kind:
		"victory":
			return "Все 23 уровня позади. Какое приключение!"
		"cancelled":
			return "Возвращайся, когда все снова будут готовы."
		_:
			var subject := cat_name if cat_name != "" else "Соня"
			return "%s немного устала, но готова попробовать снова." % subject


func _selected_palette() -> String:
	if palette_override != "":
		return palette_override
	if app != null and app.has_method("palette_id"):
		return str(app.palette_id())
	if app != null and typeof(app.get("preferences")) == TYPE_DICTIONARY:
		return str(app.preferences.get("cat_palette", "orange"))
	return "orange"


func _build_solo_body(parent: VBoxContainer) -> void:
	_score_label = UiKit.make_label("Ваш результат: %d" % score, 37, UiKit.INK, "bold")
	_score_label.name = "Score"
	_score_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART

	var center := CenterContainer.new()
	center.name = "SoloBody"
	center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center.custom_minimum_size = Vector2(0.0, 280.0)
	parent.add_child(center)

	var row := HBoxContainer.new()
	row.name = "SoloRow"
	row.add_theme_constant_override("separation", 32)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	center.add_child(row)

	# The player's cat in a celebratory sun sticker.
	var cat_card := UiKit.make_card(30, UiKit.SUN, UiKit.INK, 4, 12.0, 12.0, Vector2(6.0, 6.0))
	cat_card.name = "ResultCat"
	cat_card.custom_minimum_size = Vector2(244.0, 244.0)
	cat_card.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(cat_card)
	var cat := TextureRect.new()
	cat.name = "CatSticker"
	cat.texture = UiKit.cat_sticker_texture(_gameplay, _selected_palette(), "idle0")
	cat.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	cat.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	cat.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	cat.custom_minimum_size = Vector2(212.0, 212.0)
	cat.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cat_card.add_child(cat)

	var right := VBoxContainer.new()
	right.name = "SoloScoreColumn"
	right.add_theme_constant_override("separation", 10)
	right.custom_minimum_size = Vector2(540.0, 0.0)
	right.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(right)

	var stars := HBoxContainer.new()
	stars.name = "SoloStars"
	stars.alignment = BoxContainer.ALIGNMENT_CENTER
	stars.add_theme_constant_override("separation", 10)
	right.add_child(stars)
	stars.add_child(UiKit.make_icon_tile("star", UiKit.SUN, UiKit.INK, 46.0, 14))
	stars.add_child(UiKit.make_icon_tile("heart", UiKit.CORAL, UiKit.WHITE, 46.0, 14))
	stars.add_child(UiKit.make_icon_tile("paw", UiKit.MINT, UiKit.INK, 46.0, 14))
	stars.add_child(UiKit.make_icon_tile("sparkle", UiKit.VIOLET_LIGHT, UiKit.INK, 46.0, 14))

	var score_panel := UiKit.make_card(28, UiKit.SUN, UiKit.INK, 4, 28.0, 22.0, Vector2(6.0, 6.0))
	score_panel.name = "ScoreSticker"
	score_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.add_child(score_panel)
	score_panel.add_child(_score_label)

	_score_caption = UiKit.make_label(_caption_for_kind(_visual_kind()), 21, UiKit.INK_SOFT, "semi")
	_score_caption.name = "ScoreCaption"
	_score_caption.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_score_caption.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.add_child(_score_caption)


func _load_palette_titles(gameplay: Dictionary) -> void:
	_palette_titles.clear()
	for entry in UiKit.palette_entries(gameplay):
		_palette_titles[str(entry.get("id", ""))] = str(entry.get("title", entry.get("id", "")))


func _build_coop_table(parent: VBoxContainer) -> void:
	_coop_box = VBoxContainer.new()
	_coop_box.name = "CoopTable"
	_coop_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_coop_box.add_theme_constant_override("separation", 7)
	parent.add_child(_coop_box)

	var header_panel := UiKit.make_card(14, UiKit.CARD_ALT, UiKit.INK, 3, 14.0, 9.0, Vector2.ZERO)
	header_panel.name = "CoopHeaderPanel"
	var header := HBoxContainer.new()
	header.name = "CoopHeader"
	header.add_theme_constant_override("separation", 12)
	header_panel.add_child(header)
	header.add_child(_column_spacer(28.0))
	header.add_child(_column_spacer(32.0))
	var name_header := UiKit.make_label("ИГРОК", 16, UiKit.INK_SOFT, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	name_header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(name_header)
	var score_header := UiKit.make_label("ОЧКИ", 16, UiKit.INK_SOFT, "bold", HORIZONTAL_ALIGNMENT_RIGHT)
	score_header.custom_minimum_size = Vector2(120.0, 0.0)
	header.add_child(score_header)
	var status_header := UiKit.make_label("СТАТУС", 16, UiKit.INK_SOFT, "bold", HORIZONTAL_ALIGNMENT_CENTER)
	status_header.custom_minimum_size = Vector2(154.0, 0.0)
	header.add_child(status_header)
	_coop_box.add_child(header_panel)
	_fill_coop_table()


func _build_coop_decor(parent: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	row.name = "CoopStickerRow"
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 10)
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(row)
	row.add_child(UiKit.make_icon_tile("trophy", UiKit.SUN, UiKit.INK, 42.0, 13))
	row.add_child(UiKit.make_icon_tile("star", UiKit.VIOLET_LIGHT, UiKit.INK, 42.0, 13))
	row.add_child(UiKit.make_icon_tile("heart", UiKit.CORAL, UiKit.WHITE, 42.0, 13))
	row.add_child(UiKit.make_icon_tile("paw", UiKit.MINT, UiKit.INK, 42.0, 13))


func _column_spacer(width: float) -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(width, 0.0)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return c


func _fill_coop_table() -> void:
	if _coop_box == null or not is_instance_valid(_coop_box):
		return
	for row in _coop_rows:
		if is_instance_valid(row):
			if row.get_parent() == _coop_box:
				_coop_box.remove_child(row)
			row.queue_free()
	_coop_rows.clear()
	for p in _coop_players:
		var row := _build_coop_row(p)
		_coop_box.add_child(row)
		_coop_rows.append(row)


func _build_coop_row(p: Dictionary) -> PanelContainer:
	var pid := int(p.get("player_id", p.get("id", 0)))
	var color_id := str(p.get("color", ""))
	var color_title := str(_palette_titles.get(color_id, color_id))
	var label_text := str(p.get("label", "Игрок %d" % pid))
	var status := str(p.get("status", ""))
	if status == "":
		status = "выбыл" if bool(p.get("eliminated", false)) else "в игре"
	var local := pid == _coop_local_id
	var fill := UiKit.SUN_PALE if local else UiKit.FIELD
	var row := UiKit.make_card(16, fill, UiKit.INK, 4 if local else 3, 14.0, 9.0, Vector2(3.0, 3.0))
	row.name = "CoopRow_%d" % pid
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var line := HBoxContainer.new()
	line.name = "CoopRowLine"
	line.add_theme_constant_override("separation", 12)
	line.alignment = BoxContainer.ALIGNMENT_BEGIN
	row.add_child(line)
	var marker := UiKit.make_label("▶" if local else "", 20, UiKit.CORAL, "bold")
	marker.custom_minimum_size = Vector2(28.0, 0.0)
	marker.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.add_child(marker)
	var swatch := TextureRect.new()
	swatch.name = "Swatch"
	swatch.texture = UiKit.make_swatch_texture(UiKit.palette_color(_gameplay, color_id, "main"), 30, UiKit.INK)
	swatch.custom_minimum_size = Vector2(32.0, 32.0)
	swatch.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	swatch.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	swatch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	swatch.mouse_filter = Control.MOUSE_FILTER_IGNORE
	line.add_child(swatch)
	var name_column := VBoxContainer.new()
	name_column.add_theme_constant_override("separation", 0)
	name_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_column.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.add_child(name_column)
	var name_row := HBoxContainer.new()
	name_row.add_theme_constant_override("separation", 8)
	name_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	name_column.add_child(name_row)
	var name_label := UiKit.make_label(label_text, 22, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	name_label.name = "NameLabel"
	name_label.clip_text = true
	name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_label.tooltip_text = label_text
	name_label.mouse_filter = Control.MOUSE_FILTER_STOP
	name_row.add_child(name_label)
	if local:
		var me_badge := UiKit.make_badge("ВЫ", "coral", "", 13)
		me_badge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		name_row.add_child(me_badge)
	var color_line := UiKit.make_label(color_title, 15, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT)
	color_line.name = "ColorLabel"
	name_column.add_child(color_line)
	var score_label := UiKit.make_label(str(int(p.get("score", 0))), 28, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_RIGHT)
	score_label.name = "ScoreLabel"
	score_label.custom_minimum_size = Vector2(120.0, 0.0)
	score_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.add_child(score_label)
	var status_cell := CenterContainer.new()
	status_cell.custom_minimum_size = Vector2(154.0, 0.0)
	status_cell.mouse_filter = Control.MOUSE_FILTER_IGNORE
	line.add_child(status_cell)
	status_cell.add_child(UiKit.make_badge(status, _status_tone(status), _status_glyph(status), 15))
	return row


func _status_tone(status: String) -> String:
	var lower := status.to_lower()
	if lower.find("отключ") >= 0 or lower.find("выб") >= 0:
		return "violet_light"
	if lower.find("выход") >= 0:
		return "sun"
	if lower.find("игр") >= 0:
		return "mint"
	return "light"


func _status_glyph(status: String) -> String:
	var tone := _status_tone(status)
	if tone == "mint":
		return "check"
	if tone == "violet_light":
		return "heart"
	return "flag"


func get_coop_rows() -> Array:
	## Text view of the table used by existing tests. The on-screen rows keep
	## separate cells; this accessor preserves the original readable summary.
	var out: Array = []
	for p in _coop_players:
		var pid := int(p.get("player_id", p.get("id", 0)))
		var color_id := str(p.get("color", ""))
		var color_title := str(_palette_titles.get(color_id, color_id))
		var label_text := str(p.get("label", "Игрок %d" % pid))
		var status := str(p.get("status", ""))
		if status == "":
			status = "выбыл" if bool(p.get("eliminated", false)) else "в игре"
		var prefix := "▶ " if pid == _coop_local_id else ""
		out.append("%s%s — %s — %d — %s" % [
			prefix, color_title, label_text, int(p.get("score", 0)), status,
		])
	return out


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
