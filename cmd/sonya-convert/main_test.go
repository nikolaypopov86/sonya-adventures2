package main

import (
	"bytes"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nikolaypopov86/sonya-adventures2/internal/content"
)

func repoRoot(t *testing.T) string {
	t.Helper()
	root := findRepoRoot()
	if root == "" {
		t.Fatal("findRepoRoot returned no root")
	}
	return root
}

func writeFile(t *testing.T, path string, data []byte) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatalf("mkdir %s: %v", path, err)
	}
	if err := os.WriteFile(path, data, 0o644); err != nil {
		t.Fatalf("write %s: %v", path, err)
	}
}

func copyTree(t *testing.T, src, dst string) {
	t.Helper()
	err := filepath.WalkDir(src, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(src, path)
		if err != nil {
			return err
		}
		target := filepath.Join(dst, rel)
		if d.IsDir() {
			return os.MkdirAll(target, 0o755)
		}
		if !d.Type().IsRegular() {
			return nil
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
			return err
		}
		return os.WriteFile(target, data, 0o644)
	})
	if err != nil {
		t.Fatalf("copy tree %s -> %s: %v", src, dst, err)
	}
}

const testTSX = `<?xml version="1.0" encoding="UTF-8"?>
<tileset version="1.11" name="mini" tilewidth="16" tileheight="16" tilecount="1" columns="1">
 <image source="mini.png" width="16" height="16"/>
</tileset>
`

// testMapXML is a complete 4x4 TMX satisfying every converter requirement.
const testMapXML = `<?xml version="1.0" encoding="UTF-8"?>
<map version="1.11" orientation="orthogonal" renderorder="right-down" width="4" height="4" tilewidth="16" tileheight="16" infinite="0">
 <properties>
  <property name="player_default_position" value="1,1"/>
  <property name="seconds" type="int" value="60"/>
  <property name="text_color" type="color" value="#ff000000"/>
 </properties>
 <tileset firstgid="1" source="../tilesets/mini.tsx"/>
 <layer id="1" name="Background" width="4" height="4"><data encoding="csv">1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0</data></layer>
 <layer id="2" name="Platforms" width="4" height="4"><data encoding="csv">0,1,0,0,0,1,1,0,0,0,0,0,0,0,0,1</data></layer>
 <layer id="3" name="Edge" width="4" height="4"><data encoding="csv">1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0</data></layer>
 <layer id="4" name="Lvl Wall" width="4" height="4"><data encoding="csv">0,0,0,1,0,0,0,0,0,0,0,0,0,0,0,0</data></layer>
 <layer id="5" name="Dynamic Items" width="4" height="4"><data encoding="csv">0,0,0,0,0,1,0,0,0,0,0,0,0,0,0,0</data></layer>
 <objectgroup id="6" name="Moving Sprites">
  <object id="1" gid="1" x="32" y="32" width="16" height="16">
   <properties>
    <property name="boundary_bottom" type="float" value="0"/>
    <property name="boundary_left" type="float" value="0"/>
    <property name="boundary_right" type="float" value="0"/>
    <property name="boundary_top" type="float" value="0"/>
    <property name="change_x" type="float" value="0"/>
    <property name="change_y" type="float" value="0"/>
   </properties>
  </object>
 </objectgroup>
 <objectgroup id="7" name="Coins"><object id="2" gid="1" x="0" y="16" width="16" height="16"/></objectgroup>
 <objectgroup id="8" name="Fruits"><object id="3" gid="1" x="0" y="32" width="16" height="16"/></objectgroup>
 <objectgroup id="9" name="Hearts"><object id="4" gid="1" x="0" y="48" width="16" height="16"/></objectgroup>
</map>
`

// writeFakeSource builds a tiny self-contained content-src: 23 identical 4x4
// maps, a 16x16 tileset and every asset referenced by gameplay config. The
// CLI tests stay fast (also under -race) while exercising the full pipeline.
func writeFakeSource(t *testing.T) string {
	t.Helper()
	root := t.TempDir()
	img := image.NewNRGBA(image.Rect(0, 0, 16, 16))
	for y := 0; y < 16; y++ {
		for x := 0; x < 16; x++ {
			img.SetNRGBA(x, y, color.NRGBA{R: uint8(20 + x*10), G: uint8(30 + y*10), B: 200, A: 255})
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatal(err)
	}
	writeFile(t, filepath.Join(root, "tilesets", "mini.tsx"), []byte(testTSX))
	writeFile(t, filepath.Join(root, "tilesets", "mini.png"), buf.Bytes())
	for n := 1; n <= 23; n++ {
		writeFile(t, filepath.Join(root, "maps", "map_"+itoa(n)+".tmx"), []byte(testMapXML))
	}
	for _, rel := range []string{"fonts/PixelOperator8.ttf", "fonts/Roboto/Roboto-Bold.ttf", "sounds/time_for_adventure.mp3", "sounds/jump.wav"} {
		writeFile(t, filepath.Join(root, filepath.FromSlash(rel)), []byte("dummy "+rel))
	}
	// Cat frames are decoded for visible-pixel hit boxes: write valid 32x32 PNGs.
	catImg := image.NewNRGBA(image.Rect(0, 0, 32, 32))
	for y := 0; y < 32; y++ {
		for x := 0; x < 32; x++ {
			// A documented source fur tone: the palette pipeline rejects
			// unknown opaque colors instead of guessing.
			catImg.SetNRGBA(x, y, color.NRGBA{R: 0xCF, G: 0x65, B: 0x1D, A: 255})
		}
	}
	var catBuf bytes.Buffer
	if err := png.Encode(&catBuf, catImg); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 32; i++ {
		writeFile(t, filepath.Join(root, "tilesets", "cat", "cat_walk"+itoa(i)+".png"), catBuf.Bytes())
	}
	for i := 0; i < 16; i++ {
		writeFile(t, filepath.Join(root, "tilesets", "cat", "cat_idle"+itoa(i)+".png"), catBuf.Bytes())
	}
	for i := 0; i < 12; i++ {
		writeFile(t, filepath.Join(root, "tilesets", "coins", "coin_"+itoa(i)+".png"), []byte("coin"))
	}
	writeFile(t, filepath.Join(root, "misc", "empty.png"), []byte("misc"))
	return root
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	var digits []byte
	for n > 0 {
		digits = append([]byte{byte('0' + n%10)}, digits...)
		n /= 10
	}
	return string(digits)
}

func runCLI(t *testing.T, args ...string) (int, string, string) {
	t.Helper()
	var stdout, stderr bytes.Buffer
	code := run(args, &stdout, &stderr)
	return code, stdout.String(), stderr.String()
}

func writeLock(t *testing.T, src string) {
	t.Helper()
	lock, err := content.BuildLock(src, content.DefaultLockSource)
	if err != nil {
		t.Fatal(err)
	}
	if err := content.WriteLock(src, lock); err != nil {
		t.Fatal(err)
	}
}

func TestFindRepoRoot(t *testing.T) {
	root := repoRoot(t)
	data, err := os.ReadFile(filepath.Join(root, "go.mod"))
	if err != nil {
		t.Fatalf("go.mod in root %s: %v", root, err)
	}
	if !strings.Contains(string(data), "module "+modulePath) {
		t.Fatalf("root go.mod has wrong module: %s", data)
	}
	fromSubdir, ok := findRepoRootFrom(filepath.Join(root, "cmd", "sonya-convert"))
	if !ok || fromSubdir != root {
		t.Fatalf("findRepoRootFrom(subdir) = (%q,%v), want %q", fromSubdir, ok, root)
	}
	if _, ok := findRepoRootFrom(t.TempDir()); ok {
		t.Fatal("findRepoRootFrom(temp) should not find the module root")
	}
}

func TestRunWritesAndCheckPasses(t *testing.T) {
	src := writeFakeSource(t)
	writeLock(t, src)
	work := t.TempDir()
	outDir := filepath.Join(work, "godot")
	goOut := filepath.Join(work, "embedded")

	code, stdout, stderr := runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut)
	if code != 0 {
		t.Fatalf("write run exit=%d stderr=%s", code, stderr)
	}
	if !strings.Contains(stdout, "wrote 23 levels") {
		t.Fatalf("stdout = %q", stdout)
	}
	for _, rel := range []string{
		"content/manifest.json",
		"content/gameplay.json",
		"content/build_info.json",
		"content/levels/map_01.json",
		"content/levels/map_23.json",
		"content/layers/map_01/01_Background.png",
		"content/layers/map_23/04_LvlWall.png",
		"content/minimap/map_01.png",
		"content/minimap/map_23.png",
		"assets/tilesets/mini.png",
		"assets/tilesets/cat/blue/cat_idle0.png",
		"assets/tilesets/cat/gold/cat_walk31.png",
		"assets/fonts/Roboto/Roboto-Bold.ttf",
		"assets/sounds/jump.wav",
	} {
		if _, err := os.Stat(filepath.Join(outDir, filepath.FromSlash(rel))); err != nil {
			t.Fatalf("missing output %s: %v", rel, err)
		}
	}
	if _, err := os.Stat(filepath.Join(outDir, "assets", "tilesets", "mini.tsx")); !os.IsNotExist(err) {
		t.Fatalf("tsx file must not be copied (err=%v)", err)
	}
	for _, rel := range []string{"manifest.json", "gameplay.json", "build_info.json"} {
		if _, err := os.Stat(filepath.Join(goOut, rel)); err != nil {
			t.Fatalf("missing embedded %s: %v", rel, err)
		}
	}
	a, err := os.ReadFile(filepath.Join(outDir, "content", "manifest.json"))
	if err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(filepath.Join(goOut, "manifest.json"))
	if err != nil {
		t.Fatal(err)
	}
	if string(a) != string(b) {
		t.Fatal("embedded manifest differs from godot manifest")
	}
	// build_info.json is written to both trees with identical bytes and its
	// embedded copy matches the Godot one; the fingerprint is a 64-char hex.
	bi, err := os.ReadFile(filepath.Join(outDir, "content", "build_info.json"))
	if err != nil {
		t.Fatal(err)
	}
	biEmbedded, err := os.ReadFile(filepath.Join(goOut, "build_info.json"))
	if err != nil {
		t.Fatal(err)
	}
	if string(bi) != string(biEmbedded) {
		t.Fatal("embedded build_info.json differs from godot build_info.json")
	}
	var info struct {
		Schema             int    `json:"schema"`
		ContentVersion     string `json:"content_version"`
		ContentFingerprint string `json:"content_fingerprint"`
		AppBuildID         string `json:"app_build_id"`
	}
	if err := json.Unmarshal(bi, &info); err != nil {
		t.Fatalf("decode build_info.json: %v", err)
	}
	if info.Schema != 1 || info.ContentFingerprint == "" || len(info.ContentFingerprint) != 64 || !strings.HasPrefix(info.AppBuildID, "0.8.0+protocol.3") {
		t.Fatalf("unexpected build_info.json: %+v", info)
	}

	code, stdout, stderr = runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut, "-check")
	if code != 0 {
		t.Fatalf("check after write exit=%d stderr=%s", code, stderr)
	}
	if !strings.Contains(stdout, "check OK") {
		t.Fatalf("check stdout = %q", stdout)
	}

	// Tampered level JSON is detected and check does not repair it.
	levelPath := filepath.Join(outDir, "content", "levels", "map_01.json")
	original, err := os.ReadFile(levelPath)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(levelPath, append(append([]byte(nil), original...), ' '), 0o644); err != nil {
		t.Fatal(err)
	}
	code, _, stderr = runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut, "-check")
	if code != 1 {
		t.Fatalf("check after tamper exit=%d, want 1 (stderr=%s)", code, stderr)
	}
	if !strings.Contains(stderr, "content check failed") || !strings.Contains(stderr, "content differs") || !strings.Contains(stderr, "map_01.json") {
		t.Fatalf("stderr = %q", stderr)
	}
	if data, err := os.ReadFile(levelPath); err != nil || string(data) != string(original)+" " {
		t.Fatal("check must not repair modified files")
	}

	// A missing generated file is reported as missing.
	if err := os.Remove(levelPath); err != nil {
		t.Fatal(err)
	}
	code, _, stderr = runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut, "-check")
	if code != 1 || !strings.Contains(stderr, "missing") || !strings.Contains(stderr, "map_01.json") {
		t.Fatalf("check after removal exit=%d stderr=%s", code, stderr)
	}

	// An unexpected file in a managed directory is reported.
	extra := filepath.Join(outDir, "content", "levels", "map_99.json")
	if err := os.WriteFile(extra, []byte("{}"), 0o644); err != nil {
		t.Fatal(err)
	}
	code, _, stderr = runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut, "-check")
	if code != 1 || !strings.Contains(stderr, "unexpected file") || !strings.Contains(stderr, "map_99.json") {
		t.Fatalf("check with extra file exit=%d stderr=%s", code, stderr)
	}
	if _, err := os.Stat(extra); err != nil {
		t.Fatal("check must not delete unexpected files")
	}

	// Godot-generated sidecars are ignored by check and preserved by a rewrite.
	sidecar := filepath.Join(outDir, "assets", "tilesets", "mini.png.import")
	if err := os.WriteFile(sidecar, []byte("[remap]\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	code, _, stderr = runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut, "-check")
	if code != 1 {
		// The stale extra file above must still fail the check.
		t.Fatalf("check with extra + sidecar exit=%d stderr=%s", code, stderr)
	}

	// A normal run repairs everything and recreates the output set.
	code, _, stderr = runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut)
	if code != 0 {
		t.Fatalf("rewrite exit=%d stderr=%s", code, stderr)
	}
	if _, err := os.Stat(extra); !os.IsNotExist(err) {
		t.Fatalf("rewrite should remove stale extra file (err=%v)", err)
	}
	if _, err := os.Stat(sidecar); err != nil {
		t.Fatalf("rewrite should preserve Godot sidecar: %v", err)
	}
	code, _, stderr = runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut, "-check")
	if code != 0 {
		t.Fatalf("check after rewrite exit=%d stderr=%s", code, stderr)
	}

	// A tampered build_info.json is caught like any other generated file...
	infoPath := filepath.Join(outDir, "content", "build_info.json")
	infoOrig, err := os.ReadFile(infoPath)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(infoPath, append(append([]byte(nil), infoOrig...), ' '), 0o644); err != nil {
		t.Fatal(err)
	}
	code, _, stderr = runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut, "-check")
	if code != 1 || !strings.Contains(stderr, "build_info.json") {
		t.Fatalf("check after build_info tamper exit=%d stderr=%s", code, stderr)
	}
	if err := os.WriteFile(infoPath, infoOrig, 0o644); err != nil {
		t.Fatal(err)
	}
	// ...and so is a changed or missing generated palette frame.
	palettePath := filepath.Join(outDir, "assets", "tilesets", "cat", "blue", "cat_idle0.png")
	paletteOrig, err := os.ReadFile(palettePath)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(palettePath, []byte("not a png"), 0o644); err != nil {
		t.Fatal(err)
	}
	code, _, stderr = runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut, "-check")
	if code != 1 || !strings.Contains(stderr, "cat_idle0.png") {
		t.Fatalf("check after palette tamper exit=%d stderr=%s", code, stderr)
	}
	if err := os.WriteFile(palettePath, paletteOrig, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(palettePath); err != nil {
		t.Fatal(err)
	}
	code, _, stderr = runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut, "-check")
	if code != 1 || !strings.Contains(stderr, "missing") || !strings.Contains(stderr, "cat_idle0.png") {
		t.Fatalf("check after palette removal exit=%d stderr=%s", code, stderr)
	}
	if err := os.WriteFile(palettePath, paletteOrig, 0o644); err != nil {
		t.Fatal(err)
	}
	code, _, stderr = runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut, "-check")
	if code != 0 {
		t.Fatalf("check after restoring palette exit=%d stderr=%s", code, stderr)
	}
}

func TestRunWriteLock(t *testing.T) {
	src := writeFakeSource(t)
	work := t.TempDir()
	outDir := filepath.Join(work, "godot")
	goOut := filepath.Join(work, "embedded")

	// Normal run requires the lock.
	code, _, stderr := runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut)
	if code != 1 || !strings.Contains(stderr, "source.lock") {
		t.Fatalf("run without lock exit=%d stderr=%q", code, stderr)
	}
	if _, err := os.Stat(outDir); !os.IsNotExist(err) {
		t.Fatalf("failed run must not create output directory (err=%v)", err)
	}

	code, stdout, stderr := runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut, "-write-lock")
	if code != 0 {
		t.Fatalf("write-lock exit=%d stderr=%s", code, stderr)
	}
	if !strings.Contains(stdout, "source.lock") {
		t.Fatalf("stdout = %q", stdout)
	}
	lock, err := content.VerifyLock(src)
	if err != nil {
		t.Fatalf("VerifyLock after -write-lock: %v", err)
	}
	if lock.Source != content.DefaultLockSource {
		t.Fatalf("new lock source = %+v, want default", lock.Source)
	}
	if len(lock.Files) != 90 {
		t.Fatalf("lock files = %d, want 90", len(lock.Files))
	}
	code, _, stderr = runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut, "-check")
	if code != 0 {
		t.Fatalf("check after write-lock exit=%d stderr=%s", code, stderr)
	}
	// A second -write-lock keeps the existing source metadata.
	existing, err := content.ReadLock(src)
	if err != nil {
		t.Fatal(err)
	}
	existing.Source = content.LockSource{Repo: "sonya-adventures", Branch: "custom", Commit: "abcdef0"}
	if err := content.WriteLock(src, existing); err != nil {
		t.Fatal(err)
	}
	code, _, stderr = runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut, "-write-lock")
	if code != 0 {
		t.Fatalf("second write-lock exit=%d stderr=%s", code, stderr)
	}
	updated, err := content.ReadLock(src)
	if err != nil {
		t.Fatal(err)
	}
	if updated.Source != existing.Source {
		t.Fatalf("write-lock replaced existing source metadata: %+v", updated.Source)
	}
	// The regenerated manifest reflects the lock's source metadata.
	manifest, err := os.ReadFile(filepath.Join(outDir, "content", "manifest.json"))
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{`"commit": "abcdef0"`, `"branch": "custom"`} {
		if !strings.Contains(string(manifest), want) {
			t.Fatalf("manifest missing %s:\n%s", want, manifest)
		}
	}
}

func TestRunCheckLockFailures(t *testing.T) {
	t.Run("missing lock", func(t *testing.T) {
		src := writeFakeSource(t)
		work := t.TempDir()
		outDir := filepath.Join(work, "godot")
		code, _, stderr := runCLI(t, "-src", src, "-out", outDir, "-go-out", filepath.Join(work, "embedded"), "-check")
		if code != 1 || !strings.Contains(stderr, "source.lock") {
			t.Fatalf("exit=%d stderr=%q", code, stderr)
		}
		if _, err := os.Stat(outDir); !os.IsNotExist(err) {
			t.Fatal("check must not write outputs")
		}
	})
	t.Run("unlisted file", func(t *testing.T) {
		src := writeFakeSource(t)
		writeLock(t, src)
		writeFile(t, filepath.Join(src, "maps", "extra.tmx"), []byte("x"))
		work := t.TempDir()
		code, _, stderr := runCLI(t, "-src", src, "-out", filepath.Join(work, "godot"), "-go-out", filepath.Join(work, "embedded"), "-check")
		if code != 1 || !strings.Contains(stderr, "not listed in source.lock") {
			t.Fatalf("exit=%d stderr=%q", code, stderr)
		}
	})
	t.Run("changed map", func(t *testing.T) {
		src := writeFakeSource(t)
		writeLock(t, src)
		path := filepath.Join(src, "maps", "map_1.tmx")
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, append(data, '\n'), 0o644); err != nil {
			t.Fatal(err)
		}
		work := t.TempDir()
		code, _, stderr := runCLI(t, "-src", src, "-out", filepath.Join(work, "godot"), "-go-out", filepath.Join(work, "embedded"), "-check")
		if code != 1 || !strings.Contains(stderr, "sha256 mismatch") {
			t.Fatalf("exit=%d stderr=%q", code, stderr)
		}
	})
}

func TestRunFlagValidation(t *testing.T) {
	work := t.TempDir()
	src := filepath.Join(work, "content-src")
	out := filepath.Join(work, "godot")
	goOut := filepath.Join(work, "embedded")
	tests := []struct {
		name string
		args []string
		code int
	}{
		{"check with write-lock", []string{"-check", "-write-lock", "-src", src, "-out", out, "-go-out", goOut}, 2},
		{"check with sync-source", []string{"-check", "-sync-source", work, "-src", src, "-out", out, "-go-out", goOut}, 2},
		{"unexpected argument", []string{"-src", src, "extra"}, 2},
		{"unknown flag", []string{"-nope"}, 2},
		{"help", []string{"-h"}, 0},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			code, _, _ := runCLI(t, tt.args...)
			if code != tt.code {
				t.Fatalf("exit = %d, want %d", code, tt.code)
			}
		})
	}
}

func TestRunSyncSource(t *testing.T) {
	srcTemplate := writeFakeSource(t)
	// Upstream data/ layout: the fake source plus files that must be excluded.
	dataDir := filepath.Join(t.TempDir(), "data")
	copyTree(t, srcTemplate, dataDir)
	for rel, body := range map[string]string{
		"maps/_map_.tmx":      "<map/>",
		"maps/_template.tmx":  "<map/>",
		"app.tiled-project":   "{}",
		"app.tiled-session":   "{}",
		"unrelated/stray.txt": "x",
	} {
		writeFile(t, filepath.Join(dataDir, filepath.FromSlash(rel)), []byte(body))
	}
	work := t.TempDir()
	src := filepath.Join(work, "content-src")
	// A stale file in the destination must be removed by the sync.
	writeFile(t, filepath.Join(src, "old", "stale.txt"), []byte("stale"))
	outDir := filepath.Join(work, "godot")
	goOut := filepath.Join(work, "embedded")

	code, stdout, stderr := runCLI(t, "-sync-source", dataDir, "-src", src, "-out", outDir, "-go-out", goOut)
	if code != 0 {
		t.Fatalf("sync run exit=%d stderr=%s", code, stderr)
	}
	if !strings.Contains(stdout, "synced") {
		t.Fatalf("stdout = %q", stdout)
	}
	lock, err := content.VerifyLock(src)
	if err != nil {
		t.Fatalf("VerifyLock after sync: %v", err)
	}
	if lock.Source != content.DefaultLockSource {
		t.Fatalf("lock source = %+v, want default", lock.Source)
	}
	if len(lock.Files) != 90 {
		t.Fatalf("synced lock files = %d, want 90", len(lock.Files))
	}
	for _, rel := range []string{"maps/map_1.tmx", "maps/map_23.tmx", "tilesets/mini.tsx", "tilesets/mini.png", "fonts/PixelOperator8.ttf", "sounds/jump.wav", "misc/empty.png"} {
		if _, err := os.Stat(filepath.Join(src, filepath.FromSlash(rel))); err != nil {
			t.Fatalf("synced file %s missing: %v", rel, err)
		}
	}
	for _, rel := range []string{"maps/_map_.tmx", "maps/_template.tmx", "app.tiled-project", "app.tiled-session", "unrelated/stray.txt", "old/stale.txt"} {
		if _, err := os.Stat(filepath.Join(src, filepath.FromSlash(rel))); !os.IsNotExist(err) {
			t.Fatalf("file %s should not exist after sync (err=%v)", rel, err)
		}
	}
	for _, rel := range []string{
		"content/manifest.json", "content/gameplay.json", "content/levels/map_23.json",
		"assets/tilesets/mini.png", "assets/fonts/Roboto/Roboto-Bold.ttf",
	} {
		if _, err := os.Stat(filepath.Join(outDir, filepath.FromSlash(rel))); err != nil {
			t.Fatalf("sync run did not generate %s: %v", rel, err)
		}
	}
	for _, rel := range []string{"manifest.json", "gameplay.json", "build_info.json"} {
		if _, err := os.Stat(filepath.Join(goOut, rel)); err != nil {
			t.Fatalf("sync run did not generate embedded %s: %v", rel, err)
		}
	}
	code, _, stderr = runCLI(t, "-src", src, "-out", outDir, "-go-out", goOut, "-check")
	if code != 0 {
		t.Fatalf("check after sync exit=%d stderr=%s", code, stderr)
	}
}
