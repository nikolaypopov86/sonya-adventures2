extends Control
## Double focus ring: a warm sun ring plus a dark navy outer ring. It is drawn
## as an overlay child so it never shifts layout and works over any material.

const INK := Color(0.086275, 0.196078, 0.309804, 1.0)
const SUN := Color(1.0, 0.788235, 0.301961, 1.0)

var _target: Control = null


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_target = get_parent() as Control
	visible = false
	if _target != null:
		_target.focus_entered.connect(_refresh)
		_target.focus_exited.connect(_refresh)
		_target.resized.connect(queue_redraw)


func _refresh() -> void:
	visible = _target != null and _target.has_focus()
	queue_redraw()


func _draw() -> void:
	if _target == null or not _target.has_focus():
		return
	var outer := StyleBoxFlat.new()
	outer.bg_color = Color(0, 0, 0, 0)
	outer.border_color = INK
	outer.set_border_width_all(3)
	outer.set_corner_radius_all(22)
	draw_style_box(outer, Rect2(-8.0, -8.0, size.x + 16.0, size.y + 16.0))
	var inner := StyleBoxFlat.new()
	inner.bg_color = Color(0, 0, 0, 0)
	inner.border_color = SUN
	inner.set_border_width_all(3)
	inner.set_corner_radius_all(18)
	draw_style_box(inner, Rect2(-3.0, -3.0, size.x + 6.0, size.y + 6.0))
