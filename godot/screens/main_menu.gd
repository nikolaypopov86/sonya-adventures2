extends Control
## Main menu — Stickerbook cover page.
## Title, hero cat sticker, central menu card, collectible fact stickers and
## a control hint. Button geometry stays 360x64 around the column centre at
## (540, 560), so keyboard/gamepad focus and the original tests stay intact.

const UiKit := preload("res://screens/ui_kit.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const BUTTON_SIZE := Vector2(360, 64)
const BUTTON_SPACING := 20
const TITLE_CENTER_Y := 162.0
const COLUMN_CENTER_Y := 560.0
const CARD_LEFT := 486.0
const CARD_WIDTH := 468.0
const COLUMN_X := 540.0

var app = null

var _buttons: Array = []
var _title_label: Label = null
var _menu_box: VBoxContainer = null
var _menu_card: PanelContainer = null
var _hero_card: PanelContainer = null


func _ready() -> void:
	_build()


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	var gameplay: Dictionary = app.catalog.load_gameplay() if app != null else {}
	theme = UiKit.make_theme(gameplay)
	UiKit.add_background(self, gameplay, "menu")

	# Small album label above the paper-cut title.
	var badge_row := CenterContainer.new()
	badge_row.name = "AlbumBadgeRow"
	badge_row.position = Vector2(0, 24)
	badge_row.size = Vector2(LOGICAL_WIDTH, 42)
	badge_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(badge_row)
	var album_badge := UiKit.make_badge("Стикербук Сони", "sun", "sparkle", 19)
	album_badge.name = "AlbumBadge"
	badge_row.add_child(album_badge)

	_title_label = UiKit.make_label("Приключения\nкошки Сони", 82, UiKit.INK, "display")
	_title_label.name = "Title"
	_title_label.position = Vector2(240, 68)
	_title_label.size = Vector2(960, 196)
	_title_label.add_theme_constant_override("line_spacing", -18)
	UiKit.add_outline(_title_label, 12, UiKit.CARD)
	UiKit.add_shadow(_title_label, Vector2(5, 6))
	add_child(_title_label)

	# Build action list first so the surrounding paper panels can hug it.
	var specs: Array = []
	var paused: bool = app != null and app.has_paused_run()
	if paused:
		specs.append(["Продолжить", func() -> void: app.continue_game(), "primary", "play"])
		specs.append(["Загрузить", func() -> void: app.open_save_select(), "secondary", "folder"])
		specs.append(["Новая игра", func() -> void: app.request_new_solo_game(), "secondary", "paw"])
		specs.append(["Настройки", func() -> void: app.open_preferences(), "secondary", "gear"])
		specs.append(["Выход", func() -> void: app.quit_game(), "quiet", "exit"])
	else:
		specs.append(["Новая игра", func() -> void: app.request_new_solo_game(), "primary", "paw"])
		specs.append(["Загрузить", func() -> void: app.open_save_select(), "secondary", "folder"])
		specs.append(["Настройки", func() -> void: app.open_preferences(), "secondary", "gear"])
		specs.append(["Выход", func() -> void: app.quit_game(), "quiet", "exit"])

	var count := specs.size()
	var total_height := count * int(BUTTON_SIZE.y) + (count - 1) * BUTTON_SPACING
	# Five buttons add 84 px; nudge the column down so the card clears the
	# title while the bottom hint keeps its breathing room.
	var center_y := COLUMN_CENTER_Y if count <= 4 else 582.0
	var column_top := center_y - total_height / 2.0
	var card_top := column_top - 108.0
	var card_height := total_height + 160.0

	_menu_card = UiKit.make_card(32, UiKit.CARD, UiKit.INK, 5, 0.0, 0.0, Vector2(8.0, 8.0))
	_menu_card.name = "MenuCard"
	_menu_card.position = Vector2(CARD_LEFT, card_top)
	_menu_card.size = Vector2(CARD_WIDTH, card_height)
	add_child(_menu_card)

	var card_title := UiKit.make_label("Куда отправимся?", 27, UiKit.INK, "bold")
	card_title.name = "MenuCardTitle"
	card_title.position = Vector2(CARD_LEFT, card_top + 22.0)
	card_title.size = Vector2(CARD_WIDTH, 38.0)
	add_child(card_title)
	var card_subtitle := UiKit.make_label("Выбирай — и вперёд, к приключениям!", 18, UiKit.INK_SOFT, "regular")
	card_subtitle.name = "MenuCardSubtitle"
	card_subtitle.position = Vector2(CARD_LEFT, card_top + 61.0)
	card_subtitle.size = Vector2(CARD_WIDTH, 28.0)
	add_child(card_subtitle)

	# A thin paper divider above the least important action.
	var divider_y := column_top + float(total_height - int(BUTTON_SIZE.y)) - 11.0
	var divider := ColorRect.new()
	divider.name = "MenuDivider"
	divider.color = UiKit.muted(UiKit.INK, 0.16)
	divider.position = Vector2(COLUMN_X + 18.0, divider_y)
	divider.size = Vector2(BUTTON_SIZE.x - 36.0, 2.0)
	divider.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(divider)

	_menu_box = VBoxContainer.new()
	_menu_box.name = "Buttons"
	_menu_box.add_theme_constant_override("separation", BUTTON_SPACING)
	_menu_box.position = Vector2(COLUMN_X, column_top)
	_menu_box.size = Vector2(BUTTON_SIZE.x, total_height)
	add_child(_menu_box)

	for spec in specs:
		var button := UiKit.make_button(
			str(spec[0]), gameplay, BUTTON_SIZE, str(spec[2]), str(spec[3]), 23
		)
		var action: Callable = spec[1]
		button.pressed.connect(action)
		_menu_box.add_child(button)
		_buttons.append(button)

	_build_hero_card(gameplay)
	_build_fact_stickers()

	var hint_row := CenterContainer.new()
	hint_row.name = "HintRow"
	hint_row.position = Vector2(0, 860)
	hint_row.size = Vector2(LOGICAL_WIDTH, 48)
	hint_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(hint_row)
	var hint := UiKit.make_pill(
		"Enter — выбрать   •   мышь и геймпад тоже спешат на помощь",
		"controller", UiKit.CARD, UiKit.INK, 18, 18, 20.0, 8.0, true
	)
	hint.name = "ControlsHint"
	hint_row.add_child(hint)

	if not _buttons.is_empty():
		call_deferred("_safe_grab_focus", _buttons[0])


func _selected_palette() -> String:
	if app != null and app.has_method("palette_id"):
		return str(app.palette_id())
	if app != null and typeof(app.get("preferences")) == TYPE_DICTIONARY:
		return str(app.preferences.get("cat_palette", "orange"))
	return "orange"


func _build_hero_card(gameplay: Dictionary) -> void:
	_hero_card = UiKit.make_card(32, UiKit.CARD, UiKit.INK, 5, 26.0, 22.0, Vector2(8.0, 8.0))
	_hero_card.name = "HeroCard"
	_hero_card.position = Vector2(92, 344)
	_hero_card.size = Vector2(346, 446)
	add_child(_hero_card)

	var column := VBoxContainer.new()
	column.name = "HeroColumn"
	column.add_theme_constant_override("separation", 8)
	column.alignment = BoxContainer.ALIGNMENT_BEGIN
	_hero_card.add_child(column)

	var top_row := HBoxContainer.new()
	top_row.name = "HeroHeader"
	top_row.alignment = BoxContainer.ALIGNMENT_CENTER
	top_row.add_theme_constant_override("separation", 8)
	column.add_child(top_row)
	top_row.add_child(UiKit.make_badge("ЗНАКОМЬТЕСЬ", "mint", "sparkle", 16))
	top_row.add_child(UiKit.make_icon_tile("star", UiKit.SUN, UiKit.INK, 38.0, 12))
	top_row.add_child(UiKit.make_icon_tile("heart", UiKit.CORAL, UiKit.WHITE, 38.0, 12))

	# Cat portrait: bright sun sticker with the real game sprite, nearest-filtered.
	var portrait_holder := CenterContainer.new()
	portrait_holder.name = "PortraitHolder"
	portrait_holder.custom_minimum_size = Vector2(0, 226)
	column.add_child(portrait_holder)
	var portrait := UiKit.make_card(111, UiKit.SUN, UiKit.INK, 4, 14.0, 14.0, Vector2(5.0, 5.0))
	portrait.name = "CatPortrait"
	portrait.custom_minimum_size = Vector2(222, 222)
	portrait_holder.add_child(portrait)
	var cat := TextureRect.new()
	cat.name = "CatSticker"
	cat.texture = UiKit.cat_sticker_texture(gameplay, _selected_palette(), "idle0")
	cat.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	cat.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	cat.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	cat.custom_minimum_size = Vector2(190, 190)
	cat.mouse_filter = Control.MOUSE_FILTER_IGNORE
	portrait.add_child(cat)

	var name_row := HBoxContainer.new()
	name_row.name = "HeroNameRow"
	name_row.alignment = BoxContainer.ALIGNMENT_CENTER
	name_row.add_theme_constant_override("separation", 10)
	column.add_child(name_row)
	name_row.add_child(UiKit.make_badge("Соня", "coral", "paw", 24))
	var lead := UiKit.make_label("идёт вперёд!", 21, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	lead.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	name_row.add_child(lead)

	var caption := UiKit.make_label("Сказка, которую можно пройти вместе", 19, UiKit.INK_SOFT, "regular")
	caption.name = "HeroCaption"
	caption.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	caption.custom_minimum_size = Vector2(0, 52)
	column.add_child(caption)

	# Floating sticker corners make the portrait feel pasted into an album.
	var spark = UiKit.make_icon_tile("sparkle", UiKit.CORAL, UiKit.WHITE, 46.0, 15)
	spark.position = Vector2(62, 358)
	add_child(spark)
	var paw = UiKit.make_icon_tile("paw", UiKit.MINT, UiKit.INK, 46.0, 15)
	paw.position = Vector2(422, 712)
	add_child(paw)


func _build_fact_stickers() -> void:
	var heading := UiKit.make_label("Что ждёт в альбоме", 25, UiKit.INK, "bold")
	heading.name = "FactsTitle"
	heading.position = Vector2(996, 322)
	heading.size = Vector2(378, 38)
	UiKit.add_outline(heading, 5, UiKit.CARD)
	add_child(heading)

	var facts := [
		["23 уровня", "star", "sun", Vector2(1042, 376)],
		["2–4 игрока", "users", "mint", Vector2(1000, 462)],
		["6 цветов Сони", "palette", "violet", Vector2(1040, 548)],
	]
	for fact in facts:
		var pill := UiKit.make_pill(
			str(fact[0]), str(fact[1]), (UiKit.tone_palette(str(fact[2])) as Dictionary)["bg"] as Color,
			(UiKit.tone_palette(str(fact[2])) as Dictionary)["fg"] as Color,
			24, 22, 18.0, 11.0, true
		)
		pill.name = "Fact_%s" % str(fact[1])
		pill.position = fact[3] as Vector2
		add_child(pill)

	var quote := UiKit.make_card(22, UiKit.CARD, UiKit.INK, 4, 20.0, 16.0, Vector2(6.0, 6.0))
	quote.name = "QuoteCard"
	quote.position = Vector2(1002, 650)
	quote.size = Vector2(346, 138)
	add_child(quote)
	var quote_column := VBoxContainer.new()
	quote_column.add_theme_constant_override("separation", 8)
	quote_column.alignment = BoxContainer.ALIGNMENT_CENTER
	quote.add_child(quote_column)
	var quote_icon_row := HBoxContainer.new()
	quote_icon_row.alignment = BoxContainer.ALIGNMENT_CENTER
	quote_icon_row.add_theme_constant_override("separation", 8)
	quote_column.add_child(quote_icon_row)
	quote_icon_row.add_child(UiKit.make_glyph("paw", UiKit.CORAL, 22))
	quote_icon_row.add_child(UiKit.make_glyph("paw", UiKit.SUN, 22))
	quote_icon_row.add_child(UiKit.make_glyph("paw", UiKit.MINT, 22))
	var quote_label := UiKit.make_label(
		"Большое приключение начинается\nс одной маленькой лапки", 20, UiKit.INK, "semi"
	)
	quote_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	quote_column.add_child(quote_label)

	# A sticky-note with the album number, pasted at a slight decorative angle.
	var note := UiKit.make_pill("АЛЬБОМ № 2", "flag", UiKit.SUN_PALE, UiKit.INK, 16, 12, 14.0, 6.0, true)
	note.position = Vector2(1190, 794)
	note.rotation = deg_to_rad(-3.0)
	add_child(note)


func get_buttons() -> Array:
	return _buttons


func get_button_texts() -> Array:
	var texts: Array = []
	for b in _buttons:
		texts.append((b as Button).text)
	return texts


func focus_button(text: String) -> bool:
	for button in _buttons:
		if is_instance_valid(button) and (button as Button).text == text and not (button as Button).disabled:
			call_deferred("_safe_grab_focus", button)
			return true
	return false


func _unhandled_input(event: InputEvent) -> void:
	# Back/escape does nothing on the main menu (matches the Arcade source).
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree():
		control.grab_focus()
