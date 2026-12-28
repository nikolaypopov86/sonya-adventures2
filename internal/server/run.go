package server

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"sync"
	"time"

	"github.com/nikolaypopov86/sonya-adventures2/internal/protocol"
)

const (
	defaultTickInterval = time.Second / 60
	// maxTickerElapsed caps the real elapsed time handed to the service in
	// one ticker wakeup (the session clamps to rules.MaxFrameTime as well).
	maxTickerElapsed = 250 * time.Millisecond
)

type readResult struct {
	line []byte
	err  error
}

// Run reads requests from in, writes responses to out, ticks the active
// session timer and logs diagnostics to errOut (never to out). It returns nil
// on EOF of in or when ctx is cancelled, and stops its ticker goroutine
// before returning. A read or write error is returned; logs go to errOut.
func Run(ctx context.Context, in io.Reader, out io.Writer, errOut io.Writer, opts Options) error {
	if in == nil {
		return errors.New("server: nil input reader")
	}
	if out == nil {
		return errors.New("server: nil output writer")
	}
	if errOut == nil {
		errOut = io.Discard
	}
	if ctx == nil {
		ctx = context.Background()
	}

	svc := New(opts)
	fmt.Fprintf(errOut, "sonya-server %s: protocol %d, content format %d\n", opts.Version, protocol.Version, protocol.ContentFormat)

	// Ticker: measures real elapsed time and advances the active session.
	tickerCtx, cancelTicker := context.WithCancel(ctx)
	var tickerWG sync.WaitGroup
	interval := opts.TickInterval
	if interval <= 0 {
		interval = defaultTickInterval
	}
	tickerWG.Add(1)
	go func() {
		defer tickerWG.Done()
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		last := time.Now()
		for {
			select {
			case <-tickerCtx.Done():
				return
			case <-ticker.C:
				// Measure at wakeup, not from the tick timestamp: if the
				// goroutine was delayed, the real gap must still be counted.
				now := time.Now()
				elapsed := now.Sub(last)
				last = now
				if elapsed <= 0 {
					continue
				}
				if elapsed > maxTickerElapsed {
					elapsed = maxTickerElapsed
				}
				svc.Tick(elapsed)
			}
		}
	}()
	stopTicker := func() {
		cancelTicker()
		tickerWG.Wait()
	}
	defer stopTicker()

	malformed := 0
	defer func() {
		if malformed > 0 {
			fmt.Fprintf(errOut, "sonya-server: %d malformed request line(s)\n", malformed)
		}
	}()

	// Reader goroutine: bufio.Reader.ReadBytes handles arbitrarily long lines.
	// The channel is unbuffered, so request processing stays ordered.
	lines := make(chan readResult)
	readerDone := make(chan struct{})
	go func() {
		defer close(readerDone)
		reader := bufio.NewReader(in)
		for {
			line, err := reader.ReadBytes('\n')
			if len(line) > 0 {
				select {
				case lines <- readResult{line: line}:
				case <-tickerCtx.Done():
					return
				}
			}
			if err != nil {
				select {
				case lines <- readResult{err: err}:
				case <-tickerCtx.Done():
				}
				return
			}
		}
	}()

	for {
		select {
		case <-tickerCtx.Done():
			// ctx cancelled (SIGINT/SIGTERM in main): graceful exit. The reader
			// goroutine is released by the cancelled tickerCtx unless it is
			// blocked in a Read call, which only process exit resolves.
			return nil
		case rr := <-lines:
			if rr.line == nil {
				// The reader finished: EOF or a read error. It closes
				// readerDone right after sending this message.
				<-readerDone
				if errors.Is(rr.err, io.EOF) {
					return nil
				}
				return fmt.Errorf("server: read request: %w", rr.err)
			}
			trimmed := bytes.TrimRight(rr.line, "\r\n")
			if len(bytes.TrimSpace(trimmed)) == 0 {
				continue // blank line
			}
			if !json.Valid(trimmed) {
				malformed++
			}
			resp := svc.HandleLine(trimmed)
			if _, werr := out.Write(append(resp, '\n')); werr != nil {
				return fmt.Errorf("server: write response: %w", werr)
			}
		}
	}
}
