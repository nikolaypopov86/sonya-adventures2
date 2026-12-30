package data

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

// DeleteOptions controls DeleteData.
type DeleteOptions struct {
	// BootstrapPath is the bootstrap file to read and, after a successful data
	// removal, delete.
	BootstrapPath string
	// Env describes the platform and environment used for validation. The zero
	// value means the host.
	Env Env
	// AllowedRoot, when non-empty, is an extra sandbox boundary: the data
	// directory must resolve to a path strictly inside it. Tests set it to
	// t.TempDir() so even a validation regression cannot delete anything
	// outside the test's temporary directory. Production leaves it empty; the
	// validated data directory is then its own boundary.
	AllowedRoot string
}

// Outcome describes what DeleteData did.
type Outcome struct {
	BootstrapPath    string
	DataDir          string
	AlreadyGone      bool
	DataRemoved      bool
	BootstrapRemoved bool
}

// DeleteData deletes the data directory named by the bootstrap and then the
// bootstrap itself. It refuses to run unless:
//   - the bootstrap exists, parses as schema_version 1 and has a data_dir;
//   - data_dir passes ValidateDataDir;
//   - the data directory (and its symlink-resolved form) is not a symlink and
//     is a directory;
//   - the .sonya-data.json marker is present in it.
//
// The bootstrap is removed only after the data directory was removed
// successfully. On any validation or deletion error nothing else is touched,
// so the user can retry.
//
// The operation is idempotent: a missing bootstrap or an already missing data
// directory is not an error. If the data directory is gone but the bootstrap
// still exists, only the bootstrap is removed.
func DeleteData(opts DeleteOptions) (Outcome, error) {
	out := Outcome{BootstrapPath: opts.BootstrapPath}
	if strings.TrimSpace(opts.BootstrapPath) == "" {
		return out, errors.New("delete data: bootstrap path is empty")
	}

	b, err := ReadBootstrap(opts.BootstrapPath)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			out.AlreadyGone = true
			return out, nil
		}
		return out, err
	}
	out.DataDir = b.DataDir

	env := opts.Env.withDefaults()
	if err := ValidateDataDir(b.DataDir, env); err != nil {
		return out, err
	}
	info, err := os.Lstat(b.DataDir)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			// The data is already gone. Clean up the dangling bootstrap so a
			// second run is a no-op.
			out.AlreadyGone = true
			if err := removeIfExists(opts.BootstrapPath); err != nil {
				return out, fmt.Errorf("remove bootstrap %q: %w", opts.BootstrapPath, err)
			}
			out.BootstrapRemoved = true
			return out, nil
		}
		return out, fmt.Errorf("inspect data directory %q: %w", b.DataDir, err)
	}
	if info.Mode()&os.ModeSymlink != 0 {
		return out, fmt.Errorf("%w: data directory %q is a symbolic link; remove it manually if it is really the data directory", ErrForbiddenPath, b.DataDir)
	}
	if !info.IsDir() {
		return out, fmt.Errorf("%w: data directory %q is not a directory", ErrForbiddenPath, b.DataDir)
	}

	// Intermediate symlinks (e.g. /tmp/link -> $HOME) must not redirect the
	// delete into a protected directory. Resolve and validate again.
	resolved, err := filepath.EvalSymlinks(b.DataDir)
	if err != nil {
		if !errors.Is(err, fs.ErrNotExist) {
			return out, fmt.Errorf("resolve data directory %q: %w", b.DataDir, err)
		}
	} else if !samePath(resolved, b.DataDir) {
		if err := ValidateDataDir(resolved, env); err != nil {
			return out, fmt.Errorf("resolved data directory: %w", err)
		}
	}

	marked, err := HasMarker(b.DataDir)
	if err != nil {
		return out, err
	}
	if !marked {
		return out, fmt.Errorf("%w: %s was not found in %q; refusing to delete it", ErrMissingMarker, MarkerFile, b.DataDir)
	}

	root := opts.AllowedRoot
	if root == "" {
		// The validated data directory is its own boundary. SafeRemoveAll
		// still refuses anything that resolves outside of it.
		root = filepath.Dir(b.DataDir)
	}
	if err := SafeRemoveAll(root, b.DataDir); err != nil {
		return out, err
	}
	out.DataRemoved = true

	if err := removeIfExists(opts.BootstrapPath); err != nil {
		return out, fmt.Errorf("remove bootstrap %q: %w", opts.BootstrapPath, err)
	}
	out.BootstrapRemoved = true
	return out, nil
}

// SafeRemoveAll recursively removes target only if it resolves to a path
// strictly inside allowedRoot. target == allowedRoot, ".." escapes, sibling
// directories sharing a name prefix and symlinked parents that point outside
// the root are all refused. If target does not exist, SafeRemoveAll returns
// nil (nothing to remove).
//
// os.RemoveAll removes a symlink at target itself without following it.
func SafeRemoveAll(allowedRoot, target string) error {
	if strings.TrimSpace(allowedRoot) == "" {
		return fmt.Errorf("%w: allowed root is empty", ErrOutsideAllowedRoot)
	}
	if strings.TrimSpace(target) == "" {
		return fmt.Errorf("%w: target is empty", ErrOutsideAllowedRoot)
	}

	rootAbs, err := filepath.Abs(allowedRoot)
	if err != nil {
		return fmt.Errorf("resolve allowed root %q: %w", allowedRoot, err)
	}
	rootResolved, err := filepath.EvalSymlinks(rootAbs)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			// A root that does not exist cannot contain the target.
			return fmt.Errorf("%w: allowed root %q does not exist", ErrOutsideAllowedRoot, allowedRoot)
		}
		return fmt.Errorf("resolve allowed root %q: %w", allowedRoot, err)
	}

	targetAbs, err := filepath.Abs(target)
	if err != nil {
		return fmt.Errorf("resolve target %q: %w", target, err)
	}
	// Resolve the parent's symlinks (the target itself is removed, not
	// followed). A missing parent means the target does not exist.
	parentResolved, err := filepath.EvalSymlinks(filepath.Dir(targetAbs))
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return nil
		}
		return fmt.Errorf("resolve parent of %q: %w", target, err)
	}
	final := filepath.Join(parentResolved, filepath.Base(targetAbs))

	rel, err := filepath.Rel(rootResolved, final)
	if err != nil {
		return fmt.Errorf("%w: %q is not inside %q", ErrOutsideAllowedRoot, target, allowedRoot)
	}
	if rel == "." || rel == ".." || strings.HasPrefix(rel, ".."+string(os.PathSeparator)) || filepath.IsAbs(rel) {
		return fmt.Errorf("%w: %q is not inside %q", ErrOutsideAllowedRoot, target, allowedRoot)
	}
	if err := os.RemoveAll(final); err != nil {
		return fmt.Errorf("remove %q: %w", final, err)
	}
	return nil
}

func removeIfExists(file string) error {
	if err := os.Remove(file); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return nil
}

func samePath(a, b string) bool {
	aa, errA := filepath.Abs(a)
	bb, errB := filepath.Abs(b)
	if errA == nil && errB == nil {
		return aa == bb
	}
	return a == b
}
