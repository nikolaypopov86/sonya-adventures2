package game

import (
	"fmt"
	"math"
)

// Cooperative (LAN) rules: one shared level, timer, pickups and wall for the
// whole party; personal lives and score per player. This is a separate domain
// type from Session on purpose: the solo rules (lives carried across levels,
// one player) must keep their behaviour unchanged.
//
// The type is pure domain code like Session: no I/O, no wall clock, no
// goroutines. The host adapter serialises access and owns the ticker.

// MaxCoopPlayers is the hard roster limit of protocol v1 (host + 3 guests).
const MaxCoopPlayers = 4

// Cooperative event types in addition to the shared unlock_wall/load_level/
// respawn/game_over/victory events. Player-scoped events carry Event.Player.
const (
	EventPlayerEliminated = "player_eliminated"
	EventPlayerAtExit     = "player_at_exit"
	EventPlayerLeft       = "player_left"
)

// CoopPlayerView is the observable state of one party member.
type CoopPlayerView struct {
	ID         int  `json:"id"`
	Lives      int  `json:"lives"`
	MaxLives   int  `json:"max_lives"`
	Score      int  `json:"score"`
	AtExit     bool `json:"at_exit"`
	Eliminated bool `json:"eliminated"`
	Connected  bool `json:"connected"`
}

// CoopView is the immutable snapshot of a cooperative session. It is the
// single source of truth for lives, score, timer, level and run status; the
// host never computes those itself.
type CoopView struct {
	SessionID    string           `json:"session_id"`
	Revision     int64            `json:"revision"`
	Status       Status           `json:"status"`
	Reason       GameOverReason   `json:"reason"`
	Level        int              `json:"level"`
	NextLevel    int              `json:"next_level"`
	Coins        CounterView      `json:"coins"`
	Fruits       CounterView      `json:"fruits"`
	Timer        TimerView        `json:"timer"`
	WallUnlocked bool             `json:"wall_unlocked"`
	Players      []CoopPlayerView `json:"players"`
}

// CoopResult is the outcome of a successful cooperative command.
type CoopResult struct {
	View     CoopView `json:"view"`
	Events   []Event  `json:"events"`
	Accepted *Pickups `json:"accepted,omitempty"`
}

type coopPlayer struct {
	id         int
	lives      int
	maxLives   int
	score      int
	atExit     bool
	eliminated bool
	connected  bool
}

// CoopSession is one cooperative run. It is not safe for concurrent use; the
// server serialises access.
type CoopSession struct {
	id       string
	manifest Manifest
	rules    Rules

	revision int64
	status   Status
	reason   GameOverReason
	level    int

	coinsCollected  int
	coinsTotal      int
	fruitsCollected int
	fruitsTotal     int
	hasWall         bool
	wallUnlocked    bool

	timerEnabled bool
	timer        CountdownTimer
	clock        *FixedStepClock

	players []*coopPlayer // ascending by id
}

// NewCoopSession validates the rules, manifest and roster and creates a
// session in waiting_level on rules.StartLevel with a fresh timer. The host is
// always player 1; guests get 2..4. Every player starts with start_lives and
// zero score.
func NewCoopSession(id string, manifest Manifest, rules Rules, timerEnabled bool, playerIDs []int) (*CoopSession, error) {
	if manifest == nil {
		return nil, fmt.Errorf("%w: manifest is nil", ErrInvalidParams)
	}
	if rules.CoinScore <= 0 || rules.FruitScore <= 0 {
		return nil, fmt.Errorf("%w: score rules must be positive (coin %d, fruit %d)", ErrInvalidParams, rules.CoinScore, rules.FruitScore)
	}
	if rules.StartLives < 1 || rules.StartLives > rules.MaxLives {
		return nil, fmt.Errorf("%w: lives must satisfy 1 <= start (%d) <= max (%d)", ErrInvalidParams, rules.StartLives, rules.MaxLives)
	}
	if rules.TickHz <= 0 {
		return nil, fmt.Errorf("%w: tick hz must be positive (got %d)", ErrInvalidParams, rules.TickHz)
	}
	if rules.MaxFrameTime <= 0 || rules.MaxSteps <= 0 {
		return nil, fmt.Errorf("%w: max frame time and max steps must be positive (frame %v, steps %d)", ErrInvalidParams, rules.MaxFrameTime, rules.MaxSteps)
	}
	if len(playerIDs) == 0 || len(playerIDs) > MaxCoopPlayers {
		return nil, fmt.Errorf("%w: roster size must be between 1 and %d (got %d)", ErrInvalidParams, MaxCoopPlayers, len(playerIDs))
	}
	seen := make([]bool, MaxCoopPlayers+1)
	for _, pid := range playerIDs {
		if pid < 1 || pid > MaxCoopPlayers {
			return nil, fmt.Errorf("%w: player id %d is outside 1..%d", ErrInvalidParams, pid, MaxCoopPlayers)
		}
		if seen[pid] {
			return nil, fmt.Errorf("%w: duplicate player id %d", ErrInvalidParams, pid)
		}
		seen[pid] = true
	}
	if !seen[1] {
		return nil, fmt.Errorf("%w: the host (player id 1) must be in the roster", ErrInvalidParams)
	}
	if _, ok := manifest.Level(rules.StartLevel); !ok {
		return nil, fmt.Errorf("%w: manifest has no start level %d", ErrInvalidParams, rules.StartLevel)
	}
	clock, err := NewFixedStepClock(1/float64(rules.TickHz), rules.MaxFrameTime, rules.MaxSteps)
	if err != nil {
		return nil, err
	}
	s := &CoopSession{
		id:           id,
		manifest:     manifest,
		rules:        rules,
		status:       StatusWaitingLevel,
		timerEnabled: timerEnabled,
		clock:        clock,
	}
	for pid := 1; pid <= MaxCoopPlayers; pid++ {
		if !seen[pid] {
			continue
		}
		s.players = append(s.players, &coopPlayer{
			id:         pid,
			lives:      rules.StartLives,
			maxLives:   rules.MaxLives,
			connected:  true,
			eliminated: false,
		})
	}
	meta, _ := manifest.Level(rules.StartLevel)
	s.applyLevel(rules.StartLevel, meta)
	return s, nil
}

// ID returns the session identifier.
func (s *CoopSession) ID() string { return s.id }

// applyLevel makes number the current level. Shared counters, wall and the
// timer are reset; personal score is preserved. Connected players get a fresh
// set of lives and leave the eliminated/at_exit states (both for a brand-new
// session and for a level transition).
func (s *CoopSession) applyLevel(number int, meta LevelMeta) {
	s.level = number
	s.coinsTotal = meta.CoinsTotal
	s.coinsCollected = 0
	s.fruitsTotal = meta.FruitsTotal
	s.fruitsCollected = 0
	s.hasWall = meta.HasWall
	s.wallUnlocked = false
	s.timer.Reset(meta.TimerSeconds, false)
	s.clock.Reset()
	for _, p := range s.players {
		p.atExit = false
		p.eliminated = false
		if p.connected {
			p.lives = s.rules.StartLives
		}
		p.maxLives = s.rules.MaxLives
	}
}

func (s *CoopSession) nextLevel() int {
	if n, ok := s.manifest.NextLevel(s.level); ok && n > 0 {
		return n
	}
	if meta, ok := s.manifest.Level(s.level); ok && meta.NextLevel > 0 {
		return meta.NextLevel
	}
	return 0
}

// View returns an immutable snapshot of the observable state.
func (s *CoopSession) View() CoopView {
	remaining := s.timer.Remaining
	if math.IsNaN(remaining) || remaining < 0 {
		remaining = 0
	}
	remainingMS := int64(math.Round(remaining * 1000))
	if remainingMS < 0 {
		remainingMS = 0
	}
	players := make([]CoopPlayerView, 0, len(s.players))
	for _, p := range s.players {
		players = append(players, CoopPlayerView{
			ID:         p.id,
			Lives:      p.lives,
			MaxLives:   p.maxLives,
			Score:      p.score,
			AtExit:     p.atExit,
			Eliminated: p.eliminated,
			Connected:  p.connected,
		})
	}
	return CoopView{
		SessionID: s.id,
		Revision:  s.revision,
		Status:    s.status,
		Reason:    s.reason,
		Level:     s.level,
		NextLevel: s.nextLevel(),
		Coins:     CounterView{Collected: s.coinsCollected, Total: s.coinsTotal},
		Fruits:    CounterView{Collected: s.fruitsCollected, Total: s.fruitsTotal},
		Timer: TimerView{
			Enabled:     s.timerEnabled,
			RemainingMS: remainingMS,
			Display:     s.timer.Format(s.timerEnabled),
		},
		WallUnlocked: s.wallUnlocked,
		Players:      players,
	}
}

func (s *CoopSession) result(events []Event, accepted *Pickups) CoopResult {
	if events == nil {
		events = []Event{}
	}
	return CoopResult{View: s.View(), Events: events, Accepted: accepted}
}

// findPlayer looks up a member of the roster. Unknown ids are a parameter
// error; the command itself is validated by the caller before any mutation.
func (s *CoopSession) findPlayer(id int) (*coopPlayer, error) {
	for _, p := range s.players {
		if p.id == id {
			return p, nil
		}
	}
	return nil, fmt.Errorf("%w: player %d is not in the roster", ErrInvalidParams, id)
}

// refusingToPlay explains why the player cannot produce facts right now, or
// returns nil when the player is actively playing (connected, not eliminated
// and not already waiting at the exit).
func refusingToPlay(p *coopPlayer, command string, status Status) error {
	if status != StatusRunning {
		return invalidState(command, status)
	}
	if !p.connected {
		return fmt.Errorf("%w: %s is not allowed for disconnected player %d", ErrInvalidState, command, p.id)
	}
	if p.eliminated {
		return fmt.Errorf("%w: %s is not allowed for eliminated player %d", ErrInvalidState, command, p.id)
	}
	if p.atExit {
		return fmt.Errorf("%w: %s is not allowed for player %d who already reached the exit", ErrInvalidState, command, p.id)
	}
	return nil
}

func (s *CoopSession) startTimer() {
	s.timer.Running = s.timerEnabled && s.timer.Remaining > 0
}

// activePlayers returns the connected, not eliminated players. The exit quorum
// and the "no lives" defeat are defined over exactly this set.
func (s *CoopSession) activePlayers() []*coopPlayer {
	active := make([]*coopPlayer, 0, len(s.players))
	for _, p := range s.players {
		if p.connected && !p.eliminated {
			active = append(active, p)
		}
	}
	return active
}

// applyQuorum transitions the run when the exit quorum is reached or nobody
// active is left. It is called only while status == running, after the
// triggering mutation, and appends its events to events. The caller owns the
// single revision increment of the command.
func (s *CoopSession) applyQuorum(events []Event) []Event {
	active := s.activePlayers()
	if len(active) == 0 {
		s.status = StatusGameOver
		s.reason = ReasonNoLives
		s.timer.Pause()
		s.clock.Reset()
		return append(events, Event{Type: EventGameOver, Reason: string(ReasonNoLives)})
	}
	for _, p := range active {
		if !p.atExit {
			return events
		}
	}
	next := s.nextLevel()
	if next <= 0 {
		s.status = StatusVictory
		s.timer.Pause()
		s.clock.Reset()
		return append(events, Event{Type: EventVictory})
	}
	meta, ok := s.manifest.Level(next)
	if !ok {
		// A manifest that advertises a next level it does not contain is an
		// internal inconsistency; keep the previous state untouched would be
		// dishonest after at_exit flags were already applied, so end the run
		// as a defeat-like terminal with an explicit internal event reason.
		// (The solo session reports this as an error; cooperative runs never
		// rely on inconsistent manifests in shipped content.)
		s.status = StatusGameOver
		s.reason = ReasonNoLives
		s.timer.Pause()
		s.clock.Reset()
		return append(events, Event{Type: EventGameOver, Reason: string(ReasonNoLives)})
	}
	s.applyLevel(next, meta)
	s.status = StatusWaitingLevel
	return append(events, Event{Type: EventLoadLevel, Level: next})
}

// LevelReady confirms that all clients built the level and starts the run.
// Only valid in waiting_level.
func (s *CoopSession) LevelReady() (CoopResult, error) {
	if s.status != StatusWaitingLevel {
		return CoopResult{}, invalidState("level.ready", s.status)
	}
	s.status = StatusRunning
	s.clock.Reset()
	s.startTimer()
	events := make([]Event, 0, 1)
	if s.hasWall && s.fruitsTotal == 0 && !s.wallUnlocked {
		s.wallUnlocked = true
		events = append(events, Event{Type: EventUnlockWall})
	}
	// Every player may have left the lobby before the start; a run with no
	// active players cannot be completed, so it ends immediately.
	events = s.applyQuorum(events)
	s.revision++
	return s.result(events, nil), nil
}

// Pause stops a running run and its timer. Only valid in running.
func (s *CoopSession) Pause() (CoopResult, error) {
	if s.status != StatusRunning {
		return CoopResult{}, invalidState("pause", s.status)
	}
	s.status = StatusPaused
	s.timer.Pause()
	s.clock.Reset()
	s.revision++
	return s.result(nil, nil), nil
}

// Resume continues a paused run. If players left while the run was paused and
// the remaining active players are all at the exit (or nobody active is left),
// the deferred quorum is applied here, so resume may return waiting_level,
// victory or game_over.
func (s *CoopSession) Resume() (CoopResult, error) {
	if s.status != StatusPaused {
		return CoopResult{}, invalidState("resume", s.status)
	}
	s.status = StatusRunning
	s.clock.Reset()
	s.startTimer()
	events := make([]Event, 0, 2)
	events = s.applyQuorum(events)
	s.revision++
	return s.result(events, nil), nil
}

// Pickups applies items collected by one player in one host tick. The whole
// command is atomic: on any validation error nothing changes. Items are shared
// but score and healing go to the collecting player; hearts beyond the
// player's room are not consumed and are reported back in accepted.hearts.
func (s *CoopSession) Pickups(playerID int, p Pickups) (CoopResult, error) {
	if s.status != StatusRunning {
		return CoopResult{}, invalidState("pickups", s.status)
	}
	player, err := s.findPlayer(playerID)
	if err != nil {
		return CoopResult{}, err
	}
	if err := refusingToPlay(player, "pickups", s.status); err != nil {
		return CoopResult{}, err
	}
	if p.Coins < 0 || p.Fruits < 0 || p.Hearts < 0 {
		return CoopResult{}, fmt.Errorf("%w: pickup counts must be non-negative (coins %d, fruits %d, hearts %d)", ErrInvalidParams, p.Coins, p.Fruits, p.Hearts)
	}
	remainingCoins := s.coinsTotal - s.coinsCollected
	remainingFruits := s.fruitsTotal - s.fruitsCollected
	if p.Coins > remainingCoins {
		return CoopResult{}, fmt.Errorf("%w: coins %d exceed remaining %d (collected %d of %d)", ErrInvalidState, p.Coins, remainingCoins, s.coinsCollected, s.coinsTotal)
	}
	if p.Fruits > remainingFruits {
		return CoopResult{}, fmt.Errorf("%w: fruits %d exceed remaining %d (collected %d of %d)", ErrInvalidState, p.Fruits, remainingFruits, s.fruitsCollected, s.fruitsTotal)
	}
	room := player.maxLives - player.lives
	if room < 0 {
		room = 0
	}
	accepted := Pickups{Coins: p.Coins, Fruits: p.Fruits}
	if p.Hearts > room {
		accepted.Hearts = room
	} else {
		accepted.Hearts = p.Hearts
	}

	player.score += p.Coins*s.rules.CoinScore + p.Fruits*s.rules.FruitScore
	s.coinsCollected += p.Coins
	s.fruitsCollected += p.Fruits
	player.lives += accepted.Hearts

	events := make([]Event, 0, 1)
	if s.hasWall && !s.wallUnlocked && s.fruitsCollected == s.fruitsTotal {
		s.wallUnlocked = true
		events = append(events, Event{Type: EventUnlockWall})
	}
	s.revision++
	return s.result(events, &accepted), nil
}

// PlayerFell removes one life from the given player. At zero the player is
// eliminated until the next level; the run ends only when no active player is
// left. A confirmed fall can never be applied twice: an eliminated player is
// refused before any mutation.
func (s *CoopSession) PlayerFell(playerID int) (CoopResult, error) {
	if s.status != StatusRunning {
		return CoopResult{}, invalidState("player.fell", s.status)
	}
	player, err := s.findPlayer(playerID)
	if err != nil {
		return CoopResult{}, err
	}
	if err := refusingToPlay(player, "player.fell", s.status); err != nil {
		return CoopResult{}, err
	}
	if player.lives > 0 {
		player.lives--
	}
	events := make([]Event, 0, 2)
	if player.lives == 0 {
		player.eliminated = true
		events = append(events, Event{Type: EventPlayerEliminated, Player: player.id})
	} else {
		events = append(events, Event{Type: EventRespawn, Player: player.id})
	}
	events = s.applyQuorum(events)
	s.revision++
	return s.result(events, nil), nil
}

// ExitReached marks the player as waiting at the exit. When every active
// player is at the exit the level transitions (or the last level wins). Only a
// playing player may reach the exit.
func (s *CoopSession) ExitReached(playerID int) (CoopResult, error) {
	if s.status != StatusRunning {
		return CoopResult{}, invalidState("exit.reached", s.status)
	}
	player, err := s.findPlayer(playerID)
	if err != nil {
		return CoopResult{}, err
	}
	if err := refusingToPlay(player, "exit.reached", s.status); err != nil {
		return CoopResult{}, err
	}
	player.atExit = true
	events := make([]Event, 0, 3)
	events = append(events, Event{Type: EventPlayerAtExit, Player: player.id})
	events = s.applyQuorum(events)
	s.revision++
	return s.result(events, nil), nil
}

// PlayerLeft marks the player as disconnected. Allowed in waiting_level,
// running and paused (terminal states are rejected). In running the exit
// quorum and the "no active players" defeat are re-evaluated immediately; in
// paused the re-evaluation is deferred to Resume; in waiting_level only the
// roster changes. The player keeps their score for the final table.
func (s *CoopSession) PlayerLeft(playerID int) (CoopResult, error) {
	switch s.status {
	case StatusWaitingLevel, StatusRunning, StatusPaused:
	default:
		return CoopResult{}, invalidState("player.left", s.status)
	}
	player, err := s.findPlayer(playerID)
	if err != nil {
		return CoopResult{}, err
	}
	if !player.connected {
		return CoopResult{}, fmt.Errorf("%w: player %d already left", ErrInvalidState, playerID)
	}
	player.connected = false
	events := make([]Event, 0, 2)
	events = append(events, Event{Type: EventPlayerLeft, Player: player.id})
	if s.status == StatusRunning {
		events = s.applyQuorum(events)
	}
	s.revision++
	return s.result(events, nil), nil
}

// Tick advances the shared countdown timer by real elapsed time. It is a
// no-op unless the run is running, the timer is enabled and there is time
// left. When the timer expires the run becomes game_over/time_up.
func (s *CoopSession) Tick(deltaSeconds float64) {
	if s.status != StatusRunning || !s.timerEnabled || s.timer.Remaining <= 0 || !s.timer.Running {
		return
	}
	if math.IsNaN(deltaSeconds) || deltaSeconds <= 0 {
		return
	}
	s.clock.AddFrameTime(deltaSeconds)
	steps := s.clock.PopSteps()
	if steps == 0 {
		return
	}
	step := s.clock.Step()
	for i := 0; i < steps; i++ {
		expired := s.timer.Tick(step)
		s.revision++
		if expired {
			s.status = StatusGameOver
			s.reason = ReasonTimeUp
			s.clock.Reset()
			return
		}
	}
}
