extends SceneTree
## Travel Diary UI-system checks (owner: godot-ui).
##
## Run:
##   godot --headless --path godot --script res://tests/run_ui_checks.gd
##
## Covers the shared design system rather than individual screen flows:
## WCAG contrast pairs, typography roles, action hierarchy, focus ring,
## card/badge/banner anatomy and the main-menu composition.

const UiKit := preload("res://screens/ui_kit.gd")

var _passed := 0
var _failed := 0
var _fail_messages: Array = []


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	await process_frame
	_test_contrast()
	_test_typography()
	_test_buttons()
	_test_surfaces()
	await _test_main_menu_composition()
	_finish()


func _finish() -> void:
	print("")
	print("=== UI checks: %d passed, %d failed ===" % [_passed, _failed])
	for message in _fail_messages:
		print("  FAILED: " + str(message))
	quit(1 if _failed > 0 else 0)


func _check(condition: bool, message: String) -> void:
	if condition:
		_passed += 1
		print("PASS: " + message)
	else:
		_failed += 1
		_fail_messages.append(message)
		print("FAIL: " + message)


func _contrast_pair(label: String, fg: Color, bg: Color, minimum: float) -> void:
	var ratio := UiKit.contrast_ratio(fg, bg)
	_check(ratio >= minimum, "%s contrast %.2f:1 >= %.1f:1" % [label, ratio, minimum])


func _blend(top: Color, bottom: Color) -> Color:
	var a := top.a
	return Color(top.r * a + bottom.r * (1.0 - a), top.g * a + bottom.g * (1.0 - a),
		top.b * a + bottom.b * (1.0 - a), 1.0)


func _test_contrast() -> void:
	# Paper and ink (normal text threshold 4.5:1).
	_contrast_pair("ink on paper", UiKit.INK, UiKit.PAPER, 4.5)
	_contrast_pair("ink on card", UiKit.INK, UiKit.CARD, 4.5)
	_contrast_pair("muted on paper", UiKit.MUTED, UiKit.PAPER, 4.5)
	_contrast_pair("muted on card", UiKit.MUTED, UiKit.CARD, 4.5)
	_contrast_pair("muted on field", UiKit.MUTED, UiKit.FIELD, 4.5)
	_contrast_pair("secondary caption on paper", UiKit.SECONDARY, UiKit.PAPER, 4.5)
	# Action fills with warm-white ink.
	_contrast_pair("on-accent on primary", UiKit.ON_ACCENT, UiKit.PRIMARY, 4.5)
	_contrast_pair("on-accent on primary hover", UiKit.ON_ACCENT, UiKit.PRIMARY_HOVER, 4.5)
	_contrast_pair("on-accent on secondary", UiKit.ON_ACCENT, UiKit.SECONDARY, 4.5)
	_contrast_pair("on-accent on danger", UiKit.ON_ACCENT, UiKit.DANGER, 4.5)
	_contrast_pair("ink on gold", UiKit.INK, UiKit.GOLD, 4.5)
	# Disabled state stays readable without relying on colour alone.
	_contrast_pair("disabled ink on disabled fill", UiKit.DISABLED_INK, UiKit.DISABLED_BG, 4.5)
	# Status banners.
	_contrast_pair("error ink on error banner", UiKit.ERROR_INK, UiKit.ERROR_BG, 4.5)
	_contrast_pair("ink on info banner", UiKit.INK, UiKit.INFO_BG, 4.5)
	_contrast_pair("ink on warning banner", UiKit.INK, UiKit.WARNING_BG, 4.5)
	_contrast_pair("ink on success banner", UiKit.INK, UiKit.SUCCESS_BG, 4.5)
	# HUD ink is checked over the 86 % dark glass composited onto the brightest
	# possible game background (white), not only against an opaque swatch.
	_check(UiKit.HUD_SURFACE.a >= 0.8, "HUD plate is at least 80 % opaque")
	var hud_on_white := _blend(UiKit.HUD_SURFACE, Color.WHITE)
	var hud_on_paper := _blend(UiKit.HUD_SURFACE, UiKit.PAPER)
	_contrast_pair("HUD ink on glass over white", UiKit.HUD_INK, hud_on_white, 4.5)
	_contrast_pair("HUD ink on glass over paper", UiKit.HUD_INK, hud_on_paper, 4.5)
	# Focus ring uses an outer ink ring for shape contrast plus the gold inner.
	_contrast_pair("ink focus ring on paper", UiKit.LINE, UiKit.PAPER, 3.0)
	_contrast_pair("ink focus ring on card", UiKit.LINE, UiKit.CARD, 3.0)


func _test_typography() -> void:
	var display := UiKit.make_text("Соня", "display")
	var body := UiKit.make_text("Текст", "body")
	var label := UiKit.make_text("Кнопка", "label")
	var h2 := UiKit.make_text("Заголовок", "h2")
	var caption := UiKit.make_text("Подсказка", "caption")
	var hud := UiKit.make_text("Score: 1", "hud")
	_check(display.get_theme_font("font").resource_path == UiKit.FONT_DISPLAY
		and display.get_theme_font_size("font_size") == UiKit.DISPLAY_SIZE,
		"display role uses PixelOperator8-Bold at the display size")
	_check(body.get_theme_font("font").resource_path == UiKit.FONT_REGULAR
		and body.get_theme_font_size("font_size") == UiKit.BODY_SIZE,
		"body role uses Roboto-Regular")
	_check(label.get_theme_font("font").resource_path == UiKit.FONT_SEMIBOLD
		and label.get_theme_font_size("font_size") == UiKit.LABEL_SIZE,
		"UI label role uses Roboto-SemiBold")
	_check(h2.get_theme_font("font").resource_path == UiKit.FONT_BOLD
		and h2.get_theme_font_size("font_size") == UiKit.H2_SIZE,
		"card heading role uses Roboto-Bold")
	_check(caption.get_theme_font_size("font_size") == UiKit.CAPTION_SIZE,
		"caption role uses the 18 px caption size")
	_check(hud.get_theme_font("font").resource_path == UiKit.HUD_FONT
		and hud.get_theme_font_size("font_size") == UiKit.HUD_SIZE,
		"HUD role uses pixel bold at 20 px")
	_check(display.get_theme_color("font_color") == UiKit.INK
		and body.get_theme_color("font_color") == UiKit.INK,
		"paper labels default to dark ink")
	for node in [display, body, label, h2, caption, hud]:
		node.free()


func _test_buttons() -> void:
	var size := Vector2(320.0, 60.0)
	var primary := UiKit.make_button("Начать игру", {}, size, "primary")
	var secondary := UiKit.make_button("Назад", {}, size, "secondary")
	var danger := UiKit.make_button("Покинуть игру", {}, size, "danger")
	var quiet := UiKit.make_button("Выход", {}, size, "quiet")
	var primary_normal := primary.get_theme_stylebox("normal") as StyleBoxFlat
	var primary_hover := primary.get_theme_stylebox("hover") as StyleBoxFlat
	var primary_pressed := primary.get_theme_stylebox("pressed") as StyleBoxFlat
	var secondary_normal := secondary.get_theme_stylebox("normal") as StyleBoxFlat
	var secondary_hover := secondary.get_theme_stylebox("hover") as StyleBoxFlat
	var danger_normal := danger.get_theme_stylebox("normal") as StyleBoxFlat
	var quiet_normal := quiet.get_theme_stylebox("normal") as StyleBoxFlat
	var disabled := secondary.get_theme_stylebox("disabled") as StyleBoxFlat
	_check(primary_normal.bg_color == UiKit.PRIMARY and primary_normal.border_width_bottom == 3
		and primary.get_theme_color("font_color") == UiKit.ON_ACCENT,
		"primary button is terracotta with a darker bottom edge and light ink")
	_check(primary_hover.bg_color == UiKit.PRIMARY_HOVER and primary_pressed.bg_color == UiKit.PRIMARY_PRESSED,
		"primary button has distinct hover and pressed fills")
	_check(secondary_normal.bg_color == UiKit.FIELD and secondary_hover.bg_color == UiKit.GOLD
		and secondary.get_theme_color("font_color") == UiKit.INK,
		"secondary button is light paper and turns gold on hover")
	_check(danger_normal.bg_color == UiKit.DANGER and danger.get_theme_color("font_color") == UiKit.ON_ACCENT,
		"danger button uses the deep red role")
	_check(quiet_normal.bg_color.a == 0.0 and quiet.get_theme_color("font_color") == UiKit.INK,
		"quiet action has no fill")
	_check(disabled.bg_color == UiKit.DISABLED_BG
		and secondary.get_theme_color("font_disabled_color") == UiKit.DISABLED_INK,
		"disabled buttons use the readable muted pair")
	var focus := primary.get_theme_stylebox("focus") as StyleBoxFlat
	_check(focus != null and not focus.draw_center and focus.border_color == UiKit.GOLD
		and focus.border_width_left == 2 and focus.shadow_color == UiKit.LINE
		and focus.shadow_size >= 2,
		"focus is a double ring: gold inner border plus ink outer ring")
	_check(focus.expand_margin_left >= 3.0 and focus.expand_margin_top >= 3.0,
		"focus ring expands outside the control without shifting layout")
	for node in [primary, secondary, danger, quiet]:
		node.free()


func _test_surfaces() -> void:
	var card := UiKit.make_card(28.0)
	var card_style := card.get_theme_stylebox("panel") as StyleBoxFlat
	_check(card_style.bg_color == UiKit.CARD and card_style.border_color == UiKit.LINE
		and card_style.border_width_left == 2 and card_style.corner_radius_top_left == UiKit.RADIUS_CARD
		and card_style.shadow_offset.y == 3.0,
		"card = paper fill, 2 px ink border, 12 px radius and hard 3 px underline")
	card.free()

	var success := UiKit.make_badge("Готов", "success")
	var success_style := success.get_theme_stylebox("panel") as StyleBoxFlat
	var success_label := success.get_node("BadgeLabel") as Label
	_check(success_style.bg_color == UiKit.SUCCESS
		and success_label.get_theme_color("font_color") == UiKit.ON_ACCENT
		and success_label.text == "Готов",
		"success badge pairs a coloured surface with explicit text")
	success.free()

	var warning := UiKit.make_badge("Не готов", "muted")
	var warning_label := warning.get_node("BadgeLabel") as Label
	_check(warning_label.text == "Не готов" and warning_label.get_theme_color("font_color") == UiKit.DISABLED_INK,
		"muted badge keeps state in text as well as tone")
	warning.free()

	for tone in ["info", "success", "warning", "error"]:
		var banner := UiKit.make_banner("Проверка состояния", tone)
		var banner_label := banner.get_node("Content/Message") as Label
		var icon := banner.get_node("Content/Icon") as Label
		_check(banner_label.text == "Проверка состояния" and icon.text == UiKit.banner_icon(tone)
			and banner_label.get_theme_color("font_color") == UiKit.banner_text_color(tone),
			"%s banner carries text, icon and the matching ink role" % tone)
		banner.free()

	var theme := UiKit.make_theme({})
	var line_style := theme.get_stylebox("normal", "LineEdit") as StyleBoxFlat
	_check(line_style.bg_color == UiKit.FIELD and line_style.corner_radius_top_left == UiKit.RADIUS_CONTROL
		and line_style.border_width_left == 2,
		"text field uses the light inset surface with a 2 px border")
	_check(theme.get_icon("checked", "CheckButton") != null
		and theme.get_icon("unchecked", "CheckButton") != null
		and theme.get_icon("grabber", "HSlider") != null,
		"custom switch and slider art are installed in the shared theme")
	var toggle_focus := theme.get_stylebox("focus", "CheckButton") as StyleBoxFlat
	_check(toggle_focus != null and toggle_focus.corner_radius_top_left == 24 \
		and toggle_focus.corner_radius_top_right == 24 \
		and toggle_focus.corner_radius_bottom_left == 24 \
		and toggle_focus.corner_radius_bottom_right == 24 \
		and toggle_focus.expand_margin_left == 0.0 and toggle_focus.expand_margin_top == 0.0 \
		and toggle_focus.border_color == UiKit.GOLD and toggle_focus.shadow_color == UiKit.LINE,
		"toggle focus is a double-ring capsule, not a square frame around the switch")
	var switch_image: Image = (theme.get_icon("unchecked", "CheckButton") as Texture2D).get_image()
	_check(switch_image != null and switch_image.get_pixel(0, 0).a < 0.02 \
		and switch_image.get_pixel(1, 1).a < 0.02 \
		and switch_image.get_pixel(28, 16).a > 0.99,
		"switch icon has transparent rounded corners and a solid capsule body")
	var swatch_image: Image = UiKit.make_swatch_texture(Color("3e7bd6"), 18).get_image()
	_check(swatch_image != null and swatch_image.get_pixel(0, 0).a < 0.02 \
		and swatch_image.get_pixel(1, 1).a < 0.02 \
		and swatch_image.get_pixel(9, 9).a > 0.99,
		"palette swatch is a round color dot with no square backing")
	var toggle_off := UiKit.make_toggle(false)
	var toggle_on := UiKit.make_toggle(true)
	_check(toggle_off.button_pressed == false and toggle_on.button_pressed == true
		and toggle_off.focus_mode == Control.FOCUS_ALL,
		"toggles expose a real pressed state and keyboard focus")
	toggle_off.free()
	toggle_on.free()

	var slider := UiKit.make_slider()
	_check(slider.min_value == 0.0 and slider.max_value == 1.0 and is_equal_approx(slider.step, 0.1)
		and slider.custom_minimum_size.y >= 32.0,
		"slider keeps the 0..1 model with a 0.1 step and a 44 px-friendly hit area")
	slider.free()


func _test_main_menu_composition() -> void:
	var scene: PackedScene = load("res://main.tscn")
	var app = scene.instantiate()
	root.add_child(app)
	await process_frame
	await process_frame
	var menu = app.get_current_screen()
	var buttons: Array = menu.get_buttons() if menu != null and menu.has_method("get_buttons") else []
	_check(buttons.size() == 3, "main menu still offers exactly the three game actions")
	if buttons.size() == 3:
		var first_bg := (buttons[0].get_theme_stylebox("normal") as StyleBoxFlat).bg_color
		var second_bg := (buttons[1].get_theme_stylebox("normal") as StyleBoxFlat).bg_color
		var last_bg := (buttons[2].get_theme_stylebox("normal") as StyleBoxFlat).bg_color
		_check(first_bg == UiKit.PRIMARY and second_bg == UiKit.FIELD and last_bg.a == 0.0,
			"main menu has exactly one primary action; settings is secondary and exit is quiet")
		_check(buttons[0].global_position.x > 900.0,
			"menu action card sits on the right of the diary spread")
	var background = menu.get_node_or_null("Background") if menu != null else null
	_check(background != null and background.get("paper_color") == UiKit.PAPER
		and background.get_script() != null,
		"main menu uses the drawn paper backdrop instead of a flat sky fill")
	var polaroid = menu.get_node_or_null("Polaroid") if menu != null else null
	var portrait = polaroid.find_child("SonyaPortrait", true, false) if polaroid != null else null
	_check(polaroid != null and portrait is TextureRect and (portrait as TextureRect).texture != null,
		"main menu shows Sonya's portrait inside a polaroid frame")
	app.queue_free()
	await process_frame
	await process_frame
