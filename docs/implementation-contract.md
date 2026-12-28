# Implementation contract (internal, for parallel work)

This document is the coordination contract for the migration work in
`sonya-adventures2/`. The public contracts are in `docs/protocol.md` and
`docs/content-format.md`; `plan.md` is the source plan. If this document and the
source game disagree about **game rules**, the source game (`../sonya-adventures`,
commit `cea9def`) is the truth; if it and `docs/protocol.md` disagree about the
wire format, `docs/protocol.md` wins.

## 0. Ground rules

* Module: `github.com/nikolaypopov86/sonya-adventures2`, Go 1.27.5, **standard library only**.
  Godot 4.8.stable binary: `/Users/beta86/Downloads/Godot.app/Contents/MacOS/Godot`.
* Do not modify `sonya-adventures/` (the Python original) or `plan.md`.
* File ownership is exclusive — only the owner edits those files. Shared root files:
  `go.mod` is created by the lead (no dependencies; do not add any).
* All task-tree notes/replies are in English; game/UI strings are Russian,
  code comments may be Russian or English (concise).
* No network access is required. Do not add third-party Go modules.
* Tests are not optional for the Go packages. Run `gofmt -w` on your files, `go vet ./...`
  and `go test ./...` before reporting.

## 1. Ownership map

| Path | Owner |
|---|---|
| `docs/protocol.md`, `docs/content-format.md`, `docs/implementation-contract.md`, `go.mod` | lead |
| `internal/game/**`, `internal/protocol/**`, `internal/server/**`, `cmd/sonya-server/**` | go-core |
| `cmd/sonya-convert/**`, `internal/content/**` (except dir `embedded/` is generated), `content-src/**`, `godot/content/**`, `godot/assets/**`, `tools/sync-content.sh` | go-converter |
| `godot/project.godot`, `godot/main.tscn`, `godot/app/**`, `godot/screens/**`, `godot/tests/run_core_checks.gd` | godot-core |
| `godot/world/**`, `godot/tests/run_world_checks.gd` | godot-world |
| `godot/tests/run_all.gd` (integration), `godot/bin/**`, `tools/build*.sh`, `tools/test*.sh`, `README.md`, `docs/adr/**`, `docs/parity-report.md`, `docs/runbook.md`, `CHANGELOG.md`, `export_presets.cfg` | lead |

Godot `class_name` rules: `godot-world` scripts must not depend on typing against
godot-core classes (use duck typing / untyped parameters), so either side can load
without the other's class cache. `godot-core` may use `preload("res://world/game_world.gd")`.

## 2. Go core (owner: go-core)

### 2.1. Package `internal/game`

```go
package game

type Status string
const (
    StatusWaitingLevel Status = "waiting_level"
    StatusRunning      Status = "running"
    StatusPaused       Status = "paused"
    StatusGameOver     Status = "game_over"
    StatusVictory      Status = "victory"
)

type GameOverReason string
const (
    ReasonNoLives GameOverReason = "no_lives"
    ReasonTimeUp  GameOverReason = "time_up"
)

type LevelMeta struct {
    Number       int
    TimerSeconds float64
    CoinsTotal   int
    FruitsTotal  int
    HeartsTotal  int
    HasWall      bool
    NextLevel    int // 0 = none
}

type Manifest interface {
    Level(number int) (LevelMeta, bool)
    NextLevel(number int) (int, bool)
}

type Rules struct {
    CoinScore    int
    FruitScore   int
    StartLives   int
    MaxLives     int
    StartLevel   int
    TickHz       int     // 60
    MaxFrameTime float64 // 0.25
    MaxSteps     int     // 8
}

type Pickups struct {
    Coins  int `json:"coins"`
    Fruits int `json:"fruits"`
    Hearts int `json:"hearts"`
}

type Event struct {
    Type   string `json:"type"`
    Level  int    `json:"level,omitempty"`
    Reason string `json:"reason,omitempty"`
}

type CounterView struct {
    Collected int `json:"collected"`
    Total     int `json:"total"`
}
type TimerView struct {
    Enabled     bool   `json:"enabled"`
    RemainingMS int64  `json:"remaining_ms"`
    Display     string `json:"display"`
}
type View struct {
    SessionID    string         `json:"session_id"`
    Revision     int64          `json:"revision"`
    Status       Status         `json:"status"`
    Reason       GameOverReason `json:"reason"`
    Level        int            `json:"level"`
    NextLevel    int            `json:"next_level"`
    Score        int            `json:"score"`
    Lives        int            `json:"lives"`
    MaxLives     int            `json:"max_lives"`
    Coins        CounterView    `json:"coins"`
    Fruits       CounterView    `json:"fruits"`
    Timer        TimerView      `json:"timer"`
    WallUnlocked bool           `json:"wall_unlocked"`
}

type Result struct {
    View     View     `json:"view"`
    Events   []Event  `json:"events"`
    Accepted *Pickups `json:"accepted,omitempty"`
}

var ErrInvalidState  = errors.New("invalid state")
var ErrInvalidParams = errors.New("invalid params")

func NewSession(id string, manifest Manifest, rules Rules, timerEnabled bool) (*Session, error)
func (s *Session) ID() string
func (s *Session) View() View
func (s *Session) LevelReady() (Result, error)
func (s *Session) Pause() (Result, error)
func (s *Session) Resume() (Result, error)
func (s *Session) SetTimerEnabled(enabled bool) (Result, error)
func (s *Session) Pickups(p Pickups) (Result, error)
func (s *Session) PlayerFell() (Result, error)
func (s *Session) ExitReached() (Result, error)
func (s *Session) Tick(deltaSeconds float64)
```

Rules (must match `docs/protocol.md` §2/§3/§4/§5 and the Python source):

* `NewSession` validates `rules` (positive score values, `1 <= StartLives <= MaxLives`,
  manifest has `StartLevel`, `TickHz > 0`). It sets `lives = StartLives`, `max_lives = MaxLives`,
  `score = 0`, `level = StartLevel`, `coins/fruits.total` from level meta, timer
  `remaining = TimerSeconds`, `enabled = timerEnabled`, not running, status `waiting_level`.
* Every successful mutating command increments `revision`; `Result.Events` is a non-nil
  slice (`[]` in JSON). Failed commands do not change state, do not increment revision.
* `LevelReady` only in `waiting_level`; sets `running` and starts the clock accumulator.
  Edge case: `HasWall && FruitsTotal == 0 && !WallUnlocked` → unlock wall + `unlock_wall` event.
* `Pause` only in `running`; `Resume` only in `paused`; other states → `ErrInvalidState`.
* `SetTimerEnabled` allowed in `waiting_level`, `running`, `paused`; terminal → `ErrInvalidState`.
  Keep remaining. In `running`: enabled → countdown runs (if remaining > 0); disabled → stops.
* `Pickups` only in `running`. Check: negative field → `ErrInvalidParams`; exceeding remaining
  coins/fruits → `ErrInvalidState` (apply nothing). Hearts accepted =
  `min(hearts, maxLives-lives)` (0 when full). `accepted` always set to actually applied counts.
  Unlock wall when `fruitsCollected == fruitsTotal && HasWall && !wallUnlocked`
  (append `unlock_wall` once per level, also reset on level change).
* `PlayerFell` only in `running`. `lives = max(0, lives-1)`. Zero → `game_over`, reason
  `no_lives`, timer stopped, event `game_over{reason}`; else event `respawn`.
* `ExitReached` only in `running`. No next → `victory`, timer stopped, event `victory`.
  Else switch to `waiting_level` for the next level (reset level counters/totals, timer to
  that level's `TimerSeconds` not running, `wall_unlocked=false`), event `load_level{level}`.
* `Tick(dt)`: no-op unless `running` and timer enabled and `remaining > 0`. Fixed step
  `1/TickHz` accumulator: ignore dt ≤ 0; `pending += min(dt, MaxFrameTime)`;
  `steps = min(int((pending+1e-9)/step), MaxSteps)`; `pending -= steps*step`; if
  `pending >= step-1e-9` → `pending = 0` (drop backlog). Each step subtracts `step`; on first
  reaching ≤ 0 → remaining 0, `game_over` + `reason time_up`, timer stopped, accumulator
  reset, stop further steps. Revision increments per tick in which time was consumed
  (at least once per Tick call with steps; simpler: increment per step) — observable view
  changes anyway. Never use wall clock inside `game`.
* Timer display: disabled → `--:--`; else `total = ceil(remaining - 1e-9)`, `MM:SS` (`00:00`
  when zero). `RemainingMS = int64(math.Round(remaining * 1000))` (never negative).
* Timer running rules: `LevelReady`/`Resume` start it only if enabled and `remaining > 0`;
  `Pause` and terminal transitions stop it; `ExitReached` leaves it not running.

Tests (`internal/game/*_test.go`): table-driven; use an in-memory fake manifest. Port the
Python rule/timer/session scenarios: score/counters once; hearts to max / full; negative
pickups; game over at zero without going negative; one respawn per non-lethal fall;
timer tick/pause/resume/reset; display disabled/`--:--`; fixed-step equivalence at 30/60/120
fps hz; long-frame clamp/backlog drop; pause stops timer & accumulation; timer toggle keeps
remaining; timer expiry exactly once (reason time_up); disabled timer never expires; level
transition waits in `waiting_level` and resets for next level; last level victory;
idempotent terminal commands (`ErrInvalidState`, no repeated life loss); invalid transitions;
unlock_wall exactly once; accepted hearts limit; `resultS` JSON shapes (events non-null).
Also a test for every command in every state (state × command matrix).

### 2.2. Package `internal/protocol`

Envelope and error codes from `docs/protocol.md`. Keep it small: request/response types,
error codes constants, maybe command type strings. No imports of `internal/server`.

### 2.3. Package `internal/server`

```go
type Options struct {
    Manifest     game.Manifest
    Rules        game.Rules
    Version      string        // e.g. "0.2.0"
    TickInterval time.Duration // 0 → time.Second/60
}

func New(opts Options) *Service
// HandleLine processes exactly one request line (without trailing newline) and returns
// one response line (without trailing newline). Safe for concurrent use.
func (s *Service) HandleLine(line []byte) []byte
// Tick advances the active session timer by real elapsed time (called by the ticker).
func (s *Service) Tick(elapsed time.Duration)
// Run reads requests from in, writes responses to out, ticks the timer, logs to errOut.
// Returns nil on EOF. Blocks until in reaches EOF; ticker goroutine is stopped on return.
func Run(ctx context.Context, in io.Reader, out io.Writer, errOut io.Writer, opts Options) error
```

* Single active session; `session.create` replaces any existing one. Session IDs
  `run-1`, `run-2`, … (independent of the closed count).
* `session.command`: require `session_id` matches active (else `session_not_found`),
  `seq` present & positive (else `invalid_params`). Per-session cache `map[seq]cached`
  storing the full result JSON or error; `lastSeq`. `seq == known` → return cached with the
  current request `id` and `"replayed": true` inside result; no state change. Unknown
  `seq <= lastSeq` → `seq_out_of_order`. New seq > lastSeq → execute, cache (result or error),
  update lastSeq. On error response for a new seq, cache the error too.
* Unknown command type → `unknown_command`. Wrong field types in `command` → `invalid_params`.
  For `pickups`, missing fields default 0; non-integer/negative → `invalid_params`;
  `hearts` negative → invalid params. For `set_timer_enabled`, `enabled` must be present bool.
* `hello` result includes `protocol: 1`, `server_version`, `methods` list, `content_format: 1`
  (optional extra is fine). `session.create` result: `{session_id, view, events: []}`.
* Logging: only to `errOut` (startup line, malformed lines summary, errors). Never stdout.
* `Run`: read lines with `bufio.Reader.ReadBytes('\n')` (lines may be long), skip empty lines,
  trim trailing `\r\n`, write response + `\n`. Ticker: real elapsed since last tick
  (cap 0.25 s), call `Service.Tick(elapsed)`. Use `context` cancellation for ticker; on EOF
  return nil and stop ticker (no goroutine leak, `-race` clean). Handle write errors by
  returning them.
* `cmd/sonya-server/main.go`: load embedded manifest & rules via
  `content.EmbeddedManifest()` / `content.EmbeddedRules()` (package
  `internal/content`, provided by go-converter; API fixed in `docs/content-format.md` §7),
  version from a `var version = "0.2.0"`, run `server.Run(ctx, os.Stdin, os.Stdout,
  os.Stderr, opts)`, handle SIGINT/SIGTERM by cancelling ctx, exit non-zero with message on
  startup errors only. **Until go-converter lands `internal/content`, you may build with a
  local temporary stub in your own test files only — do not create files under
  `internal/content`.** If the main binary cannot compile yet because `internal/content` is
  missing, coordinate via lead; the interface is fixed and go-converter is implementing it.

Tests (`internal/server/*_test.go`): hello/ping; malformed JSON; bad version; unknown method;
create → view; full lifecycle through HandleLine (level.ready, pickups accepted, hearts cap,
unlock_wall once, pause/resume, set_timer_enabled, player.fell respawn + game_over, exit
load_level → level.ready, level 23 victory); seq replay returns same result with `replayed`
and does not double score; out-of-order seq; session_not_found; terminal invalid_state;
`Run` with `io.Pipe` / bytes reader: EOF returns nil; ticker advances time (use short
TickInterval for a test and a manual `Service.Tick` test for timer expiry); concurrent
`HandleLine` from goroutines under `-race`.

## 3. Converter & content loader (owner: go-converter)

Follow `docs/content-format.md` exactly. This is the largest Go chunk; structure it as
small files with tests. Key deliverables:

1. `content-src/` snapshot from `../sonya-adventures/data` (see §6 of content-format), and
   `content-src/source.lock`. Implement `-sync-source <data dir>` and `-write-lock` so this
   is reproducible; run it to populate. Exclude templates `_map_.tmx`, `_template*.tmx`,
   `app.tiled-project`, `app.tiled-session`.
2. TMX/TSX parser (stdlib `encoding/xml`): map attributes/properties, layers (CSV, base64,
   base64+zlib), objectgroups with tile objects (gid, x, y, width, height) and properties,
   tilesets (external `source` and embedded with `<image>`), GID flags. Resolve relative
   paths against the TMX/TSX location.
3. Converter producing all outputs of content-format §7: 23 level JSONs, manifest, gameplay,
   baked layer PNGs, minimap PNGs, assets copy, embedded Go copies. Atomic-ish: build
   everything in memory / temp dir first, validate, then write; on error nothing partial
   (or at least exit non-zero with clear message). Deterministic bytes. `-check` compares
   existing outputs byte-for-byte without writing and validates source.lock. `-check` must
   be independent of cwd: resolve relative flags against the repo root determined from the
   module path (e.g. walk up from the executable or cwd to find `go.mod`); default flags
   behave the same whether run from repo root or a subdir.
4. `internal/content` Go loader: `Manifest` struct implementing `game.Manifest` with the
   JSON tags of manifest.json; `EmbeddedManifest()`, `EmbeddedRules()`, `LoadManifest(path)`.
   `go:embed embedded/manifest.json embedded/gameplay.json` (files generated by converter).
   `LoadManifest` must validate format_version == 1 and contiguous levels. Use
   `game.LevelMeta`/`game.Rules` for the interface; import `internal/game`.
5. Tests (`internal/content/*_test.go`): parser fixtures (base64+zlib, flags), golden checks
   against source: 23 levels, totals 2294/646/48, timer sum 8720, 14 moving objects with
   nonzero velocity, Ice on maps {2,9,16}, Sand on maps {6,15,17}, map_13 has 10 moving
   objects (9 nonzero), embedded tilesets on map_23 handled; spawn conversion for maps 1/7/13/23;
   moving platform bounds conversion for map_2 (top edge 368, bottom edge 456, vy=-40);
   `-check` determinism test (generate twice / check after generation); validation failures
   (bad gid, missing layer/property, nonzero velocity without bounds, missing tileset).
   Golden fixtures may live in `internal/content/testdata/`.
6. `tools/sync-content.sh` wrapper if useful. `go test ./internal/content ./cmd/sonya-convert`.

Hints / computed facts (verified by lead) — re-verify in tests:
* Totals: coins 2294, fruits 646, hearts 48, timer seconds sum 8720, moving objects 37 total
  of which 14 nonzero velocity. Ice maps {2,9,16}, Sand maps {6,15,17}. Map sizes 40×30,
  50×40, 60×50, 80×60. Dynamic item cells total 280.
* Pickup GIDs map into tilesets via `firstgid`; object gid flags (flips) may exist — strip
  upper flag bits for the region lookup.
* Collision overlaps to resolve by priority: Ice∩Platforms on map 2 (5 cells), Sand∩Platforms
  on maps 6 (6) and 15 (1), Dynamic-Item∩Sand map 15 (1, irrelevant to collision).
* Baked layer PNG must be created for every `<layer>` except `Dynamic Items`.
* For map_1: spawn (24, 584), end_x 800, fall_y 634.6666…; map_23: embedded tilesets
  world_tileset(1), platforms(257), fruit(273) + external platforms(289), coin(305),
  fruit(306), world_tileset(322), hearts(578) — all handled by firstgid.
* Do not put the big generated assets in `internal/content/embedded` — only the two JSONs.

## 4. Godot core (owner: godot-core)

Project root: `godot/`. Main scene `res://main.tscn` → root Node with `res://app/app.gd`.
Build screens programmatically from GDScript; `.tscn` files for screens are optional but
preferred as thin roots (`main_menu.tscn`, `preferences.tscn`, `game_screen.tscn`,
`result_screen.tscn`) if you can keep them valid; do not hand-write complex node trees.
JSON for content is read with `FileAccess.get_file_as_string("res://content/...")` +
`JSON.parse_string`. Textures/fonts/audio are imported resources loaded with
`load("res://...")` — run `Godot --headless --path godot --import` after assets exist.

Files you own and their required API (other agents/tests depend on these exact names):

### `app/content_catalog.gd` — `class_name ContentCatalog` (RefCounted)
```gdscript
func load_manifest() -> Dictionary        # cached; levels: Array[Dictionary]
func load_gameplay() -> Dictionary        # cached; full gameplay.json
func load_level(number: int) -> Dictionary # cached parsed level JSON; error if missing
func manifest() -> Dictionary             # alias of load_manifest
```
`load_level` must return the dictionary unchanged (D's LevelLoader reads all fields of
content-format §4). On missing/corrupt file push_error and return `{}`.

### `app/session_client.gd` — `class_name SessionClient extends Node`
```gdscript
signal view_received(view: Dictionary)        # every successful command/snapshot/create result
signal transport_failed(message: String)
signal command_rejected(command_type: String, error: Dictionary)  # optional, for logging
func initialize(callback: Callable = Callable()) -> void  # starts process + hello handshake; callback(result, error)
func create_session(timer_enabled: bool, callback: Callable = Callable()) -> void  # resets seq; emits view_received
func send_command(type: String, params: Dictionary = {}, callback: Callable = Callable()) -> void
func send_snapshot(callback: Callable = Callable()) -> void   # dropped unless idle & queue empty
func close_session(callback: Callable = Callable()) -> void
func is_idle() -> bool            # no in-flight and no queued commands
func has_session() -> bool
func current_session_id() -> String
func last_view() -> Dictionary
```
* Callbacks: `func(result: Dictionary, error: Dictionary)`; on success `error == {}` and
  `result` is the method result (`{view, events, accepted?}` for commands,
  `{view}` for snapshot, `{session_id, view, events}` for create). On failure `result == {}`
  and `error == {"code": ..., "message": ...}`. Transport failure: callbacks pending get
  `error = {"code":"transport","message":...}`, emit `transport_failed`.
* Handles `id`, `v=1`, response matching, `ok`, error envelopes, seq counter (increment for
  every `send_command`, never for snapshot; reset on successful create), max queue 64 →
  on overflow emit `transport_failed("command queue overflow")` and fail the request.
* Timeouts (e.g. 3 s per request, 5 s for hello) checked in `_process`; on timeout emit
  `transport_failed` and stop sending. No automatic retry of an ambiguous command.
* Never blocks the main thread: transport runs in a `Thread` (see §4.1).

### `app/process_supervisor.gd` — `class_name ProcessSupervisor extends Node`
```gdscript
signal line_received(line: String)   # main thread
signal stderr_line(line: String)
signal process_exited(code: int)
signal start_failed(message: String)
func start() -> bool
func is_running() -> bool
func send_line(line: String) -> bool
func stop() -> void                  # close/kill child, join thread, idempotent
func find_server_path() -> String
```
**Pipe spike findings (verified on macOS arm64 Godot 4.8, must be implemented this way):**
`OS.execute_with_pipe(path, args, false)` returns `{"stdio": FileAccess, "stderr": FileAccess,
"pid": int}`. The pipe `FileAccess.get_line()` returns partial data (not only complete
lines) and returns `""` with `get_error() == 14` (ERR_FILE_CANT_READ) when no data is
available. Therefore the reader **thread** must poll `stdio.get_buffer(4096)`, accumulate
bytes in a `PackedByteArray`, split on `\n` (0x0A) itself, and emit complete lines via
`call_deferred` to the main thread. When `get_buffer` returns 0 bytes: if
`get_error() == 18` (ERR_FILE_EOF) or `!OS.is_process_running(pid)` (after one more drain
attempt) → close: emit `process_exited` deferred and stop. Otherwise `OS.delay_msec(1..2)` and
loop. A second thread (or the same loop polling stderr) drains stderr to `stderr_line`.
Writes: `stdio.store_line(json)` then `stdio.flush()`; return false on error. `stop()`:
best-effort `OS.kill(pid)` if still running, set stop flag, `thread.wait_to_finish()`
(avoid waiting forever: delay loops check the flag), null the FileAccess references. Call
`stop()` in App `_exit_tree`/`NOTIFICATION_WM_CLOSE_REQUEST`. Server binary lookup:
`OS.get_environment("SONYA_SERVER_PATH")` if non-empty → else `OS.get_executable_path()
.get_base_dir() + "/sonya-server[.exe]"` if exists → else
`ProjectSettings.globalize_path("res://bin/sonya-server[.exe]")` (dev) → else
`ProjectSettings.globalize_path("res://../bin/sonya-server[.exe]")`. If none exists/fails to
start → `start_failed`. Extra CLI args: optional env `SONYA_SERVER_ARGS` not needed.

### `app/input_router.gd` — `class_name InputRouter extends RefCounted`
```gdscript
func reset() -> void                 # suppress everything currently held until released; clear edges
func consume() -> Dictionary         # {"held": {StringName: true}, "pressed": {StringName: true}}
func is_held(action: StringName) -> bool
```
Actions (must exist after `InputSetup.install()`): `move_left` (A, Left, joy D-pad left),
`move_right` (D, Right, joy D-pad right), `jump_strong` (W, Up, joy D-pad up, joy A),
`jump_short` (Space, joy B), `toggle_map` (N, joy Y), `confirm` (Enter, joy Start),
`back` (Escape, joy Back). Also ensure menus work: add joy Start to `ui_accept` and joy Back
to `ui_cancel` (and Enter is already in ui_accept, Esc in ui_cancel). `consume()` uses
`Input.is_action_pressed`; edges = held_now minus held at previous consume; after `reset()`
all currently-held actions are ignored (neither held nor edge) until physically released.
Only GameWorld calls `consume()` (once per physics tick); menus use Godot focus/Control
events. Call `reset()` on every screen/lifecycle transition (App does it).

### `app/input_setup.gd` — `class_name InputSetup` with `static func install() -> void`
Adds actions/events at runtime (idempotent): `InputMap.add_action(name)`, `InputEventKey`
with `physical_keycode` (KEY_A=65, KEY_D=68, KEY_W=87, KEY_N=78, KEY_SPACE=32, KEY_LEFT=
4194319, KEY_UP=4194320, KEY_RIGHT=4194321, KEY_ENTER=4194309, KEY_ESCAPE=4194305),
`InputEventJoypadButton` (A=0, B=1, Y=3, BACK=4, START=6, DPAD_UP=11, DPAD_DOWN=12,
DPAD_LEFT=13, DPAD_RIGHT=14). Add a unit check in `godot/tests/run_core_checks.gd`.

### `app/audio_service.gd` — `class_name AudioService extends Node`
```gdscript
func setup(gameplay: Dictionary, music_volume: float, sound_volume: float) -> void
func play_music() -> void
func stop_music() -> void
func play_jump() -> void
func set_music_volume(v: float) -> void
func set_sound_volume(v: float) -> void
func is_music_playing() -> bool
```
Buses Master/Music/SFX created at runtime (idempotent), volumes via
`linear_to_db(clampf(v, 0.0, 1.0))` (0 → mute by setting -80 dB). Music looped
(`AudioStreamPlayer`; for mp3 set `stream.loop = true`, or reconnect `finished`).
Paths from `gameplay.audio`. Music plays while the game screen is visible; stops in
menu/result/preferences.

### `app/app.gd` — composition root (class_name optional)
Creates ScreenHost (Control), ContentCatalog, AudioService, InputRouter, ProcessSupervisor,
SessionClient, preferences (Dictionary: music_volume, sound_volume, timer_enabled,
fullscreen, vsync — defaults from gameplay config: rules.default_timer_enabled, audio
volumes, fullscreen=true, vsync=true). **No autoloads.** Owns `_active_world`, `_paused_world`,
`_current_screen`, session state machine. Calls `InputSetup.install()` first,
`input_router.reset()` on every transition.

Flow:
* `_ready`: load gameplay/manifest; apply initial fullscreen/vsync (guard
  `DisplayServer.get_name() != "headless"`); show MainMenu. Start supervisor lazily on first
  new game (or at startup; either, but `initialize()` must complete before create).
* `start_new_game()`: reset input; mark intent; if session client not initialized →
  `initialize()` then create; if initialized → `create_session(timer_enabled)`. On
  `view_received` with `status == "waiting_level"` build world for `view.level`:
  free old active world and any paused world (a new game discards PausedRun), instantiate
  `GameWorld` (preload `res://world/game_world.gd`), call
  `world.configure(catalog, level_number, session_client, input_router, audio, view)` (exact
  signature in §5), add to GameScreen, connect signals, `world.apply_view(view)`, then send
  `session.send_command("level.ready", {}, ...)`. While building, ignore snapshots.
* `view_received(view)`: if a session.create/command response changed things, always feed:
  - `status == "waiting_level"`: if no active world with `world.level_number == view.level`
    → replace active world for that level as above (free old active world; keep paused world
    only if this was not a new game and level matches? Simplest: new-game flag frees paused
    world; load_level events free active world). After mounting send `level.ready`.
  - `status in ["game_over","victory"]`: free active & paused world; show ResultScreen with
    heading, reason, score; mark paused run gone; optionally `close_session`.
  - otherwise: `active_world.apply_view(view)` and/or `paused_world.apply_view(view)`.
* `back` from world (world emits `back_requested`): mark world inactive
  (`world.set_active(false)`), send `pause`; on success (`status paused`) detach world from
  GameScreen (keep node reference in `_paused_world`), show MainMenu. If pause fails → error
  overlay, no local rules.
* `continue_game()`: reattach `_paused_world` to a fresh GameScreen, reset input, show it,
  send `resume` (world will start acting when the `running` view arrives via apply_view).
  If no paused world → no-op.
* `open_preferences()/open_main_menu()` show screens; `quit_game()` stops supervisor
  (`stop()`), quits tree. `set_timer_enabled(enabled)`: update preferences; if session
  exists and status allows, `send_command("set_timer_enabled", {"enabled": enabled})`
  (use callback for error → overlay). `apply_fullscreen(enabled)`,
  `apply_vsync(enabled)` guard headless.
* Snapshot polling: in `_process`, while a session exists and active world is mounted,
  every ~0.1 s call `session.send_snapshot()` if `session.is_idle()`. Snapshots update HUD
  via view_received. Stop polling when world detached or while building/loading.
* Error overlay: on `transport_failed(message)` or world `build_failed(message)`: stop world
  (`set_active(false)`), free active world (paused world must not be resumable: free it too),
  show a modal Control (dim background + message + "В меню" button; only safe actions).
  Never continue a session after transport failure; "Новая игра" from menu starts fresh
  (SessionClient must support re-initialize after failure: restart supervisor + hello).
* App exposes for tests: `var catalog`, `var session_client`, `var input_router`, `var audio`,
  `var preferences`, `var active_world` getter or `func get_active_world()`,
  `func get_paused_world()`.

### Screens (`screens/*.gd`, optional thin `.tscn`)
* `main_menu.gd` (Control): background menu color; title "Приключения кошки Сони";
  buttons "Продолжить" (only if `app.has_paused_run()`), "Новая игра", "Настройки", "Выход";
  focus first button (grab_focus), mouse clicks work, `ui_cancel` nothing/quit? (keep).
  Buttons 360×64, centered column, offset -80 px. Emits through App methods.
* `preferences.gd` (Control): title; sliders "Громкость эффектов", "Громкость музыки"
  (0..1, step 0.1, width 1440/3.5); CheckButtons "Игра с таймером", "Полный экран",
  "Вертикальная синхронизация"; button "Назад". Apply immediately on `value_changed`/
  `toggled`. Keyboard focus navigation works (Slider adjusts with ui_left/right,
  CheckButton toggles with ui_accept); `ui_cancel` → main menu.
* `game_screen.gd` (Control/Node): host for a GameWorld; `func attach_world(world: Node)`,
  `func detach_world() -> Node` (removes from tree without freeing; returns it),
  `func get_world() -> Node`; relays `world.back_requested` → signal `back_requested`.
  No rules logic.
* `result_screen.gd` (Control): `func configure(heading: String, reason: String, score: int)`;
  heading + reason text ("Закончилось время"/"Закончились жизни" for game_over, empty for
  victory) + "Ваш результат: N" + button "В меню"; focus button; ui_cancel → menu.
* Error overlay can live in `screens/error_overlay.gd`.
* Colors: menu bg rgb(135,206,235); titles white; fonts from gameplay.ui.font_menu
  (Roboto Bold 20 for buttons/labels, title 48). Use `Theme` or per-control overrides.
* Window/title: project.godot:
  `[application] config/name="Приключения кошки Сони"`, main scene res://main.tscn,
  features `PackedStringArray("4.8", "GL Compatibility")`;
  `[display] window/size/viewport_width=1440, viewport_height=960,
  window/stretch/mode="canvas_items", window/stretch/aspect="keep",
  window/size/mode=3` (fullscreen default like source `.env`; vsync default enabled;
  windowed size override 1440×960);
  `[physics] common/physics_ticks_per_second=60, 2d/default_gravity=500.0`;
  `[rendering] renderer/rendering_method="gl_compatibility",
  textures/canvas_textures/default_texture_filter=0` (nearest),
  environment default clear color = menu bg.
* `godot/tests/run_core_checks.gd` (extends SceneTree, exit code 0/1): InputSetup installed
  actions/events; ContentCatalog manifest 23 levels + sums; SessionClient against the real
  built sidecar (`godot/bin/sonya-server`) — initialize, create, level.ready, pickups
  accepted + score, pause/resume, timer toggle, exit.reached → load_level, close; error/
  timeout path with a bogus `SONYA_SERVER_PATH` (optional). Print PASS lines. Use
  `await process_frame`/timers; end with `quit(code)`; hard timeout so the test can't hang.

Godot binary: `/Users/beta86/Downloads/Godot.app/Contents/MacOS/Godot` (alias `godot`).
Run: `godot --headless --path godot --import` (imports assets; needs godot/content &
godot/assets generated by converter and a built sidecar), then
`godot --headless --path godot --script res://tests/run_core_checks.gd`.

## 5. Godot world (owner: godot-world)

All scripts under `godot/world/`. `godot-world` does **not** edit app/ or screens/.
`game_world.gd` (replace the lead's stub) must be loadable by:
`const GameWorldScript := preload("res://world/game_world.gd")` and have:

```gdscript
# res://world/game_world.gd
extends Node2D
signal back_requested
signal build_failed(message: String)

var level_number: int
var player: Node2D                   # Node2D (CharacterBody2D) centered at player center
func configure(catalog, p_level_number: int, session, input_router, audio, initial_view: Dictionary) -> void
func apply_view(view: Dictionary) -> void   # HUD update; stores status; wall_unlocked; lives
func apply_events(events: Array) -> void    # optional: apply world-affecting events if App calls it
func set_active(active: bool) -> void       # pauses movement/fact emission (not tree pause)
func respawn_player() -> void
func unlock_wall() -> void
func is_wall_unlocked() -> bool
func get_pickup_counts() -> Dictionary      # {"coins": remaining, "fruits": remaining, "hearts": remaining}
func get_hud_snapshot() -> Dictionary       # {"score","lives","level","coins_collected","coins_total","fruits_collected","fruits_total","timer_text"} from last view
```

* Build in `_ready` (after `configure`) from `catalog.load_level(level_number)` and
  `catalog.load_gameplay()`; configure must tolerate being called before `add_child`.
  On missing asset/data: `push_error`, emit `build_failed("...")`, leave a safe node
  (no crash, no physics).
* World gating: only when `_status == "running"` does `_physics_process` move the player,
  emit facts to Go, and process pickups/exit/fall. HUD/minimap still work in other states.
  `set_active(false)` (App on back/error) freezes movement/facts; `apply_view(running)`
  after resume re-enables. Input frame consumed once per physics tick via
  `input_router.consume()`; `back` pressed → emit `back_requested`; `toggle_map` pressed →
  minimap toggle.
* Player: `world/player.gd` extends CharacterBody2D. Spawn at `level.spawn` (centre of the
  32x32 sprite frame). IMPLEMENTED FIX (post-integration): the collider is the visible cat
  hit box, not the frame centre — height `gameplay.player.body_size` (13.8667), width
  `body_size * 17/16` (14.7333), offset (-0.4333, +6.9333) from the frame centre (cat frames
  are 32x32 with the visible cat at x 7..24, y 16..32). Sprite2D (cat frames) stays centred
  on the frame, scale `visual_scale` 0.8667, texture flip for left. Jump is EDGE-TRIGGERED:
  `tick(dt, held, pressed)` starts a jump only when `pressed` contains `jump_strong` or
  `jump_short` while on the floor; holding the button does not re-jump on landing.
  Movement per plan §3.5 with calibrated native constants:
  gravity 500, max_horizontal 71.9333, max_vertical 150, accel ground 1250 / air 150.
  JUMP FIX (measured against the Python/Arcade original): the jump impulse speeds are
  `physics.jump_impulse_strong` = 900 px/s and `jump_impulse_short` = 128.5714 px/s. The
  jump tick moves the body with the full impulse speed, then the vertical speed is capped
  to max_vertical (150 px/s); gravity and the cap are applied after the move (Pymunk step
  order). Baseline: strong apex 38.75 px, short 17.62 px. The earlier controller capped
  the jump speed before the first move (strong apex 23.75 px) — that was the "cat jumps
  lower" bug. Strong wins if both pressed, clamp horizontal/vertical,
  on floor: no gravity accumulation & vy reset; horizontal braking on floor without input:
  `friction_coeff * gravity * dt` with friction 0.7 normal / 0.07 ice / 0.17 sand
  (detect floor material from slide collisions: ice/sand bodies have dedicated collision
  layers; remember material for the next tick). In air without input: keep vx. Jump while
  on floor with strong or short held (holding = repeated jumps on landing, like source).
  Expose: `func tick(dt: float, held: Dictionary) -> bool` (returns true if a jump started),
  `func respawn(pos: Vector2)`, `var on_floor`, `var floor_material`.
  Animation per source: airborne rising → walk0, falling → walk1; idle: frame =
  int(idle_elapsed / idle_frame_seconds) % 16; walk when movement_requested and |dx| >
  dead_zone: odometer += dx; if |odometer| > walk_distance(7.0): odometer = 0 and walk frame
  advances mod 32. Emit/return jump so world plays `audio.play_jump()` (sfx once per jump).
* Collision layers (bit values): world_static=1, moving_platform=2, player=4, pickups=8,
  interactables=16, dynamic_item=32, ice=64, sand=128, lvl_wall=256. Player layer=player,
  mask = world_static|moving_platform|dynamic_item|ice|sand|lvl_wall. Static bodies layer per
  class, mask 0. Moving platform layer=moving_platform. Dynamic item layer=dynamic_item,
  mask = world_static|moving_platform|dynamic_item|ice|sand|lvl_wall. Keep these constants in
  one file (`world/layers.gd`) or in game_world.gd.
* Level loading: render layers as Sprite2D (baked PNG, centered=false, z_index=order,
  modulate = tint/opacity), skip nothing else; collision from `collision` rectangles as
  StaticBody2D/CollisionShape2D (one body per class, many RectangleShape2D children);
  lvl_wall separate body + wall layer reference hidden/disabled on unlock; moving platforms
  as AnimatableBody2D (Sprite2D child, sync_to_physics=true) with velocity/bounds reversal
  per content-format §4.4 (check after moving; static ones don't move); dynamic items as
  RigidBody2D (Sprite2D child, 16×16 box, gravity from project 500, friction 0.6); pickups
  as Area2D with Sprite2D child (coins animated: texture pattern from gameplay.coins,
  frame = int(elapsed / frame_seconds) % frames, update all coin sprites when frame changes;
  fruit/heart sprites via AtlasTexture using sprite.region with a 16×16 texture region).
  Player z index: above all layers except Foreground (source inserts Player before Foreground).
  Camera2D child of world: zoom from gameplay.viewport.camera_zoom (3), clamp center per map
  size to viewport (480×320 world px): if map_w <= 480 → map_w/2 else clamp [240, map_w-240];
  same for y. Position updated after player move each tick.
* Facts → Go via `session.send_command(type, params, callback)`:
  - pickups: only when session.is_idle() and status running and no awaiting fact. Gather all
    pickups overlapping the player's AABB this tick (coins, fruits; hearts only if last view
    lives < max_lives). Remove/hide them immediately; remember sent heart positions. Send
    `pickups` with counts; callback: if error → (App/overlay handles; optionally restore
    nothing); accepted.hearts < sent hearts → restore the surplus heart nodes (at their
    original positions); events containing `unlock_wall` → unlock_wall().
  - fall: if player.position.y > level.fall_y and not awaiting → awaiting=true; send
    `player.fell`; callback: error → awaiting=false; events `respawn` → respawn_player();
    set awaiting=false. (Game over handled by App via view_received.)
  - exit: if player.position.x >= level.end_x and not awaiting → awaiting=true; send
    `exit.reached`; callback: error → awaiting=false; otherwise leave awaiting (App replaces
    the world on waiting_level/victory views).
  - `level.ready` is sent by App, not by world.
  - Heart restore: keep an array of positions for the in-flight heart pickup; restore on
    surplus; clear after callback.
* COLLISION FIX (post-integration, at the user's request): static colliders are
  per-tile visible-pixel polygons (`collision[i].points`, Arcade simple hit box of
  the rendered tile; `x,y,w,h` is the AABB), not merged 16x16 cells; transparent
  tile pixels do not collide (thin 16x9 platforms). `moving_platforms[i].hitbox` and
  `dynamic_items[i].hitbox` are tile-local visible polygons. The player collider is
  a `ConvexPolygonShape2D` that follows the visible hit box of the currently
  displayed animation frame (`gameplay.player.hitboxes.idle/walk`, texture pixels
  relative to the frame centre, scaled by `visual_scale`, mirrored when facing
  left); the source used a fixed idle0 body. A rectangle fallback exists for
  content without polygons. `player.get_body_rect()` returns the AABB of the
  current frame polygon. POINT CIRCLED (later fixes): facing follows the input
  direction (not measured dx), and a new frame polygon is only applied when it does
  not overlap a solid body at the current position (otherwise the previous shape
  is kept and the switch is retried every tick; `_shape_overlaps_solids`), which
  removes the depenetration twitch near ceilings and the facing flip-flop at walls.
* Pickup overlap geometry: player rect = player's real collider AABB
  (`player.get_body_rect()`, the visible cat hit box offset below the frame centre);
  pickup rect centered at pickup position 16×16; Rect2.intersects. Source collects all
  overlapping pickups in a tick. Do not collect hearts when lives == max_lives.
* HUD (`world/hud.gd`, CanvasLayer + Control 1440×960 logical): source layout formulas
  (hud.py): top_y = 960*93//100, default font 19px PixelOperator8; "Score: N" at x≈360;
  coins "collected/total" at x≈137 with coin icon left; "Lvl: N" centered x≈684; timer
  centered x≈864; fruits "collected/total" at x≈137, y≈960*86//100 with fruit icon;
  lives as red heart icons anchored top-right (x≈1433), count = view.lives, up to
  max_lives 7. Use texture icons (coin_0, fruit region, heart region from
  `assets/tilesets/heart_16x16.png`/fruit atlas — pick visible cells) instead of emoji
  (documented deviation; emoji font rendering is not guaranteed). Text color = level
  `text_color` (rgba array). Update only when view changes; expose snapshot values for tests.
* Minimap (`world/minimap.gd`): CanvasLayer above HUD? Source minimap drawn before HUD, so
  below HUD. Image from `level.minimap_texture` (TextureRect, stretch STRETCH_SCALE, size
  computed: width = 1440*0.3 = 432, height = 432 * map_h/map_w), position per config
  `pos_right/pos_top`: right → x = 1440 - w; top → y = 960*7/8 - h. Black outline; moving
  platform markers; player marker 4×4 magenta from `ui.minimap.marker_color`; update markers
  only when visible; hidden by default, toggled by `toggle_map`; expose `is_open()`,
  `set_open(bool)` for tests. Must not depend on Texture2D.get_image() (use the baked
  minimap PNG resource).
* HUD/minimap are children of GameWorld (CanvasLayers), so detaching the world from the
  tree preserves exact state and hides UI; reattaching restores it.

`godot/tests/run_world_checks.gd`: load every level via LevelLoader/GameWorld in a
SceneTree headless run, assert node counts match manifest (coins/fruits/hearts), spawn
position matches, collision bodies exist, no build_failed, HUD snapshot after apply_view,
wall unlock hides wall & disables its collision, moving platform reverses at bounds,
dynamic items are RigidBody2D, player controller unit-level checks if feasible (jump apex /
horizontal clamp can be tested by instantiating Player and calling its tick on a
CharacterBody2D in a simple floor scene). Print PASS lines, exit 0/1, hard timeout.

## 6. Integration and tests (owner: lead)

* Lead builds the sidecar to `godot/bin/sonya-server` (`CGO_ENABLED=0 go build`), runs
  `godot --headless --path godot --import`, then runs `run_core_checks.gd`,
  `run_world_checks.gd` and the integration `run_all.gd` (real sidecar + real GameWorld:
  new game → wait running → collect a coin via teleport → fall → respawn → exit.reached →
  next level → victory path checks; plus failure path).
* Lead reviews all diffs and runs `go test -race ./...`, `go vet ./...`,
  `sonya-convert --check`.
