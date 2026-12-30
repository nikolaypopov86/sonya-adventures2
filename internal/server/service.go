// Package server implements the JSON Lines sidecar service: one active game
// session (solo or cooperative), the command seq cache, snapshots and the
// stdin/stdout loop with its real-time ticker.
package server

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"strconv"
	"sync"
	"time"

	"github.com/nikolaypopov86/sonya-adventures2/internal/game"
	"github.com/nikolaypopov86/sonya-adventures2/internal/protocol"
)

// Options configures a Service or a Run.
type Options struct {
	Manifest     game.Manifest
	Rules        game.Rules
	Version      string        // e.g. "0.7.0", reported by hello
	TickInterval time.Duration // 0 -> time.Second/60
	// ContentFingerprint and AppBuildID are reported by hello (v2). The host
	// compares them with its own build info before allowing LAN play.
	ContentFingerprint string
	AppBuildID         string
}

// Service processes protocol requests. It is safe for concurrent use.
type Service struct {
	mu     sync.Mutex
	opts   Options
	next   int // last allocated session number (run-<next>)
	active *activeSession
}

// activeSession is the single session currently served plus its seq cache.
// Exactly one of solo and coop is set.
type activeSession struct {
	solo    *game.Session
	coop    *game.CoopSession
	lastSeq int64
	cache   map[int64]cachedResponse
}

// sessionID returns the id of whichever session is active ("" when none).
func (a *activeSession) sessionID() string {
	if a == nil {
		return ""
	}
	if a.solo != nil {
		return a.solo.ID()
	}
	if a.coop != nil {
		return a.coop.ID()
	}
	return ""
}

// cachedResponse is either a successful command result or an error, exactly
// as it was first produced for a seq. The replayed* variants add the
// "replayed": true marker without re-executing anything.
type cachedResponse struct {
	ok      bool
	code    string
	message string
	result  json.RawMessage
	replay  json.RawMessage
}

// New creates a Service with no active session.
func New(opts Options) *Service {
	return &Service{opts: opts}
}

// Tick advances the active session timer by real elapsed time. Called by the
// ticker goroutine (or by tests); a no-op when there is no active session.
func (s *Service) Tick(elapsed time.Duration) {
	if elapsed <= 0 {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.active == nil {
		return
	}
	if s.active.solo != nil {
		s.active.solo.Tick(elapsed.Seconds())
	}
	if s.active.coop != nil {
		s.active.coop.Tick(elapsed.Seconds())
	}
}

// HandleLine processes exactly one request line (without the trailing
// newline) and returns one response line (without the trailing newline). It
// never panics on malformed input and is safe for concurrent use.
func (s *Service) HandleLine(line []byte) []byte {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.handleLine(line)
}

func (s *Service) handleLine(line []byte) []byte {
	raw := bytes.TrimSpace(line)
	if len(raw) == 0 {
		return failure(0, protocol.CodeBadRequest, "empty request")
	}
	if raw[0] != '{' {
		return failure(0, protocol.CodeBadRequest, "request must be a JSON object")
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(raw, &fields); err != nil {
		return failure(0, protocol.CodeBadRequest, "malformed JSON: "+err.Error())
	}

	// id is echoed whenever it is a JSON integer, even when it is not
	// positive; otherwise the response uses 0.
	echoID := int64(0)
	idVal, idOK := int64(0), false
	if idRaw, present := fields["id"]; present {
		if v, ok := decodeInt(idRaw); ok {
			idVal, idOK, echoID = v, true, v
		}
	}

	vRaw, present := fields["v"]
	if !present {
		return failure(echoID, protocol.CodeVersionUnsupported, fmt.Sprintf("protocol version must be %d", protocol.Version))
	}
	if v, ok := decodeInt(vRaw); !ok || v != protocol.Version {
		return failure(echoID, protocol.CodeVersionUnsupported, fmt.Sprintf("protocol version must be %d", protocol.Version))
	}
	if !idOK || idVal <= 0 {
		return failure(echoID, protocol.CodeBadRequest, "id must be a positive integer")
	}
	id := idVal

	methodRaw, present := fields["method"]
	if !present {
		return failure(id, protocol.CodeBadRequest, "method is required")
	}
	method, ok := decodeString(methodRaw)
	if !ok || method == "" {
		return failure(id, protocol.CodeBadRequest, "method must be a non-empty string")
	}
	params := fields["params"]

	switch method {
	case protocol.MethodHello:
		return s.handleHello(id, params)
	case protocol.MethodPing:
		return s.handlePing(id, params)
	case protocol.MethodSessionCreate:
		return s.handleCreate(id, params)
	case protocol.MethodSessionCommand:
		return s.handleCommand(id, params)
	case protocol.MethodSessionSnapshot:
		return s.handleSnapshot(id, params)
	case protocol.MethodSessionClose:
		return s.handleClose(id, params)
	case protocol.MethodCoopCreate:
		return s.handleCoopCreate(id, params)
	case protocol.MethodCoopCommand:
		return s.handleCoopCommand(id, params)
	case protocol.MethodCoopSnapshot:
		return s.handleCoopSnapshot(id, params)
	default:
		return failure(id, protocol.CodeUnknownMethod, fmt.Sprintf("unknown method %q", method))
	}
}

type helloResult struct {
	Protocol           int      `json:"protocol"`
	ServerVersion      string   `json:"server_version"`
	Methods            []string `json:"methods"`
	ContentFormat      int      `json:"content_format"`
	ContentFingerprint string   `json:"content_fingerprint"`
	AppBuildID         string   `json:"app_build_id"`
}

type pingResult struct {
	Pong bool `json:"pong"`
}

type createResult struct {
	SessionID string       `json:"session_id"`
	View      game.View    `json:"view"`
	Events    []game.Event `json:"events"`
}

type coopCreateResult struct {
	SessionID string        `json:"session_id"`
	View      game.CoopView `json:"view"`
	Events    []game.Event  `json:"events"`
}

type snapshotResult struct {
	View game.View `json:"view"`
}

type coopSnapshotResult struct {
	View game.CoopView `json:"view"`
}

type closeResult struct {
	Closed bool `json:"closed"`
}

func (s *Service) handleHello(id int64, params json.RawMessage) []byte {
	if _, ok := paramsObject(params); !ok {
		return failure(id, protocol.CodeInvalidParams, "params must be an object")
	}
	methods := append([]string(nil), protocol.Methods...)
	return okResponse(id, helloResult{
		Protocol:           protocol.Version,
		ServerVersion:      s.opts.Version,
		Methods:            methods,
		ContentFormat:      protocol.ContentFormat,
		ContentFingerprint: s.opts.ContentFingerprint,
		AppBuildID:         s.opts.AppBuildID,
	})
}

func (s *Service) handlePing(id int64, params json.RawMessage) []byte {
	if _, ok := paramsObject(params); !ok {
		return failure(id, protocol.CodeInvalidParams, "params must be an object")
	}
	return okResponse(id, pingResult{Pong: true})
}

func (s *Service) handleCreate(id int64, params json.RawMessage) []byte {
	p, ok := paramsObject(params)
	if !ok {
		return failure(id, protocol.CodeInvalidParams, "params must be an object")
	}
	timerEnabled := false
	if raw, present := p["timer_enabled"]; present {
		v, ok := decodeBool(raw)
		if !ok {
			return failure(id, protocol.CodeInvalidParams, "timer_enabled must be a boolean")
		}
		timerEnabled = v
	}
	checkpointLevel, checkpointScore, checkpointLives := 0, 0, 0
	hasCheckpoint := false
	if raw, present := p["checkpoint"]; present {
		obj, ok := paramsObject(raw)
		if !ok {
			return failure(id, protocol.CodeInvalidParams, "checkpoint must be an object")
		}
		levelRaw, levelPresent := obj["level"]
		scoreRaw, scorePresent := obj["score"]
		livesRaw, livesPresent := obj["lives"]
		if !levelPresent || !scorePresent || !livesPresent {
			return failure(id, protocol.CodeInvalidParams, "checkpoint requires level, score and lives")
		}
		level, ok := decodeInt(levelRaw)
		if !ok || int64(int(level)) != level {
			return failure(id, protocol.CodeInvalidParams, "checkpoint.level must be an integer")
		}
		score, ok := decodeInt(scoreRaw)
		if !ok || int64(int(score)) != score {
			return failure(id, protocol.CodeInvalidParams, "checkpoint.score must be an integer")
		}
		lives, ok := decodeInt(livesRaw)
		if !ok || int64(int(lives)) != lives {
			return failure(id, protocol.CodeInvalidParams, "checkpoint.lives must be an integer")
		}
		if level <= 0 {
			return failure(id, protocol.CodeInvalidParams, "checkpoint.level must be positive")
		}
		if score < 0 {
			return failure(id, protocol.CodeInvalidParams, "checkpoint.score must be non-negative")
		}
		if lives < 1 || (s.opts.Rules.MaxLives > 0 && lives > int64(s.opts.Rules.MaxLives)) {
			return failure(id, protocol.CodeInvalidParams, "checkpoint.lives is outside 1..max_lives")
		}
		if s.opts.Manifest != nil {
			if _, ok := s.opts.Manifest.Level(int(level)); !ok {
				return failure(id, protocol.CodeInvalidParams, "checkpoint.level is not present in the manifest")
			}
		}
		checkpointLevel = int(level)
		checkpointScore = int(score)
		checkpointLives = int(lives)
		hasCheckpoint = true
	}
	number := s.next + 1
	var session *game.Session
	var err error
	if hasCheckpoint {
		session, err = game.NewSessionAt(
			fmt.Sprintf("run-%d", number), s.opts.Manifest, s.opts.Rules, timerEnabled,
			checkpointLevel, checkpointScore, checkpointLives,
		)
	} else {
		session, err = game.NewSession(fmt.Sprintf("run-%d", number), s.opts.Manifest, s.opts.Rules, timerEnabled)
	}
	if err != nil {
		// The request parameters are fine; the server configuration (manifest
		// or rules) is unusable, which is an internal error.
		return failure(id, protocol.CodeInternal, "cannot create session: "+err.Error())
	}
	s.next = number
	s.active = &activeSession{
		solo:  session,
		cache: make(map[int64]cachedResponse),
	}
	return okResponse(id, createResult{
		SessionID: session.ID(),
		View:      session.View(),
		Events:    []game.Event{},
	})
}

func (s *Service) handleCommand(id int64, params json.RawMessage) []byte {
	p, ok := paramsObject(params)
	if !ok {
		return failure(id, protocol.CodeInvalidParams, "params must be an object")
	}
	sidRaw, present := p["session_id"]
	if !present {
		return failure(id, protocol.CodeInvalidParams, "session_id is required")
	}
	sid, ok := decodeString(sidRaw)
	if !ok {
		return failure(id, protocol.CodeInvalidParams, "session_id must be a string")
	}
	act := s.active
	if act == nil || act.solo == nil || act.solo.ID() != sid {
		return failure(id, protocol.CodeSessionNotFound, fmt.Sprintf("unknown session %q", sid))
	}
	seqRaw, present := p["seq"]
	if !present {
		return failure(id, protocol.CodeInvalidParams, "seq is required")
	}
	seq, ok := decodeInt(seqRaw)
	if !ok || seq <= 0 {
		return failure(id, protocol.CodeInvalidParams, "seq must be a positive integer")
	}
	if cached, known := act.cache[seq]; known {
		return replayResponse(id, cached)
	}
	if seq <= act.lastSeq {
		return failure(id, protocol.CodeSeqOutOfOrder,
			fmt.Sprintf("seq %d is not after last_seq %d and was not cached", seq, act.lastSeq))
	}
	// A new seq is consumed even when its command is malformed or rejected:
	// the error is cached so that a replay gets the same answer.
	act.lastSeq = seq
	result, err := executeCommand(act.solo, p["command"])
	if err != nil {
		code, message := describeError(err)
		act.cache[seq] = cachedResponse{ok: false, code: code, message: message}
		return failure(id, code, message)
	}
	raw, merr := json.Marshal(result)
	if merr != nil {
		code := protocol.CodeInternal
		message := "failed to encode command result: " + merr.Error()
		act.cache[seq] = cachedResponse{ok: false, code: code, message: message}
		return failure(id, code, message)
	}
	act.cache[seq] = newCachedSuccess(raw)
	// Wrap in json.RawMessage: a bare []byte held in an any would be encoded
	// as a base64 JSON string instead of the result object.
	return okResponse(id, json.RawMessage(raw))
}

func (s *Service) handleSnapshot(id int64, params json.RawMessage) []byte {
	act, code, message := s.sessionFromParams(params)
	if code != "" {
		return failure(id, code, message)
	}
	return okResponse(id, snapshotResult{View: act.solo.View()})
}

func (s *Service) handleClose(id int64, params json.RawMessage) []byte {
	p, ok := paramsObject(params)
	if !ok {
		return failure(id, protocol.CodeInvalidParams, "params must be an object")
	}
	raw, present := p["session_id"]
	if !present {
		return failure(id, protocol.CodeInvalidParams, "session_id is required")
	}
	sid, ok := decodeString(raw)
	if !ok {
		return failure(id, protocol.CodeInvalidParams, "session_id must be a string")
	}
	if s.active == nil || s.active.sessionID() != sid || s.active.sessionID() == "" {
		return failure(id, protocol.CodeSessionNotFound, fmt.Sprintf("unknown session %q", sid))
	}
	s.active = nil
	return okResponse(id, closeResult{Closed: true})
}

// coopSessionFromParams parses {"session_id": "..."} and checks it against
// the active cooperative session.
func (s *Service) coopSessionFromParams(params json.RawMessage) (*activeSession, string, string) {
	p, ok := paramsObject(params)
	if !ok {
		return nil, protocol.CodeInvalidParams, "params must be an object"
	}
	raw, present := p["session_id"]
	if !present {
		return nil, protocol.CodeInvalidParams, "session_id is required"
	}
	sid, ok := decodeString(raw)
	if !ok {
		return nil, protocol.CodeInvalidParams, "session_id must be a string"
	}
	if s.active == nil || s.active.coop == nil || s.active.coop.ID() != sid {
		return nil, protocol.CodeSessionNotFound, fmt.Sprintf("unknown session %q", sid)
	}
	return s.active, "", ""
}

// handleCoopCreate starts a cooperative session on level 1 with a fresh
// roster. Like session.create it replaces any currently active session.
func (s *Service) handleCoopCreate(id int64, params json.RawMessage) []byte {
	p, ok := paramsObject(params)
	if !ok {
		return failure(id, protocol.CodeInvalidParams, "params must be an object")
	}
	timerEnabled := false
	if raw, present := p["timer_enabled"]; present {
		v, ok := decodeBool(raw)
		if !ok {
			return failure(id, protocol.CodeInvalidParams, "timer_enabled must be a boolean")
		}
		timerEnabled = v
	}
	rawIDs, present := p["player_ids"]
	if !present {
		return failure(id, protocol.CodeInvalidParams, "player_ids is required")
	}
	trimmedIDs := bytes.TrimSpace(rawIDs)
	if len(trimmedIDs) == 0 || trimmedIDs[0] != '[' {
		return failure(id, protocol.CodeInvalidParams, "player_ids must be an array")
	}
	var items []json.RawMessage
	if err := json.Unmarshal(trimmedIDs, &items); err != nil {
		return failure(id, protocol.CodeInvalidParams, "player_ids must be an array of integers")
	}
	if len(items) == 0 || len(items) > game.MaxCoopPlayers {
		return failure(id, protocol.CodeInvalidParams,
			fmt.Sprintf("player_ids must contain between 1 and %d players", game.MaxCoopPlayers))
	}
	ids := make([]int, 0, len(items))
	seen := make(map[int]bool, len(items))
	for _, raw := range items {
		v, ok := decodeInt(raw)
		if !ok || v < 1 || v > int64(game.MaxCoopPlayers) {
			return failure(id, protocol.CodeInvalidParams,
				fmt.Sprintf("player_ids must contain integers in 1..%d", game.MaxCoopPlayers))
		}
		if seen[int(v)] {
			return failure(id, protocol.CodeInvalidParams, fmt.Sprintf("player_ids contains duplicate %d", v))
		}
		seen[int(v)] = true
		ids = append(ids, int(v))
	}
	if !seen[1] {
		return failure(id, protocol.CodeInvalidParams, "player_ids must include the host (player 1)")
	}
	number := s.next + 1
	coop, err := game.NewCoopSession(fmt.Sprintf("coop-%d", number), s.opts.Manifest, s.opts.Rules, timerEnabled, ids)
	if err != nil {
		return failure(id, protocol.CodeInternal, "cannot create cooperative session: "+err.Error())
	}
	s.next = number
	s.active = &activeSession{
		coop:  coop,
		cache: make(map[int64]cachedResponse),
	}
	return okResponse(id, coopCreateResult{
		SessionID: coop.ID(),
		View:      coop.View(),
		Events:    []game.Event{},
	})
}

// handleCoopCommand applies one cooperative command through the same seq
// cache as solo commands: replays are idempotent and never re-execute.
func (s *Service) handleCoopCommand(id int64, params json.RawMessage) []byte {
	p, ok := paramsObject(params)
	if !ok {
		return failure(id, protocol.CodeInvalidParams, "params must be an object")
	}
	sidRaw, present := p["session_id"]
	if !present {
		return failure(id, protocol.CodeInvalidParams, "session_id is required")
	}
	sid, ok := decodeString(sidRaw)
	if !ok {
		return failure(id, protocol.CodeInvalidParams, "session_id must be a string")
	}
	act := s.active
	if act == nil || act.coop == nil || act.coop.ID() != sid {
		return failure(id, protocol.CodeSessionNotFound, fmt.Sprintf("unknown session %q", sid))
	}
	seqRaw, present := p["seq"]
	if !present {
		return failure(id, protocol.CodeInvalidParams, "seq is required")
	}
	seq, ok := decodeInt(seqRaw)
	if !ok || seq <= 0 {
		return failure(id, protocol.CodeInvalidParams, "seq must be a positive integer")
	}
	if cached, known := act.cache[seq]; known {
		return replayResponse(id, cached)
	}
	if seq <= act.lastSeq {
		return failure(id, protocol.CodeSeqOutOfOrder,
			fmt.Sprintf("seq %d is not after last_seq %d and was not cached", seq, act.lastSeq))
	}
	act.lastSeq = seq
	result, err := executeCoopCommand(act.coop, p["command"])
	if err != nil {
		code, message := describeError(err)
		act.cache[seq] = cachedResponse{ok: false, code: code, message: message}
		return failure(id, code, message)
	}
	raw, merr := json.Marshal(result)
	if merr != nil {
		code := protocol.CodeInternal
		message := "failed to encode command result: " + merr.Error()
		act.cache[seq] = cachedResponse{ok: false, code: code, message: message}
		return failure(id, code, message)
	}
	act.cache[seq] = newCachedSuccess(raw)
	return okResponse(id, json.RawMessage(raw))
}

// handleCoopSnapshot returns the current CoopView without mutating anything.
func (s *Service) handleCoopSnapshot(id int64, params json.RawMessage) []byte {
	act, code, message := s.coopSessionFromParams(params)
	if code != "" {
		return failure(id, code, message)
	}
	return okResponse(id, coopSnapshotResult{View: act.coop.View()})
}

// decodePlayerID reads the mandatory player field of a cooperative command.
func decodePlayerID(cmd map[string]json.RawMessage) (int, error) {
	raw, present := cmd["player"]
	if !present {
		return 0, paramError("command.player is required")
	}
	v, ok := decodeInt(raw)
	if !ok || v <= 0 || v > int64(math.MaxInt) {
		return 0, paramError("command.player must be a positive integer")
	}
	return int(v), nil
}

// executeCoopCommand decodes one cooperative command and runs it against the
// session. All validation happens before the domain call mutates anything.
func executeCoopCommand(coop *game.CoopSession, raw json.RawMessage) (game.CoopResult, error) {
	cmd, ok := paramsObject(raw)
	if !ok {
		return game.CoopResult{}, paramError("command must be an object")
	}
	typeRaw, present := cmd["type"]
	if !present {
		return game.CoopResult{}, paramError("command.type is required")
	}
	commandType, ok := decodeString(typeRaw)
	if !ok || commandType == "" {
		return game.CoopResult{}, paramError("command.type must be a non-empty string")
	}
	switch commandType {
	case protocol.CommandLevelReady:
		return coop.LevelReady()
	case protocol.CommandPause:
		return coop.Pause()
	case protocol.CommandResume:
		return coop.Resume()
	case protocol.CommandPickups:
		player, err := decodePlayerID(cmd)
		if err != nil {
			return game.CoopResult{}, err
		}
		pickups, err := decodePickups(cmd)
		if err != nil {
			return game.CoopResult{}, err
		}
		return coop.Pickups(player, pickups)
	case protocol.CommandPlayerFell:
		player, err := decodePlayerID(cmd)
		if err != nil {
			return game.CoopResult{}, err
		}
		return coop.PlayerFell(player)
	case protocol.CommandExitReached:
		player, err := decodePlayerID(cmd)
		if err != nil {
			return game.CoopResult{}, err
		}
		return coop.ExitReached(player)
	case protocol.CommandPlayerLeft:
		player, err := decodePlayerID(cmd)
		if err != nil {
			return game.CoopResult{}, err
		}
		return coop.PlayerLeft(player)
	default:
		return game.CoopResult{}, &commandError{code: protocol.CodeUnknownCommand, message: fmt.Sprintf("unknown command %q", commandType)}
	}
}

// sessionFromParams parses {"session_id": "..."} and checks it against the
// active session. A non-empty code means failure.
func (s *Service) sessionFromParams(params json.RawMessage) (act *activeSession, code string, message string) {
	p, ok := paramsObject(params)
	if !ok {
		return nil, protocol.CodeInvalidParams, "params must be an object"
	}
	raw, present := p["session_id"]
	if !present {
		return nil, protocol.CodeInvalidParams, "session_id is required"
	}
	sid, ok := decodeString(raw)
	if !ok {
		return nil, protocol.CodeInvalidParams, "session_id must be a string"
	}
	if s.active == nil || s.active.solo == nil || s.active.solo.ID() != sid {
		return nil, protocol.CodeSessionNotFound, fmt.Sprintf("unknown session %q", sid)
	}
	return s.active, "", ""
}

// executeCommand decodes one command object and runs it against the session.
func executeCommand(sess *game.Session, raw json.RawMessage) (game.Result, error) {
	cmd, ok := paramsObject(raw)
	if !ok {
		return game.Result{}, paramError("command must be an object")
	}
	typeRaw, present := cmd["type"]
	if !present {
		return game.Result{}, paramError("command.type is required")
	}
	commandType, ok := decodeString(typeRaw)
	if !ok || commandType == "" {
		return game.Result{}, paramError("command.type must be a non-empty string")
	}
	switch commandType {
	case protocol.CommandLevelReady:
		return sess.LevelReady()
	case protocol.CommandPause:
		return sess.Pause()
	case protocol.CommandResume:
		return sess.Resume()
	case protocol.CommandSetTimerEnabled:
		rawEnabled, present := cmd["enabled"]
		if !present {
			return game.Result{}, paramError("command.enabled is required")
		}
		enabled, ok := decodeBool(rawEnabled)
		if !ok {
			return game.Result{}, paramError("command.enabled must be a boolean")
		}
		return sess.SetTimerEnabled(enabled)
	case protocol.CommandPickups:
		pickups, err := decodePickups(cmd)
		if err != nil {
			return game.Result{}, err
		}
		return sess.Pickups(pickups)
	case protocol.CommandPlayerFell:
		return sess.PlayerFell()
	case protocol.CommandExitReached:
		return sess.ExitReached()
	default:
		return game.Result{}, &commandError{code: protocol.CodeUnknownCommand, message: fmt.Sprintf("unknown command %q", commandType)}
	}
}

func decodePickups(cmd map[string]json.RawMessage) (game.Pickups, error) {
	var p game.Pickups
	fields := []struct {
		name string
		dst  *int
	}{
		{"coins", &p.Coins},
		{"fruits", &p.Fruits},
		{"hearts", &p.Hearts},
	}
	for _, f := range fields {
		raw, present := cmd[f.name]
		if !present {
			continue
		}
		v, ok := decodeInt(raw)
		if !ok || v < 0 || v > int64(math.MaxInt) {
			return game.Pickups{}, paramError("command.%s must be a non-negative integer", f.name)
		}
		*f.dst = int(v)
	}
	return p, nil
}

// commandError carries a protocol error code for errors raised while
// decoding or executing a command (as opposed to game rule errors).
type commandError struct {
	code    string
	message string
}

func (e *commandError) Error() string { return e.message }

func paramError(format string, args ...any) error {
	return &commandError{code: protocol.CodeInvalidParams, message: fmt.Sprintf(format, args...)}
}

// describeError maps an execution error to a protocol error code and message.
func describeError(err error) (code, message string) {
	var ce *commandError
	if errors.As(err, &ce) {
		return ce.code, ce.message
	}
	switch {
	case errors.Is(err, game.ErrInvalidState):
		return protocol.CodeInvalidState, err.Error()
	case errors.Is(err, game.ErrInvalidParams):
		return protocol.CodeInvalidParams, err.Error()
	default:
		return protocol.CodeInternal, err.Error()
	}
}

// --- response encoding -----------------------------------------------------

func okResponse(id int64, result any) []byte {
	return encodeResponse(protocol.Response{ID: id, OK: true, Result: result})
}

func failure(id int64, code, message string) []byte {
	return encodeResponse(protocol.Response{ID: id, OK: false, Error: &protocol.ErrorBody{Code: code, Message: message}})
}

func encodeResponse(resp protocol.Response) []byte {
	out, err := json.Marshal(resp)
	if err != nil {
		// Our response types are plain data, so this should be unreachable.
		return []byte(`{"id":0,"ok":false,"error":{"code":"internal","message":"failed to encode response"}}`)
	}
	return out
}

func replayResponse(id int64, cached cachedResponse) []byte {
	if cached.ok {
		if len(cached.replay) == 0 {
			return okResponse(id, cached.result)
		}
		return okResponse(id, cached.replay)
	}
	return encodeResponse(protocol.Response{
		ID: id,
		OK: false,
		Error: &protocol.ErrorBody{
			Code:     cached.code,
			Message:  cached.message,
			Replayed: true,
		},
	})
}

// newCachedSuccess stores a successful result twice: as produced and with
// the "replayed": true marker merged into the result object.
func newCachedSuccess(result json.RawMessage) cachedResponse {
	replay := withReplayedMarker(result)
	return cachedResponse{ok: true, result: result, replay: replay}
}

func withReplayedMarker(result json.RawMessage) json.RawMessage {
	var obj map[string]json.RawMessage
	if err := json.Unmarshal(result, &obj); err != nil || obj == nil {
		return result
	}
	obj["replayed"] = json.RawMessage("true")
	out, err := json.Marshal(obj)
	if err != nil {
		return result
	}
	return out
}

// --- strict JSON field decoding --------------------------------------------

// decodeInt accepts only a plain JSON integer token (no fraction, exponent,
// string, null or overflow) so huge or mistyped values become invalid_params.
func decodeInt(raw json.RawMessage) (int64, bool) {
	s := bytes.TrimSpace(raw)
	if len(s) == 0 {
		return 0, false
	}
	for i, c := range s {
		if i == 0 && c == '-' {
			if len(s) == 1 {
				return 0, false
			}
			continue
		}
		if c < '0' || c > '9' {
			return 0, false
		}
	}
	v, err := strconv.ParseInt(string(s), 10, 64)
	if err != nil {
		return 0, false
	}
	return v, true
}

func decodeBool(raw json.RawMessage) (bool, bool) {
	switch string(bytes.TrimSpace(raw)) {
	case "true":
		return true, true
	case "false":
		return false, true
	default:
		return false, false
	}
}

func decodeString(raw json.RawMessage) (string, bool) {
	s := bytes.TrimSpace(raw)
	if len(s) == 0 || s[0] != '"' {
		return "", false
	}
	var out string
	if err := json.Unmarshal(s, &out); err != nil {
		return "", false
	}
	return out, true
}

// paramsObject treats an absent or null params value as an empty object. A
// present non-object value is rejected.
func paramsObject(raw json.RawMessage) (map[string]json.RawMessage, bool) {
	s := bytes.TrimSpace(raw)
	if len(s) == 0 || bytes.Equal(s, []byte("null")) {
		return map[string]json.RawMessage{}, true
	}
	if s[0] != '{' {
		return nil, false
	}
	var obj map[string]json.RawMessage
	if err := json.Unmarshal(s, &obj); err != nil {
		return nil, false
	}
	if obj == nil {
		obj = map[string]json.RawMessage{}
	}
	return obj, true
}
