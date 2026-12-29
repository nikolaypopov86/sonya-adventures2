class_name SaveCard
extends Button
## One save card in the Stickerbook album. The whole card is a focusable button;
## a separate child button deletes the save and never bubbles its click.

signal load_requested(save_id: String)
signal delete_requested(save_id: String)

const UiKit := preload("res://screens/ui_kit.gd")
const SaveTimeScript := preload("res://saves/save_time.gd")

const CARD_MIN_SIZE := Vector2(392, 342)
const THUMB_HEIGHT := 200.0

var save_id := ""
var entry: Dictionary = {}
var record: SaveRecord = null
var loadable := false
var _gameplay: Dictionary = {}
var _delete_button: Button = null
var _name_label: Label = null
var _level_label: Label = null
var _score_label: Label = null
var _lives_label: Label = null
var _heart_glyph: Control = null
var _date_label: Label = null
var _status_badge: PanelContainer = null
var _disabled_pill: PanelContainer = null
var _thumbnail_rect: TextureRect = null
var _image_frame: PanelContainer = null
var _built := false


func configure(p_entry: Dictionary, gameplay: Dictionary) -> void:
	entry = p_entry
	record = entry.get("record", null) as SaveRecord
	loadable = bool(entry.get("loadable", false))
	save_id = record.id if record != null else ""
	_gameplay = gameplay
	name = "SaveCard_%s" % save_id


func _ready() -> void:
	_build()


func _build() -> void:
	if _built or record == null:
		return
	_built = true
	text = ""
	custom_minimum_size = CARD_MIN_SIZE
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	focus_mode = Control.FOCUS_ALL if loadable else Control.FOCUS_NONE
	disabled = not loadable
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if loadable else Control.CURSOR_ARROW
	tooltip_text = ("Загрузить сохранение «%s»" % record.cat_name) if loadable else ""
	UiKit.style_button(self, "secondary", 20)
	UiKit.add_focus_ring(self)
	pressed.connect(_on_pressed)

	var margin := MarginContainer.new()
	margin.name = "CardContent"
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right"]:
		margin.add_theme_constant_override("margin_" + side, 18)
	margin.add_theme_constant_override("margin_top", 10)
	margin.add_theme_constant_override("margin_bottom", 10)
	add_child(margin)

	var column := VBoxContainer.new()
	column.name = "Column"
	column.add_theme_constant_override("separation", 3)
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_child(column)

	_build_image(column)
	_build_name_row(column)
	_build_stats_row(column)

	var date_prefix := "Завершено" if record.is_finished() else "Сохранено"
	_date_label = UiKit.make_label(
		"%s: %s" % [date_prefix, SaveTimeScript.format_local(record.saved_at_ms)],
		16, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT
	)
	_date_label.name = "DateLabel"
	_date_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(_date_label)

	var footer := HBoxContainer.new()
	footer.name = "Footer"
	footer.add_theme_constant_override("separation", 8)
	footer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(footer)
	_build_status_badge(footer)
	var reserve := Control.new()
	reserve.custom_minimum_size = Vector2(46.0, 1.0)
	reserve.mouse_filter = Control.MOUSE_FILTER_IGNORE
	footer.add_child(reserve)

	_build_delete_button()
	_ignore_mouse_tree(margin)
	_ignore_mouse_tree(column)


func _build_image(column: VBoxContainer) -> void:
	_image_frame = UiKit.make_card(16, UiKit.CARD_ALT, UiKit.INK, 3, 0.0, 0.0, Vector2.ZERO)
	_image_frame.name = "ImageFrame"
	_image_frame.custom_minimum_size = Vector2(0.0, THUMB_HEIGHT)
	_image_frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_image_frame.clip_contents = true
	_image_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(_image_frame)

	var gameplay = _gameplay
	var palette_valid := false
	for p in UiKit.palette_entries(gameplay):
		if str(p.get("id", "")) == record.palette_id:
			palette_valid = true
			break
	var thumb_path := str(entry.get("thumbnail_path", ""))
	var texture: Texture2D = null
	if thumb_path != "":
		var image := Image.new()
		if image.load(thumb_path) == OK and not image.is_empty():
			texture = ImageTexture.create_from_image(image)
	if texture != null:
		_thumbnail_rect = TextureRect.new()
		_thumbnail_rect.name = "Thumbnail"
		_thumbnail_rect.texture = texture
		_thumbnail_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_thumbnail_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		_thumbnail_rect.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		_thumbnail_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_image_frame.add_child(_thumbnail_rect)
		_thumbnail_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	else:
		_build_placeholder(palette_valid)

	if not loadable:
		var overlay_text := _overlay_text()
		var dim := ColorRect.new()
		dim.name = "DisabledDim"
		dim.color = Color(UiKit.INK.r, UiKit.INK.g, UiKit.INK.b, 0.58)
		dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_image_frame.add_child(dim)
		dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		var center := CenterContainer.new()
		center.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_image_frame.add_child(center)
		center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		var overlay_glyph := "heart" if record.state == SaveRecord.STATE_DEFEAT else "flag"
		_disabled_pill = UiKit.make_pill(
			overlay_text, overlay_glyph, UiKit.CARD, UiKit.INK, 16, 16, 14.0, 7.0, true
		)
		_disabled_pill.name = "DisabledPill"
		_disabled_pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
		center.add_child(_disabled_pill)


func _build_placeholder(palette_valid: bool) -> void:
	var stack := Control.new()
	stack.name = "PlaceholderStack"
	stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_image_frame.add_child(stack)
	var background := ColorRect.new()
	background.name = "Placeholder"
	background.color = UiKit.palette_color(_gameplay, record.palette_id, "bg") if palette_valid \
		else UiKit.DISABLED_BG
	background.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stack.add_child(background)
	background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	if palette_valid:
		var cat := TextureRect.new()
		cat.name = "PlaceholderCat"
		cat.texture = UiKit.cat_sticker_texture(_gameplay, record.palette_id, "idle0")
		cat.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		cat.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		cat.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		cat.mouse_filter = Control.MOUSE_FILTER_IGNORE
		cat.anchor_left = 0.5
		cat.anchor_top = 0.5
		cat.anchor_right = 0.5
		cat.anchor_bottom = 0.5
		cat.offset_left = -70.0
		cat.offset_top = -78.0
		cat.offset_right = 70.0
		cat.offset_bottom = 44.0
		stack.add_child(cat)
	var caption := UiKit.make_label("Нет обложки", 18, UiKit.CARD if palette_valid else UiKit.INK, "semi")
	caption.name = "PlaceholderCaption"
	caption.mouse_filter = Control.MOUSE_FILTER_IGNORE
	caption.anchor_left = 0.0
	caption.anchor_top = 1.0
	caption.anchor_right = 1.0
	caption.anchor_bottom = 1.0
	caption.offset_top = -46.0
	caption.offset_bottom = -12.0
	stack.add_child(caption)


func _build_name_row(column: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	row.name = "NameRow"
	row.add_theme_constant_override("separation", 8)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(row)
	_name_label = UiKit.make_label(record.cat_name, 25, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	_name_label.name = "CatName"
	_name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_name_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(_name_label)
	for p in UiKit.palette_entries(_gameplay):
		if str(p.get("id", "")) == record.palette_id:
			var swatch := TextureRect.new()
			swatch.name = "PaletteSwatch"
			swatch.texture = UiKit.palette_swatch(_gameplay, record.palette_id, 20)
			swatch.custom_minimum_size = Vector2(20.0, 20.0)
			swatch.mouse_filter = Control.MOUSE_FILTER_IGNORE
			swatch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			row.add_child(swatch)
			break


func _build_stats_row(column: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	row.name = "StatsRow"
	row.add_theme_constant_override("separation", 12)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(row)
	_level_label = UiKit.make_label("Уровень %d" % record.level, 18, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	_level_label.name = "LevelLabel"
	_level_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(_level_label)
	_score_label = UiKit.make_label("Очки: %d" % record.score, 18, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	_score_label.name = "ScoreLabel"
	_score_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(_score_label)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(spacer)
	var lives_group := HBoxContainer.new()
	lives_group.name = "LivesGroup"
	lives_group.add_theme_constant_override("separation", 4)
	lives_group.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(lives_group)
	_heart_glyph = UiKit.make_glyph("heart", UiKit.CORAL, 18.0)
	_heart_glyph.name = "LivesHeart"
	_heart_glyph.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_heart_glyph.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lives_group.add_child(_heart_glyph)
	_lives_label = UiKit.make_label(str(record.lives), 19, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	_lives_label.name = "LivesLabel"
	_lives_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lives_group.add_child(_lives_label)


func _build_status_badge(footer: HBoxContainer) -> void:
	var tone := "mint"
	var glyph := "play"
	var text := "Можно продолжить"
	if record.state == SaveRecord.STATE_VICTORY:
		tone = "sun"
		glyph = "trophy"
		text = "Пройдено"
	elif record.state == SaveRecord.STATE_DEFEAT:
		tone = "coral"
		glyph = "heart"
		text = _defeat_text()
	elif not loadable:
		tone = "coral"
		glyph = "warning"
		text = "Недоступно"
	_status_badge = UiKit.make_badge(text, tone, glyph, 14)
	_status_badge.name = "StatusBadge"
	_status_badge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_status_badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	footer.add_child(_status_badge)


func _overlay_text() -> String:
	if record.state == SaveRecord.STATE_VICTORY:
		return "Пройдено"
	if record.state == SaveRecord.STATE_DEFEAT:
		return _defeat_text()
	return str(entry.get("reason", "Недоступно"))


func _defeat_text() -> String:
	return "%s устала" % record.cat_name


func _build_delete_button() -> void:
	_delete_button = UiKit.make_button("", _gameplay, Vector2(44, 44), "secondary", "", 18)
	_delete_button.name = "DeleteButton"
	_delete_button.tooltip_text = "Удалить сохранение"
	_delete_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_delete_button.focus_mode = Control.FOCUS_ALL
	_delete_button.anchor_left = 1.0
	_delete_button.anchor_top = 1.0
	_delete_button.anchor_right = 1.0
	_delete_button.anchor_bottom = 1.0
	_delete_button.offset_left = -60.0
	_delete_button.offset_top = -54.0
	_delete_button.offset_right = -16.0
	_delete_button.offset_bottom = -10.0
	UiKit.add_focus_ring(_delete_button)
	add_child(_delete_button)
	_delete_button.pressed.connect(func() -> void: delete_requested.emit(save_id))
	var center := CenterContainer.new()
	center.name = "TrashIcon"
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_delete_button.add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var glyph := UiKit.make_glyph("trash", UiKit.INK, 21.0)
	glyph.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center.add_child(glyph)


func _ignore_mouse_tree(node: Node) -> void:
	if node is Control:
		(node as Control).mouse_filter = Control.MOUSE_FILTER_IGNORE
	for child in node.get_children():
		_ignore_mouse_tree(child)


func _on_pressed() -> void:
	if loadable:
		load_requested.emit(save_id)


func get_delete_button() -> Button:
	return _delete_button


func get_name_label() -> Label:
	return _name_label


func get_level_label() -> Label:
	return _level_label


func get_score_label() -> Label:
	return _score_label


func get_lives_label() -> Label:
	return _lives_label


func get_heart_glyph() -> Control:
	return _heart_glyph


func get_status_text() -> String:
	if _status_badge == null:
		return ""
	var label := _status_badge.find_child("BadgeLabel", true, false) as Label
	return label.text if label != null else ""


func get_disabled_pill_text() -> String:
	if _disabled_pill == null:
		return ""
	var label := _disabled_pill.find_child("BadgeLabel", true, false) as Label
	return label.text if label != null else ""


func get_date_label() -> Label:
	return _date_label


func get_thumbnail_rect() -> TextureRect:
	return _thumbnail_rect


func get_image_frame() -> PanelContainer:
	return _image_frame
