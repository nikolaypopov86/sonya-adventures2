// Package data holds the platform-independent logic of the Sonya Adventures
// uninstall helper: where the bootstrap file lives, how it is parsed, which
// data directories are safe to delete and how the deletion is performed.
//
// The package never deletes anything by default. Callers must ask for deletion
// explicitly by calling DeleteData; keeping user data is implemented by simply
// not calling it.
package data

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path"
	"runtime"
	"strings"
)

const (
	// SchemaVersion is the only bootstrap schema version this uninstaller knows.
	SchemaVersion = 1

	// MarkerFile must exist inside a data directory before it is deleted.
	MarkerFile = ".sonya-data.json"

	// BootstrapOverrideEnv moves only the bootstrap file (development/tests).
	BootstrapOverrideEnv = "SONYA_BOOTSTRAP_PATH"
)

var (
	// ErrUnsupportedSchema is returned for a bootstrap with another schema_version.
	ErrUnsupportedSchema = errors.New("unsupported bootstrap schema_version")
	// ErrNoDataDir is returned when the bootstrap has no data_dir.
	ErrNoDataDir = errors.New("bootstrap has no data_dir")
	// ErrRelativePath is returned when data_dir is empty or not absolute.
	ErrRelativePath = errors.New("data directory path is not absolute")
	// ErrForbiddenPath is returned for roots, the home directory, system
	// directories and other locations that must never be deleted.
	ErrForbiddenPath = errors.New("data directory path is forbidden")
	// ErrMissingMarker is returned when MarkerFile is absent from the data dir.
	ErrMissingMarker = errors.New("data directory marker is missing")
	// ErrOutsideAllowedRoot is returned by SafeRemoveAll when the target is not
	// strictly inside the allowed root.
	ErrOutsideAllowedRoot = errors.New("refusing to remove a path outside the allowed root")
)

// Bootstrap is the on-disk format shared with godot/app/data_dir_store.gd:
//
//	{"schema_version": 1, "data_dir": "/absolute/path/to/data"}
type Bootstrap struct {
	SchemaVersion int    `json:"schema_version"`
	DataDir       string `json:"data_dir"`
}

// Env describes the platform the uninstaller acts for. The zero value stands
// for the host: runtime.GOOS, os.Getenv and the real user home directory.
// Tests fill the fields explicitly to exercise every platform rule on any host.
type Env struct {
	// GOOS is the target operating system ("windows", "darwin", "linux", ...).
	GOOS string
	// Getenv reads environment variables; nil means os.Getenv.
	Getenv func(string) string
	// Home is the user's home directory; empty means derive it from the OS.
	Home string
}

// HostEnv returns the environment of the running process.
func HostEnv() Env {
	return Env{GOOS: runtime.GOOS}
}

func (e Env) goos() string {
	if e.GOOS != "" {
		return e.GOOS
	}
	return runtime.GOOS
}

func (e Env) withDefaults() Env {
	if e.GOOS == "" {
		e.GOOS = runtime.GOOS
	}
	if e.Getenv == nil {
		e.Getenv = os.Getenv
	}
	return e
}

func (e Env) getenv(key string) string {
	if e.Getenv != nil {
		return e.Getenv(key)
	}
	return os.Getenv(key)
}

// homeDir resolves the user's home directory. Windows uses USERPROFILE (the
// same value os.UserHomeDir returns there) so the pure path rules do not depend
// on the host.
func (e Env) homeDir() (string, error) {
	if e.Home != "" {
		return e.Home, nil
	}
	if e.goos() == "windows" {
		if h := e.getenv("USERPROFILE"); h != "" {
			return h, nil
		}
		return "", errors.New("cannot determine home directory: USERPROFILE is not set")
	}
	h, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return h, nil
}

// ResolveBootstrapPath returns the bootstrap location using exactly the same
// rules as the game:
//
//	SONYA_BOOTSTRAP_PATH (exact path) has priority;
//	Windows: %APPDATA%\SonyaAdventures\bootstrap.json
//	macOS:   ~/Library/Application Support/SonyaAdventures/bootstrap.json
//	Linux:   ${XDG_CONFIG_HOME:-~/.config}/sonya-adventures/bootstrap.json
func ResolveBootstrapPath(env Env) (string, error) {
	if override := strings.TrimSpace(env.getenv(BootstrapOverrideEnv)); override != "" {
		return override, nil
	}

	switch env.goos() {
	case "windows":
		appdata := strings.TrimSpace(env.getenv("APPDATA"))
		if appdata == "" {
			return "", errors.New("bootstrap path: APPDATA is not set")
		}
		return joinWindows(appdata, "SonyaAdventures", "bootstrap.json"), nil

	case "darwin":
		home, err := env.homeDir()
		if err != nil {
			return "", fmt.Errorf("bootstrap path: %w", err)
		}
		if home == "" {
			return "", errors.New("bootstrap path: home directory is unknown")
		}
		return path.Join(home, "Library", "Application Support", "SonyaAdventures", "bootstrap.json"), nil

	default:
		base := strings.TrimSpace(env.getenv("XDG_CONFIG_HOME"))
		if base == "" {
			home, err := env.homeDir()
			if err != nil {
				return "", fmt.Errorf("bootstrap path: %w", err)
			}
			if home == "" {
				return "", errors.New("bootstrap path: neither XDG_CONFIG_HOME nor the home directory is known")
			}
			base = path.Join(home, ".config")
		}
		return path.Join(base, "sonya-adventures", "bootstrap.json"), nil
	}
}

// joinWindows joins a Windows path using backslashes regardless of the host OS
// the uninstaller or its tests run on.
func joinWindows(base string, elems ...string) string {
	base = strings.TrimRight(base, `\/`)
	if base == "" {
		return strings.Join(elems, `\`)
	}
	return base + `\` + strings.Join(elems, `\`)
}

// ReadBootstrap reads and structurally validates a bootstrap file. It checks
// the schema version and that data_dir is present; the data directory path
// itself is validated separately by ValidateDataDir because that depends on
// the platform and its environment.
func ReadBootstrap(file string) (Bootstrap, error) {
	raw, err := os.ReadFile(file)
	if err != nil {
		return Bootstrap{}, fmt.Errorf("read bootstrap %q: %w", file, err)
	}
	// Tolerate a UTF-8 BOM; Godot does not write one, but editors can add it.
	raw = bytes.TrimPrefix(raw, []byte{0xEF, 0xBB, 0xBF})

	var b Bootstrap
	if err := json.Unmarshal(raw, &b); err != nil {
		return Bootstrap{}, fmt.Errorf("parse bootstrap %q: %w", file, err)
	}
	if b.SchemaVersion != SchemaVersion {
		return Bootstrap{}, fmt.Errorf("bootstrap %q: %w: got %d, want %d", file, ErrUnsupportedSchema, b.SchemaVersion, SchemaVersion)
	}
	if strings.TrimSpace(b.DataDir) == "" {
		return Bootstrap{}, fmt.Errorf("bootstrap %q: %w", file, ErrNoDataDir)
	}
	return b, nil
}
