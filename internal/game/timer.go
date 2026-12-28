package game

import (
	"fmt"
	"math"
)

// FixedStepClock accumulates real frame time and converts it into a fixed
// number of simulation steps. Frame time is clamped, and when more than
// MaxSteps are due the remaining backlog is dropped so the game cannot spiral
// after a long stall. It mirrors core/timer.py::FixedStepClock.
type FixedStepClock struct {
	step         float64
	maxFrameTime float64
	maxSteps     int
	pending      float64
}

// NewFixedStepClock validates the parameters and returns a zeroed clock.
func NewFixedStepClock(step, maxFrameTime float64, maxSteps int) (*FixedStepClock, error) {
	if math.IsNaN(step) || math.IsNaN(maxFrameTime) || step <= 0 || maxFrameTime <= 0 || maxSteps <= 0 {
		return nil, fmt.Errorf("%w: fixed step parameters must be positive", ErrInvalidParams)
	}
	if math.IsInf(step, 1) || math.IsInf(maxFrameTime, 1) {
		return nil, fmt.Errorf("%w: fixed step parameters must be finite", ErrInvalidParams)
	}
	return &FixedStepClock{step: step, maxFrameTime: maxFrameTime, maxSteps: maxSteps}, nil
}

// Step is the fixed simulation step in seconds.
func (c *FixedStepClock) Step() float64 { return c.step }

// Pending is the accumulated, not yet consumed frame time in seconds.
func (c *FixedStepClock) Pending() float64 { return c.pending }

// Reset drops all accumulated time.
func (c *FixedStepClock) Reset() { c.pending = 0 }

// AddFrameTime adds one frame's delta, ignoring non-positive and NaN values
// and clamping to maxFrameTime.
func (c *FixedStepClock) AddFrameTime(deltaSeconds float64) {
	if deltaSeconds <= 0 || math.IsNaN(deltaSeconds) {
		return
	}
	if deltaSeconds > c.maxFrameTime {
		deltaSeconds = c.maxFrameTime
	}
	c.pending += deltaSeconds
}

// PopSteps consumes and returns the number of fixed steps currently due.
func (c *FixedStepClock) PopSteps() int {
	steps := int((c.pending + 1e-9) / c.step)
	if steps > c.maxSteps {
		steps = c.maxSteps
	}
	if steps < 0 {
		steps = 0
	}
	c.pending -= float64(steps) * c.step
	if c.pending < 0 {
		c.pending = 0
	}
	if c.pending >= c.step-1e-9 {
		// The catch-up limit is exhausted: do not keep the debt.
		c.pending = 0
	}
	return steps
}

// CountdownTimer is a game-time countdown where the remaining time is the
// single source of truth. It mirrors core/timer.py::CountdownTimer.
type CountdownTimer struct {
	Remaining float64
	Running   bool
}

// Reset sets the remaining time and (re)starts the timer only when the
// requested running flag is true and there is time left.
func (t *CountdownTimer) Reset(seconds float64, running bool) {
	if math.IsNaN(seconds) || seconds < 0 {
		seconds = 0
	}
	t.Remaining = seconds
	t.Running = running && seconds > 0
}

// Pause stops the timer without touching the remaining time.
func (t *CountdownTimer) Pause() { t.Running = false }

// Resume restarts the timer when there is still time left.
func (t *CountdownTimer) Resume() {
	if t.Remaining > 0 {
		t.Running = true
	}
}

// Tick subtracts deltaSeconds. It reports true only on the tick that makes
// the timer reach zero (while running); later ticks return false.
func (t *CountdownTimer) Tick(deltaSeconds float64) bool {
	if !t.Running || deltaSeconds <= 0 || math.IsNaN(deltaSeconds) || t.Remaining <= 0 {
		return false
	}
	t.Remaining -= deltaSeconds
	if t.Remaining <= 1e-9 {
		t.Remaining = 0
		t.Running = false
		return true
	}
	return false
}

// Expired reports whether no time is left.
func (t *CountdownTimer) Expired() bool { return t.Remaining <= 0 }

// Format renders the timer as MM:SS rounded up to whole seconds, or "--:--"
// when the timer display is disabled.
func (t *CountdownTimer) Format(enabled bool) string {
	if !enabled {
		return "--:--"
	}
	total := math.Ceil(t.Remaining - 1e-9)
	if math.IsNaN(total) || total < 0 {
		total = 0
	}
	const maxSeconds = float64(math.MaxInt32) * 60
	if total > maxSeconds {
		total = maxSeconds
	}
	seconds := int64(total)
	return fmt.Sprintf("%02d:%02d", seconds/60, seconds%60)
}
