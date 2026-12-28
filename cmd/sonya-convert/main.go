// Command sonya-convert converts the Tiled content snapshot in content-src
// into the Godot content format and the Go embedded manifest/gameplay JSON.
package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/nikolaypopov86/sonya-adventures2/internal/content"
)

const modulePath = "github.com/nikolaypopov86/sonya-adventures2"

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

func run(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("sonya-convert", flag.ContinueOnError)
	fs.SetOutput(stderr)
	fs.Usage = func() {
		fmt.Fprintln(stderr, "usage: sonya-convert [flags]")
		fmt.Fprintln(stderr, "Relative paths are resolved against the module root (the directory containing go.mod).")
		fs.PrintDefaults()
	}
	src := fs.String("src", "content-src", "content source directory (snapshot of the upstream data/)")
	out := fs.String("out", "godot", "Godot project root; receives content/ and assets/")
	goOut := fs.String("go-out", "internal/content/embedded", "directory for the go:embed manifest.json and gameplay.json")
	check := fs.Bool("check", false, "verify outputs and source.lock byte-for-byte without writing")
	writeLock := fs.Bool("write-lock", false, "rewrite source.lock from the actual files in -src")
	syncSource := fs.String("sync-source", "", "upstream data/ directory to copy allowed files from into -src (also rewrites source.lock)")
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return 0
		}
		return 2
	}
	if fs.NArg() > 0 {
		fmt.Fprintf(stderr, "sonya-convert: unexpected arguments: %s\n", strings.Join(fs.Args(), " "))
		return 2
	}
	if *check && (*writeLock || *syncSource != "") {
		fmt.Fprintln(stderr, "sonya-convert: -check cannot be combined with -write-lock or -sync-source (check performs no writes)")
		return 2
	}

	root := findRepoRoot()
	resolve := func(path string) string {
		if path == "" || filepath.IsAbs(path) || root == "" {
			return path
		}
		return filepath.Join(root, path)
	}
	srcDir := resolve(*src)
	outDir := resolve(*out)
	goOutDir := resolve(*goOut)

	wroteLock := false
	if *syncSource != "" {
		dataDir := resolve(*syncSource)
		meta, err := content.SyncSource(dataDir, srcDir)
		if err != nil {
			fmt.Fprintf(stderr, "sonya-convert: sync source: %v\n", err)
			return 1
		}
		lock, err := content.BuildLock(srcDir, meta)
		if err != nil {
			fmt.Fprintf(stderr, "sonya-convert: %v\n", err)
			return 1
		}
		if err := content.WriteLock(srcDir, lock); err != nil {
			fmt.Fprintf(stderr, "sonya-convert: %v\n", err)
			return 1
		}
		wroteLock = true
		fmt.Fprintf(stdout, "sonya-convert: synced %d files from %s into %s\n", len(lock.Files), dataDir, srcDir)
	}
	if *writeLock && !wroteLock {
		meta := content.DefaultLockSource
		if existing, err := content.ReadLock(srcDir); err == nil {
			meta = existing.Source
		}
		lock, err := content.BuildLock(srcDir, meta)
		if err != nil {
			fmt.Fprintf(stderr, "sonya-convert: %v\n", err)
			return 1
		}
		if err := content.WriteLock(srcDir, lock); err != nil {
			fmt.Fprintf(stderr, "sonya-convert: %v\n", err)
			return 1
		}
		wroteLock = true
		fmt.Fprintf(stdout, "sonya-convert: wrote source.lock (%d files)\n", len(lock.Files))
	}

	lock, err := content.VerifyLock(srcDir)
	if err != nil {
		fmt.Fprintf(stderr, "sonya-convert: %v\n", err)
		return 1
	}
	output, err := content.BuildOutputs(srcDir, lock.Source)
	if err != nil {
		fmt.Fprintf(stderr, "sonya-convert: %v\n", err)
		return 1
	}

	if *check {
		diffs := content.CheckOutputs(outDir, goOutDir, output)
		if len(diffs) > 0 {
			fmt.Fprintf(stderr, "sonya-convert: content check failed with %d difference(s):\n", len(diffs))
			for _, diff := range diffs {
				fmt.Fprintf(stderr, "  %s\n", diff)
			}
			return 1
		}
		fmt.Fprintf(stdout, "sonya-convert: check OK (%d levels, %d layer PNGs, %d minimaps, %d assets)\n",
			len(output.Levels), len(output.Layers), len(output.Minimaps), len(output.Assets))
		return 0
	}

	if err := content.WriteOutputs(outDir, goOutDir, output); err != nil {
		fmt.Fprintf(stderr, "sonya-convert: %v\n", err)
		return 1
	}
	fmt.Fprintf(stdout, "sonya-convert: wrote %d levels, %d layer PNGs, %d minimaps, %d assets to %s; embedded JSON to %s\n",
		len(output.Levels), len(output.Layers), len(output.Minimaps), len(output.Assets), outDir, goOutDir)
	return 0
}

// findRepoRoot locates the module root by walking up from the current
// directory, then from the executable's directory, looking for our go.mod.
func findRepoRoot() string {
	if root, ok := findRepoRootFrom("."); ok {
		return root
	}
	if exe, err := os.Executable(); err == nil {
		if root, ok := findRepoRootFrom(filepath.Dir(exe)); ok {
			return root
		}
	}
	return ""
}

func findRepoRootFrom(start string) (string, bool) {
	dir, err := filepath.Abs(start)
	if err != nil {
		return "", false
	}
	for {
		if data, err := os.ReadFile(filepath.Join(dir, "go.mod")); err == nil {
			for _, line := range strings.Split(string(data), "\n") {
				line = strings.TrimSpace(line)
				if strings.HasPrefix(line, "module ") &&
					strings.TrimSpace(strings.TrimPrefix(line, "module ")) == modulePath {
					return dir, true
				}
			}
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return "", false
		}
		dir = parent
	}
}
