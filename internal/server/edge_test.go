package server

import (
	"encoding/json"
	"fmt"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/nikolaypopov86/sonya-adventures2/internal/game"
	"github.com/nikolaypopov86/sonya-adventures2/internal/protocol"
)

// weirdLines are malformed or hostile request lines that must never panic the
// handler. Each is sent to a service that already has an active run-1 session
// so that deep session.command parsing is exercised too.
func weirdLines() []string {
	deepParams := strings.Repeat(`{"a":`, 2000) + `1` + strings.Repeat(`}`, 2000)
	deepArray := strings.Repeat("[", 3000) + "0" + strings.Repeat("]", 3000)
	return []string{
		"",
		" ",
		"\t\r",
		"null",
		"[]",
		"{}",
		"{",
		"}",
		"not json",
		`"just a string"`,
		`{"v":3,"id":1,"method":"session.command","params":null}`,
		`{"v":3,"id":1,"method":"session.command","params":[]}`,
		`{"v":3,"id":1,"method":"session.command","params":"run-1"}`,
		`{"v":3,"id":1,"method":"session.command","params":{"session_id":null,"seq":null,"command":null}}`,
		`{"v":3,"id":1,"method":"session.command","params":{"session_id":"run-1","command":{"type":"pickups","coins":1}}}`,
		`{"v":3,"id":1,"method":"session.command","params":{"session_id":"run-1","seq":9223372036854775807,"command":{"type":"pickups","coins":9223372036854775807,"fruits":9223372036854775807,"hearts":9223372036854775807}}}`,
		`{"v":3,"id":1,"method":"session.command","params":{"session_id":"run-1","seq":1,"command":{"type":"pickups","coins":9223372036854775808}}}`,
		`{"v":3,"id":1,"method":"session.command","params":{"session_id":"run-1","seq":1,"command":{"type":"pickups","coins":1e999}}}`,
		`{"v":3,"id":1,"method":"session.command","params":{"session_id":"run-1","seq":1,"command":{"type":"pickups","coins":-99999999999999999999999999}}}`,
		`{"v":3,"id":1,"method":"session.command","params":{"session_id":"run-1","seq":1,"command":{"type":"pickups","coins":1,"fruits":2,"hearts":3,"coins":4}}}`,
		`{"v":3,"id":1,"method":"session.command","params":{"session_id":"run-1","seq":1,"command":{"type":"set_timer_enabled","enabled":false}}}`,
		`{"v":3,"id":1,"method":"session.command","params":{"session_id":"run-1","seq":1,"command":` + deepArray + `}}`,
		`{"v":3,"id":1,"method":"session.command","params":{"session_id":"run-1","seq":1,"command":{"type":"pickups","coins":1,"junk":` + deepArray + `}}}`,
		`{"v":3,"id":1,"method":"session.command","params":` + deepParams + `}`,
		`{"v":3,"id":9223372036854775807,"method":"session.snapshot","params":{"session_id":"run-1"}}`,
		`{"v":3,"id":9223372036854775808,"method":"session.snapshot","params":{"session_id":"run-1"}}`,
		`{"v":3,"id":-9223372036854775808,"method":"session.snapshot","params":{"session_id":"run-1"}}`,
		`{"v":3,"id":1,"method":"` + strings.Repeat("m", 50000) + `"}`,
		`{"v":3,"id":1,"method":"session.snapshot","params":{"session_id":"` + strings.Repeat("s", 50000) + `"}}`,
		`{"v":3,"id":1,"method":"session.create","params":{"timer_enabled":true,"pad":"` + strings.Repeat("x", 50000) + `"}}`,
		`{"v":3,"id":1,"method":"session.command","params":{"session_id":"run-1","seq":1,"command":{"type":"pickups","coins":-0}}}`,
		`{"v":3,"id":1,"method":"session.command","params":{"session_id":"run-1","seq":1,"command":{"type":"pickups","coins":0.0}}}`,
		`{"v":3,"id":1,"method":"session.command","params":{"session_id":"run-1","seq":1e2,"command":{"type":"pickups"}}}`,
		`{"v":3,"id":1,"method":"session.command","params":{"session_id":"run-1","seq":1.0,"command":{"type":"pickups"}}}`,
		`{"v":3,"id":1,"method":"session.command","params":{"session_id":"run-1","seq":1,"command":{"type":"pickups"}},"extra":[1,2,3]}`,
		`{"v":3,"id":1,"method":"session.command","params":{"session_id":"run-1","seq":1,"command":{"type":"pickups"}},"v":1}`,
	}
}

func TestHandleLineNeverPanicsOnMalformedInput(t *testing.T) {
	for i, line := range weirdLines() {
		t.Run(fmt.Sprintf("line-%02d", i), func(t *testing.T) {
			svc := newTestService(lifecycleManifest())
			if r := svc.HandleLine([]byte(wire(1, "session.create", `{"timer_enabled":false}`))); !json.Valid(r) {
				t.Fatalf("setup create returned invalid JSON: %s", r)
			}
			resp := svc.HandleLine([]byte(line))
			if len(resp) == 0 {
				t.Fatalf("empty response for %q", line)
			}
			if !json.Valid(resp) {
				t.Fatalf("invalid JSON response for %q: %s", line, resp)
			}
			var generic map[string]json.RawMessage
			if err := json.Unmarshal(resp, &generic); err != nil {
				t.Fatalf("response for %q is not a JSON object: %v (%s)", line, err, resp)
			}
			if _, has := generic["ok"]; !has {
				t.Fatalf("response for %q has no ok field: %s", line, resp)
			}
			if _, has := generic["id"]; !has {
				t.Fatalf("response for %q has no id field: %s", line, resp)
			}
		})
	}

	// Invalid UTF-8 bytes must not panic either.
	invalid := [][]byte{
		{0xff, 0xfe, 0xfd},
		append([]byte(`{"v":3,"id":1,"method":"`), 0xff, 0xfe, '"', '}'),
		append([]byte(`{"v":3,"id":1,"method":"ping","params":{"x":"`), 0xc3, 0x28, '"', '}', '}'),
	}
	for i, line := range invalid {
		svc := newTestService(lifecycleManifest())
		resp := svc.HandleLine(line)
		if !json.Valid(resp) {
			t.Fatalf("invalid UTF-8 case %d returned invalid JSON: %s", i, resp)
		}
		var generic map[string]json.RawMessage
		if err := json.Unmarshal(resp, &generic); err != nil {
			t.Fatalf("invalid UTF-8 case %d response is not an object: %v", i, err)
		}
		if _, has := generic["ok"]; !has {
			t.Fatalf("invalid UTF-8 case %d response has no ok field", i)
		}
	}
}

// TestConcurrentHandleLineAndTick hammers one service from many goroutines
// (commands, snapshots, hello and the ticker) under -race. It checks that
// every response is well-formed, that only expected command errors occur, and
// that the final state is internally consistent.
func TestConcurrentHandleLineAndTick(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	sid := createSession(t, svc, true)
	if r := mustCommandOK(t, svc, 2, sid, 1, `{"type":"level.ready"}`); r.View.Status != game.StatusRunning {
		t.Fatalf("level.ready failed: %+v", r.View)
	}

	const workers = 8
	const iterations = 30
	var wg sync.WaitGroup
	var seqSource atomic.Int64
	seqSource.Store(1)
	var acceptedCoins atomic.Int64

	check := func(line string, raw []byte) (wireResponse, bool) {
		var resp wireResponse
		if err := json.Unmarshal(raw, &resp); err != nil {
			t.Errorf("invalid response JSON for %s: %v (%s)", line, err, raw)
			return resp, false
		}
		var generic map[string]json.RawMessage
		if err := json.Unmarshal(raw, &generic); err != nil {
			t.Errorf("response is not an object for %s: %v", line, err)
			return resp, false
		}
		if _, has := generic["ok"]; !has {
			t.Errorf("response has no ok field for %s: %s", line, raw)
			return resp, false
		}
		return resp, true
	}

	for w := 0; w < workers; w++ {
		wg.Add(1)
		go func(w int) {
			defer wg.Done()
			for i := 0; i < iterations; i++ {
				reqID := int64(10000 + w*1000 + i)
				switch (w + i) % 3 {
				case 0:
					seq := seqSource.Add(1)
					line := commandWire(reqID, sid, seq, `{"type":"pickups","coins":1}`)
					resp, ok := check(line, svc.HandleLine([]byte(line)))
					if !ok {
						continue
					}
					if !resp.OK {
						switch resp.Error.Code {
						case protocol.CodeSeqOutOfOrder, protocol.CodeInvalidState:
							// Expected under concurrency: arrival order differs
							// from seq allocation order, or coins ran out.
						default:
							t.Errorf("unexpected pickups error code %q: %s", resp.Error.Code, line)
						}
						continue
					}
					var res struct {
						View     game.View     `json:"view"`
						Accepted *game.Pickups `json:"accepted"`
					}
					if err := json.Unmarshal(resp.Result, &res); err != nil {
						t.Errorf("pickups result does not decode: %v (%s)", err, resp.Result)
						continue
					}
					if res.Accepted == nil || res.Accepted.Coins != 1 {
						t.Errorf("pickups accepted = %+v, want 1 coin", res.Accepted)
						continue
					}
					acceptedCoins.Add(int64(res.Accepted.Coins))
					if res.View.Score != 50*res.View.Coins.Collected {
						t.Errorf("inconsistent view: score %d with %d coins collected", res.View.Score, res.View.Coins.Collected)
					}
					if res.View.Revision < 2 || res.View.Status != game.StatusRunning {
						t.Errorf("unexpected pickups view: %+v", res.View)
					}
				case 1:
					line := snapshotWire(reqID, sid)
					resp, ok := check(line, svc.HandleLine([]byte(line)))
					if ok && !resp.OK {
						t.Errorf("snapshot failed during concurrency: %+v", resp.Error)
					}
				case 2:
					line := wire(reqID, "hello", "")
					resp, ok := check(line, svc.HandleLine([]byte(line)))
					if ok && !resp.OK {
						t.Errorf("hello failed during concurrency: %+v", resp.Error)
					}
				}
			}
		}(w)
	}
	// A ticker goroutine drives the Timer concurrently with the requests.
	wg.Add(1)
	go func() {
		defer wg.Done()
		for i := 0; i < 100; i++ {
			svc.Tick(time.Millisecond)
			time.Sleep(time.Millisecond)
		}
	}()
	wg.Wait()

	final := snapshotNow(t, svc, sid)
	if final.Coins.Collected != int(acceptedCoins.Load()) {
		t.Fatalf("final coins collected = %d, but %d coins were accepted", final.Coins.Collected, acceptedCoins.Load())
	}
	if final.Coins.Collected > final.Coins.Total {
		t.Fatalf("coins collected %d exceeds total %d", final.Coins.Collected, final.Coins.Total)
	}
	if final.Score != 50*final.Coins.Collected {
		t.Fatalf("final score = %d with %d coins collected, want %d", final.Score, final.Coins.Collected, 50*final.Coins.Collected)
	}
	if final.Status != game.StatusRunning || final.Lives != 5 || final.Revision < 2 {
		t.Fatalf("final view = %+v", final)
	}
	if final.Timer.RemainingMS <= 0 || final.Timer.RemainingMS > 300000 {
		t.Fatalf("final timer = %+v", final.Timer)
	}
}

// TestConcurrentCreatesAllocateUniqueIDs checks that the session counter is
// serialised: concurrent creates get distinct sequential run-<N> ids.
func TestConcurrentCreatesAllocateUniqueIDs(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	const count = 24
	var wg sync.WaitGroup
	ids := make(chan string, count)
	for i := 0; i < count; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			raw := svc.HandleLine([]byte(wire(int64(1000+i), "session.create", `{"timer_enabled":false}`)))
			var resp wireResponse
			if err := json.Unmarshal(raw, &resp); err != nil {
				t.Errorf("create response is invalid JSON: %v (%s)", err, raw)
				return
			}
			if !resp.OK {
				t.Errorf("concurrent create failed: %s", raw)
				return
			}
			var res struct {
				SessionID string `json:"session_id"`
			}
			if err := json.Unmarshal(resp.Result, &res); err != nil {
				t.Errorf("create result does not decode: %v (%s)", err, resp.Result)
				return
			}
			ids <- res.SessionID
		}(i)
	}
	wg.Wait()
	close(ids)

	seen := make(map[string]bool, count)
	for id := range ids {
		if seen[id] {
			t.Errorf("duplicate session id %q", id)
		}
		seen[id] = true
	}
	if len(seen) != count {
		t.Fatalf("got %d unique session ids, want %d", len(seen), count)
	}
	for n := 1; n <= count; n++ {
		if !seen[fmt.Sprintf("run-%d", n)] {
			t.Errorf("missing session id run-%d (got %v)", n, seen)
		}
	}
}

// FuzzHandleLine runs as a seed-corpus test in normal `go test` runs and can
// be fuzzed with `go test -fuzz=FuzzHandleLine ./internal/server`. Whatever
// the bytes, the handler must not panic and must return a JSON object
// envelope with "id" and "ok".
func FuzzHandleLine(f *testing.F) {
	seeds := []string{
		`{"v":3,"id":1,"method":"hello"}`,
		`{"v":3,"id":1,"method":"ping","params":{}}`,
		`{"v":3,"id":1,"method":"session.create","params":{"timer_enabled":true}}`,
		`{"v":3,"id":2,"method":"session.command","params":{"session_id":"run-1","seq":1,"command":{"type":"level.ready"}}}`,
		`{"v":3,"id":3,"method":"session.command","params":{"session_id":"run-1","seq":2,"command":{"type":"pickups","coins":1,"fruits":2,"hearts":3}}}`,
		`{"v":3,"id":4,"method":"session.snapshot","params":{"session_id":"run-1"}}`,
		`{"v":3,"id":5,"method":"session.close","params":{"session_id":"run-1"}}`,
		`{"v":3,"id":6,"method":"session.command","params":{"session_id":"run-1","seq":9223372036854775807,"command":{"type":"pickups","coins":9223372036854775807}}}`,
		`not json`,
		``,
	}
	for _, s := range seeds {
		f.Add([]byte(s))
	}
	f.Fuzz(func(t *testing.T, line []byte) {
		svc := newTestService(lifecycleManifest())
		resp := svc.HandleLine(line)
		if len(resp) == 0 {
			t.Fatalf("empty response for %q", line)
		}
		if !json.Valid(resp) {
			t.Fatalf("invalid JSON response for %q: %s", line, resp)
		}
		var generic map[string]json.RawMessage
		if err := json.Unmarshal(resp, &generic); err != nil {
			t.Fatalf("response for %q is not an object: %v", line, err)
		}
		if _, has := generic["ok"]; !has {
			t.Fatalf("response for %q has no ok field: %s", line, resp)
		}
		if _, has := generic["id"]; !has {
			t.Fatalf("response for %q has no id field: %s", line, resp)
		}
	})
}
