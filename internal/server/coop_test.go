package server

import (
	"encoding/json"
	"fmt"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/nikolaypopov86/sonya-adventures2/internal/game"
	"github.com/nikolaypopov86/sonya-adventures2/internal/protocol"
)

// --- helpers ---------------------------------------------------------------

func coopCreateLine(id int64, timerEnabled bool, ids ...int) string {
	parts := make([]string, 0, len(ids))
	for _, pid := range ids {
		parts = append(parts, fmt.Sprintf("%d", pid))
	}
	return wire(id, "coop.create", fmt.Sprintf(`{"timer_enabled":%v,"player_ids":[%s]}`, timerEnabled, strings.Join(parts, ",")))
}

func coopCommandWire(id int64, sessionID string, seq int64, command string) string {
	params := fmt.Sprintf(`{"session_id":%q,"seq":%d,"command":%s}`, sessionID, seq, command)
	return wire(id, "coop.command", params)
}

func coopSnapshotWire(id int64, sessionID string) string {
	return wire(id, "coop.snapshot", fmt.Sprintf(`{"session_id":%q}`, sessionID))
}

func createCoop(t *testing.T, svc *Service, timerEnabled bool, ids ...int) string {
	t.Helper()
	resp := do(t, svc, coopCreateLine(1, timerEnabled, ids...))
	if !resp.OK {
		t.Fatalf("coop.create failed: %+v", resp.Error)
	}
	var created struct {
		SessionID string        `json:"session_id"`
		View      game.CoopView `json:"view"`
		Events    []game.Event  `json:"events"`
	}
	decodeResult(t, resp, &created)
	if created.SessionID == "" || created.View.SessionID != created.SessionID {
		t.Fatalf("bad coop.create result: %+v", created)
	}
	if created.Events == nil {
		t.Fatalf("coop.create events must be [] not null")
	}
	if created.View.Level != 1 || created.View.Status != game.StatusWaitingLevel {
		t.Fatalf("bad initial coop view: %+v", created.View)
	}
	return created.SessionID
}

func coopResultOf(t *testing.T, resp wireResponse) game.CoopResult {
	t.Helper()
	var res game.CoopResult
	decodeResult(t, resp, &res)
	return res
}

func mustCoopCommandOK(t *testing.T, svc *Service, sid string, seq int64, command string) game.CoopResult {
	t.Helper()
	resp := do(t, svc, coopCommandWire(1000+seq, sid, seq, command))
	if !resp.OK {
		t.Fatalf("coop command %s seq %d failed: %+v", command, seq, resp.Error)
	}
	return coopResultOf(t, resp)
}

func mustCoopCommandErr(t *testing.T, svc *Service, sid string, seq int64, command, wantCode string) wireResponse {
	t.Helper()
	resp := do(t, svc, coopCommandWire(1000+seq, sid, seq, command))
	if resp.OK {
		t.Fatalf("coop command %s seq %d unexpectedly succeeded", command, seq)
	}
	if resp.Error.Code != wantCode {
		t.Fatalf("coop command %s seq %d error code = %q (%s), want %q", command, seq, resp.Error.Code, resp.Error.Message, wantCode)
	}
	return resp
}

func coopSnapshotNow(t *testing.T, svc *Service, sid string) game.CoopView {
	t.Helper()
	resp := do(t, svc, coopSnapshotWire(990000, sid))
	if !resp.OK {
		t.Fatalf("coop.snapshot failed: %+v", resp.Error)
	}
	var wrapper struct {
		View game.CoopView `json:"view"`
	}
	decodeResult(t, resp, &wrapper)
	return wrapper.View
}

func coopPlayer(v game.CoopView, id int) game.CoopPlayerView {
	for _, p := range v.Players {
		if p.ID == id {
			return p
		}
	}
	return game.CoopPlayerView{}
}

// --- coop.create -----------------------------------------------------------

func TestCoopCreateHappyPath(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	resp := do(t, svc, coopCreateLine(7, true, 3, 1, 2))
	if !resp.OK {
		t.Fatalf("coop.create failed: %+v", resp.Error)
	}
	var created struct {
		SessionID string        `json:"session_id"`
		View      game.CoopView `json:"view"`
		Events    []game.Event  `json:"events"`
	}
	decodeResult(t, resp, &created)
	if created.SessionID != "coop-1" || created.View.SessionID != "coop-1" {
		t.Fatalf("session id = %q / %q, want coop-1", created.SessionID, created.View.SessionID)
	}
	if len(created.Events) != 0 || created.Events == nil {
		t.Fatalf("events = %#v, want empty array", created.Events)
	}
	v := created.View
	if v.Status != game.StatusWaitingLevel || v.Level != 1 || v.NextLevel != 2 || v.Revision != 0 {
		t.Fatalf("bad initial view: %+v", v)
	}
	if v.Coins != (game.CounterView{Collected: 0, Total: 63}) || v.Fruits != (game.CounterView{Collected: 0, Total: 17}) {
		t.Fatalf("bad counters: %+v %+v", v.Coins, v.Fruits)
	}
	if !v.Timer.Enabled || v.Timer.RemainingMS != 300000 || v.Timer.Display != "05:00" {
		t.Fatalf("bad timer: %+v", v.Timer)
	}
	if len(v.Players) != 3 || v.Players[0].ID != 1 || v.Players[1].ID != 2 || v.Players[2].ID != 3 {
		t.Fatalf("roster must be sorted 1,2,3: %+v", v.Players)
	}
	for _, p := range v.Players {
		if p.Lives != 5 || p.MaxLives != 7 || p.Score != 0 || p.AtExit || p.Eliminated || !p.Connected {
			t.Fatalf("bad initial player: %+v", p)
		}
	}
	// The literal response shape: view is an object, not base64.
	if !bytesContains(resp.Result, `"view":{`) {
		t.Fatalf("result view is not an inline object: %s", resp.Result)
	}
}

func bytesContains(data []byte, sub string) bool {
	return strings.Contains(string(data), sub)
}

func TestCoopCreateValidation(t *testing.T) {
	cases := []struct {
		name string
		line string
	}{
		{"params null", `{"v":3,"id":1,"method":"coop.create","params":null}`},
		{"params array", `{"v":3,"id":1,"method":"coop.create","params":[]}`},
		{"timer not bool", wire(1, "coop.create", `{"timer_enabled":"yes","player_ids":[1,2]}`)},
		{"timer int", wire(1, "coop.create", `{"timer_enabled":1,"player_ids":[1,2]}`)},
		{"missing player_ids", wire(1, "coop.create", `{"timer_enabled":false}`)},
		{"player_ids null", wire(1, "coop.create", `{"player_ids":null}`)},
		{"player_ids not array", wire(1, "coop.create", `{"player_ids":"1,2"}`)},
		{"player_ids object", wire(1, "coop.create", `{"player_ids":{"1":true}}`)},
		{"empty roster", wire(1, "coop.create", `{"player_ids":[]}`)},
		{"too many players", wire(1, "coop.create", `{"player_ids":[1,2,3,4,5]}`)},
		{"duplicate", wire(1, "coop.create", `{"player_ids":[1,2,2]}`)},
		{"id zero", wire(1, "coop.create", `{"player_ids":[0,1]}`)},
		{"id five", wire(1, "coop.create", `{"player_ids":[1,5]}`)},
		{"id negative", wire(1, "coop.create", `{"player_ids":[1,-2]}`)},
		{"id float", wire(1, "coop.create", `{"player_ids":[1,2.5]}`)},
		{"id string", wire(1, "coop.create", `{"player_ids":[1,"2"]}`)},
		{"id null", wire(1, "coop.create", `{"player_ids":[1,null]}`)},
		{"no host", wire(1, "coop.create", `{"player_ids":[2,3]}`)},
		{"id overflow", wire(1, "coop.create", `{"player_ids":[1,99999999999999999999999999]}`)},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			svc := newTestService(lifecycleManifest())
			resp := do(t, svc, tc.line)
			if resp.OK {
				t.Fatalf("coop.create unexpectedly succeeded: %s", resp.Result)
			}
			if resp.Error.Code != protocol.CodeInvalidParams {
				t.Fatalf("error code = %q (%s), want invalid_params", resp.Error.Code, resp.Error.Message)
			}
			// No session was created by the failed request.
			snap := do(t, svc, coopSnapshotWire(2, "coop-1"))
			if snap.OK || snap.Error.Code != protocol.CodeSessionNotFound {
				t.Fatalf("failed coop.create left a session: %+v", snap)
			}
		})
	}
}

func TestCoopCreateDoesNotDisturbActiveSessionOnValidationError(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	sid := createCoop(t, svc, false, 1, 2)
	mustCoopCommandOK(t, svc, sid, 1, `{"type":"level.ready"}`)
	// A malformed create must leave the running session intact.
	bad := do(t, svc, wire(9, "coop.create", `{"player_ids":[2,3]}`))
	if bad.OK || bad.Error.Code != protocol.CodeInvalidParams {
		t.Fatalf("expected invalid_params, got %+v", bad)
	}
	v := coopSnapshotNow(t, svc, sid)
	if v.Status != game.StatusRunning {
		t.Fatalf("malformed coop.create disturbed the active session: %+v", v)
	}
}

func TestCoopAndSoloSessionsReplaceEachOther(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	// Solo first, then coop replaces it.
	soloID := createSession(t, svc, false)
	coopID := createCoop(t, svc, false, 1, 2)
	if coopID != "coop-2" {
		t.Fatalf("coop id after one solo session = %q, want coop-2", coopID)
	}
	// The old solo session is gone from every method.
	for _, line := range []string{
		snapshotWire(2, soloID),
		commandWire(3, soloID, 1, `{"type":"level.ready"}`),
	} {
		r := do(t, svc, line)
		if r.OK || r.Error.Code != protocol.CodeSessionNotFound {
			t.Fatalf("%s -> ok=%v error=%+v, want session_not_found", line, r.OK, r.Error)
		}
	}
	// Solo methods do not see the coop session.
	for _, line := range []string{
		snapshotWire(4, coopID),
		commandWire(5, coopID, 1, `{"type":"level.ready"}`),
	} {
		r := do(t, svc, line)
		if r.OK || r.Error.Code != protocol.CodeSessionNotFound {
			t.Fatalf("%s -> ok=%v error=%+v, want session_not_found", line, r.OK, r.Error)
		}
	}
	// A second coop.create replaces the first cooperative session.
	coop2 := createCoop(t, svc, false, 1, 2)
	if r := do(t, svc, coopSnapshotWire(6, coopID)); r.OK || r.Error.Code != protocol.CodeSessionNotFound {
		t.Fatalf("replaced coop session still alive: %+v", r)
	}
	// session.close closes a coop session as well.
	closeResp := do(t, svc, closeWire(7, coop2))
	if !closeResp.OK {
		t.Fatalf("session.close on coop failed: %+v", closeResp.Error)
	}
	if r := do(t, svc, coopSnapshotWire(8, coop2)); r.OK || r.Error.Code != protocol.CodeSessionNotFound {
		t.Fatalf("coop session still alive after close: %+v", r)
	}
	// Creating a solo session after closing coop works.
	solo2 := createSession(t, svc, false)
	// coop.* methods reject the solo session.
	for _, line := range []string{
		coopSnapshotWire(9, solo2),
		coopCommandWire(10, solo2, 1, `{"type":"level.ready"}`),
	} {
		r := do(t, svc, line)
		if r.OK || r.Error.Code != protocol.CodeSessionNotFound {
			t.Fatalf("%s -> ok=%v error=%+v, want session_not_found", line, r.OK, r.Error)
		}
	}
}

func TestCoopSnapshotAndCloseErrors(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	// No active session at all.
	for _, line := range []string{
		coopSnapshotWire(1, "coop-1"),
		coopCommandWire(2, "coop-1", 1, `{"type":"level.ready"}`),
		closeWire(3, "coop-1"),
	} {
		r := do(t, svc, line)
		if r.OK || r.Error.Code != protocol.CodeSessionNotFound {
			t.Fatalf("%s -> ok=%v error=%+v, want session_not_found", line, r.OK, r.Error)
		}
	}
	sid := createCoop(t, svc, false, 1, 2)
	// Missing/mistyped session_id is invalid_params, unknown id is not found.
	for _, tc := range []struct {
		line string
		code string
	}{
		{wire(4, "coop.snapshot", `{}`), protocol.CodeInvalidParams},
		{wire(5, "coop.snapshot", `{"session_id":5}`), protocol.CodeInvalidParams},
		{wire(6, "coop.snapshot", `{"session_id":"nope"}`), protocol.CodeSessionNotFound},
		{wire(7, "coop.snapshot", `[]`), protocol.CodeInvalidParams},
		{wire(8, "coop.command", `{"session_id":"coop-1"}`), protocol.CodeInvalidParams},
		{wire(9, "coop.command", `{"session_id":"coop-1","seq":0,"command":{}}`), protocol.CodeInvalidParams},
		{wire(10, "coop.command", `{"session_id":"coop-1","seq":"1","command":{}}`), protocol.CodeInvalidParams},
		{wire(11, "coop.command", `{"session_id":"coop-1","seq":1.5,"command":{}}`), protocol.CodeInvalidParams},
		{coopCommandWire(12, sid, 11, `{}`), protocol.CodeInvalidParams},
		{coopCommandWire(13, sid, 12, `{"type":5}`), protocol.CodeInvalidParams},
		{coopCommandWire(14, sid, 13, `{"type":""}`), protocol.CodeInvalidParams},
		{coopCommandWire(15, sid, 14, `[]`), protocol.CodeInvalidParams},
		{coopCommandWire(16, sid, 15, `{"type":"set_timer_enabled","enabled":true}`), protocol.CodeUnknownCommand},
		{coopCommandWire(17, sid, 16, `{"type":"does.not.exist"}`), protocol.CodeUnknownCommand},
		{coopCommandWire(18, sid, 17, `{"type":"level.ready","junk":{"deep":[1,2,3]}}`), ""},
	} {
		r := do(t, svc, tc.line)
		if tc.code == "" {
			if !r.OK {
				t.Fatalf("%s -> expected success, got %+v", tc.line, r.Error)
			}
			continue
		}
		if r.OK || r.Error.Code != tc.code {
			t.Fatalf("%s -> ok=%v error=%+v, want %s", tc.line, r.OK, r.Error, tc.code)
		}
	}
	// Only the last (valid) command mutated the session, exactly once.
	res := coopResultOf(t, do(t, svc, coopCommandWire(19, sid, 17, `{"type":"level.ready"}`)))
	if res.View.Status != game.StatusRunning || res.View.Revision != 1 {
		t.Fatalf("unexpected state after rejected commands: %+v", res.View)
	}
	// A fresh seq after the failures still works.
	res = mustCoopCommandOK(t, svc, sid, 100, `{"type":"pause"}`)
	if res.View.Status != game.StatusPaused {
		t.Fatalf("pause after failed commands: %+v", res.View)
	}
}

// --- coop.command: seq cache, replay, atomicity -----------------------------

func TestCoopCommandPlayerValidation(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	sid := createCoop(t, svc, false, 1, 2)
	mustCoopCommandOK(t, svc, sid, 1, `{"type":"level.ready"}`)
	cases := []struct {
		name string
		cmd  string
		code string
	}{
		{"pickups missing player", `{"type":"pickups","coins":1}`, protocol.CodeInvalidParams},
		{"pickups player string", `{"type":"pickups","player":"1","coins":1}`, protocol.CodeInvalidParams},
		{"pickups player zero", `{"type":"pickups","player":0,"coins":1}`, protocol.CodeInvalidParams},
		{"pickups player negative", `{"type":"pickups","player":-1,"coins":1}`, protocol.CodeInvalidParams},
		{"pickups player float", `{"type":"pickups","player":1.5,"coins":1}`, protocol.CodeInvalidParams},
		{"pickups player unknown", `{"type":"pickups","player":9,"coins":1}`, protocol.CodeInvalidParams},
		{"pickups player null", `{"type":"pickups","player":null,"coins":1}`, protocol.CodeInvalidParams},
		{"pickups negative coins", `{"type":"pickups","player":1,"coins":-1}`, protocol.CodeInvalidParams},
		{"pickups string coins", `{"type":"pickups","player":1,"coins":"1"}`, protocol.CodeInvalidParams},
		{"pickups float coins", `{"type":"pickups","player":1,"coins":1.0}`, protocol.CodeInvalidParams},
		{"pickups overflow coins", `{"type":"pickups","player":1,"coins":99999999999999999999999999}`, protocol.CodeInvalidParams},
		{"fell missing player", `{"type":"player.fell"}`, protocol.CodeInvalidParams},
		{"fell unknown player", `{"type":"player.fell","player":3}`, protocol.CodeInvalidParams},
		{"exit missing player", `{"type":"exit.reached"}`, protocol.CodeInvalidParams},
		{"exit unknown player", `{"type":"exit.reached","player":4}`, protocol.CodeInvalidParams},
		{"left missing player", `{"type":"player.left"}`, protocol.CodeInvalidParams},
		{"left unknown player", `{"type":"player.left","player":7}`, protocol.CodeInvalidParams},
	}
	for i, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			seq := int64(10 + i)
			resp := do(t, svc, coopCommandWire(500+seq, sid, seq, tc.cmd))
			if resp.OK || resp.Error.Code != tc.code {
				t.Fatalf("ok=%v error=%+v, want %s", resp.OK, resp.Error, tc.code)
			}
		})
	}
	// All rejected commands left the session untouched (no coins, no lives lost).
	v := coopSnapshotNow(t, svc, sid)
	if v.Revision != 1 || v.Coins.Collected != 0 || len(v.Players) != 2 {
		t.Fatalf("invalid commands mutated the session: %+v", v)
	}
	for _, p := range v.Players {
		if p.Lives != 5 || p.Score != 0 || p.Eliminated || !p.Connected {
			t.Fatalf("invalid command changed player: %+v", p)
		}
	}
}

func TestCoopCommandSeqCacheAndReplay(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	sid := createCoop(t, svc, false, 1, 2)
	mustCoopCommandOK(t, svc, sid, 1, `{"type":"level.ready"}`)

	// seq 2: a pickup; replay must return the cached result without adding twice.
	first := do(t, svc, coopCommandWire(10, sid, 2, `{"type":"pickups","player":1,"coins":2,"fruits":1}`))
	if !first.OK {
		t.Fatalf("pickups failed: %+v", first.Error)
	}
	firstResult := coopResultOf(t, first)
	if firstResult.View.Coins.Collected != 2 || firstResult.View.Fruits.Collected != 1 || coopPlayer(firstResult.View, 1).Score != 200 {
		t.Fatalf("first pickups result: %+v", firstResult.View)
	}
	replay := do(t, svc, coopCommandWire(11, sid, 2, `{"type":"pickups","player":1,"coins":2,"fruits":1}`))
	if !replay.OK {
		t.Fatalf("replayed pickups failed: %+v", replay.Error)
	}
	if !bytesContains(replay.Result, `"replayed":true`) {
		t.Fatalf("replay is not marked replayed: %s", replay.Result)
	}
	replayResult := coopResultOf(t, replay)
	if coopPlayer(replayResult.View, 1).Score != 200 || replayResult.View.Coins.Collected != 2 {
		t.Fatalf("replay double-applied the command: %+v", replayResult.View)
	}
	// The replay with a different command body is still the cached original.
	replaySame := do(t, svc, coopCommandWire(12, sid, 2, `{"type":"pickups","player":2,"coins":3}`))
	if !replaySame.OK {
		t.Fatalf("replay with different body failed: %+v", replaySame.Error)
	}
	if coopPlayer(coopResultOf(t, replaySame).View, 2).Score != 0 {
		t.Fatalf("replay with a different body executed the new command")
	}
	// State did not change since seq 2.
	v := coopSnapshotNow(t, svc, sid)
	if v.Revision != 2 || v.Coins.Collected != 2 || coopPlayer(v, 1).Score != 200 {
		t.Fatalf("replay mutated the session: %+v", v)
	}

	// A cached error is replayed as the same error, marked replayed.
	errFirst := mustCoopCommandErr(t, svc, sid, 3, `{"type":"pickups","player":1,"coins":63}`, protocol.CodeInvalidState)
	errReplay := do(t, svc, coopCommandWire(13, sid, 3, `{"type":"pickups","player":1,"coins":63}`))
	if errReplay.OK || errReplay.Error.Code != protocol.CodeInvalidState || !errReplay.Error.Replayed {
		t.Fatalf("cached error replay = ok=%v error=%+v", errReplay.OK, errReplay.Error)
	}
	if errFirst.Error.Replayed {
		t.Fatalf("first error must not be marked replayed")
	}
	// seq 5 succeeds, skipping seq 4: seq 4 is then below last_seq and not in
	// the cache, so a new command for it is out of order.
	res := mustCoopCommandOK(t, svc, sid, 5, `{"type":"pause"}`)
	if res.View.Status != game.StatusPaused {
		t.Fatalf("pause: %+v", res.View)
	}
	old := do(t, svc, coopCommandWire(14, sid, 4, `{"type":"resume"}`))
	if old.OK || old.Error.Code != protocol.CodeSeqOutOfOrder {
		t.Fatalf("old seq -> ok=%v error=%+v, want seq_out_of_order", old.OK, old.Error)
	}
	v2 := coopSnapshotNow(t, svc, sid)
	if v2.Revision != res.View.Revision || v2.Status != game.StatusPaused {
		t.Fatalf("out-of-order command mutated the session: %+v", v2)
	}
	// seq 0 and non-integers never enter the cache.
	for _, line := range []string{
		coopCommandWire(15, sid, 0, `{"type":"resume"}`),
		wire(16, "coop.command", fmt.Sprintf(`{"session_id":%q,"seq":-1,"command":{"type":"resume"}}`, sid)),
		wire(17, "coop.command", fmt.Sprintf(`{"session_id":%q,"seq":"6","command":{"type":"resume"}}`, sid)),
	} {
		r := do(t, svc, line)
		if r.OK || r.Error.Code != protocol.CodeInvalidParams {
			t.Fatalf("%s -> ok=%v error=%+v, want invalid_params", line, r.OK, r.Error)
		}
	}
	// After all the rejected requests nothing was consumed: seq 6 works.
	res = mustCoopCommandOK(t, svc, sid, 6, `{"type":"resume"}`)
	if res.View.Status != game.StatusRunning {
		t.Fatalf("resume after rejected seqs: %+v", res.View)
	}
}

func TestCoopReplayDoesNotDoubleApplyLivesOrEvents(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	sid := createCoop(t, svc, false, 1, 2)
	mustCoopCommandOK(t, svc, sid, 1, `{"type":"level.ready"}`)
	first := mustCoopCommandOK(t, svc, sid, 2, `{"type":"player.fell","player":1}`)
	if coopPlayer(first.View, 1).Lives != 4 {
		t.Fatalf("lives after first fall = %d, want 4", coopPlayer(first.View, 1).Lives)
	}
	if len(first.Events) != 1 || first.Events[0].Type != game.EventRespawn || first.Events[0].Player != 1 {
		t.Fatalf("first fall events = %+v", first.Events)
	}
	replay := do(t, svc, coopCommandWire(20, sid, 2, `{"type":"player.fell","player":1}`))
	if !replay.OK {
		t.Fatalf("replay failed: %+v", replay.Error)
	}
	rr := coopResultOf(t, replay)
	if coopPlayer(rr.View, 1).Lives != 4 {
		t.Fatalf("replayed fall removed another life: %d", coopPlayer(rr.View, 1).Lives)
	}
	if rr.View.Revision != first.View.Revision {
		t.Fatalf("replay changed revision: %d -> %d", first.View.Revision, rr.View.Revision)
	}
}

func TestCoopFullLifecycleOverHandleLine(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	sid := createCoop(t, svc, false, 1, 2)
	seq := int64(0)
	cmd := func(command string) game.CoopResult {
		seq++
		return mustCoopCommandOK(t, svc, sid, seq, command)
	}

	// level.ready: wall level 1 has 17 fruits, so no unlock at start.
	res := cmd(`{"type":"level.ready"}`)
	if res.View.Status != game.StatusRunning || res.View.WallUnlocked {
		t.Fatalf("after level.ready: %+v", res.View)
	}
	// Personal pickups through the server: player 1 coins, player 2 hearts.
	res = cmd(`{"type":"pickups","player":1,"coins":3,"fruits":0,"hearts":0}`)
	if coopPlayer(res.View, 1).Score != 150 || res.View.Coins.Collected != 3 {
		t.Fatalf("player 1 pickup: %+v", res.View)
	}
	if res.Accepted == nil || res.Accepted.Coins != 3 {
		t.Fatalf("accepted = %+v", res.Accepted)
	}
	// The heart limit is max_lives (7), not start_lives: at 5 lives the first
	// two hearts heal, then a third one at full health is not consumed.
	res = cmd(`{"type":"pickups","player":2,"hearts":1}`)
	if res.Accepted == nil || res.Accepted.Hearts != 1 || coopPlayer(res.View, 2).Lives != 6 {
		t.Fatalf("first heart: accepted=%+v lives=%d", res.Accepted, coopPlayer(res.View, 2).Lives)
	}
	res = cmd(`{"type":"pickups","player":2,"hearts":1}`)
	if res.Accepted == nil || res.Accepted.Hearts != 1 || coopPlayer(res.View, 2).Lives != 7 {
		t.Fatalf("second heart: accepted=%+v lives=%d", res.Accepted, coopPlayer(res.View, 2).Lives)
	}
	res = cmd(`{"type":"pickups","player":2,"hearts":1}`)
	if res.Accepted == nil || res.Accepted.Hearts != 0 || coopPlayer(res.View, 2).Lives != 7 {
		t.Fatalf("heart at full health: accepted=%+v lives=%d", res.Accepted, coopPlayer(res.View, 2).Lives)
	}
	// A fall: respawn event after the first, elimination after the fifth.
	for i := 0; i < 4; i++ {
		res = cmd(`{"type":"player.fell","player":2}`)
		if coopPlayer(res.View, 2).Lives != 6-i {
			t.Fatalf("fall %d lives = %d", i, coopPlayer(res.View, 2).Lives)
		}
		if len(res.Events) != 1 || res.Events[0].Type != game.EventRespawn || res.Events[0].Player != 2 {
			t.Fatalf("fall %d events = %+v", i, res.Events)
		}
	}
	res = cmd(`{"type":"pickups","player":2,"hearts":1}`)
	if res.Accepted == nil || res.Accepted.Hearts != 1 || coopPlayer(res.View, 2).Lives != 4 {
		t.Fatalf("heal after falls: accepted=%+v lives=%d", res.Accepted, coopPlayer(res.View, 2).Lives)
	}
	// Pause / resume; no facts accepted while paused.
	res = cmd(`{"type":"pause"}`)
	if res.View.Status != game.StatusPaused {
		t.Fatalf("pause status = %q", res.View.Status)
	}
	seq++
	mustCoopCommandErr(t, svc, sid, seq, `{"type":"pickups","player":1,"coins":1}`, protocol.CodeInvalidState)
	res = cmd(`{"type":"resume"}`)
	if res.View.Status != game.StatusRunning {
		t.Fatalf("resume status = %q", res.View.Status)
	}

	// Exit quorum: player 1 waits, player 2 keeps playing, then exits.
	res = cmd(`{"type":"exit.reached","player":1}`)
	if res.View.Status != game.StatusRunning {
		t.Fatalf("quorum reached with one of two at exit")
	}
	if len(res.Events) != 1 || res.Events[0].Type != game.EventPlayerAtExit || res.Events[0].Player != 1 {
		t.Fatalf("at_exit events = %+v", res.Events)
	}
	seq++
	mustCoopCommandErr(t, svc, sid, seq, `{"type":"pickups","player":1,"coins":1}`, protocol.CodeInvalidState)
	// Last fruit collection by player 2 unlocks the wall in the same command.
	res = cmd(`{"type":"pickups","player":2,"fruits":17}`)
	if !res.View.WallUnlocked {
		t.Fatalf("wall not unlocked after all fruits: %+v", res.View)
	}
	if len(res.Events) != 1 || res.Events[0].Type != game.EventUnlockWall {
		t.Fatalf("unlock events = %+v", res.Events)
	}
	res = cmd(`{"type":"exit.reached","player":2}`)
	if res.View.Status != game.StatusWaitingLevel || res.View.Level != 2 {
		t.Fatalf("after both at exit: %+v", res.View)
	}
	if len(res.Events) != 2 || res.Events[0].Type != game.EventPlayerAtExit || res.Events[1].Type != game.EventLoadLevel {
		t.Fatalf("exit events = %+v", res.Events)
	}
	// Level-2 totals, reset lives, preserved scores, waiting for level.ready.
	if res.View.Coins.Total != 4 || res.View.Fruits.Total != 2 || res.View.Coins.Collected != 0 {
		t.Fatalf("level 2 counters: %+v %+v", res.View.Coins, res.View.Fruits)
	}
	if coopPlayer(res.View, 1).Score != 150 || coopPlayer(res.View, 2).Score != 1700 {
		t.Fatalf("scores after transition: p1=%d p2=%d", coopPlayer(res.View, 1).Score, coopPlayer(res.View, 2).Score)
	}
	for _, p := range res.View.Players {
		if p.Lives != 5 || p.Eliminated || p.AtExit || !p.Connected {
			t.Fatalf("player not reset: %+v", p)
		}
	}
	// Facts before level.ready on the new level are rejected.
	seq++
	mustCoopCommandErr(t, svc, sid, seq, `{"type":"pickups","player":1,"coins":1}`, protocol.CodeInvalidState)

	// Complete level 2 and the last level.
	runToVictory := func() game.CoopResult {
		res = cmd(`{"type":"level.ready"}`)
		res = cmd(`{"type":"exit.reached","player":1}`)
		return cmd(`{"type":"exit.reached","player":2}`)
	}
	res = runToVictory() // level 2 -> waiting level 3
	if res.View.Status != game.StatusWaitingLevel || res.View.Level != 3 {
		t.Fatalf("level 2 transition: %+v", res.View)
	}
	res = runToVictory() // level 3 (last) -> victory
	if res.View.Status != game.StatusVictory {
		t.Fatalf("last level status = %q", res.View.Status)
	}
	if len(res.Events) != 2 || res.Events[0].Type != game.EventPlayerAtExit || res.Events[1].Type != game.EventVictory {
		t.Fatalf("victory events = %+v", res.Events)
	}
	// Terminal: mutation rejected, snapshot shows the terminal view.
	seq++
	mustCoopCommandErr(t, svc, sid, seq, `{"type":"pause"}`, protocol.CodeInvalidState)
	v := coopSnapshotNow(t, svc, sid)
	if v.Status != game.StatusVictory || coopPlayer(v, 1).Score != 150 {
		t.Fatalf("terminal snapshot: %+v", v)
	}
}

func TestCoopDefeatAndPlayerLeftThroughServer(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	sid := createCoop(t, svc, false, 1, 2, 3)
	mustCoopCommandOK(t, svc, sid, 1, `{"type":"level.ready"}`)

	// Player 3 reaches the exit, player 2 goes to the exit too, then leaves
	// the game: the quorum (active = 1) is not met yet.
	mustCoopCommandOK(t, svc, sid, 2, `{"type":"exit.reached","player":2}`)
	mustCoopCommandOK(t, svc, sid, 3, `{"type":"exit.reached","player":3}`)
	res := mustCoopCommandOK(t, svc, sid, 4, `{"type":"player.left","player":2}`)
	if res.View.Status != game.StatusRunning {
		t.Fatalf("leave with active player 1 still playing must not end the level: %+v", res.View)
	}
	if len(res.Events) != 1 || res.Events[0].Type != game.EventPlayerLeft || res.Events[0].Player != 2 {
		t.Fatalf("player.left events = %+v", res.Events)
	}
	// A disconnected player cannot send facts; the server refuses with invalid_state.
	mustCoopCommandErr(t, svc, sid, 5, `{"type":"pickups","player":2,"coins":1}`, protocol.CodeInvalidState)
	mustCoopCommandErr(t, svc, sid, 6, `{"type":"player.left","player":2}`, protocol.CodeInvalidState)
	// Player 1 leaves too: no active players -> game_over/no_lives.
	res = mustCoopCommandOK(t, svc, sid, 7, `{"type":"exit.reached","player":1}`)
	// Wait: player 1's exit leaves all active players (only player 1) at the
	// exit, so the level transitions immediately instead of game over.
	if res.View.Status != game.StatusWaitingLevel || res.View.Level != 2 {
		t.Fatalf("exit by the only active player must transition: %+v", res.View)
	}
	if !bytesContains(mustMarshal(t, res.Events), `"type":"load_level"`) {
		t.Fatalf("load_level event missing: %+v", res.Events)
	}
	// Disconnected player stays disconnected on the next level.
	if coopPlayer(res.View, 2).Connected {
		t.Fatalf("player 2 reconnected by transition")
	}
	// Player 3 (connected, previously at exit) has been reset and is playing.
	mustCoopCommandOK(t, svc, sid, 8, `{"type":"level.ready"}`)
	// All remaining players fall enough times to be eliminated: defeat.
	// Level 2 has 2 fruits and 4 coins; falls do not touch items.
	// Each starts with 5 lives: 5 falls per player ends the run on the last one.
	seq := int64(8)
	sawElimination := false
	sawGameOver := false
	for _, p := range []int{1, 3} {
		for i := 0; i < 5; i++ {
			seq++
			r := mustCoopCommandOK(t, svc, sid, seq, fmt.Sprintf(`{"type":"player.fell","player":%d}`, p))
			for _, ev := range r.Events {
				if ev.Type == game.EventPlayerEliminated && ev.Player == p {
					sawElimination = true
				}
				if ev.Type == game.EventGameOver {
					sawGameOver = true
					if ev.Reason != string(game.ReasonNoLives) {
						t.Fatalf("game_over reason = %q", ev.Reason)
					}
				}
			}
			if r.View.Status == game.StatusGameOver {
				if p == 1 && i < 4 {
					t.Fatalf("run ended while player 3 was still active")
				}
			}
		}
	}
	if !sawElimination || !sawGameOver {
		t.Fatalf("expected elimination and game_over events, got elimination=%v game_over=%v", sawElimination, sawGameOver)
	}
	v := coopSnapshotNow(t, svc, sid)
	if v.Status != game.StatusGameOver || v.Reason != game.ReasonNoLives {
		t.Fatalf("expected game_over/no_lives, got %+v", v)
	}
	seq++
	mustCoopCommandErr(t, svc, sid, seq, `{"type":"player.fell","player":1}`, protocol.CodeInvalidState)
	seq++
	mustCoopCommandErr(t, svc, sid, seq, `{"type":"player.left","player":1}`, protocol.CodeInvalidState)
}

func mustMarshal(t *testing.T, v any) []byte {
	t.Helper()
	raw, err := json.Marshal(v)
	if err != nil {
		t.Fatalf("json.Marshal: %v", err)
	}
	return raw
}

func TestCoopDeferredQuorumPausedLeaveResume(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	sid := createCoop(t, svc, false, 1, 2, 3)
	mustCoopCommandOK(t, svc, sid, 1, `{"type":"level.ready"}`)
	mustCoopCommandOK(t, svc, sid, 2, `{"type":"exit.reached","player":2}`)
	mustCoopCommandOK(t, svc, sid, 3, `{"type":"exit.reached","player":3}`)
	mustCoopCommandOK(t, svc, sid, 4, `{"type":"pause"}`)
	// Player 3 leaves while paused: no transition yet.
	left := mustCoopCommandOK(t, svc, sid, 5, `{"type":"player.left","player":3}`)
	if left.View.Status != game.StatusPaused || left.View.Level != 1 {
		t.Fatalf("leave in paused must not transition: %+v", left.View)
	}
	if len(left.Events) != 1 || left.Events[0].Type != game.EventPlayerLeft {
		t.Fatalf("leave events = %+v", left.Events)
	}
	// Now player 1 reaches the exit while still paused? Impossible: facts are
	// rejected in paused. So resume first; quorum of {1(playing),2(at exit)}
	// is not met, the level continues.
	res := mustCoopCommandOK(t, svc, sid, 6, `{"type":"resume"}`)
	if res.View.Status != game.StatusRunning || res.View.Level != 1 {
		t.Fatalf("resume after leave: %+v", res.View)
	}
	res = mustCoopCommandOK(t, svc, sid, 7, `{"type":"exit.reached","player":1}`)
	if res.View.Status != game.StatusWaitingLevel || res.View.Level != 2 {
		t.Fatalf("exit after resume must transition: %+v", res.View)
	}

	// Second scenario: both active players at exit, then everyone else leaves
	// while paused, and resume applies the deferred quorum.
	sid2 := createCoop(t, svc, false, 1, 2, 3)
	mustCoopCommandOK(t, svc, sid2, 1, `{"type":"level.ready"}`)
	mustCoopCommandOK(t, svc, sid2, 2, `{"type":"exit.reached","player":2}`)
	mustCoopCommandOK(t, svc, sid2, 3, `{"type":"exit.reached","player":3}`)
	mustCoopCommandOK(t, svc, sid2, 4, `{"type":"pause"}`)
	mustCoopCommandOK(t, svc, sid2, 5, `{"type":"player.left","player":3}`)
	mustCoopCommandOK(t, svc, sid2, 6, `{"type":"player.left","player":1}`)
	mustCoopCommandOK(t, svc, sid2, 7, `{"type":"player.left","player":2}`)
	v := coopSnapshotNow(t, svc, sid2)
	if v.Status != game.StatusPaused || v.Level != 1 {
		t.Fatalf("all active players left while paused must defer: %+v", v)
	}
	res = mustCoopCommandOK(t, svc, sid2, 8, `{"type":"resume"}`)
	if res.View.Status != game.StatusGameOver || res.View.Reason != game.ReasonNoLives {
		t.Fatalf("resume with no active players: %+v", res.View)
	}
	if len(res.Events) != 1 || res.Events[0].Type != game.EventGameOver {
		t.Fatalf("resume events = %+v", res.Events)
	}
}

func TestCoopLeaveInWaitingLevelAndAllLevels(t *testing.T) {
	svc := newTestService(linearManifest(23))
	sid := createCoop(t, svc, false, 1, 2, 3)
	// Leave in waiting_level only changes the roster.
	res := mustCoopCommandOK(t, svc, sid, 1, `{"type":"player.left","player":3}`)
	if res.View.Status != game.StatusWaitingLevel || res.View.Level != 1 {
		t.Fatalf("leave in waiting_level: %+v", res.View)
	}
	if coopPlayer(res.View, 3).Connected || len(res.View.Players) != 3 {
		t.Fatalf("roster after leave: %+v", res.View.Players)
	}
	seq := int64(1)
	for level := 1; level <= 23; level++ {
		seq++
		res = mustCoopCommandOK(t, svc, sid, seq, `{"type":"level.ready"}`)
		// Disconnected player cannot be targeted.
		seq++
		mustCoopCommandErr(t, svc, sid, seq, `{"type":"exit.reached","player":3}`, protocol.CodeInvalidState)
		seq++
		res = mustCoopCommandOK(t, svc, sid, seq, `{"type":"exit.reached","player":1}`)
		if level < 23 && res.View.Status != game.StatusRunning {
			t.Fatalf("level %d transitioned while player 2 was playing", level)
		}
		seq++
		res = mustCoopCommandOK(t, svc, sid, seq, `{"type":"exit.reached","player":2}`)
		if level < 23 {
			if res.View.Status != game.StatusWaitingLevel || res.View.Level != level+1 {
				t.Fatalf("level %d transition: %+v", level, res.View)
			}
			if coopPlayer(res.View, 3).Connected {
				t.Fatalf("level %d: disconnected player reconnected", level)
			}
		} else if res.View.Status != game.StatusVictory {
			t.Fatalf("final level status = %q", res.View.Status)
		}
	}
}

// --- timer through the server -------------------------------------------------

func TestCoopTickTimerAndRaceWithCommands(t *testing.T) {
	opts := testOptions(singleLevelManifest(0.5))
	svc := New(opts)
	sid := createCoop(t, svc, true, 1, 2)
	mustCoopCommandOK(t, svc, sid, 1, `{"type":"level.ready"}`)
	// Advance the real-time ticker in small slices; the timer is owned by Go
	// and does not depend on any command stream.
	deadline := time.Now().Add(3 * time.Second)
	for {
		svc.Tick(20 * time.Millisecond)
		v := coopSnapshotNow(t, svc, sid)
		if v.Status == game.StatusGameOver {
			if v.Reason != game.ReasonTimeUp {
				t.Fatalf("game over reason = %q, want time_up", v.Reason)
			}
			if v.Timer.RemainingMS != 0 {
				t.Fatalf("remaining ms after time_up = %d", v.Timer.RemainingMS)
			}
			break
		}
		if v.Status != game.StatusRunning {
			t.Fatalf("unexpected status during timer run: %q", v.Status)
		}
		if time.Now().After(deadline) {
			t.Fatalf("timer did not expire: %+v", v)
		}
	}
	// A fact that lost the race with the ticker is rejected; the snapshot
	// explains the terminal state instead of a retry.
	seq := int64(2)
	mustCoopCommandErr(t, svc, sid, seq, `{"type":"pickups","player":1,"coins":1}`, protocol.CodeInvalidState)
	seq++
	mustCoopCommandErr(t, svc, sid, seq, `{"type":"pause"}`, protocol.CodeInvalidState)
	// Lives were not removed by time_up.
	v := coopSnapshotNow(t, svc, sid)
	for _, p := range v.Players {
		if p.Lives != 5 || p.Eliminated {
			t.Fatalf("time_up changed lives: %+v", p)
		}
	}
	// Another Tick does not change the terminal state or revision.
	rev := v.Revision
	svc.Tick(100 * time.Millisecond)
	after := coopSnapshotNow(t, svc, sid)
	if after.Revision != rev || after.Status != game.StatusGameOver || after.Reason != game.ReasonTimeUp {
		t.Fatalf("Tick changed a terminal session: %+v", after)
	}
	// Timer is stopped during pause: pause before expiry, tick far beyond the
	// remaining time, resume, then expiry happens only after the remainder.
	svc2 := New(testOptions(singleLevelManifest(0.5)))
	sid2 := createCoop(t, svc2, true, 1, 2)
	mustCoopCommandOK(t, svc2, sid2, 1, `{"type":"level.ready"}`)
	svc2.Tick(40 * time.Millisecond)
	mustCoopCommandOK(t, svc2, sid2, 2, `{"type":"pause"}`)
	svc2.Tick(2 * time.Second)
	pausedView := coopSnapshotNow(t, svc2, sid2)
	if pausedView.Status != game.StatusPaused || pausedView.Reason != "" {
		t.Fatalf("timer expired while paused: %+v", pausedView)
	}
	remaining := pausedView.Timer.RemainingMS
	if remaining <= 0 || remaining >= 500 {
		t.Fatalf("timer did not run before pause: remaining_ms=%d", remaining)
	}
	mustCoopCommandOK(t, svc2, sid2, 3, `{"type":"resume"}`)
	for i := 0; i < 60 && coopSnapshotNow(t, svc2, sid2).Status == game.StatusRunning; i++ {
		svc2.Tick(20 * time.Millisecond)
	}
	final := coopSnapshotNow(t, svc2, sid2)
	if final.Status != game.StatusGameOver || final.Reason != game.ReasonTimeUp {
		t.Fatalf("timer did not expire after resume: %+v", final)
	}
	// A command that arrives together with the expiring tick is processed
	// atomically: either before (pause -> paused, no expiry) or after
	// (rejected by invalid_state). Nothing leaves the session inconsistent.
	svc3 := New(testOptions(singleLevelManifest(0.1)))
	sid3 := createCoop(t, svc3, true, 1, 2)
	mustCoopCommandOK(t, svc3, sid3, 1, `{"type":"level.ready"}`)
	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		for i := 0; i < 20; i++ {
			svc3.Tick(10 * time.Millisecond)
		}
	}()
	go func() {
		defer wg.Done()
		for i := 0; i < 20; i++ {
			_ = svc3.HandleLine([]byte(coopCommandWire(4000+int64(i), sid3, int64(2+i), `{"type":"pause"}`)))
		}
	}()
	wg.Wait()
	sv := coopSnapshotNow(t, svc3, sid3)
	switch sv.Status {
	case game.StatusRunning, game.StatusPaused, game.StatusGameOver:
	default:
		t.Fatalf("inconsistent status after tick/pause race: %+v", sv)
	}
	if sv.Status == game.StatusGameOver && sv.Reason != game.ReasonTimeUp {
		t.Fatalf("unexpected reason after tick/pause race: %+v", sv)
	}
	for _, p := range sv.Players {
		if p.Lives < 0 || p.Lives > p.MaxLives {
			t.Fatalf("lives out of range after race: %+v", p)
		}
	}
}

// --- concurrency / robustness -------------------------------------------------

func TestCoopConcurrentRequestsAndTicker(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	sid := createCoop(t, svc, false, 1, 2, 3, 4)
	mustCoopCommandOK(t, svc, sid, 1, `{"type":"level.ready"}`)
	var wg sync.WaitGroup
	const workers = 8
	const perWorker = 25
	errs := make(chan string, workers*perWorker*3)
	for w := 0; w < workers; w++ {
		wg.Add(1)
		go func(w int) {
			defer wg.Done()
			for i := 0; i < perWorker; i++ {
				// Unique seq per worker+iteration; some requests will lose
				// the seq ordering race and that is a valid answer.
				seq := int64(1000 + w*perWorker + i)
				player := 1 + (w+i)%4
				cmd := fmt.Sprintf(`{"type":"pickups","player":%d,"coins":1}`, player)
				resp := svc.HandleLine([]byte(coopCommandWire(int64(100000+w*1000+i), sid, seq, cmd)))
				if len(resp) == 0 {
					errs <- "empty response"
				}
				_ = svc.HandleLine([]byte(coopSnapshotWire(int64(200000+w*1000+i), sid)))
			}
		}(w)
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := 0; i < 100; i++ {
				svc.Tick(5 * time.Millisecond)
			}
		}()
	}
	wg.Wait()
	close(errs)
	for msg := range errs {
		t.Fatalf("concurrent request error: %s", msg)
	}
	// Final state is consistent no matter how requests interleaved.
	v := coopSnapshotNow(t, svc, sid)
	if v.Coins.Collected < 0 || v.Coins.Collected > v.Coins.Total {
		t.Fatalf("coins out of range: %+v", v.Coins)
	}
	totalScore := 0
	for _, p := range v.Players {
		if p.Lives < 0 || p.Lives > p.MaxLives {
			t.Fatalf("lives out of range: %+v", p)
		}
		totalScore += p.Score
	}
	if totalScore != v.Coins.Collected*50+v.Fruits.Collected*100 {
		t.Fatalf("score sum %d does not match shared counters %+v %+v", totalScore, v.Coins, v.Fruits)
	}
}

func TestCoopHandleLineGarbageDoesNotPanic(t *testing.T) {
	svc := newTestService(lifecycleManifest())
	sid := createCoop(t, svc, false, 1, 2)
	mustCoopCommandOK(t, svc, sid, 1, `{"type":"level.ready"}`)
	deep := strings.Repeat(`[`, 20000) + strings.Repeat(`]`, 20000)
	lines := []string{
		`{"v":3,"id":1,"method":"coop.create"}`,
		`{"v":3,"id":1,"method":"coop.create","params":[]}`,
		`{"v":3,"id":1,"method":"coop.create","params":{"player_ids":` + deep + `}}`,
		`{"v":3,"id":1,"method":"coop.command","params":null}`,
		`{"v":3,"id":1,"method":"coop.command","params":[]}`,
		`{"v":3,"id":1,"method":"coop.command","params":{"session_id":null,"seq":null,"command":null}}`,
		`{"v":3,"id":1,"method":"coop.command","params":{"session_id":"coop-1","seq":2,"command":null}}`,
		`{"v":3,"id":1,"method":"coop.command","params":{"session_id":"coop-1","seq":2,"command":"pause"}}`,
		`{"v":3,"id":1,"method":"coop.command","params":{"session_id":"coop-1","seq":2,"command":{"type":"pickups","player":1,"coins":1e999}}}`,
		`{"v":3,"id":1,"method":"coop.command","params":{"session_id":"coop-1","seq":2,"command":{"type":"pickups","player":1,"coins":-0}}}`,
		`{"v":3,"id":1,"method":"coop.command","params":{"session_id":"coop-1","seq":2,"command":{"type":"pickups","player":1,"coins":0.0}}}`,
		`{"v":3,"id":1,"method":"coop.command","params":{"session_id":"coop-1","seq":2,"command":{"type":"pickups","player":1,"junk":` + deep + `}}}`,
		`{"v":3,"id":1,"method":"coop.command","params":{"session_id":"coop-1","seq":2,"command":` + deep + `}}`,
		`{"v":3,"id":1,"method":"coop.snapshot","params":{"session_id":"` + strings.Repeat("s", 50000) + `"}}`,
		`{"v":3,"id":1,"method":"` + strings.Repeat("m", 50000) + `"}`,
		`{"v":3,"id":9223372036854775808,"method":"coop.snapshot","params":{"session_id":"coop-1"}}`,
		`{"v":3,"id":-9223372036854775808,"method":"coop.snapshot","params":{"session_id":"coop-1"}}`,
		string([]byte{0xff, 0xfe, '{', '}'}),
	}
	for _, line := range lines {
		func() {
			defer func() {
				if r := recover(); r != nil {
					t.Fatalf("HandleLine panicked on %.80q: %v", line, r)
				}
			}()
			resp := svc.HandleLine([]byte(line))
			_ = parseWire(t, resp)
		}()
	}
}

func TestCoopSnapshotReadPriorityDataIsConsistent(t *testing.T) {
	// A read-only coop.snapshot never mutates or consumes a seq; it reflects
	// exactly the last applied command or tick.
	svc := newTestService(lifecycleManifest())
	sid := createCoop(t, svc, false, 1, 2)
	mustCoopCommandOK(t, svc, sid, 1, `{"type":"level.ready"}`)
	v0 := coopSnapshotNow(t, svc, sid)
	v1 := coopSnapshotNow(t, svc, sid)
	if v0.Revision != v1.Revision || v1.Revision != 1 {
		t.Fatalf("snapshot mutated revision: %d -> %d", v0.Revision, v1.Revision)
	}
	res := mustCoopCommandOK(t, svc, sid, 2, `{"type":"pickups","player":1,"coins":1}`)
	v2 := coopSnapshotNow(t, svc, sid)
	if v2.Revision != res.View.Revision || v2.Coins.Collected != 1 || coopPlayer(v2, 1).Score != 50 {
		t.Fatalf("snapshot does not reflect the command: %+v vs %+v", v2, res.View)
	}
	// The snapshot result is an inline object with the view key.
	resp := do(t, svc, coopSnapshotWire(7, sid))
	if !bytesContains(resp.Result, `"view":{`) {
		t.Fatalf("snapshot result shape: %s", resp.Result)
	}
}
