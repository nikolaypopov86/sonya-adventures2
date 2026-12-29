package game

import (
	"fmt"
	"math"
)

// Session is one game run: run state, timer and the level currently loaded.
// It is not safe for concurrent use; the server serialises access.
type Session struct {
	id       string
	manifest Manifest
	rules    Rules

	revision int64
	status   Status
	reason   GameOverReason
	level    int
	score    int
	lives    int
	maxLives int

	coinsCollected  int
	coinsTotal      int
	fruitsCollected int
	fruitsTotal     int
	hasWall         bool
	wallUnlocked    bool

	timerEnabled bool
	timer        CountdownTimer
	clock        *FixedStepClock
}

// NewSession validates the rules and manifest and creates a session in
// waiting_level on rules.StartLevel. The timer is not running until
// LevelReady.
func NewSession(id string, manifest Manifest, rules Rules, timerEnabled bool) (*Session, error) {
	return NewSessionAt(id, manifest, rules, timerEnabled, rules.StartLevel, 0, rules.StartLives)
}

// NewSessionAt creates a session in waiting_level on an arbitrary level with
// a restored score and lives. It is used by solo save loading; the level's
// collectible counters, wall and timer are still reset for a fresh attempt.
func NewSessionAt(id string, manifest Manifest, rules Rules, timerEnabled bool, level, score, lives int) (*Session, error) {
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
	if score < 0 {
		return nil, fmt.Errorf("%w: score must be non-negative (got %d)", ErrInvalidParams, score)
	}
	if lives < 1 || lives > rules.MaxLives {
		return nil, fmt.Errorf("%w: lives must satisfy 1 <= saved (%d) <= max (%d)", ErrInvalidParams, lives, rules.MaxLives)
	}
	meta, ok := manifest.Level(level)
	if !ok {
		return nil, fmt.Errorf("%w: manifest has no start level %d", ErrInvalidParams, level)
	}
	clock, err := NewFixedStepClock(1/float64(rules.TickHz), rules.MaxFrameTime, rules.MaxSteps)
	if err != nil {
		return nil, err
	}
	s := &Session{
		id:           id,
		manifest:     manifest,
		rules:        rules,
		status:       StatusWaitingLevel,
		score:        score,
		lives:        lives,
		maxLives:     rules.MaxLives,
		timerEnabled: timerEnabled,
		clock:        clock,
	}
	s.applyLevel(level, meta)
	return s, nil
}

// ID returns the session identifier.
func (s *Session) ID() string { return s.id }

// applyLevel makes number the current level with fresh counters and a timer
// loaded from meta but not running.
func (s *Session) applyLevel(number int, meta LevelMeta) {
	s.level = number
	s.coinsTotal = meta.CoinsTotal
	s.coinsCollected = 0
	s.fruitsTotal = meta.FruitsTotal
	s.fruitsCollected = 0
	s.hasWall = meta.HasWall
	s.wallUnlocked = false
	s.timer.Reset(meta.TimerSeconds, false)
	s.clock.Reset()
}

// nextLevel returns the next level number (0 when the current one is last).
// Manifest.NextLevel is authoritative; LevelMeta.NextLevel is a fallback for
// manifests that only fill the metadata field.
func (s *Session) nextLevel() int {
	if n, ok := s.manifest.NextLevel(s.level); ok && n > 0 {
		return n
	}
	if meta, ok := s.manifest.Level(s.level); ok && meta.NextLevel > 0 {
		return meta.NextLevel
	}
	return 0
}

// View returns an immutable snapshot of the observable state.
func (s *Session) View() View {
	remaining := s.timer.Remaining
	if math.IsNaN(remaining) || remaining < 0 {
		remaining = 0
	}
	remainingMS := int64(math.Round(remaining * 1000))
	if remainingMS < 0 {
		remainingMS = 0
	}
	return View{
		SessionID: s.id,
		Revision:  s.revision,
		Status:    s.status,
		Reason:    s.reason,
		Level:     s.level,
		NextLevel: s.nextLevel(),
		Score:     s.score,
		Lives:     s.lives,
		MaxLives:  s.maxLives,
		Coins:     CounterView{Collected: s.coinsCollected, Total: s.coinsTotal},
		Fruits:    CounterView{Collected: s.fruitsCollected, Total: s.fruitsTotal},
		Timer: TimerView{
			Enabled:     s.timerEnabled,
			RemainingMS: remainingMS,
			Display:     s.timer.Format(s.timerEnabled),
		},
		WallUnlocked: s.wallUnlocked,
	}
}

// result builds a Result with a guaranteed non-nil Events slice.
func (s *Session) result(events []Event, accepted *Pickups) Result {
	if events == nil {
		events = []Event{}
	}
	return Result{View: s.View(), Events: events, Accepted: accepted}
}

func invalidState(command string, status Status) error {
	return fmt.Errorf("%w: %s is not allowed in status %q", ErrInvalidState, command, status)
}

// startTimer makes the timer run iff it is enabled and has time left.
func (s *Session) startTimer() {
	s.timer.Running = s.timerEnabled && s.timer.Remaining > 0
}

// LevelReady confirms that the client built the current level and starts the
// run. Only valid in waiting_level.
func (s *Session) LevelReady() (Result, error) {
	if s.status != StatusWaitingLevel {
		return Result{}, invalidState("level.ready", s.status)
	}
	s.status = StatusRunning
	s.clock.Reset()
	s.startTimer()
	events := make([]Event, 0, 1)
	if s.hasWall && s.fruitsTotal == 0 && !s.wallUnlocked {
		s.wallUnlocked = true
		events = append(events, Event{Type: EventUnlockWall})
	}
	s.revision++
	return s.result(events, nil), nil
}

// Pause stops a running game and its timer. Only valid in running.
func (s *Session) Pause() (Result, error) {
	if s.status != StatusRunning {
		return Result{}, invalidState("pause", s.status)
	}
	s.status = StatusPaused
	s.timer.Pause()
	s.clock.Reset()
	s.revision++
	return s.result(nil, nil), nil
}

// Resume continues a paused game. Only valid in paused.
func (s *Session) Resume() (Result, error) {
	if s.status != StatusPaused {
		return Result{}, invalidState("resume", s.status)
	}
	s.status = StatusRunning
	s.clock.Reset()
	s.startTimer()
	s.revision++
	return s.result(nil, nil), nil
}

// SetTimerEnabled toggles the countdown without losing the remaining time.
// Valid in waiting_level, running and paused; terminal states are rejected.
func (s *Session) SetTimerEnabled(enabled bool) (Result, error) {
	switch s.status {
	case StatusWaitingLevel, StatusRunning, StatusPaused:
	default:
		return Result{}, invalidState("set_timer_enabled", s.status)
	}
	s.timerEnabled = enabled
	if !enabled {
		s.timer.Pause()
	} else if s.status == StatusRunning {
		s.startTimer()
	}
	s.revision++
	return s.result(nil, nil), nil
}

// Pickups applies collected items. Only valid in running. The whole command
// is atomic: on any validation error nothing is changed.
func (s *Session) Pickups(p Pickups) (Result, error) {
	if s.status != StatusRunning {
		return Result{}, invalidState("pickups", s.status)
	}
	if p.Coins < 0 || p.Fruits < 0 || p.Hearts < 0 {
		return Result{}, fmt.Errorf("%w: pickup counts must be non-negative (coins %d, fruits %d, hearts %d)", ErrInvalidParams, p.Coins, p.Fruits, p.Hearts)
	}
	remainingCoins := s.coinsTotal - s.coinsCollected
	remainingFruits := s.fruitsTotal - s.fruitsCollected
	if p.Coins > remainingCoins {
		return Result{}, fmt.Errorf("%w: coins %d exceed remaining %d (collected %d of %d)", ErrInvalidState, p.Coins, remainingCoins, s.coinsCollected, s.coinsTotal)
	}
	if p.Fruits > remainingFruits {
		return Result{}, fmt.Errorf("%w: fruits %d exceed remaining %d (collected %d of %d)", ErrInvalidState, p.Fruits, remainingFruits, s.fruitsCollected, s.fruitsTotal)
	}

	accepted := Pickups{Coins: p.Coins, Fruits: p.Fruits}
	room := s.maxLives - s.lives
	if room < 0 {
		room = 0
	}
	accepted.Hearts = p.Hearts
	if accepted.Hearts > room {
		accepted.Hearts = room
	}

	s.score += p.Coins*s.rules.CoinScore + p.Fruits*s.rules.FruitScore
	s.coinsCollected += p.Coins
	s.fruitsCollected += p.Fruits
	s.lives += accepted.Hearts

	events := make([]Event, 0, 1)
	if s.hasWall && !s.wallUnlocked && s.fruitsCollected == s.fruitsTotal {
		s.wallUnlocked = true
		events = append(events, Event{Type: EventUnlockWall})
	}
	s.revision++
	return s.result(events, &accepted), nil
}

// PlayerFell removes one life. Zero lives ends the run with no_lives,
// otherwise a respawn event is returned. Only valid in running.
func (s *Session) PlayerFell() (Result, error) {
	if s.status != StatusRunning {
		return Result{}, invalidState("player.fell", s.status)
	}
	events := make([]Event, 0, 1)
	if s.lives > 0 {
		s.lives--
	}
	if s.lives == 0 {
		s.status = StatusGameOver
		s.reason = ReasonNoLives
		s.timer.Pause()
		s.clock.Reset()
		events = append(events, Event{Type: EventGameOver, Reason: string(ReasonNoLives)})
	} else {
		events = append(events, Event{Type: EventRespawn})
	}
	s.revision++
	return s.result(events, nil), nil
}

// ExitReached handles reaching the end of the level. With a next level it
// switches to waiting_level for that level; on the last level it ends with
// victory. Only valid in running.
func (s *Session) ExitReached() (Result, error) {
	if s.status != StatusRunning {
		return Result{}, invalidState("exit.reached", s.status)
	}
	next := s.nextLevel()
	if next <= 0 {
		s.status = StatusVictory
		s.timer.Pause()
		s.clock.Reset()
		s.revision++
		return s.result([]Event{{Type: EventVictory}}, nil), nil
	}
	meta, ok := s.manifest.Level(next)
	if !ok {
		return Result{}, fmt.Errorf("game: manifest has no level %d (next after %d)", next, s.level)
	}
	s.status = StatusWaitingLevel
	s.applyLevel(next, meta)
	s.revision++
	return s.result([]Event{{Type: EventLoadLevel, Level: next}}, nil), nil
}

// Tick advances the countdown timer by real elapsed time. It is a no-op
// unless the session is running, the timer is enabled and there is time left.
// The elapsed time is converted to fixed 1/TickHz steps through the clock
// accumulator; the timer is the only thing Tick moves (there is no physics in
// Go). Revision grows by one per consumed step; the step that expires the
// timer ends the run with time_up.
func (s *Session) Tick(deltaSeconds float64) {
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
