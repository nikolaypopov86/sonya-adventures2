package server

import (
	"encoding/json"
	"fmt"
	"reflect"
	"testing"

	"github.com/nikolaypopov86/sonya-adventures2/internal/game"
)

// memManifest is an in-memory game.Manifest for server tests.
type memManifest struct {
	levels map[int]game.LevelMeta
}

func (m *memManifest) Level(number int) (game.LevelMeta, bool) {
	meta, ok := m.levels[number]
	return meta, ok
}

func (m *memManifest) NextLevel(number int) (int, bool) {
	meta, ok := m.levels[number]
	if !ok || meta.NextLevel <= 0 {
		return 0, false
	}
	if _, ok := m.levels[meta.NextLevel]; !ok {
		return 0, false
	}
	return meta.NextLevel, true
}

func testRules() game.Rules {
	return game.Rules{
		CoinScore:    50,
		FruitScore:   100,
		StartLives:   5,
		MaxLives:     7,
		StartLevel:   1,
		TickHz:       60,
		MaxFrameTime: 0.25,
		MaxSteps:     8,
	}
}

// lifecycleManifest has three levels. Level 1 matches the docs/protocol.md
// example (300 s, 63 coins, 17 fruits, wall, next 2).
func lifecycleManifest() *memManifest {
	return &memManifest{levels: map[int]game.LevelMeta{
		1: {Number: 1, TimerSeconds: 300, CoinsTotal: 63, FruitsTotal: 17, HeartsTotal: 1, HasWall: true, NextLevel: 2},
		2: {Number: 2, TimerSeconds: 120, CoinsTotal: 4, FruitsTotal: 2, HeartsTotal: 1, HasWall: true, NextLevel: 3},
		3: {Number: 3, TimerSeconds: 60, CoinsTotal: 1, FruitsTotal: 0, HeartsTotal: 0, HasWall: false, NextLevel: 0},
	}}
}

// singleLevelManifest builds a one-level manifest with the given timer length.
func singleLevelManifest(timerSeconds float64) *memManifest {
	return &memManifest{levels: map[int]game.LevelMeta{
		1: {Number: 1, TimerSeconds: timerSeconds, CoinsTotal: 3, FruitsTotal: 2, HasWall: false, NextLevel: 0},
	}}
}

// linearManifest builds count levels 1..count with no walls/fruits so that
// every exit.reached simply advances to the next level.
func linearManifest(count int) *memManifest {
	levels := make(map[int]game.LevelMeta, count)
	for n := 1; n <= count; n++ {
		next := n + 1
		if n == count {
			next = 0
		}
		levels[n] = game.LevelMeta{
			Number:       n,
			TimerSeconds: 300,
			CoinsTotal:   1,
			FruitsTotal:  0,
			NextLevel:    next,
		}
	}
	return &memManifest{levels: levels}
}

func testOptions(manifest game.Manifest) Options {
	return Options{Manifest: manifest, Rules: testRules(), Version: "0.8.0"}
}

func newTestService(manifest game.Manifest) *Service {
	return New(testOptions(manifest))
}

// wireError is the error object of an error response.
type wireError struct {
	Code     string `json:"code"`
	Message  string `json:"message"`
	Replayed bool   `json:"replayed"`
}

// wireResponse is the decoded response envelope.
type wireResponse struct {
	ID     int64           `json:"id"`
	OK     bool            `json:"ok"`
	Result json.RawMessage `json:"result"`
	Error  *wireError      `json:"error"`

	// rawResult is the undecoded JSON of the result field (nil when absent),
	// kept to assert the literal response shape (object, not base64 string).
	rawResult json.RawMessage
}

// parseWire decodes a response and checks the envelope invariants: ok is
// present; success has result and no error; failure has error (with non-empty
// code and message) and no result. The raw bytes are returned via rawResult.
func parseWire(t *testing.T, raw []byte) wireResponse {
	t.Helper()
	var generic map[string]json.RawMessage
	if err := json.Unmarshal(raw, &generic); err != nil {
		t.Fatalf("response is not a JSON object: %v\n%s", err, raw)
	}
	if _, present := generic["ok"]; !present {
		t.Fatalf("response has no ok field: %s", raw)
	}
	var resp wireResponse
	if err := json.Unmarshal(raw, &resp); err != nil {
		t.Fatalf("response envelope does not decode: %v\n%s", err, raw)
	}
	resp.rawResult = generic["result"]
	if resp.OK {
		if _, has := generic["error"]; has {
			t.Fatalf("ok=true response has an error field: %s", raw)
		}
		if _, has := generic["result"]; !has {
			t.Fatalf("ok=true response has no result field: %s", raw)
		}
	} else {
		if resp.Error == nil {
			t.Fatalf("ok=false response has no error object: %s", raw)
		}
		if _, has := generic["result"]; has {
			t.Fatalf("ok=false response has a result field: %s", raw)
		}
		if resp.Error.Code == "" || resp.Error.Message == "" {
			t.Fatalf("error must have a non-empty code and message: %s", raw)
		}
	}
	if _, has := generic["error"]; has {
		var errObj map[string]json.RawMessage
		if err := json.Unmarshal(generic["error"], &errObj); err != nil {
			t.Fatalf("error field is not an object: %v\n%s", err, raw)
		}
		for _, key := range []string{"code", "message"} {
			if _, ok := errObj[key]; !ok {
				t.Fatalf("error object has no %q field: %s", key, raw)
			}
		}
	}
	return resp
}

func do(t *testing.T, svc *Service, line string) wireResponse {
	t.Helper()
	return parseWire(t, svc.HandleLine([]byte(line)))
}

// wire builds a request envelope. params == "" means an empty object.
func wire(id int64, method, params string) string {
	if params == "" {
		params = "{}"
	}
	return fmt.Sprintf(`{"v":3,"id":%d,"method":%q,"params":%s}`, id, method, params)
}

// commandWire builds a session.command request for the given command object.
func commandWire(id int64, sessionID string, seq int64, command string) string {
	params := fmt.Sprintf(`{"session_id":%q,"seq":%d,"command":%s}`, sessionID, seq, command)
	return wire(id, "session.command", params)
}

func snapshotWire(id int64, sessionID string) string {
	return wire(id, "session.snapshot", fmt.Sprintf(`{"session_id":%q}`, sessionID))
}

func closeWire(id int64, sessionID string) string {
	return wire(id, "session.close", fmt.Sprintf(`{"session_id":%q}`, sessionID))
}

func decodeResult(t *testing.T, resp wireResponse, dst any) {
	t.Helper()
	if len(resp.Result) == 0 {
		t.Fatalf("response has no result to decode (error %+v)", resp.Error)
	}
	if err := json.Unmarshal(resp.Result, dst); err != nil {
		t.Fatalf("result does not decode into %T: %v\n%s", dst, err, resp.Result)
	}
}

func commandResult(t *testing.T, resp wireResponse) game.Result {
	t.Helper()
	var res game.Result
	decodeResult(t, resp, &res)
	return res
}

func snapshotView(t *testing.T, resp wireResponse) game.View {
	t.Helper()
	var wrapper struct {
		View game.View `json:"view"`
	}
	decodeResult(t, resp, &wrapper)
	return wrapper.View
}

// createSession creates the "run-1" session and returns its id.
func createSession(t *testing.T, svc *Service, timerEnabled bool) string {
	t.Helper()
	var create struct {
		SessionID string       `json:"session_id"`
		View      game.View    `json:"view"`
		Events    []game.Event `json:"events"`
	}
	resp := do(t, svc, wire(1, "session.create", fmt.Sprintf(`{"timer_enabled":%v}`, timerEnabled)))
	if !resp.OK {
		t.Fatalf("session.create failed: %+v", resp.Error)
	}
	decodeResult(t, resp, &create)
	if create.SessionID == "" || create.View.SessionID != create.SessionID {
		t.Fatalf("bad session.create result: %+v", create)
	}
	if create.Events == nil {
		t.Fatalf("session.create result events is nil")
	}
	return create.SessionID
}

// mustCommandOK sends a command that must succeed and returns its result.
func mustCommandOK(t *testing.T, svc *Service, id int64, sid string, seq int64, command string) game.Result {
	t.Helper()
	resp := do(t, svc, commandWire(id, sid, seq, command))
	if !resp.OK {
		t.Fatalf("command %s seq %d failed: %+v", command, seq, resp.Error)
	}
	return commandResult(t, resp)
}

// mustCommandErr sends a command that must fail with wantCode and returns the
// response (for replay checks).
func mustCommandErr(t *testing.T, svc *Service, id int64, sid string, seq int64, command, wantCode string) wireResponse {
	t.Helper()
	resp := do(t, svc, commandWire(id, sid, seq, command))
	if resp.OK {
		t.Fatalf("command %s seq %d unexpectedly succeeded", command, seq)
	}
	if resp.Error.Code != wantCode {
		t.Fatalf("command %s seq %d error code = %q (%s), want %q", command, seq, resp.Error.Code, resp.Error.Message, wantCode)
	}
	return resp
}

// snapshotNow asks for the current view using an arbitrary request id (the
// server does not enforce id uniqueness).
func snapshotNow(t *testing.T, svc *Service, sid string) game.View {
	t.Helper()
	resp := do(t, svc, snapshotWire(900000, sid))
	if !resp.OK {
		t.Fatalf("snapshot failed: %+v", resp.Error)
	}
	return snapshotView(t, resp)
}

// assertReplayedResult checks that replay is the cached copy of first: the
// first response is unmarked, the replay carries "replayed": true and is
// otherwise identical.
func assertReplayedResult(t *testing.T, first, replay wireResponse) {
	t.Helper()
	if !replay.OK {
		t.Fatalf("replay failed: %+v", replay.Error)
	}
	var firstMap, replayMap map[string]any
	if err := json.Unmarshal(first.Result, &firstMap); err != nil {
		t.Fatalf("first result does not decode: %v (%s)", err, first.Result)
	}
	if err := json.Unmarshal(replay.Result, &replayMap); err != nil {
		t.Fatalf("replayed result does not decode: %v (%s)", err, replay.Result)
	}
	if _, marked := firstMap["replayed"]; marked {
		t.Fatalf("first response must not be marked replayed: %s", first.Result)
	}
	if replayMap["replayed"] != true {
		t.Fatalf("replayed response has no replayed:true marker: %s", replay.Result)
	}
	delete(replayMap, "replayed")
	if !reflect.DeepEqual(firstMap, replayMap) {
		t.Fatalf("replayed result differs from the original:\nfirst:  %s\nreplay: %s", first.Result, replay.Result)
	}
}

func assertJSONEqual(t *testing.T, got any, want string) {
	t.Helper()
	var gotValue, wantValue any
	gotRaw, err := json.Marshal(got)
	if err != nil {
		t.Fatalf("json.Marshal(got) error = %v", err)
	}
	if err := json.Unmarshal(gotRaw, &gotValue); err != nil {
		t.Fatalf("json.Unmarshal(got) error = %v (raw %s)", err, gotRaw)
	}
	if err := json.Unmarshal([]byte(want), &wantValue); err != nil {
		t.Fatalf("bad want JSON %q: %v", want, err)
	}
	if !reflect.DeepEqual(gotValue, wantValue) {
		t.Fatalf("JSON mismatch:\n got: %s\nwant: %s", gotRaw, want)
	}
}
