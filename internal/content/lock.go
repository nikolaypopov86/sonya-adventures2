package content

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
)

const lockFileName = "source.lock"

// LockSource identifies the upstream repository the content snapshot came from.
type LockSource struct {
	Repo   string `json:"repo"`
	Branch string `json:"branch"`
	Commit string `json:"commit"`
}

type LockFile struct {
	Path   string `json:"path"`
	SHA256 string `json:"sha256"`
	Size   int64  `json:"size"`
}

// SourceLock is content-src/source.lock.
type SourceLock struct {
	FormatVersion int        `json:"format_version"`
	Source        LockSource `json:"source"`
	Files         []LockFile `json:"files"`
}

// DefaultLockSource is the baseline upstream of the migration.
var DefaultLockSource = LockSource{Repo: "sonya-adventures", Branch: "refactor/architecture", Commit: "cea9def"}

// listSourceFiles returns all regular files under root except source.lock,
// using slash-separated relative paths sorted lexicographically.
func listSourceFiles(root string) ([]string, error) {
	var rels []string
	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if d.IsDir() || !d.Type().IsRegular() {
			return nil
		}
		rel, err := filepath.Rel(root, path)
		if err != nil {
			return err
		}
		rel = filepath.ToSlash(rel)
		if rel == lockFileName {
			return nil
		}
		rels = append(rels, rel)
		return nil
	})
	if err != nil {
		return nil, err
	}
	sort.Strings(rels)
	return rels, nil
}

// BuildLock hashes every file in srcDir (except source.lock).
func BuildLock(srcDir string, source LockSource) (*SourceLock, error) {
	root, err := filepath.Abs(srcDir)
	if err != nil {
		return nil, err
	}
	rels, err := listSourceFiles(root)
	if err != nil {
		return nil, fmt.Errorf("source.lock: list %q: %w", srcDir, err)
	}
	lock := &SourceLock{FormatVersion: 1, Source: source, Files: []LockFile{}}
	for _, rel := range rels {
		data, err := os.ReadFile(filepath.Join(root, filepath.FromSlash(rel)))
		if err != nil {
			return nil, fmt.Errorf("source.lock: read %s: %w", rel, err)
		}
		sum := sha256.Sum256(data)
		lock.Files = append(lock.Files, LockFile{
			Path:   rel,
			SHA256: hex.EncodeToString(sum[:]),
			Size:   int64(len(data)),
		})
	}
	return lock, nil
}

// WriteLock writes srcDir/source.lock with deterministic JSON formatting.
func WriteLock(srcDir string, lock *SourceLock) error {
	data, err := marshalJSON(lock)
	if err != nil {
		return fmt.Errorf("source.lock: encode: %w", err)
	}
	if err := os.WriteFile(filepath.Join(srcDir, lockFileName), data, 0o644); err != nil {
		return fmt.Errorf("source.lock: write: %w", err)
	}
	return nil
}

// ReadLock reads and minimally validates srcDir/source.lock.
func ReadLock(srcDir string) (*SourceLock, error) {
	data, err := os.ReadFile(filepath.Join(srcDir, lockFileName))
	if err != nil {
		return nil, fmt.Errorf("source.lock: %w", err)
	}
	var lock SourceLock
	if err := json.Unmarshal(data, &lock); err != nil {
		return nil, fmt.Errorf("source.lock: invalid JSON: %w", err)
	}
	if lock.FormatVersion != 1 {
		return nil, fmt.Errorf("source.lock: unsupported format_version %d (expected 1)", lock.FormatVersion)
	}
	return &lock, nil
}

// VerifyLock checks that every file listed in source.lock exists with the
// recorded size and SHA-256, and that no unlisted files exist in the source.
func VerifyLock(srcDir string) (*SourceLock, error) {
	lock, err := ReadLock(srcDir)
	if err != nil {
		return nil, err
	}
	root, err := filepath.Abs(srcDir)
	if err != nil {
		return nil, err
	}
	actual, err := listSourceFiles(root)
	if err != nil {
		return nil, fmt.Errorf("source.lock: list %q: %w", srcDir, err)
	}
	actualSet := make(map[string]bool, len(actual))
	for _, rel := range actual {
		actualSet[rel] = true
	}
	declared := make(map[string]LockFile, len(lock.Files))
	var problems []string
	for _, file := range lock.Files {
		if _, duplicate := declared[file.Path]; duplicate {
			problems = append(problems, fmt.Sprintf("duplicate entry %q", file.Path))
			continue
		}
		declared[file.Path] = file
	}
	for _, rel := range actual {
		entry, ok := declared[rel]
		if !ok {
			problems = append(problems, fmt.Sprintf("file not listed in source.lock: %s", rel))
			continue
		}
		data, err := os.ReadFile(filepath.Join(root, filepath.FromSlash(rel)))
		if err != nil {
			problems = append(problems, fmt.Sprintf("cannot read %s: %v", rel, err))
			continue
		}
		if int64(len(data)) != entry.Size {
			problems = append(problems, fmt.Sprintf("size mismatch for %s: lock %d, actual %d", rel, entry.Size, len(data)))
		}
		sum := sha256.Sum256(data)
		if hex.EncodeToString(sum[:]) != entry.SHA256 {
			problems = append(problems, fmt.Sprintf("sha256 mismatch for %s", rel))
		}
	}
	for _, file := range lock.Files {
		if !actualSet[file.Path] {
			problems = append(problems, fmt.Sprintf("file listed in source.lock is missing: %s", file.Path))
		}
	}
	if len(problems) > 0 {
		sort.Strings(problems)
		if len(problems) > 12 {
			problems = append(problems[:12], fmt.Sprintf("... and %d more", len(problems)-12))
		}
		return nil, fmt.Errorf("source.lock verification failed: %s", strings.Join(problems, "; "))
	}
	return lock, nil
}

// DetectGitSource derives origin metadata from the git repository that
// contains dir. It returns ok=false when git is unavailable or dir is not in a
// repository (callers then keep the default metadata).
func DetectGitSource(dir string) (LockSource, bool) {
	read := func(args ...string) (string, bool) {
		cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
		out, err := cmd.Output()
		if err != nil {
			return "", false
		}
		value := strings.TrimSpace(string(out))
		if value == "" {
			return "", false
		}
		return value, true
	}
	top, ok := read("rev-parse", "--show-toplevel")
	if !ok {
		return LockSource{}, false
	}
	branch, ok := read("rev-parse", "--abbrev-ref", "HEAD")
	if !ok {
		return LockSource{}, false
	}
	commit, ok := read("rev-parse", "--short=7", "HEAD")
	if !ok {
		return LockSource{}, false
	}
	return LockSource{Repo: filepath.Base(filepath.Clean(top)), Branch: branch, Commit: commit}, true
}

func pathWithin(child, parent string) bool {
	child = filepath.Clean(child)
	parent = filepath.Clean(parent)
	if child == parent {
		return true
	}
	return strings.HasPrefix(child, parent+string(filepath.Separator))
}

func removeEmptyDirs(root string) {
	var dirs []string
	_ = filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil || path == root {
			return nil
		}
		if d.IsDir() {
			dirs = append(dirs, path)
		}
		return nil
	})
	sort.Slice(dirs, func(i, j int) bool { return len(dirs[i]) > len(dirs[j]) })
	for _, dir := range dirs {
		_ = os.Remove(dir) // fails (harmlessly) unless empty
	}
}

// SyncSource copies the allowed files (maps/map_1..23.tmx, tilesets/**,
// fonts/**, sounds/**, misc/**) from the upstream data directory into the
// content source directory, removes stale files, and returns the upstream
// metadata for the lock file. The caller writes the lock.
func SyncSource(dataDir, srcDir string) (LockSource, error) {
	dataRoot, err := filepath.Abs(dataDir)
	if err != nil {
		return LockSource{}, err
	}
	info, err := os.Stat(dataRoot)
	if err != nil || !info.IsDir() {
		return LockSource{}, fmt.Errorf("source data directory %q is not accessible", dataDir)
	}
	if mapsInfo, err := os.Stat(filepath.Join(dataRoot, "maps")); err != nil || !mapsInfo.IsDir() {
		return LockSource{}, fmt.Errorf("%q does not look like the source data directory (missing maps/)", dataDir)
	}
	srcRoot, err := filepath.Abs(srcDir)
	if err != nil {
		return LockSource{}, err
	}
	// Never let a sync modify or delete the upstream data directory.
	if pathWithin(srcRoot, dataRoot) || pathWithin(dataRoot, srcRoot) {
		return LockSource{}, fmt.Errorf("refusing to sync %q into %q: source and destination overlap", dataDir, srcDir)
	}

	allowed := make(map[string]string)
	for n := 1; n <= levelCount; n++ {
		name := fmt.Sprintf("map_%d.tmx", n)
		path := filepath.Join(dataRoot, "maps", name)
		st, err := os.Stat(path)
		if err == nil && st.Mode().IsRegular() {
			allowed["maps/"+name] = path
		}
	}
	for _, dir := range []string{"tilesets", "fonts", "sounds", "misc"} {
		root := filepath.Join(dataRoot, dir)
		if st, err := os.Stat(root); err != nil || !st.IsDir() {
			return LockSource{}, fmt.Errorf("source data directory is missing %s/", dir)
		}
		err := filepath.WalkDir(root, func(path string, d fs.DirEntry, walkErr error) error {
			if walkErr != nil {
				return walkErr
			}
			if d.IsDir() || !d.Type().IsRegular() {
				return nil
			}
			rel, err := filepath.Rel(dataRoot, path)
			if err != nil {
				return err
			}
			allowed[filepath.ToSlash(rel)] = path
			return nil
		})
		if err != nil {
			return LockSource{}, fmt.Errorf("walk %s: %w", dir, err)
		}
	}
	if err := os.MkdirAll(srcRoot, 0o755); err != nil {
		return LockSource{}, err
	}
	// Remove stale files from the destination (keep source.lock; it is
	// rewritten by the caller).
	err = filepath.WalkDir(srcRoot, func(path string, d fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if d.IsDir() || !d.Type().IsRegular() {
			return nil
		}
		rel, err := filepath.Rel(srcRoot, path)
		if err != nil {
			return err
		}
		rel = filepath.ToSlash(rel)
		if rel == lockFileName {
			return nil
		}
		if _, ok := allowed[rel]; !ok {
			if err := os.Remove(path); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		return LockSource{}, fmt.Errorf("clean content source: %w", err)
	}
	rels := make([]string, 0, len(allowed))
	for rel := range allowed {
		rels = append(rels, rel)
	}
	sort.Strings(rels)
	for _, rel := range rels {
		data, err := os.ReadFile(allowed[rel])
		if err != nil {
			return LockSource{}, fmt.Errorf("read source %s: %w", rel, err)
		}
		dst := filepath.Join(srcRoot, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
			return LockSource{}, err
		}
		if err := os.WriteFile(dst, data, 0o644); err != nil {
			return LockSource{}, fmt.Errorf("write %s: %w", rel, err)
		}
	}
	removeEmptyDirs(srcRoot)
	meta := DefaultLockSource
	if detected, ok := DetectGitSource(dataRoot); ok {
		meta = detected
	}
	return meta, nil
}
