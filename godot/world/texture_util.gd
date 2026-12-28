# Small texture/font/color helpers for world scripts.
# Textures are loaded with load("res://...") first (imported resources); if the
# resource is not available (e.g. before `--import`), we fall back to decoding the
# PNG file directly so headless checks still work.
extends RefCounted


static func load_texture(path: String) -> Texture2D:
	if path == "":
		return null
	var res: Resource = null
	if ResourceLoader.exists(path):
		res = load(path)
	if res is Texture2D:
		return res
	# Fallback: decode the image file directly.
	var abs_path := ProjectSettings.globalize_path(path)
	if FileAccess.file_exists(path) or FileAccess.file_exists(abs_path):
		var img := Image.new()
		var err := ERR_CANT_OPEN
		if FileAccess.file_exists(abs_path):
			err = img.load(abs_path)
		if err != OK and FileAccess.file_exists(path):
			err = img.load(path)
		if err == OK:
			return ImageTexture.create_from_image(img)
	return null


static func load_font(path: String) -> Font:
	if path != "" and ResourceLoader.exists(path):
		var res: Resource = load(path)
		if res is Font:
			return res
	return null


static func make_atlas(tex: Texture2D, region) -> Texture2D:
	if tex == null:
		return null
	if typeof(region) == TYPE_ARRAY and region.size() == 4:
		var w := float(region[2])
		var h := float(region[3])
		if w > 0.0 and h > 0.0:
			var at := AtlasTexture.new()
			at.atlas = tex
			at.region = Rect2(float(region[0]), float(region[1]), w, h)
			at.filter_clip = true
			return at
	return tex


static func color_from_rgba(value, fallback: Color = Color.WHITE) -> Color:
	if typeof(value) != TYPE_ARRAY or value.size() < 3:
		return fallback
	var r := float(value[0]) / 255.0
	var g := float(value[1]) / 255.0
	var b := float(value[2]) / 255.0
	var a := float(value[3]) / 255.0 if value.size() >= 4 else 1.0
	return Color(r, g, b, a)


## Converts an array of [x, y] pairs (content-format polygon points) into a
## convex collision shape. Returns null when fewer than 3 points are given.
## Content collision polygons are the visible-pixel hit boxes of the tile or
## sprite image (Arcade "simple" hit box), so transparent pixels do not collide.
static func convex_shape(points_data) -> ConvexPolygonShape2D:
	if typeof(points_data) != TYPE_ARRAY or points_data.size() < 3:
		return null
	var pts := PackedVector2Array()
	for p in points_data:
		if typeof(p) == TYPE_ARRAY and p.size() == 2:
			pts.append(Vector2(float(p[0]), float(p[1])))
	if pts.size() < 3:
		return null
	var shape := ConvexPolygonShape2D.new()
	shape.set_point_cloud(pts)
	return shape


## Same as convex_shape() but scales and mirrors the points around X. Used for
## the per-frame cat hit boxes: texture pixels -> native world pixels.
static func scaled_convex_shape(points_data, scale_factor: float, mirror_x: bool) -> ConvexPolygonShape2D:
	if typeof(points_data) != TYPE_ARRAY or points_data.size() < 3:
		return null
	var pts := PackedVector2Array()
	for p in points_data:
		if typeof(p) == TYPE_ARRAY and p.size() == 2:
			var x := float(p[0]) * scale_factor
			if mirror_x:
				x = -x
			pts.append(Vector2(x, float(p[1]) * scale_factor))
	if pts.size() < 3:
		return null
	var shape := ConvexPolygonShape2D.new()
	shape.set_point_cloud(pts)
	return shape
