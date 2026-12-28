package game

import (
	"errors"
	"fmt"
	"math"
	"testing"
)

func TestFixedStepClockRejectsInvalidParameters(t *testing.T) {
	cases := []struct {
		name         string
		step         float64
		maxFrameTime float64
		maxSteps     int
	}{
		{"zero step", 0, 0.25, 8},
		{"negative step", -1.0 / 60, 0.25, 8},
		{"nan step", math.NaN(), 0.25, 8},
		{"inf step", math.Inf(1), 0.25, 8},
		{"zero max frame time", 1.0 / 60, 0, 8},
		{"negative max frame time", 1.0 / 60, -0.25, 8},
		{"nan max frame time", 1.0 / 60, math.NaN(), 8},
		{"zero max steps", 1.0 / 60, 0.25, 0},
		{"negative max steps", 1.0 / 60, 0.25, -1},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			clock, err := NewFixedStepClock(tc.step, tc.maxFrameTime, tc.maxSteps)
			if !errors.Is(err, ErrInvalidParams) {
				t.Fatalf("NewFixedStepClock() error = %v, want ErrInvalidParams", err)
			}
			if clock != nil {
				t.Fatalf("NewFixedStepClock() returned a clock on error")
			}
		})
	}
}

// Port of test_fixed_step_clock_produces_same_step_count_for_one_second.
func TestFixedStepClockProducesSameStepCountForOneSecond(t *testing.T) {
	for _, fps := range []int{30, 60, 120} {
		t.Run(fmt.Sprintf("%dfps", fps), func(t *testing.T) {
			clock, err := NewFixedStepClock(1.0/60, 0.25, 8)
			if err != nil {
				t.Fatalf("NewFixedStepClock() error = %v", err)
			}
			steps := 0
			for i := 0; i < fps; i++ {
				clock.AddFrameTime(1.0 / float64(fps))
				steps += clock.PopSteps()
			}
			if steps != 60 {
				t.Fatalf("steps after one second at %d fps = %d, want 60", fps, steps)
			}
		})
	}
}

// Port of test_fixed_step_clock_clamps_long_frames_and_drops_backlog.
func TestFixedStepClockClampsLongFramesAndDropsBacklog(t *testing.T) {
	clock, err := NewFixedStepClock(1.0/60, 0.25, 8)
	if err != nil {
		t.Fatalf("NewFixedStepClock() error = %v", err)
	}
	clock.AddFrameTime(5.0)
	if got := clock.PopSteps(); got != 8 {
		t.Fatalf("PopSteps() after a 5s frame = %d, want 8", got)
	}
	if clock.Pending() != 0 {
		t.Fatalf("Pending() after backlog drop = %v, want 0", clock.Pending())
	}
	if got := clock.PopSteps(); got != 0 {
		t.Fatalf("second PopSteps() = %d, want 0", got)
	}
	// The clamp is applied on the way in, not only through PopSteps.
	clock.AddFrameTime(math.Inf(1))
	if got := clock.PopSteps(); got != 8 {
		t.Fatalf("PopSteps() after an infinite frame = %d, want 8", got)
	}
	if clock.Pending() != 0 {
		t.Fatalf("Pending() after an infinite frame = %v, want 0", clock.Pending())
	}
}

// Port of test_fixed_step_clock_ignores_non_positive_time.
func TestFixedStepClockIgnoresNonPositiveTime(t *testing.T) {
	clock, err := NewFixedStepClock(1.0/60, 0.25, 8)
	if err != nil {
		t.Fatalf("NewFixedStepClock() error = %v", err)
	}
	clock.AddFrameTime(-1.0)
	clock.AddFrameTime(0.0)
	clock.AddFrameTime(math.NaN())
	if got := clock.PopSteps(); got != 0 {
		t.Fatalf("PopSteps() = %d, want 0", got)
	}
	if clock.Pending() != 0 {
		t.Fatalf("Pending() = %v, want 0", clock.Pending())
	}
}

func TestFixedStepClockAccumulatesPartialFramesAndResets(t *testing.T) {
	clock, err := NewFixedStepClock(1.0/60, 0.25, 8)
	if err != nil {
		t.Fatalf("NewFixedStepClock() error = %v", err)
	}
	// Two 10 ms frames: the first is kept, the second makes one whole step.
	clock.AddFrameTime(0.01)
	if got := clock.PopSteps(); got != 0 {
		t.Fatalf("PopSteps() after 10ms = %d, want 0", got)
	}
	clock.AddFrameTime(0.01)
	if got := clock.PopSteps(); got != 1 {
		t.Fatalf("PopSteps() after 20ms = %d, want 1", got)
	}
	if pending := clock.Pending(); pending <= 0 || pending >= clock.Step() {
		t.Fatalf("Pending() after 20ms = %v, want in (0, step)", pending)
	}
	clock.Reset()
	if clock.Pending() != 0 {
		t.Fatalf("Pending() after Reset() = %v, want 0", clock.Pending())
	}
	// A single frame longer than MaxSteps steps is capped at MaxSteps and
	// the whole backlog is dropped.
	clock.AddFrameTime(0.2)
	if got := clock.PopSteps(); got != 8 {
		t.Fatalf("PopSteps() after 200ms = %d, want 8 (MaxSteps)", got)
	}
	if clock.Pending() != 0 {
		t.Fatalf("Pending() after catch-up cap = %v, want 0 (backlog dropped)", clock.Pending())
	}
}

func TestCountdownTimerTickPauseResumeReset(t *testing.T) {
	// Port of test_countdown_tick_pause_resume_and_reset.
	var timer CountdownTimer
	timer.Reset(10.0, true)
	if timer.Tick(2.5) {
		t.Fatalf("Tick(2.5) reported expiry too early")
	}
	if math.Abs(timer.Remaining-7.5) > 1e-9 {
		t.Fatalf("Remaining = %v, want 7.5", timer.Remaining)
	}
	if got := timer.Format(true); got != "00:08" {
		t.Fatalf("Format() = %q, want 00:08", got)
	}
	timer.Pause()
	if timer.Tick(5.0) {
		t.Fatalf("paused timer reported expiry")
	}
	if math.Abs(timer.Remaining-7.5) > 1e-9 {
		t.Fatalf("paused Remaining = %v, want 7.5", timer.Remaining)
	}
	timer.Resume()
	if !timer.Tick(7.5) {
		t.Fatalf("Tick(7.5) did not report expiry")
	}
	if timer.Remaining != 0 || timer.Running {
		t.Fatalf("after expiry Remaining = %v Running = %v, want 0/false", timer.Remaining, timer.Running)
	}
	if got := timer.Format(true); got != "00:00" {
		t.Fatalf("Format() = %q, want 00:00", got)
	}
	// Ticking after zero is not another expiry.
	if timer.Tick(1.0) {
		t.Fatalf("Tick after expiry reported a second expiry")
	}
	timer.Reset(120.0, true)
	if math.Abs(timer.Remaining-120.0) > 1e-9 {
		t.Fatalf("Remaining after reset = %v, want 120", timer.Remaining)
	}
	if got := timer.Format(true); got != "02:00" {
		t.Fatalf("Format() = %q, want 02:00", got)
	}
	if !timer.Running {
		t.Fatalf("timer should run after Reset(..., true)")
	}
}

func TestCountdownTimerResetEdgeCases(t *testing.T) {
	cases := []struct {
		name    string
		seconds float64
		running bool
		wantRem float64
		wantRun bool
	}{
		{"not running", 5, false, 5, false},
		{"zero", 0, true, 0, false},
		{"negative", -3, true, 0, false},
		{"nan", math.NaN(), true, 0, false},
		{"positive running", 5, true, 5, true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var timer CountdownTimer
			timer.Reset(tc.seconds, tc.running)
			if timer.Remaining != tc.wantRem || timer.Running != tc.wantRun {
				t.Fatalf("Reset(%v, %v) -> Remaining %v Running %v, want %v/%v",
					tc.seconds, tc.running, timer.Remaining, timer.Running, tc.wantRem, tc.wantRun)
			}
		})
	}
}

// Port of test_countdown_display_can_be_disabled_without_losing_time.
func TestCountdownTimerDisabledDisplayKeepsTime(t *testing.T) {
	timer := CountdownTimer{Remaining: 42.0}
	if got := timer.Format(false); got != "--:--" {
		t.Fatalf("Format(false) = %q, want --:--", got)
	}
	if timer.Remaining != 42.0 {
		t.Fatalf("Format(false) changed Remaining to %v", timer.Remaining)
	}
	if timer.Tick(1.0) {
		t.Fatalf("stopped timer reported expiry")
	}
	if timer.Remaining != 42.0 {
		t.Fatalf("stopped timer changed Remaining to %v", timer.Remaining)
	}
}

// Port of test_countdown_zero_then_resume_does_not_restart.
func TestCountdownTimerZeroThenResumeDoesNotRestart(t *testing.T) {
	var timer CountdownTimer
	timer.Resume()
	if timer.Running {
		t.Fatalf("Resume() on a zero timer started it")
	}
	if timer.Tick(1.0) {
		t.Fatalf("zero timer reported expiry")
	}
	if timer.Remaining != 0 {
		t.Fatalf("Remaining = %v, want 0", timer.Remaining)
	}
}

func TestCountdownTimerTickIgnoresNonPositiveAndStopped(t *testing.T) {
	timer := CountdownTimer{Remaining: 5}
	for _, dt := range []float64{0, -1, math.NaN()} {
		if timer.Tick(dt) {
			t.Fatalf("stopped timer reported expiry for dt=%v", dt)
		}
		if timer.Remaining != 5 {
			t.Fatalf("stopped timer changed Remaining for dt=%v", dt)
		}
	}
	timer.Resume()
	for _, dt := range []float64{0, -1, math.NaN()} {
		if timer.Tick(dt) {
			t.Fatalf("non-positive dt=%v reported expiry", dt)
		}
		if timer.Remaining != 5 {
			t.Fatalf("non-positive dt=%v changed Remaining", dt)
		}
	}
	// The expiry threshold is the same as in the Python source: reaching
	// (almost) zero ends the timer and returns true exactly once.
	if !timer.Tick(4.9999999995) {
		t.Fatalf("Tick to ~0 did not report expiry")
	}
	if timer.Remaining != 0 || timer.Running || !timer.Expired() {
		t.Fatalf("expired timer state Remaining=%v Running=%v", timer.Remaining, timer.Running)
	}
}

func TestCountdownTimerFormat(t *testing.T) {
	cases := []struct {
		name    string
		remain  float64
		enabled bool
		want    string
	}{
		{"five minutes", 300, true, "05:00"},
		{"just under five minutes rounds up", 299.999, true, "05:00"},
		{"exactly 299 seconds", 299.0, true, "04:59"},
		{"59 seconds", 59.0, true, "00:59"},
		{"59 plus epsilon rounds up", 59.0000001, true, "01:00"},
		{"half second rounds up", 0.5, true, "00:01"},
		{"tiny positive rounds up", 0.001, true, "00:01"},
		{"zero", 0, true, "00:00"},
		{"negative clamps to zero", -1, true, "00:00"},
		{"one hour", 3600, true, "60:00"},
		{"disabled", 42, false, "--:--"},
		{"disabled at zero", 0, false, "--:--"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			timer := CountdownTimer{Remaining: tc.remain}
			if got := timer.Format(tc.enabled); got != tc.want {
				t.Fatalf("Format(%v) with Remaining=%v = %q, want %q", tc.enabled, tc.remain, got, tc.want)
			}
		})
	}
}
