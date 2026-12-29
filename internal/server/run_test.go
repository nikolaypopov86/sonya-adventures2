package server

import (
	"bytes"
	"context"
	"errors"
	"io"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/nikolaypopov86/sonya-adventures2/internal/game"
	"github.com/nikolaypopov86/sonya-adventures2/internal/protocol"
)

// chanWriter turns every Write into one string on a channel, so tests can
// await individual response lines with a timeout.
type chanWriter struct {
	ch chan string
}

func (w *chanWriter) Write(p []byte) (int, error) {
	w.ch <- string(p)
	return len(p), nil
}

func awaitLine(t *testing.T, ch <-chan string) wireResponse {
	t.Helper()
	select {
	case raw := <-ch:
		return parseWire(t, []byte(strings.TrimRight(raw, "\r\n")))
	case <-time.After(5 * time.Second):
		t.Fatal("timed out waiting for a response line")
		return wireResponse{}
	}
}

func writeLine(t *testing.T, w io.Writer, line string) {
	t.Helper()
	if _, err := io.WriteString(w, line+"\n"); err != nil {
		t.Fatalf("writing request line failed: %v", err)
	}
}

func splitResponses(t *testing.T, out string) []wireResponse {
	t.Helper()
	if out == "" {
		return nil
	}
	if !strings.HasSuffix(out, "\n") {
		t.Fatalf("stdout does not end with a newline: %q", out)
	}
	lines := strings.Split(strings.TrimSuffix(out, "\n"), "\n")
	responses := make([]wireResponse, 0, len(lines))
	for _, line := range lines {
		if line == "" {
			t.Fatalf("empty response line in output")
		}
		responses = append(responses, parseWire(t, []byte(line)))
	}
	return responses
}

func TestRunProcessesRequestsUntilEOF(t *testing.T) {
	input := strings.Join([]string{
		`{"v":3,"id":1,"method":"hello"}`,
		``,    // empty line: skipped
		`   `, // whitespace-only line: skipped
		`{"v":3,"id":2,"method":"ping"}` + "\r",
		`{"v":3,"id":3,"method":"session.create","params":{"timer_enabled":false}}`,
		`not json at all`,
		`{"v":3,"id":4,"method":"session.command","params":{"session_id":"run-1","seq":1,"command":{"type":"level.ready"}}}`,
		`{"v":3,"id":5,"method":"session.command","params":{"session_id":"run-1","seq":2,"command":{"type":"pickups","coins":2}}}`,
		// Last line has no trailing newline: it must still be processed.
		`{"v":3,"id":6,"method":"session.snapshot","params":{"session_id":"run-1"}}`,
	}, "\n")

	var out, errOut bytes.Buffer
	if err := Run(context.Background(), strings.NewReader(input), &out, &errOut, testOptions(lifecycleManifest())); err != nil {
		t.Fatalf("Run() error = %v, want nil on EOF", err)
	}
	responses := splitResponses(t, out.String())
	wantIDs := []int64{1, 2, 3, 0, 4, 5, 6}
	if len(responses) != len(wantIDs) {
		t.Fatalf("got %d responses, want %d:\n%s", len(responses), len(wantIDs), out.String())
	}
	for i, wantID := range wantIDs {
		if responses[i].ID != wantID {
			t.Fatalf("response %d id = %d, want %d", i, responses[i].ID, wantID)
		}
	}
	if !responses[0].OK {
		t.Fatalf("hello failed: %+v", responses[0].Error)
	}
	assertJSONEqual(t, responses[0].Result, `{"protocol":3,"server_version":"0.2.0","methods":["hello","ping","session.create","session.command","session.snapshot","session.close","coop.create","coop.command","coop.snapshot"],"content_format":1,"content_fingerprint":"","app_build_id":""}`)
	if !responses[1].OK {
		t.Fatalf("ping failed: %+v", responses[1].Error)
	}
	assertJSONEqual(t, responses[1].Result, `{"pong":true}`)
	if !responses[2].OK {
		t.Fatalf("session.create failed: %+v", responses[2].Error)
	}
	if responses[3].OK || responses[3].Error.Code != protocol.CodeBadRequest {
		t.Fatalf("malformed line response = ok=%v error=%+v, want bad_request", responses[3].OK, responses[3].Error)
	}
	if !responses[4].OK || !responses[5].OK || !responses[6].OK {
		t.Fatalf("lifecycle responses failed: %+v / %+v / %+v", responses[4].Error, responses[5].Error, responses[6].Error)
	}
	ready := commandResult(t, responses[4])
	if ready.View.Status != game.StatusRunning || ready.View.Revision != 1 {
		t.Fatalf("level.ready view = %+v", ready.View)
	}
	picked := commandResult(t, responses[5])
	if picked.Accepted == nil || picked.Accepted.Coins != 2 || picked.View.Score != 100 || picked.View.Coins.Collected != 2 {
		t.Fatalf("pickups result = %+v (accepted %+v)", picked.View, picked.Accepted)
	}
	snap := snapshotView(t, responses[6])
	if snap != picked.View {
		t.Fatalf("snapshot differs from pickups view:\n got %+v\nwant %+v", snap, picked.View)
	}

	// stdout carries protocol JSON only; logs go to stderr.
	for _, line := range strings.Split(strings.TrimSuffix(out.String(), "\n"), "\n") {
		if !strings.HasPrefix(line, "{") {
			t.Fatalf("non-JSON line on stdout: %q", line)
		}
	}
	errText := errOut.String()
	if !strings.Contains(errText, "sonya-server 0.2.0: protocol 3, content format 1") {
		t.Fatalf("startup line missing from stderr: %q", errText)
	}
	if !strings.Contains(errText, "1 malformed request line") {
		t.Fatalf("malformed-lines summary missing from stderr: %q", errText)
	}
	if strings.Contains(out.String(), "malformed") || strings.Contains(out.String(), "sonya-server 0.2.0:") {
		t.Fatalf("diagnostics leaked to stdout: %s", out.String())
	}
}

func TestRunHandlesLongLines(t *testing.T) {
	pad := strings.Repeat("x", 200_000)
	longUnknown := strings.Repeat("t", 200_000)
	input := wire(1, "session.create", `{"timer_enabled":false,"pad":"`+pad+`"}`) + "\n" +
		wire(2, "ping", "") + "\n" +
		commandWire(3, "run-1", 1, `{"type":"`+longUnknown+`"}`) + "\n"

	var out, errOut bytes.Buffer
	if err := Run(context.Background(), strings.NewReader(input), &out, &errOut, testOptions(lifecycleManifest())); err != nil {
		t.Fatalf("Run() error = %v", err)
	}
	responses := splitResponses(t, out.String())
	if len(responses) != 3 {
		t.Fatalf("got %d responses, want 3", len(responses))
	}
	if !responses[0].OK || !responses[1].OK {
		t.Fatalf("long create/ping failed: %+v / %+v", responses[0].Error, responses[1].Error)
	}
	if responses[2].OK || responses[2].Error.Code != protocol.CodeUnknownCommand {
		t.Fatalf("long unknown command = ok=%v error=%+v, want unknown_command", responses[2].OK, responses[2].Error)
	}
	if !strings.Contains(errOut.String(), "sonya-server") {
		t.Fatalf("startup line missing from stderr: %q", errOut.String())
	}
}

func TestRunEOFCases(t *testing.T) {
	t.Run("empty input", func(t *testing.T) {
		var out, errOut bytes.Buffer
		if err := Run(context.Background(), strings.NewReader(""), &out, &errOut, testOptions(lifecycleManifest())); err != nil {
			t.Fatalf("Run() error = %v, want nil", err)
		}
		if out.Len() != 0 {
			t.Fatalf("empty input produced output: %q", out.String())
		}
		if !strings.Contains(errOut.String(), "sonya-server") {
			t.Fatalf("startup line missing from stderr: %q", errOut.String())
		}
	})
	t.Run("only blank lines", func(t *testing.T) {
		var out, errOut bytes.Buffer
		if err := Run(context.Background(), strings.NewReader("\n\r\n   \n\t\n"), &out, &errOut, testOptions(lifecycleManifest())); err != nil {
			t.Fatalf("Run() error = %v, want nil", err)
		}
		if out.Len() != 0 {
			t.Fatalf("blank lines produced output: %q", out.String())
		}
		if strings.Contains(errOut.String(), "malformed") {
			t.Fatalf("blank lines were counted as malformed: %q", errOut.String())
		}
	})
	t.Run("single line without newline", func(t *testing.T) {
		var out, errOut bytes.Buffer
		line := wire(7, "ping", "")
		if err := Run(context.Background(), strings.NewReader(line), &out, &errOut, testOptions(lifecycleManifest())); err != nil {
			t.Fatalf("Run() error = %v, want nil", err)
		}
		responses := splitResponses(t, out.String())
		if len(responses) != 1 || responses[0].ID != 7 || !responses[0].OK {
			t.Fatalf("partial final line not processed: %+v", responses)
		}
	})
	t.Run("nil ctx and nil errOut are tolerated", func(t *testing.T) {
		var out bytes.Buffer
		input := wire(1, "ping", "") + "\n"
		if err := Run(nil, strings.NewReader(input), &out, nil, testOptions(lifecycleManifest())); err != nil { //nolint:staticcheck // nil ctx is an edge case under test
			t.Fatalf("Run() error = %v, want nil", err)
		}
		responses := splitResponses(t, out.String())
		if len(responses) != 1 || !responses[0].OK {
			t.Fatalf("unexpected responses: %+v", responses)
		}
	})
	t.Run("nil reader or writer is an error, not a panic", func(t *testing.T) {
		if err := Run(context.Background(), nil, io.Discard, io.Discard, testOptions(lifecycleManifest())); err == nil {
			t.Fatalf("Run(nil reader) returned nil error")
		}
		if err := Run(context.Background(), strings.NewReader(""), nil, io.Discard, testOptions(lifecycleManifest())); err == nil {
			t.Fatalf("Run(nil writer) returned nil error")
		}
	})
}

type failingReader struct{ err error }

func (r failingReader) Read([]byte) (int, error) { return 0, r.err }

type failingWriter struct{ err error }

func (w failingWriter) Write([]byte) (int, error) { return 0, w.err }

func TestRunReturnsReadAndWriteErrors(t *testing.T) {
	t.Run("read error", func(t *testing.T) {
		boom := errors.New("read boom")
		var out, errOut bytes.Buffer
		err := Run(context.Background(), failingReader{err: boom}, &out, &errOut, testOptions(lifecycleManifest()))
		if !errors.Is(err, boom) {
			t.Fatalf("Run() error = %v, want wrapped read boom", err)
		}
		if !strings.Contains(errOut.String(), "sonya-server") {
			t.Fatalf("startup line missing from stderr on read error: %q", errOut.String())
		}
	})
	t.Run("write error", func(t *testing.T) {
		boom := errors.New("write boom")
		input := wire(1, "ping", "") + "\n" + wire(2, "ping", "") + "\n"
		var errOut bytes.Buffer
		err := Run(context.Background(), strings.NewReader(input), failingWriter{err: boom}, &errOut, testOptions(lifecycleManifest()))
		if !errors.Is(err, boom) {
			t.Fatalf("Run() error = %v, want wrapped write boom", err)
		}
		if !strings.Contains(err.Error(), "write response") {
			t.Fatalf("write error lacks context: %v", err)
		}
	})
}

func TestRunTickerAdvancesTimer(t *testing.T) {
	opts := testOptions(lifecycleManifest())
	opts.TickInterval = 2 * time.Millisecond
	pr, pw := io.Pipe()
	out := &chanWriter{ch: make(chan string, 64)}
	var errOut bytes.Buffer
	done := make(chan error, 1)
	go func() { done <- Run(context.Background(), pr, out, &errOut, opts) }()
	t.Cleanup(func() { _ = pw.Close() })

	writeLine(t, pw, wire(1, "session.create", `{"timer_enabled":true}`))
	create := awaitLine(t, out.ch)
	if !create.OK {
		t.Fatalf("session.create failed: %+v", create.Error)
	}
	writeLine(t, pw, commandWire(2, "run-1", 1, `{"type":"level.ready"}`))
	ready := awaitLine(t, out.ch)
	if !ready.OK {
		t.Fatalf("level.ready failed: %+v", ready.Error)
	}
	if v := commandResult(t, ready).View; v.Timer.RemainingMS != 300000 || v.Revision != 1 {
		t.Fatalf("after level.ready: timer=%+v revision=%d", v.Timer, v.Revision)
	}

	// Let the real-time ticker drive the game timer.
	deadline := time.Now().Add(3 * time.Second)
	var v game.View
	for {
		time.Sleep(150 * time.Millisecond)
		writeLine(t, pw, snapshotWire(3, "run-1"))
		snap := awaitLine(t, out.ch)
		if !snap.OK {
			t.Fatalf("snapshot failed: %+v", snap.Error)
		}
		v = snapshotView(t, snap)
		if v.Status != game.StatusRunning || time.Now().After(deadline) {
			break
		}
		if v.Timer.RemainingMS < 300000 {
			break
		}
	}
	if v.Status != game.StatusRunning {
		t.Fatalf("status after ticking = %q, want running", v.Status)
	}
	if v.Timer.RemainingMS >= 300000 || v.Timer.RemainingMS <= 0 {
		t.Fatalf("ticker did not advance the timer: %+v", v.Timer)
	}
	if v.Revision <= 1 {
		t.Fatalf("revision after ticking = %d, want > 1", v.Revision)
	}
	if v.Timer.Display == "--:--" {
		t.Fatalf("enabled timer shows disabled display: %+v", v.Timer)
	}

	// Closing stdin is a clean shutdown: Run returns nil and the ticker is
	// stopped before Run returns.
	if err := pw.Close(); err != nil {
		t.Fatalf("closing input pipe: %v", err)
	}
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("Run() error after EOF = %v, want nil", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("Run did not return after stdin EOF")
	}
	if !strings.Contains(errOut.String(), "sonya-server 0.2.0: protocol 3") {
		t.Fatalf("startup line missing from stderr: %q", errOut.String())
	}
}

func TestRunTickerExpiresShortTimer(t *testing.T) {
	opts := testOptions(singleLevelManifest(0.05))
	opts.TickInterval = 2 * time.Millisecond
	pr, pw := io.Pipe()
	out := &chanWriter{ch: make(chan string, 64)}
	done := make(chan error, 1)
	go func() { done <- Run(context.Background(), pr, out, io.Discard, opts) }()
	t.Cleanup(func() { _ = pw.Close() })

	writeLine(t, pw, wire(1, "session.create", `{"timer_enabled":true}`))
	if r := awaitLine(t, out.ch); !r.OK {
		t.Fatalf("session.create failed: %+v", r.Error)
	}
	writeLine(t, pw, commandWire(2, "run-1", 1, `{"type":"level.ready"}`))
	if r := awaitLine(t, out.ch); !r.OK {
		t.Fatalf("level.ready failed: %+v", r.Error)
	}

	// The 0.05 s timer must expire through real ticker ticks.
	deadline := time.Now().Add(5 * time.Second)
	var v game.View
	reqID := int64(10)
	for {
		time.Sleep(25 * time.Millisecond)
		reqID++
		writeLine(t, pw, snapshotWire(reqID, "run-1"))
		snap := awaitLine(t, out.ch)
		if !snap.OK {
			t.Fatalf("snapshot failed: %+v", snap.Error)
		}
		v = snapshotView(t, snap)
		if v.Status == game.StatusGameOver || time.Now().After(deadline) {
			break
		}
	}
	if v.Status != game.StatusGameOver || v.Reason != game.ReasonTimeUp {
		t.Fatalf("after real-time ticks: status=%q reason=%q, want game_over/time_up", v.Status, v.Reason)
	}
	if v.Timer.RemainingMS != 0 || v.Timer.Display != "00:00" {
		t.Fatalf("timer after ticker expiry = %+v, want 0ms/00:00", v.Timer)
	}

	// The expired session rejects commands over the wire too.
	writeLine(t, pw, commandWire(reqID+1, "run-1", 2, `{"type":"pickups","coins":1}`))
	reject := awaitLine(t, out.ch)
	if reject.OK || reject.Error.Code != protocol.CodeInvalidState {
		t.Fatalf("command after ticker expiry = ok=%v error=%+v, want invalid_state", reject.OK, reject.Error)
	}

	if err := pw.Close(); err != nil {
		t.Fatalf("closing input pipe: %v", err)
	}
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("Run() error after EOF = %v, want nil", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("Run did not return after stdin EOF")
	}
}

func TestRunStopsTickerOnContextCancellation(t *testing.T) {
	opts := testOptions(lifecycleManifest())
	opts.TickInterval = 2 * time.Millisecond
	pr, pw := io.Pipe()
	out := &chanWriter{ch: make(chan string, 16)}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- Run(ctx, pr, out, io.Discard, opts) }()

	writeLine(t, pw, wire(1, "ping", ""))
	if r := awaitLine(t, out.ch); !r.OK {
		t.Fatalf("ping failed: %+v", r.Error)
	}
	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("Run() error after context cancellation = %v, want nil", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("Run did not return after context cancellation")
	}
	// Release the reader goroutine, which may be blocked in Read on the pipe.
	_ = pw.Close()
}

func TestRunStopsTickerOnEOFWithoutLeakingGoroutines(t *testing.T) {
	opts := testOptions(lifecycleManifest())
	opts.TickInterval = time.Millisecond

	// Warm up the runtime and the test's own helpers first.
	var warmOut bytes.Buffer
	if err := Run(context.Background(), strings.NewReader(""), &warmOut, io.Discard, opts); err != nil {
		t.Fatalf("warm-up Run() error = %v", err)
	}
	before := runtime.NumGoroutine()

	input := wire(1, "session.create", `{"timer_enabled":true}`) + "\n" +
		commandWire(2, "run-1", 1, `{"type":"level.ready"}`) + "\n"
	var out, errOut bytes.Buffer
	if err := Run(context.Background(), strings.NewReader(input), &out, &errOut, opts); err != nil {
		t.Fatalf("Run() error = %v", err)
	}
	// Run waits for its ticker and reader before returning, so the count must
	// drop back to the baseline almost immediately.
	deadline := time.Now().Add(2 * time.Second)
	for {
		after := runtime.NumGoroutine()
		if after <= before {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("goroutine leak: before Run %d, after Run %d", before, after)
		}
		time.Sleep(5 * time.Millisecond)
	}
}
