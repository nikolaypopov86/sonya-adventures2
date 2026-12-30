class_name ProcessSupervisor
extends Node
## Owns the sidecar child process and pumps its piped stdout/stderr.
##
## stdout/stderr are read on worker threads because the pipe FileAccess is
## non-blocking: get_buffer() returns whatever is available and get_buffer()
## with zero bytes only means "nothing right now" (get_error() == ERR_FILE_CANT_READ).
## Complete lines are split on '\n' by hand and handed to the main thread with
## call_deferred; get_line() must never be used on these pipes.

signal line_received(line: String)
signal stderr_line(line: String)
signal process_exited(code: int)
signal start_failed(message: String)

const READ_CHUNK := 4096
const IDLE_DELAY_MSEC := 1

## Human readable reason of the last failed start() (also emitted via start_failed).
var last_error: String = ""

var _pid: int = -1
var _stdio: FileAccess = null
var _stderr: FileAccess = null
var _stdout_thread: Thread = null
var _stderr_thread: Thread = null
var _stopping: bool = false
var _generation: int = 0
var _exit_emitted: bool = false
var _fallback_sidecar_dir: String = ""
## Set by the stdout reader once the child is known to be gone. After that the
## engine has already reaped it, so OS.is_process_running() must not be called
## again (it would just log an engine error).
var _process_dead: bool = false


func _ready() -> void:
	set_process(false)


func _exit_tree() -> void:
	stop()


# ---------------------------------------------------------------------------
# Public API
# ---------------------------------------------------------------------------


func find_server_path() -> String:
	var env_path := OS.get_environment("SONYA_SERVER_PATH")
	if env_path != "":
		return env_path
	var names: Array[String] = ["sonya-server"]
	if OS.get_name() == "Windows":
		names = ["sonya-server.exe", "sonya-server"]
	var candidates: Array[String] = []
	var base_dir := OS.get_executable_path().get_base_dir()
	for n in names:
		candidates.append(base_dir.path_join(n))
	for n in names:
		candidates.append(ProjectSettings.globalize_path("res://bin/" + n))
	for n in names:
		candidates.append(ProjectSettings.globalize_path("res://../bin/" + n))
	for c in candidates:
		if FileAccess.file_exists(c):
			return c
	return ""


func is_running() -> bool:
	return _pid > 0 and OS.is_process_running(_pid)


func start() -> bool:
	last_error = ""
	stop()
	_stopping = false
	_generation += 1
	_exit_emitted = false
	_process_dead = false
	var path := find_server_path()
	if path == "":
		return _fail_start("sonya-server binary not found (set SONYA_SERVER_PATH or build godot/bin/sonya-server)")
	if not FileAccess.file_exists(path):
		return _fail_start("sonya-server binary not found: %s (check SONYA_SERVER_PATH or reinstall)" % path)
	var result: Dictionary = _spawn_sidecar(path)
	var stdio = result.get("stdio", null)
	if stdio == null:
		var hint := ""
		if OS.get_name() == "Windows":
			hint = " (Windows refused to start the sidecar; an antivirus/endpoint policy may be blocking the unsigned sonya-server.exe — allow it or sign the build)"
		return _fail_start("failed to start sidecar process: %s%s" % [path, hint])
	_stdio = stdio
	_stderr = result.get("stderr", null)
	_pid = int(result.get("pid", -1))
	var gen := _generation
	_stdout_thread = Thread.new()
	var err := _stdout_thread.start(_stdout_loop.bind(_stdio, _pid, gen))
	if err != OK:
		_stdout_thread = null
		_kill_child()
		_pid = -1
		_stdio = null
		_stderr = null
		return _fail_start("failed to start stdout reader thread for %s" % path)
	if _stderr != null:
		_stderr_thread = Thread.new()
		var err2 := _stderr_thread.start(_stderr_loop.bind(_stderr, _pid, gen))
		if err2 != OK:
			_stderr_thread = null
	return true


func send_line(line: String) -> bool:
	if _stdio == null or not is_running():
		return false
	_stdio.store_line(line)
	_stdio.flush()
	return true


func stop() -> void:
	_stopping = true
	_kill_child()
	if _stdout_thread != null:
		if _stdout_thread.is_started():
			_stdout_thread.wait_to_finish()
		_stdout_thread = null
	if _stderr_thread != null:
		if _stderr_thread.is_started():
			_stderr_thread.wait_to_finish()
		_stderr_thread = null
	_stdio = null
	_stderr = null
	_pid = -1
	_cleanup_fallback_sidecar()


# ---------------------------------------------------------------------------
# Internals
# ---------------------------------------------------------------------------


func _fail_start(message: String) -> bool:
	last_error = message
	start_failed.emit(message)
	return false


func _spawn_with_pipe(server_path: String) -> Dictionary:
	return OS.execute_with_pipe(server_path, PackedStringArray(), false)


## Starts the sidecar. On Windows some machines (antivirus scanning a freshly
## installed exe, endpoint policy on the install folder, long/Unicode paths)
## refuse to create a child process from the install directory: retry after a
## short delay and then run a copy from a short temp folder. Returns the Godot
## execute_with_pipe() dictionary (empty when no stdio could be created).
func _spawn_sidecar(server_path: String) -> Dictionary:
	var result: Dictionary = _spawn_with_pipe(server_path)
	if result.get("stdio", null) != null:
		return result
	if OS.get_name() != "Windows":
		return result
	for attempt in range(2):
		OS.delay_msec(250 * (attempt + 1))
		result = _spawn_with_pipe(server_path)
		if result.get("stdio", null) != null:
			return result
	var copy_path := _copy_sidecar_to_temp(server_path)
	if copy_path != "":
		result = _spawn_with_pipe(copy_path)
	return result


func _copy_sidecar_to_temp(server_path: String) -> String:
	if _fallback_sidecar_dir == "":
		_fallback_sidecar_dir = OS.get_temp_dir().path_join(
			"sonya-sidecar-%d" % OS.get_process_id()
		)
	var dir := _fallback_sidecar_dir
	if DirAccess.dir_exists_absolute(dir):
		for existing in DirAccess.get_files_at(dir):
			DirAccess.remove_absolute(dir.path_join(existing))
	else:
		if DirAccess.make_dir_recursive_absolute(dir) != OK and not DirAccess.dir_exists_absolute(dir):
			return ""
	var dest := dir.path_join(server_path.get_file())
	if DirAccess.copy_absolute(server_path, dest) != OK:
		return ""
	return dest


func _cleanup_fallback_sidecar() -> void:
	if _fallback_sidecar_dir == "":
		return
	if DirAccess.dir_exists_absolute(_fallback_sidecar_dir):
		for existing in DirAccess.get_files_at(_fallback_sidecar_dir):
			DirAccess.remove_absolute(_fallback_sidecar_dir.path_join(existing))
		DirAccess.remove_absolute(_fallback_sidecar_dir)
	_fallback_sidecar_dir = ""


func _kill_child() -> void:
	var pid := _pid
	if pid > 0 and not _process_dead and OS.is_process_running(pid):
		OS.kill(pid)


func _stdout_loop(stream: FileAccess, pid: int, gen: int) -> void:
	if stream == null:
		return
	var buffer := PackedByteArray()
	while not _stopping and gen == _generation:
		var chunk: PackedByteArray = stream.get_buffer(READ_CHUNK)
		if chunk.size() > 0:
			buffer.append_array(chunk)
			buffer = _emit_complete_lines(buffer, gen, false)
			continue
		var err := stream.get_error()
		if err == ERR_FILE_EOF:
			break
		# Not EOF: the child may have died or it may simply be quiet. Only this
		# thread probes process liveness. (The engine reaps the child on the
		# first check, so a probe after a SIGCHLD reap logs one engine error;
		# that is a Godot quirk and harmless.)
		if not OS.is_process_running(pid):
			# The child is gone; give the pipe one more chance to hand over
			# bytes that were written just before it exited.
			var tail: PackedByteArray = stream.get_buffer(READ_CHUNK)
			if tail.size() > 0:
				buffer.append_array(tail)
				buffer = _emit_complete_lines(buffer, gen, false)
				continue
			break
		OS.delay_msec(IDLE_DELAY_MSEC)
	# Flush a trailing line without newline.
	if buffer.size() > 0 and not _stopping and gen == _generation:
		_emit_line_bytes(buffer, gen, false)
	if _stopping or gen != _generation:
		return
	_process_dead = true
	if _exit_emitted:
		return
	_exit_emitted = true
	# The exit code is not reliably readable after the engine has reaped the
	# child (OS.get_process_exit_code logs an engine error for a reaped PID),
	# so process_exited always reports -1. The client only needs to know it died.
	call_deferred("_dispatch_exited", gen, -1)


func _stderr_loop(stream: FileAccess, pid: int, gen: int) -> void:
	if stream == null:
		return
	var buffer := PackedByteArray()
	while not _stopping and gen == _generation:
		var chunk: PackedByteArray = stream.get_buffer(READ_CHUNK)
		if chunk.size() > 0:
			buffer.append_array(chunk)
			buffer = _emit_complete_lines(buffer, gen, true)
			continue
		var err := stream.get_error()
		if err == ERR_FILE_EOF:
			break
		# The stdout reader owns death detection; just wait for it (or for
		# stop()) instead of probing the PID from two threads.
		if _process_dead or _exit_emitted:
			var tail: PackedByteArray = stream.get_buffer(READ_CHUNK)
			if tail.size() > 0:
				buffer.append_array(tail)
				buffer = _emit_complete_lines(buffer, gen, true)
				continue
			break
		OS.delay_msec(IDLE_DELAY_MSEC)
	if buffer.size() > 0 and not _stopping and gen == _generation:
		_emit_line_bytes(buffer, gen, true)


func _emit_complete_lines(buffer: PackedByteArray, gen: int, is_err: bool) -> PackedByteArray:
	var start := 0
	while true:
		var nl := buffer.find(10, start)
		if nl == -1:
			break
		_emit_line_bytes(buffer.slice(start, nl), gen, is_err)
		start = nl + 1
	if start > 0:
		buffer = buffer.slice(start)
	return buffer


func _emit_line_bytes(line_bytes: PackedByteArray, gen: int, is_err: bool) -> void:
	var n := line_bytes.size()
	while n > 0 and line_bytes[n - 1] == 13:
		n -= 1
	if n <= 0:
		return
	var text := line_bytes.slice(0, n).get_string_from_utf8()
	call_deferred("_dispatch_line", gen, text, is_err)


func _dispatch_line(gen: int, text: String, is_err: bool) -> void:
	if gen != _generation or _stopping:
		return
	if is_err:
		stderr_line.emit(text)
	else:
		line_received.emit(text)


func _dispatch_exited(gen: int, code: int) -> void:
	if gen != _generation or _stopping:
		return
	process_exited.emit(code)
