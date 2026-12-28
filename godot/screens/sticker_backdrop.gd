extends Control
## Static Stickerbook album sky. One canvas, painted once, no timers or
## per-frame work: sun, clouds, bunting, polka dots, hills, flowers, paw
## prints and confetti. Colours match the stickers in ui_kit.gd.

const DESIGN := Vector2(1440.0, 960.0)
const SKY := Color(0.470588, 0.839216, 0.901961, 1.0)
const SKY_ALT := Color(0.352941, 0.768627, 0.862745, 1.0)
const WHITE := Color(1.0, 1.0, 1.0, 1.0)
const CARD := Color(1.0, 0.972549, 0.905882, 1.0)
const INK := Color(0.086275, 0.196078, 0.309804, 1.0)
const CORAL := Color(0.788235, 0.250980, 0.196078, 1.0)
const MINT := Color(0.274510, 0.721569, 0.541176, 1.0)
const MINT_LIGHT := Color(0.607843, 0.905882, 0.827451, 1.0)
const MINT_DARK := Color(0.160784, 0.552941, 0.427451, 1.0)
const SUN := Color(1.0, 0.788235, 0.301961, 1.0)
const SUN_LIGHT := Color(1.0, 0.901961, 0.611765, 1.0)
const VIOLET := Color(0.462745, 0.337255, 0.788235, 1.0)
const VIOLET_LIGHT := Color(0.721569, 0.654902, 0.909804, 1.0)
const VIOLET_PALE := Color(0.858824, 0.815686, 0.949020, 1.0)

var variant := "cards"
var _sx := 1.0
var _sy := 1.0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	resized.connect(queue_redraw)


func configure(p_variant: String) -> void:
	variant = p_variant
	queue_redraw()


func _draw() -> void:
	_sx = size.x / DESIGN.x
	_sy = size.y / DESIGN.y
	if _sx <= 0.0 or _sy <= 0.0:
		return
	draw_set_transform(Vector2.ZERO, 0.0, Vector2(_sx, _sy))
	draw_rect(Rect2(0.0, 0.0, DESIGN.x, DESIGN.y), SKY)
	_paint_dots_and_blobs()
	_paint_cloud(Vector2(150.0, 176.0), 0.96)
	_paint_cloud(Vector2(1132.0, 246.0), 0.66)
	_paint_cloud(Vector2(70.0, 592.0), 0.48)
	if variant == "menu":
		_paint_sun(Vector2(1302.0, 122.0), 58.0)
		_paint_bunting(Vector2(-30.0, 0.0), Vector2(470.0, 14.0), 44.0, 7)
		_paint_bunting(Vector2(1470.0, 0.0), Vector2(1000.0, 14.0), 44.0, 7)
	else:
		_paint_sun(Vector2(1318.0, 108.0), 48.0)
		_paint_bunting(Vector2(1470.0, -4.0), Vector2(1040.0, 10.0), 34.0, 5)
	_paint_sparkles()
	_paint_hills()
	_paint_flowers_and_leaves()
	_paint_paw_trail()
	_paint_confetti()
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


func _paint_dots_and_blobs() -> void:
	var dot := Color(1.0, 1.0, 1.0, 0.11)
	for gy in 12:
		for gx in 20:
			var p := Vector2(36.0 + float(gx) * 72.0 + (36.0 if gy % 2 == 0 else 0.0), 42.0 + float(gy) * 72.0)
			draw_circle(p, 4.0 if (gx + gy) % 3 != 0 else 6.0, dot)
	# Large translucent colour spots keep the bright sky from feeling flat.
	draw_circle(Vector2(-90.0, 290.0), 250.0, Color(VIOLET_LIGHT.r, VIOLET_LIGHT.g, VIOLET_LIGHT.b, 0.20))
	draw_circle(Vector2(1490.0, 510.0), 260.0, Color(CORAL.r, CORAL.g, CORAL.b, 0.13))
	draw_circle(Vector2(230.0, 1010.0), 330.0, Color(SUN.r, SUN.g, SUN.b, 0.23))
	draw_circle(Vector2(1320.0, 1010.0), 310.0, Color(MINT.r, MINT.g, MINT.b, 0.22))
	# Wavy white ribbon in the upper-left margin.
	var wave := PackedVector2Array()
	for x in 120:
		var px := float(x) * 3.0 - 20.0
		var py := 82.0 + sin(px * 0.018) * 13.0 + px * 0.018
		wave.append(Vector2(px, py))
	draw_polyline(wave, Color(1.0, 1.0, 1.0, 0.26), 4.0)


func _paint_sun(center: Vector2, radius: float) -> void:
	draw_circle(center, radius + 30.0, Color(SUN.r, SUN.g, SUN.b, 0.14))
	draw_circle(center, radius + 17.0, Color(1.0, 1.0, 1.0, 0.17))
	for i in 12:
		var angle := float(i) * TAU / 12.0
		var dir := Vector2(cos(angle), sin(angle))
		var p1 := center + dir * (radius + 9.0)
		var p2 := center + dir * (radius + 28.0)
		draw_line(p1, p2, INK, 11.0)
		draw_circle(p1, 5.5, INK)
		draw_circle(p2, 5.5, INK)
		draw_line(p1, p2, SUN, 6.0)
		draw_circle(p1, 3.0, SUN)
		draw_circle(p2, 3.0, SUN)
	draw_circle(center, radius + 4.0, INK)
	draw_circle(center, radius, SUN)
	draw_circle(center + Vector2(-radius * 0.24, -radius * 0.26), radius * 0.56,
		Color(1.0, 0.96, 0.72, 0.34))
	var eye_y := center.y - radius * 0.10
	draw_circle(Vector2(center.x - radius * 0.30, eye_y), radius * 0.075, INK)
	draw_circle(Vector2(center.x + radius * 0.30, eye_y), radius * 0.075, INK)
	draw_circle(Vector2(center.x - radius * 0.50, center.y + radius * 0.17), radius * 0.11,
		Color(CORAL.r, CORAL.g, CORAL.b, 0.60))
	draw_circle(Vector2(center.x + radius * 0.50, center.y + radius * 0.17), radius * 0.11,
		Color(CORAL.r, CORAL.g, CORAL.b, 0.60))
	draw_arc(Vector2(center.x, center.y + radius * 0.06), radius * 0.38,
		0.28, PI - 0.28, 18, INK, 4.5)


func _paint_cloud(center: Vector2, sc: float) -> void:
	var puffs := [
		[Vector2(-48.0, 8.0), 34.0], [Vector2(-18.0, -17.0), 42.0],
		[Vector2(22.0, -8.0), 36.0], [Vector2(50.0, 11.0), 29.0],
	]
	var base_rect := Rect2(center.x - 48.0 * sc, center.y + 4.0 * sc, 100.0 * sc, 36.0 * sc)
	var shadow := Color(INK.r, INK.g, INK.b, 0.72)
	for puff in puffs:
		var pos: Vector2 = center + (puff[0] as Vector2) * sc
		draw_circle(pos, float(puff[1]) * sc + 3.0 * sc, shadow)
	_round_rect(Rect2(base_rect.position - Vector2(3.0, 3.0) * sc, base_rect.size + Vector2(6.0, 6.0) * sc), shadow, 18.0 * sc)
	_round_rect(base_rect, WHITE, 18.0 * sc)
	for puff in puffs:
		var pos: Vector2 = center + (puff[0] as Vector2) * sc
		draw_circle(pos, float(puff[1]) * sc, WHITE)
	draw_circle(center + Vector2(-18.0, -14.0) * sc, 22.0 * sc, Color(1.0, 0.995, 0.955, 0.55))


func _paint_hills() -> void:
	_paint_hill(906.0, 25.0, 0.55, MINT_LIGHT)
	_paint_hill(940.0, 21.0, 2.15, MINT)
	# Small sun-coloured sand mound peeking out on the right.
	var top := PackedVector2Array()
	for x in 30:
		var px := 1120.0 + float(x) * 12.0
		var py := 934.0 + sin(float(x) * 0.26) * 9.0 - sin(float(x) * PI / 29.0) * 22.0
		top.append(Vector2(px, py))
	var poly := PackedVector2Array(top)
	poly.append(Vector2(1470.0, 980.0))
	poly.append(Vector2(1120.0, 980.0))
	draw_colored_polygon(poly, Color(1.0, 0.835, 0.435, 0.96))
	draw_polyline(top, INK, 4.0)


func _paint_hill(base_y: float, amp: float, phase: float, color: Color) -> void:
	var top := PackedVector2Array()
	for x in 76:
		var px := -20.0 + float(x) * 20.0
		var py := base_y + sin(px * 0.0063 + phase) * amp + sin(px * 0.014 + phase * 1.8) * amp * 0.32
		top.append(Vector2(px, py))
	var poly := PackedVector2Array(top)
	poly.append(Vector2(1500.0, 985.0))
	poly.append(Vector2(-40.0, 985.0))
	draw_colored_polygon(poly, color)
	draw_polyline(top, INK, 4.0)


func _paint_flowers_and_leaves() -> void:
	_paint_flower(Vector2(56.0, 876.0), 1.0, CORAL, 4.2)
	_paint_flower(Vector2(1380.0, 870.0), 0.86, SUN, -3.0)
	_paint_flower(Vector2(1214.0, 922.0), 0.58, VIOLET_LIGHT, 2.0)
	_paint_leaf_cluster(Vector2(104.0, 902.0), 1.0)
	_paint_leaf_cluster(Vector2(1332.0, 918.0), 0.82)
	_paint_leaf_cluster(Vector2(684.0, 912.0), 0.74)


func _paint_flower(pos: Vector2, sc: float, petal: Color, angle_deg: float) -> void:
	var stem_top := pos + Vector2(4.0, -30.0) * sc
	draw_line(pos + Vector2(0.0, 34.0) * sc, stem_top, INK, 9.0 * sc)
	draw_line(pos + Vector2(0.0, 34.0) * sc, stem_top, MINT_DARK, 5.0 * sc)
	draw_colored_polygon(PackedVector2Array([
		pos + Vector2(-6.0, 12.0) * sc, pos + Vector2(-27.0, 3.0) * sc, pos + Vector2(-19.0, 19.0) * sc,
	]), INK)
	draw_colored_polygon(PackedVector2Array([
		pos + Vector2(-7.0, 13.0) * sc, pos + Vector2(-23.0, 7.0) * sc, pos + Vector2(-17.0, 17.0) * sc,
	]), MINT_DARK)
	for i in 6:
		var a := deg_to_rad(angle_deg) + float(i) * TAU / 6.0
		var c := stem_top + Vector2(cos(a), sin(a)) * 13.0 * sc
		draw_circle(c, 11.0 * sc + 2.5, INK)
	for i in 6:
		var a := deg_to_rad(angle_deg) + float(i) * TAU / 6.0
		var c := stem_top + Vector2(cos(a), sin(a)) * 13.0 * sc
		draw_circle(c, 11.0 * sc, petal)
		draw_circle(c + Vector2(-3.0, -3.0) * sc, 3.0 * sc, Color(1.0, 1.0, 1.0, 0.30))
	draw_circle(stem_top, 10.5 * sc + 2.5, INK)
	draw_circle(stem_top, 10.5 * sc, SUN)
	draw_circle(stem_top + Vector2(-3.0, -3.0) * sc, 3.0 * sc, Color(1.0, 1.0, 1.0, 0.42))


func _paint_leaf_cluster(pos: Vector2, sc: float) -> void:
	_draw_leaf(pos + Vector2(-14.0, 0.0) * sc, 30.0 * sc, -0.7, MINT_DARK)
	_draw_leaf(pos + Vector2(10.0, -8.0) * sc, 28.0 * sc, -0.15, Color(0.203922, 0.627451, 0.498039, 1.0))
	_draw_leaf(pos + Vector2(20.0, 10.0) * sc, 23.0 * sc, 0.55, MINT_DARK)


func _draw_leaf(pos: Vector2, length: float, angle: float, color: Color) -> void:
	var dir := Vector2(cos(angle), sin(angle))
	var normal := Vector2(-dir.y, dir.x)
	var tip := pos + dir * length
	var mid := pos + dir * length * 0.52
	var points := PackedVector2Array([
		pos, mid - normal * length * 0.30, tip,
		mid + normal * length * 0.30,
	])
	draw_colored_polygon(points, color)
	draw_polyline(_closed(points), INK, 3.0)
	draw_line(pos, tip, Color(INK.r, INK.g, INK.b, 0.45), 1.8)


func _paint_bunting(start: Vector2, end: Vector2, sag: float, count: int) -> void:
	var ctrl := (start + end) * 0.5 + Vector2(0.0, sag * 2.0)
	var curve := PackedVector2Array()
	for i in 33:
		curve.append(_bezier(start, ctrl, end, float(i) / 32.0))
	draw_polyline(curve, INK, 4.5)
	var palette := [CORAL, SUN, MINT, VIOLET, VIOLET_LIGHT]
	for i in count:
		var t0 := (float(i) + 0.12) / float(count)
		var t1 := (float(i) + 0.88) / float(count)
		var a := _bezier(start, ctrl, end, t0)
		var b := _bezier(start, ctrl, end, t1)
		var tip := (a + b) * 0.5 + Vector2(sin(float(i) * 1.7) * 4.0, 32.0 + cos(float(i) * 2.1) * 4.0)
		var tri := PackedVector2Array([a + Vector2(0.0, 2.0), b + Vector2(0.0, 2.0), tip])
		draw_colored_polygon(tri, palette[i % palette.size()])
		draw_polyline(_closed(tri), INK, 3.6)
		draw_circle(a + Vector2(0.0, 2.0), 4.5, INK)
		draw_circle(a + Vector2(0.0, 2.0), 2.5, CARD)


func _paint_sparkles() -> void:
	var stars := [
		[Vector2(482.0, 116.0), 16.0, SUN], [Vector2(916.0, 78.0), 12.0, VIOLET_LIGHT],
		[Vector2(1016.0, 250.0), 17.0, SUN], [Vector2(388.0, 322.0), 12.0, CORAL],
		[Vector2(430.0, 812.0), 15.0, SUN], [Vector2(1000.0, 830.0), 13.0, VIOLET_LIGHT],
		[Vector2(1402.0, 362.0), 15.0, SUN], [Vector2(42.0, 468.0), 13.0, SUN],
	]
	for entry in stars:
		_paint_star(entry[0], float(entry[1]), entry[2])


func _paint_paw_trail() -> void:
	if variant == "menu":
		var trail := [
			[Vector2(982.0, 884.0), 1.05, -0.35], [Vector2(1042.0, 842.0), 0.96, -0.15],
			[Vector2(1108.0, 824.0), 0.86, 0.20], [Vector2(1160.0, 786.0), 0.76, -0.20],
			[Vector2(1210.0, 772.0), 0.68, 0.22],
		]
		for entry in trail:
			_paint_paw(entry[0], entry[1], entry[2], Color(1.0, 1.0, 1.0, 0.77))
	else:
		var trail2 := [
			[Vector2(1400.0, 742.0), 0.78, 0.30], [Vector2(1372.0, 692.0), 0.68, -0.10],
			[Vector2(1398.0, 646.0), 0.58, 0.22], [Vector2(1376.0, 598.0), 0.50, -0.15],
		]
		for entry in trail2:
			_paint_paw(entry[0], entry[1], entry[2], Color(1.0, 1.0, 1.0, 0.66))
	# Dotted trail on the left margin.
	var dots := [Vector2(30.0, 640.0), Vector2(42.0, 610.0), Vector2(38.0, 574.0), Vector2(56.0, 544.0)]
	for i in dots.size():
		draw_circle(dots[i], 5.0 - float(i) * 0.4, Color(CARD.r, CARD.g, CARD.b, 0.55))


func _paint_paw(center: Vector2, sc: float, angle: float, color: Color) -> void:
	var outline := Color(INK.r, INK.g, INK.b, 0.30)
	# Main pad.
	_ellipse_rotated(center + Vector2(0.0, 7.0) * sc, Vector2(15.0, 12.0) * sc, angle, outline, 2.0)
	_ellipse_rotated(center + Vector2(0.0, 7.0) * sc, Vector2(15.0, 12.0) * sc, angle, color, 0.0)
	for toe in [Vector2(-13.0, -7.0), Vector2(-4.5, -14.0), Vector2(5.0, -14.0), Vector2(13.5, -7.0)]:
		var p: Vector2 = center + (toe as Vector2).rotated(angle) * sc
		draw_circle(p, 6.2 * sc + 2.0, outline)
		draw_circle(p, 6.2 * sc, color)


func _paint_confetti() -> void:
	var bits := [
		[Vector2(900.0, 146.0), Vector2(18.0, 8.0), 0.5, SUN], [Vector2(980.0, 154.0), Vector2(20.0, 9.0), -0.4, CORAL],
		[Vector2(60.0, 344.0), Vector2(18.0, 8.0), 0.3, MINT], [Vector2(1398.0, 260.0), Vector2(19.0, 8.0), -0.6, SUN],
		[Vector2(1388.0, 820.0), Vector2(20.0, 9.0), 0.4, CORAL], [Vector2(474.0, 850.0), Vector2(18.0, 8.0), -0.3, SUN],
		[Vector2(910.0, 890.0), Vector2(16.0, 7.0), 0.55, MINT], [Vector2(1068.0, 328.0), Vector2(16.0, 7.0), 0.2, CORAL],
	]
	for bit in bits:
		var pts := _rotated_rect(bit[0], bit[1], float(bit[2]))
		draw_colored_polygon(pts, bit[3])
		draw_polyline(_closed(pts), INK, 2.6)
	for p in [Vector2(520.0, 78.0), Vector2(868.0, 270.0), Vector2(1004.0, 790.0),
			Vector2(1420.0, 560.0), Vector2(20.0, 500.0), Vector2(420.0, 880.0)]:
		draw_circle(p, 7.0, INK)
		draw_circle(p, 5.0, VIOLET_LIGHT)


func _paint_star(center: Vector2, radius: float, color: Color) -> void:
	var pts := PackedVector2Array()
	for i in 10:
		var angle := -PI / 2.0 + float(i) * PI / 5.0
		var r := radius if i % 2 == 0 else radius * 0.45
		pts.append(center + Vector2(cos(angle), sin(angle)) * r)
	draw_colored_polygon(pts, color)
	draw_polyline(_closed(pts), INK, 3.2)
	draw_circle(center + Vector2(-radius * 0.18, -radius * 0.22), radius * 0.13, Color(1.0, 1.0, 1.0, 0.60))


func _round_rect(rect: Rect2, color: Color, radius: float) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = color
	sb.set_border_width_all(0)
	sb.set_corner_radius_all(int(round(radius)))
	draw_style_box(sb, rect)


func _ellipse_rotated(center: Vector2, radii: Vector2, angle: float, color: Color, grow: float) -> void:
	var pts := PackedVector2Array()
	for i in 20:
		var a := float(i) * TAU / 20.0
		var p := Vector2(cos(a) * (radii.x + grow), sin(a) * (radii.y + grow)).rotated(angle)
		pts.append(center + p)
	draw_colored_polygon(pts, color)


func _rotated_rect(center: Vector2, rect_size: Vector2, angle: float) -> PackedVector2Array:
	var half := rect_size * 0.5
	return PackedVector2Array([
		center + Vector2(-half.x, -half.y).rotated(angle),
		center + Vector2(half.x, -half.y).rotated(angle),
		center + Vector2(half.x, half.y).rotated(angle),
		center + Vector2(-half.x, half.y).rotated(angle),
	])


func _bezier(a: Vector2, b: Vector2, c: Vector2, t: float) -> Vector2:
	var u := 1.0 - t
	return a * u * u + b * 2.0 * u * t + c * t * t


func _closed(points: PackedVector2Array) -> PackedVector2Array:
	var out := PackedVector2Array(points)
	if not out.is_empty():
		out.append(out[0])
	return out
