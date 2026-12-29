class_name CameraFraming
extends RefCounted
## Shared camera rule for the live sole-player world and the save preview.


static func position_for(
		player_position: Vector2, map_size: Vector2, viewport_size: Vector2, zoom: float
) -> Vector2:
	var safe_zoom := zoom if zoom > 0.0 else 3.0
	var view_w := viewport_size.x / safe_zoom
	var view_h := viewport_size.y / safe_zoom
	var cx := map_size.x * 0.5 if map_size.x <= view_w \
		else clampf(player_position.x, view_w * 0.5, map_size.x - view_w * 0.5)
	var cy := map_size.y * 0.5 if map_size.y <= view_h \
		else clampf(player_position.y, view_h * 0.5, map_size.y - view_h * 0.5)
	return Vector2(cx, cy)
