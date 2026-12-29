class_name StartFrameRenderer
extends Node
## Renders a clean first frame of a level into an offscreen SubViewport.
## The preview uses the real LevelLoader and CameraFraming rule, but no HUD,
## input, audio, physics tick or SessionClient.

const LevelLoaderScript := preload("res://world/level_loader.gd")

## The card is a 16:9 3x2 album tile, and the game fragment is magnified 2x
## relative to the first live frame (zoom 3 -> 6). Bump the revision whenever
## preview framing changes so old cached thumbnails are regenerated on load.
const RENDER_SIZE := Vector2i(1440, 810)
const OUTPUT_SIZE := Vector2i(720, 405)
const PREVIEW_ZOOM_MULTIPLIER := 2.0
const THUMBNAIL_REVISION := "zoom2-16x9"

var catalog = null


func configure(p_catalog) -> void:
	catalog = p_catalog


func render_start(level_number: int, palette_id: String) -> Dictionary:
	if not is_inside_tree():
		return _failure("preview renderer is not in the scene tree")
	if DisplayServer.get_name() == "headless":
		return _failure("start preview is unavailable in headless mode")
	if catalog == null:
		return _failure("preview renderer has no content catalog")
	var level = catalog.load_level(level_number)
	var gameplay = catalog.load_gameplay()
	if typeof(level) != TYPE_DICTIONARY or level.is_empty():
		return _failure("level data is missing or invalid")
	if typeof(gameplay) != TYPE_DICTIONARY or gameplay.is_empty():
		return _failure("gameplay data is missing or invalid")

	var loader = LevelLoaderScript.new()
	if not loader.build(level, gameplay, palette_id):
		var message: String = loader.error_message if loader.error_message != "" else "level preview could not be built"
		loader.dispose()
		return _failure(message)

	var viewport := SubViewport.new()
	viewport.name = "StartFrameViewport"
	viewport.size = RENDER_SIZE
	viewport.disable_3d = true
	viewport.transparent_bg = false
	viewport.gui_disable_input = true
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(viewport)

	var backdrop := ColorRect.new()
	backdrop.name = "Backdrop"
	backdrop.color = Color(0.086275, 0.196078, 0.309804, 1.0)
	backdrop.position = Vector2.ZERO
	backdrop.size = Vector2(RENDER_SIZE)
	backdrop.z_index = -100
	backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	viewport.add_child(backdrop)
	viewport.add_child(loader.level_root)

	var vp_cfg = gameplay.get("viewport", {})
	if typeof(vp_cfg) != TYPE_DICTIONARY:
		vp_cfg = {}
	var zoom := float(vp_cfg.get("camera_zoom", 3.0))
	if zoom <= 0.0:
		zoom = 3.0
	zoom *= PREVIEW_ZOOM_MULTIPLIER
	var camera := Camera2D.new()
	camera.name = "PreviewCamera"
	camera.zoom = Vector2(zoom, zoom)
	camera.position_smoothing_enabled = false
	camera.enabled = true
	camera.position = CameraFraming.position_for(
		loader.spawn,
		Vector2(float(level.get("width_px", 0.0)), float(level.get("height_px", 0.0))),
		Vector2(RENDER_SIZE),
		zoom
	)
	viewport.add_child(camera)
	camera.make_current()

	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var texture := viewport.get_texture()
	var image: Image = texture.get_image() if texture != null else null
	viewport.queue_free()
	if image == null or image.is_empty() or image.get_width() <= 0 or image.get_height() <= 0:
		return _failure("preview viewport returned no image")
	if image.get_size() != OUTPUT_SIZE:
		image.resize(OUTPUT_SIZE.x, OUTPUT_SIZE.y, Image.INTERPOLATE_LANCZOS)
	return {"ok": true, "image": image, "error": ""}


func _failure(message: String) -> Dictionary:
	return {"ok": false, "image": null, "error": message}
