package content

import (
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"strings"
	"testing"
)

func writeFakeOutput(t *testing.T) (src, outRoot, goOut string, out *Output) {
	t.Helper()
	src = writeFakeSource(t)
	var err error
	out, err = BuildOutputs(src, DefaultLockSource)
	if err != nil {
		t.Fatalf("BuildOutputs: %v", err)
	}
	outRoot = t.TempDir()
	goOut = t.TempDir()
	if err := WriteOutputs(outRoot, goOut, out); err != nil {
		t.Fatalf("WriteOutputs: %v", err)
	}
	return src, outRoot, goOut, out
}

func expectClean(t *testing.T, outRoot, goOut string, out *Output) {
	t.Helper()
	if diffs := CheckOutputs(outRoot, goOut, out); len(diffs) != 0 {
		t.Fatalf("CheckOutputs reported %d differences:\n%s", len(diffs), strings.Join(diffs, "\n"))
	}
}

func expectDiff(t *testing.T, outRoot, goOut string, out *Output, wantSubstrings ...string) []string {
	t.Helper()
	diffs := CheckOutputs(outRoot, goOut, out)
	if len(diffs) == 0 {
		t.Fatalf("CheckOutputs unexpectedly reported no differences (want %v)", wantSubstrings)
	}
	joined := strings.Join(diffs, "\n")
	for _, want := range wantSubstrings {
		if !strings.Contains(joined, want) {
			t.Fatalf("differences missing %q:\n%s", want, joined)
		}
	}
	return diffs
}

func TestWriteOutputsAndCheck(t *testing.T) {
	_, outRoot, goOut, out := writeFakeOutput(t)
	expectClean(t, outRoot, goOut, out)

	// Layout: levels, layers, minimaps, manifest, gameplay, assets, embedded.
	for n := 1; n <= levelCount; n++ {
		if _, err := os.Stat(filepath.Join(outRoot, "content", "levels", fmt.Sprintf("map_%02d.json", n))); err != nil {
			t.Fatalf("missing level %d: %v", n, err)
		}
		if _, err := os.Stat(filepath.Join(outRoot, "content", "minimap", fmt.Sprintf("map_%02d.png", n))); err != nil {
			t.Fatalf("missing minimap %d: %v", n, err)
		}
	}
	if data, err := os.ReadFile(filepath.Join(outRoot, "content", "manifest.json")); err != nil || string(data) != string(out.ManifestJSON) {
		t.Fatalf("manifest.json on disk differs: %v", err)
	}
	if data, err := os.ReadFile(filepath.Join(outRoot, "content", "gameplay.json")); err != nil || string(data) != string(out.GameplayJSON) {
		t.Fatalf("gameplay.json on disk differs: %v", err)
	}
	if data, err := os.ReadFile(filepath.Join(goOut, "manifest.json")); err != nil || string(data) != string(out.ManifestJSON) {
		t.Fatalf("embedded manifest.json differs: %v", err)
	}
	if data, err := os.ReadFile(filepath.Join(goOut, "gameplay.json")); err != nil || string(data) != string(out.GameplayJSON) {
		t.Fatalf("embedded gameplay.json differs: %v", err)
	}
	if _, err := os.Stat(filepath.Join(outRoot, "assets", "tilesets", "mini.png")); err != nil {
		t.Fatalf("asset not copied: %v", err)
	}
	if _, err := os.Stat(filepath.Join(outRoot, "assets", "tilesets", "mini.tsx")); !os.IsNotExist(err) {
		t.Fatalf("tsx must not be copied to assets (err=%v)", err)
	}
	// Map JSON on disk matches the in-memory output byte-for-byte.
	for rel, want := range out.Levels {
		got, err := os.ReadFile(filepath.Join(outRoot, "content", filepath.FromSlash(rel)))
		if err != nil || string(got) != string(want) {
			t.Fatalf("level file %s differs on disk", rel)
		}
	}
	for rel, want := range out.Layers {
		got, err := os.ReadFile(filepath.Join(outRoot, "content", filepath.FromSlash(rel)))
		if err != nil || string(got) != string(want) {
			t.Fatalf("layer file %s differs on disk", rel)
		}
	}
	// No stale files were introduced.
	var contentFiles []string
	err := filepath.WalkDir(filepath.Join(outRoot, "content"), func(path string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		rel, _ := filepath.Rel(filepath.Join(outRoot, "content"), path)
		contentFiles = append(contentFiles, filepath.ToSlash(rel))
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	sort.Strings(contentFiles)
	var wantFiles []string
	for rel := range out.Levels {
		wantFiles = append(wantFiles, rel)
	}
	for rel := range out.Layers {
		wantFiles = append(wantFiles, rel)
	}
	for rel := range out.Minimaps {
		wantFiles = append(wantFiles, rel)
	}
	wantFiles = append(wantFiles, "manifest.json", "gameplay.json", "build_info.json")
	sort.Strings(wantFiles)
	if !reflect.DeepEqual(contentFiles, wantFiles) {
		t.Fatalf("content files = %v, want %v", contentFiles, wantFiles)
	}
}

func TestBuildOutputsDeterministic(t *testing.T) {
	src := writeFakeSource(t)
	first, err := BuildOutputs(src, DefaultLockSource)
	if err != nil {
		t.Fatal(err)
	}
	second, err := BuildOutputs(src, DefaultLockSource)
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(first.Levels, second.Levels) {
		t.Fatal("level bytes are not deterministic")
	}
	if !reflect.DeepEqual(first.Layers, second.Layers) {
		t.Fatal("layer PNG bytes are not deterministic")
	}
	if !reflect.DeepEqual(first.Minimaps, second.Minimaps) {
		t.Fatal("minimap PNG bytes are not deterministic")
	}
	if !reflect.DeepEqual(first.Assets, second.Assets) {
		t.Fatal("asset bytes are not deterministic")
	}
	if string(first.ManifestJSON) != string(second.ManifestJSON) || string(first.GameplayJSON) != string(second.GameplayJSON) {
		t.Fatal("manifest/gameplay bytes are not deterministic")
	}
	// Writing twice produces identical trees.
	outA, outB := t.TempDir(), t.TempDir()
	goA, goB := t.TempDir(), t.TempDir()
	if err := WriteOutputs(outA, goA, first); err != nil {
		t.Fatal(err)
	}
	if err := WriteOutputs(outB, goB, second); err != nil {
		t.Fatal(err)
	}
	filesA := treeDigest(t, outA)
	filesB := treeDigest(t, outB)
	if !reflect.DeepEqual(filesA, filesB) {
		t.Fatal("written output trees differ between two runs")
	}
	if !reflect.DeepEqual(treeDigest(t, goA), treeDigest(t, goB)) {
		t.Fatal("written embedded trees differ between two runs")
	}
}

func treeDigest(t *testing.T, root string) map[string]string {
	t.Helper()
	files := make(map[string]string)
	err := filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			return nil
		}
		rel, err := filepath.Rel(root, path)
		if err != nil {
			return err
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		files[filepath.ToSlash(rel)] = string(data)
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	return files
}

func TestCheckOutputsReportsDifferences(t *testing.T) {
	tests := []struct {
		name   string
		break_ func(t *testing.T, outRoot, goOut string, out *Output)
		want   []string
	}{
		{"changed level JSON", func(t *testing.T, outRoot, goOut string, out *Output) {
			path := filepath.Join(outRoot, "content", "levels", "map_01.json")
			data, _ := os.ReadFile(path)
			writeTestFile(t, path, append(data, ' '))
		}, []string{"content differs", "map_01.json"}},
		{"missing level JSON", func(t *testing.T, outRoot, goOut string, out *Output) {
			_ = os.Remove(filepath.Join(outRoot, "content", "levels", "map_02.json"))
		}, []string{"missing", "map_02.json"}},
		{"extra level JSON", func(t *testing.T, outRoot, goOut string, out *Output) {
			writeTestFile(t, filepath.Join(outRoot, "content", "levels", "map_99.json"), []byte("{}"))
		}, []string{"unexpected file", "map_99.json"}},
		{"changed layer PNG", func(t *testing.T, outRoot, goOut string, out *Output) {
			path := filepath.Join(outRoot, "content", "layers", "map_01", "01_Background.png")
			writeTestFile(t, path, []byte("not a png"))
		}, []string{"content differs", "01_Background.png"}},
		{"missing layer PNG", func(t *testing.T, outRoot, goOut string, out *Output) {
			_ = os.Remove(filepath.Join(outRoot, "content", "layers", "map_01", "01_Background.png"))
		}, []string{"missing", "01_Background.png"}},
		{"extra layer PNG", func(t *testing.T, outRoot, goOut string, out *Output) {
			writeTestFile(t, filepath.Join(outRoot, "content", "layers", "map_01", "99_Stale.png"), []byte("x"))
		}, []string{"unexpected file", "99_Stale.png"}},
		{"changed minimap", func(t *testing.T, outRoot, goOut string, out *Output) {
			writeTestFile(t, filepath.Join(outRoot, "content", "minimap", "map_01.png"), []byte("x"))
		}, []string{"content differs", "map_01.png"}},
		{"extra minimap", func(t *testing.T, outRoot, goOut string, out *Output) {
			writeTestFile(t, filepath.Join(outRoot, "content", "minimap", "map_99.png"), []byte("x"))
		}, []string{"unexpected file", "map_99.png"}},
		{"changed content manifest", func(t *testing.T, outRoot, goOut string, out *Output) {
			writeTestFile(t, filepath.Join(outRoot, "content", "manifest.json"), []byte("{}"))
		}, []string{"content differs", "manifest.json"}},
		{"missing content gameplay", func(t *testing.T, outRoot, goOut string, out *Output) {
			_ = os.Remove(filepath.Join(outRoot, "content", "gameplay.json"))
		}, []string{"missing", "gameplay.json"}},
		{"changed embedded manifest", func(t *testing.T, outRoot, goOut string, out *Output) {
			writeTestFile(t, filepath.Join(goOut, "manifest.json"), []byte("{}"))
		}, []string{"content differs", "manifest.json"}},
		{"missing embedded gameplay", func(t *testing.T, outRoot, goOut string, out *Output) {
			_ = os.Remove(filepath.Join(goOut, "gameplay.json"))
		}, []string{"missing", "gameplay.json"}},
		{"changed content build_info", func(t *testing.T, outRoot, goOut string, out *Output) {
			writeTestFile(t, filepath.Join(outRoot, "content", "build_info.json"), []byte("{}"))
		}, []string{"content differs", "build_info.json"}},
		{"missing content build_info", func(t *testing.T, outRoot, goOut string, out *Output) {
			_ = os.Remove(filepath.Join(outRoot, "content", "build_info.json"))
		}, []string{"missing", "build_info.json"}},
		{"missing embedded build_info", func(t *testing.T, outRoot, goOut string, out *Output) {
			_ = os.Remove(filepath.Join(goOut, "build_info.json"))
		}, []string{"missing", "build_info.json"}},
		{"changed generated palette frame", func(t *testing.T, outRoot, goOut string, out *Output) {
			writeTestFile(t, filepath.Join(outRoot, "assets", "tilesets", "cat", "blue", "cat_idle0.png"), []byte("x"))
		}, []string{"content differs", "cat_idle0.png"}},
		{"missing asset", func(t *testing.T, outRoot, goOut string, out *Output) {
			_ = os.Remove(filepath.Join(outRoot, "assets", "tilesets", "mini.png"))
		}, []string{"missing", "mini.png"}},
		{"changed asset", func(t *testing.T, outRoot, goOut string, out *Output) {
			writeTestFile(t, filepath.Join(outRoot, "assets", "fonts", "PixelOperator8.ttf"), []byte("changed"))
		}, []string{"content differs", "PixelOperator8.ttf"}},
		{"extra asset", func(t *testing.T, outRoot, goOut string, out *Output) {
			writeTestFile(t, filepath.Join(outRoot, "assets", "tilesets", "stale.png"), []byte("x"))
		}, []string{"unexpected file", "stale.png"}},
		{"stale tsx in assets", func(t *testing.T, outRoot, goOut string, out *Output) {
			writeTestFile(t, filepath.Join(outRoot, "assets", "tilesets", "mini.tsx"), []byte("x"))
		}, []string{"unexpected file", "mini.tsx"}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, outRoot, goOut, out := writeFakeOutput(t)
			tt.break_(t, outRoot, goOut, out)
			expectDiff(t, outRoot, goOut, out, tt.want...)
		})
	}
}

func TestCheckIgnoresGodotSidecars(t *testing.T) {
	_, outRoot, goOut, out := writeFakeOutput(t)
	// Simulate `godot --import`: sidecar files next to assets.
	writeTestFile(t, filepath.Join(outRoot, "assets", "tilesets", "mini.png.import"), []byte("[remap]\n"))
	writeTestFile(t, filepath.Join(outRoot, "assets", "tilesets", "mini.png.uid"), []byte("uid://x"))
	writeTestFile(t, filepath.Join(outRoot, "assets", "fonts", "PixelOperator8.ttf.import"), []byte("[remap]\n"))
	// ... and next to generated layer/minimap PNGs inside godot/content.
	contentSidecars := []string{
		"content/layers/layer_0.png.import",
		"content/layers/layer_0.png.uid",
		"content/minimap/minimap_0.png.import",
	}
	for _, rel := range contentSidecars {
		writeTestFile(t, filepath.Join(outRoot, filepath.FromSlash(rel)), []byte("[remap]\n"))
	}
	expectClean(t, outRoot, goOut, out)
	// Sidecars next to generated layers/minimaps survive the rewrite too (the
	// converter must not delete whole managed directories).
	layerSidecar := filepath.Join(outRoot, "content", "layers", "map_01", "01_Background.png.import")
	writeTestFile(t, layerSidecar, []byte("[remap]\n"))
	// ...and a sidecar without its generated file survives as a Godot sidecar
	// is ignored by the managed-file diff.
	writeTestFile(t, filepath.Join(outRoot, "content", "minimap", "stale.png.import"), []byte("[remap]\n"))
	// Sidecars survive a rewrite, stale content files do not.
	writeTestFile(t, filepath.Join(outRoot, "content", "levels", "map_99.json"), []byte("{}"))
	writeTestFile(t, filepath.Join(outRoot, "content", "layers", "stale.png"), []byte("x"))
	writeTestFile(t, filepath.Join(outRoot, "content", "minimap", "stale.png"), []byte("x"))
	writeTestFile(t, filepath.Join(outRoot, "assets", "tilesets", "stale.png"), []byte("x"))
	if err := WriteOutputs(outRoot, goOut, out); err != nil {
		t.Fatalf("rewrite: %v", err)
	}
	for _, rel := range []string{
		"assets/tilesets/mini.png.import",
		"assets/tilesets/mini.png.uid",
		"assets/fonts/PixelOperator8.ttf.import",
		"content/layers/map_01/01_Background.png.import",
		"content/minimap/stale.png.import",
	} {
		if _, err := os.Stat(filepath.Join(outRoot, filepath.FromSlash(rel))); err != nil {
			t.Fatalf("sidecar %s should be preserved: %v", rel, err)
		}
	}
	for _, rel := range []string{
		"content/levels/map_99.json",
		"content/layers/stale.png",
		"content/minimap/stale.png",
		"assets/tilesets/stale.png",
	} {
		if _, err := os.Stat(filepath.Join(outRoot, filepath.FromSlash(rel))); !os.IsNotExist(err) {
			t.Fatalf("stale file %s should have been removed (err=%v)", rel, err)
		}
	}
	expectClean(t, outRoot, goOut, out)
}

func TestCheckDoesNotWrite(t *testing.T) {
	_, outRoot, goOut, out := writeFakeOutput(t)
	// Break several outputs, snapshot the whole trees, then run the check.
	writeTestFile(t, filepath.Join(outRoot, "content", "levels", "map_01.json"), []byte("changed"))
	_ = os.Remove(filepath.Join(outRoot, "content", "manifest.json"))
	writeTestFile(t, filepath.Join(outRoot, "assets", "extra.bin"), []byte("extra"))
	beforeOut := treeDigest(t, outRoot)
	beforeGo := treeDigest(t, goOut)
	diffs := CheckOutputs(outRoot, goOut, out)
	if len(diffs) == 0 {
		t.Fatal("expected differences")
	}
	if after := treeDigest(t, outRoot); !reflect.DeepEqual(beforeOut, after) {
		t.Fatal("CheckOutputs modified the output tree")
	}
	if after := treeDigest(t, goOut); !reflect.DeepEqual(beforeGo, after) {
		t.Fatal("CheckOutputs modified the embedded tree")
	}
	// A clean tree is unchanged as well.
	_, outRoot2, goOut2, out2 := writeFakeOutput(t)
	beforeOut2 := treeDigest(t, outRoot2)
	beforeGo2 := treeDigest(t, goOut2)
	expectClean(t, outRoot2, goOut2, out2)
	if after := treeDigest(t, outRoot2); !reflect.DeepEqual(beforeOut2, after) {
		t.Fatal("clean CheckOutputs modified the output tree")
	}
	if after := treeDigest(t, goOut2); !reflect.DeepEqual(beforeGo2, after) {
		t.Fatal("clean CheckOutputs modified the embedded tree")
	}
}

func TestBuildOutputsValidationOnSyntheticSource(t *testing.T) {
	t.Run("missing map", func(t *testing.T) {
		src := writeFakeSource(t)
		_ = os.Remove(filepath.Join(src, "maps", "map_23.tmx"))
		_, err := BuildOutputs(src, DefaultLockSource)
		if err == nil || !strings.Contains(err.Error(), "expected 23 maps") {
			t.Fatalf("error = %v, want expected 23 maps", err)
		}
	})
	t.Run("numbering gap", func(t *testing.T) {
		src := writeFakeSource(t)
		_ = os.Remove(filepath.Join(src, "maps", "map_5.tmx"))
		writeTestFile(t, filepath.Join(src, "maps", "map_24.tmx"), []byte(buildMiniMapXML(defaultMiniSpec())))
		_, err := BuildOutputs(src, DefaultLockSource)
		if err == nil || !strings.Contains(err.Error(), "contiguous") {
			t.Fatalf("error = %v, want contiguous numbering error", err)
		}
	})
	t.Run("extra map beyond 23", func(t *testing.T) {
		src := writeFakeSource(t)
		writeTestFile(t, filepath.Join(src, "maps", "map_24.tmx"), []byte(buildMiniMapXML(defaultMiniSpec())))
		_, err := BuildOutputs(src, DefaultLockSource)
		if err == nil || !strings.Contains(err.Error(), "expected 23 maps") {
			t.Fatalf("error = %v, want expected 23 maps", err)
		}
	})
	t.Run("templates are ignored", func(t *testing.T) {
		src := writeFakeSource(t)
		writeTestFile(t, filepath.Join(src, "maps", "_map_.tmx"), []byte("<not-valid-xml"))
		writeTestFile(t, filepath.Join(src, "maps", "_template.tmx"), []byte("<not-valid-xml"))
		if _, err := BuildOutputs(src, DefaultLockSource); err != nil {
			t.Fatalf("template files should be ignored: %v", err)
		}
	})
	t.Run("missing cat frame asset", func(t *testing.T) {
		src := writeFakeSource(t)
		_ = os.Remove(filepath.Join(src, "tilesets", "cat", "cat_walk7.png"))
		_, err := BuildOutputs(src, DefaultLockSource)
		if err == nil || !strings.Contains(err.Error(), "cat_walk7.png") {
			t.Fatalf("error = %v, want missing cat_walk7.png", err)
		}
	})
	t.Run("missing coin asset", func(t *testing.T) {
		src := writeFakeSource(t)
		_ = os.Remove(filepath.Join(src, "tilesets", "coins", "coin_11.png"))
		_, err := BuildOutputs(src, DefaultLockSource)
		if err == nil || !strings.Contains(err.Error(), "coin_11.png") {
			t.Fatalf("error = %v, want missing coin_11.png", err)
		}
	})
	t.Run("missing font asset", func(t *testing.T) {
		src := writeFakeSource(t)
		_ = os.Remove(filepath.Join(src, "fonts", "PixelOperator8.ttf"))
		_, err := BuildOutputs(src, DefaultLockSource)
		if err == nil || !strings.Contains(err.Error(), "PixelOperator8.ttf") {
			t.Fatalf("error = %v, want missing font", err)
		}
	})
	t.Run("missing asset directory", func(t *testing.T) {
		src := writeFakeSource(t)
		if err := os.RemoveAll(filepath.Join(src, "sounds")); err != nil {
			t.Fatal(err)
		}
		_, err := BuildOutputs(src, DefaultLockSource)
		if err == nil || !strings.Contains(err.Error(), "sounds") {
			t.Fatalf("error = %v, want missing sounds directory", err)
		}
	})
	t.Run("missing tileset image", func(t *testing.T) {
		src := writeFakeSource(t)
		_ = os.Remove(filepath.Join(src, "tilesets", "mini.png"))
		_, err := BuildOutputs(src, DefaultLockSource)
		if err == nil || !strings.Contains(err.Error(), "mini.png") {
			t.Fatalf("error = %v, want missing tileset image", err)
		}
	})
	t.Run("missing maps directory", func(t *testing.T) {
		src := writeFakeSource(t)
		if err := os.RemoveAll(filepath.Join(src, "maps")); err != nil {
			t.Fatal(err)
		}
		_, err := BuildOutputs(src, DefaultLockSource)
		if err == nil || !strings.Contains(err.Error(), "maps") {
			t.Fatalf("error = %v, want maps directory error", err)
		}
	})
	t.Run("missing source directory", func(t *testing.T) {
		if _, err := BuildOutputs(filepath.Join(t.TempDir(), "nope"), DefaultLockSource); err == nil {
			t.Fatal("expected error for missing source directory")
		}
	})
}
