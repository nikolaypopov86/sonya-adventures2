package content

import (
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"strconv"
	"strings"
	"testing"
)

func TestLockRoundTrip(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "a.txt"), []byte("hello"))
	writeTestFile(t, filepath.Join(src, "sub", "b.bin"), []byte{0, 1, 2, 3, 4, 5})
	source := LockSource{Repo: "sonya-adventures", Branch: "refactor/architecture", Commit: "cea9def"}
	lock, err := BuildLock(src, source)
	if err != nil {
		t.Fatalf("BuildLock: %v", err)
	}
	if lock.FormatVersion != 1 || lock.Source != source {
		t.Fatalf("lock header = %+v", lock)
	}
	if len(lock.Files) != 2 {
		t.Fatalf("files = %+v", lock.Files)
	}
	if lock.Files[0].Path != "a.txt" || lock.Files[1].Path != "sub/b.bin" {
		t.Fatalf("paths not sorted with slashes: %+v", lock.Files)
	}
	if lock.Files[0].SHA256 != "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824" || lock.Files[0].Size != 5 {
		t.Fatalf("a.txt entry = %+v", lock.Files[0])
	}
	if lock.Files[1].Size != 6 {
		t.Fatalf("b.bin entry = %+v", lock.Files[1])
	}
	if err := WriteLock(src, lock); err != nil {
		t.Fatalf("WriteLock: %v", err)
	}
	back, err := ReadLock(src)
	if err != nil {
		t.Fatalf("ReadLock: %v", err)
	}
	if !reflect.DeepEqual(back, lock) {
		t.Fatalf("lock round trip differs:\n got %+v\nwant %+v", back, lock)
	}
	verified, err := VerifyLock(src)
	if err != nil {
		t.Fatalf("VerifyLock: %v", err)
	}
	if !reflect.DeepEqual(verified, lock) {
		t.Fatal("VerifyLock returned a different lock")
	}
	// The lock file itself must never be listed.
	for _, f := range lock.Files {
		if f.Path == "source.lock" {
			t.Fatal("source.lock must not list itself")
		}
	}
	// Rebuilding from the files is deterministic and identical.
	rebuilt, err := BuildLock(src, source)
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(rebuilt, lock) {
		t.Fatal("BuildLock is not deterministic")
	}
}

func TestVerifyLockFailures(t *testing.T) {
	setup := func(t *testing.T) string {
		t.Helper()
		src := t.TempDir()
		writeTestFile(t, filepath.Join(src, "a.txt"), []byte("hello"))
		writeTestFile(t, filepath.Join(src, "dir", "b.txt"), []byte("world"))
		lock, err := BuildLock(src, DefaultLockSource)
		if err != nil {
			t.Fatal(err)
		}
		if err := WriteLock(src, lock); err != nil {
			t.Fatal(err)
		}
		return src
	}
	tests := []struct {
		name    string
		mutate  func(t *testing.T, src string)
		wantErr string
	}{
		{"changed content same size", func(t *testing.T, src string) {
			writeTestFile(t, filepath.Join(src, "a.txt"), []byte("jello"))
		}, "sha256 mismatch for a.txt"},
		{"changed content different size", func(t *testing.T, src string) {
			writeTestFile(t, filepath.Join(src, "a.txt"), []byte("hello world"))
		}, "size mismatch for a.txt"},
		{"extra file", func(t *testing.T, src string) {
			writeTestFile(t, filepath.Join(src, "extra.txt"), []byte("x"))
		}, "file not listed in source.lock: extra.txt"},
		{"missing file", func(t *testing.T, src string) {
			if err := os.Remove(filepath.Join(src, "dir", "b.txt")); err != nil {
				t.Fatal(err)
			}
		}, "file listed in source.lock is missing: dir/b.txt"},
		{"missing lock", func(t *testing.T, src string) {
			if err := os.Remove(filepath.Join(src, "source.lock")); err != nil {
				t.Fatal(err)
			}
		}, "source.lock"},
		{"bad format version", func(t *testing.T, src string) {
			raw, err := os.ReadFile(filepath.Join(src, "source.lock"))
			if err != nil {
				t.Fatal(err)
			}
			raw = []byte(strings.Replace(string(raw), `"format_version": 1`, `"format_version": 2`, 1))
			writeTestFile(t, filepath.Join(src, "source.lock"), raw)
		}, "unsupported format_version"},
		{"invalid json", func(t *testing.T, src string) {
			writeTestFile(t, filepath.Join(src, "source.lock"), []byte("{not json"))
		}, "invalid JSON"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			src := setup(t)
			tt.mutate(t, src)
			_, err := VerifyLock(src)
			if err == nil {
				t.Fatalf("expected error containing %q", tt.wantErr)
			}
			if !strings.Contains(err.Error(), tt.wantErr) {
				t.Fatalf("error = %v, want substring %q", err, tt.wantErr)
			}
		})
	}
}

func TestSyncSource(t *testing.T) {
	dataDir := writeFakeSource(t)
	// Files that must NOT be copied into the content snapshot.
	writeTestFile(t, filepath.Join(dataDir, "maps", "_map_.tmx"), []byte("template"))
	writeTestFile(t, filepath.Join(dataDir, "maps", "_template.tmx"), []byte("template"))
	writeTestFile(t, filepath.Join(dataDir, "maps", "_template_50x40.tmx"), []byte("template"))
	writeTestFile(t, filepath.Join(dataDir, "maps", "map_24.tmx"), []byte("extra map"))
	writeTestFile(t, filepath.Join(dataDir, "app.tiled-project"), []byte("{}"))
	writeTestFile(t, filepath.Join(dataDir, "app.tiled-session"), []byte("{}"))
	writeTestFile(t, filepath.Join(dataDir, "garbage.txt"), []byte("x"))

	srcDir := t.TempDir()
	writeTestFile(t, filepath.Join(srcDir, "stale", "old.txt"), []byte("stale"))
	writeTestFile(t, filepath.Join(srcDir, "maps", "map_99.tmx"), []byte("stale"))
	writeTestFile(t, filepath.Join(srcDir, "source.lock"), []byte("placeholder lock"))

	meta, err := SyncSource(dataDir, srcDir)
	if err != nil {
		t.Fatalf("SyncSource: %v", err)
	}
	if meta != DefaultLockSource {
		t.Fatalf("metadata = %+v, want default %+v", meta, DefaultLockSource)
	}
	for _, rel := range []string{
		"maps/map_1.tmx", "maps/map_23.tmx",
		"tilesets/mini.tsx", "tilesets/mini.png",
		"tilesets/cat/cat_walk0.png", "tilesets/coins/coin_11.png",
		"fonts/PixelOperator8.ttf", "fonts/Roboto/Roboto-Bold.ttf",
		"sounds/time_for_adventure.mp3", "sounds/jump.wav", "misc/empty.png",
	} {
		if _, err := os.Stat(filepath.Join(srcDir, filepath.FromSlash(rel))); err != nil {
			t.Fatalf("expected synced file %s: %v", rel, err)
		}
	}
	for _, rel := range []string{
		"maps/_map_.tmx", "maps/_template.tmx", "maps/_template_50x40.tmx", "maps/map_24.tmx",
		"app.tiled-project", "app.tiled-session", "garbage.txt",
		"stale/old.txt", "maps/map_99.tmx",
	} {
		if _, err := os.Stat(filepath.Join(srcDir, filepath.FromSlash(rel))); !os.IsNotExist(err) {
			t.Fatalf("file %s should not exist after sync (err=%v)", rel, err)
		}
	}
	// Stale directories are pruned.
	if _, err := os.Stat(filepath.Join(srcDir, "stale")); !os.IsNotExist(err) {
		t.Fatalf("stale directory should have been removed")
	}
	// source.lock is left for the caller to rewrite, content bytes are copied.
	if data, err := os.ReadFile(filepath.Join(srcDir, "source.lock")); err != nil || string(data) != "placeholder lock" {
		t.Fatalf("source.lock should be left untouched by SyncSource: %q, %v", data, err)
	}
	want, err := os.ReadFile(filepath.Join(dataDir, "maps", "map_1.tmx"))
	if err != nil {
		t.Fatal(err)
	}
	got, err := os.ReadFile(filepath.Join(srcDir, "maps", "map_1.tmx"))
	if err != nil || string(got) != string(want) {
		t.Fatal("map_1.tmx content differs after sync")
	}
	// Lock can be built and verified after sync.
	lock, err := BuildLock(srcDir, meta)
	if err != nil {
		t.Fatal(err)
	}
	if err := WriteLock(srcDir, lock); err != nil {
		t.Fatal(err)
	}
	verified, err := VerifyLock(srcDir)
	if err != nil {
		t.Fatalf("VerifyLock after sync: %v", err)
	}
	if len(verified.Files) != 90 { // 23 maps + 62 tileset files (incl. cat/coins) + 2 fonts + 2 sounds + 1 misc
		t.Fatalf("synced file count = %d", len(verified.Files))
	}
}

func TestSyncSourceRefusesOverlap(t *testing.T) {
	dataDir := writeFakeSource(t)
	// Syncing data into itself, a child of data, or a parent of data would
	// modify the upstream snapshot and must be refused before any changes.
	tests := []struct {
		name string
		src  string
	}{
		{"same directory", dataDir},
		{"child of data", filepath.Join(dataDir, "content-src")},
		{"parent of data", filepath.Dir(dataDir)},
	}
	before, err := listSourceFiles(dataDir)
	if err != nil {
		t.Fatal(err)
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if _, err := SyncSource(dataDir, tt.src); err == nil || !strings.Contains(err.Error(), "overlap") {
				t.Fatalf("error = %v, want overlap refusal", err)
			}
			after, err := listSourceFiles(dataDir)
			if err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(after, before) {
				t.Fatalf("upstream data changed: %v -> %v", before, after)
			}
		})
	}
}

func TestSyncSourceRequiresDataLayout(t *testing.T) {
	empty := t.TempDir()
	if _, err := SyncSource(empty, t.TempDir()); err == nil || !strings.Contains(err.Error(), "missing maps/") {
		t.Fatalf("error = %v, want missing maps/", err)
	}
	if _, err := SyncSource(filepath.Join(empty, "nope"), t.TempDir()); err == nil {
		t.Fatal("expected error for missing data dir")
	}
	// Missing one of the asset directories.
	data := t.TempDir()
	writeTestFile(t, filepath.Join(data, "maps", "map_1.tmx"), []byte("x"))
	writeTestFile(t, filepath.Join(data, "tilesets", "a.png"), []byte("x"))
	writeTestFile(t, filepath.Join(data, "fonts", "a.ttf"), []byte("x"))
	writeTestFile(t, filepath.Join(data, "sounds", "a.wav"), []byte("x"))
	if _, err := SyncSource(data, t.TempDir()); err == nil || !strings.Contains(err.Error(), "misc/") {
		t.Fatalf("error = %v, want missing misc/", err)
	}
}

func TestContentSourceLockIsValid(t *testing.T) {
	root := realSourceRoot(t)
	lock, err := VerifyLock(root)
	if err != nil {
		t.Fatalf("VerifyLock(real content-src): %v", err)
	}
	wantSource := LockSource{Repo: "sonya-adventures", Branch: "refactor/architecture", Commit: "cea9def"}
	if lock.Source != wantSource {
		t.Fatalf("lock source = %+v, want %+v", lock.Source, wantSource)
	}
	if len(lock.Files) != 113 {
		t.Fatalf("lock files = %d, want 113", len(lock.Files))
	}
	if !sort.SliceIsSorted(lock.Files, func(i, j int) bool { return lock.Files[i].Path < lock.Files[j].Path }) {
		t.Fatal("lock files are not sorted by path")
	}
	for _, f := range lock.Files {
		if strings.HasPrefix(f.Path, "maps/_") || strings.HasPrefix(f.Path, "app.") || f.Path == "source.lock" {
			t.Fatalf("unexpected file in lock: %s", f.Path)
		}
		if len(f.SHA256) != 64 || f.Size <= 0 {
			t.Fatalf("bad lock entry: %+v", f)
		}
	}
	for n := 1; n <= levelCount; n++ {
		path := "maps/map_" + strconv.Itoa(n) + ".tmx"
		found := false
		for _, f := range lock.Files {
			if f.Path == path {
				found = true
				break
			}
		}
		if !found {
			t.Fatalf("lock is missing %s", path)
		}
	}
	rebuilt, err := BuildLock(root, lock.Source)
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(rebuilt, lock) {
		t.Fatal("content-src/source.lock is not up to date with the files")
	}
}
