package content

import (
	"bytes"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

func sortedKeys(m map[string][]byte) []string {
	keys := make([]string, 0, len(m))
	for key := range m {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	return keys
}

func writeFiles(root string, files map[string][]byte) error {
	for _, rel := range sortedKeys(files) {
		dst := filepath.Join(root, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
			return err
		}
		if err := os.WriteFile(dst, files[rel], 0o644); err != nil {
			return fmt.Errorf("write %s: %w", dst, err)
		}
	}
	return nil
}

// isGodotMeta reports whether rel is a Godot-generated sidecar that must be
// preserved (and ignored by -check): *.import and *.uid next to an asset.
func isGodotMeta(rel string) bool {
	base := filepath.Base(rel)
	return strings.HasSuffix(base, ".import") || strings.HasSuffix(base, ".uid")
}

func syncAssets(assetsRoot string, expected map[string][]byte) error {
	if err := os.MkdirAll(assetsRoot, 0o755); err != nil {
		return err
	}
	err := filepath.WalkDir(assetsRoot, func(path string, d fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if d.IsDir() {
			return nil
		}
		rel, err := filepath.Rel(assetsRoot, path)
		if err != nil {
			return err
		}
		rel = filepath.ToSlash(rel)
		if _, ok := expected[rel]; ok {
			return nil
		}
		if d.Type().IsRegular() && isGodotMeta(rel) {
			return nil
		}
		if err := os.Remove(path); err != nil {
			return err
		}
		return nil
	})
	if err != nil {
		return fmt.Errorf("sync assets: %w", err)
	}
	removeEmptyDirs(assetsRoot)
	return writeFiles(assetsRoot, expected)
}

// isManagedContentRel reports whether rel (relative to godot/content) belongs
// to the managed content tree: generated level JSON, layer and minimap PNGs.
func isManagedContentRel(rel string) bool {
	return strings.HasPrefix(rel, "levels/") ||
		strings.HasPrefix(rel, "layers/") ||
		strings.HasPrefix(rel, "minimap/")
}

// syncContentTree removes stale managed files under contentDir while keeping
// Godot-generated sidecars (*.import, *.uid), then writes the expected files.
// Deleting and recreating the whole directories would drop tracked .import
// sidecars on every converter run and force a full Godot reimport.
func syncContentTree(contentDir string, expected map[string][]byte) error {
	if err := os.MkdirAll(contentDir, 0o755); err != nil {
		return err
	}
	err := filepath.WalkDir(contentDir, func(path string, d fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if d.IsDir() {
			return nil
		}
		rel, err := filepath.Rel(contentDir, path)
		if err != nil {
			return err
		}
		rel = filepath.ToSlash(rel)
		if !isManagedContentRel(rel) {
			return nil
		}
		if _, ok := expected[rel]; ok {
			return nil
		}
		if d.Type().IsRegular() && isGodotMeta(rel) {
			return nil
		}
		if err := os.Remove(path); err != nil {
			return err
		}
		return nil
	})
	if err != nil {
		return fmt.Errorf("sync content: %w", err)
	}
	removeEmptyDirs(contentDir)
	return writeFiles(contentDir, expected)
}

// WriteOutputs writes a fully built Output to disk. Managed content files are
// synchronized (stale files removed, Godot sidecars preserved), godot/assets is
// synchronized with the output asset set, and the embedded copies are written
// to goOutRoot.
func WriteOutputs(outRoot, goOutRoot string, o *Output) error {
	contentDir := filepath.Join(outRoot, "content")
	managed := make(map[string][]byte, len(o.Levels)+len(o.Layers)+len(o.Minimaps))
	for rel, data := range o.Levels {
		managed[rel] = data
	}
	for rel, data := range o.Layers {
		managed[rel] = data
	}
	for rel, data := range o.Minimaps {
		managed[rel] = data
	}
	if err := syncContentTree(contentDir, managed); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(contentDir, "manifest.json"), o.ManifestJSON, 0o644); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(contentDir, "gameplay.json"), o.GameplayJSON, 0o644); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(contentDir, "build_info.json"), o.BuildInfoJSON, 0o644); err != nil {
		return err
	}
	if err := syncAssets(filepath.Join(outRoot, "assets"), o.Assets); err != nil {
		return err
	}
	if err := os.MkdirAll(goOutRoot, 0o755); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(goOutRoot, "manifest.json"), o.ManifestJSON, 0o644); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(goOutRoot, "gameplay.json"), o.GameplayJSON, 0o644); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(goOutRoot, "build_info.json"), o.BuildInfoJSON, 0o644); err != nil {
		return err
	}
	return nil
}

// compareManagedTree compares expected files against the regular files under
// root for which managed(rel) is true. ignore(rel) lets callers skip generated
// sidecars. It returns human-readable differences sorted lexicographically.
func compareManagedTree(root string, expected map[string][]byte, managed, ignore func(string) bool) []string {
	var diffs []string
	seen := make(map[string]bool, len(expected))
	if info, err := os.Stat(root); err == nil && info.IsDir() {
		walkErr := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
			if err != nil {
				diffs = append(diffs, fmt.Sprintf("cannot read %s: %v", path, err))
				return nil
			}
			if d.IsDir() {
				return nil
			}
			rel, err := filepath.Rel(root, path)
			if err != nil {
				return nil
			}
			rel = filepath.ToSlash(rel)
			if !managed(rel) || (ignore != nil && ignore(rel)) {
				return nil
			}
			seen[rel] = true
			exp, ok := expected[rel]
			if !ok {
				diffs = append(diffs, "unexpected file: "+path)
				return nil
			}
			if !d.Type().IsRegular() {
				diffs = append(diffs, "not a regular file: "+path)
				return nil
			}
			actual, err := os.ReadFile(path)
			if err != nil {
				diffs = append(diffs, fmt.Sprintf("cannot read %s: %v", path, err))
				return nil
			}
			if !bytes.Equal(actual, exp) {
				diffs = append(diffs, "content differs: "+path)
			}
			return nil
		})
		_ = walkErr
	}
	for _, rel := range sortedKeys(expected) {
		if seen[rel] {
			continue
		}
		path := filepath.Join(root, filepath.FromSlash(rel))
		if info, err := os.Stat(path); err == nil {
			if !info.Mode().IsRegular() {
				diffs = append(diffs, "not a regular file: "+path)
			} else {
				diffs = append(diffs, "content differs: "+path)
			}
		} else {
			diffs = append(diffs, "missing: "+path)
		}
	}
	sort.Strings(diffs)
	return diffs
}

// CheckOutputs compares the built output with the files on disk without
// writing anything. An empty result means everything matches byte-for-byte.
func CheckOutputs(outRoot, goOutRoot string, o *Output) []string {
	contentDir := filepath.Join(outRoot, "content")
	expectedContent := make(map[string][]byte, len(o.Levels)+len(o.Layers)+len(o.Minimaps)+2)
	for rel, data := range o.Levels {
		expectedContent[rel] = data
	}
	for rel, data := range o.Layers {
		expectedContent[rel] = data
	}
	for rel, data := range o.Minimaps {
		expectedContent[rel] = data
	}
	expectedContent["manifest.json"] = o.ManifestJSON
	expectedContent["gameplay.json"] = o.GameplayJSON
	expectedContent["build_info.json"] = o.BuildInfoJSON
	managedContent := func(rel string) bool {
		return rel == "manifest.json" || rel == "gameplay.json" || rel == "build_info.json" ||
			strings.HasPrefix(rel, "levels/") ||
			strings.HasPrefix(rel, "layers/") ||
			strings.HasPrefix(rel, "minimap/")
	}
	// `godot --import` writes *.import sidecars next to every PNG, including
	// the generated layers/minimaps, so they must not be reported as stale.
	diffs := compareManagedTree(contentDir, expectedContent, managedContent, isGodotMeta)

	expectedAssets := o.Assets
	diffs = append(diffs, compareManagedTree(filepath.Join(outRoot, "assets"), expectedAssets,
		func(string) bool { return true }, isGodotMeta)...)

	expectedEmbedded := map[string][]byte{
		"manifest.json":   o.ManifestJSON,
		"gameplay.json":   o.GameplayJSON,
		"build_info.json": o.BuildInfoJSON,
	}
	diffs = append(diffs, compareEmbedded(goOutRoot, expectedEmbedded)...)
	sort.Strings(diffs)
	return diffs
}

func compareEmbedded(goOutRoot string, expected map[string][]byte) []string {
	var diffs []string
	for _, rel := range sortedKeys(expected) {
		path := filepath.Join(goOutRoot, rel)
		actual, err := os.ReadFile(path)
		if err != nil {
			if os.IsNotExist(err) {
				diffs = append(diffs, "missing: "+path)
			} else {
				diffs = append(diffs, fmt.Sprintf("cannot read %s: %v", path, err))
			}
			continue
		}
		if !bytes.Equal(actual, expected[rel]) {
			diffs = append(diffs, "content differs: "+path)
		}
	}
	return diffs
}
