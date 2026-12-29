package server

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math"
	"reflect"
	"testing"
	"time"

	"github.com/nikolaypopov86/sonya-adventures2/internal/game"
	"github.com/nikolaypopov86/sonya-adventures2/internal/protocol"
)

func TestHelloAndPing(t *testing.T) {
	svc := newTestService(lifecycleManifest())

	hello := do(t, svc, `{"v":3,"id":1,"method":"hello","params":{}}`)
	if !hello.OK || hello.ID != 1 {
		t.Fatalf("hello failed: %+v", hello)
	}
	assertJSONEqual(t, hello.Result, `{
		"protocol": 3,
		"server_version": "0.2.0",
		"methods": ["hello", "ping", "session.create", "session.command", "session.snapshot", "session.close", "coop.create", "coop.command", "coop.snapshot"],
		"content_format": 1,
		"content_fingerprint": "",
		"app_build_id": ""
	}`)

	ping := do(t, svc, `{"v":3,"id":2,"method":"ping","params":{}}`)
	if !ping.OK || ping.ID != 2 {
		t.Fatalf("ping failed: %+v", ping)
	}
	assertJSONEqual(t, ping.Result, `{"pong":true}`)

	// params may be absent or null for methods that need none.
	for i, line := range []string{
		`{"v":3,"id":10,"method":"hello"}`,
		`{"v":3,"id":11,"method":"hello","params":null}`,
		`{"v":3,"id":12,"method":"ping"}`,
		`{"v":3,"id":13,"method":"ping","params":null}`,
	} {
		if r := do(t, svc, line); !r.OK || r.ID != int64(10+i) {
			t.Fatalf("%s -> id=%d ok=%v error=%+v", line, r.ID, r.OK, r.Error)
		}
	}

	// server_version, fingerprint and build id come from Options.
	custom := New(Options{
		Manifest: lifecycleManifest(), Rules: testRules(), Version: "9.9.9",
		ContentFingerprint: "fp-abc", AppBuildID: "0.2.0+p2+abc",
	})
	r := do(t, custom, wire(3, "hello", ""))
	var h struct {
		Protocol           int      `json:"protocol"`
		ServerVersion      string   `json:"server_version"`
		Methods            []string `json:"methods"`
		ContentFormat      int      `json:"content_format"`
		ContentFingerprint string   `json:"content_fingerprint"`
		AppBuildID         string   `json:"app_build_id"`
	}
	decodeResult(t, r, &h)
	if h.ServerVersion != "9.9.9" || h.Protocol != 3 || h.ContentFormat != 1 || !reflect.DeepEqual(h.Methods, protocol.Methods) {
		t.Fatalf("custom hello = %+v", h)
	}
	if h.ContentFingerprint != "fp-abc" || h.AppBuildID != "0.2.0+p2+abc" {
		t.Fatalf("hello build info = %q / %q", h.ContentFingerprint, h.AppBuildID)
	}
}

func TestEnvelopeErrors(t *testing.T) {
	cases := []struct {
		name     string
		line     string
		wantID   int64
		wantCode string
	}{
		{"empty line", ``, 0, protocol.CodeBadRequest},
		{"whitespace line", " \t ", 0, protocol.CodeBadRequest},
		{"truncated JSON", `{"v":3,"id":5,"method":"hello"`, 0, protocol.CodeBadRequest},
		{"top-level array", `[{"v":3,"id":5,"method":"hello"}]`, 0, protocol.CodeBadRequest},
		{"top-level null", `null`, 0, protocol.CodeBadRequest},
		{"top-level string", `"hello"`, 0, protocol.CodeBadRequest},
		{"top-level number", `42`, 0, protocol.CodeBadRequest},
		{"top-level bool", `true`, 0, protocol.CodeBadRequest},
		{"trailing garbage", `{"v":3,"id":5,"method":"hello"} extra`, 0, protocol.CodeBadRequest},
		{"missing version", `{"id":5,"method":"hello"}`, 5, protocol.CodeVersionUnsupported},
		{"version 1", `{"v":1,"id":5,"method":"hello"}`, 5, protocol.CodeVersionUnsupported},
		{"version 2", `{"v":2,"id":5,"method":"hello"}`, 5, protocol.CodeVersionUnsupported},
		{"version 0", `{"v":0,"id":5,"method":"hello"}`, 5, protocol.CodeVersionUnsupported},
		{"version string", `{"v":"1","id":5,"method":"hello"}`, 5, protocol.CodeVersionUnsupported},
		{"version float", `{"v":1.5,"id":5,"method":"hello"}`, 5, protocol.CodeVersionUnsupported},
		{"version null", `{"v":null,"id":5,"method":"hello"}`, 5, protocol.CodeVersionUnsupported},
		{"missing id", `{"v":3,"method":"hello"}`, 0, protocol.CodeBadRequest},
		{"zero id", `{"v":3,"id":0,"method":"hello"}`, 0, protocol.CodeBadRequest},
		{"negative id echoed", `{"v":3,"id":-7,"method":"hello"}`, -7, protocol.CodeBadRequest},
		{"string id", `{"v":3,"id":"5","method":"hello"}`, 0, protocol.CodeBadRequest},
		{"float id", `{"v":3,"id":5.5,"method":"hello"}`, 0, protocol.CodeBadRequest},
		{"null id", `{"v":3,"id":null,"method":"hello"}`, 0, protocol.CodeBadRequest},
		{"huge id", `{"v":3,"id":99999999999999999999999999,"method":"hello"}`, 0, protocol.CodeBadRequest},
		{"bool id", `{"v":3,"id":true,"method":"hello"}`, 0, protocol.CodeBadRequest},
		{"missing method", `{"v":3,"id":5}`, 5, protocol.CodeBadRequest},
		{"method wrong type", `{"v":3,"id":5,"method":7}`, 5, protocol.CodeBadRequest},
		{"method null", `{"v":3,"id":5,"method":null}`, 5, protocol.CodeBadRequest},
		{"method empty", `{"v":3,"id":5,"method":""}`, 5, protocol.CodeBadRequest},
		{"unknown method", `{"v":3,"id":5,"method":"does.not.exist"}`, 5, protocol.CodeUnknownMethod},
		{"bad version wins over unknown method", `{"v":1,"id":5,"method":"does.not.exist"}`, 5, protocol.CodeVersionUnsupported},
		{"bad id wins over unknown method", `{"v":3,"id":0,"method":"does.not.exist"}`, 0, protocol.CodeBadRequest},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			svc := newTestService(lifecycleManifest())
			resp := do(t, svc, tc.line)
			if resp.OK {
				t.Fatalf("response ok=true, want error %s", tc.wantCode)
			}
			if resp.ID != tc.wantID {
				t.Fatalf("response id = %d, want %d", resp.ID, tc.wantID)
			}
			if resp.Error.Code != tc.wantCode {
				t.Fatalf("error code = %q (%s), want %q", resp.Error.Code, resp.Error.Message, tc.wantCode)
			}
			if resp.Error.Replayed {
				t.Fatalf("envelope error must not be marked replayed")
			}
			// Envelope errors are never cached and never create a session.
			if snap := do(t, svc, wire(999, "session.snapshot", `{"session_id":"run-1"}`)); snap.OK || snap.Error.Code != protocol.CodeSessionNotFound {
				t.Fatalf("envelope error created/changed a session: %+v", snap)
			}
		})
	}
}

func TestMethodParamsValidation(t *testing.T) {
	cases := []struct {
		name     string
		line     string
		wantCode string
	}{
		{"hello params array", wire(1, "hello", `[]`), protocol.CodeInvalidParams},
		{"hello params string", wire(1, "hello", `"x"`), protocol.CodeInvalidParams},
		{"hello params number", wire(1, "hello", `5`), protocol.CodeInvalidParams},
		{"ping params bool", wire(1, "ping", `true`), protocol.CodeInvalidParams},
		{"create params array", wire(1, "session.create", `[]`), protocol.CodeInvalidParams},
		{"create params string", wire(1, "session.create", `"x"`), protocol.CodeInvalidParams},
		{"create timer_enabled string", wire(1, "session.create", `{"timer_enabled":"yes"}`), protocol.CodeInvalidParams},
		{"create timer_enabled number", wire(1, "session.create", `{"timer_enabled":1}`), protocol.CodeInvalidParams},
		{"create timer_enabled null", wire(1, "session.create", `{"timer_enabled":null}`), protocol.CodeInvalidParams},
		{"create timer_enabled object", wire(1, "session.create", `{"timer_enabled":{}}`), protocol.CodeInvalidParams},
		{"create checkpoint array", wire(1, "session.create", `{"checkpoint":[]}`), protocol.CodeInvalidParams},
		{"create checkpoint null", wire(1, "session.create", `{"checkpoint":null}`), protocol.CodeInvalidParams},
		{"create checkpoint empty", wire(1, "session.create", `{"checkpoint":{}}`), protocol.CodeInvalidParams},
		{"create checkpoint missing lives", wire(1, "session.create", `{"checkpoint":{"level":1,"score":0}}`), protocol.CodeInvalidParams},
		{"create checkpoint level string", wire(1, "session.create", `{"checkpoint":{"level":"1","score":0,"lives":5}}`), protocol.CodeInvalidParams},
		{"create checkpoint level float", wire(1, "session.create", `{"checkpoint":{"level":1.5,"score":0,"lives":5}}`), protocol.CodeInvalidParams},
		{"create checkpoint level zero", wire(1, "session.create", `{"checkpoint":{"level":0,"score":0,"lives":5}}`), protocol.CodeInvalidParams},
		{"create checkpoint level missing", wire(1, "session.create", `{"checkpoint":{"level":9,"score":0,"lives":5}}`), protocol.CodeInvalidParams},
		{"create checkpoint score string", wire(1, "session.create", `{"checkpoint":{"level":1,"score":"0","lives":5}}`), protocol.CodeInvalidParams},
		{"create checkpoint score negative", wire(1, "session.create", `{"checkpoint":{"level":1,"score":-1,"lives":5}}`), protocol.CodeInvalidParams},
		{"create checkpoint score float", wire(1, "session.create", `{"checkpoint":{"level":1,"score":1.5,"lives":5}}`), protocol.CodeInvalidParams},
		{"create checkpoint lives string", wire(1, "session.create", `{"checkpoint":{"level":1,"score":0,"lives":"5"}}`), protocol.CodeInvalidParams},
		{"create checkpoint lives zero", wire(1, "session.create", `{"checkpoint":{"level":1,"score":0,"lives":0}}`), protocol.CodeInvalidParams},
		{"create checkpoint lives above max", wire(1, "session.create", `{"checkpoint":{"level":1,"score":0,"lives":8}}`), protocol.CodeInvalidParams},
		{"snapshot params array", wire(1, "session.snapshot", `[]`), protocol.CodeInvalidParams},
		{"close params number", wire(1, "session.close", `7`), protocol.CodeInvalidParams},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			svc := newTestService(lifecycleManifest())
			resp := do(t, svc, tc.line)
			if resp.OK || resp.Error.Code != tc.wantCode {
				t.Fatalf("response = ok=%v error=%+v, want code %s", resp.OK, resp.Error, tc.wantCode)
			}
			if resp.Error.Replayed {
				t.Fatalf("params error must not be marked replayed")
			}
			// The error is not cached: the same request may still be valid
			// later. Also, no session was created.
			if snap := do(t, svc, snapshotWire(2, "run-1")); snap.OK || snap.Error.Code != protocol.CodeSessionNotFound {
				t.Fatalf("invalid create/snapshot created a session: %+v", snap)
			}
		})
	}

	// Unknown params are ignored on session.create.
	svc := newTestService(lifecycleManifest())
	resp := do(t, svc, wire(1, "session.create", `{"timer_enabled":false,"unknown":{"a":[1,2,3]}}`))
	if !resp.OK {
		t.Fatalf("session.create with unknown params failed: %+v", resp.Error)
	}
}

func TestCreateSessionAndReplacement(t *testing.T) {
	svc := newTestService(lifecycleManifest())

	first := do(t, svc, wire(1, "session.create", `{"timer_enabled":true}`))
	if !first.OK || first.ID != 1 {
		t.Fatalf("first session.create failed: %+v", first)
	}
	assertJSONEqual(t, first.Result, `{
		"session_id": "run-1",
		"view": {
			"session_id": "run-1", "revision": 0, "status": "waiting_level", "reason": "",
			"level": 1, "next_level": 2, "score": 0, "lives": 5, "max_lives": 7,
			"coins": {"collected": 0, "total": 63}, "fruits": {"collected": 0, "total": 17},
			"timer": {"enabled": true, "remaining_ms": 300000, "display": "05:00"},
			"wall_unlocked": false
		},
		"events": []
	}`)

	// A second create replaces the active session; ids never reset.
	second := do(t, svc, wire(2, "session.create", ``))
	if !second.OK {
		t.Fatalf("second session.create failed: %+v", second.Error)
	}
	assertJSONEqual(t, second.Result, `{
		"session_id": "run-2",
		"view": {
			"session_id": "run-2", "revision": 0, "status": "waiting_level", "reason": "",
			"level": 1, "next_level": 2, "score": 0, "lives": 5, "max_lives": 7,
			"coins": {"collected": 0, "total": 63}, "fruits": {"collected": 0, "total": 17},
			"timer": {"enabled": false, "remaining_ms": 300000, "display": "--:--"},
			"wall_unlocked": false
		},
		"events": []
	}`)

	// The replaced session is gone: commands, snapshots and close all fail.
	for _, line := range []string{
		commandWire(3, "run-1", 1, `{"type":"level.ready"}`),
		snapshotWire(4, "run-1"),
		closeWire(5, "run-1"),
	} {
		r := do(t, svc, line)
		if r.OK || r.Error.Code != protocol.CodeSessionNotFound {
			t.Fatalf("%s -> ok=%v error=%+v, want session_not_found", line, r.OK, r.Error)
		}
	}

	// The replacement works and has its own seq numbering.
	if r := do(t, svc, commandWire(6, "run-2", 1, `{"type":"level.ready"}`)); !r.OK {
		t.Fatalf("command on run-2 failed: %+v", r.Error)
	}

	// close followed by create continues the id counter (run-3), and the
	// closed session id is not reused.
	closed := do(t, svc, closeWire(7, "run-2"))
	if !closed.OK {
		t.Fatalf("close failed: %+v", closed.Error)
	}
	third := do(t, svc, wire(8, "session.create", `{"timer_enabled":false}`))
	if !third.OK {
		t.Fatalf("third session.create failed: %+v", third.Error)
	}
	var created struct {
		SessionID string `json:"session_id"`
	}
	decodeResult(t, third, &created)
	if created.SessionID != "run-3" {
		t.Fatalf("session id after close = %q, want run-3", created.SessionID)
	}
	if r := do(t, svc, snapshotWire(9, "run-2")); r.OK || r.Error.Code != protocol.CodeSessionNotFound {
		t.Fatalf("closed session run-2 is still reachable: %+v", r)
	}
}

func TestCreateSessionFromCheckpoint(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	created := do(t, svc, wire(1, "session.create", `{"timer_enabled":true,"checkpoint":{"level":2,"score":1250,"lives":4}}`))
	if !created.OK {
		t.Fatalf("session.create with checkpoint failed: %+v", created.Error)
	}
	assertJSONEqual(t, created.Result, `{
		"session_id": "run-1",
		"view": {
			"session_id": "run-1", "revision": 0, "status": "waiting_level", "reason": "",
			"level": 2, "next_level": 3, "score": 1250, "lives": 4, "max_lives": 7,
			"coins": {"collected": 0, "total": 4}, "fruits": {"collected": 0, "total": 2},
			"timer": {"enabled": true, "remaining_ms": 120000, "display": "02:00"},
			"wall_unlocked": false
		},
		"events": []
	}`)

	if ready := do(t, svc, commandWire(2, "run-1", 1, `{"type":"level.ready"}`)); !ready.OK {
		t.Fatalf("level.ready after checkpoint create failed: %+v", ready.Error)
	}
	next := do(t, svc, commandWire(3, "run-1", 2, `{"type":"exit.reached"}`))
	if !next.OK {
		t.Fatalf("exit.reached after checkpoint create failed: %+v", next.Error)
	}
	var result struct {
		View struct {
			Status string `json:"status"`
			Level  int    `json:"level"`
			Score  int    `json:"score"`
			Lives  int    `json:"lives"`
			Coins  struct {
				Collected int `json:"collected"`
			} `json:"coins"`
		} `json:"view"`
	}
	decodeResult(t, next, &result)
	if result.View.Status != "waiting_level" || result.View.Level != 3 ||
		result.View.Score != 1250 || result.View.Lives != 4 || result.View.Coins.Collected != 0 {
		t.Fatalf("view after restored level exit = %+v", result.View)
	}
}

func TestCreateSessionConfigErrorIsInternal(t *testing.T) {
	// A server without a manifest cannot create sessions; that is an
	// internal configuration problem, not an invalid request parameter.
	svc := New(Options{Version: "test"})
	before := svc.HandleLine([]byte(wire(1, "hello", ``)))
	if !bytes.Contains(before, []byte(`"ok":true`)) {
		t.Fatalf("hello should still work without a manifest: %s", before)
	}
	resp := do(t, svc, wire(2, "session.create", `{"timer_enabled":true}`))
	if resp.OK || resp.Error.Code != protocol.CodeInternal {
		t.Fatalf("session.create without manifest = ok=%v error=%+v, want internal", resp.OK, resp.Error)
	}
	// A failed create must not leave a half-initialised session behind.
	if r := do(t, svc, snapshotWire(3, "run-1")); r.OK || r.Error.Code != protocol.CodeSessionNotFound {
		t.Fatalf("failed create left a session: %+v", r)
	}
	// Another failed attempt does not consume run-1 either: fixing the
	// manifest is not possible on Service, so just check the error again.
	again := do(t, svc, wire(4, "session.create", ``))
	if again.OK || again.Error.Code != protocol.CodeInternal {
		t.Fatalf("second failed create = ok=%v error=%+v", again.OK, again.Error)
	}
	withCheckpoint := do(t, svc, wire(5, "session.create", `{"checkpoint":{"level":1,"score":0,"lives":5}}`))
	if withCheckpoint.OK || withCheckpoint.Error.Code != protocol.CodeInternal {
		t.Fatalf("checkpoint create without manifest = ok=%v error=%+v, want internal", withCheckpoint.OK, withCheckpoint.Error)
	}
}

// TestRawCommandResponsesAreJSONObjects is a regression test for a bug where
// a fresh command result was a []byte held in `any`, so encoding/json turned
// it into a base64 JSON string while replayed results were objects.
func TestRawCommandResponsesAreJSONObjects(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	sid := createSession(t, svc, false)

	freshRaw := svc.HandleLine([]byte(commandWire(50, sid, 1, `{"type":"level.ready"}`)))
	if !bytes.Contains(freshRaw, []byte(`"result":{`)) || !bytes.Contains(freshRaw, []byte(`"view":{`)) {
		t.Fatalf("fresh command result must be an inline JSON object, got: %s", freshRaw)
	}
	if bytes.Contains(freshRaw, []byte(`"result":"`)) {
		t.Fatalf("fresh command result was encoded as a JSON string (base64?): %s", freshRaw)
	}
	if bytes.Contains(freshRaw, []byte(`"accepted"`)) {
		t.Fatalf("level.ready result must not contain accepted: %s", freshRaw)
	}
	var envelope struct {
		Result json.RawMessage `json:"result"`
	}
	if err := json.Unmarshal(freshRaw, &envelope); err != nil {
		t.Fatalf("fresh response does not decode: %v", err)
	}
	if len(envelope.Result) == 0 || envelope.Result[0] != '{' {
		t.Fatalf("result field is not a JSON object: %s", envelope.Result)
	}
	var res game.Result
	if err := json.Unmarshal(envelope.Result, &res); err != nil {
		t.Fatalf("result does not decode as game.Result: %v (%s)", err, envelope.Result)
	}
	if res.View.Status != game.StatusRunning || res.View.Revision != 1 || res.Events == nil {
		t.Fatalf("decoded fresh result = %+v", res)
	}

	// The replay is an object too, with the replayed marker inside result.
	replayRaw := svc.HandleLine([]byte(commandWire(51, sid, 1, `{"type":"level.ready"}`)))
	if !bytes.Contains(replayRaw, []byte(`"result":{`)) || !bytes.Contains(replayRaw, []byte(`"replayed":true`)) {
		t.Fatalf("replayed command result shape is wrong: %s", replayRaw)
	}
	if bytes.Contains(replayRaw, []byte(`"result":"`)) {
		t.Fatalf("replayed command result was encoded as a JSON string: %s", replayRaw)
	}
	var replayEnvelope struct {
		Result map[string]json.RawMessage `json:"result"`
	}
	if err := json.Unmarshal(replayRaw, &replayEnvelope); err != nil {
		t.Fatalf("replayed response does not decode: %v", err)
	}
	if string(replayEnvelope.Result["replayed"]) != "true" {
		t.Fatalf("replayed marker is not a JSON boolean inside result: %s", replayRaw)
	}
	if _, isObject := replayEnvelope.Result["view"]; !isObject {
		t.Fatalf("replayed result has no inline view object: %s", replayRaw)
	}

	// Error responses keep the error as an inline object, not a string, and
	// carry no result.
	errRaw := svc.HandleLine([]byte(commandWire(52, sid, 2, `{"type":"nope"}`)))
	if !bytes.Contains(errRaw, []byte(`"error":{`)) || !bytes.Contains(errRaw, []byte(`"code":"unknown_command"`)) {
		t.Fatalf("error response shape is wrong: %s", errRaw)
	}
	if bytes.Contains(errRaw, []byte(`"error":"`)) || bytes.Contains(errRaw, []byte(`"result":`)) {
		t.Fatalf("error response encoded the error as a string or has a result: %s", errRaw)
	}
	var errEnvelope struct {
		OK    bool            `json:"ok"`
		Error json.RawMessage `json:"error"`
	}
	if err := json.Unmarshal(errRaw, &errEnvelope); err != nil || errEnvelope.OK || len(errEnvelope.Error) == 0 || errEnvelope.Error[0] != '{' {
		t.Fatalf("error envelope is malformed: %s", errRaw)
	}
	// A replayed error is still an error object and is marked replayed.
	errReplayRaw := svc.HandleLine([]byte(commandWire(53, sid, 2, `{"type":"nope"}`)))
	if !bytes.Contains(errReplayRaw, []byte(`"error":{`)) || !bytes.Contains(errReplayRaw, []byte(`"replayed":true`)) {
		t.Fatalf("replayed error response shape is wrong: %s", errReplayRaw)
	}
	if bytes.Contains(errReplayRaw, []byte(`"error":"`)) || bytes.Contains(errReplayRaw, []byte(`"result":`)) {
		t.Fatalf("replayed error encoded the error as a string or has a result: %s", errReplayRaw)
	}
}

func TestFullLifecycleThroughHandleLine(t *testing.T) {
	svc := newTestService(lifecycleManifest())

	create := do(t, svc, wire(1, "session.create", `{"timer_enabled":true}`))
	if !create.OK {
		t.Fatalf("session.create failed: %+v", create.Error)
	}
	var created struct {
		SessionID string       `json:"session_id"`
		View      game.View    `json:"view"`
		Events    []game.Event `json:"events"`
	}
	decodeResult(t, create, &created)
	sid := created.SessionID
	if sid != "run-1" || created.View.SessionID != sid || created.Events == nil || len(created.Events) != 0 {
		t.Fatalf("unexpected session.create result: %+v", created)
	}
	if created.View.Status != game.StatusWaitingLevel || created.View.Revision != 0 || created.View.Level != 1 || created.View.NextLevel != 2 {
		t.Fatalf("unexpected initial view: %+v", created.View)
	}

	nextID := int64(1) // id 1 was the session.create request
	seq := int64(0)
	id := func() int64 { nextID++; return nextID }
	send := func(command string) game.Result {
		t.Helper()
		seq++
		resp := do(t, svc, commandWire(id(), sid, seq, command))
		if !resp.OK {
			t.Fatalf("seq %d command %s failed: %+v", seq, command, resp.Error)
		}
		return commandResult(t, resp)
	}
	snapshot := func() game.View {
		t.Helper()
		resp := do(t, svc, snapshotWire(id(), sid))
		if !resp.OK {
			t.Fatalf("snapshot failed: %+v", resp.Error)
		}
		return snapshotView(t, resp)
	}

	// Level 1: level.ready turns waiting_level into running.
	r := send(`{"type":"level.ready"}`)
	if r.View.Status != game.StatusRunning || r.View.Revision != 1 || len(r.Events) != 0 || r.Accepted != nil {
		t.Fatalf("level.ready: %+v", r)
	}
	if got := snapshot(); got != r.View {
		t.Fatalf("snapshot differs from level.ready view:\n got %+v\nwant %+v", got, r.View)
	}

	// pickups: score and counters, accepted as sent.
	r = send(`{"type":"pickups","coins":2,"fruits":1,"hearts":0}`)
	if r.Accepted == nil || *r.Accepted != (game.Pickups{Coins: 2, Fruits: 1, Hearts: 0}) {
		t.Fatalf("pickups accepted = %+v, want {2 1 0}", r.Accepted)
	}
	if r.View.Score != 200 || r.View.Coins != (game.CounterView{Collected: 2, Total: 63}) ||
		r.View.Fruits != (game.CounterView{Collected: 1, Total: 17}) || r.View.Revision != 2 {
		t.Fatalf("pickups view = %+v", r.View)
	}
	if len(r.Events) != 0 {
		t.Fatalf("pickups events = %+v, want none", r.Events)
	}

	// player.fell: one life lost, respawn event.
	r = send(`{"type":"player.fell"}`)
	if r.View.Lives != 4 || r.View.Revision != 3 || len(r.Events) != 1 || r.Events[0].Type != game.EventRespawn {
		t.Fatalf("player.fell: %+v", r)
	}
	if r.Accepted != nil {
		t.Fatalf("player.fell returned accepted")
	}

	// hearts are capped at max_lives=7: 4 -> 7 accepts 3, then accepts 0.
	r = send(`{"type":"pickups","hearts":99}`)
	if r.Accepted == nil || r.Accepted.Hearts != 3 || r.View.Lives != 7 || r.View.Revision != 4 {
		t.Fatalf("hearts 99 at 4 lives: accepted=%+v lives=%d revision=%d", r.Accepted, r.View.Lives, r.View.Revision)
	}
	r = send(`{"type":"pickups","hearts":5}`)
	if r.Accepted == nil || r.Accepted.Hearts != 0 || r.View.Lives != 7 || r.View.Revision != 5 {
		t.Fatalf("hearts 5 at full lives: accepted=%+v lives=%d revision=%d", r.Accepted, r.View.Lives, r.View.Revision)
	}

	// Collect the remaining fruits: unlock_wall exactly once.
	r = send(`{"type":"pickups","fruits":16}`)
	if !r.View.WallUnlocked || len(r.Events) != 1 || r.Events[0] != (game.Event{Type: game.EventUnlockWall}) {
		t.Fatalf("expected a single unlock_wall event: wall=%v events=%+v", r.View.WallUnlocked, r.Events)
	}
	if r.View.Fruits.Collected != 17 || r.View.Fruits.Total != 17 || r.View.Score != 1800 || r.View.Revision != 6 {
		t.Fatalf("view after collecting all fruits = %+v", r.View)
	}
	r = send(`{"type":"pickups","coins":1}`)
	if !r.View.WallUnlocked || len(r.Events) != 0 || r.View.Coins.Collected != 3 || r.View.Score != 1850 || r.View.Revision != 7 {
		t.Fatalf("unlock_wall repeated or pickups wrong: %+v", r)
	}

	// pause stops the timer; ticks are ignored while paused.
	r = send(`{"type":"pause"}`)
	if r.View.Status != game.StatusPaused || r.View.Revision != 8 || len(r.Events) != 0 {
		t.Fatalf("pause: %+v", r)
	}
	paused := snapshot()
	svc.Tick(150 * time.Millisecond)
	svc.Tick(250 * time.Millisecond)
	if got := snapshot(); got != paused {
		t.Fatalf("Tick while paused changed the view:\n got %+v\nwant %+v", got, paused)
	}

	// resume returns to running.
	r = send(`{"type":"resume"}`)
	if r.View.Status != game.StatusRunning || r.View.Revision != 9 {
		t.Fatalf("resume: %+v", r)
	}
	// Running again: the timer really moves.
	svc.Tick(20 * time.Millisecond)
	running := snapshot()
	if running.Timer.RemainingMS != 299983 || running.Revision != 10 {
		t.Fatalf("after Tick(20ms) while running: timer=%+v revision=%d", running.Timer, running.Revision)
	}

	// set_timer_enabled keeps the remaining time; ticks are ignored while
	// disabled; enabling restores the display.
	r = send(`{"type":"set_timer_enabled","enabled":false}`)
	if r.View.Timer != (game.TimerView{Enabled: false, RemainingMS: 299983, Display: "--:--"}) || r.View.Revision != 11 {
		t.Fatalf("disable timer: %+v", r.View)
	}
	disabled := snapshot()
	svc.Tick(150 * time.Millisecond)
	if got := snapshot(); got != disabled {
		t.Fatalf("Tick while timer disabled changed the view: %+v", got)
	}
	r = send(`{"type":"set_timer_enabled","enabled":true}`)
	if r.View.Timer != (game.TimerView{Enabled: true, RemainingMS: 299983, Display: "05:00"}) || r.View.Revision != 12 {
		t.Fatalf("enable timer: %+v", r.View)
	}

	// exit.reached -> waiting_level for level 2 with fresh counters/timer.
	r = send(`{"type":"exit.reached"}`)
	if len(r.Events) != 1 || r.Events[0] != (game.Event{Type: game.EventLoadLevel, Level: 2}) {
		t.Fatalf("exit.reached events = %+v, want [load_level 2]", r.Events)
	}
	if r.View.Status != game.StatusWaitingLevel || r.View.Level != 2 || r.View.NextLevel != 3 || r.View.Revision != 13 {
		t.Fatalf("view after exit = %+v", r.View)
	}
	if r.View.Coins != (game.CounterView{Collected: 0, Total: 4}) || r.View.Fruits != (game.CounterView{Collected: 0, Total: 2}) {
		t.Fatalf("counters not reset for level 2: %+v", r.View)
	}
	if r.View.Timer != (game.TimerView{Enabled: true, RemainingMS: 120000, Display: "02:00"}) {
		t.Fatalf("timer not reset for level 2: %+v", r.View.Timer)
	}
	if r.View.WallUnlocked || r.View.Score != 1850 || r.View.Lives != 7 || r.View.Reason != "" {
		t.Fatalf("carried over state wrong for level 2: %+v", r.View)
	}
	waiting := snapshot()
	svc.Tick(150 * time.Millisecond)
	if got := snapshot(); got != waiting {
		t.Fatalf("Tick while waiting_level changed the view: %+v", got)
	}

	// Level 2: ready, collect its fruits -> unlock_wall again for the new level.
	r = send(`{"type":"level.ready"}`)
	if r.View.Status != game.StatusRunning || r.View.Level != 2 || r.View.Revision != 14 || len(r.Events) != 0 {
		t.Fatalf("level 2 ready: %+v", r)
	}
	r = send(`{"type":"pickups","fruits":2}`)
	if !r.View.WallUnlocked || len(r.Events) != 1 || r.Events[0].Type != game.EventUnlockWall || r.View.Revision != 15 {
		t.Fatalf("level 2 unlock: wall=%v events=%+v revision=%d", r.View.WallUnlocked, r.Events, r.View.Revision)
	}

	// Lose all lives: six respawns, then game_over/no_lives.
	for i := 1; i <= 7; i++ {
		r = send(`{"type":"player.fell"}`)
		wantLives := 7 - i
		if r.View.Lives != wantLives || r.View.Revision != 15+int64(i) {
			t.Fatalf("fall %d: lives=%d revision=%d, want %d/%d", i, r.View.Lives, r.View.Revision, wantLives, 15+i)
		}
		if i < 7 {
			if r.View.Status != game.StatusRunning || len(r.Events) != 1 || r.Events[0].Type != game.EventRespawn {
				t.Fatalf("fall %d: status=%q events=%+v, want running/respawn", i, r.View.Status, r.Events)
			}
		} else {
			if r.View.Status != game.StatusGameOver || r.View.Reason != game.ReasonNoLives {
				t.Fatalf("last fall: status=%q reason=%q", r.View.Status, r.View.Reason)
			}
			if len(r.Events) != 1 || r.Events[0] != (game.Event{Type: game.EventGameOver, Reason: string(game.ReasonNoLives)}) {
				t.Fatalf("last fall events = %+v, want [game_over no_lives]", r.Events)
			}
		}
	}
	// seq is 22 now (12 commands + 7 falls + level.ready + pickups = 21? see
	// below: the counter is authoritative, so derive from it explicitly).
	// Commands sent so far: ready, pickups, fell, pickups, pickups, pickups,
	// pickups, pause, resume, set(false), set(true), exit, ready, pickups,
	// 7x fell = 21.
	if seq != 21 {
		t.Fatalf("test bookkeeping: seq=%d, want 21", seq)
	}

	// Terminal state: a mutating command is rejected with invalid_state and
	// the error response is cached; a replay gets the same error, marked.
	terminalView := snapshot()
	if terminalView.Status != game.StatusGameOver || terminalView.Lives != 0 || terminalView.Revision != 22 ||
		terminalView.Timer.Enabled != true {
		t.Fatalf("terminal view = %+v", terminalView)
	}
	seq++ // 22
	terminalCmd := `{"type":"level.ready"}`
	seqReject := do(t, svc, commandWire(id(), sid, seq, terminalCmd))
	if seqReject.OK || seqReject.Error.Code != protocol.CodeInvalidState || seqReject.Error.Replayed {
		t.Fatalf("terminal command: ok=%v error=%+v, want invalid_state (not replayed)", seqReject.OK, seqReject.Error)
	}
	replayID := id()
	seqReplay := do(t, svc, commandWire(replayID, sid, seq, terminalCmd))
	if seqReplay.ID != replayID || seqReplay.OK || seqReplay.Error.Code != protocol.CodeInvalidState || !seqReplay.Error.Replayed {
		t.Fatalf("terminal replay: id=%d ok=%v error=%+v, want %d / invalid_state / replayed", seqReplay.ID, seqReplay.OK, seqReplay.Error, replayID)
	}
	if got := snapshot(); got != terminalView {
		t.Fatalf("terminal command or its replay changed the view: %+v", got)
	}

	// A new seq after the cached error is still rejected without hurting lives.
	seq++ // 23
	mustCommandErr(t, svc, id(), sid, seq, `{"type":"player.fell"}`, protocol.CodeInvalidState)
	if got := snapshot(); got != terminalView {
		t.Fatalf("player.fell after game over changed the view: %+v", got)
	}

	// snapshot still works in a terminal state; close succeeds.
	closed := do(t, svc, closeWire(id(), sid))
	if !closed.OK {
		t.Fatalf("close in terminal state failed: %+v", closed.Error)
	}
	assertJSONEqual(t, closed.Result, `{"closed":true}`)
	after := do(t, svc, snapshotWire(id(), sid))
	if after.OK || after.Error.Code != protocol.CodeSessionNotFound {
		t.Fatalf("snapshot after close = ok=%v error=%+v, want session_not_found", after.OK, after.Error)
	}
}

func TestSeqReplayAndOutOfOrder(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	sid := createSession(t, svc, false)

	// seq 1: level.ready; replay with another request id returns the cached
	// result and must not run the command again.
	ready := do(t, svc, commandWire(10, sid, 1, `{"type":"level.ready"}`))
	if !ready.OK {
		t.Fatalf("level.ready failed: %+v", ready.Error)
	}
	if bytes.Contains(ready.Result, []byte(`"replayed"`)) {
		t.Fatalf("first response must not be marked replayed: %s", ready.Result)
	}
	replayID := int64(77)
	replay := do(t, svc, commandWire(replayID, sid, 1, `{"type":"level.ready"}`))
	if replay.ID != replayID || !replay.OK {
		t.Fatalf("replay id=%d ok=%v error=%+v, want %d / ok", replay.ID, replay.OK, replay.Error, replayID)
	}
	assertReplayedResult(t, ready, replay)
	if v := snapshotNow(t, svc, sid); v.Revision != 1 || v.Status != game.StatusRunning {
		t.Fatalf("replay of level.ready changed the state: %+v", v)
	}

	// seq 2: pickups coins 1.
	pick2 := do(t, svc, commandWire(11, sid, 2, `{"type":"pickups","coins":1}`))
	if !pick2.OK {
		t.Fatalf("pickups seq 2 failed: %+v", pick2.Error)
	}
	if res := commandResult(t, pick2); res.Accepted == nil || res.Accepted.Coins != 1 || res.View.Score != 50 || res.View.Revision != 2 {
		t.Fatalf("pickups seq 2 result = %+v", res)
	}
	// seq 3 pause, seq 4 resume.
	pause3 := do(t, svc, commandWire(13, sid, 3, `{"type":"pause"}`))
	resume4 := do(t, svc, commandWire(14, sid, 4, `{"type":"resume"}`))
	if !pause3.OK || !resume4.OK {
		t.Fatalf("pause/resume failed: %+v / %+v", pause3.Error, resume4.Error)
	}
	// seq 8 (5..7 are skipped): pickups coins 1 again.
	pick8 := do(t, svc, commandWire(18, sid, 8, `{"type":"pickups","coins":1}`))
	if !pick8.OK {
		t.Fatalf("pickups seq 8 failed: %+v", pick8.Error)
	}
	if v := snapshotNow(t, svc, sid); v.Score != 100 || v.Coins.Collected != 2 || v.Revision != 5 || v.Status != game.StatusRunning {
		t.Fatalf("state after seq 8 = %+v, want score 100, coins 2, revision 5, running", v)
	}

	// Replaying seq 8 does not add score or coins again.
	replay8 := do(t, svc, commandWire(28, sid, 8, `{"type":"pickups","coins":1}`))
	assertReplayedResult(t, pick8, replay8)
	if v := snapshotNow(t, svc, sid); v.Score != 100 || v.Coins.Collected != 2 || v.Revision != 5 {
		t.Fatalf("replay of pickups changed the state: %+v", v)
	}

	// Cached older seqs replay their original results, without touching the
	// current state (seq 3 was pause: its result says paused, revision 3).
	replay3 := do(t, svc, commandWire(23, sid, 3, `{"type":"pause"}`))
	assertReplayedResult(t, pause3, replay3)
	if res := commandResult(t, replay3); res.View.Status != game.StatusPaused || res.View.Revision != 3 {
		t.Fatalf("replay of seq 3 = %+v, want the cached paused/revision-3 result", res.View)
	}
	replay4 := do(t, svc, commandWire(24, sid, 4, `{"type":"resume"}`))
	assertReplayedResult(t, resume4, replay4)
	if res := commandResult(t, replay4); res.View.Status != game.StatusRunning || res.View.Revision != 4 {
		t.Fatalf("replay of seq 4 = %+v, want the cached running/revision-4 result", res.View)
	}
	if v := snapshotNow(t, svc, sid); v.Revision != 5 || v.Status != game.StatusRunning || v.Score != 100 {
		t.Fatalf("older seq replays changed the state: %+v", v)
	}

	// seq 5 and seq 7 were never executed and are <= lastSeq=8.
	for _, skipped := range []int64{5, 7} {
		r := do(t, svc, commandWire(30+skipped, sid, skipped, `{"type":"pause"}`))
		if r.OK || r.Error.Code != protocol.CodeSeqOutOfOrder {
			t.Fatalf("seq %d: ok=%v error=%+v, want seq_out_of_order", skipped, r.OK, r.Error)
		}
		if r.Error.Replayed {
			t.Fatalf("seq_out_of_order must not be marked replayed")
		}
	}
	if v := snapshotNow(t, svc, sid); v.Revision != 5 || v.Status != game.StatusRunning {
		t.Fatalf("out-of-order seq changed the state: %+v", v)
	}

	// The same seq is still unknown (out-of-order errors are not cached)...
	if r := do(t, svc, commandWire(35, sid, 5, `{"type":"pause"}`)); r.OK || r.Error.Code != protocol.CodeSeqOutOfOrder {
		t.Fatalf("second seq 5: ok=%v error=%+v, want seq_out_of_order", r.OK, r.Error)
	}
	// ...and a new seq above lastSeq executes normally.
	pause9 := do(t, svc, commandWire(19, sid, 9, `{"type":"pause"}`))
	if !pause9.OK {
		t.Fatalf("seq 9 failed: %+v", pause9.Error)
	}
	if res := commandResult(t, pause9); res.View.Status != game.StatusPaused || res.View.Revision != 6 {
		t.Fatalf("seq 9 result = %+v, want paused/revision 6", res.View)
	}
	if v := snapshotNow(t, svc, sid); v.Revision != 6 || v.Status != game.StatusPaused {
		t.Fatalf("state after seq 9 = %+v", v)
	}

	// The very first cached result can still be replayed and still describes
	// the state at the time it was produced.
	replay1 := do(t, svc, commandWire(31, sid, 1, `{"type":"level.ready"}`))
	assertReplayedResult(t, ready, replay1)
	if res := commandResult(t, replay1); res.View.Revision != 1 || res.View.Status != game.StatusRunning {
		t.Fatalf("replay of seq 1 = %+v, want running/revision 1", res.View)
	}
	if v := snapshotNow(t, svc, sid); v.Revision != 6 || v.Status != game.StatusPaused {
		t.Fatalf("replay of seq 1 changed the state: %+v", v)
	}
}

func TestSeqErrorCachingAndValidation(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	sid := createSession(t, svc, false)

	// Invalid seq forms are rejected with invalid_params before anything is
	// cached, executed or counted.
	invalidSeqParams := []string{
		fmt.Sprintf(`{"session_id":%q,"command":{"type":"pickups","coins":1}}`, sid),
		fmt.Sprintf(`{"session_id":%q,"seq":0,"command":{"type":"pickups","coins":1}}`, sid),
		fmt.Sprintf(`{"session_id":%q,"seq":-1,"command":{"type":"pickups","coins":1}}`, sid),
		fmt.Sprintf(`{"session_id":%q,"seq":1.5,"command":{"type":"pickups","coins":1}}`, sid),
		fmt.Sprintf(`{"session_id":%q,"seq":"1","command":{"type":"pickups","coins":1}}`, sid),
		fmt.Sprintf(`{"session_id":%q,"seq":true,"command":{"type":"pickups","coins":1}}`, sid),
		fmt.Sprintf(`{"session_id":%q,"seq":null,"command":{"type":"pickups","coins":1}}`, sid),
		fmt.Sprintf(`{"session_id":%q,"seq":[1],"command":{"type":"pickups","coins":1}}`, sid),
		fmt.Sprintf(`{"session_id":%q,"seq":99999999999999999999,"command":{"type":"pickups","coins":1}}`, sid),
	}
	for i, params := range invalidSeqParams {
		resp := do(t, svc, wire(int64(100+i), "session.command", params))
		if resp.OK || resp.Error.Code != protocol.CodeInvalidParams || resp.Error.Replayed {
			t.Fatalf("params %s -> ok=%v error=%+v, want invalid_params (not replayed)", params, resp.OK, resp.Error)
		}
	}
	// None of the seq errors above advanced lastSeq or changed the state.
	if v := snapshotNow(t, svc, sid); v.Revision != 0 || v.Status != game.StatusWaitingLevel {
		t.Fatalf("state after invalid seq forms = %+v", v)
	}

	// seq 1: pickups is invalid while waiting_level; the error is cached.
	err1 := mustCommandErr(t, svc, 200, sid, 1, `{"type":"pickups","coins":1}`, protocol.CodeInvalidState)
	if err1.Error.Replayed {
		t.Fatalf("first error response must not be marked replayed")
	}
	replay1 := do(t, svc, commandWire(201, sid, 1, `{"type":"pickups","coins":1}`))
	if replay1.OK || replay1.Error.Code != protocol.CodeInvalidState || !replay1.Error.Replayed {
		t.Fatalf("replay of seq 1: ok=%v error=%+v, want cached invalid_state (replayed)", replay1.OK, replay1.Error)
	}
	if v := snapshotNow(t, svc, sid); v.Status != game.StatusWaitingLevel || v.Revision != 0 || v.Score != 0 || v.Coins.Collected != 0 {
		t.Fatalf("cached error replay changed the state: %+v", v)
	}

	// seq 2: unknown command type; cached and it advances lastSeq.
	unknown := mustCommandErr(t, svc, 202, sid, 2, `{"type":"bogus"}`, protocol.CodeUnknownCommand)
	replayUnknown := do(t, svc, commandWire(203, sid, 2, `{"type":"bogus"}`))
	if replayUnknown.OK || replayUnknown.Error.Code != protocol.CodeUnknownCommand || !replayUnknown.Error.Replayed {
		t.Fatalf("replay of unknown command: ok=%v error=%+v", replayUnknown.OK, replayUnknown.Error)
	}
	if bytes.Equal(unknown.Result, replayUnknown.Result) && len(unknown.Result) != 0 {
		t.Fatalf("error responses must not have a result")
	}

	// seq 3: negative pickups -> invalid_params; seq 4: fractional -> invalid_params.
	mustCommandErr(t, svc, 204, sid, 3, `{"type":"pickups","coins":-1}`, protocol.CodeInvalidParams)
	mustCommandErr(t, svc, 205, sid, 4, `{"type":"pickups","coins":1.5}`, protocol.CodeInvalidParams)

	// seq 5: level.ready succeeds even with unknown extra command fields.
	ready := do(t, svc, commandWire(206, sid, 5, `{"type":"level.ready","extra":true}`))
	if !ready.OK {
		t.Fatalf("seq 5 level.ready failed: %+v", ready.Error)
	}
	if res := commandResult(t, ready); res.View.Status != game.StatusRunning || res.View.Revision != 1 {
		t.Fatalf("seq 5 result = %+v", res.View)
	}

	// Replaying seq 3 now (the session is running!) must return the cached
	// invalid_params error, not execute the command: the cache wins.
	replay3 := do(t, svc, commandWire(207, sid, 3, `{"type":"pickups","coins":-1}`))
	if replay3.OK || replay3.Error.Code != protocol.CodeInvalidParams || !replay3.Error.Replayed {
		t.Fatalf("replay of seq 3: ok=%v error=%+v, want cached invalid_params (replayed)", replay3.OK, replay3.Error)
	}
	// Same for seq 1: cached invalid_state from waiting_level, although the
	// command would now succeed in running state.
	replay1b := do(t, svc, commandWire(208, sid, 1, `{"type":"pickups","coins":1}`))
	if replay1b.OK || replay1b.Error.Code != protocol.CodeInvalidState || !replay1b.Error.Replayed {
		t.Fatalf("replay of seq 1 (now running): ok=%v error=%+v, want cached invalid_state (replayed)", replay1b.OK, replay1b.Error)
	}
	if v := snapshotNow(t, svc, sid); v.Status != game.StatusRunning || v.Revision != 1 || v.Score != 0 || v.Coins.Collected != 0 {
		t.Fatalf("cached error replays were executed: %+v", v)
	}

	// seq 6: valid pickups; its replay does not double score.
	pick6 := do(t, svc, commandWire(209, sid, 6, `{"type":"pickups","coins":1}`))
	if !pick6.OK {
		t.Fatalf("seq 6 pickups failed: %+v", pick6.Error)
	}
	replay6 := do(t, svc, commandWire(210, sid, 6, `{"type":"pickups","coins":1}`))
	assertReplayedResult(t, pick6, replay6)
	if v := snapshotNow(t, svc, sid); v.Score != 50 || v.Coins.Collected != 1 || v.Revision != 2 {
		t.Fatalf("state after seq 6 and its replay = %+v, want score 50, coins 1, revision 2", v)
	}

	// seq 7/8: malformed command shapes are cached invalid_params and DO
	// advance lastSeq (seq 9 below still executes).
	mustCommandErr(t, svc, 211, sid, 7, `"not-an-object"`, protocol.CodeInvalidParams)
	mustCommandErr(t, svc, 212, sid, 8, `{"type":"set_timer_enabled"}`, protocol.CodeInvalidParams)
	if r := do(t, svc, commandWire(213, sid, 7, `"not-an-object"`)); r.OK || r.Error.Code != protocol.CodeInvalidParams || !r.Error.Replayed {
		t.Fatalf("replay of malformed command: ok=%v error=%+v, want invalid_params (replayed)", r.OK, r.Error)
	}
	// Replaying seq 7 is cached; a new seq 9 executes.
	set9 := do(t, svc, commandWire(214, sid, 9, `{"type":"set_timer_enabled","enabled":false}`))
	if !set9.OK {
		t.Fatalf("seq 9 after cached errors failed: %+v", set9.Error)
	}
	if v := snapshotNow(t, svc, sid); v.Timer.Enabled || v.Revision != 3 {
		t.Fatalf("state after seq 9 = %+v, want timer disabled, revision 3", v)
	}

	// A huge valid seq is accepted; anything smaller and uncached afterwards
	// is out of order, while the huge seq itself can be replayed.
	big := int64(math.MaxInt64)
	bigResp := do(t, svc, commandWire(215, sid, big, `{"type":"set_timer_enabled","enabled":true}`))
	if !bigResp.OK {
		t.Fatalf("seq MaxInt64 failed: %+v", bigResp.Error)
	}
	tooSmall := do(t, svc, commandWire(216, sid, big-1, `{"type":"set_timer_enabled","enabled":false}`))
	if tooSmall.OK || tooSmall.Error.Code != protocol.CodeSeqOutOfOrder {
		t.Fatalf("seq MaxInt64-1 after MaxInt64: ok=%v error=%+v, want seq_out_of_order", tooSmall.OK, tooSmall.Error)
	}
	bigReplay := do(t, svc, commandWire(217, sid, big, `{"type":"set_timer_enabled","enabled":true}`))
	assertReplayedResult(t, bigResp, bigReplay)
	if v := snapshotNow(t, svc, sid); !v.Timer.Enabled || v.Revision != 4 {
		t.Fatalf("state after huge seq and replay = %+v, want timer enabled, revision 4", v)
	}
}

func TestSessionNotFound(t *testing.T) {
	svc := newTestService(lifecycleManifest())

	// No active session yet.
	for _, line := range []string{
		commandWire(1, "run-1", 1, `{"type":"level.ready"}`),
		snapshotWire(2, "run-1"),
		closeWire(3, "run-1"),
	} {
		r := do(t, svc, line)
		if r.OK || r.Error.Code != protocol.CodeSessionNotFound {
			t.Fatalf("%s -> ok=%v error=%+v, want session_not_found", line, r.OK, r.Error)
		}
	}

	sid := createSession(t, svc, false)

	// A wrong session_id never reaches seq validation or the command.
	for _, line := range []string{
		commandWire(4, "run-2", 1, `{"type":"level.ready"}`),
		commandWire(5, "run-2", 0, `{"type":"bogus"}`),
		snapshotWire(6, "run-2"),
		closeWire(7, "run-2"),
		commandWire(8, "", 1, `{"type":"level.ready"}`),
	} {
		r := do(t, svc, line)
		if r.OK || r.Error.Code != protocol.CodeSessionNotFound {
			t.Fatalf("%s -> ok=%v error=%+v, want session_not_found", line, r.OK, r.Error)
		}
	}
	// ...and the active session is untouched.
	if v := snapshotNow(t, svc, sid); v.Status != game.StatusWaitingLevel || v.Revision != 0 {
		t.Fatalf("wrong session_id requests changed the active session: %+v", v)
	}
	// A correct session_id with a bad seq is invalid_params (session check
	// happens first, seq check second).
	if r := do(t, svc, commandWire(9, sid, 0, `{"type":"level.ready"}`)); r.OK || r.Error.Code != protocol.CodeInvalidParams {
		t.Fatalf("seq 0 on active session: ok=%v error=%+v, want invalid_params", r.OK, r.Error)
	}

	// After close the session is gone for every method.
	if r := do(t, svc, closeWire(10, sid)); !r.OK {
		t.Fatalf("close failed: %+v", r.Error)
	}
	for _, line := range []string{
		commandWire(11, sid, 1, `{"type":"level.ready"}`),
		snapshotWire(12, sid),
		closeWire(13, sid),
	} {
		r := do(t, svc, line)
		if r.OK || r.Error.Code != protocol.CodeSessionNotFound {
			t.Fatalf("%s after close -> ok=%v error=%+v, want session_not_found", line, r.OK, r.Error)
		}
	}

	// A new session (run-2) does not resurrect run-1's commands.
	sid2 := createSession(t, svc, false)
	if sid2 != "run-2" {
		t.Fatalf("session after close = %q, want run-2", sid2)
	}
	if r := do(t, svc, commandWire(14, "run-1", 1, `{"type":"level.ready"}`)); r.OK || r.Error.Code != protocol.CodeSessionNotFound {
		t.Fatalf("old session id accepted after new create: %+v", r)
	}
	// The new session starts with a clean seq cache: seq 1 works again.
	if r := do(t, svc, commandWire(15, sid2, 1, `{"type":"level.ready"}`)); !r.OK {
		t.Fatalf("run-2 seq 1 failed: %+v", r.Error)
	}

	// Missing or mistyped session_id is invalid_params, not session_not_found.
	for _, params := range []string{`{}`, `{"session_id":5}`, `{"session_id":null}`, `{"session_id":["run-1"]}`, `[]`, `"run-1"`, `null`} {
		r := do(t, svc, wire(16, "session.snapshot", params))
		if r.OK || r.Error.Code != protocol.CodeInvalidParams {
			t.Fatalf("snapshot params %s -> ok=%v error=%+v, want invalid_params", params, r.OK, r.Error)
		}
		r = do(t, svc, wire(17, "session.close", params))
		if r.OK || r.Error.Code != protocol.CodeInvalidParams {
			t.Fatalf("close params %s -> ok=%v error=%+v, want invalid_params", params, r.OK, r.Error)
		}
		r = do(t, svc, wire(18, "session.command", params))
		if r.OK || r.Error.Code != protocol.CodeInvalidParams {
			t.Fatalf("command params %s -> ok=%v error=%+v, want invalid_params", params, r.OK, r.Error)
		}
	}
}

func TestCommandValidation(t *testing.T) {
	cases := []struct {
		name     string
		command  string
		wantCode string // "" means success
	}{
		{"unknown command type", `{"type":"no.such.command"}`, protocol.CodeUnknownCommand},
		{"unknown command type with extra fields", `{"type":"nope","coins":1}`, protocol.CodeUnknownCommand},
		{"empty command object", `{}`, protocol.CodeInvalidParams},
		{"empty command type", `{"type":""}`, protocol.CodeInvalidParams},
		{"command type number", `{"type":5}`, protocol.CodeInvalidParams},
		{"command type null", `{"type":null}`, protocol.CodeInvalidParams},
		{"command type array", `{"type":["pickups"]}`, protocol.CodeInvalidParams},
		{"command is a string", `"pickups"`, protocol.CodeInvalidParams},
		{"command is an array", `[{"type":"pickups"}]`, protocol.CodeInvalidParams},
		{"command is null", `null`, protocol.CodeInvalidParams},
		{"command is a number", `5`, protocol.CodeInvalidParams},
		{"command is a bool", `true`, protocol.CodeInvalidParams},
		{"valid pickups baseline", `{"type":"pickups","coins":1}`, ""},
		{"pickups coins string", `{"type":"pickups","coins":"1"}`, protocol.CodeInvalidParams},
		{"pickups coins float", `{"type":"pickups","coins":1.25}`, protocol.CodeInvalidParams},
		{"pickups coins null", `{"type":"pickups","coins":null}`, protocol.CodeInvalidParams},
		{"pickups coins bool", `{"type":"pickups","coins":true}`, protocol.CodeInvalidParams},
		{"pickups coins array", `{"type":"pickups","coins":[1]}`, protocol.CodeInvalidParams},
		{"pickups negative coins", `{"type":"pickups","coins":-1}`, protocol.CodeInvalidParams},
		{"pickups negative fruits", `{"type":"pickups","fruits":-1}`, protocol.CodeInvalidParams},
		{"pickups negative hearts", `{"type":"pickups","hearts":-1}`, protocol.CodeInvalidParams},
		{"pickups coins overflow int64", `{"type":"pickups","coins":9223372036854775808}`, protocol.CodeInvalidParams},
		{"pickups coins huge", `{"type":"pickups","coins":999999999999999999999999999999}`, protocol.CodeInvalidParams},
		{"pickups coins exponent", `{"type":"pickups","coins":1e1}`, protocol.CodeInvalidParams},
		{"pickups coins exceed remaining", `{"type":"pickups","coins":64}`, protocol.CodeInvalidState},
		{"pickups fruits exceed remaining", `{"type":"pickups","fruits":18}`, protocol.CodeInvalidState},
		{"pickups negative beats excess", `{"type":"pickups","fruits":-1,"coins":64}`, protocol.CodeInvalidParams},
		{"pickups hearts capped accepted", `{"type":"pickups","hearts":99}`, ""},
		{"pickups hearts MaxInt64 capped", `{"type":"pickups","hearts":9223372036854775807}`, ""},
		{"pickups extra unknown fields", `{"type":"pickups","coins":1,"extra":{"deep":[1,2,3]},"hearts":0}`, ""},
		{"set_timer_enabled missing enabled", `{"type":"set_timer_enabled"}`, protocol.CodeInvalidParams},
		{"set_timer_enabled string", `{"type":"set_timer_enabled","enabled":"true"}`, protocol.CodeInvalidParams},
		{"set_timer_enabled number", `{"type":"set_timer_enabled","enabled":1}`, protocol.CodeInvalidParams},
		{"set_timer_enabled null", `{"type":"set_timer_enabled","enabled":null}`, protocol.CodeInvalidParams},
		{"set_timer_enabled false", `{"type":"set_timer_enabled","enabled":false}`, ""},
		{"pause while running", `{"type":"pause"}`, ""},
		{"level.ready while running", `{"type":"level.ready"}`, protocol.CodeInvalidState},
		{"resume while running", `{"type":"resume"}`, protocol.CodeInvalidState},
		{"exit.reached while running", `{"type":"exit.reached"}`, ""},
		{"level.ready with extra fields", `{"type":"level.ready","unused":123}`, protocol.CodeInvalidState},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			svc := newTestService(lifecycleManifest())
			sid := createSession(t, svc, false)
			if r := mustCommandOK(t, svc, 2, sid, 1, `{"type":"level.ready"}`); r.View.Revision != 1 {
				t.Fatalf("level.ready result = %+v", r.View)
			}
			resp := do(t, svc, commandWire(3, sid, 2, tc.command))
			if tc.wantCode == "" {
				if !resp.OK {
					t.Fatalf("command %s failed: %+v", tc.command, resp.Error)
				}
				if v := snapshotNow(t, svc, sid); v.Revision != 2 {
					t.Fatalf("successful command %s: revision = %d, want 2", tc.command, v.Revision)
				}
			} else {
				if resp.OK || resp.Error.Code != tc.wantCode {
					t.Fatalf("command %s -> ok=%v error=%+v, want %s", tc.command, resp.OK, resp.Error, tc.wantCode)
				}
				if v := snapshotNow(t, svc, sid); v.Revision != 1 {
					t.Fatalf("rejected command %s changed the state: revision %d, want 1", tc.command, v.Revision)
				}
				// The error is cached for this seq: replaying it yields the
				// same code with replayed:true and still changes nothing.
				replay := do(t, svc, commandWire(4, sid, 2, tc.command))
				if replay.OK || replay.Error.Code != tc.wantCode || !replay.Error.Replayed {
					t.Fatalf("replay of %s -> ok=%v error=%+v, want cached %s (replayed)", tc.command, replay.OK, replay.Error, tc.wantCode)
				}
				if v := snapshotNow(t, svc, sid); v.Revision != 1 {
					t.Fatalf("replay of rejected command %s changed the state: revision %d", tc.command, v.Revision)
				}
			}
		})
	}
}

func TestPickupsParsingAndEffects(t *testing.T) {
	type want struct {
		accepted    game.Pickups
		lives       int
		score       int
		wantUnlock  bool
		hasAccepted bool
	}
	ok := func(accepted game.Pickups, lives, score int, unlock bool) want {
		return want{accepted: accepted, lives: lives, score: score, wantUnlock: unlock, hasAccepted: true}
	}
	cases := []struct {
		name    string
		command string
		want    *want
		code    string
	}{
		{"missing fields default to zero", `{"type":"pickups"}`, ptr(ok(game.Pickups{}, 5, 0, false)), ""},
		{"coins only", `{"type":"pickups","coins":2}`, ptr(ok(game.Pickups{Coins: 2}, 5, 100, false)), ""},
		{"all fields", `{"type":"pickups","coins":2,"fruits":3,"hearts":1}`, ptr(ok(game.Pickups{Coins: 2, Fruits: 3, Hearts: 1}, 6, 400, false)), ""},
		{"hearts are capped", `{"type":"pickups","hearts":99}`, ptr(ok(game.Pickups{Hearts: 2}, 7, 0, false)), ""},
		{"hearts MaxInt64 are capped", `{"type":"pickups","hearts":9223372036854775807}`, ptr(ok(game.Pickups{Hearts: 2}, 7, 0, false)), ""},
		{"all items unlock the wall", `{"type":"pickups","coins":63,"fruits":17}`, ptr(ok(game.Pickups{Coins: 63, Fruits: 17}, 5, 4850, true)), ""},
		{"extra fields ignored", `{"type":"pickups","coins":1,"nested":{"a":[1,2,3]}}`, ptr(ok(game.Pickups{Coins: 1}, 5, 50, false)), ""},
		{"negative coins", `{"type":"pickups","coins":-1}`, nil, protocol.CodeInvalidParams},
		{"negative fruits", `{"type":"pickups","fruits":-1}`, nil, protocol.CodeInvalidParams},
		{"negative hearts", `{"type":"pickups","hearts":-1}`, nil, protocol.CodeInvalidParams},
		{"negative hearts with large coins", `{"type":"pickups","coins":1,"hearts":-1}`, nil, protocol.CodeInvalidParams},
		{"fractional coins", `{"type":"pickups","coins":1.5}`, nil, protocol.CodeInvalidParams},
		{"fractional fruits", `{"type":"pickups","fruits":0.5}`, nil, protocol.CodeInvalidParams},
		{"string coins", `{"type":"pickups","coins":"2"}`, nil, protocol.CodeInvalidParams},
		{"null coins", `{"type":"pickups","coins":null}`, nil, protocol.CodeInvalidParams},
		{"bool coins", `{"type":"pickups","coins":true}`, nil, protocol.CodeInvalidParams},
		{"array coins", `{"type":"pickups","coins":[2]}`, nil, protocol.CodeInvalidParams},
		{"coins overflow", `{"type":"pickups","coins":9223372036854775808}`, nil, protocol.CodeInvalidParams},
		{"coins too many", `{"type":"pickups","coins":64}`, nil, protocol.CodeInvalidState},
		{"fruits too many", `{"type":"pickups","fruits":18}`, nil, protocol.CodeInvalidState},
		{"partially too many applies nothing", `{"type":"pickups","coins":2,"fruits":18}`, nil, protocol.CodeInvalidState},
		{"negative beats too many", `{"type":"pickups","coins":64,"hearts":-1}`, nil, protocol.CodeInvalidParams},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			svc := newTestService(lifecycleManifest())
			sid := createSession(t, svc, false)
			mustCommandOK(t, svc, 2, sid, 1, `{"type":"level.ready"}`)
			before := snapshotNow(t, svc, sid)

			resp := do(t, svc, commandWire(3, sid, 2, tc.command))
			if tc.want == nil {
				if resp.OK || resp.Error.Code != tc.code {
					t.Fatalf("command %s -> ok=%v error=%+v, want %s", tc.command, resp.OK, resp.Error, tc.code)
				}
				if after := snapshotNow(t, svc, sid); after != before {
					t.Fatalf("rejected pickups changed the state:\n got %+v\nwant %+v", after, before)
				}
				// Replay returns the cached error, not a second execution.
				replay := do(t, svc, commandWire(4, sid, 2, tc.command))
				if replay.OK || replay.Error.Code != tc.code || !replay.Error.Replayed {
					t.Fatalf("replay of rejected pickups: ok=%v error=%+v", replay.OK, replay.Error)
				}
				if after := snapshotNow(t, svc, sid); after != before {
					t.Fatalf("replay of rejected pickups changed the state: %+v", after)
				}
				return
			}
			if !resp.OK {
				t.Fatalf("pickups %s failed: %+v", tc.command, resp.Error)
			}
			res := commandResult(t, resp)
			w := *tc.want
			if res.Accepted == nil {
				t.Fatalf("pickups result has no accepted field")
			}
			if *res.Accepted != w.accepted {
				t.Fatalf("accepted = %+v, want %+v", *res.Accepted, w.accepted)
			}
			if res.View.Lives != w.lives || res.View.Score != w.score {
				t.Fatalf("view lives/score = %d/%d, want %d/%d", res.View.Lives, res.View.Score, w.lives, w.score)
			}
			if res.View.Revision != 2 {
				t.Fatalf("revision = %d, want 2", res.View.Revision)
			}
			if res.View.WallUnlocked != w.wantUnlock {
				t.Fatalf("wall_unlocked = %v, want %v", res.View.WallUnlocked, w.wantUnlock)
			}
			unlockEvents := 0
			for _, e := range res.Events {
				if e.Type == game.EventUnlockWall {
					unlockEvents++
				}
			}
			if w.wantUnlock && unlockEvents != 1 {
				t.Fatalf("unlock_wall events = %d, want 1", unlockEvents)
			}
			if !w.wantUnlock && unlockEvents != 0 {
				t.Fatalf("unexpected unlock_wall event: %+v", res.Events)
			}
			// The snapshot matches the result view and the state is persistent.
			if after := snapshotNow(t, svc, sid); after != res.View {
				t.Fatalf("snapshot differs from the pickups result view:\n got %+v\nwant %+v", after, res.View)
			}
		})
	}
}

func ptr[T any](v T) *T { return &v }

func TestTerminalStateCommands(t *testing.T) {
	// --- game_over / no_lives -------------------------------------------------
	svc := newTestService(lifecycleManifest())
	sid := createSession(t, svc, true)
	mustCommandOK(t, svc, 2, sid, 1, `{"type":"level.ready"}`)
	for i := int64(0); i < 5; i++ {
		mustCommandOK(t, svc, 3+i, sid, 2+i, `{"type":"player.fell"}`)
	}
	over := snapshotNow(t, svc, sid)
	if over.Status != game.StatusGameOver || over.Reason != game.ReasonNoLives || over.Lives != 0 || over.Revision != 6 {
		t.Fatalf("game_over view = %+v", over)
	}

	seq := int64(10)
	mutating := []string{
		`{"type":"level.ready"}`,
		`{"type":"pause"}`,
		`{"type":"resume"}`,
		`{"type":"set_timer_enabled","enabled":true}`,
		`{"type":"set_timer_enabled","enabled":false}`,
		`{"type":"pickups","coins":1}`,
		`{"type":"pickups"}`,
		`{"type":"player.fell"}`,
		`{"type":"exit.reached"}`,
	}
	for _, command := range mutating {
		seq++
		resp := mustCommandErr(t, svc, 100+seq, sid, seq, command, protocol.CodeInvalidState)
		if resp.Error.Replayed {
			t.Fatalf("first error for %s must not be marked replayed", command)
		}
	}
	if got := snapshotNow(t, svc, sid); got != over {
		t.Fatalf("mutating commands in game_over changed the view:\n got %+v\nwant %+v", got, over)
	}
	// Unknown command type is still unknown_command in a terminal state.
	seq++
	mustCommandErr(t, svc, 100+seq, sid, seq, `{"type":"does.not.exist"}`, protocol.CodeUnknownCommand)
	// Request-shape validation still runs before the state check.
	seq++
	mustCommandErr(t, svc, 100+seq, sid, seq, `{"type":"pickups","coins":-1}`, protocol.CodeInvalidParams)
	seq++
	mustCommandErr(t, svc, 100+seq, sid, seq, `{"type":"set_timer_enabled"}`, protocol.CodeInvalidParams)
	if got := snapshotNow(t, svc, sid); got != over {
		t.Fatalf("invalid commands in game_over changed the view: %+v", got)
	}
	// Snapshot and close still work; the timer stays stopped.
	svc.Tick(250 * time.Millisecond)
	if got := snapshotNow(t, svc, sid); got != over {
		t.Fatalf("Tick after game_over changed the view: %+v", got)
	}
	if r := do(t, svc, closeWire(500, sid)); !r.OK {
		t.Fatalf("close after game_over failed: %+v", r.Error)
	}

	// --- victory ---------------------------------------------------------------
	svc = newTestService(linearManifest(2))
	sid = createSession(t, svc, true)
	mustCommandOK(t, svc, 2, sid, 1, `{"type":"level.ready"}`)
	if r := mustCommandOK(t, svc, 3, sid, 2, `{"type":"exit.reached"}`); r.View.Status != game.StatusWaitingLevel || r.View.Level != 2 {
		t.Fatalf("exit to level 2: %+v", r.View)
	}
	mustCommandOK(t, svc, 4, sid, 3, `{"type":"level.ready"}`)
	won := mustCommandOK(t, svc, 5, sid, 4, `{"type":"exit.reached"}`)
	if won.View.Status != game.StatusVictory || won.View.Level != 2 || won.View.NextLevel != 0 || won.View.Reason != "" {
		t.Fatalf("victory view = %+v", won.View)
	}
	victoryView := snapshotNow(t, svc, sid)
	if victoryView != won.View {
		t.Fatalf("snapshot differs from victory view:\n got %+v\nwant %+v", victoryView, won.View)
	}
	seq = 10
	for _, command := range []string{
		`{"type":"level.ready"}`,
		`{"type":"pause"}`,
		`{"type":"resume"}`,
		`{"type":"set_timer_enabled","enabled":false}`,
		`{"type":"pickups","coins":1}`,
		`{"type":"player.fell"}`,
		`{"type":"exit.reached"}`,
		`{"type":"does.not.exist"}`,
	} {
		seq++
		code := protocol.CodeInvalidState
		if command == `{"type":"does.not.exist"}` {
			code = protocol.CodeUnknownCommand
		}
		mustCommandErr(t, svc, 100+seq, sid, seq, command, code)
	}
	if got := snapshotNow(t, svc, sid); got != victoryView {
		t.Fatalf("commands after victory changed the view: %+v", got)
	}
	svc.Tick(250 * time.Millisecond)
	if got := snapshotNow(t, svc, sid); got != victoryView {
		t.Fatalf("Tick after victory changed the view: %+v", got)
	}
}

func TestLevel23Victory(t *testing.T) {
	svc := newTestService(linearManifest(23))
	sid := createSession(t, svc, false)

	seq := int64(0)
	reqID := int64(1000)
	nextSeq := func() int64 { seq++; return seq }
	nextID := func() int64 { reqID++; return reqID }

	for level := 1; level <= 23; level++ {
		ready := do(t, svc, commandWire(nextID(), sid, nextSeq(), `{"type":"level.ready"}`))
		if !ready.OK {
			t.Fatalf("level %d level.ready failed: %+v", level, ready.Error)
		}
		rv := commandResult(t, ready).View
		wantNext := level + 1
		if level == 23 {
			wantNext = 0
		}
		if rv.Level != level || rv.Status != game.StatusRunning || rv.NextLevel != wantNext {
			t.Fatalf("after level.ready for level %d: %+v", level, rv)
		}

		exit := do(t, svc, commandWire(nextID(), sid, nextSeq(), `{"type":"exit.reached"}`))
		if !exit.OK {
			t.Fatalf("level %d exit.reached failed: %+v", level, exit.Error)
		}
		res := commandResult(t, exit)
		if level < 23 {
			wantViewNext := level + 2
			if wantViewNext > 23 {
				wantViewNext = 0
			}
			if res.View.Level != level+1 || res.View.Status != game.StatusWaitingLevel || res.View.NextLevel != wantViewNext {
				t.Fatalf("after exit from level %d: %+v", level, res.View)
			}
			if len(res.Events) != 1 || res.Events[0] != (game.Event{Type: game.EventLoadLevel, Level: level + 1}) {
				t.Fatalf("after exit from level %d: events = %+v", level, res.Events)
			}
			if res.View.Timer.Enabled || res.View.Timer.Display != "--:--" {
				t.Fatalf("after exit from level %d: timer = %+v", level, res.View.Timer)
			}
		} else {
			if res.View.Status != game.StatusVictory || res.View.Level != 23 || res.View.NextLevel != 0 || res.View.Reason != "" {
				t.Fatalf("after exit from level 23: %+v", res.View)
			}
			if len(res.Events) != 1 || res.Events[0] != (game.Event{Type: game.EventVictory}) {
				t.Fatalf("level 23 exit events = %+v, want [victory]", res.Events)
			}
		}
	}

	// 46 commands in total, one revision each.
	final := snapshotNow(t, svc, sid)
	if final.Status != game.StatusVictory || final.Level != 23 || final.Revision != 46 {
		t.Fatalf("final snapshot = status %q level %d revision %d, want victory/23/46", final.Status, final.Level, final.Revision)
	}
	// Victory is terminal, even on the real last level.
	seq++
	mustCommandErr(t, svc, 5000, sid, seq, `{"type":"player.fell"}`, protocol.CodeInvalidState)
	if got := snapshotNow(t, svc, sid); got != final {
		t.Fatalf("player.fell after victory changed the view: %+v", got)
	}
}

func TestSnapshotEndpoint(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	sid := createSession(t, svc, false)

	snap := do(t, svc, snapshotWire(2, sid))
	if !snap.OK || snap.ID != 2 {
		t.Fatalf("snapshot failed: %+v", snap)
	}
	assertJSONEqual(t, snap.Result, `{
		"view": {
			"session_id": "run-1", "revision": 0, "status": "waiting_level", "reason": "",
			"level": 1, "next_level": 2, "score": 0, "lives": 5, "max_lives": 7,
			"coins": {"collected": 0, "total": 63}, "fruits": {"collected": 0, "total": 17},
			"timer": {"enabled": false, "remaining_ms": 300000, "display": "--:--"},
			"wall_unlocked": false
		}
	}`)
	raw := svc.HandleLine([]byte(snapshotWire(3, sid)))
	if bytes.Contains(raw, []byte(`"events"`)) || bytes.Contains(raw, []byte(`"accepted"`)) {
		t.Fatalf("snapshot must not return events or accepted: %s", raw)
	}

	// Snapshots do not change state, revision or the seq cache.
	first := snapshotNow(t, svc, sid)
	for i := 0; i < 5; i++ {
		if got := snapshotNow(t, svc, sid); got != first {
			t.Fatalf("snapshot changed the view: %+v", got)
		}
	}
	// The same command seq still executes after snapshots.
	mustCommandOK(t, svc, 10, sid, 1, `{"type":"level.ready"}`)
	if got := snapshotNow(t, svc, sid); got.Revision != 1 || got.Status != game.StatusRunning {
		t.Fatalf("snapshot after command = %+v", got)
	}
	// Extra params are ignored.
	if r := do(t, svc, wire(11, "session.snapshot", fmt.Sprintf(`{"session_id":%q,"extra":true}`, sid))); !r.OK {
		t.Fatalf("snapshot with extra params failed: %+v", r.Error)
	}
}

func TestCloseSession(t *testing.T) {
	svc := newTestService(lifecycleManifest())

	// Closing before any session exists is session_not_found.
	if r := do(t, svc, closeWire(1, "run-1")); r.OK || r.Error.Code != protocol.CodeSessionNotFound {
		t.Fatalf("close without session: ok=%v error=%+v", r.OK, r.Error)
	}

	sid := createSession(t, svc, false)
	// Closing another id fails and leaves the active session alone.
	if r := do(t, svc, closeWire(2, "run-2")); r.OK || r.Error.Code != protocol.CodeSessionNotFound {
		t.Fatalf("close wrong id: ok=%v error=%+v", r.OK, r.Error)
	}
	if v := snapshotNow(t, svc, sid); v.SessionID != sid || v.Status != game.StatusWaitingLevel {
		t.Fatalf("active session broken by wrong close: %+v", v)
	}
	// Closing the active session succeeds and frees it.
	closed := do(t, svc, closeWire(3, sid))
	if !closed.OK || closed.ID != 3 {
		t.Fatalf("close active: %+v", closed)
	}
	assertJSONEqual(t, closed.Result, `{"closed":true}`)
	if raw := svc.HandleLine([]byte(closeWire(4, sid))); !bytes.Contains(raw, []byte(`"code":"session_not_found"`)) {
		t.Fatalf("second close should be session_not_found: %s", raw)
	}
	for _, line := range []string{
		snapshotWire(5, sid),
		closeWire(6, sid),
		commandWire(7, sid, 1, `{"type":"level.ready"}`),
	} {
		r := do(t, svc, line)
		if r.OK || r.Error.Code != protocol.CodeSessionNotFound {
			t.Fatalf("%s after close: ok=%v error=%+v, want session_not_found", line, r.OK, r.Error)
		}
	}

	// Closing frees the id slot; the counter continues from where it was.
	sid2 := createSession(t, svc, false)
	if sid2 != "run-2" {
		t.Fatalf("session id after close = %q, want run-2", sid2)
	}
	// Missing / mistyped session_id is invalid_params.
	for _, params := range []string{`{}`, `{"session_id":5}`, `{"session_id":null}`, `{"session_id":{}}`, `[]`} {
		r := do(t, svc, wire(8, "session.close", params))
		if r.OK || r.Error.Code != protocol.CodeInvalidParams {
			t.Fatalf("close params %s: ok=%v error=%+v, want invalid_params", params, r.OK, r.Error)
		}
	}
	if v := snapshotNow(t, svc, sid2); v.SessionID != sid2 {
		t.Fatalf("invalid close calls disturbed the active session: %+v", v)
	}
}

func TestServiceTickManualExpiry(t *testing.T) {
	// 0.1 s timer = exactly 6 fixed steps of 1/60 s.
	svc := newTestService(singleLevelManifest(0.1))
	sid := createSession(t, svc, true)

	// Ticks without a running session or before level.ready are no-ops.
	svc.Tick(100 * time.Millisecond)
	if v := snapshotNow(t, svc, sid); v.Revision != 0 || v.Status != game.StatusWaitingLevel {
		t.Fatalf("Tick in waiting_level changed the view: %+v", v)
	}
	mustCommandOK(t, svc, 2, sid, 1, `{"type":"level.ready"}`)
	svc.Tick(0)
	svc.Tick(-time.Second)
	if v := snapshotNow(t, svc, sid); v.Revision != 1 || v.Timer.RemainingMS != 100 {
		t.Fatalf("Tick with non-positive elapsed changed the view: %+v", v)
	}

	// 100 ms -> pending 0.1 -> 6 steps, the 6th reaches zero.
	svc.Tick(100 * time.Millisecond)
	over := snapshotNow(t, svc, sid)
	if over.Status != game.StatusGameOver || over.Reason != game.ReasonTimeUp {
		t.Fatalf("status/reason after 100ms = %q/%q, want game_over/time_up", over.Status, over.Reason)
	}
	if over.Timer != (game.TimerView{Enabled: true, RemainingMS: 0, Display: "00:00"}) {
		t.Fatalf("timer after expiry = %+v", over.Timer)
	}
	if over.Revision != 7 {
		t.Fatalf("revision after 6 timer steps = %d, want 7", over.Revision)
	}
	// Expiry happens exactly once: more ticks are ignored.
	for i := 0; i < 5; i++ {
		svc.Tick(100 * time.Millisecond)
	}
	if got := snapshotNow(t, svc, sid); got != over {
		t.Fatalf("ticks after expiry changed the view: %+v", got)
	}
	// Commands are rejected, snapshots keep working.
	mustCommandErr(t, svc, 3, sid, 2, `{"type":"pickups"}`, protocol.CodeInvalidState)
	if got := snapshotNow(t, svc, sid); got != over {
		t.Fatalf("command after expiry changed the view: %+v", got)
	}
}

func TestServiceTickUpdatesOnlyActiveRunningSession(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	sid := createSession(t, svc, true)
	mustCommandOK(t, svc, 2, sid, 1, `{"type":"level.ready"}`)

	// 20 ms -> one step (pending keeps ~3.3 ms).
	svc.Tick(20 * time.Millisecond)
	afterOne := snapshotNow(t, svc, sid)
	if afterOne.Timer.RemainingMS != 299983 || afterOne.Revision != 2 {
		t.Fatalf("after Tick(20ms): timer=%+v revision=%d, want 299983ms/2", afterOne.Timer, afterOne.Revision)
	}
	// A second 20 ms -> another step, using the carried pending time.
	svc.Tick(20 * time.Millisecond)
	afterTwo := snapshotNow(t, svc, sid)
	if afterTwo.Timer.RemainingMS != 299967 || afterTwo.Revision != 3 {
		t.Fatalf("after second Tick(20ms): timer=%+v revision=%d, want 299967ms/3", afterTwo.Timer, afterTwo.Revision)
	}
	// Pause resets the accumulator; ticks while paused do nothing.
	mustCommandOK(t, svc, 3, sid, 2, `{"type":"pause"}`)
	paused := snapshotNow(t, svc, sid)
	svc.Tick(250 * time.Millisecond)
	if got := snapshotNow(t, svc, sid); got != paused {
		t.Fatalf("Tick while paused changed the view: %+v", got)
	}
	// Resume drops the pending time again: one 20 ms tick = one step.
	mustCommandOK(t, svc, 4, sid, 3, `{"type":"resume"}`)
	svc.Tick(20 * time.Millisecond)
	if got := snapshotNow(t, svc, sid); got.Revision != paused.Revision+2 || got.Timer.RemainingMS != 299950 {
		t.Fatalf("after resume + Tick(20ms): revision=%d timer=%+v", got.Revision, got.Timer)
	}
	// A long tick is clamped: Tick(5s) consumes at most MaxSteps=8 steps.
	before := snapshotNow(t, svc, sid)
	svc.Tick(5 * time.Second)
	after := snapshotNow(t, svc, sid)
	if after.Revision != before.Revision+8 || after.Timer.RemainingMS != before.Timer.RemainingMS-133 {
		t.Fatalf("after Tick(5s): revision %d -> %d, timer %d -> %d", before.Revision, after.Revision, before.Timer.RemainingMS, after.Timer.RemainingMS)
	}
	// Tick only affects the active session: after replacing it, the new one
	// starts at the full timer.
	mustCommandOK(t, svc, 5, sid, 4, `{"type":"exit.reached"}`)
	second := do(t, svc, wire(6, "session.create", `{"timer_enabled":true}`))
	if !second.OK {
		t.Fatalf("second create failed: %+v", second.Error)
	}
	var created struct {
		View game.View `json:"view"`
	}
	decodeResult(t, second, &created)
	if created.View.SessionID != "run-2" || created.View.Timer.RemainingMS != 300000 {
		t.Fatalf("new session view = %+v", created.View)
	}
	svc.Tick(250 * time.Millisecond)
	if got := snapshotNow(t, svc, "run-2"); got.Revision != 0 || got.Timer.RemainingMS != 300000 {
		t.Fatalf("Tick in waiting_level on the new session changed it: %+v", got)
	}
	// Old session is no longer reachable.
	if r := do(t, svc, snapshotWire(7, sid)); r.OK || r.Error.Code != protocol.CodeSessionNotFound {
		t.Fatalf("old session reachable: %+v", r)
	}
	_ = sid
}

func TestServiceTickIgnoresErrors(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	// Tick with no session, with a session but invalid states, and with
	// negative/zero durations must never panic or change state.
	svc.Tick(time.Second)
	for _, d := range []time.Duration{0, -time.Second} {
		svc.Tick(d)
	}
	sid := createSession(t, svc, true)
	before := snapshotNow(t, svc, sid)
	for _, d := range []time.Duration{0, -time.Second, -time.Millisecond} {
		svc.Tick(d)
	}
	if got := snapshotNow(t, svc, sid); got != before {
		t.Fatalf("non-positive Tick changed the waiting session: %+v", got)
	}
}

// Compile-time guard that the test manifest satisfies game.Manifest and that
// Service/Options match the contract signatures.
var (
	_ game.Manifest                 = (*memManifest)(nil)
	_ func(Options) *Service        = New
	_ func(*Service, []byte) []byte = (*Service).HandleLine
	_ func(*Service, time.Duration) = (*Service).Tick
)
