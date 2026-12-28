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
	call_deferred("_safe_grab_focus", _menu_button)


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
