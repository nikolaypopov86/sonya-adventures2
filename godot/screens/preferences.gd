extends Control
## Preferences — two bright sticker cards: "Звук и экран" and "Соня и сеть".
## Logic, signals, public getters and focus graphs stay compatible; only the
## layout and material changed to Stickerbook.

const UiKit := preload("res://screens/ui_kit.gd")

const LOGICAL_WIDTH := 1440.0
const LOGICAL_HEIGHT := 960.0
const CARD_TOP := 160.0
const CARD_HEIGHT := 708.0
const LEFT_CARD_X := 72.0
const LEFT_CARD_WIDTH := 622.0
const RIGHT_CARD_X := 722.0
const RIGHT_CARD_WIDTH := 646.0
const PALETTE_BUTTON_SIZE := Vector2(196, 34)
const PALETTE_GRID_COLUMNS := 2
const PREVIEW_SIZE := 118.0
const TITLE_CENTER_Y := 78.0

var app = null

var _gameplay: Dictionary = {}
var _sound_slider: HSlider = null
var _music_slider: HSlider = null
var _hud_transparency_slider: HSlider = null
var _timer_toggle: CheckButton = null
var _fullscreen_toggle: CheckButton = null
var _vsync_toggle: CheckButton = null
var _back_button: Button = null
var _focusables: Array = []
var _title_label: Label = null

var _palette_label: Label = null
var _palette_preview: TextureRect = null
var _palette_grid: GridContainer = null
var _palette_buttons: Dictionary = {}
var _palette_order: Array = []
var _palette_entries: Array = []
var _selected_palette := "orange"
var _network_label: Label = null
var _network_create_button: Button = null
var _network_join_button: Button = null
var _network_hint: Label = null
var _network_port_field: LineEdit = null
var _network_context := false
var _match_running := false
var _timer_hint_label: Label = null
var _locked_hint_label: Label = null
var _reset_button: Button = null
var _reset_dialog: Control = null
var _reset_text: Label = null
var _reset_cancel_button: Button = null
var _reset_confirm_button: Button = null
var _reset_dialog_open := false
var _data_dir_label: Label = null
var _change_data_dir_button: Button = null
var _data_dir_hint: Label = null
var _data_dir_error: Label = null
var _data_dir_dialog: Control = null
var _data_dir_dialog_text: Label = null
var _data_dir_dialog_error: Label = null
var _data_dir_dialog_cancel: Button = null
var _data_dir_dialog_confirm: Button = null
var _data_dir_dialog_open := false
var _pending_data_change: Dictionary = {}
var _folder_dialog: FileDialog = null


## Configured by App before the screen enters the tree. In network context
## connection controls, the palette and the timer are locked with an
## explanation; everything is applied to the running match locally.
func configure_context(network_context: bool, match_running: bool = false) -> void:
	_network_context = network_context
	_match_running = match_running


func is_network_context() -> bool:
	return _network_context


func _ready() -> void:
	_build()


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	_gameplay = app.catalog.load_gameplay() if app != null else {}
	theme = UiKit.make_theme(_gameplay)
	UiKit.add_background(self, _gameplay, "cards")
	_palette_entries = _load_palette_entries(_gameplay)
	_selected_palette = _initial_palette(app.preferences if app != null else {})

	# --- page heading ----------------------------------------------------
	var heading_icon := UiKit.make_icon_tile("gear", UiKit.SUN, UiKit.INK, 64.0, 20)
	heading_icon.position = Vector2(72, 40)
	add_child(heading_icon)
	_title_label = UiKit.make_label("Настройки", 64, UiKit.INK, "display", HORIZONTAL_ALIGNMENT_LEFT)
	_title_label.name = "Title"
	_title_label.position = Vector2(154, 30)
	_title_label.size = Vector2(760, 86)
	UiKit.add_outline(_title_label, 9, UiKit.CARD)
	UiKit.add_shadow(_title_label, Vector2(4, 5))
	add_child(_title_label)
	var subtitle_text := "Звук, экран и твоя Соня — всё под рукой"
	if _network_context:
		subtitle_text = "Сетевая игра: доступны звук, экран и HUD"
	var subtitle := UiKit.make_label(
		subtitle_text, 21, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT
	)
	subtitle.name = "Subtitle"
	subtitle.position = Vector2(158, 112)
	subtitle.size = Vector2(760, 32)
	UiKit.add_outline(subtitle, 4, UiKit.CARD)
	add_child(subtitle)
	var page_badge := UiKit.make_badge("Стикербук Сони", "sun", "sparkle", 18)
	page_badge.position = Vector2(1216, 48)
	add_child(page_badge)

	var prefs: Dictionary = app.preferences if app != null else {}
	_build_sound_card(prefs)
	_build_cat_network_card(prefs)
	if _network_context:
		_apply_network_locking()
	else:
		_build_reset_dialog()

	_focusables = [_sound_slider, _music_slider, _hud_transparency_slider]
	if not _network_context:
		_focusables.append(_timer_toggle)
	_focusables.append(_fullscreen_toggle)
	_focusables.append(_vsync_toggle)
	_focusables.append(_back_button)
	_wire_focus()
	_refresh_palette_ui()

	# Connect only after the initial values are in place, so building the
	# screen never fires application callbacks.
	_sound_slider.value_changed.connect(func(value: float) -> void: app.set_sound_volume(value))
	_music_slider.value_changed.connect(func(value: float) -> void: app.set_music_volume(value))
	_hud_transparency_slider.value_changed.connect(func(value: float) -> void: app.set_hud_transparency(value))
	_timer_toggle.toggled.connect(func(pressed: bool) -> void:
		if not _network_context:
			app.set_timer_enabled(pressed))
	_fullscreen_toggle.toggled.connect(func(pressed: bool) -> void: app.apply_fullscreen(pressed))
	_vsync_toggle.toggled.connect(func(pressed: bool) -> void: app.apply_vsync(pressed))
	_back_button.pressed.connect(func() -> void: app.close_preferences())
	_network_create_button.pressed.connect(_on_create_game_pressed)
	_network_join_button.pressed.connect(_on_join_game_pressed)
	_network_port_field.text_changed.connect(_on_network_port_changed)

	if not _focusables.is_empty():
		call_deferred("_safe_grab_focus", _focusables[0])


func _apply_network_locking() -> void:
	if _timer_toggle != null:
		_timer_toggle.disabled = true
		_timer_toggle.focus_mode = Control.FOCUS_NONE
	for id in _palette_order:
		var palette_button: Button = _palette_buttons.get(id, null)
		if palette_button != null:
			palette_button.disabled = true
			palette_button.focus_mode = Control.FOCUS_NONE
	for button in [_network_create_button, _network_join_button]:
		if button != null:
			button.disabled = true
			button.focus_mode = Control.FOCUS_NONE
	if _network_port_field != null:
		_network_port_field.editable = false
		_network_port_field.focus_mode = Control.FOCUS_NONE


func _build_section_header(
		icon_kind: String, icon_fill: Color, icon_tint: Color, title_text: String, subtitle_text: String
) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 14)
	row.alignment = BoxContainer.ALIGNMENT_BEGIN
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(UiKit.make_icon_tile(icon_kind, icon_fill, icon_tint, 58.0, 18))
	var text_column := VBoxContainer.new()
	text_column.add_theme_constant_override("separation", 0)
	text_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	text_column.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(text_column)
	var title := UiKit.make_label(title_text, 29, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	title.name = "SectionTitle"
	text_column.add_child(title)
	var subtitle := UiKit.make_label(subtitle_text, 18, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT)
	text_column.add_child(subtitle)
	return row


func _build_sound_card(prefs: Dictionary) -> void:
	var card := UiKit.make_card(30, UiKit.CARD, UiKit.INK, 5, 28.0, 22.0, Vector2(8.0, 8.0))
	card.name = "SoundCard"
	card.position = Vector2(LEFT_CARD_X, CARD_TOP)
	card.size = Vector2(LEFT_CARD_WIDTH, CARD_HEIGHT)
	add_child(card)

	var column := VBoxContainer.new()
	column.name = "PreferencesColumn"
	column.add_theme_constant_override("separation", 8 if _network_context else 10)
	card.add_child(column)
	column.add_child(_build_section_header("sound", UiKit.SUN, UiKit.INK, "Звук и экран", "Настрой громкость и удобство игры"))
	column.add_child(UiKit.make_divider())

	var sound_group := _build_slider_group(
		"Громкость эффектов", float(prefs.get("sound_volume", 1.0)), "sound", UiKit.CORAL, UiKit.WHITE
	)
	column.add_child(sound_group["group"])
	_sound_slider = sound_group["slider"]

	var music_group := _build_slider_group(
		"Громкость музыки", float(prefs.get("music_volume", 1.0)), "music", UiKit.VIOLET, UiKit.WHITE
	)
	column.add_child(music_group["group"])
	_music_slider = music_group["slider"]

	var panels_group := _build_slider_group(
		"Прозрачность интерфейса", float(prefs.get("hud_transparency", 0.1)), "screen", UiKit.MINT, UiKit.INK
	)
	column.add_child(panels_group["group"])
	_hud_transparency_slider = panels_group["slider"]

	column.add_child(UiKit.make_divider())

	var timer_group := _build_toggle_group("Игра с таймером", bool(prefs.get("timer_enabled", false)), "timer", UiKit.MINT)
	column.add_child(timer_group["group"])
	_timer_toggle = timer_group["toggle"]
	if _network_context:
		_timer_hint_label = UiKit.make_label(
			"Таймер выбирает хозяин в лобби до старта — в игре не изменить.",
			16, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT
		)
		_timer_hint_label.name = "TimerHint"
		_timer_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_timer_hint_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		column.add_child(_timer_hint_label)

	var fullscreen_group := _build_toggle_group("Полный экран", bool(prefs.get("fullscreen", true)), "screen", UiKit.SUN)
	column.add_child(fullscreen_group["group"])
	_fullscreen_toggle = fullscreen_group["toggle"]

	var vsync_group := _build_toggle_group(
		"Вертикальная синхронизация", bool(prefs.get("vsync", true)), "vsync", UiKit.VIOLET_LIGHT
	)
	column.add_child(vsync_group["group"])
	_vsync_toggle = vsync_group["toggle"]

	var left_tip_row := HBoxContainer.new()
	left_tip_row.name = "SoundTipRow"
	left_tip_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(left_tip_row)
	left_tip_row.add_child(UiKit.make_pill(
		"Изменения применяются сразу", "check", UiKit.MINT_PALE, UiKit.INK, 17, 15, 15.0, 8.0, false
	))

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(spacer)

	var footer := HBoxContainer.new()
	footer.name = "BackRow"
	footer.add_theme_constant_override("separation", 14)
	footer.alignment = BoxContainer.ALIGNMENT_BEGIN
	_back_button = UiKit.make_button("Назад", _gameplay, Vector2(224, 60), "secondary", "back", 22)
	_back_button.name = "BackButton"
	footer.add_child(_back_button)
	var footer_spacer := Control.new()
	footer_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	footer_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	footer.add_child(footer_spacer)
	footer.add_child(UiKit.make_icon_tile("paw", UiKit.MINT, UiKit.INK, 38.0, 12))
	footer.add_child(UiKit.make_icon_tile("heart", UiKit.CORAL, UiKit.WHITE, 38.0, 12))
	footer.add_child(UiKit.make_icon_tile("star", UiKit.SUN, UiKit.INK, 38.0, 12))
	column.add_child(footer)


func _build_cat_network_card(prefs: Dictionary) -> void:
	var card := UiKit.make_card(30, UiKit.CARD, UiKit.INK, 5, 28.0, 20.0, Vector2(8.0, 8.0))
	card.name = "CatNetworkCard"
	card.position = Vector2(RIGHT_CARD_X, CARD_TOP)
	card.size = Vector2(RIGHT_CARD_WIDTH, CARD_HEIGHT)
	add_child(card)

	var column := VBoxContainer.new()
	column.name = "PreferencesRightColumn"
	column.add_theme_constant_override("separation", 5)
	card.add_child(column)
	var section_subtitle := "Выбери окрас и позови друзей"
	if _network_context:
		section_subtitle = "Окрас и подключение недоступны в сетевой игре"
	column.add_child(_build_section_header(
		"palette", UiKit.VIOLET, UiKit.WHITE, "Соня и сеть", section_subtitle
	))
	column.add_child(UiKit.make_divider())
	if _network_context:
		var locked_text := "Окрас и подключение недоступны в сетевой игре."
		if _match_running:
			locked_text = "Матч продолжается — управление кошкой приостановлено, пока открыты настройки. Окрас и подключение недоступны."
		_locked_hint_label = UiKit.make_label(
			locked_text, 16, UiKit.INK_SOFT, "semi", HORIZONTAL_ALIGNMENT_LEFT
		)
		_locked_hint_label.name = "LockedHint"
		_locked_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_locked_hint_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		column.add_child(_locked_hint_label)

	var palette_header := HBoxContainer.new()
	palette_header.alignment = BoxContainer.ALIGNMENT_BEGIN
	palette_header.add_theme_constant_override("separation", 8)
	column.add_child(palette_header)
	_palette_label = UiKit.make_label("Цвет кошки", 22, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	_palette_label.name = "PaletteLabel"
	_palette_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	palette_header.add_child(_palette_label)
	palette_header.add_child(UiKit.make_badge(
		"недоступно в сети" if _network_context else "6 окрасок",
		"sun" if _network_context else "light", "palette", 15
	))

	var palette_row := HBoxContainer.new()
	palette_row.name = "PaletteRow"
	palette_row.add_theme_constant_override("separation", 14)
	palette_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(palette_row)

	var preview_panel := UiKit.make_card(28, UiKit.SUN_PALE, UiKit.INK, 3, 9.0, 9.0, Vector2(4.0, 4.0))
	preview_panel.name = "PalettePreviewCard"
	preview_panel.custom_minimum_size = Vector2(140.0, 100.0)
	preview_panel.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	palette_row.add_child(preview_panel)
	_palette_preview = TextureRect.new()
	_palette_preview.name = "PalettePreview"
	_palette_preview.custom_minimum_size = Vector2(PREVIEW_SIZE, PREVIEW_SIZE)
	_palette_preview.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_palette_preview.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_palette_preview.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_palette_preview.mouse_filter = Control.MOUSE_FILTER_IGNORE
	preview_panel.add_child(_palette_preview)

	_palette_grid = GridContainer.new()
	_palette_grid.name = "PaletteGrid"
	_palette_grid.columns = PALETTE_GRID_COLUMNS
	_palette_grid.add_theme_constant_override("h_separation", 10)
	_palette_grid.add_theme_constant_override("v_separation", 8)
	_palette_grid.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	palette_row.add_child(_palette_grid)
	_build_palette_buttons(_gameplay)

	column.add_child(UiKit.make_divider())
	if not _network_context:
		_build_data_dir_row(column)

	var network_header := HBoxContainer.new()
	network_header.alignment = BoxContainer.ALIGNMENT_BEGIN
	network_header.add_theme_constant_override("separation", 8)
	column.add_child(network_header)
	_network_label = UiKit.make_label("Сетевая игра", 22, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	_network_label.name = "NetworkLabel"
	_network_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	network_header.add_child(_network_label)
	network_header.add_child(UiKit.make_badge("LAN • 2–4", "mint", "network", 15))

	var network_row := HBoxContainer.new()
	network_row.name = "NetworkButtons"
	network_row.add_theme_constant_override("separation", 12)
	column.add_child(network_row)
	_network_create_button = UiKit.make_button(
		"Создать игру", _gameplay, Vector2(276, 60), "primary", "play", 21
	)
	_network_create_button.name = "CreateGameButton"
	_network_create_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_network_join_button = UiKit.make_button(
		"Подключиться", _gameplay, Vector2(276, 60), "secondary", "network", 21
	)
	_network_join_button.name = "JoinGameButton"
	_network_join_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	network_row.add_child(_network_create_button)
	network_row.add_child(_network_join_button)

	var port_row := HBoxContainer.new()
	port_row.name = "NetworkPortRow"
	port_row.add_theme_constant_override("separation", 10)
	port_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	var port_label := UiKit.make_label("Порт для создания игры", 19, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	port_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	port_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	port_row.add_child(port_label)
	_network_port_field = LineEdit.new()
	_network_port_field.name = "NetworkPortField"
	_network_port_field.text = str(int(prefs.get("network_port", 45454)))
	_network_port_field.max_length = 5
	_network_port_field.alignment = HORIZONTAL_ALIGNMENT_CENTER
	_network_port_field.custom_minimum_size = Vector2(118, 50)
	_network_port_field.focus_mode = Control.FOCUS_ALL
	_network_port_field.add_theme_font_size_override("font_size", 22)
	UiKit.add_focus_ring(_network_port_field)
	port_row.add_child(_network_port_field)
	column.add_child(port_row)

	var hint_row := HBoxContainer.new()
	hint_row.name = "NetworkHintRow"
	hint_row.add_theme_constant_override("separation", 8)
	hint_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(hint_row)
	var hint_icon := UiKit.make_glyph("info", UiKit.INK_SOFT, 20.0)
	hint_icon.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	hint_row.add_child(hint_icon)
	_network_hint = UiKit.make_label(
		"Порт, «Создать игру» и «Подключиться» недоступны в сетевой игре."
			if _network_context
			else "Локальная сеть (LAN): 2–4 игрока, порт 45454. Все игроки — одной сборки.",
		16, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT
	)
	_network_hint.name = "NetworkHint"
	_network_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_network_hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_network_hint.custom_minimum_size = Vector2(0, 38)
	hint_row.add_child(_network_hint)

	var sticker_row := HBoxContainer.new()
	sticker_row.name = "CatStickerRow"
	sticker_row.alignment = BoxContainer.ALIGNMENT_CENTER
	sticker_row.add_theme_constant_override("separation", 10)
	column.add_child(sticker_row)
	sticker_row.add_child(UiKit.make_icon_tile("star", UiKit.SUN, UiKit.INK, 42.0, 13))
	sticker_row.add_child(UiKit.make_icon_tile("heart", UiKit.CORAL, UiKit.WHITE, 42.0, 13))
	sticker_row.add_child(UiKit.make_icon_tile("paw", UiKit.MINT, UiKit.INK, 42.0, 13))
	sticker_row.add_child(UiKit.make_icon_tile("sparkle", UiKit.VIOLET_LIGHT, UiKit.INK, 42.0, 13))

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(spacer)

	if _network_context:
		# In network mode reset is hidden (locked connection/palette/timer);
		# the decorative note stays, as in the network reference screenshot.
		var note_wrap := CenterContainer.new()
		note_wrap.name = "PlayfulNoteWrap"
		note_wrap.mouse_filter = Control.MOUSE_FILTER_IGNORE
		column.add_child(note_wrap)
		var note := UiKit.make_card(22, UiKit.CARD_ALT, UiKit.INK, 3, 18.0, 11.0, Vector2(4.0, 4.0))
		note.name = "PlayfulNote"
		note.mouse_filter = Control.MOUSE_FILTER_IGNORE
		note.rotation = deg_to_rad(-1.2)
		note.resized.connect(func() -> void: note.pivot_offset = note.size * 0.5)
		note_wrap.add_child(note)
		var note_row := HBoxContainer.new()
		note_row.name = "PlayfulNoteRow"
		note_row.alignment = BoxContainer.ALIGNMENT_CENTER
		note_row.add_theme_constant_override("separation", 10)
		note_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		note.add_child(note_row)
		var note_icon := UiKit.make_icon_tile("paw", UiKit.SUN, UiKit.INK, 38.0, 12)
		note_icon.name = "PlayfulNoteIcon"
		note_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		note_row.add_child(note_icon)
		var note_label := UiKit.make_label(
			"Мур-мур! Цвет — по настроению,\nдрузья — по зову!",
			20, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT
		)
		note_label.name = "PlayfulNoteLabel"
		note_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		note_row.add_child(note_label)
	else:
		_build_reset_row(column)


func _build_reset_row(column: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	row.name = "ResetRow"
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 10)
	column.add_child(row)
	_reset_button = UiKit.make_button("Сбросить настройки", _gameplay, Vector2(260, 52), "secondary", "reset", 18)
	_reset_button.name = "ResetButton"
	_reset_button.pressed.connect(_on_reset_pressed)
	row.add_child(_reset_button)
	var saved_pill := UiKit.make_pill(
		"Сохраняются автоматически", "check", UiKit.MINT_PALE, UiKit.INK, 15, 14, 12.0, 7.0, false
	)
	saved_pill.name = "SettingsSavedPill"
	row.add_child(saved_pill)


## "Папка данных" row: current path + "Изменить…" button. Only built outside
## the network context; the button is disabled with an explanation while a
## run/LAN match is active or when the path is fixed by env overrides.
func _build_data_dir_row(column: VBoxContainer) -> void:
	var header := HBoxContainer.new()
	header.name = "DataDirHeader"
	header.add_theme_constant_override("separation", 10)
	header.alignment = BoxContainer.ALIGNMENT_BEGIN
	column.add_child(header)
	var caption := UiKit.make_label("Папка данных", 20, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	caption.name = "DataDirCaption"
	caption.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	caption.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	header.add_child(caption)
	_change_data_dir_button = UiKit.make_button("Изменить…", _gameplay, Vector2(176, 46), "secondary", "folder", 17)
	_change_data_dir_button.name = "ChangeDataDirButton"
	header.add_child(_change_data_dir_button)
	_data_dir_label = UiKit.make_label(
		str(app.get_data_dir()) if app != null and app.has_method("get_data_dir") else "",
		15, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT
	)
	_data_dir_label.name = "DataDirLabel"
	_data_dir_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_data_dir_label.clip_text = true
	_data_dir_label.tooltip_text = _data_dir_label.text
	_data_dir_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(_data_dir_label)
	_data_dir_hint = UiKit.make_label("", 14, UiKit.INK_SOFT, "regular", HORIZONTAL_ALIGNMENT_LEFT)
	_data_dir_hint.name = "DataDirHint"
	_data_dir_hint.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_data_dir_hint.clip_text = true
	_data_dir_hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_data_dir_hint.visible = false
	column.add_child(_data_dir_hint)
	_data_dir_error = UiKit.make_label("", 14, UiKit.DANGER, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	_data_dir_error.name = "DataDirError"
	_data_dir_error.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_data_dir_error.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_data_dir_error.visible = false
	column.add_child(_data_dir_error)

	var can: Dictionary = {"ok": true, "message": ""}
	if app != null and app.has_method("can_change_data_dir"):
		can = app.can_change_data_dir()
	if not bool(can.get("ok", false)):
		_change_data_dir_button.disabled = true
		_data_dir_hint.text = str(can.get("message", ""))
		_change_data_dir_button.tooltip_text = str(can.get("message", ""))
	else:
		_data_dir_hint.text = ""
		_change_data_dir_button.tooltip_text = "Сохранения и настройки лежат в этой папке. При смене данные переносятся безопасно."
	var notice := ""
	if app != null:
		var raw_notice = app.get("data_dir_notice")
		if raw_notice != null and str(raw_notice) != "":
			notice = str(raw_notice)
			app.set("data_dir_notice", "")
	if notice != "":
		_data_dir_hint.text = notice
	_data_dir_hint.visible = _data_dir_hint.text != ""
	_data_dir_hint.tooltip_text = _data_dir_hint.text

	_folder_dialog = FileDialog.new()
	_folder_dialog.name = "DataDirFolderDialog"
	_folder_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
	_folder_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_folder_dialog.title = "Выберите новую папку данных"
	_folder_dialog.ok_button_text = "Выбрать"
	_folder_dialog.cancel_button_text = "Отмена"
	_folder_dialog.use_native_dialog = DisplayServer.get_name() != "headless"
	_folder_dialog.dir_selected.connect(_on_data_dir_folder_selected)
	_folder_dialog.file_selected.connect(_on_data_dir_folder_selected)
	add_child(_folder_dialog)
	_change_data_dir_button.pressed.connect(_on_change_data_dir_pressed)


func _on_change_data_dir_pressed() -> void:
	if _change_data_dir_button == null or _change_data_dir_button.disabled:
		return
	if app == null or _folder_dialog == null:
		return
	if DisplayServer.get_name() == "headless":
		# Deterministic headless fallback: tests call request_data_dir_change().
		return
	_folder_dialog.current_dir = str(app.get_data_dir()) if app.has_method("get_data_dir") else ""
	_folder_dialog.popup_centered(Vector2i(900, 620))


func _on_data_dir_folder_selected(path: String) -> void:
	if path != "":
		request_data_dir_change(path)


## Validates a candidate folder (dialog result or tests) and opens the
## confirmation dialog for moving data or adopting an existing data folder.
func request_data_dir_change(path: String) -> Dictionary:
	if app == null or not app.has_method("prepare_data_dir_change"):
		return {"ok": false, "error": "Смена папки данных недоступна."}
	var prepared: Dictionary = app.prepare_data_dir_change(path)
	if not bool(prepared.get("ok", false)):
		_show_data_dir_error(str(prepared.get("error", "Не удалось выбрать папку данных.")))
		return prepared
	if _data_dir_error != null:
		_data_dir_error.text = ""
		_data_dir_error.visible = false
	_pending_data_change = prepared
	_open_data_dir_dialog(prepared)
	return prepared


func _show_data_dir_error(text: String) -> void:
	if _data_dir_error != null:
		_data_dir_error.text = text
		_data_dir_error.visible = text != ""


func _ensure_data_dir_dialog() -> void:
	if _data_dir_dialog != null:
		return
	_data_dir_dialog = Control.new()
	_data_dir_dialog.name = "DataDirDialog"
	_data_dir_dialog.visible = false
	_data_dir_dialog.mouse_filter = Control.MOUSE_FILTER_STOP
	_data_dir_dialog.z_index = 25
	add_child(_data_dir_dialog)
	_data_dir_dialog.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var scrim := UiKit.make_scrim()
	scrim.name = "Dimmer"
	scrim.mouse_filter = Control.MOUSE_FILTER_STOP
	_data_dir_dialog.add_child(scrim)
	scrim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var center := CenterContainer.new()
	center.name = "Center"
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_data_dir_dialog.add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var panel := UiKit.make_card(32, UiKit.CARD, UiKit.INK, 5, 36.0, 28.0, Vector2(9.0, 9.0))
	panel.name = "DataDirPanel"
	panel.custom_minimum_size = Vector2(840, 0.0)
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	center.add_child(panel)
	var column := VBoxContainer.new()
	column.name = "DataDirContent"
	column.add_theme_constant_override("separation", 14)
	panel.add_child(column)
	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 14)
	column.add_child(header)
	header.add_child(UiKit.make_icon_tile("folder", UiKit.SUN, UiKit.INK, 54.0, 18))
	var title := UiKit.make_label("Сменить папку данных?", 36, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title)
	_data_dir_dialog_text = UiKit.make_label("", 20, UiKit.INK, "regular", HORIZONTAL_ALIGNMENT_LEFT)
	_data_dir_dialog_text.name = "DataDirDialogText"
	_data_dir_dialog_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_data_dir_dialog_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_child(_data_dir_dialog_text)
	_data_dir_dialog_error = UiKit.make_label("", 18, UiKit.DANGER, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	_data_dir_dialog_error.name = "DataDirDialogError"
	_data_dir_dialog_error.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_data_dir_dialog_error.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_data_dir_dialog_error.visible = false
	column.add_child(_data_dir_dialog_error)
	column.add_child(UiKit.make_divider(2.0, UiKit.muted(UiKit.INK, 0.12)))
	var buttons := HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_END
	buttons.add_theme_constant_override("separation", 14)
	column.add_child(buttons)
	_data_dir_dialog_cancel = UiKit.make_button("Отмена", _gameplay, Vector2(220, 58), "secondary", "close", 22)
	_data_dir_dialog_cancel.name = "CancelDataDirButton"
	_data_dir_dialog_cancel.pressed.connect(func() -> void: _close_data_dir_dialog(true))
	buttons.add_child(_data_dir_dialog_cancel)
	_data_dir_dialog_confirm = UiKit.make_button("Перенести", _gameplay, Vector2(250, 58), "primary", "folder", 22)
	_data_dir_dialog_confirm.name = "ConfirmDataDirButton"
	_data_dir_dialog_confirm.pressed.connect(_confirm_data_dir_change)
	buttons.add_child(_data_dir_dialog_confirm)
	for button in [_data_dir_dialog_cancel, _data_dir_dialog_confirm]:
		var other: Button = _data_dir_dialog_confirm if button == _data_dir_dialog_cancel else _data_dir_dialog_cancel
		button.focus_next = button.get_path_to(other)
		button.focus_previous = button.get_path_to(other)
		for side in [SIDE_LEFT, SIDE_RIGHT, SIDE_TOP, SIDE_BOTTOM]:
			button.set_focus_neighbor(side, button.get_path_to(other))


func _open_data_dir_dialog(prepared: Dictionary) -> void:
	_ensure_data_dir_dialog()
	var target := str(prepared.get("abs_path", ""))
	var mode := str(prepared.get("mode", "move"))
	if _data_dir_dialog_error != null:
		_data_dir_dialog_error.text = ""
		_data_dir_dialog_error.visible = false
	if mode == "use_existing":
		_data_dir_dialog_text.text = "%s\n\nПапка: %s\nТекущие сохранения и настройки останутся на старом месте." % [
			str(prepared.get("warning", "В выбранной папке уже есть данные.")), target
		]
		_data_dir_dialog_confirm.text = "Использовать эти данные"
	else:
		_data_dir_dialog_text.text = "Перенести сохранения и настройки в новую папку?\n\nНовая папка: %s\nТекущая папка останется на месте — её можно будет удалить вручную позже." % target
		_data_dir_dialog_confirm.text = "Перенести"
	_data_dir_dialog.visible = true
	_data_dir_dialog_open = true
	call_deferred("_focus_data_dir_cancel")


func _focus_data_dir_cancel() -> void:
	if _data_dir_dialog_open and _data_dir_dialog_cancel != null and is_instance_valid(_data_dir_dialog_cancel):
		_data_dir_dialog_cancel.grab_focus()


func _close_data_dir_dialog(restore_focus: bool) -> void:
	if _data_dir_dialog != null:
		_data_dir_dialog.visible = false
	_data_dir_dialog_open = false
	_pending_data_change = {}
	if restore_focus and _change_data_dir_button != null and is_instance_valid(_change_data_dir_button) \
			and _change_data_dir_button.is_inside_tree() and _change_data_dir_button.is_visible_in_tree():
		_change_data_dir_button.grab_focus()


func _confirm_data_dir_change() -> void:
	if _pending_data_change.is_empty() or app == null or not app.has_method("apply_data_dir_change"):
		return
	var target := str(_pending_data_change.get("abs_path", ""))
	var mode := str(_pending_data_change.get("mode", "move"))
	var result: Dictionary = app.apply_data_dir_change(target, mode)
	if not bool(result.get("ok", false)):
		if _data_dir_dialog_error != null:
			_data_dir_dialog_error.text = str(result.get("error", "Не удалось сменить папку данных."))
			_data_dir_dialog_error.visible = true
		return
	_pending_data_change = {}
	_close_data_dir_dialog(false)
	# Settings were reloaded from the new folder: rebuild the screen so all
	# controls reflect the adopted settings and the new path.
	if app.has_method("open_preferences"):
		app.open_preferences()


func get_data_dir_label() -> Label:
	return _data_dir_label


func get_change_data_dir_button() -> Button:
	return _change_data_dir_button


func get_data_dir_hint() -> Label:
	return _data_dir_hint


func get_data_dir_error() -> Label:
	return _data_dir_error


func get_data_dir_dialog() -> Control:
	return _data_dir_dialog


func get_data_dir_dialog_confirm_button() -> Button:
	return _data_dir_dialog_confirm


func get_data_dir_dialog_cancel_button() -> Button:
	return _data_dir_dialog_cancel


func get_data_dir_dialog_error_text() -> String:
	return _data_dir_dialog_error.text if _data_dir_dialog_error != null else ""


func is_data_dir_dialog_open() -> bool:
	return _data_dir_dialog_open


func _build_reset_dialog() -> void:
	_reset_dialog = Control.new()
	_reset_dialog.name = "ResetDialog"
	_reset_dialog.visible = false
	_reset_dialog.mouse_filter = Control.MOUSE_FILTER_STOP
	_reset_dialog.z_index = 20
	add_child(_reset_dialog)
	_reset_dialog.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var scrim := UiKit.make_scrim()
	scrim.name = "Dimmer"
	scrim.mouse_filter = Control.MOUSE_FILTER_STOP
	scrim.gui_input.connect(_on_reset_scrim_input)
	_reset_dialog.add_child(scrim)
	scrim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var center := CenterContainer.new()
	center.name = "Center"
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_reset_dialog.add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var panel := UiKit.make_card(32, UiKit.CARD, UiKit.INK, 5, 36.0, 28.0, Vector2(9.0, 9.0))
	panel.name = "ResetPanel"
	panel.custom_minimum_size = Vector2(820, 0.0)
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	center.add_child(panel)
	var column := VBoxContainer.new()
	column.name = "ResetContent"
	column.add_theme_constant_override("separation", 14)
	panel.add_child(column)
	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 14)
	column.add_child(header)
	header.add_child(UiKit.make_icon_tile("reset", UiKit.CORAL, UiKit.WHITE, 54.0, 18))
	var title := UiKit.make_label("Сбросить настройки?", 36, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_LEFT)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title)
	_reset_text = UiKit.make_label(
		"Громкость, таймер, полноэкранный режим, прозрачность интерфейса, цвет кошки, сетевой порт и сетевое имя вернутся к значениям по умолчанию.\nСохранения партий останутся на месте.",
		20, UiKit.INK, "regular", HORIZONTAL_ALIGNMENT_LEFT
	)
	_reset_text.name = "ResetText"
	_reset_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(_reset_text)
	column.add_child(UiKit.make_divider(2.0, UiKit.muted(UiKit.INK, 0.12)))
	var buttons := HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_END
	buttons.add_theme_constant_override("separation", 14)
	column.add_child(buttons)
	_reset_cancel_button = UiKit.make_button("Отмена", _gameplay, Vector2(220, 58), "secondary", "close", 22)
	_reset_cancel_button.name = "CancelResetButton"
	_reset_cancel_button.pressed.connect(_on_reset_cancel_pressed)
	buttons.add_child(_reset_cancel_button)
	_reset_confirm_button = UiKit.make_button("Сбросить", _gameplay, Vector2(230, 58), "danger", "reset", 22)
	_reset_confirm_button.name = "ConfirmResetButton"
	_reset_confirm_button.pressed.connect(_on_reset_confirm_pressed)
	buttons.add_child(_reset_confirm_button)
	_wire_reset_dialog_focus()


func _wire_reset_dialog_focus() -> void:
	for button in [_reset_cancel_button, _reset_confirm_button]:
		if button == null:
			continue
		var other: Button = _reset_confirm_button if button == _reset_cancel_button else _reset_cancel_button
		if other == null:
			continue
		button.focus_next = button.get_path_to(other)
		button.focus_previous = button.get_path_to(other)
		for side in [SIDE_LEFT, SIDE_RIGHT, SIDE_TOP, SIDE_BOTTOM]:
			button.set_focus_neighbor(side, button.get_path_to(other))


func _on_reset_pressed() -> void:
	if _network_context or _reset_dialog_open or _reset_dialog == null:
		return
	_reset_dialog.visible = true
	_reset_dialog_open = true
	call_deferred("_focus_reset_cancel")


func _focus_reset_cancel() -> void:
	if _reset_dialog_open and _reset_cancel_button != null and is_instance_valid(_reset_cancel_button):
		_reset_cancel_button.grab_focus()


func _on_reset_scrim_input(event: InputEvent) -> void:
	if not _reset_dialog_open or not (event is InputEventMouseButton):
		return
	var mouse := event as InputEventMouseButton
	if mouse.pressed and mouse.button_index == MOUSE_BUTTON_LEFT:
		_close_reset_dialog(true)


func _on_reset_cancel_pressed() -> void:
	if not _reset_dialog_open:
		return
	_close_reset_dialog(true)


func _on_reset_confirm_pressed() -> void:
	if not _reset_dialog_open or app == null:
		return
	if not app.has_method("reset_preferences"):
		return
	if not bool(app.reset_preferences()):
		return
	_close_reset_dialog(true)
	_apply_preferences_to_controls()


func _close_reset_dialog(restore_focus: bool) -> void:
	if not _reset_dialog_open:
		return
	_reset_dialog_open = false
	if _reset_dialog != null:
		_reset_dialog.visible = false
	if restore_focus and _reset_button != null and is_instance_valid(_reset_button) \
			and _reset_button.is_inside_tree() and _reset_button.is_visible_in_tree():
		_reset_button.grab_focus()


func _apply_preferences_to_controls() -> void:
	if app == null:
		return
	var prefs: Dictionary = app.preferences
	_sound_slider.value = clampf(float(prefs.get("sound_volume", 1.0)), 0.0, 1.0)
	_music_slider.value = clampf(float(prefs.get("music_volume", 1.0)), 0.0, 1.0)
	_hud_transparency_slider.value = clampf(float(prefs.get("hud_transparency", 0.1)), 0.0, 1.0)
	_fullscreen_toggle.button_pressed = bool(prefs.get("fullscreen", true))
	_vsync_toggle.button_pressed = bool(prefs.get("vsync", true))
	if not _network_context:
		_timer_toggle.button_pressed = bool(prefs.get("timer_enabled", false))
	_selected_palette = _initial_palette(prefs)
	_refresh_palette_ui()
	var port := int(prefs.get("network_port", 45454))
	if _network_port_field != null and _network_port_field.text != str(port):
		_network_port_field.text = str(port)


func _load_palette_entries(gameplay: Dictionary) -> Array:
	var out: Array = UiKit.palette_entries(gameplay)
	if not out.is_empty():
		return out
	return [{
		"id": "orange", "title": "Рыжая",
		"sprite_prefix": "res://assets/tilesets/cat/cat",
		"colors": {"shadow": [190, 93, 27], "main": [207, 101, 29], "light": [223, 113, 38]},
	}]


func _initial_palette(prefs: Dictionary) -> String:
	var wanted := str(prefs.get("cat_palette", "orange"))
	for entry in _palette_entries:
		if str(entry.get("id", "")) == wanted:
			return wanted
	return str(_palette_entries[0].get("id", "orange")) if not _palette_entries.is_empty() else "orange"


func _build_palette_buttons(gameplay: Dictionary) -> void:
	for entry in _palette_entries:
		var id := str(entry.get("id", ""))
		var button := UiKit.make_button(str(entry.get("title", id)), gameplay, PALETTE_BUTTON_SIZE, "palette", "", 18)
		button.name = "Palette_%s" % id
		button.icon = _palette_swatch(id)
		button.pressed.connect(func() -> void: _select_palette(id))
		_palette_grid.add_child(button)
		_palette_buttons[id] = button
		_palette_order.append(id)


func _palette_swatch(id: String) -> Texture2D:
	return UiKit.make_swatch_texture(_palette_color(id, "main"), 22, UiKit.INK)


func _palette_color(id: String, role: String) -> Color:
	return UiKit.palette_color({"player": {"palettes": _palette_entries}}, id, role)


func _palette_prefix(id: String) -> String:
	for entry in _palette_entries:
		if str(entry.get("id", "")) == id:
			return str(entry.get("sprite_prefix", ""))
	return ""


func _palette_title(id: String) -> String:
	for entry in _palette_entries:
		if str(entry.get("id", "")) == id:
			return str(entry.get("title", id))
	return id


func _select_palette(id: String) -> void:
	if _network_context:
		return
	if not _palette_buttons.has(id):
		return
	if app != null and app.has_method("set_cat_palette"):
		app.set_cat_palette(id)
	_selected_palette = id
	_refresh_palette_ui()


func _refresh_palette_ui() -> void:
	# The selected palette is marked by a text sign as well as by its colour.
	for id in _palette_order:
		var button: Button = _palette_buttons.get(id, null)
		if button == null:
			continue
		var selected: bool = id == _selected_palette
		button.text = ("✓ " if selected else "") + _palette_title(id)
		UiKit.style_palette_button(button, selected)
	if _palette_preview != null and is_instance_valid(_palette_preview):
		var gameplay_arg := {"player": {"palettes": _palette_entries}}
		_palette_preview.texture = UiKit.cat_sticker_texture(gameplay_arg, _selected_palette, "idle0")


func _build_slider_group(
		label_text: String, value: float, icon_kind: String, fill: Color, icon_tint: Color
) -> Dictionary:
	var group := VBoxContainer.new()
	group.add_theme_constant_override("separation", 6)
	var top_row := HBoxContainer.new()
	top_row.add_theme_constant_override("separation", 10)
	group.add_child(top_row)
	var label := UiKit.make_label(label_text, 21, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_row.add_child(label)
	var value_label := UiKit.make_label("%d / 10" % int(round(clampf(value, 0.0, 1.0) * 10.0)), 20, UiKit.INK, "bold", HORIZONTAL_ALIGNMENT_RIGHT)
	value_label.name = "SliderValue"
	value_label.custom_minimum_size = Vector2(72, 0)
	top_row.add_child(value_label)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	row.alignment = BoxContainer.ALIGNMENT_BEGIN
	group.add_child(row)
	row.add_child(UiKit.make_icon_tile(icon_kind, fill, icon_tint, 46.0, 14))
	var slider := HSlider.new()
	slider.min_value = 0.0
	slider.max_value = 1.0
	slider.step = 0.1
	slider.value = clampf(value, 0.0, 1.0)
	slider.custom_minimum_size = Vector2(0.0, 42.0)
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slider.focus_mode = Control.FOCUS_ALL
	slider.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	UiKit.add_focus_ring(slider)
	row.add_child(slider)
	slider.value_changed.connect(func(v: float) -> void:
		value_label.text = "%d / 10" % int(round(v * 10.0)))
	return {"group": group, "slider": slider, "value_label": value_label}


func _build_toggle_group(label_text: String, value: bool, icon_kind: String, tile_fill: Color) -> Dictionary:
	var group := HBoxContainer.new()
	group.add_theme_constant_override("separation", 12)
	group.alignment = BoxContainer.ALIGNMENT_BEGIN
	group.add_child(UiKit.make_icon_tile(icon_kind, tile_fill, UiKit.INK, 46.0, 14))
	var label := UiKit.make_label(label_text, 21, UiKit.INK, "semi", HORIZONTAL_ALIGNMENT_LEFT)
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	group.add_child(label)
	var state_label := UiKit.make_label("Вкл" if value else "Выкл", 18, UiKit.INK_SOFT, "bold", HORIZONTAL_ALIGNMENT_RIGHT)
	state_label.custom_minimum_size = Vector2(42, 0)
	state_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	group.add_child(state_label)
	var toggle := CheckButton.new()
	toggle.button_pressed = value
	toggle.focus_mode = Control.FOCUS_ALL
	toggle.custom_minimum_size = Vector2(70, 42)
	toggle.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	UiKit.add_focus_ring(toggle)
	toggle.toggled.connect(func(pressed: bool) -> void:
		state_label.text = "Вкл" if pressed else "Выкл")
	group.add_child(toggle)
	return {"group": group, "toggle": toggle}


func _wire_focus() -> void:
	# Left column keeps the original wrapping up/down chain: sliders keep
	# left/right for value changes. The right column is a second wrapping
	# chain (palette buttons, then the network controls); left/right crosses.
	var count := _focusables.size()
	for i in count:
		var node: Control = _focusables[i]
		var prev_node: Control = _focusables[(i - 1 + count) % count]
		var next_node: Control = _focusables[(i + 1) % count]
		node.set_focus_neighbor(SIDE_TOP, node.get_path_to(prev_node))
		node.set_focus_neighbor(SIDE_BOTTOM, node.get_path_to(next_node))
	var right_chain: Array = []
	if not _network_context:
		for id in _palette_order:
			right_chain.append(_palette_buttons[id])
		right_chain.append(_network_create_button)
		right_chain.append(_network_join_button)
		right_chain.append(_network_port_field)
		if _change_data_dir_button != null and not _change_data_dir_button.disabled:
			right_chain.append(_change_data_dir_button)
		if _reset_button != null:
			right_chain.append(_reset_button)
	var rcount := right_chain.size()
	if rcount > 0:
		for i in rcount:
			var node: Control = right_chain[i]
			var prev_node: Control = right_chain[(i - 1 + rcount) % rcount]
			var next_node: Control = right_chain[(i + 1) % rcount]
			node.set_focus_neighbor(SIDE_TOP, node.get_path_to(prev_node))
			node.set_focus_neighbor(SIDE_BOTTOM, node.get_path_to(next_node))
			node.set_focus_neighbor(SIDE_LEFT, node.get_path_to(_sound_slider))
		for node in _focusables:
			(node as Control).set_focus_neighbor(SIDE_RIGHT, (node as Control).get_path_to(right_chain[0]))


func _on_network_port_changed(text: String) -> void:
	if _network_context:
		return
	var trimmed := text.strip_edges()
	if not trimmed.is_valid_int():
		return
	var port := int(trimmed)
	if port < 1 or port > 65535:
		return
	if app != null:
		if app.has_method("set_network_port"):
			app.set_network_port(port)
		else:
			app.preferences["network_port"] = port


func _on_create_game_pressed() -> void:
	if _network_context:
		return
	if app != null and app.has_method("request_network_create"):
		app.request_network_create()


func _on_join_game_pressed() -> void:
	if _network_context:
		return
	if app != null and app.has_method("request_network_join"):
		app.request_network_join()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		if _data_dir_dialog_open:
			_close_data_dir_dialog(true)
			return
		if _reset_dialog_open:
			_close_reset_dialog(true)
			return
		if app != null:
			app.close_preferences()


func get_sound_slider() -> HSlider:
	return _sound_slider


func get_music_slider() -> HSlider:
	return _music_slider


func get_hud_transparency_slider() -> HSlider:
	return _hud_transparency_slider


func get_timer_toggle() -> CheckButton:
	return _timer_toggle


func get_fullscreen_toggle() -> CheckButton:
	return _fullscreen_toggle


func get_vsync_toggle() -> CheckButton:
	return _vsync_toggle


func get_back_button() -> Button:
	return _back_button


func get_focusables() -> Array:
	return _focusables.duplicate()


func get_palette_label() -> Label:
	return _palette_label


func get_palette_preview() -> TextureRect:
	return _palette_preview


func get_palette_buttons() -> Array:
	var out: Array = []
	for id in _palette_order:
		out.append(_palette_buttons[id])
	return out


func get_palette_ids() -> Array:
	return _palette_order.duplicate()


func get_palette_button(id: String) -> Button:
	return _palette_buttons.get(id, null)


func get_selected_palette() -> String:
	return _selected_palette


func get_network_label() -> Label:
	return _network_label


func get_network_create_button() -> Button:
	return _network_create_button


func get_network_join_button() -> Button:
	return _network_join_button


func get_network_port_field() -> LineEdit:
	return _network_port_field


func get_timer_hint_label() -> Label:
	return _timer_hint_label


func get_locked_hint_label() -> Label:
	return _locked_hint_label


func get_reset_button() -> Button:
	return _reset_button


func is_reset_dialog_open() -> bool:
	return _reset_dialog_open


func get_reset_dialog() -> Control:
	return _reset_dialog


func get_reset_text() -> String:
	return _reset_text.text if _reset_text != null else ""


func get_reset_cancel_button() -> Button:
	return _reset_cancel_button


func get_reset_confirm_button() -> Button:
	return _reset_confirm_button


func _safe_grab_focus(control: Control) -> void:
	if is_instance_valid(control) and control.is_inside_tree():
		control.grab_focus()
