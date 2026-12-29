package protocol

import (
	"encoding/json"
	"reflect"
	"testing"
)

func TestVersionConstants(t *testing.T) {
	if Version != 2 {
		t.Fatalf("Version = %d, want 2", Version)
	}
	if ContentFormat != 1 {
		t.Fatalf("ContentFormat = %d, want 1", ContentFormat)
	}
}

func TestErrorCodeConstantsMatchTheWireContract(t *testing.T) {
	cases := []struct {
		name string
		got  string
		want string
	}{
		{"bad_request", CodeBadRequest, "bad_request"},
		{"version_unsupported", CodeVersionUnsupported, "version_unsupported"},
		{"unknown_method", CodeUnknownMethod, "unknown_method"},
		{"unknown_command", CodeUnknownCommand, "unknown_command"},
		{"invalid_params", CodeInvalidParams, "invalid_params"},
		{"invalid_state", CodeInvalidState, "invalid_state"},
		{"session_not_found", CodeSessionNotFound, "session_not_found"},
		{"seq_out_of_order", CodeSeqOutOfOrder, "seq_out_of_order"},
		{"queue_overflow", CodeQueueOverflow, "queue_overflow"},
		{"internal", CodeInternal, "internal"},
	}
	seen := make(map[string]bool, len(cases))
	for _, tc := range cases {
		if tc.got != tc.want {
			t.Errorf("%s = %q, want %q", tc.name, tc.got, tc.want)
		}
		if seen[tc.got] {
			t.Errorf("duplicate error code %q", tc.got)
		}
		seen[tc.got] = true
	}
}

func TestMethodConstantsAndHelloList(t *testing.T) {
	want := []string{
		"hello",
		"ping",
		"session.create",
		"session.command",
		"session.snapshot",
		"session.close",
		"coop.create",
		"coop.command",
		"coop.snapshot",
	}
	if !reflect.DeepEqual(Methods, want) {
		t.Fatalf("Methods = %v, want %v", Methods, want)
	}
	pairs := []struct{ got, want string }{
		{MethodHello, "hello"},
		{MethodPing, "ping"},
		{MethodSessionCreate, "session.create"},
		{MethodSessionCommand, "session.command"},
		{MethodSessionSnapshot, "session.snapshot"},
		{MethodSessionClose, "session.close"},
		{MethodCoopCreate, "coop.create"},
		{MethodCoopCommand, "coop.command"},
		{MethodCoopSnapshot, "coop.snapshot"},
	}
	for _, p := range pairs {
		if p.got != p.want {
			t.Errorf("method constant = %q, want %q", p.got, p.want)
		}
	}
	// Every method constant appears exactly once in the hello list.
	seen := make(map[string]int)
	for _, m := range Methods {
		seen[m]++
	}
	for _, p := range pairs {
		if seen[p.got] != 1 {
			t.Errorf("method %q appears %d times in Methods", p.got, seen[p.got])
		}
	}
}

func TestCommandConstants(t *testing.T) {
	cases := []struct{ name, got, want string }{
		{"level.ready", CommandLevelReady, "level.ready"},
		{"pause", CommandPause, "pause"},
		{"resume", CommandResume, "resume"},
		{"set_timer_enabled", CommandSetTimerEnabled, "set_timer_enabled"},
		{"pickups", CommandPickups, "pickups"},
		{"player.fell", CommandPlayerFell, "player.fell"},
		{"exit.reached", CommandExitReached, "exit.reached"},
		{"player.left", CommandPlayerLeft, "player.left"},
	}
	for _, tc := range cases {
		if tc.got != tc.want {
			t.Errorf("%s command = %q, want %q", tc.name, tc.got, tc.want)
		}
	}
}

func TestRequestEnvelopeJSON(t *testing.T) {
	req := Request{
		V:      2,
		ID:     123,
		Method: MethodSessionCommand,
		Params: json.RawMessage(`{"session_id":"run-1","seq":7,"command":{"type":"pickups","coins":2}}`),
	}
	raw, err := json.Marshal(req)
	if err != nil {
		t.Fatalf("json.Marshal(Request) error = %v", err)
	}
	want := `{"v":2,"id":123,"method":"session.command","params":{"session_id":"run-1","seq":7,"command":{"type":"pickups","coins":2}}}`
	if string(raw) != want {
		t.Fatalf("Request JSON = %s, want %s", raw, want)
	}
	// params is omitted when empty.
	raw, err = json.Marshal(Request{V: 2, ID: 1, Method: MethodPing})
	if err != nil {
		t.Fatalf("json.Marshal(Request) error = %v", err)
	}
	if string(raw) != `{"v":2,"id":1,"method":"ping"}` {
		t.Fatalf("Request without params JSON = %s", raw)
	}
}

func TestResponseEnvelopeJSON(t *testing.T) {
	cases := []struct {
		name string
		resp Response
		want string
	}{
		{
			name: "success with result object",
			resp: Response{ID: 1, OK: true, Result: struct {
				Pong bool `json:"pong"`
			}{Pong: true}},
			want: `{"id":1,"ok":true,"result":{"pong":true}}`,
		},
		{
			name: "success with raw result object",
			resp: Response{ID: 2, OK: true, Result: json.RawMessage(`{"view":{"status":"running"},"events":[]}`)},
			want: `{"id":2,"ok":true,"result":{"view":{"status":"running"},"events":[]}}`,
		},
		{
			name: "error",
			resp: Response{ID: 3, OK: false, Error: &ErrorBody{Code: CodeInvalidState, Message: "nope"}},
			want: `{"id":3,"ok":false,"error":{"code":"invalid_state","message":"nope"}}`,
		},
		{
			name: "replayed error",
			resp: Response{ID: 4, OK: false, Error: &ErrorBody{Code: CodeSeqOutOfOrder, Message: "old", Replayed: true}},
			want: `{"id":4,"ok":false,"error":{"code":"seq_out_of_order","message":"old","replayed":true}}`,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			raw, err := json.Marshal(tc.resp)
			if err != nil {
				t.Fatalf("json.Marshal(Response) error = %v", err)
			}
			var gotValue, wantValue any
			if err := json.Unmarshal(raw, &gotValue); err != nil {
				t.Fatalf("response is not valid JSON: %v (%s)", err, raw)
			}
			if err := json.Unmarshal([]byte(tc.want), &wantValue); err != nil {
				t.Fatalf("bad want JSON: %v", err)
			}
			if !reflect.DeepEqual(gotValue, wantValue) {
				t.Fatalf("Response JSON = %s, want %s", raw, tc.want)
			}
		})
	}
}
