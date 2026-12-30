package data

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func envWith(goos string, home string, vars map[string]string) Env {
	return Env{
		GOOS: goos,
		Home: home,
		Getenv: func(key string) string {
			return vars[key]
		},
	}
}

func winVars() map[string]string {
	return map[string]string{
		"APPDATA":           `C:\Users\anna\AppData\Roaming`,
		"LOCALAPPDATA":      `C:\Users\anna\AppData\Local`,
		"USERPROFILE":       `C:\Users\anna`,
		"SystemDrive":       `C:`,
		"SystemRoot":        `C:\Windows`,
		"windir":            `C:\Windows`,
		"ProgramFiles":      `C:\Program Files`,
		"ProgramFiles(x86)": `C:\Program Files (x86)`,
		"ProgramW6432":      `C:\Program Files`,
		"ProgramData":       `C:\ProgramData`,
	}
}

func TestResolveBootstrapPath(t *testing.T) {
	tests := []struct {
		name    string
		env     Env
		want    string
		wantErr bool
	}{
		{
			name: "windows",
			env:  envWith("windows", "", winVars()),
			want: `C:\Users\anna\AppData\Roaming\SonyaAdventures\bootstrap.json`,
		},
		{
			name: "windows trailing separator in APPDATA",
			env: envWith("windows", "", map[string]string{
				"APPDATA": `C:\Users\anna\AppData\Roaming\`,
			}),
			want: `C:\Users\anna\AppData\Roaming\SonyaAdventures\bootstrap.json`,
		},
		{
			name:    "windows without APPDATA",
			env:     envWith("windows", "", map[string]string{}),
			wantErr: true,
		},
		{
			name: "linux with XDG_CONFIG_HOME",
			env: envWith("linux", "/home/anna", map[string]string{
				"XDG_CONFIG_HOME": "/xdg/config",
			}),
			want: "/xdg/config/sonya-adventures/bootstrap.json",
		},
		{
			name: "linux default",
			env:  envWith("linux", "/home/anna", map[string]string{}),
			want: "/home/anna/.config/sonya-adventures/bootstrap.json",
		},
		{
			name: "macOS",
			env:  envWith("darwin", "/Users/anna", map[string]string{}),
			want: "/Users/anna/Library/Application Support/SonyaAdventures/bootstrap.json",
		},
		{
			name: "override wins on windows",
			env: envWith("windows", "", map[string]string{
				"APPDATA":              `C:\Users\anna\AppData\Roaming`,
				"SONYA_BOOTSTRAP_PATH": `D:\custom\bootstrap.json`,
			}),
			want: `D:\custom\bootstrap.json`,
		},
		{
			name: "override wins on linux",
			env: envWith("linux", "/home/anna", map[string]string{
				"SONYA_BOOTSTRAP_PATH": "/custom/bootstrap.json",
			}),
			want: "/custom/bootstrap.json",
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got, err := ResolveBootstrapPath(tc.env)
			if tc.wantErr {
				if err == nil {
					t.Fatalf("expected an error, got %q", got)
				}
				return
			}
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if got != tc.want {
				t.Fatalf("ResolveBootstrapPath() = %q, want %q", got, tc.want)
			}
		})
	}
}

func TestReadBootstrap(t *testing.T) {
	valid := `{"schema_version": 1, "data_dir": "/tmp/sonya data", "future_field": true}`
	tests := []struct {
		name    string
		content []byte
		wantErr error
	}{
		{name: "valid", content: []byte(valid)},
		{name: "valid with BOM", content: append([]byte{0xEF, 0xBB, 0xBF}, []byte(valid)...)},
		{name: "invalid JSON", content: []byte(`{"schema_version": 1,`)},
		{name: "empty file", content: nil},
		{name: "unsupported schema", content: []byte(`{"schema_version": 2, "data_dir": "/tmp/x"}`), wantErr: ErrUnsupportedSchema},
		{name: "missing schema", content: []byte(`{"data_dir": "/tmp/x"}`), wantErr: ErrUnsupportedSchema},
		{name: "missing data_dir", content: []byte(`{"schema_version": 1}`), wantErr: ErrNoDataDir},
		{name: "blank data_dir", content: []byte(`{"schema_version": 1, "data_dir": "   "}`), wantErr: ErrNoDataDir},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			file := filepath.Join(t.TempDir(), "bootstrap.json")
			if err := os.WriteFile(file, tc.content, 0o600); err != nil {
				t.Fatal(err)
			}
			got, err := ReadBootstrap(file)
			if tc.wantErr != nil {
				if !errors.Is(err, tc.wantErr) {
					t.Fatalf("ReadBootstrap() error = %v, want errors.Is(_, %v)", err, tc.wantErr)
				}
				return
			}
			if tc.name == "invalid JSON" || tc.name == "empty file" {
				if err == nil {
					t.Fatal("expected a JSON error")
				}
				return
			}
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if got.SchemaVersion != 1 || got.DataDir != "/tmp/sonya data" {
				t.Fatalf("unexpected bootstrap: %+v", got)
			}
		})
	}
}

func TestReadBootstrapMissingFile(t *testing.T) {
	_, err := ReadBootstrap(filepath.Join(t.TempDir(), "nope.json"))
	if !errors.Is(err, fs.ErrNotExist) {
		t.Fatalf("expected fs.ErrNotExist, got %v", err)
	}
}

func TestValidateDataDirWindows(t *testing.T) {
	env := envWith("windows", `C:\Users\anna`, winVars())
	tests := []struct {
		dir     string
		wantErr error
	}{
		{dir: `C:\Users\anna\AppData\Roaming\Godot\app_userdata\Соня`},
		{dir: `C:\Users\anna\AppData\Local\Programs\Sonya Adventures\data`},
		{dir: `C:\Users\anna\Documents\SonyaData`},
		{dir: `C:\Users\anna\AppData\Local\Temp\Test123\001\data`},
		{dir: `D:\Games\SonyaData`},
		{dir: `\\server\share\sonya-data`},
		{dir: `c:/users/anna/appdata/roaming/godot/app_userdata/sonya`},
		{dir: `C:\Users\anna\AppData\Roaming\SonyaAdventures\`},

		{dir: `C:\`, wantErr: ErrForbiddenPath},
		{dir: `c:/`, wantErr: ErrForbiddenPath},
		{dir: `D:\`, wantErr: ErrForbiddenPath},
		{dir: `C:`, wantErr: ErrRelativePath},
		{dir: `C:data`, wantErr: ErrRelativePath},
		{dir: `\Windows`, wantErr: ErrRelativePath},
		{dir: `data`, wantErr: ErrRelativePath},
		{dir: `..\data`, wantErr: ErrRelativePath},
		{dir: ``, wantErr: ErrRelativePath},
		{dir: `   `, wantErr: ErrRelativePath},
		{dir: `\\server\share`, wantErr: ErrForbiddenPath},
		{dir: `C:\Windows`, wantErr: ErrForbiddenPath},
		{dir: `C:\Windows\Temp\sonya`, wantErr: ErrForbiddenPath},
		{dir: `c:\windows\System32\x`, wantErr: ErrForbiddenPath},
		{dir: `C:\Program Files`, wantErr: ErrForbiddenPath},
		{dir: `C:\Program Files\Sonya Adventures`, wantErr: ErrForbiddenPath},
		{dir: `C:\Program Files (x86)\Sonya Adventures`, wantErr: ErrForbiddenPath},
		{dir: `C:\ProgramData\Sonya`, wantErr: ErrForbiddenPath},
		{dir: `C:\Users`, wantErr: ErrForbiddenPath},
		{dir: `C:\Users\anna`, wantErr: ErrForbiddenPath},
		{dir: `C:\Users\anna\`, wantErr: ErrForbiddenPath},
		{dir: `C:\Users\anna\AppData`, wantErr: ErrForbiddenPath},
		{dir: `C:\Users\anna\AppData\Local`, wantErr: ErrForbiddenPath},
		{dir: `C:\Users\anna\AppData\Roaming`, wantErr: ErrForbiddenPath},
		{dir: `C:\Users\anna\Documents`, wantErr: ErrForbiddenPath},
		{dir: `C:\Users\anna\Downloads`, wantErr: ErrForbiddenPath},
		{dir: `C:\Users\anna\Desktop`, wantErr: ErrForbiddenPath},
		{dir: `\\?\C:\Users\anna\AppData\Roaming\Sonya`, wantErr: ErrForbiddenPath},
		{dir: `\\.\C:\Users\anna\AppData\Roaming\Sonya`, wantErr: ErrForbiddenPath},
		{dir: "C:\\Users\\anna\\x\x00y", wantErr: ErrForbiddenPath},
	}
	for _, tc := range tests {
		err := ValidateDataDir(tc.dir, env)
		if tc.wantErr == nil {
			if err != nil {
				t.Errorf("ValidateDataDir(%q) unexpected error: %v", tc.dir, err)
			}
			continue
		}
		if !errors.Is(err, tc.wantErr) {
			t.Errorf("ValidateDataDir(%q) error = %v, want errors.Is(_, %v)", tc.dir, err, tc.wantErr)
		}
	}
}

func TestValidateDataDirWindowsHomeFromEnvironment(t *testing.T) {
	// Env.Home is empty: USERPROFILE is used, as on a real Windows host.
	env := envWith("windows", "", winVars())
	if err := ValidateDataDir(`C:\Users\anna`, env); !errors.Is(err, ErrForbiddenPath) {
		t.Fatalf("home directory must be rejected, got %v", err)
	}
	if err := ValidateDataDir(`C:\Users\anna\Documents\SonyaData`, env); err != nil {
		t.Fatalf("a subdirectory of Documents is allowed: %v", err)
	}
}

func TestValidateDataDirLinux(t *testing.T) {
	env := envWith("linux", "/home/anna", map[string]string{})
	tests := []struct {
		dir     string
		wantErr error
	}{
		{dir: "/home/anna/.local/share/godot/app_userdata/Соня"},
		{dir: "/home/anna/.config/sonya-adventures"},
		{dir: "/home/anna/Documents/SonyaData"},
		{dir: "/home/anna/Downloads/sonya"},
		{dir: "/home/anna2/data"},
		{dir: "/tmp/TestX/001/data"},
		{dir: "/var/tmp/TestX/data"},
		{dir: "/var/folders/ab/T"},
		{dir: "/data/sonya"},

		{dir: "/", wantErr: ErrForbiddenPath},
		{dir: "//", wantErr: ErrForbiddenPath},
		{dir: "/etc", wantErr: ErrForbiddenPath},
		{dir: "/etc/sonya", wantErr: ErrForbiddenPath},
		{dir: "/usr", wantErr: ErrForbiddenPath},
		{dir: "/usr/local/share/sonya", wantErr: ErrForbiddenPath},
		{dir: "/bin/sonya", wantErr: ErrForbiddenPath},
		{dir: "/opt/sonya-adventures", wantErr: ErrForbiddenPath},
		{dir: "/proc/self/x", wantErr: ErrForbiddenPath},
		{dir: "/root/data", wantErr: ErrForbiddenPath},
		{dir: "/home", wantErr: ErrForbiddenPath},
		{dir: "/home/anna", wantErr: ErrForbiddenPath},
		{dir: "/home/anna/", wantErr: ErrForbiddenPath},
		{dir: "/home/anna/Documents", wantErr: ErrForbiddenPath},
		{dir: "/home/anna/Downloads", wantErr: ErrForbiddenPath},
		{dir: "/home/anna/Desktop", wantErr: ErrForbiddenPath},
		{dir: "/home/anna/.config", wantErr: ErrForbiddenPath},
		{dir: "/home/anna/.ssh", wantErr: ErrForbiddenPath},
		{dir: "/tmp", wantErr: ErrForbiddenPath},
		{dir: "/var", wantErr: ErrForbiddenPath},
		{dir: "/var/lib/sonya", wantErr: ErrForbiddenPath},
		{dir: "/var/log", wantErr: ErrForbiddenPath},
		{dir: "/var/log/sonya", wantErr: ErrForbiddenPath},
		{dir: "/srv/sonya-data", wantErr: ErrForbiddenPath},
		{dir: "/snap/sonya", wantErr: ErrForbiddenPath},
		{dir: "/mnt", wantErr: ErrForbiddenPath},
		{dir: "/media", wantErr: ErrForbiddenPath},
		{dir: "home/anna/data", wantErr: ErrRelativePath},
		{dir: "~/.local/share/sonya", wantErr: ErrRelativePath},
		{dir: ".", wantErr: ErrRelativePath},
		{dir: "", wantErr: ErrRelativePath},
	}
	for _, tc := range tests {
		err := ValidateDataDir(tc.dir, env)
		if tc.wantErr == nil {
			if err != nil {
				t.Errorf("ValidateDataDir(%q) unexpected error: %v", tc.dir, err)
			}
			continue
		}
		if !errors.Is(err, tc.wantErr) {
			t.Errorf("ValidateDataDir(%q) error = %v, want errors.Is(_, %v)", tc.dir, err, tc.wantErr)
		}
	}
}

func TestValidateDataDirMacOS(t *testing.T) {
	env := envWith("darwin", "/Users/anna", map[string]string{})
	tests := []struct {
		dir     string
		wantErr error
	}{
		{dir: "/Users/anna/Library/Application Support/Godot/app_userdata/Соня"},
		{dir: "/Users/anna/Library/Application Support/SonyaAdventures/data"},
		{dir: "/Users/anna/Library/SonyaData"},
		{dir: "/Users/anna/Documents/SonyaData"},
		{dir: "/tmp/TestX/001/data"},
		{dir: "/private/tmp/TestX/data"},
		{dir: "/var/folders/ab/TestX/data"},
		{dir: "/Volumes/External/SonyaData"},
		{dir: "/Users/anna2/data"},

		{dir: "/", wantErr: ErrForbiddenPath},
		{dir: "/System", wantErr: ErrForbiddenPath},
		{dir: "/System/Library/x", wantErr: ErrForbiddenPath},
		{dir: "/Library", wantErr: ErrForbiddenPath},
		{dir: "/Library/Application Support/x", wantErr: ErrForbiddenPath},
		{dir: "/Applications", wantErr: ErrForbiddenPath},
		{dir: "/Applications/Sonya Adventures.app", wantErr: ErrForbiddenPath},
		{dir: "/usr/local/share/sonya", wantErr: ErrForbiddenPath},
		{dir: "/etc/sonya", wantErr: ErrForbiddenPath},
		{dir: "/private/etc/hosts", wantErr: ErrForbiddenPath},
		{dir: "/private/var/db/sonya", wantErr: ErrForbiddenPath},
		{dir: "/private/var/root/sonya", wantErr: ErrForbiddenPath},
		{dir: "/Users", wantErr: ErrForbiddenPath},
		{dir: "/Users/anna", wantErr: ErrForbiddenPath},
		{dir: "/Users/anna/Desktop", wantErr: ErrForbiddenPath},
		{dir: "/Users/anna/Documents", wantErr: ErrForbiddenPath},
		{dir: "/Users/anna/Downloads", wantErr: ErrForbiddenPath},
		{dir: "/Users/anna/.config", wantErr: ErrForbiddenPath},
		{dir: "/tmp", wantErr: ErrForbiddenPath},
		{dir: "/private/tmp", wantErr: ErrForbiddenPath},
		{dir: "/private", wantErr: ErrForbiddenPath},
		{dir: "/var", wantErr: ErrForbiddenPath},
		{dir: "/Volumes", wantErr: ErrForbiddenPath},
		{dir: "/home", wantErr: ErrForbiddenPath},
		{dir: "Users/anna/data", wantErr: ErrRelativePath},
	}
	for _, tc := range tests {
		err := ValidateDataDir(tc.dir, env)
		if tc.wantErr == nil {
			if err != nil {
				t.Errorf("ValidateDataDir(%q) unexpected error: %v", tc.dir, err)
			}
			continue
		}
		if !errors.Is(err, tc.wantErr) {
			t.Errorf("ValidateDataDir(%q) error = %v, want errors.Is(_, %v)", tc.dir, err, tc.wantErr)
		}
	}
}

func TestHasMarker(t *testing.T) {
	dir := t.TempDir()
	ok, err := HasMarker(dir)
	if err != nil || ok {
		t.Fatalf("empty dir: HasMarker() = %v, %v; want false, nil", ok, err)
	}
	if err := os.WriteFile(filepath.Join(dir, MarkerFile), []byte(`{"schema_version":1}`), 0o600); err != nil {
		t.Fatal(err)
	}
	ok, err = HasMarker(dir)
	if err != nil || !ok {
		t.Fatalf("with marker: HasMarker() = %v, %v; want true, nil", ok, err)
	}
	// A directory with the marker's name is not a marker.
	dir2 := t.TempDir()
	if err := os.Mkdir(filepath.Join(dir2, MarkerFile), 0o700); err != nil {
		t.Fatal(err)
	}
	if ok, err := HasMarker(dir2); err == nil || ok {
		t.Fatalf("marker directory: HasMarker() = %v, %v; want false and an error", ok, err)
	}
	// A missing directory has no marker and is not an error.
	if ok, err := HasMarker(filepath.Join(dir, "missing")); err != nil || ok {
		t.Fatalf("missing dir: HasMarker() = %v, %v; want false, nil", ok, err)
	}
}

func TestSafeRemoveAll(t *testing.T) {
	root := t.TempDir()
	nested := filepath.Join(root, "a", "b")
	if err := os.MkdirAll(nested, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(nested, "file"), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}

	// The root itself is never removed.
	if err := SafeRemoveAll(root, root); !errors.Is(err, ErrOutsideAllowedRoot) {
		t.Fatalf("removing the root itself must fail, got %v", err)
	}
	if _, err := os.Stat(root); err != nil {
		t.Fatalf("root must still exist: %v", err)
	}

	// A sibling sharing the name prefix is outside.
	parent := filepath.Dir(root)
	sibling, err := os.MkdirTemp(parent, filepath.Base(root)+"-evil-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(sibling) })
	victim := filepath.Join(sibling, "victim")
	if err := os.WriteFile(victim, []byte("keep"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := SafeRemoveAll(root, sibling); !errors.Is(err, ErrOutsideAllowedRoot) {
		t.Fatalf("sibling root must be refused, got %v", err)
	}
	if err := SafeRemoveAll(root, victim); !errors.Is(err, ErrOutsideAllowedRoot) {
		t.Fatalf("sibling file must be refused, got %v", err)
	}
	if _, err := os.Stat(victim); err != nil {
		t.Fatalf("victim must still exist: %v", err)
	}

	// A ".." escape is outside.
	escape := filepath.Join(root, "..", filepath.Base(sibling), "victim")
	if err := SafeRemoveAll(root, escape); !errors.Is(err, ErrOutsideAllowedRoot) {
		t.Fatalf(".. escape must be refused, got %v", err)
	}
	if _, err := os.Stat(victim); err != nil {
		t.Fatalf("victim must still exist after ..: %v", err)
	}

	// A symlinked parent that leaves the root is outside.
	link := filepath.Join(root, "escape-link")
	if err := os.Symlink(sibling, link); err == nil {
		if err := SafeRemoveAll(root, filepath.Join(link, "victim")); !errors.Is(err, ErrOutsideAllowedRoot) {
			t.Fatalf("symlink escape must be refused, got %v", err)
		}
		if _, err := os.Stat(victim); err != nil {
			t.Fatalf("victim must survive symlink escape: %v", err)
		}
		if err := os.Remove(link); err != nil {
			t.Fatal(err)
		}
	}

	// A symlink at the target itself is removed, its destination is not.
	outsideDir := filepath.Join(sibling, "outside-dir")
	if err := os.Mkdir(outsideDir, 0o700); err != nil {
		t.Fatal(err)
	}
	keepFile := filepath.Join(outsideDir, "keep")
	if err := os.WriteFile(keepFile, []byte("keep"), 0o600); err != nil {
		t.Fatal(err)
	}
	targetLink := filepath.Join(root, "data-link")
	if err := os.Symlink(outsideDir, targetLink); err == nil {
		if err := SafeRemoveAll(root, targetLink); err != nil {
			t.Fatalf("removing a symlink inside the root should succeed: %v", err)
		}
		if _, err := os.Lstat(targetLink); !errors.Is(err, fs.ErrNotExist) {
			t.Fatalf("symlink should be gone: %v", err)
		}
		if _, err := os.Stat(keepFile); err != nil {
			t.Fatalf("symlink destination must survive: %v", err)
		}
	}

	// The normal path removes the subtree, keeps the root, and is idempotent.
	if err := SafeRemoveAll(root, filepath.Join(root, "a")); err != nil {
		t.Fatalf("normal removal failed: %v", err)
	}
	if _, err := os.Stat(filepath.Join(root, "a")); !errors.Is(err, fs.ErrNotExist) {
		t.Fatalf("a should be gone: %v", err)
	}
	if _, err := os.Stat(root); err != nil {
		t.Fatalf("root must remain: %v", err)
	}
	if err := SafeRemoveAll(root, filepath.Join(root, "a")); err != nil {
		t.Fatalf("second removal should be a no-op: %v", err)
	}
	if err := SafeRemoveAll("", root); err == nil {
		t.Fatal("empty allowed root must fail")
	}
	if err := SafeRemoveAll(root, ""); err == nil {
		t.Fatal("empty target must fail")
	}
}

// hostEnvForTests builds an environment for the host with a home directory
// that is not the user's real home, so a validation bug can never reach it.
func hostEnvForTests(t *testing.T, home string) Env {
	t.Helper()
	return Env{GOOS: runtime.GOOS, Home: home}
}

func writeBootstrap(t *testing.T, path string, b Bootstrap) {
	t.Helper()
	raw, err := json.Marshal(b)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, raw, 0o600); err != nil {
		t.Fatal(err)
	}
}

// writeDataDir creates a data directory with the marker plus saves/ and
// settings.json and returns its path.
func writeDataDir(t *testing.T, dir string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Join(dir, "saves"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "saves", "slot1.json"), []byte(`{"level":7}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "settings.json"), []byte(`{"volume":0.5}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, MarkerFile), []byte(`{"schema_version":1}`), 0o600); err != nil {
		t.Fatal(err)
	}
}

func exists(t *testing.T, path string) bool {
	t.Helper()
	_, err := os.Lstat(path)
	if err == nil {
		return true
	}
	if errors.Is(err, fs.ErrNotExist) {
		return false
	}
	t.Fatalf("stat %s: %v", path, err)
	return false
}

func TestDeleteDataRemovesDataAndBootstrap(t *testing.T) {
	root := t.TempDir()
	dataDir := filepath.Join(root, "my data")
	writeDataDir(t, dataDir)
	bootstrapPath := filepath.Join(root, "bootstrap.json")
	writeBootstrap(t, bootstrapPath, Bootstrap{SchemaVersion: 1, DataDir: dataDir})

	opts := DeleteOptions{
		BootstrapPath: bootstrapPath,
		Env:           hostEnvForTests(t, filepath.Join(root, "home")),
		AllowedRoot:   root,
	}
	out, err := DeleteData(opts)
	if err != nil {
		t.Fatalf("DeleteData() error: %v", err)
	}
	if !out.DataRemoved || !out.BootstrapRemoved || out.AlreadyGone {
		t.Fatalf("unexpected outcome: %+v", out)
	}
	if exists(t, dataDir) {
		t.Fatal("data directory must be gone")
	}
	if exists(t, bootstrapPath) {
		t.Fatal("bootstrap must be gone")
	}
	if !exists(t, root) {
		t.Fatal("the allowed root must not be touched")
	}

	// Idempotent: a second call with no bootstrap does nothing and succeeds.
	out, err = DeleteData(opts)
	if err != nil {
		t.Fatalf("second DeleteData() error: %v", err)
	}
	if !out.AlreadyGone || out.DataRemoved || out.BootstrapRemoved {
		t.Fatalf("unexpected second outcome: %+v", out)
	}
}

func TestDeleteDataRefusesWithoutMarker(t *testing.T) {
	root := t.TempDir()
	dataDir := filepath.Join(root, "data")
	writeDataDir(t, dataDir)
	if err := os.Remove(filepath.Join(dataDir, MarkerFile)); err != nil {
		t.Fatal(err)
	}
	bootstrapPath := filepath.Join(root, "bootstrap.json")
	writeBootstrap(t, bootstrapPath, Bootstrap{SchemaVersion: 1, DataDir: dataDir})

	_, err := DeleteData(DeleteOptions{
		BootstrapPath: bootstrapPath,
		Env:           hostEnvForTests(t, filepath.Join(root, "home")),
		AllowedRoot:   root,
	})
	if !errors.Is(err, ErrMissingMarker) {
		t.Fatalf("expected ErrMissingMarker, got %v", err)
	}
	if !exists(t, filepath.Join(dataDir, "saves", "slot1.json")) || !exists(t, filepath.Join(dataDir, "settings.json")) {
		t.Fatal("data must be untouched without a marker")
	}
	if !exists(t, bootstrapPath) {
		t.Fatal("bootstrap must be untouched without a marker")
	}
}

func TestDeleteDataRefusesInvalidBootstrap(t *testing.T) {
	root := t.TempDir()
	dataDir := filepath.Join(root, "data")
	writeDataDir(t, dataDir)

	tests := []struct {
		name    string
		content string
		wantErr error
	}{
		{name: "relative data_dir", content: `{"schema_version":1,"data_dir":"data"}`, wantErr: ErrRelativePath},
		{name: "bad schema", content: `{"schema_version":2,"data_dir":"` + escapeJSON(dataDir) + `"}`, wantErr: ErrUnsupportedSchema},
		{name: "missing data_dir", content: `{"schema_version":1}`, wantErr: ErrNoDataDir},
		{name: "malformed", content: `{"schema_version":1,`, wantErr: nil},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			bootstrapPath := filepath.Join(root, tc.name+".bootstrap.json")
			if err := os.WriteFile(bootstrapPath, []byte(tc.content), 0o600); err != nil {
				t.Fatal(err)
			}
			_, err := DeleteData(DeleteOptions{
				BootstrapPath: bootstrapPath,
				Env:           hostEnvForTests(t, filepath.Join(root, "home")),
				AllowedRoot:   root,
			})
			if err == nil {
				t.Fatalf("DeleteData() must fail for %s", tc.name)
			}
			if tc.wantErr != nil && !errors.Is(err, tc.wantErr) {
				t.Fatalf("error = %v, want errors.Is(_, %v)", err, tc.wantErr)
			}
			if !exists(t, filepath.Join(dataDir, "saves", "slot1.json")) {
				t.Fatal("data must be untouched")
			}
			if !exists(t, bootstrapPath) {
				t.Fatal("invalid bootstrap must be left alone")
			}
		})
	}
}

func escapeJSON(s string) string {
	raw, _ := json.Marshal(s)
	return strings.Trim(string(raw), `"`)
}

func TestDeleteDataRefusesHomeAndSystemPaths(t *testing.T) {
	root := t.TempDir()
	homeDir := filepath.Join(root, "home")
	writeDataDir(t, homeDir)
	bootstrapPath := filepath.Join(root, "bootstrap.json")
	writeBootstrap(t, bootstrapPath, Bootstrap{SchemaVersion: 1, DataDir: homeDir})

	_, err := DeleteData(DeleteOptions{
		BootstrapPath: bootstrapPath,
		Env:           hostEnvForTests(t, homeDir),
		AllowedRoot:   root,
	})
	if !errors.Is(err, ErrForbiddenPath) {
		t.Fatalf("expected ErrForbiddenPath for the home directory, got %v", err)
	}
	if !exists(t, filepath.Join(homeDir, "saves", "slot1.json")) || !exists(t, bootstrapPath) {
		t.Fatal("home data and bootstrap must be untouched")
	}

	// A relative path in the bootstrap must also be refused.
	writeBootstrap(t, bootstrapPath, Bootstrap{SchemaVersion: 1, DataDir: "data"})
	if _, err := DeleteData(DeleteOptions{
		BootstrapPath: bootstrapPath,
		Env:           hostEnvForTests(t, homeDir),
		AllowedRoot:   root,
	}); !errors.Is(err, ErrRelativePath) {
		t.Fatalf("expected ErrRelativePath, got %v", err)
	}
}

func TestDeleteDataMissingPieces(t *testing.T) {
	root := t.TempDir()
	env := hostEnvForTests(t, filepath.Join(root, "home"))

	// Missing bootstrap: idempotent success.
	out, err := DeleteData(DeleteOptions{
		BootstrapPath: filepath.Join(root, "missing.json"),
		Env:           env,
		AllowedRoot:   root,
	})
	if err != nil || !out.AlreadyGone {
		t.Fatalf("missing bootstrap: outcome %+v, err %v; want AlreadyGone", out, err)
	}

	// Data already gone, bootstrap dangling: remove the bootstrap, succeed.
	dataDir := filepath.Join(root, "gone")
	bootstrapPath := filepath.Join(root, "bootstrap.json")
	writeBootstrap(t, bootstrapPath, Bootstrap{SchemaVersion: 1, DataDir: dataDir})
	out, err = DeleteData(DeleteOptions{
		BootstrapPath: bootstrapPath,
		Env:           env,
		AllowedRoot:   root,
	})
	if err != nil || !out.AlreadyGone || !out.BootstrapRemoved {
		t.Fatalf("missing data dir: outcome %+v, err %v", out, err)
	}
	if exists(t, bootstrapPath) {
		t.Fatal("dangling bootstrap should be removed")
	}

	// No bootstrap, data present: nothing is deleted (the uninstaller cannot
	// know about the data without the bootstrap).
	dataDir2 := filepath.Join(root, "orphan")
	writeDataDir(t, dataDir2)
	out, err = DeleteData(DeleteOptions{
		BootstrapPath: filepath.Join(root, "absent.json"),
		Env:           env,
		AllowedRoot:   root,
	})
	if err != nil || !out.AlreadyGone {
		t.Fatalf("absent bootstrap: outcome %+v, err %v", out, err)
	}
	if !exists(t, filepath.Join(dataDir2, MarkerFile)) {
		t.Fatal("data without a bootstrap must be left alone")
	}
}

func TestDeleteDataRefusesNonDirectoryAndSymlink(t *testing.T) {
	root := t.TempDir()
	env := hostEnvForTests(t, filepath.Join(root, "home"))
	bootstrapPath := filepath.Join(root, "bootstrap.json")

	notDir := filepath.Join(root, "not-a-dir")
	if err := os.WriteFile(notDir, []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	writeBootstrap(t, bootstrapPath, Bootstrap{SchemaVersion: 1, DataDir: notDir})
	if _, err := DeleteData(DeleteOptions{BootstrapPath: bootstrapPath, Env: env, AllowedRoot: root}); !errors.Is(err, ErrForbiddenPath) {
		t.Fatalf("a file as data_dir must be refused, got %v", err)
	}
	if !exists(t, notDir) || !exists(t, bootstrapPath) {
		t.Fatal("nothing may be deleted for a non-directory data_dir")
	}

	realDir := filepath.Join(root, "real")
	writeDataDir(t, realDir)
	linkDir := filepath.Join(root, "link")
	if err := os.Symlink(realDir, linkDir); err != nil {
		t.Skipf("symlinks are not available: %v", err)
	}
	writeBootstrap(t, bootstrapPath, Bootstrap{SchemaVersion: 1, DataDir: linkDir})
	if _, err := DeleteData(DeleteOptions{BootstrapPath: bootstrapPath, Env: env, AllowedRoot: root}); !errors.Is(err, ErrForbiddenPath) {
		t.Fatalf("a symlink as data_dir must be refused, got %v", err)
	}
	if !exists(t, filepath.Join(realDir, MarkerFile)) || !exists(t, linkDir) || !exists(t, bootstrapPath) {
		t.Fatal("symlink target data and bootstrap must be untouched")
	}
}

func TestDeleteDataAllowedRootBoundary(t *testing.T) {
	root := t.TempDir()
	outside := t.TempDir()
	dataDir := filepath.Join(outside, "data")
	writeDataDir(t, dataDir)
	bootstrapPath := filepath.Join(root, "bootstrap.json")
	writeBootstrap(t, bootstrapPath, Bootstrap{SchemaVersion: 1, DataDir: dataDir})

	_, err := DeleteData(DeleteOptions{
		BootstrapPath: bootstrapPath,
		Env:           hostEnvForTests(t, filepath.Join(root, "home")),
		AllowedRoot:   root,
	})
	if !errors.Is(err, ErrOutsideAllowedRoot) {
		t.Fatalf("expected ErrOutsideAllowedRoot, got %v", err)
	}
	if !exists(t, filepath.Join(dataDir, "saves", "slot1.json")) || !exists(t, bootstrapPath) {
		t.Fatal("data outside the allowed root and the bootstrap must be untouched")
	}
}

func TestDeleteDataRefusesSymlinkEscape(t *testing.T) {
	root := t.TempDir()
	outside := t.TempDir()
	realDir := filepath.Join(outside, "data")
	writeDataDir(t, realDir)
	link := filepath.Join(root, "escape")
	if err := os.Symlink(outside, link); err != nil {
		t.Skipf("symlinks are not available: %v", err)
	}
	// The lexical path is inside root, but its parent resolves outside.
	bootstrapPath := filepath.Join(root, "bootstrap.json")
	writeBootstrap(t, bootstrapPath, Bootstrap{SchemaVersion: 1, DataDir: filepath.Join(link, "data")})
	_, err := DeleteData(DeleteOptions{
		BootstrapPath: bootstrapPath,
		Env:           hostEnvForTests(t, filepath.Join(root, "home")),
		AllowedRoot:   root,
	})
	if !errors.Is(err, ErrOutsideAllowedRoot) {
		t.Fatalf("expected ErrOutsideAllowedRoot, got %v", err)
	}
	if !exists(t, filepath.Join(realDir, "saves", "slot1.json")) || !exists(t, bootstrapPath) {
		t.Fatal("data reached through a symlink escape must be untouched")
	}
}

func TestDeleteDataAllowedRootIsEnforced(t *testing.T) {
	root := t.TempDir()
	dataDir := filepath.Join(root, "data")
	writeDataDir(t, dataDir)
	bootstrapPath := filepath.Join(root, "bootstrap.json")
	writeBootstrap(t, bootstrapPath, Bootstrap{SchemaVersion: 1, DataDir: dataDir})

	_, err := DeleteData(DeleteOptions{
		BootstrapPath: bootstrapPath,
		Env:           hostEnvForTests(t, filepath.Join(root, "home")),
		AllowedRoot:   filepath.Join(root, "home"),
	})
	if !errors.Is(err, ErrOutsideAllowedRoot) {
		t.Fatalf("expected ErrOutsideAllowedRoot, got %v", err)
	}
	if !exists(t, filepath.Join(dataDir, MarkerFile)) || !exists(t, bootstrapPath) {
		t.Fatal("nothing may be deleted outside the allowed root")
	}
}

func TestVerifyBootstrap(t *testing.T) {
	root := t.TempDir()
	env := hostEnvForTests(t, filepath.Join(root, "home"))
	bootstrapPath := filepath.Join(root, "bootstrap.json")
	dataDir := filepath.Join(root, "data")

	// Missing bootstrap: present=false, no error.
	res, err := VerifyBootstrap(VerifyOptions{BootstrapPath: bootstrapPath, Env: env})
	if err != nil || res.BootstrapPresent {
		t.Fatalf("missing bootstrap: %+v, %v", res, err)
	}

	// Bootstrap with a missing data dir.
	writeBootstrap(t, bootstrapPath, Bootstrap{SchemaVersion: 1, DataDir: dataDir})
	res, err = VerifyBootstrap(VerifyOptions{BootstrapPath: bootstrapPath, Env: env})
	if err != nil || !res.BootstrapPresent || res.DataDirExists || res.MarkerPresent {
		t.Fatalf("missing data dir: %+v, %v", res, err)
	}

	// Data dir without marker.
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		t.Fatal(err)
	}
	res, err = VerifyBootstrap(VerifyOptions{BootstrapPath: bootstrapPath, Env: env})
	if err != nil || !res.DataDirExists || res.MarkerPresent {
		t.Fatalf("dir without marker: %+v, %v", res, err)
	}

	// Full data dir.
	writeDataDir(t, dataDir)
	res, err = VerifyBootstrap(VerifyOptions{BootstrapPath: bootstrapPath, Env: env})
	if err != nil || !res.BootstrapPresent || !res.DataDirExists || !res.MarkerPresent {
		t.Fatalf("full data dir: %+v, %v", res, err)
	}

	// Invalid path in the bootstrap is an error.
	writeBootstrap(t, bootstrapPath, Bootstrap{SchemaVersion: 1, DataDir: "relative"})
	if _, err := VerifyBootstrap(VerifyOptions{BootstrapPath: bootstrapPath, Env: env}); !errors.Is(err, ErrRelativePath) {
		t.Fatalf("expected ErrRelativePath, got %v", err)
	}
}

func TestIsAbsForOS(t *testing.T) {
	tests := []struct {
		goos string
		path string
		want bool
	}{
		{"windows", `C:\x`, true},
		{"windows", `c:/x`, true},
		{"windows", `\\server\share`, true},
		{"windows", `C:`, false},
		{"windows", `\x`, false},
		{"windows", `x\y`, false},
		{"linux", "/x", true},
		{"linux", "x", false},
		{"darwin", "/x", true},
		{"darwin", "~/x", false},
	}
	for _, tc := range tests {
		if got := IsAbsForOS(tc.goos, tc.path); got != tc.want {
			t.Errorf("IsAbsForOS(%q, %q) = %v, want %v", tc.goos, tc.path, got, tc.want)
		}
	}
}

func TestHostEnvSmoke(t *testing.T) {
	// The host environment must be usable for the current OS: a fresh temp
	// data directory with a marker is a valid data directory.
	root := t.TempDir()
	dataDir := filepath.Join(root, "data")
	writeDataDir(t, dataDir)
	env := Env{GOOS: runtime.GOOS, Home: filepath.Join(root, "home")}
	if err := ValidateDataDir(dataDir, env); err != nil {
		t.Fatalf("host temp data dir must be valid: %v", err)
	}
	bootstrapPath := filepath.Join(root, "bootstrap.json")
	writeBootstrap(t, bootstrapPath, Bootstrap{SchemaVersion: 1, DataDir: dataDir})
	out, err := DeleteData(DeleteOptions{BootstrapPath: bootstrapPath, Env: env, AllowedRoot: root})
	if err != nil {
		t.Fatalf("host DeleteData: %v", err)
	}
	if !out.DataRemoved {
		t.Fatalf("host DeleteData removed nothing: %+v", out)
	}
}

// Keep fmt imported for future failure messages without adding noise.
var _ = fmt.Sprintf
