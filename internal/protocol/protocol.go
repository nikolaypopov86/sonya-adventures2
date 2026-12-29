// Package protocol defines the fixed JSON Lines wire contract between the Go
// sidecar and its client. It only holds constants and envelope/error types; it
// must not import internal/server.
//
// Version 2 added the cooperative (LAN) rules methods coop.create,
// coop.command and coop.snapshot and the compatibility fields of hello.
// Version 3 adds the optional session.create checkpoint used to load solo
// saves at the start of a level. Solo methods keep their names; the sidecar
// is shipped together with its Godot client, so other versions are rejected.
package protocol

import (
	"encoding/json"

	"github.com/nikolaypopov86/sonya-adventures2/internal/buildinfo"
)

const (
	// Version is the protocol version carried in the "v" field.
	Version = buildinfo.ProtocolVersion
	// ContentFormat is the content format version reported by hello.
	ContentFormat = 1
)

// Error codes of the protocol.
const (
	CodeBadRequest         = "bad_request"
	CodeVersionUnsupported = "version_unsupported"
	CodeUnknownMethod      = "unknown_method"
	CodeUnknownCommand     = "unknown_command"
	CodeInvalidParams      = "invalid_params"
	CodeInvalidState       = "invalid_state"
	CodeSessionNotFound    = "session_not_found"
	CodeSeqOutOfOrder      = "seq_out_of_order"
	CodeQueueOverflow      = "queue_overflow"
	CodeInternal           = "internal"
)

// Request methods.
const (
	MethodHello           = "hello"
	MethodPing            = "ping"
	MethodSessionCreate   = "session.create"
	MethodSessionCommand  = "session.command"
	MethodSessionSnapshot = "session.snapshot"
	MethodSessionClose    = "session.close"
	MethodCoopCreate      = "coop.create"
	MethodCoopCommand     = "coop.command"
	MethodCoopSnapshot    = "coop.snapshot"
)

// Methods is the complete, ordered list reported by hello.
var Methods = []string{
	MethodHello,
	MethodPing,
	MethodSessionCreate,
	MethodSessionCommand,
	MethodSessionSnapshot,
	MethodSessionClose,
	MethodCoopCreate,
	MethodCoopCommand,
	MethodCoopSnapshot,
}

// Command types accepted inside session.command.
const (
	CommandLevelReady      = "level.ready"
	CommandPause           = "pause"
	CommandResume          = "resume"
	CommandSetTimerEnabled = "set_timer_enabled"
	CommandPickups         = "pickups"
	CommandPlayerFell      = "player.fell"
	CommandExitReached     = "exit.reached"
	// CommandPlayerLeft is cooperative only: a guest disconnected. It is
	// accepted in running, paused and waiting_level.
	CommandPlayerLeft = "player.left"
)

// Request is a protocol request envelope. params is optional.
type Request struct {
	V      int             `json:"v"`
	ID     int64           `json:"id"`
	Method string          `json:"method"`
	Params json.RawMessage `json:"params,omitempty"`
}

// ErrorBody is the error object of an error response. Replayed is only set
// when a cached error is returned again for a repeated seq.
type ErrorBody struct {
	Code     string `json:"code"`
	Message  string `json:"message"`
	Replayed bool   `json:"replayed,omitempty"`
}

// Response is the protocol response envelope. Result is present on success,
// Error on failure.
type Response struct {
	ID     int64      `json:"id"`
	OK     bool       `json:"ok"`
	Result any        `json:"result,omitempty"`
	Error  *ErrorBody `json:"error,omitempty"`
}
