extends SceneTree
## Focused checks for the Stickerbook foundation: palette, contrast, fonts,
## reusable components, generated textures and the 1440x960 screenshot set.

const Kit := preload("res://screens/ui_kit.gd")
const SHOTS := [
	"01_main_menu.png", "02_gameplay_level1.png", "03_gameplay_minimap.png",
	"04_gameplay_score.png", "05_main_menu_continue.png", "06_preferences.png",
	"07_game_over.png", "08_gameplay_level2.png", "09_player_name_dialog.png",
	"10_lobby_named_host.png", "11_lobby_named_guest.png", "12_gameplay_network_guest.png",
	"13_result_network_guest.png", "14_player_name_dialog_error.png", "15_network_join.png",
	"16_network_pause_guest.png", "17_error_overlay.png", "18_save_select.png",
	"19_solo_name_dialog.png", "20_network_pairing_guest.png",
	"21_lobby_host_fruits.png", "22_network_preferences_guest.png",
	"23_settings_reset.png", "24_data_dir_setup.png",
]

class PreviewApp extends RefCounted:
	var catalog = null
	func palette_id() -> String:
		return "orange"
	func open_main_menu() -> void:
		pass

var _passed := 0
var _failed := 0


func _initialize() -> void:
	_run.call_deferred()


func _check(condition: bool, message: String) -> void:
	if condition:
		_passed += 1
	else:
		_failed += 1
		print("FAIL: ", message)


func _channel_linear(value: float) -> float:
	if value <= 0.04045:
		return value / 12.92
	return pow((value + 0.055) / 1.055, 2.4)


func _luminance(color: Color) -> float:
	return 0.2126 * _channel_linear(color.r) + 0.7152 * _channel_linear(color.g) + 0.0722 * _channel_linear(color.b)


func _contrast(a: Color, b: Color) -> float:
	var la := _luminance(a)
	var lb := _luminance(b)
	return (maxf(la, lb) + 0.05) / (minf(la, lb) + 0.05)


func _run() -> void:
	var holder := Control.new()
	holder.size = Vector2(1440, 960)
	root.add_child(holder)
	await process_frame

	# --- variant B tokens -------------------------------------------------
	var tokens := {
		"SKY": ["78d6e6", Kit.SKY], "CARD": ["fff8e7", Kit.CARD],
		"INK": ["16324f", Kit.INK], "CORAL": ["c94032", Kit.CORAL],
		"MINT": ["46b88a", Kit.MINT], "SUN": ["ffc94d", Kit.SUN],
		"VIOLET": ["7656c9", Kit.VIOLET], "VIOLET_LIGHT": ["b8a7e8", Kit.VIOLET_LIGHT],
		"DISABLED_BG": ["c2d0cd", Kit.DISABLED_BG], "DISABLED_INK": ["2b4252", Kit.DISABLED_INK],
	}
	for name in tokens.keys():
		var expected: String = tokens[name][0]
		var actual: Color = tokens[name][1]
		_check(actual.to_html(false).to_lower() == expected, "Stickerbook token %s is #%s" % [name, expected])

	# --- WCAG contrast on the role pairs used by the screens -------------
	var pairs := [
		["navy on card", Kit.INK, Kit.CARD], ["white on coral", Kit.WHITE, Kit.CORAL],
		["navy on mint", Kit.INK, Kit.MINT], ["navy on sun", Kit.INK, Kit.SUN],
		["white on violet", Kit.WHITE, Kit.VIOLET], ["white on danger", Kit.WHITE, Kit.DANGER],
		["navy on violet_light", Kit.INK, Kit.VIOLET_LIGHT],
		["disabled ink on disabled bg", Kit.DISABLED_INK, Kit.DISABLED_BG],
		["soft ink on field", Kit.INK_SOFT, Kit.FIELD], ["error ink on pale coral", Color(0.545098, 0.164706, 0.129412, 1.0), Kit.CORAL_PALE],
	]
	for pair in pairs:
		var ratio := _contrast(pair[1] as Color, pair[2] as Color)
		_check(ratio >= 4.5, "%s contrast is >= 4.5:1 (got %.2f)" % [str(pair[0]), ratio])

	# --- fonts and the shared theme --------------------------------------
	for kind in ["display", "bold", "semi", "regular", "pixel"]:
		_check(Kit.font(kind) != null, "font '%s' loads" % kind)
	var theme := Kit.make_theme({})
	_check(theme.default_font != null and theme.default_font == Kit.font("regular"), "theme default font is Roboto Regular")
	_check(theme.get_icon("grabber", "HSlider") != null, "slider grabber texture is generated")
	_check(theme.get_icon("checked", "CheckButton") != null and theme.get_icon("unchecked", "CheckButton") != null, "switch textures are generated")
	_check(theme.get_stylebox("normal", "LineEdit") != null and theme.get_stylebox("focus", "LineEdit") != null, "input normal/focus styles exist")

	# --- reusable components ---------------------------------------------
	var background := Kit.add_background(holder, {}, "menu")
	await process_frame
	_check(background != null and background.name == "Background", "album background is added and named")
	_check(background.size.is_equal_approx(Vector2(1440, 960)), "album background fills the 1440x960 canvas")
	var button := Kit.make_button("Новая игра", {}, Vector2(360, 64), "primary", "paw")
	holder.add_child(button)
	button.position = Vector2(100, 100)
	await process_frame
	_check(button.text == "Новая игра" and button.size == Vector2(360, 64), "sticker primary button keeps text and geometry")
	_check(str(button.get("glyph_kind")) == "paw", "button carries a procedurally drawn glyph")
	_check(button.get_node_or_null("StickerFocusRing") != null, "button has a separate double focus ring")
	button.grab_focus()
	await process_frame
	var ring = button.get_node_or_null("StickerFocusRing")
	_check(ring != null and ring.visible, "focus ring becomes visible when the button is focused")
	var badge := Kit.make_badge("Стикербук Сони", "sun", "sparkle")
	holder.add_child(badge)
	await process_frame
	var badge_label = badge.find_child("BadgeLabel", true, false)
	_check(badge_label is Label and (badge_label as Label).text == "Стикербук Сони", "badge exposes its text label")
	_check(badge.find_child("PillRow", true, false) != null, "badge contains a glyph + label row")

	# --- real content: six palettes and WAV aliases ----------------------
	var catalog = load("res://app/content_catalog.gd").new()
	var gameplay: Dictionary = catalog.load_gameplay()
	_check(Kit.palette_entries(gameplay).size() == 6, "content still exposes six cat palettes")
	for entry in Kit.palette_entries(gameplay):
		var id := str(entry.get("id", ""))
		_check(Kit.palette_swatch(gameplay, id, 24) != null, "swatch texture exists for palette %s" % id)
		_check(Kit.cat_sticker_texture(gameplay, id, "idle0") != null, "hero cat sticker exists for palette %s" % id)

	# --- four-player coop result fits its card and keeps local marker ------
	var fake_app := PreviewApp.new()
	fake_app.catalog = catalog
	var coop_screen = load("res://screens/result_screen.gd").new()
	coop_screen.app = fake_app
	coop_screen.configure_coop("Ура! Все приключения пройдены!", "", [
		{"player_id": 1, "label": "Хозяйка Соня", "color": "orange", "score": 400, "status": "в игре"},
		{"player_id": 2, "label": "Аня", "color": "blue", "score": 250, "status": "в игре"},
		{"player_id": 3, "label": "Максим-Путешественник", "color": "green", "score": 150, "status": "выбыл"},
		{"player_id": 4, "label": "Гость 4", "color": "violet", "score": 50, "status": "отключился"},
	], 2)
	holder.add_child(coop_screen)
	coop_screen.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	await process_frame
	await process_frame
	var coop_card = coop_screen.get_node_or_null("ResultCard") as Control
	var card_rect: Rect2 = coop_card.get_global_rect() if coop_card != null else Rect2()
	_check(card_rect.position.y >= 0.0 and card_rect.end.y <= 960.0, "four-player result card fits the 960 px canvas")
	_check(coop_card != null and coop_card.get_child_count() > 0 and coop_card.size.y <= 760.0, "four-player result card keeps its compact height")
	var coop_rows: Array = coop_screen.get_coop_rows()
	_check(coop_rows.size() == 4 and str(coop_rows[1]).begins_with("▶ "), "coop result rows keep four entries and the local marker")
	holder.remove_child(coop_screen)
	coop_screen.queue_free()
	await process_frame

	# --- reference screenshots stay 1440x960 ------------------------------
	var shots_dir := ProjectSettings.globalize_path("res://").path_join("../docs/screenshots").simplify_path()
	for file_name in SHOTS:
		var path := shots_dir.path_join(file_name)
		var img := Image.load_from_file(path)
		_check(img != null and img.get_size() == Vector2i(1440, 960), "reference screenshot %s is a 1440x960 PNG" % file_name)

	print("=== UI kit checks: %d passed, %d failed ===" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)
