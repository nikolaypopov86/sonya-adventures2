# Implementation contract (internal, for parallel work)

**Актуально для версии приложения 0.9.0 + шифрованный LAN** (sidecar protocol v3,
`LAN_PROTOCOL = 2` с обязательным DTLS; см. ADR-005).
Версии решений: 0.3.0 — LAN-кооператив и палитры, 0.4.0 — «Стикербук Сони»,
0.5.0 — сохранения одиночной игры, 0.6.0 — актуализация настроек и версионирование
документации, 0.7.0 — шифрованный LAN и настройки во время LAN-матча, 0.8.0 —
сохранение настроек в `settings.json` рядом с сохранениями и сброс настроек,
0.9.0 — установщики (MSI/PKG/DMG/AppImage/DEB), папка данных с мастером первого
запуска и переносом, удалители, иконки из `paw.png` и релизный конвейер (§9).

This document is the coordination contract for the migration work in
`sonya-adventures2/`. The public contracts are in `docs/protocol.md` and
`docs/content-format.md`; `plan.md` is the source plan. If this document and the
source game disagree about **game rules**, the source game (`../sonya-adventures`,
commit `cea9def`) is the truth; if it and `docs/protocol.md` disagree about the
wire format, `docs/protocol.md` wins.

## 0. Ground rules

* Module: `github.com/nikolaypopov86/sonya-adventures2`, Go 1.27.5, **standard library only**.
  Godot 4.8.stable binary: `godot` in PATH or `GODOT_BIN`.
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
    Version      string        // e.g. "0.9.0"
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
* `hello` result includes `protocol: 3`, `server_version`, `methods` list, `content_format: 1`
  (optional extra is fine). `session.create` result: `{session_id, view, events: []}`;
  with optional `checkpoint {level, score, lives}` the session starts at that level with
  the restored total score/lives (v3, solo save loading).
* Logging: only to `errOut` (startup line, malformed lines summary, errors). Never stdout.
* `Run`: read lines with `bufio.Reader.ReadBytes('\n')` (lines may be long), skip empty lines,
  trim trailing `\r\n`, write response + `\n`. Ticker: real elapsed since last tick
  (cap 0.25 s), call `Service.Tick(elapsed)`. Use `context` cancellation for ticker; on EOF
  return nil and stop ticker (no goroutine leak, `-race` clean). Handle write errors by
  returning them.
* `cmd/sonya-server/main.go`: load embedded manifest & rules via
  `content.EmbeddedManifest()` / `content.EmbeddedRules()` (package
  `internal/content`, provided by go-converter; API fixed in `docs/content-format.md` §7),
  version from a `var version = "0.9.0"`, run `server.Run(ctx, os.Stdin, os.Stdout,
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
* Handles `id`, `v=3` (см. §7.2: кооперативные методы и `hello` v3), response matching,
  `ok`, error envelopes, seq counter (increment for every `send_command`, never for
  snapshot; reset on successful create/coop create), max queue 64 →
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
func set_blocked(blocked: bool) -> void   # modal overlay gate; both edges reset held suppression
func is_blocked() -> bool
```
Actions (must exist after `InputSetup.install()`): `move_left` (A, Left, joy D-pad left),
`move_right` (D, Right, joy D-pad right), `jump_strong` (W, Up, joy D-pad up, joy A),
`jump_short` (Space, joy B), `toggle_map` (N, joy Y), `confirm` (Enter, joy Start),
`back` (Escape, joy Back). Also ensure menus work: add joy Start to `ui_accept` and joy Back
to `ui_cancel` (and Enter is already in ui_accept, Esc in ui_cancel). `consume()` uses
`Input.is_action_pressed`; edges = held_now minus held at previous consume; after `reset()`
all currently-held actions are ignored (neither held nor edge) until physically released.
Only GameWorld calls `consume()` (once per physics tick); menus use Godot focus/Control
events. Call `reset()` on every screen/lifecycle transition (App does it). While a modal
network overlay (guest leave dialog or network-context Settings) sits above an active LAN
match, App calls `set_blocked(true)`: `consume()` returns empty dictionaries and
`is_held()` is false, so slider arrows/space cannot drive the cat; unblocking resets the
held suppression, so keys held through the overlay do not leak until released.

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
menu/result and menu-origin preferences; network-context Settings keeps the music
playing.

### `app/app.gd` — composition root (class_name optional)
Creates ScreenHost (Control), ContentCatalog, AudioService, InputRouter, ProcessSupervisor,
SessionClient, preferences (Dictionary: music_volume, sound_volume, hud_transparency,
timer_enabled, fullscreen, vsync, cat_palette, network_port, player_name). Defaults:
rules.default_timer_enabled, audio volumes, fullscreen=true, vsync=true, cat_palette="orange",
hud_transparency=0.1. **No autoloads.** Owns `_active_world`, `_paused_world`,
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
  `world.configure(catalog, level_number, session_client, input_router, audio, view, palette_id())`
  (добавлен необязательный параметр палитры, см. §7.2; прежний вызов из 6 аргументов равен
  `orange`), add to GameScreen, connect signals, `world.apply_view(view)`, then send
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
* `open_preferences()` opens menu-origin Settings (refused while a solo world or a
  network game is active); `open_main_menu()` shows the menu and cleans a leftover network
  flow; `quit_game()` stops supervisor (`stop()`), quits tree.
  `open_network_preferences()` opens network-context Settings only from a
  `network_pause` overlay: the host only in `PAUSED`, the guest in `PAUSED` or `RUNNING`.
  It keeps music, `network_flow` and the world alive, sets the network origin and blocks
  gameplay input. `close_preferences()` is the single Back/Esc/`ui_cancel` route:
  menu-origin → `open_main_menu()`; network-origin → return by the *current* phase
  (`PAUSED` → pause overlay, `RUNNING` → guest leave dialog, `STARTING`/`LOADING_NEXT` →
  clear overlay, `LOBBY` → lobby, `FINISHING`/`CLOSED` → menu). Opening/closing never
  sends pause/resume/leave commands and never cleans the flow. `_on_network_paused()`
  leaves an open network Settings screen in place, `_on_network_world_ready()` keeps it
  over the rebuilt level, while result/closed-flow/lobby/error handlers intentionally
  replace it and clear the origin. `_sync_network_input_gate()` drives
  `InputRouter.set_blocked()` for `network_pause` and network-origin `preferences`
  overlays over an active match.
  `set_timer_enabled(enabled)`: if a LAN game is active, return before touching
  preferences (the timer toggle is locked during network play); otherwise update
  preferences and, if the solo session exists and status allows,
  `send_command("set_timer_enabled", {"enabled": enabled})` (use callback for error →
  overlay). `apply_fullscreen(enabled)`, `apply_vsync(enabled)` guard headless.
* **Settings persistence (0.8.0).** `App` owns `var settings_store` (`SettingsStore` from
  `godot/app/settings_store.gd`), `get_settings_path()`, `flush_preferences()`,
  `reset_preferences()`, `set_network_port(port)` and `set_player_name(name)`.
  The settings path is `SONYA_SETTINGS_PATH` if set, otherwise `settings.json` in the
  parent of the actual saves root (`SONYA_SAVE_DIR` or `user://saves`): by default
  `user://settings.json` beside `user://saves/`. `_ready()` loads and validates the file
  after content/gameplay and before `AudioService.setup()`, applies fullscreen/VSync
  while the loading flag suppresses dirty marking, and keeps all nine keys in
  `preferences`. Valid setters mark the dictionary dirty and start a single 400 ms
  one-shot `Timer`; a real value change is required (`set_network_port` rejects invalid
  ports, `set_player_name` uses `PlayerName.validate`). `flush_preferences()` writes
  synchronously and is called by `_quit_after_save()` before stopping the sidecar/audio
  and again from `_exit_tree()`; a failed write keeps the dirty flag and reports
  `get_settings_save_error()`. `reset_preferences()` sets all nine values to
  `_default_preferences()`, reapplies them through the normal setters and writes
  immediately; while `_network_game_active` it returns `false` and changes nothing.
  `SettingsStore` writes `{"schema_version": 1, ...}` atomically with
  `<file>.tmp`/`<file>.bak` in the same directory, falls back from a corrupt primary to
  the backup and then to defaults, and validates types/ranges per field. It does not
  depend on `SaveStore` or screens; palette/name semantic validation stays in App.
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
* **Актуальный визуальный слой:** все экраны вне уровня и HUD переведены на вариант B
  «Стикербук Сони» из `../ui.md`; см. §8 и [ui-stickerbook.md](ui-stickerbook.md).
  Тексты, размеры кнопок, публичные геттеры и поведенческие контракты ниже сохранены.
* `main_menu.gd` (Control): фон-альбом `UiKit.add_background(..., "menu")`;
  title "Приключения кошки Сони";
  buttons "Продолжить" (only if `app.has_paused_run()`), "Новая игра", "Настройки", "Выход";
  focus first button (grab_focus), mouse clicks work, `ui_cancel` nothing/quit? (keep).
  Buttons 360×64, centered column, offset -80 px. Emits through App methods.
* `preferences.gd` (Control): две карточки-стикера «Звук и экран» и «Соня и сеть»;
  title; sliders "Громкость эффектов", "Громкость музыки", "Прозрачность интерфейса" (0..1,
  step 0.1; адаптивная ширина внутри карточки, значение показано числом «N / 10»);
  CheckButtons "Игра с таймером",
  "Полный экран", "Вертикальная синхронизация" с текстом «Вкл/Выкл»; button "Назад".
  Apply immediately on `value_changed`/`toggled`. Keyboard focus navigation works
  (Slider adjusts with ui_left/right, CheckButton toggles with ui_accept); Back and
  `ui_cancel` call `app.close_preferences()` (menu origin still goes to the main menu).
  `configure_context(network_context, match_running = false)` is called by App before the
  screen enters the tree. In network context palette buttons, "Создать игру"/
  "Подключиться", the port field and the "Игра с таймером" CheckButton are
  disabled/read-only, excluded from the focus chains and annotated with hints (the timer
  hint says the host chooses it in the lobby before the match; a running guest also sees
  that the match continues and the cat is paused). Allowed sliders/fullscreen/VSync stay
  active and apply immediately. `is_network_context()`, `get_timer_hint_label()` and
  `get_locked_hint_label()` expose the context for tests. Outside network context the
  right card ends with a `ResetRow`: button "Сбросить настройки"
  (`get_reset_button()`) and the "Сохраняются автоматически" pill instead of the
  decorative note; pressing it opens the sticker-style `ResetDialog`
  (`is_reset_dialog_open()`, `get_reset_dialog()`, `get_reset_text()`,
  `get_reset_cancel_button()`, `get_reset_confirm_button()`), focus starts on Cancel,
  Esc/click-scrim/Cancel close it without changes, and Confirm calls
  `App.reset_preferences()`, closes the dialog and refreshes all controls. The reset
  button is in the right focus chain between the port field and the palette grid.
  In network context the reset row and dialog are not created at all.
* `game_screen.gd` (Control/Node): host for a GameWorld; `func attach_world(world: Node)`,
  `func detach_world() -> Node` (removes from tree without freeing; returns it),
  `func get_world() -> Node`; relays `world.back_requested` → signal `back_requested`.
  No rules logic.
* `result_screen.gd` (Control): `func configure(heading: String, reason: String, score: int)`;
  heading + reason text ("Закончилось время"/"Закончились жизни" for game_over, empty for
  victory) + "Ваш результат: N" + button "В меню"; focus button; ui_cancel → menu.
* Error overlay can live in `screens/error_overlay.gd`; в «Стикербуке Сони» это карточка
  «Не получилось продолжить» с причиной и единственным безопасным действием «В меню».
* Colors (вариант B, `ui_kit.gd`): sky `#78D6E6`, card `#FFF8E7`, ink `#16324F`,
  primary coral `#C94032` (белый текст), mint `#46B88A`/sun `#FFC94D` (тёмно-синий
  текст), violet `#7656C9`, violet.light `#B8A7E8`, disabled `#C2D0CD`/`#2B4252`.
  Заголовки — `PixelOperator8-Bold`, текст/кнопки — Roboto Regular/SemiBold/Bold.
  Исходные `gameplay.ui.menu_background_color`, `font_menu` и `menu_font_size`
  сохранены для совместимости, но новые экраны берут роли из `ui_kit.gd`.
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

Godot binary: `godot` in PATH or `GODOT_BIN` (used by `tools/test.sh`).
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
* HUD (`world/hud.gd`, CanvasLayer + Control 1440×960 logical): the top counter strip is
  intentionally custom now, not the old `hud.py` baselines. All plates sit at `y=22`,
  height 68. Resource plates are 220×68: solo stacks them at `x=12, y=22` and `y=102`
  (12 px gap); LAN places them side by side at `x=12` and `x=248` (16 px gap). There are
  no coin/fruit captions. Coin icon is 40 px, fruit icon 44 px, both vertically centred;
  the count label starts 90 px into the plate (108 px wide, vertical centre). Solo:
  "Score: N" plate `x=342, w=260` (label `x=366, w=212`), "Lvl: N" `x=618, w=170`, timer
  `x=804, w=190`; lives are red heart icons anchored top-right (`x≈1433`, 42 px, 44 px
  spacing, count = view.lives, up to max_lives 7) in a plate at `x=1104, w=332`. Use texture icons
  (coin_0, fruit region, heart region from
  `assets/tilesets/heart_16x16.png`/fruit atlas — pick visible cells) instead of emoji
  (documented deviation; emoji font rendering is not guaranteed). Визуально
  «Стикербук Сони» рисует компактные тёмные плашки с цветными акцентами, 22px
  PixelOperator8-Bold и светлый текст `#FFF8E7`; `text_color`/`default_text_color`
  остаются в конфиге для совместимости, но на HUD больше не влияют. Update only when
  view changes; expose snapshot values for tests.
* Minimap (`world/minimap.gd`): CanvasLayer above HUD? Source minimap drawn before HUD, so
  below HUD. Image from `level.minimap_texture` (TextureRect, stretch STRETCH_SCALE, size
  computed: width = 1440*0.3 = 432, height = 432 * map_h/map_w), position per config
  `pos_right/pos_top`: right → x = 1440 - w; top → y = 960*7/8 - h. Black outline; moving
  platform markers; player marker 4×4 magenta from `ui.minimap.marker_color`; update markers
  only when visible; hidden by default, toggled by `toggle_map`; expose `is_open()`,
  `set_open(bool)` for tests. Must not depend on Texture2D.get_image() (use the baked
  minimap PNG resource). В «Стикербуке Сони» добавлена отдельная тёмная скруглённая
  рамка с заголовком «КАРТА ПРИКЛЮЧЕНИЙ»; совместимая чёрная рамка, размеры и маркеры
  не изменены.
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
  `godot --headless --path godot --import`, then runs `run_ui_kit_checks.gd`
  (тема, контраст, компоненты и эталоны скриншотов), `run_core_checks.gd`,
  `run_world_checks.gd` and the integration `run_all.gd` (real sidecar + real GameWorld:
  new game → wait running → collect a coin via teleport → fall → respawn → exit.reached →
  next level → victory path checks; plus failure path).
* Lead reviews all diffs and runs `go test -race ./...`, `go vet ./...`,
  `sonya-convert --check`.

---

## 7. LAN-кооператив, палитры и протокол v3 (реализовано поверх §1–§6)

План: `plan-multiplayer.md`; архитектурное решение: `docs/adr/ADR-004-lan-host-authority.md`.
Соло-путь (`GameWorld`/`App`/`Session`/`Player` по умолчанию) не меняет поведения: все
новые параметры имеют значения по умолчанию, эквивалентные прежнему поведению.

### 7.1. Go

* `internal/game/coop.go` — `CoopSession` (чистый домен, без I/O и горутин): ростер
  игроков 1..4 (хозяин 1 обязателен), личные `lives`/`score`/`at_exit`/`eliminated`/
  `connected`, общие `level`/`counters`/wall/timer, `Status`/`GameOverReason` те же, что
  у соло. Методы: `NewCoopSession(id, manifest, rules, timerEnabled, playerIDs)`,
  `ID()`, `View() CoopView`, `LevelReady()`, `Pause()`, `Resume()`, `Pickups(playerID, Pickups)`,
  `PlayerFell(playerID)`, `ExitReached(playerID)`, `PlayerLeft(playerID)`, `Tick(dt)`.
  Возвращают `CoopResult{View, Events, Accepted}`. Типы: `CoopView{SessionID, Revision,
  Status, Reason, Level, NextLevel, Coins, Fruits, Timer, WallUnlocked, Players []CoopPlayerView}`,
  `CoopPlayerView{ID, Lives, MaxLives, Score, AtExit, Eliminated, Connected}`.
  События с игроком: `respawn{player}`, `player_eliminated{player}`, `player_at_exit{player}`,
  `player_left{player}` (`Event.Player`, в JSON `omitempty`); общие `unlock_wall`,
  `load_level{level}`, `game_over{reason}`, `victory`. `Tick` обновляет `revision` на
  каждый шаг; мутирующая команда — ровно +1.
* `internal/game/session.go`/`types.go` не меняют поведения соло; в `Event` добавлено
  только необязательное поле `player`.
* `internal/buildinfo/buildinfo.go` — `AppVersion = "0.9.0"`, `ProtocolVersion = 3`.
* `internal/protocol/protocol.go` — `Version = buildinfo.ProtocolVersion` (3); методы
  `coop.create`, `coop.command`, `coop.snapshot` (список `Methods` пополнен в конце);
  команда `player.left`.
* `internal/server/service.go` — `activeSession` хранит либо `solo *game.Session`, либо
  `coop *game.CoopSession` (одна активная сессия); `coop.create/command/snapshot`
  обрабатываются с тем же `seq`-кэшем и `replayed`; `session.close` общий;
  `session.snapshot`/`session.command` видят только соло-сессию, `coop.*` — только
  кооперативную; `Tick` двигает активную сессию; `Options.ContentFingerprint`,
  `Options.AppBuildID` попадают в `hello`; `cmd/sonya-server` заполняет их из
  `content.EmbeddedBuildInfo()`.
* `internal/content` — палитры и build_info (см. §7.5).
* Тесты: `internal/game/coop_test.go` (правила, матрица «команда × состояние»,
  рандомизированные инварианты, таймер/пауза, кворум, отложенный кворум),
  `internal/game/coop_content_test.go` (реальный встроенный манифест, все 23 уровня,
  победа), `internal/server/coop_test.go` (`coop.*` через `HandleLine`, seq-кэш и replay,
  атомарность, гонки с тикером, конкурентные запросы, мусор без паники).

### 7.2. Godot core: `SessionClient` v3 и палитры

`godot/app/session_client.gd`:

* `PROTOCOL_VERSION := 3`; `hello` должен вернуть `protocol == 3`; из результата
  сохраняются `content_fingerprint` и `app_build_id` (`content_fingerprint()`,
  `app_build_id()`), они же в результате `initialize`-колбэка.
* `create_coop(timer_enabled, player_ids, callback)` → `coop.create` (заменяет сессию,
  отбрасывает поставленные в очередь команды); `send_coop_command(command, callback)` →
  `coop.command` с общим `_seq`; `send_coop_snapshot(callback)` → `coop.snapshot` с
  `priority = 1` и **без** `session.snapshot`. В `_pump()` запрос с большим `priority`
  уходит раньше очереди мутаций; FIFO внутри одного приоритета; уже отправленный запрос
  не прерывается. Одновременно в очереди допускается не более одного `coop_snapshot`
  (повторный вызов получает `{"code":"busy"}`). `close_session` общий для solo/coop.
* События `view_received` эмитятся и для кооперативных ответов (у них тоже есть `view`);
  подписчик должен различать форму `View`/`CoopView`. Соло-методы (`create_session`,
  `send_command`, `send_snapshot`) сохранили семантику; `create_session` получил
  необязательный третий аргумент `checkpoint` (v3).
* Прочее без изменений: одна команда в полёте, `QUEUE_LIMIT = 64`, таймауты 3 с/5 с.

Палитры в Godot:

* `gameplay.player.palettes[] = {id, title, sprite_prefix, colors{shadow, main, light}}`
  (порядок: orange, blue, violet, green, pink, gold); `player.sprite_prefix` остался
  `res://assets/tilesets/cat/cat` для совместимости. Orange использует прежние кадры
  `res://assets/tilesets/cat/cat_*`; остальные пять — 48 PNG в
  `res://assets/tilesets/cat/<id>/`.
* `godot/world/player.gd` — `configure(gameplay, spawn_pos, selected_palette := "orange")`;
  префикс кадров берётся из `player.palettes`; неизвестный id → `config_error = "unknown
  player palette: <id>"`, `configure()` возвращает `false` (без тихого отката).
  Публичное поле `palette_id` — фактически применённая палитра. Контент без `palettes`
  поддерживает только `orange`. Хитбоксы/физика от цвета не зависят.
* `godot/world/level_loader.gd` — `build(level, gameplay, palette_id := "orange",
  create_player := true)`; при `create_player = false` игрок не создаётся (`loader.player
  = null`), остальные узлы строятся как раньше (нужно сетевому миру для ростера кошек).
* `godot/world/game_world.gd` — `configure(..., initial_view, palette_id := "orange",
  p_hud_opacity := 0.92)`, палитра передаётся в `LevelLoader.build`, прозрачность — в
  HUD (`panel_opacity`) и миникарту; остальная соло-логика не изменена. Публичный
  `set_hud_opacity(value)` обновляет HUD и миникарту существующего мира (включая
  приостановленный). `NetworkWorld.configure_host/configure_guest` и
  `set_hud_opacity(value)` устроены так же.
* `godot/app/app.gd` — `preferences["cat_palette"]` (по умолчанию `"orange"`),
  `palette_id()` (валидный id или откат на `orange`), `set_cat_palette(id)` (валидация,
  неизвестный id → `orange`); новая одиночная игра получает палитру через `palette_id()`,
  загруженная — из `palette_id` записи сохранения. Уже идущая/приостановленная партия
  цвет не меняет. Глобальные настройки сохраняются в `settings.json` рядом с
  сохранениями (см. `SettingsStore`/`App` выше); запись партии остаётся независимой.
* **Прозрачность HUD.** `App.preferences["hud_transparency"]` — 0..1 (default 0.1);
  `hud_transparency()` читает и ограничивает значение, `hud_panel_opacity()` возвращает
  `1 − (1 − 0.2) × transparency` (0.92 при default, 1.0 при 0, 0.2 при 1),
  `set_hud_transparency(v)` сохраняет значение и сразу применяет его к `_active_world`,
  `_paused_world` и `network_flow` (если они существуют). `Hud`/`Minimap` имеют
  `set_panel_opacity(value)` (clamp 0.2..1.0) и `get_panel_opacity()`; `Hud.setup` читает
  `defaults["panel_opacity"]`, `Minimap.setup` принимает необязательный 5-й аргумент.
  Меняется только альфа фона плашек и рамки миникарты; текст, иконки, акценты, рамки и
  карточки меню — нет.
* `godot/screens/preferences.gd` — две колонки (левая: громкости, прозрачность интерфейса,
  таймер, полный экран, vsync, «Назад»; правая: «Цвет кошки» с предпросмотром `idle0` и шестью кнопками с
  цветным образцом, затем «Сетевая игра»: «Создать игру», «Подключиться»). Выбранная
  палитра помечена текстом `✓ ` и рамкой (не только цветом). Фокус-цепочки: левая
  колонка — вертикальная с замыканием (`sound_slider → music_slider →
  get_hud_transparency_slider() → timer_toggle → … → back → sound_slider`); правая
  (палитры → кнопки сети) — отдельная вертикальная с замыканием; `SIDE_RIGHT` левых
  контролов ведёт на первую палитру, `SIDE_LEFT` правых — на первый слайдер. Стартовый
  фокус — слайдер звука. Кнопки сети вызывают `app.request_network_create()` /
  `app.request_network_join()`, только если такие методы есть (`has_method`); сами
  методы и переходы — `App.request_network_create/join` поверх `NetworkFlow` (см. §7.4);
  пока метода нет, кнопка безопасно ничего не делает.
  Геттеры для тестов: `get_palette_label()`, `get_palette_preview()`,
  `get_palette_buttons()`, `get_palette_ids()`, `get_palette_button(id)`,
  `get_selected_palette()`, `get_network_label()`, `get_network_create_button()`,
  `get_network_join_button()`, `get_focusables()`, плюс прежние геттеры слайдеров/тумблеров.

### 7.3. Godot net: протокол, транспорт, сессия, адаптер правил

Файлы `godot/net/` (plain scripts, без `class_name`, подключаются через `preload`).
Контракт сообщений/схем — `docs/protocol.md` §8–§14.

* `net_protocol.gd` — константы (`LAN_PROTOCOL=2`, `SNAPSHOT_SCHEMA=1`, каналы 0/1/2,
  `MAX_MESSAGE_BYTES=16384`, `MAX_PLAYERS=4`, `MIN_PLAYERS=2`, порты 45454/45455,
  коды отказа, типы сообщений, `PALETTE_IDS`), `encode/decode` (ограничение размера,
  проверка UTF-8, объекта и `t`), `check_compat`, `build_snapshot`/`validate_snapshot`/
  `decode_snapshot`, `make_input_mask`/`held_from_mask`, `as_int`/`as_number`,
  `validate_color_id`, `palette_ids`. Целые поля принимают int и целочисленный float.
* `net_transport.gd` — базовый интерфейс `NetTransport` (сигналы `message_received`,
  `peer_connected`, `peer_disconnected`, `connection_failed`; `host`, `join`, `close`,
  `poll`, `send`, `connected_peers`, `local_port`, `is_active`).
* `loopback_transport.gd` — `LoopbackTransport` + вложенный `Hub`: детерминированное
  время (`advance(delta_ms)` только двигает время; `poll()` — no-op), `latency_ms`,
  `jitter_ms`, `loss`, `duplicate`, `seed_value`; надёжные каналы 0/2 — FIFO без
  потерь/дублей, канал 1 — потери/дубли/джиттер/переупорядочивание по seeded RNG.
  `host(port, max_clients, security := {})` где `max_clients` — число гостей; id гостей 2,3,4…;
  `connection_failed("lobby_full"|"connection_refused")` на отказ.
* `enet_transport.gd` — боевой адаптер на `ENetConnection`/`ENetPacketPeer` с
  обязательным DTLS. Хост передаёт эфемерную identity `{key, cert}`, гость — закреплённый
  `{cert_pem, sequence}`; оба поля обязательны: один сертификат лобби и шесть индексов,
  совпадающих с выведенной из него последовательностью. Без security, неподходящего
  сертификата или `sequence` метод возвращает ошибку. `poll(delta)`
  опрашивает `service(0)` до `EVENT_NONE`; канал 0/2 — reliable, 1 — unreliable sequenced
  (`flags = 0`, не `FLAG_UNSEQUENCED`). Peer id назначает транспорт; закрытие хоста
  уведомляет гостей, а у клиента есть собственный таймаут DTLS. `client_unsafe()`
  запрещён. Сокеты localhost и негативные сценарии проверены в `run_net_checks.gd`.
* `lan_security.gd` — эфемерная идентичность, строгая проверка одного PEM/DER-сертификата,
  SHA-256, последовательность из шести фруктов (зависит только от cert DER) и разбор
  identity-пакетов. `parse_single_certificate()` возвращает нормализованный PEM, DER,
  `X509Certificate` и последовательность; тот же `X509Certificate` передаётся в
  `TLSOptions.client()`. `lan_identity_client.gd` — UDP-клиент сертификата с
  nonce, ретраями/таймаутом/отменой.
* `lan_discovery.gd` — responder/browser UDP 45455, TTL 3 с, интервал запроса 1 с;
  на том же сокете — unicast-выдача сертификата лобби с rate limit, независимая от
  broadcast-флага `enabled`;
  эфемерный порт браузера, `browser_targets` (по умолчанию `["255.255.255.255"]`),
  валидация записей, дедупликация по `address:port`. Публичные методы: `start_responder`,
  `set_enabled`, `set_lobby`, `disable_lobby`, `stop_responder`, `is_responder_active`,
  `build_response_for_request`, `start_browser`, `stop_browser`, `is_browser_active`,
  `get_browser_port`, `send_query`, `ingest_discovery_packet`, `add_game_record`,
  `expire`, `get_games`, `get_record_count`, `clear_records`, `poll(delta)`.
* `network_session.gd` — `NetworkSession` (RefCounted): лобби и матч-протокол поверх
  `NetTransport`, без мира/правил/UI. Настройка: `setup_host(transport, local_info,
  host_label := "Хозяин")`, `setup_guest(transport, local_info, preferred_color)`,
  `join(address, port)`, `poll(delta)` (детерминированные таймеры от накопленного delta).
  `local_info = {protocol, app_build_id, content_fingerprint}`.
  * Хост-методы: `host_set_timer(enabled)`, `host_request_color(color_id) -> {ok, code}`,
    `host_start_match() -> {ok, error?, match_id?, generation?, roster?}`,
    `host_level_loaded(generation, level)`, `host_run_started() -> bool` (только после
    `all_loaded` и успешного Go `level.ready`), `host_pause_confirmed()`,
    `host_resume_confirmed()`, `host_begin_next_level(level, timer_enabled)`,
    `host_cancel_start(reason)`, `host_publish_snapshot(players, platforms, items,
    collected, shared_state, rules_state, rules_revision := 0) -> bool`,
    `host_send_event(type, fields := {}) -> bool`, `host_finish(kind, reason, players)`
    (`kind`: `"ended"|"cancelled"`), `host_close_lobby(reason := "host_closed_lobby")`,
    `take_host_input(player_id) -> {held, pressed}`, `get_roster()`, `get_final_payload()`,
    `host.shutdown()`.
  * Гость-методы: `guest_set_ready(ready)`, `guest_request_color(color_id)`,
    `guest_level_loaded(generation, level)`, `guest_send_input(held)`,
    `guest_press_jump(kind)`, `guest_leave()`, `shutdown()`; геттеры:
    `get_phase()`, `get_generation()`, `get_phase_revision()`, `get_server_tick()`,
    `get_match_id()`, `get_local_player_id()`, `get_local_color()`, `get_lobby_state()`,
    `get_last_snapshot()`, `get_last_final_result()`, `get_last_error()`,
    `get_connected_count()`, `get_roster_from_lobby()`, `is_active()`.
  * Сигналы: `lobby_updated(state)`, `joined(player_id, color, lobby_state)`,
    `join_rejected(code, message)`, `lobby_closed(reason)`, `returned_to_lobby(reason)`,
    `start_aborted(reason)`, `host_match_started(match_id, generation, roster,
    timer_enabled, level)`, `match_start_received(match_id, generation, roster,
    timer_enabled)`, `level_load_requested(generation, level, roster, timer_enabled)`,
    `all_loaded(generation, level)`, `run_started(generation, server_tick,
    phase_revision)`, `snapshot_received(snapshot)`, `game_event_received(event)`,
    `paused_received(...)`, `resumed_received(...)`, `match_ended_received(result)`,
    `match_cancelled_received(result)`, `final_acked(player_id)`, `peer_left(player_id,
    reason)`, `loading_timeout(player_id)`, `host_error(message)`, `transport_error(message)`,
    `session_closed(reason)`, `match_closed()`.
  * Фазы: `LOBBY`, `STARTING`, `RUNNING`, `PAUSED`, `LOADING_NEXT`, `FINISHING`,
    `CLOSED`; гость дополнительно `LOADING` (локальная загрузка уровня), `FINISHED`
    (после финального события) и `"JOINING"` на время рукопожатия.
  * Таймеры (мс): `JOIN_TIMEOUT_MS=5000`, `LOAD_TIMEOUT_MS=10000`,
    `INPUT_HOLD_MS=250`, `SILENCE_TIMEOUT_MS=5000`, `FINAL_ACK_TIMEOUT_MS=2000`,
    `PING_INTERVAL_MS=1000`. Закрытие лобби держит транспорт 300 мс для доставки
    `match_cancelled`.
  * Инварианты: хост — единственный источник `generation`, `match_id`, состава, цветов
    и `phase_revision`; гость фильтрует по поколению/фазе/тика́м (§13 `protocol.md`);
    `player_id` и цвет не меняются в матче; `LOBBY` → `STARTING` только при ≥2
    подключённых и готовых гостях; любой уход/таймаут гостя в `STARTING` отменяет первый
    старт и возвращает в лобби; в `LOADING_NEXT` таймаут исключает только гостя;
    `FINISHING` ждёт acks ≤2 с и только потом закрывает ENet; `FINISHED` у гостя
    поглощающая.
* `host_rules.gd` — `HostRulesAdapter` (RefCounted): обёртка над отдельным
  `SessionClient` хоста для `coop.*`. `setup(session_client, snapshot_interval := 0.1)`;
  `start(timer_enabled, player_ids, callback)`; `send_fact(command, callback) -> bool`;
  обёртки `send_pause`, `send_resume`, `send_level_ready`, `send_player_left`;
  `poll(delta)` (опрос `coop.snapshot` ~10 Гц через `send_coop_snapshot`);
  `get_view()`, `get_rules_revision()`, `get_status()`, `is_idle()`, `is_terminal()`,
  `is_desynced()`, `has_pending()`, `pending_count()`, `get_pending_types()`,
  `clear_queue(reason := "superseded")`, `close(callback)`, `force_terminal(reason)`.
  Сигналы: `view_changed(view)`, `command_result(result)` (успешный ответ мутации, с
  `events`/`accepted`), `waiting_level(view)`, `match_result(kind, view)` (`kind` =
  `"victory"|"game_over"|"cancelled"`), `desync(message)`, `command_failed(type, error)`,
  `transport_problem(message)`. Поведение: одна мутация в полёте, FIFO, без повторов;
  ошибки `invalid_state`/`invalid_params` разрешаются только свежим `coop.snapshot`
  (объяснимая гонка → штатный результат; необъяснимая → `desync`); терминал/`waiting_level`
  очищают очередь; факты в `waiting_level` отклоняются локально (`invalid_state`), пока
  не начат новый уровень; `poll` останавливается после терминала.

Тесты: `godot/tests/run_net_checks.gd` (протокол, политика имени, loopback/fault injection,
ENet smoke на localhost, discovery — 403 проверки), `godot/tests/run_rules_checks.gd` (`HostRulesAdapter`,
`SessionClient` v3, реальный sidecar — 1082 проверки), `godot/tests/run_multiplayer_checks.gd`
(`NetworkSession`: лобби/цвета/совместимость/барьер/фильтрация/ввод/прыжки/пауза/
таймауты/финал/fsm/fault injection, имена и их fallback; `NetworkWorld` host/guest; экраны
настроек/диалога имени/лобби/подключения/итогов/паузы, 23-уровневый цикл сессии и
бюджетные замеры, ввод всех допустимых символов с клавиатуры, компоновка
кооперативного HUD и прозрачность его плашек — 1181 проверка),
`godot/tests/run_lan_e2e_checks.gd` (два App, реальный ENet и реальные Go sidecar'ы на
localhost, имена в лобби/HUD/тегах/итогах, наследование прозрачности HUD в LAN — 181 проверка)
и `godot/tests/run_lan_23levels_checks.gd`
(test-only ускоритель всех 23 уровней через реальный сетевой цикл и Go, 226 проверок).
Визуальный слой «Стикербук Сони» и его контракт проверяет
`godot/tests/run_ui_kit_checks.gd` (76 проверок; описание — §8),
`godot/tests/run_saves_checks.gd` (185 проверок одиночных сохранений) и
`godot/tests/run_settings_checks.gd` (125 проверок файла настроек, пути, debounce,
загрузки, выхода, сброса и модального подтверждения). Все они входят в цикл
`tools/test.sh` вместе с `run_core_checks.gd`, `run_world_checks.gd` и `run_all.gd`.

### 7.4. Интеграция: `NetworkWorld` и `NetworkFlow`

Файлы добавлены после первичной фиксации §7.1–§7.3; краткое описание фактического API
(сверяться с кодом, если он ещё меняется):

* `godot/world/network_world.gd` — `NetworkWorld extends Node2D`, отдельный от
  `GameWorld`; строит уровень через `LevelLoader.build(..., create_player=false)` и
  создаёт кошек по ростеру (`Player` с палитрами из ростера). Режимы:
  * хост: `configure_host(catalog, level_number, roster, local_player_id, input_router,
    rules, net, audio, match_id := "")`. Симуляция — `host_tick(dt)`: платформы тикают
    один раз, затем `Player.tick` для играющих кошек в порядке `player_id`; вход
    хозяина — из `InputRouter`, гостей — `net.take_host_input(player_id)`; факты
    (падение → выход → подбор) отправляются через `rules.send_fact(...)` не более одного
    ожидающего факта на игрока; занятые предметы помечаются сразу; лишние сердца
    возвращаются (`accepted.hearts`); стена снимается по `CoopView`. Ожидающие
    `fall`/`exit` блокируют кошку. Сигналы: `snapshot_fields(fields, rules_revision)`
    (хост публикует снимок), `world_event(type, fields)` (для `host_send_event`),
    `local_eliminated(player_id)`, `local_at_exit(player_id)`, `level_built()`,
    `build_failed(message)`. Методы: `apply_rules_view(view)`,
    `get_host_snapshot_fields()`, `get_rules_view()`, `is_awaiting_fact(player_id := 0)`,
    `set_active(active)`, `set_overlay_text(text)`, `get_overlay_text()`,
    `unlock_wall()`, `is_wall_unlocked()`.
  * гость: `configure_guest(catalog, level_number, roster, local_player_id,
    input_router, net, audio)`; физика не симулируется. `apply_snapshot(snapshot)`
    применяет снимок к представлению; удалённые объекты/кошки интерполируются по
    playout-часам (`advance_replica(delta_ms)`, `PLAYOUT_MIN_MS=50`,
    `PLAYOUT_MAX_MS=150`, буфер снимков — до 12); своя кошка — по последнему снимку.
    Гость отправляет ввод (`net.guest_send_input(held)`) и прыжки
    (`net.guest_press_jump(kind)`) из своего физического тика; `InputRouter`
    сбрасывается при смене фазы (пауза/возобновление/загрузка). Методы для тестов/UI:
    `discover_players()`, `get_player_node(id)`, `get_player_position(id)`,
    `get_replica_stats()`, `get_hud_snapshot()`, `toggle_minimap()`,
    `is_minimap_open()`.
  * HUD/миникарта/подписи над кошками — расширения `hud.gd`/`minimap.gd` с
    кооперативным режимом (личные жизни/очки/статусы в `rules_state`, маркеры всех
    живых кошек, выделение локальной); см. фактический код.
* `godot/app/network_flow.gd` — `NetworkFlow` (создаётся `App`, не autoload):
  `setup(app)`; `poll_network(delta_ms)` (вызывается из `App._process`); владеет
  `NetTransport` (ENet или Loopback — фабрика `_new_transport`), `NetworkSession`,
  отдельным `ProcessSupervisor` + `SessionClient` хоста и `HostRulesAdapter`,
  `LanDiscovery` и `NetworkWorld`. Публичное API для экранов/тестов:
  `create_lobby(port := 45454, timer_enabled := false, discovery_port := 45455,
  enable_discovery := true, player_name := "") -> Dictionary` (генерирует эфемерную
  identity; без свободного 45455 лобби не открывается),
  `begin_join(address, port, preferred_color := "orange", player_name := "",
  identity_port := -1) -> Dictionary` (только получение сертификата),
  `confirm_join() -> Dictionary` (запуск закреплённого DTLS после подтверждения),
  `cancel_join()`, `has_pending_join()`, `start_browser(discovery_port := 45455)`,
  `stop_browser()`, `get_discovered_games()`, `is_browser_active()`,
  `get_host_sequence()`, `get_host_identity_cert_pem()`, `get_local_addresses()`,
  `get_discovery_warning()`, `get_lobby_state()`, `get_mode()`, `get_world()`,
  `get_session()`, `get_rules()`, `get_transport()`, `get_phase()`,
  `host_set_timer(enabled)`, `host_request_color(color_id)`, `host_start_match()`,
  `host_cancel_start()`, `host_close_lobby()`, `host_pause()`, `host_resume()`,
  `host_abort_match(reason := "host_aborted")`, `host_disconnect()`,
  `guest_set_ready(ready)`, `guest_request_color(color_id)`, `guest_leave()`,
  `shutdown()`. Сигналы: `lobby_changed(state)`, `status_message(text)`,
  `join_identity_ready(sequence, host_label, address, port)`, `join_failed(code, message)`,
  `world_ready(world, level)`, `match_running()`,
  `paused_for_ui()`, `resumed_for_ui()`, `match_result_for_ui(kind, reason, players)`,
  `network_error(message)`, `flow_closed(reason)`, `discovered_games_changed(games)`.
  Оркестратор: лобби/цвета/готовность → `NetworkSession`; `start_match` → Go
  `coop.create`, сборка мира хоста/гостя, барьер `level_loaded` → Go `level.ready` →
  `host_run_started`/`run_started`; `world.snapshot_fields` → `host_publish_snapshot`;
  `world.world_event` → `host_send_event`; `rules.command_result`/`view_changed` →
  применение `CoopView` и рассылка событий; `waiting_level` → следующий барьер
  (`host_begin_next_level`); `match_result`/`host_finish` → доставка финала; уходы
  `peer_left` → Go `player.left`; ошибки/desync → отмена матча. При закрытии
  освобождает транспорт, discovery, таймеры, Go-процесс и мир.
  * Хост создаёт транспорт с одним дополнительным «ожидающим» слотом сверх 3 гостей
    (4), чтобы гость, пришедший в полное лобби, получил протокольный
    `join_rejected{lobby_full}`, а не обрыв соединения ENet.
  * `local_info` для рукопожатия строится из `godot/content/build_info.json`
    (`_get_local_info()`): `{protocol: LAN_PROTOCOL, app_build_id, content_fingerprint}`.
* `godot/screens/lobby_screen.gd` — общий экран лобби для хоста и гостя
  (`var app`, `var flow`, `var role := "host"`): `apply_state(state)` показывает игроков
  (подпись/цвет/готовность/метка хоста), адрес и порт (`get_address_text()`), у хоста —
  блок «Фрукты для сверки» (`FruitSequenceView`) из identity текущего лобби, статус и
  предупреждение об автодетекте; кнопки хоста «Начать игру»/«Закрыть лобби», переключатель
  таймера, выбор свободного цвета; для гостя «Готов»/«Не готов», цвет и «Выйти».
  Геттеры для тестов: `get_title_text()`, `get_status_text()`, `get_address_text()`,
  `get_start_button()`, `get_close_button()`, `get_ready_button()`, `get_leave_button()`,
  `get_timer_toggle()`, `get_color_button(id)`, `get_fruit_panel()`,
  `get_fruit_sequence_view()`, `gameplay()`.
* `godot/screens/network_join.gd` — экран подключения гостя (`app`, `flow`): список
  найденных лобби (до 6 кнопок, `games_changed` → `_on_games_changed`), ручной ввод
  IPv4+порта (`LineEdit`), кнопка «Подключиться», «Назад», статус ошибок/таймаута,
  оверлей сверки фруктов (`join_identity_ready` → подтверждение/отмена; до подтверждения
  ENet не создаётся; `_on_join_failed`). Геттеры: `get_status_text()`, `get_ip_field()`,
  `get_port_field()`,
  `get_connect_button()`, `get_back_button()`, `get_game_buttons()`,
  `get_list_label_text()`, `is_pairing_visible()`, `get_pairing_sequence_view()`,
  `get_pairing_sequence()`, `get_pairing_confirm_button()`, `get_pairing_cancel_button()`.
* Тесты: `godot/tests/run_rules_checks.gd` — `HostRulesAdapter` против фейкового
  `SessionClient` (FIFO, один запрос в полёте, приоритетный snapshot, очистка очереди,
  разбор гонок `invalid_state`/`invalid_params`, desync) и `SessionClient` v3 против
  фейкового supervisor (hello v3, `coop.*`, рост seq, приоритет snapshot, busy,
  отбрасывание очереди при `create_coop`), плюс короткий прогон против реального Go
  sidecar. `run_multiplayer_checks.gd` покрывает `NetworkSession`, `NetworkWorld`,
  экраны, цикл 23 уровней через сессию и бюджеты (размеры снимка/ввода и p95 тика/
  применения), `run_lan_e2e_checks.gd` — сквозной сценарий двух App с реальным ENet и Go,
  `run_lan_23levels_checks.gd` — ускоренное прохождение всех 23 уровней. Все наборы
  входят в `tools/test.sh`.

* `App.request_network_create()/request_network_join()` подключены к кнопкам
  «Создать игру»/«Подключиться» в настройках: при наличии одиночной партии сначала
  показывается подтверждение, затем одиночный мир и sidecar закрываются, создаётся
  `NetworkFlow` (хост — отдельный Go-процесс; гость — без сетевого sidecar) и
  открывается экран лобби или подключения. Хост ставит паузу/завершает матч для всех,
  гость может только выйти. Итоговая таблица кооператива показывается
  `ResultScreen.configure_coop()` и сохраняется после закрытия ENet; после «В меню»
  flow и сетевые ресурсы освобождаются, одиночная игра снова запускается.
* **Настройки во время LAN-матча.** `NetworkPauseScreen.configure(flow, is_host,
  guest_paused, can_open_settings)` показывает кнопку «Настройки» в окне «Пауза» хоста
  (фаза `PAUSED`) и у гостя в окнах `PAUSED`/`RUNNING`; в окне отмены загрузки
  (`STARTING`/`LOADING_NEXT`) её нет. Кнопка вызывает
  `App.open_network_preferences()`; возврат идёт через `App.close_preferences()` по
  текущей фазе. В сетевом контексте доступны громкость музыки/эффектов, прозрачность
  HUD (локально, через `NetworkFlow.set_hud_opacity`), полный экран и VSync; подключение,
  порт, палитра и таймер заблокированы с пояснениями. Таймер текущего матча остаётся
  зафиксированным на старте, `preferences["timer_enabled"]` не меняется. Хост в
  `RUNNING` настройки не открывает; гость в `RUNNING` открывает их локальным оверлеем,
  матч продолжается без его ввода.

### 7.5. Контент: палитры и `build_info.json`

* `internal/content/palette.go` — `CatPalette{ID,Title,Shadow,Main,Light}`,
  `DefaultPalettes()` (6 штук в фиксированном порядке), `PaletteOrange = "orange"`.
  Реколор: три тона шерсти по роли заменяются точечно (индексная замена), контур
  `#222034`, крем `#D8BBA7`, альфа-маска и силуэт не меняются. Выход — PNG color type 3,
  `image.Paletted`, ровно 6 записей палитры (transparent, outline, cream, shadow, main,
  light), bit depth ≤ 8; полупрозрачные пиксели и неизвестные непрозрачные цвета
  источника — ошибка сборки. Генерируются 5 новых палитр × 48 кадров = 240 PNG в
  `godot/assets/tilesets/cat/<id>/cat_{idle,walk}N.png`; orange переиспользует старые
  `cat_*`.
* `internal/content/buildinfo.go` — `BuildInfo{Schema, ContentVersion,
  ContentFingerprint, AppBuildID}`, `NewBuildInfo(fingerprint, source)`,
  `ValidateBuildInfo`, `AppBuildID(source)` = `<AppVersion>+protocol.<ProtocolVersion>+<commit>`
  (без ОС/бинарника). Fingerprint — SHA-256 по отсортированному списку пар
  «логический путь + SHA-256 содержимого» для `content/gameplay.json`,
  `content/manifest.json`, всех `content/levels/*.json` и всех выходных ассетов
  (`assets/**`, включая 240 PNG палитр). Слои/миникарты, `.import`/`.uid` и сам
  `build_info.json` в хеш не входят. Генерируются `godot/content/build_info.json` и
  `internal/content/embedded/build_info.json`; `EmbeddedBuildInfo()` читает встроенную
  копию; `CheckOutputs`/`WriteOutputs`/`-check` проверяют/пишут оба файла.
* `Output.Assets` включает сгенерированные PNG (321 ассет всего: 81 исходный + 240
  палитр). `WriteOutputs` больше не удаляет `*.import`/`*.uid` в управляемых каталогах
  (синхронизирует только управляемые файлы), поэтому `sonya-convert -check` совместим с
  `godot --import`.
* Тесты: `internal/content/palette_test.go` (все 6×48 кадров: размер, индексированный
  PNG, альфа-маска, контур/крем, набор цветов; 240 файлов; `gameplay.player.palettes`;
  golden hitboxes; детерминизм и чувствительность fingerprint; build_info) и
  обновлённые тесты конвертера/выходов/golden.

## 8. Визуальный слой «Стикербук Сони» (реализовано)

Выбран вариант **B** из `../ui.md`: интерфейс вне уровня — яркая страница альбома с
солнцем, облаками, флажками, следами лапок, цветами и конфетти; поверхности — кремовые
карточки-стикеры с толстой обводкой и жёсткой блочной тенью. В игре HUD и миникарта
остаются тёмными и читаемыми на любом фоне. Подробное описание, галерея и таблица
контраста — [ui-stickerbook.md](ui-stickerbook.md).

* **Тема и компоненты.** `godot/screens/ui_kit.gd` — единые токены, шрифты Roboto +
  PixelOperator8-Bold, роли кнопок (`primary`, `secondary`, `mint`, `sun`, `violet`,
  `danger`, `quiet`, `palette`), disabled-состояния, поля, слайдеры, переключатели,
  бейджи, баннеры, карточки, двойное фокусное кольцо. Новые вспомогательные скрипты:
  `sticker_panel.gd`, `sticker_button.gd`, `sticker_glyph.gd`,
  `sticker_focus_ring.gd`, `sticker_backdrop.gd`. Иконки и фоны рисуются кодом, новых
  внешних ассетов и изменений контентного конвейера нет.
* **Экраны.** Перерисованы `main_menu.gd`, `preferences.gd`,
  `player_name_dialog.gd`, `error_overlay.gd`, `lobby_screen.gd`,
  `network_join.gd`, `network_pause.gd`, `result_screen.gd`. Лобби использует
  структурированные строки-карточки (цвет, имя, бейджи «ВЫ»/«ХОЗЯИН»/«ГОСТЬ»,
  готовность и пустые слоты), подключение — две равноправные карточки (найденные лобби
  и ручной IPv4:port), итоги — таблицу с колонками, сортировкой и локальной строкой на
  солнечной подложке. Публичные getters, тексты кнопок, фокусные цепочки, модальный
  focus trap и строковые представления `get_player_row_text()`/`get_coop_rows()`
  сохранены; старые проверки UI проходят без послаблений.
* **HUD и миникарта.** Верхняя строка счётчиков переработана в обоих режимах: подписи
  «МОНЕТЫ»/«ФРУКТЫ» удалены, иконки монеты/фрукта увеличены с 26/32 до 40/44 px,
  плашки ресурсов стали 220×68 (в соло — друг под другом с зазором 12 px, в LAN — рядом
  с зазором 16 px), между иконкой и числом 20–22 px, между Score/Lvl/Timer — 16 px.
  Сердца увеличены с 28 до 42 px (в 1.5 раза), шаг 44 px; плашка HeartsPlate
  расширена с 232×68 до 332×68 (x=1104) и осталась прижата к правому краю. Соло
  Score/Lvl/Timer собраны в центрированную группу (`x=342/618/804`, зазоры 16 px,
  внешние поля по 110 px); миникарта осталась на прежнем месте. В кооперативе общие
  монеты, фрукты, уровень и таймер образуют один ряд (`y=22`, высота 68), а под ними
  слева расположена компактная скруглённая панель команды с колонками «маркер / цвет /
  имя / сердца / очки / статус». Ширина каждой колонки равна самой длинной видимой
  ячейке, ширина панели — их сумме плюс фиксированные 20 px слева и справа; высота
  зависит от числа видимых игроков (2 — 78 px, 4 — 134 px). Длинные имена, счёт и
  статусы не обрезаются. Квадратный слой `CoopBackdrop` удалён; у панели одна мягкая
  скруглённая тень. Верхний правый угол остаётся свободным для миникарты. У миникарты —
  тёмная рамка с заголовком; чёрная рамка-совместимость, размеры и маркеры прежние.
  Прозрачность фона этих плашек и рамки миникарты задаётся настройкой
  `hud_transparency` (opacity 0.92 по умолчанию, диапазон 0.2..1.0; текст, иконки,
  акцентные полосы и рамки остаются непрозрачными). Публичные
  `get_coop_row()`/`get_coop_label_text()` сохранены.
* **Контраст и доступность.** Navy на card 12,37:1; белый на coral 4,93:1; navy на
  mint 5,29:1; navy на sun 8,55:1; белый на violet 5,32:1; disabled.ink на
  disabled.bg 6,59:1. Состояния продублированы текстом/формой (`✓`, `▶`, «занят»,
  «ВЫ», «ГОТОВ», «НЕ ГОТОВ», «Вкл/Выкл»), а не только цветом. Постоянных анимаций нет.
* **Проверки и эталоны.** `godot/tests/run_ui_kit_checks.gd` (77 проверок, входит в
  `tools/test.sh`) проверяет токены, WCAG-пары, шрифты, сгенерированные текстуры,
  стикер-компоненты, шесть палитр/стикеров, вписывание итогов для 4 игроков и размеры
  24 PNG. `capture_screens.gd` снимает 24 эталона 1440×960 (включая ошибку имени,
  подключение, экран сверки фруктов и лобби хозяина с блоком «Фрукты для сверки»,
  общую паузу, сетевые настройки поверх идущего матча, подтверждение сброса настроек,
  экран ошибки, сохранения и одиночный диалог имени) и на HiDPI
  приводит кадр к 1440×960;
  скриншоты «до» — в `docs/screenshots/baseline/`.
* **Границы.** Go-sidecar, правила, физика, LAN-протокол и состав HUD-данных не
  менялись. Ручной LAN-гейт M7 на физических ПК и плейтест с 5–8 участниками остаются
  внешними проверками (см. `docs/parity-report.md` §7).

## 9. Папка данных, bootstrap, мастер и релизная упаковка (реализовано, 0.9.0)

### 9.1. `godot/app/data_dir_store.gd` — `class_name DataDirStore extends RefCounted`

Хранит **только путь** к папке данных в отдельном `bootstrap.json`:

```json
{ "schema_version": 1, "data_dir": "/абсолютный/путь/к/данным" }
```

Расположение bootstrap (не зависит от выбранной папки и переживает переустановку):

| ОС | Путь |
|---|---|
| Windows | `%APPDATA%\SonyaAdventures\bootstrap.json` |
| macOS | `~/Library/Application Support/SonyaAdventures/bootstrap.json` |
| Linux | `${XDG_CONFIG_HOME:-~/.config}/sonya-adventures/bootstrap.json` |
| Разработка/тесты | точный путь из `SONYA_BOOTSTRAP_PATH` (меняет только сам файл) |

Содержимое выбранной папки: `saves/<id>/meta.json` + миниатюры (формат `SaveStore`
не менялся), `settings.json` (формат `SettingsStore` не менялся) и маркер
`.sonya-data.json` (`schema_version: 1`, `created_by: "sonya-adventures"`,
`app_version`). Маркер — обязательное условие для удаления данных удалителем и для
отката.

Ключевые константы и API:

* `SCHEMA_VERSION = 1`, `MARKER_NAME = ".sonya-data.json"`,
  `MIN_DATA_FREE_BYTES = 64 * 1024 * 1024`.
* `resolve_bootstrap_path(platform_name := "", env := {})` — путь bootstrap для
  Windows/macOS/Linux с учётом `SONYA_BOOTSTRAP_PATH`; `env` позволяет тестам
  подменять `HOME`/`APPDATA`/`XDG_CONFIG_HOME`/`SYSTEMROOT` без изменения окружения.
* `env_override_present(env := {})` — выставлены `SONYA_SAVE_DIR` или
  `SONYA_SETTINGS_PATH`.
* `default_data_dir()` — `ProjectSettings.globalize_path("user://")` без хвостового
  разделителя (совместимость с сохранениями 0.8.0), `legacy_settings_path(save_root)` —
  старое правило «settings.json рядом с saves/».
* `validate_data_dir(path, platform_name := "", env := {})` → `{ok, error, abs_path}`:
  только абсолютный нативный путь (никаких `user://`, `res://`, относительных и `~`),
  не корень диска/ФС, не домашний каталог и не его родитель, не системный каталог
  (`/etc`, `/usr`, `/bin`, `/System`, `%SystemRoot%`, `Program Files`, `ProgramData`,
  `Program Files (x86)` и т.п.; `/var`, `/tmp`, `/opt` запрещены только сами по себе —
  временные/data-подкаталоги в них разрешены).
* `read_bootstrap()` → `{ok, data:{schema_version,data_dir}, error, warnings, source}`;
  `source` ∈ `primary|backup|missing|invalid`. Битый/нечитаемый primary не применяется:
  при валидном `<file>.bak` используется резерв с предупреждением, иначе `source=invalid`.
  Проверяются JSON-объект, `schema_version == 1`, строковый абсолютный `data_dir` и
  `validate_data_dir`.
* `write_bootstrap(data_dir)` — атомарно (`<file>.tmp` → проверка JSON → `<file>.bak` →
  rename → проверка → удаление `.bak`); возвращает `{ok, error}`, при ошибке старый
  файл не теряется.
* `read_marker(data_dir)`, `write_marker(data_dir, app_version := "")` — маркер с
  проверкой `schema_version`/`created_by`, атомарная запись `.tmp`.
* `inspect_data_dir(path, platform_name := "", env := {}, extra_bytes := 0)` —
  только чтение: `ok/error/abs_path/exists/writable/writable_checked/saves_count/
  has_settings/has_saves/has_marker/marker_valid/has_data/is_empty/used_bytes/
  free_bytes/free_bytes_available/required_bytes/free_ok`. Сохранением считается
  каталог `saves/<id>` с `meta.json`. Свободное место:
  `DirAccess.open(ближайший существующий предок).get_space_left()`; если API недоступен —
  `free_bytes_available=false`, `free_ok=true` (без ложной блокировки, UI предупреждает).
  `required_bytes = MIN_DATA_FREE_BYTES + max(0, extra_bytes)`.
* `ensure_data_dir(path, app_version := "", platform_name := "", env := {}, extra_bytes := 0)`
  — проверяет путь/права/место, создаёт папку и `saves/`, пишет маркер; ошибки
  возвращаются как `{ok:false, error}`, приложение не падает.
* `migrate_data_dir(from_dir, to_dir, app_version := "", ...)` — только для пустой
  целевой папки без данных (`saves/`, `settings.json`, маркера): копирует
  `settings.json` и `saves/` в `<to_dir>/.sonya-staging-*`, сверяет количество файлов,
  размеры и SHA-256 каждого файла, переносит в целевую папку, пишет маркер и только
  тогда возвращает `ok:true`; при любой ошибке созданное в целевой папке удаляется,
  исходная папка не трогается (`{ok:false, reason, error}`; reason ∈ `same|nested|
  invalid_source|invalid_target|source_missing|has_data|not_writable|no_space|
  mkdir_failed|staging_failed|copy_failed`). `rollback_migration(target_dir)` удаляет
  скопированные `saves/`, `settings.json`, маркер и staging (нужно, если запись
  `bootstrap.json` не удалась после успешной миграции).
* `resolve_startup(env := {}, platform_name := "")` → `{mode, save_root,
  settings_path, data_dir, bootstrap, error, ...}`:

| Условие | mode | save_root | settings_path |
|---|---|---|---|
| `SONYA_SAVE_DIR` и/или `SONYA_SETTINGS_PATH` заданы | `env` | `SONYA_SAVE_DIR` или `user://saves` | `SONYA_SETTINGS_PATH` или `legacy_settings_path(save_root)` |
| Нет env, bootstrap валиден, папка существует и доступна на запись | `bootstrap` | `<data_dir>/saves` | `<data_dir>/settings.json` |
| Нет env, bootstrap отсутствует/невалиден | `wizard` | — | — |
| Нет env, bootstrap валиден, но папка пропала/недоступна/не каталог | `recovery` | — | — |

  `SONYA_BOOTSTRAP_PATH` меняет только местоположение bootstrap и не включает мастер
  сам по себе; `SONYA_SAVE_DIR`/`SONYA_SETTINGS_PATH` имеют приоритет и мастер не
  показывают (существующие тесты и `tools/test.sh` продолжают работать как раньше).

### 9.2. `App` (`godot/app/app.gd`)

* Новые поля: `data_dir_store` (`DataDirStore`), `data_dir_notice` (одноразовое
  сообщение для «Настроек»), внутренние `_data_dir`, `_data_dir_mode`
  (`env|bootstrap|wizard|recovery`), `_startup_finished`, `_startup_resolution`.
* `_ready()`: `InputSetup` → `ContentCatalog`/`gameplay` → `_build_ui_layer()` →
  `DataDirStore.resolve_startup()` → режим `env`/`bootstrap`: `_init_persistence(...)` +
  `_finish_startup()`; режимы `wizard`/`recovery`: экран `data_dir_setup`
  (`_replace_ui_screen(..., "data_dir_setup")`), при этом `save_store`/`settings_store`
  остаются `null`, sidecar/аудио не запускаются, файлы не пишутся.
* `_init_persistence(save_root, settings_path, data_dir)` создаёт `SaveStore` и
  `SettingsStore`; `_finish_startup()` создаёт таймер сохранения настроек, читает
  `preferences`, `StartFrameRenderer`, `InputRouter`, `AudioService`, `ProcessSupervisor`
  и `SessionClient`, применяет `fullscreen`/`vsync`, включает `auto_accept_quit=false`
  и показывает главное меню (идемпотентно по `_startup_finished`).
* Публичные методы:
  * `submit_data_dir(path) -> {ok, error, data_dir?}` — «Продолжить» мастера: проверка,
    создание папки/маркера (`ensure_data_dir`), атомарная запись bootstrap,
    `_init_persistence`, `_finish_startup`; при ошибке мастер остаётся на экране, а
    метод возвращает `{ok:false, error}`.
  * `get_data_dir() -> String` — абсолютная фактическая папка (в env-режиме выводится
    из пути настроек/сохранений), `get_data_dir_mode()`, `get_bootstrap_store()`,
    `is_startup_finished()`.
  * `can_change_data_dir() -> {ok, reason, message}` — запрещает смену при
    `_startup_finished == false`, env-режиме (`reason="env"`), активном LAN
    (`_network_game_active`/живой `network_flow`, `reason="network"`) и активной/
    приостановленной партии (`_active_world`, `has_paused_run()`, запуск игры;
    `reason="game"`, текст «Выйдите в главное меню…»).
  * `prepare_data_dir_change(path) -> {ok, error, mode, abs_path, info?, warning?}` —
    проверки до копирования: валидность пути, не та же папка, не вложенная/родительская,
    права, свободное место (`dir_size(current)` как `extra_bytes`); папка с данными →
    `mode="use_existing"` (без слияния), пустая → `mode="move"`.
  * `apply_data_dir_change(path, mode := "move") -> {ok, error, old_dir, data_dir, mode,
    copied_files?, copied_bytes?}` — для `move`: `flush_preferences()`, staging-миграция,
    затем атомарный bootstrap; если запись bootstrap не удалась —
    `rollback_migration(target)`, старые stores и папка остаются активными. Для
    `use_existing`: `ensure_data_dir` + bootstrap. После успеха
    `_reinit_persistence_after_change()` пересоздаёт stores, перечитывает `settings.json`
    из новой папки и применяет настройки (звук, экран, vsync, HUD, таймер, палитра),
    заполняет `data_dir_notice`; старая папка не удаляется.
* `quit_game()`/`_quit_after_save()` безопасны до завершения старта (аудио может быть
  `null`). Сброс настроек bootstrap не удаляет.

### 9.3. Экран `godot/screens/data_dir_setup.gd`

`configure(mode, default_path, error_text, resolution)` (до `add_child`), затем
`_ready()` строит экран в стиле «Стикербука»: заголовок (для recovery — «Папка данных
недоступна» с путём и причиной), поле пути `DataDirField`, кнопка «Обзор…»
(`FileDialog` в режиме папок, `use_native_dialog` вкл. вне headless; в headless диалог
не требуется — путь вводится в поле/программно), inline-строки: статус, найденные
сохранения/`settings.json`, свободное место, предупреждения (старые данные в прежней
`user://` остаются; мало места; API недоступен), ошибки; кнопки «Продолжить»
(disabled при невалидном пути/нехватке места/нет прав) и «Выход» (`app.quit_game()`);
Esc закрывает диалог/выходит. «Продолжить» вызывает `app.submit_data_dir(path)` и при
ошибке показывает её inline. Геттеры для тестов: `get_mode()`, `get_status()`,
`get_path_field()`, `get_path_value()`, `set_path_value(v)`, `get_browse_button()`,
`get_continue_button()`, `get_exit_button()`, `get_error_text()`, `get_warning_text()`,
`get_status_text()`, `get_existing_text()`, `get_space_text()`, `get_recovery_text()`,
`get_folder_dialog()`, `open_folder_dialog()`.

### 9.4. `PreferencesScreen` (`godot/screens/preferences.gd`)

* Вне сетевого контекста в правую карточку добавлена строка «Папка данных»: подпись,
  однострочный путь с обрезанием (`DataDirLabel`, полный путь в tooltip), кнопка
  «Изменить…» (`ChangeDataDirButton`) и строка-подсказка/уведомление `DataDirHint`.
  В сетевом контексте строка не создаётся (кнопка/подпись == `null`). Кнопка
  `disabled` с пояснением при `can_change_data_dir().ok == false` (партия/LAN/env).
* «Изменить…» открывает `FileDialog` (в headless ничего не делает — тесты вызывают
  `request_data_dir_change(path)`). `request_data_dir_change(path)` вызывает
  `app.prepare_data_dir_change`, при ошибке показывает `DataDirError`, при успехе —
  модальный диалог `DataDirDialog` (скрим, карточка): для `move` — «Перенести»,
  для `use_existing` — «Использовать эти данные» с предупреждением; «Отмена» ничего не
  меняет. Подтверждение вызывает `app.apply_data_dir_change`, при ошибке показывает её
  в диалоге, при успехе закрывает его и пересоздаёт экран (`app.open_preferences()`),
  чтобы контролы отражали настройки из новой папки; уведомление `data_dir_notice`
  показывается один раз в `DataDirHint` (старая папка осталась на месте).
* Геттеры: `get_data_dir_label()`, `get_change_data_dir_button()`,
  `get_data_dir_hint()`, `get_data_dir_error()`, `get_data_dir_dialog()`,
  `get_data_dir_dialog_confirm_button()`, `get_data_dir_dialog_cancel_button()`,
  `get_data_dir_dialog_error_text()`, `is_data_dir_dialog_open()`.
* Фокусная цепочка правой карточки дополнена кнопкой «Изменить…», если она активна;
  Esc сначала закрывает диалог смены папки.

### 9.5. Удалители и общие правила путей

* Windows: `tools/uninstaller/` — Go-хелпер (`main_windows.go`, `//go:build windows`)
  + общая логика `tools/uninstaller/internal/data` (пути bootstrap, разбор/валидация
  JSON, запрет корня/дома/системных каталогов, проверка маркера, keep/delete,
  идемпотентность). `uninstall.exe` копирует себя во временный каталог, спрашивает
  «Удалить также сохранения и настройки?» (по умолчанию «оставить»), запускает
  `msiexec /x <ProductCode>` и по явному выбору удаляет данные+`bootstrap.json`.
  Тестовые флаги `--test-mode --keep-data|--delete-data --bootstrap PATH`.
* Linux: `tools/uninstaller/linux-uninstall.sh` (POSIX sh) — ставится как
  `/usr/bin/sonya-adventures-uninstall` в `.deb` и кладётся рядом с AppImage как
  `sonya-adventures-uninstall.sh`; `dpkg -r` для deb, desktop-интеграция для AppImage,
  диалог zenity/kdialog или терминал, по умолчанию данные сохраняются; флаги
  `--keep-data`/`--delete-data`, неинтерактивно данные не удаляются.
* macOS: `tools/uninstaller/macos/` (`uninstall.sh` + `Info.plist` + `build.sh`) —
  исполняемый файл `Uninstall Sonya Adventures.app`; `osascript`-диалог «Оставить
  данные» (по умолчанию) / «Удалить данные» / «Отмена», удаление `.app` из
  `/Applications`/`~/Applications`, тестовый режим
  `--test-mode --app-path PATH (--keep-data|--delete-data) [--bootstrap PATH]`.
* Любой удалитель удаляет данные только при явном выборе, только если `data_dir`
  абсолютен, не `/`, не `$HOME`, не системный каталог и содержит
  `.sonya-data.json`; `bootstrap.json` удаляется только после успешного удаления
  данных. При «оставить» bootstrap сохраняется для переустановки.

### 9.6. Релизный конвейер и проверки

* `tools/release.sh` — единая точка входа (`--targets`, `--output`, `--sign`,
  `--require-signing`, `--skip-tests`, `--skip-docker`, `--clean`, `--bump`,
  `--manifest-only`, `--skip-manifest`, `--draft`). Версия — из
  `internal/buildinfo.AppVersion`; `tools/release/version_tool.py check|bump` сверяет
  `godot/project.godot`, `godot/export_presets.cfg`,
  `godot/content/build_info.json` и `internal/content/embedded/build_info.json`.
* `tools/release/common.sh` — `log/warn/die/require_cmd/version_from_buildinfo/
  sha256_file/release_commit/version4_from/record_artifact`; переменные `ROOT`,
  `VERSION`, `DIST_DIR`, `MANIFEST_PARTS_DIR`, `RELEASE_SIGN`,
  `RELEASE_REQUIRE_SIGNING`.
* `tools/release/manifest.py` — собирает `release-manifest.json` (schema 1: `version`,
  `commit`, `app_build_id`, `content_fingerprint`, `signing`, `minimum_os`,
  `icon_source` с SHA-256 `paw.png`, `icons[]`, `artifacts[]` с
  `name/platform/arch/kind/size/sha256/signed/notarized` и `required_bytes`,
  `files[]`) и `SHA256SUMS`; падает на пустых/лишних файлах dist, отсутствии
  платформенных видов (windows: msi; linux: appimage+deb+uninstaller; macos:
  pkg+dmg+appzip), несовпадении размеров/SHA-256 и при `--require-signing` с
  неподписанными артефактами.
* `tools/release/gen_icons.py` + `check_icons.py` — см. §8.5 плана и README:
  единственный исходник `paw.png`, stdlib Python 3, детерминированно, проверка
  `--check` в `tools/test.sh` и `tools/release.sh`.
* `godot/tests/run_data_dir_checks.gd` — новый набор (в `tools/test.sh`): пути
  bootstrap, `SONYA_BOOTSTRAP_PATH`, приоритет env → bootstrap → мастер, валидация
  путей (Unix и Windows), запись/резерв/битый JSON/schema, маркер, подсчёт сохранений,
  свободное место, миграция/откат, App в режимах bootstrap/env/мастер/recovery, мастер
  (первый запуск/повторный запуск/recovery/невалидный bootstrap), строка «Папка
  данных» в «Настройках», диалог переноса/использования, блокировка в партии/LAN/env и
  отсутствие строки в сетевом контексте.
* `tools/release/linux.sh`, `windows-msi.sh`, `macos.sh` пишут staging, проверяют
  содержимое smoke-скриптами (`tools/release/linux/smoke.sh`,
  `tools/release/windows/...`, `tools/release/macos/smoke.sh`) и только потом
  переносят артефакты в `DIST_DIR` + JSON-фрагменты в `MANIFEST_PARTS_DIR`.
* `.github/workflows/release.yml` — `workflow_dispatch` и тег `v*`: job `linux`
  (Docker-образ из `tools/release/docker/Dockerfile`), job `windows`
  (`windows-latest`, Go 1.27.5 + Python 3.12 + Godot 4.8/шаблоны + WiX 5.0.2,
  `release.sh --targets windows --skip-tests --skip-manifest`), job `macos`
  (`macos-14`, установка Godot+шаблонов, нативная сборка), job `publish` (сводит
  фрагменты, пишет манифест/checksums, публикует GitHub Release для тега).
  `tools/release.sh` на Windows Git Bash (MINGW/MSYS/CYGWIN) запускает
  `windows-msi.sh` нативно; Linux/Windows в Docker — для локальной macOS-сборки.
* `.gitignore` — `dist/`, ключи (`*.p12`, `*.pfx`, `*.key`, `*.pem`), `*.log`.
* Тесты: `run_data_dir_checks.gd` — 293 проверки; `run_settings_checks.gd` — 125;
  `go test ./...` и `sonya-convert -check` зелёные; иконки — `gen_icons.py --check`
  и `check_icons.py`.
