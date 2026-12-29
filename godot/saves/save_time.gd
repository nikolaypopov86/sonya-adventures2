class_name SaveTime
extends RefCounted
## Formats UTC millisecond timestamps in the local timezone.


static func format_local(timestamp_ms: int, bias_minutes_override: Variant = null) -> String:
	var bias := int(Time.get_time_zone_from_system().get("bias", 0))
	if bias_minutes_override != null:
		bias = int(bias_minutes_override)
	var seconds := int(floor(float(timestamp_ms) / 1000.0)) + bias * 60
	var dt := Time.get_datetime_dict_from_unix_time(seconds)
	return "%02d.%02d.%04d, %02d:%02d" % [
		int(dt.get("day", 1)), int(dt.get("month", 1)), int(dt.get("year", 1970)),
		int(dt.get("hour", 0)), int(dt.get("minute", 0)),
	]
