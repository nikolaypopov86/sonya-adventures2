extends Control
## Main menu as a Travel Diary spread: title and Sonya's polaroid on the left,
## a paper action card on the right. Public getters stay stable.

const UiKit := preload("res://screens/ui_kit.gd")
const Tex = preload("res://world/texture_util.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const BUTTON_SIZE := Vector2(360, 64)
const BUTTON_SPACING := 12
const CARD_WIDTH := 424.0
const CARD_X := 920.0
const CARD_MARGIN := 32.0
const DIVIDER_HEIGHT := 18.0
const POLAROID_POS := Vector2(150.0, 386.0)
const POLAROID_SIZE := Vector2(284.0, 356.0)

var app = null

var _buttons: Array = []
var _title_label: Label = null
var _menu_box: VBoxContainer = null
var _menu_card: PanelContainer = null


func _ready() -> void:
	_build()


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	var gameplay: Dictionary = app.catalog.load_gameplay() if app != null else {}
	theme = UiKit.make_theme(gameplay)
	UiKit.add_background(self, gameplay)
	_build_hero(gameplay)
	_build_menu(gameplay)


func _build_hero(gameplay: Dictionary) -> void:
	var eyebrow := HBoxContainer.new()
	eyebrow.name = "Eyebrow"
	eyebrow.position = Vector2(100.0, 86.0)
	eyebrow.size = Vector2(700.0, 28.0)
	eyebrow.add_theme_constant_override("separation", 10)
	eyebrow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(eyebrow)
	var paw := UiKit.make_paw(22)
	paw.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	eyebrow.add_child(paw)
	var eyebrow_text := UiKit.make_text("ДНЕВНИК ПУТЕШЕСТВЕННИЦЫ", "caption_label", UiKit.SECONDARY)
	eyebrow_text.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	eyebrow.add_child(eyebrow_text)

	_title_label = UiKit.make_text("Приключения\nкошки Сони", "display", UiKit.INK,
		HORIZONTAL_ALIGNMENT_LEFT)
	_title_label.name = "Title"
	_title_label.add_theme_font_size_override("font_size", 76)
	_title_label.add_theme_constant_override("line_spacing", -4)
	_title_label.position = Vector2(92.0, 120.0)
	_title_label.size = Vector2(760.0, 190.0)
	add_child(_title_label)

	var subtitle := UiKit.make_text("Сказка, которую можно пройти вместе", "label",
		UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT)
	subtitle.name = "Subtitle"
	subtitle.position = Vector2(100.0, 318.0)
	subtitle.size = Vector2(720.0, 36.0)
	add_child(subtitle)

	_build_polaroid(gameplay)

	var hint := UiKit.make_text("Стрелки — выбрать   ·   Enter — подтвердить", "caption",
		UiKit.MUTED, HORIZONTAL_ALIGNMENT_LEFT)
	hint.name = "InputHint"
	hint.position = Vector2(100.0, 866.0)
	hint.size = Vector2(760.0, 30.0)
	add_child(hint)


func _build_polaroid(gameplay: Dictionary) -> void:
	var polaroid := UiKit.make_panel(UiKit.panel_style(UiKit.CARD, UiKit.LINE, 2, 10, 22.0, true),
		"Polaroid")
	polaroid.position = POLAROID_POS
	polaroid.size = POLAROID_SIZE
	polaroid.pivot_offset = POLAROID_SIZE * 0.5
	polaroid.rotation = deg_to_rad(-2.2)
	add_child(polaroid)

	var column := VBoxContainer.new()
	column.name = "Content"
	column.add_theme_constant_override("separation", 4)
	polaroid.add_child(column)

	var frame := UiKit.make_panel(UiKit.panel_style(UiKit.FIELD, Color(UiKit.LINE, 0.35),
		1, 6, 8.0), "PhotoFrame")
	frame.custom_minimum_size = Vector2(240.0, 240.0)
	column.add_child(frame)

	var center := CenterContainer.new()
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	frame.add_child(center)
	var cat := TextureRect.new()
	cat.name = "SonyaPortrait"
	cat.texture = Tex.load_texture(_selected_palette_prefix(gameplay) + "_idle0.png")
	cat.custom_minimum_size = Vector2(224.0, 224.0)
	cat.size = Vector2(224.0, 224.0)
	cat.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	cat.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	cat.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	cat.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center.add_child(cat)

	var caption := UiKit.make_text("Соня", "display", UiKit.INK, HORIZONTAL_ALIGNMENT_CENTER)
	caption.name = "PolaroidCaption"
	caption.add_theme_font_size_override("font_size", 32)
	caption.custom_minimum_size = Vector2(0.0, 38.0)
	column.add_child(caption)
	var caption_hint := UiKit.make_text("в дороге", "caption", UiKit.MUTED,
		HORIZONTAL_ALIGNMENT_CENTER)
	column.add_child(caption_hint)


func _selected_palette_prefix(gameplay: Dictionary) -> String:
	var prefix := "res://assets/tilesets/cat/cat"
	var wanted := "orange"
	if app != null and typeof(app.get("preferences")) == TYPE_DICTIONARY:
		wanted = str(app.preferences.get("cat_palette", "orange"))
	var player = gameplay.get("player", {})
	if typeof(player) == TYPE_DICTIONARY:
		var palettes = player.get("palettes", [])
		if typeof(palettes) == TYPE_ARRAY:
			for entry in palettes:
				if typeof(entry) == TYPE_DICTIONARY and str(entry.get("id", "")) == wanted:
					var value := str(entry.get("sprite_prefix", ""))
					if value != "":
						prefix = value
					break
	return prefix


func _build_menu(gameplay: Dictionary) -> void:
	var specs: Array = []
	if app != null and app.has_paused_run():
		specs.append(["Продолжить", func() -> void: app.continue_game()])
	specs.append(["Новая игра", func() -> void: app.start_new_game()])
	specs.append(["Настройки", func() -> void: app.open_preferences()])
	specs.append(["Выход", func() -> void: app.quit_game()])

	var count := specs.size()
	var button_block_height := float(count) * BUTTON_SIZE.y + DIVIDER_HEIGHT \
		+ float(count) * float(BUTTON_SPACING)
	# eyebrow 24 + gap 6 + heading 36 + gap 22 + buttons + card margins.
	var card_height := 24.0 + 6.0 + 36.0 + 22.0 + button_block_height + 2.0 * CARD_MARGIN
	_menu_card = UiKit.make_card(CARD_MARGIN, "MenuCard")
	_menu_card.position = Vector2(CARD_X, (LOGICAL_HEIGHT - card_height) * 0.5)
	_menu_card.size = Vector2(CARD_WIDTH, card_height)
	add_child(_menu_card)

	var content := VBoxContainer.new()
	content.name = "Content"
	content.add_theme_constant_override("separation", 0)
	_menu_card.add_child(content)

	var eyebrow := UiKit.make_text("ДНЕВНИК В ДОРОГУ", "caption_label", UiKit.SECONDARY,
		HORIZONTAL_ALIGNMENT_LEFT)
	eyebrow.custom_minimum_size = Vector2(0.0, 24.0)
	content.add_child(eyebrow)
	content.add_child(UiKit.make_space(6.0))
	var heading := UiKit.make_text("Куда дальше?", "h2", UiKit.INK, HORIZONTAL_ALIGNMENT_LEFT)
	heading.custom_minimum_size = Vector2(0.0, 36.0)
	content.add_child(heading)
	content.add_child(UiKit.make_space(22.0))

	_menu_box = VBoxContainer.new()
	_menu_box.name = "Buttons"
	_menu_box.add_theme_constant_override("separation", BUTTON_SPACING)
	content.add_child(_menu_box)

	for i in count:
		var spec: Array = specs[i]
		var is_exit := str(spec[0]) == "Выход"
		if is_exit:
			_menu_box.add_child(UiKit.make_divider(8.0, 8.0))
		var role := "secondary"
		if i == 0:
			role = "primary"
		elif is_exit:
			role = "quiet"
		var button := UiKit.make_button(str(spec[0]), gameplay, BUTTON_SIZE, role)
		var action: Callable = spec[1]
		button.pressed.connect(action)
		_menu_box.add_child(button)
		_buttons.append(button)

	if not _buttons.is_empty():
		call_deferred("_safe_grab_focus", _buttons[0])


func get_buttons() -> Array:
	return _buttons


func get_button_texts() -> Array:
	var texts: Array = []
	for b in _buttons:
		texts.append((b as Button).text)
	return texts


func get_menu_card() -> PanelContainer:
	return _menu_card


func _unhandled_input(event: InputEvent) -> void:
	# Back/escape does nothing on the main menu (matches the Arcade source).
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree():
		control.grab_focus()
