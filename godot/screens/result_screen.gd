extends Control
## Result screen shown for game over and victory.

const UiKit := preload("res://screens/ui_kit.gd")

const LOGICAL_WIDTH := 1440.0
const BUTTON_SIZE := Vector2(360, 64)
## Heading baseline: Arcade y = height * 2/3 from the bottom -> 960 - 640 = 320.
const HEADING_CENTER_Y := 320.0
const REASON_CENTER_Y := 400.0
const SCORE_CENTER_Y := 524.0
const BUTTON_CENTER_Y := 606.0

var app = null
var heading: String = ""
var reason: String = ""
var score: int = 0

var _heading_label: Label = null
var _reason_label: Label = null
var _score_label: Label = null
var _menu_button: Button = null

# Cooperative result table (LAN): all players that started the match, sorted
# by score; solo configure() keeps the single "Ваш результат" view unchanged.
var _coop_mode := false
var _coop_players: Array = []
var _coop_local_id := 0
var _coop_box: VBoxContainer = null
var _coop_labels: Array = []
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


func _build() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	var gameplay: Dictionary = app.catalog.load_gameplay() if app != null else {}
	theme = UiKit.make_theme(gameplay)
	UiKit.add_background(self, gameplay)

	_heading_label = UiKit.make_label(heading, UiKit.TITLE_FONT_SIZE)
	_heading_label.name = "Heading"
	_heading_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_heading_label.position = Vector2(40, HEADING_CENTER_Y - 40.0)
	_heading_label.size = Vector2(LOGICAL_WIDTH - 80.0, 80)
	add_child(_heading_label)

	_reason_label = UiKit.make_label(reason, 28)
	_reason_label.name = "Reason"
	_reason_label.position = Vector2(0, REASON_CENTER_Y - 20.0)
	_reason_label.size = Vector2(LOGICAL_WIDTH, 40)
	_reason_label.visible = reason != ""
	add_child(_reason_label)

	_score_label = UiKit.make_label("Ваш результат: %d" % score, UiKit.TITLE_FONT_SIZE)
	_score_label.name = "Score"
	_score_label.position = Vector2(0, SCORE_CENTER_Y - 30.0)
	_score_label.size = Vector2(LOGICAL_WIDTH, 60)
	add_child(_score_label)

	_menu_button = UiKit.make_button("В меню", gameplay, BUTTON_SIZE)
	_menu_button.name = "MenuButton"
	_menu_button.position = Vector2((LOGICAL_WIDTH - BUTTON_SIZE.x) / 2.0, BUTTON_CENTER_Y - BUTTON_SIZE.y / 2.0)
	_menu_button.size = BUTTON_SIZE
	_menu_button.pressed.connect(_on_menu_pressed)
	add_child(_menu_button)
	if _coop_mode:
		_build_coop_table(gameplay)
		_menu_button.position = Vector2((LOGICAL_WIDTH - BUTTON_SIZE.x) / 2.0, 800.0)
	call_deferred("_safe_grab_focus", _menu_button)


func _load_palette_titles(gameplay: Dictionary) -> void:
	var pl = gameplay.get("player", {})
	if typeof(pl) != TYPE_DICTIONARY:
		return
	var palettes = pl.get("palettes", [])
	if typeof(palettes) != TYPE_ARRAY:
		return
	for entry in palettes:
		if typeof(entry) == TYPE_DICTIONARY:
			_palette_titles[str(entry.get("id", ""))] = str(entry.get("title", entry.get("id", "")))


func _build_coop_table(gameplay: Dictionary) -> void:
	_load_palette_titles(gameplay)
	if _score_label != null:
		_score_label.visible = false
	_coop_box = VBoxContainer.new()
	_coop_box.name = "CoopTable"
	_coop_box.position = Vector2(220.0, SCORE_CENTER_Y - 90.0)
	_coop_box.size = Vector2(1000.0, 360.0)
	_coop_box.add_theme_constant_override("separation", 8)
	add_child(_coop_box)
	var header := UiKit.make_label("Цвет  —  Игрок  —  Очки  —  Статус", 24)
	header.name = "CoopHeader"
	header.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_coop_box.add_child(header)
	_fill_coop_table()


func _fill_coop_table() -> void:
	if _coop_box == null or not is_instance_valid(_coop_box):
		return
	for label in _coop_labels:
		if is_instance_valid(label):
			label.queue_free()
	_coop_labels.clear()
	for p in _coop_players:
		var pid := int(p.get("player_id", p.get("id", 0)))
		var color_id := str(p.get("color", ""))
		var color_title := str(_palette_titles.get(color_id, color_id))
		var status := str(p.get("status", ""))
		if status == "":
			status = "выбыл" if bool(p.get("eliminated", false)) else "в игре"
		var marker := "▶ " if pid == _coop_local_id else "  "
		var text := "%s%s  —  %s  —  %d  —  %s" % [
			marker, color_title, str(p.get("label", "Игрок %d" % pid)),
			int(p.get("score", 0)), status,
		]
		var label := UiKit.make_label(text, 26)
		label.name = "CoopRow_%d" % pid
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
		_coop_box.add_child(label)
		_coop_labels.append(label)


func get_coop_rows() -> Array:
	var out: Array = []
	for label in _coop_labels:
		if is_instance_valid(label):
			out.append((label as Label).text)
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
