// Command sonya-server is the Go sidecar of Sonya Adventures. It speaks the
// JSON Lines protocol (v2, see docs/protocol.md) on stdin/stdout; diagnostics
// go to stderr. The same protocol serves the solo session.* methods and the
// cooperative coop.* methods used by the LAN host.
package main

import (
	"context"
	"fmt"
	"os"
	"os/signal"
	"syscall"

	"github.com/nikolaypopov86/sonya-adventures2/internal/buildinfo"
	"github.com/nikolaypopov86/sonya-adventures2/internal/content"
	"github.com/nikolaypopov86/sonya-adventures2/internal/server"
)

// version is reported by the hello method; override with
// -ldflags "-X main.version=...".
var version = buildinfo.AppVersion

func main() {
	manifest, err := content.EmbeddedManifest()
	if err != nil {
		fmt.Fprintf(os.Stderr, "sonya-server: load embedded manifest: %v\n", err)
		os.Exit(1)
	}
	rules, err := content.EmbeddedRules()
	if err != nil {
		fmt.Fprintf(os.Stderr, "sonya-server: load embedded rules: %v\n", err)
		os.Exit(1)
	}
	build, err := content.EmbeddedBuildInfo()
	if err != nil {
		fmt.Fprintf(os.Stderr, "sonya-server: load embedded build info: %v\n", err)
		os.Exit(1)
	}

	// SIGINT/SIGTERM cancel the context; Run then stops its ticker and
	// returns nil, giving a clean zero exit.
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	opts := server.Options{
		Manifest:           manifest,
		Rules:              rules,
		Version:            version,
		ContentFingerprint: build.ContentFingerprint,
		AppBuildID:         build.AppBuildID,
	}
	if err := server.Run(ctx, os.Stdin, os.Stdout, os.Stderr, opts); err != nil {
		fmt.Fprintf(os.Stderr, "sonya-server: %v\n", err)
		stop()
		os.Exit(1)
	}
}
