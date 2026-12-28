class_name AudioService
extends Node
## Background music and SFX with runtime-created Music/SFX buses.

const MUSIC_BUS := &"Music"
const SFX_BUS := &"SFX"

var _music_player: AudioStreamPlayer = null
var _jump_player: AudioStreamPlayer = null
var _music_stream: AudioStream = null
var _jump_stream: AudioStream = null
var _music_path: String = ""
var _jump_path: String = ""
var _music_volume: float = 1.0
var _sound_volume: float = 1.0
var _music_wanted: bool = false
var _music_loops_natively: bool = false
var _configured: bool = false


func _init() -> void:
	_ensure_players()


func _ensure_players() -> void:
	if _music_player == null:
		_music_player = AudioStreamPlayer.new()
		_music_player.name = "MusicPlayer"
		add_child(_music_player)
		_music_player.finished.connect(_on_music_finished)
	if _jump_player == null:
		_jump_player = AudioStreamPlayer.new()
		_jump_player.name = "JumpPlayer"
		add_child(_jump_player)


func setup(gameplay: Dictionary, music_volume: float, sound_volume: float) -> void:
	_ensure_players()
	_ensure_buses()
	var audio_cfg: Variant = gameplay.get("audio", {})
	if typeof(audio_cfg) != TYPE_DICTIONARY:
		audio_cfg = {}
	_music_path = str(audio_cfg.get("music", ""))
	_jump_path = str(audio_cfg.get("jump", ""))
	_music_stream = _load_stream(_music_path)
	_jump_stream = _load_stream(_jump_path)
	_music_loops_natively = false
	if _music_stream != null:
		_music_player.stream = _music_stream
		_music_player.bus = MUSIC_BUS
		if _music_stream is AudioStreamMP3:
			(_music_stream as AudioStreamMP3).loop = true
			_music_loops_natively = true
		elif _music_stream is AudioStreamOggVorbis:
			(_music_stream as AudioStreamOggVorbis).loop = true
			_music_loops_natively = true
		elif _music_stream is AudioStreamWAV:
			(_music_stream as AudioStreamWAV).loop_mode = AudioStreamWAV.LOOP_FORWARD
			_music_loops_natively = true
	if _jump_stream != null:
		_jump_player.stream = _jump_stream
		_jump_player.bus = SFX_BUS
	set_music_volume(music_volume)
	set_sound_volume(sound_volume)
	_configured = true


func play_music() -> void:
	_music_wanted = true
	if _music_player == null or _music_stream == null:
		return
	_music_player.bus = MUSIC_BUS
	if not _music_player.playing:
		_music_player.play()


func stop_music() -> void:
	_music_wanted = false
	if _music_player != null:
		_music_player.stop()


func play_jump() -> void:
	if _jump_player == null or _jump_stream == null:
		return
	_jump_player.bus = SFX_BUS
	_jump_player.play()


func set_music_volume(v: float) -> void:
	_music_volume = clampf(v, 0.0, 1.0)
	_apply_bus_volume(MUSIC_BUS, _music_volume)


func set_sound_volume(v: float) -> void:
	_sound_volume = clampf(v, 0.0, 1.0)
	_apply_bus_volume(SFX_BUS, _sound_volume)


func get_music_volume() -> float:
	return _music_volume


func get_sound_volume() -> float:
	return _sound_volume


func is_music_playing() -> bool:
	return _music_player != null and _music_player.playing


func is_configured() -> bool:
	return _configured


# ---------------------------------------------------------------------------
# Internals
# ---------------------------------------------------------------------------


func _ensure_buses() -> void:
	for bus_name in [MUSIC_BUS, SFX_BUS]:
		if AudioServer.get_bus_index(bus_name) == -1:
			var idx := AudioServer.bus_count
			AudioServer.add_bus(idx)
			AudioServer.set_bus_name(idx, bus_name)
			AudioServer.set_bus_send(idx, &"Master")


func _apply_bus_volume(bus_name: StringName, v: float) -> void:
	var idx := AudioServer.get_bus_index(bus_name)
	if idx == -1:
		return
	if v <= 0.0:
		AudioServer.set_bus_volume_db(idx, -80.0)
	else:
		AudioServer.set_bus_volume_db(idx, linear_to_db(v))


func _load_stream(path: String) -> AudioStream:
	if path == "":
		return null
	if not ResourceLoader.exists(path):
		push_warning("AudioService: audio resource not found: %s" % path)
		return null
	var res = load(path)
	if res is AudioStream:
		return res as AudioStream
	return null


func _on_music_finished() -> void:
	if _music_wanted and not _music_loops_natively and _music_player != null:
		_music_player.play()
