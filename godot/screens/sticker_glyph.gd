extends Control
## Small hand-drawn "pixel sticker" pictograms used across the Stickerbook UI.
## Everything is painted procedurally on a 32x32 grid, so the UI adds no
## external art files and remains crisp at every logical size.

var kind := "paw"
var tint := Color(0.086275, 0.196078, 0.309804, 1.0)
var glyph_size := 28.0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	resized.connect(queue_redraw)


func configure(p_kind: String, p_tint: Color, p_size: float = 28.0) -> void:
	kind = p_kind
	tint = p_tint
	glyph_size = p_size
	custom_minimum_size = Vector2(p_size, p_size)
	size = Vector2(p_size, p_size)
	queue_redraw()


func _draw() -> void:
	draw_glyph(self, kind, Rect2(Vector2.ZERO, size), tint)


static func draw_glyph(canvas: CanvasItem, p_kind: String, rect: Rect2, p_tint: Color) -> void:
	var factor: float = minf(rect.size.x, rect.size.y) / 32.0
	if factor <= 0.0:
		return
	var offset: Vector2 = rect.position + (rect.size - Vector2(32.0, 32.0) * factor) * 0.5
	canvas.draw_set_transform(offset, 0.0, Vector2(factor, factor))
	_paint(canvas, p_kind, p_tint)
	canvas.draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


static func _star_points(outer: float, inner: float, count: int = 5) -> PackedVector2Array:
	var points := PackedVector2Array()
	for i in count * 2:
		var angle := -PI / 2.0 + float(i) * PI / float(count)
		var radius := outer if i % 2 == 0 else inner
		points.append(Vector2(16.0 + cos(angle) * radius, 16.0 + sin(angle) * radius))
	return points


static func _closed(points: PackedVector2Array) -> PackedVector2Array:
	var out := PackedVector2Array(points)
	if not out.is_empty():
		out.append(out[0])
	return out


static func _paint(canvas: CanvasItem, kind: String, col: Color) -> void:
	match kind:
		"paw":
			canvas.draw_circle(Vector2(16.0, 21.5), 8.2, col)
			canvas.draw_circle(Vector2(6.5, 13.0), 4.2, col)
			canvas.draw_circle(Vector2(12.4, 7.6), 4.5, col)
			canvas.draw_circle(Vector2(19.6, 7.6), 4.5, col)
			canvas.draw_circle(Vector2(25.5, 13.0), 4.2, col)
		"star":
			canvas.draw_colored_polygon(_star_points(14.0, 6.5), col)
		"sparkle":
			canvas.draw_colored_polygon(PackedVector2Array([
				Vector2(16, 1), Vector2(19.5, 12.5), Vector2(31, 16), Vector2(19.5, 19.5),
				Vector2(16, 31), Vector2(12.5, 19.5), Vector2(1, 16), Vector2(12.5, 12.5),
			]), col)
		"heart":
			canvas.draw_circle(Vector2(10.0, 11.0), 7.2, col)
			canvas.draw_circle(Vector2(22.0, 11.0), 7.2, col)
			canvas.draw_colored_polygon(PackedVector2Array([
				Vector2(3.4, 14.0), Vector2(28.6, 14.0), Vector2(16.0, 29.0),
			]), col)
		"sun":
			canvas.draw_circle(Vector2(16.0, 16.0), 7.6, col)
			for i in 8:
				var angle := float(i) * PI / 4.0
				var dir := Vector2(cos(angle), sin(angle))
				canvas.draw_line(Vector2(16, 16) + dir * 11.5, Vector2(16, 16) + dir * 15.0, col, 3.0)
		"cloud":
			canvas.draw_circle(Vector2(10.0, 19.5), 6.5, col)
			canvas.draw_circle(Vector2(18.0, 15.0), 8.5, col)
			canvas.draw_circle(Vector2(25.0, 20.0), 6.0, col)
			canvas.draw_rect(Rect2(6.0, 20.0, 23.0, 7.0), col)
		"play":
			canvas.draw_colored_polygon(PackedVector2Array([
				Vector2(9.5, 4.5), Vector2(27.0, 16.0), Vector2(9.5, 27.5),
			]), col)
		"pause":
			canvas.draw_rect(Rect2(7.0, 5.0, 6.5, 22.0), col)
			canvas.draw_rect(Rect2(18.5, 5.0, 6.5, 22.0), col)
		"exit":
			canvas.draw_rect(Rect2(4.0, 4.0, 13.0, 24.0), col, false, 3.0)
			canvas.draw_line(Vector2(15.0, 16.0), Vector2(29.0, 16.0), col, 3.2)
			canvas.draw_polyline(PackedVector2Array([
				Vector2(24.0, 10.0), Vector2(30.0, 16.0), Vector2(24.0, 22.0),
			]), col, 3.2)
		"sound":
			canvas.draw_colored_polygon(PackedVector2Array([
				Vector2(3.0, 12.0), Vector2(9.0, 12.0), Vector2(17.0, 5.5),
				Vector2(17.0, 26.5), Vector2(9.0, 20.0), Vector2(3.0, 20.0),
			]), col)
			canvas.draw_arc(Vector2(18.0, 16.0), 5.5, -0.85, 0.85, 12, col, 2.6)
			canvas.draw_arc(Vector2(18.0, 16.0), 10.5, -0.85, 0.85, 16, col, 2.6)
		"music":
			canvas.draw_circle(Vector2(10.0, 24.0), 4.4, col)
			canvas.draw_circle(Vector2(23.0, 21.0), 4.4, col)
			canvas.draw_line(Vector2(14.0, 24.0), Vector2(14.0, 7.0), col, 3.0)
			canvas.draw_line(Vector2(27.0, 21.0), Vector2(27.0, 5.0), col, 3.0)
			canvas.draw_line(Vector2(14.0, 7.0), Vector2(27.0, 5.0), col, 4.5)
		"timer":
			canvas.draw_arc(Vector2(16.0, 17.5), 10.5, 0.0, TAU, 28, col, 3.0)
			canvas.draw_rect(Rect2(12.5, 2.5, 7.0, 4.0), col)
			canvas.draw_line(Vector2(16.0, 17.5), Vector2(16.0, 11.0), col, 3.0)
			canvas.draw_line(Vector2(16.0, 17.5), Vector2(21.0, 20.5), col, 3.0)
			canvas.draw_line(Vector2(24.5, 6.0), Vector2(27.5, 9.0), col, 3.0)
		"screen":
			canvas.draw_rect(Rect2(3.0, 4.0, 26.0, 19.0), col, false, 3.0)
			canvas.draw_rect(Rect2(13.0, 23.0, 6.0, 4.0), col)
			canvas.draw_line(Vector2(8.0, 28.0), Vector2(24.0, 28.0), col, 3.0)
		"vsync":
			canvas.draw_arc(Vector2(16.0, 16.0), 10.0, -2.55, 0.15, 14, col, 3.0)
			canvas.draw_arc(Vector2(16.0, 16.0), 10.0, 0.59, 3.29, 14, col, 3.0)
			canvas.draw_colored_polygon(PackedVector2Array([
				Vector2(18.5, 3.5), Vector2(25.5, 8.0), Vector2(18.0, 11.5),
			]), col)
			canvas.draw_colored_polygon(PackedVector2Array([
				Vector2(13.5, 28.5), Vector2(6.5, 24.0), Vector2(14.0, 20.5),
			]), col)
		"users":
			canvas.draw_circle(Vector2(10.5, 10.0), 4.5, col)
			canvas.draw_circle(Vector2(22.0, 11.5), 4.0, col)
			canvas.draw_circle(Vector2(16.0, 22.5), 7.5, col)
			canvas.draw_circle(Vector2(25.0, 23.0), 5.5, col)
			canvas.draw_rect(Rect2(7.0, 23.0, 16.0, 6.0), col)
		"network":
			canvas.draw_arc(Vector2(16.0, 25.0), 8.0, -2.35, -0.79, 14, col, 3.0)
			canvas.draw_arc(Vector2(16.0, 25.0), 15.0, -2.35, -0.79, 20, col, 3.0)
			canvas.draw_circle(Vector2(16.0, 25.0), 2.7, col)
		"lock":
			canvas.draw_rect(Rect2(6.5, 14.0, 19.0, 14.0), col)
			canvas.draw_arc(Vector2(16.0, 14.0), 6.5, PI, TAU, 16, col, 3.2)
			canvas.draw_rect(Rect2(8.0, 12.5, 3.5, 4.0), col)
			canvas.draw_rect(Rect2(20.5, 12.5, 3.5, 4.0), col)
		"crown":
			canvas.draw_colored_polygon(PackedVector2Array([
				Vector2(4.0, 25.0), Vector2(2.0, 9.0), Vector2(10.5, 16.0),
				Vector2(16.0, 4.0), Vector2(21.5, 16.0), Vector2(30.0, 9.0), Vector2(28.0, 25.0),
			]), col)
			canvas.draw_rect(Rect2(4.0, 24.0, 24.0, 4.0), col)
		"check":
			canvas.draw_polyline(PackedVector2Array([
				Vector2(5.0, 16.5), Vector2(12.5, 24.5), Vector2(27.5, 7.5),
			]), col, 4.2)
		"reset":
			canvas.draw_arc(Vector2(16.0, 16.0), 9.5, -0.55, PI * 1.45, 22, col, 3.2)
			canvas.draw_polyline(PackedVector2Array([
				Vector2(20.5, 4.0), Vector2(24.5, 11.0), Vector2(16.8, 10.3),
			]), col, 3.2)
		"warning":
			canvas.draw_arc(Vector2(16.0, 16.0), 13.0, 0.0, TAU, 28, col, 3.0)
			canvas.draw_line(Vector2(16.0, 8.0), Vector2(16.0, 18.0), col, 3.6)
			canvas.draw_circle(Vector2(16.0, 23.0), 2.2, col)
		"info":
			canvas.draw_arc(Vector2(16.0, 16.0), 13.0, 0.0, TAU, 28, col, 3.0)
			canvas.draw_circle(Vector2(16.0, 8.5), 2.2, col)
			canvas.draw_line(Vector2(16.0, 13.5), Vector2(16.0, 23.5), col, 3.6)
		"close":
			canvas.draw_line(Vector2(7.0, 7.0), Vector2(25.0, 25.0), col, 4.0)
			canvas.draw_line(Vector2(25.0, 7.0), Vector2(7.0, 25.0), col, 4.0)
		"back":
			canvas.draw_polyline(PackedVector2Array([
				Vector2(20.0, 5.0), Vector2(9.0, 16.0), Vector2(20.0, 27.0),
			]), col, 4.0)
		"arrow_right":
			canvas.draw_line(Vector2(4.0, 16.0), Vector2(27.0, 16.0), col, 3.6)
			canvas.draw_polyline(PackedVector2Array([
				Vector2(20.0, 8.0), Vector2(28.0, 16.0), Vector2(20.0, 24.0),
			]), col, 3.6)
		"edit":
			canvas.draw_colored_polygon(PackedVector2Array([
				Vector2(21.0, 4.0), Vector2(28.0, 11.0), Vector2(12.5, 26.5),
				Vector2(4.0, 28.0), Vector2(5.5, 19.5),
			]), col)
			canvas.draw_line(Vector2(18.0, 7.0), Vector2(25.0, 14.0), col, 3.0)
		"gear":
			canvas.draw_arc(Vector2(16.0, 16.0), 10.0, 0.0, TAU, 26, col, 3.2)
			canvas.draw_arc(Vector2(16.0, 16.0), 4.2, 0.0, TAU, 16, col, 3.2)
			for i in 8:
				var angle := float(i) * PI / 4.0
				var dir := Vector2(cos(angle), sin(angle))
				canvas.draw_line(Vector2(16, 16) + dir * 10.0, Vector2(16, 16) + dir * 14.5, col, 4.2)
		"palette":
			canvas.draw_arc(Vector2(16.0, 16.0), 12.5, 0.0, TAU, 28, col, 3.0)
			canvas.draw_circle(Vector2(10.0, 11.0), 2.5, col)
			canvas.draw_circle(Vector2(18.0, 8.5), 2.5, col)
			canvas.draw_circle(Vector2(23.0, 15.0), 2.5, col)
			canvas.draw_circle(Vector2(11.0, 20.0), 2.5, col)
			canvas.draw_circle(Vector2(18.0, 22.5), 2.2, col)
		"flag":
			canvas.draw_line(Vector2(8.0, 4.0), Vector2(8.0, 29.0), col, 3.2)
			canvas.draw_colored_polygon(PackedVector2Array([
				Vector2(10.0, 4.0), Vector2(27.0, 10.0), Vector2(10.0, 17.0),
			]), col)
		"trophy":
			canvas.draw_colored_polygon(PackedVector2Array([
				Vector2(8.0, 4.5), Vector2(24.0, 4.5), Vector2(22.0, 15.5),
				Vector2(16.0, 20.5), Vector2(10.0, 15.5),
			]), col)
			canvas.draw_arc(Vector2(8.0, 11.0), 5.0, PI * 0.5, PI * 1.5, 12, col, 3.0)
			canvas.draw_arc(Vector2(24.0, 11.0), 5.0, -PI * 0.5, PI * 0.5, 12, col, 3.0)
			canvas.draw_rect(Rect2(14.5, 19.0, 3.0, 6.0), col)
			canvas.draw_rect(Rect2(9.0, 26.0, 14.0, 3.5), col)
		"leaf":
			canvas.draw_colored_polygon(PackedVector2Array([
				Vector2(5.0, 25.0), Vector2(9.0, 10.0), Vector2(25.0, 5.0),
				Vector2(22.0, 20.0), Vector2(12.0, 27.0),
			]), col)
			canvas.draw_line(Vector2(6.0, 28.0), Vector2(22.0, 10.0), col, 2.2)
		"flower":
			for i in 5:
				var angle := float(i) * TAU / 5.0 - PI / 2.0
				canvas.draw_circle(Vector2(16.0, 16.0) + Vector2(cos(angle), sin(angle)) * 7.5, 5.0, col)
			canvas.draw_circle(Vector2(16.0, 16.0), 5.0, col)
		"controller":
			canvas.draw_rect(Rect2(6.0, 10.0, 20.0, 12.0), col)
			canvas.draw_circle(Vector2(7.0, 19.0), 5.5, col)
			canvas.draw_circle(Vector2(25.0, 19.0), 5.5, col)
			canvas.draw_circle(Vector2(18.5, 14.0), 2.0, col)
			canvas.draw_circle(Vector2(22.0, 16.5), 2.0, col)
		"folder":
			canvas.draw_colored_polygon(PackedVector2Array([
				Vector2(3.5, 8.0), Vector2(12.0, 8.0), Vector2(15.5, 11.5),
				Vector2(28.5, 11.5), Vector2(28.5, 26.5), Vector2(3.5, 26.5),
			]), col)
			canvas.draw_line(Vector2(3.5, 13.5), Vector2(28.5, 13.5), col, 2.5)
		"trash":
			canvas.draw_line(Vector2(5.0, 9.0), Vector2(27.0, 9.0), col, 3.2)
			canvas.draw_rect(Rect2(12.0, 4.5, 8.0, 4.5), col, false, 2.8)
			canvas.draw_rect(Rect2(8.0, 11.5, 16.0, 16.5), col, false, 3.0)
			canvas.draw_line(Vector2(13.0, 15.5), Vector2(13.0, 24.0), col, 2.8)
			canvas.draw_line(Vector2(19.0, 15.5), Vector2(19.0, 24.0), col, 2.8)
		"dots":
			canvas.draw_circle(Vector2(6.0, 16.0), 3.2, col)
			canvas.draw_circle(Vector2(16.0, 16.0), 3.2, col)
			canvas.draw_circle(Vector2(26.0, 16.0), 3.2, col)
		"circle":
			canvas.draw_circle(Vector2(16.0, 16.0), 13.0, col)
		_:
			canvas.draw_circle(Vector2(16.0, 16.0), 11.0, col)
