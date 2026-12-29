// Package game holds the authoritative game rules of Sonya Adventures:
// session state, pickups, lives, level transitions and the countdown timer.
// It is pure domain code: no I/O, no wall clock, no goroutines.
package game

import "errors"

// Status is the lifecycle state of a session.
type Status string

const (
	StatusWaitingLevel Status = "waiting_level"
	StatusRunning      Status = "running"
	StatusPaused       Status = "paused"
	StatusGameOver     Status = "game_over"
	StatusVictory      Status = "victory"
)

// GameOverReason explains why a session ended with StatusGameOver.
type GameOverReason string

const (
	ReasonNoLives GameOverReason = "no_lives"
	ReasonTimeUp  GameOverReason = "time_up"
)

// Event types emitted by successful commands. Events are one-shot: they are
// returned exactly once, in the Result of the command that produced them.
const (
	EventUnlockWall = "unlock_wall"
	EventRespawn    = "respawn"
	EventLoadLevel  = "load_level"
	EventGameOver   = "game_over"
	EventVictory    = "victory"
)

// LevelMeta is the subset of level metadata the rules need.
type LevelMeta struct {
	Number       int     `json:"number"`
	TimerSeconds float64 `json:"timer_seconds"`
	CoinsTotal   int     `json:"coins_total"`
	FruitsTotal  int     `json:"fruits_total"`
	HeartsTotal  int     `json:"hearts_total"`
	HasWall      bool    `json:"has_wall"`
	NextLevel    int     `json:"next_level"` // 0 = none
}

// Manifest provides read-only level metadata to a session.
type Manifest interface {
	Level(number int) (LevelMeta, bool)
	NextLevel(number int) (int, bool)
}

// Rules are the tunable game-balance and simulation parameters.
type Rules struct {
	CoinScore    int
	FruitScore   int
	StartLives   int
	MaxLives     int
	StartLevel   int
	TickHz       int     // simulation step frequency, e.g. 60
	MaxFrameTime float64 // upper bound for one frame of accumulated time
	MaxSteps     int     // maximum catch-up steps per Tick call
}

// Pickups is a set of items collected in one client physics tick.
type Pickups struct {
	Coins  int `json:"coins"`
	Fruits int `json:"fruits"`
	Hearts int `json:"hearts"`
}

// Event is a one-shot notification for the client.
type Event struct {
	Type   string `json:"type"`
	Level  int    `json:"level,omitempty"`
	Reason string `json:"reason,omitempty"`
	// Player is the player_id a cooperative event refers to. It is omitted
	// for solo events and for world-wide cooperative events.
	Player int `json:"player,omitempty"`
}

// CounterView is a "collected / total" pair for the HUD.
type CounterView struct {
	Collected int `json:"collected"`
	Total     int `json:"total"`
}

// TimerView is the timer part of a View.
type TimerView struct {
	Enabled     bool   `json:"enabled"`
	RemainingMS int64  `json:"remaining_ms"`
	Display     string `json:"display"`
}

// View is the immutable snapshot of a session sent to the client.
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

// Result is the outcome of a successful command.
type Result struct {
	View     View     `json:"view"`
	Events   []Event  `json:"events"`
	Accepted *Pickups `json:"accepted,omitempty"`
}

// Sentinel errors. All errors returned by Session wrap exactly one of them,
// or are internal manifest inconsistencies reported without a sentinel.
var (
	// ErrInvalidState means the command is not allowed in the current state.
	ErrInvalidState = errors.New("invalid state")
	// ErrInvalidParams means a command argument or a constructor argument is invalid.
	ErrInvalidParams = errors.New("invalid params")
)
