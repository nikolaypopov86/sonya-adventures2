extends PanelContainer
## Opaque sticker-card surface with a rounded navy border and a hard,
## unblurred block shadow. It doubles as the container for its children.

const INK := Color(0.086275, 0.196078, 0.309804, 1.0)
const CARD := Color(1.0, 0.972549, 0.905882, 1.0)

var fill_color := CARD
var border_color := INK
var border_width := 4
var corner_radius := 26
var shadow_color := Color(0.086275, 0.196078, 0.309804, 0.28)
var shadow_offset := Vector2(7.0, 7.0)
var draw_shadow := true


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	resized.connect(queue_redraw)


func configure(
		p_fill: Color = CARD,
		p_border: Color = INK,
		p_border_width: int = 4,
		p_corner_radius: int = 26,
		p_padding_h: float = 24.0,
		p_padding_v: float = 20.0,
		p_shadow: Vector2 = Vector2(7.0, 7.0),
		p_shadow_color: Color = Color(0.086275, 0.196078, 0.309804, 0.28)
) -> void:
	fill_color = p_fill
	border_color = p_border
	border_width = p_border_width
	corner_radius = p_corner_radius
	shadow_offset = p_shadow
	shadow_color = p_shadow_color
	draw_shadow = p_shadow != Vector2.ZERO
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var layout := StyleBoxEmpty.new()
	layout.content_margin_left = p_padding_h
	layout.content_margin_right = p_padding_h
	layout.content_margin_top = p_padding_v
	layout.content_margin_bottom = p_padding_v
	add_theme_stylebox_override("panel", layout)
	queue_redraw()


func set_fill(color: Color) -> void:
	fill_color = color
	queue_redraw()


func _draw() -> void:
	if draw_shadow:
		var shadow := StyleBoxFlat.new()
		shadow.bg_color = shadow_color
		shadow.set_border_width_all(0)
		shadow.set_corner_radius_all(corner_radius)
		draw_style_box(shadow, Rect2(shadow_offset, size))
	var body := StyleBoxFlat.new()
	body.bg_color = fill_color
	body.border_color = border_color
	body.set_border_width_all(border_width)
	body.set_corner_radius_all(corner_radius)
	draw_style_box(body, Rect2(Vector2.ZERO, size))
