extends Control
## Warm paper backdrop for the Travel Diary screens.
##
## Draws only decoration: dotted paper grain, a dashed route and a few paw
## stamps / leaves at very low contrast. It is not interactive and draws once
## per resize, so it costs nothing in the frame loop.

var paper_color := Color("f3e5c8")
var pattern_color := Color("e7d4b2")
var route_color := Color("d3b888")
var leaf_color := Color("b8c1a0")
var paw_texture: Texture2D = null


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	resized.connect(queue_redraw)
	queue_redraw()


func _draw() -> void:
	if size.x <= 1.0 or size.y <= 1.0:
		return
	draw_rect(Rect2(Vector2.ZERO, size), paper_color)
	_draw_paper_dots()
	_draw_route()
	_draw_leaves()
	_draw_paws()


func _draw_paper_dots() -> void:
	var dot_color := Color(pattern_color, 0.62)
	var step := 44
	var row := 0
	var y := 22.0
	while y < size.y:
		var x := 22.0 + (22.0 if row % 2 == 1 else 0.0)
		while x < size.x:
			draw_circle(Vector2(x, y), 1.5, dot_color)
			x += float(step)
		y += float(step)
		row += 1


func _draw_route() -> void:
	var points: Array = []
	_append_bezier(points, Vector2(-80.0, 800.0), Vector2(80.0, 620.0),
		Vector2(320.0, 900.0), Vector2(540.0, 740.0), 36)
	_append_bezier(points, Vector2(540.0, 740.0), Vector2(720.0, 610.0),
		Vector2(800.0, 860.0), Vector2(1040.0, 640.0), 36)
	_append_bezier(points, Vector2(1040.0, 640.0), Vector2(1200.0, 500.0),
		Vector2(1330.0, 500.0), Vector2(1520.0, 320.0), 32)
	_draw_dashed_polyline(points, Color(route_color, 0.82), 4.0, 15.0, 13.0)
	# Small terracotta "you are here" dots at the ends of the visible route.
	draw_circle(Vector2(60.0, 790.0), 7.0, Color("b84a24", 0.55))
	draw_circle(Vector2(60.0, 790.0), 3.0, Color("f3e5c8", 0.9))


func _append_bezier(out: Array, p0: Vector2, c1: Vector2, c2: Vector2, p3: Vector2,
		steps: int) -> void:
	for i in steps + 1:
		var t := float(i) / float(steps)
		var u := 1.0 - t
		var point := p0 * (u * u * u) + c1 * (3.0 * u * u * t) \
			+ c2 * (3.0 * u * t * t) + p3 * (t * t * t)
		out.append(point)


func _draw_dashed_polyline(points: Array, color: Color, width: float,
		dash: float, gap: float) -> void:
	if points.size() < 2:
		return
	var drawing := true
	var remaining := dash
	for i in range(1, points.size()):
		var start: Vector2 = points[i - 1]
		var end: Vector2 = points[i]
		var seg := end - start
		var seg_len := seg.length()
		if seg_len <= 0.0001:
			continue
		var traveled := 0.0
		while traveled < seg_len:
			var step := minf(remaining, seg_len - traveled)
			if drawing and step > 0.0001:
				var a := start + seg * (traveled / seg_len)
				var b := start + seg * ((traveled + step) / seg_len)
				draw_line(a, b, color, width, true)
			traveled += step
			remaining -= step
			if remaining <= 0.0001:
				drawing = not drawing
				remaining = dash if drawing else gap


func _draw_leaves() -> void:
	var color := Color(leaf_color, 0.62)
	_draw_leaf_branch(Vector2(22.0, 902.0), -0.55, 68.0, color)
	_draw_leaf_branch(Vector2(1404.0, 904.0), -2.50, 72.0, color)
	_draw_leaf_branch(Vector2(34.0, 164.0), 0.62, 54.0, color)
	_draw_leaf_branch(Vector2(1408.0, 144.0), 2.34, 58.0, color)


func _draw_leaf_branch(origin: Vector2, angle: float, length: float, color: Color) -> void:
	var stem_end := origin + Vector2(cos(angle), sin(angle)) * length
	draw_line(origin, stem_end, Color(color.darkened(0.2), color.a * 0.8), 3.0, true)
	for i in 3:
		var t := 0.25 + float(i) * 0.27
		var base := origin.lerp(stem_end, t)
		var side := 1.0 if i % 2 == 0 else -1.0
		var leaf_angle := angle + side * 0.95
		_draw_leaf(base, leaf_angle, length * (0.48 - float(i) * 0.05), color)


func _draw_leaf(base: Vector2, angle: float, length: float, color: Color) -> void:
	var width := length * 0.36
	var local := [
		Vector2(0.0, 0.0),
		Vector2(length * 0.26, -width),
		Vector2(length * 0.72, -width * 0.72),
		Vector2(length, 0.0),
		Vector2(length * 0.72, width * 0.72),
		Vector2(length * 0.26, width),
	]
	var polygon := PackedVector2Array()
	var dir := Vector2(cos(angle), sin(angle))
	var normal := Vector2(-dir.y, dir.x)
	for p in local:
		polygon.append(base + dir * p.x + normal * p.y)
	draw_colored_polygon(polygon, color)
	draw_line(base, base + dir * length, Color(color.darkened(0.25), color.a * 0.7), 2.0, true)


func _draw_paws() -> void:
	if paw_texture == null:
		return
	var stamps := [
		[Vector2(70.0, 842.0), -0.35],
		[Vector2(472.0, 824.0), 0.22],
		[Vector2(706.0, 790.0), -0.12],
		[Vector2(928.0, 786.0), 0.30],
		[Vector2(1094.0, 604.0), -0.24],
		[Vector2(1338.0, 512.0), 0.42],
	]
	var tint := Color(1.0, 1.0, 1.0, 0.05)
	for stamp in stamps:
		var pos: Vector2 = stamp[0]
		var rotation_value: float = stamp[1]
		draw_set_transform(pos, rotation_value, Vector2(1.1, 1.1))
		draw_texture_rect(paw_texture, Rect2(-16.0, -16.0, 32.0, 32.0), false, tint)
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
