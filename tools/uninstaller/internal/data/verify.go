package data

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"strings"
)

// VerifyOptions controls VerifyBootstrap.
type VerifyOptions struct {
	BootstrapPath string
	Env           Env
}

// VerifyResult is a read-only report about a bootstrap and its data directory.
type VerifyResult struct {
	BootstrapPath    string
	BootstrapPresent bool
	DataDir          string
	DataDirExists    bool
	MarkerPresent    bool
}

// VerifyBootstrap inspects the bootstrap and its data directory without
// changing anything. It is used by the uninstaller's test mode with
// --keep-data to check that the data that is supposed to be preserved is
// readable and valid. A missing bootstrap or a missing data directory is not
// an error; a malformed bootstrap or an invalid data directory path is.
func VerifyBootstrap(opts VerifyOptions) (VerifyResult, error) {
	res := VerifyResult{BootstrapPath: opts.BootstrapPath}
	if strings.TrimSpace(opts.BootstrapPath) == "" {
		return res, errors.New("verify bootstrap: bootstrap path is empty")
	}

	b, err := ReadBootstrap(opts.BootstrapPath)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return res, nil
		}
		return res, err
	}
	res.BootstrapPresent = true
	res.DataDir = b.DataDir

	if err := ValidateDataDir(b.DataDir, opts.Env); err != nil {
		return res, err
	}

	info, err := os.Stat(b.DataDir)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return res, nil
		}
		return res, fmt.Errorf("inspect data directory %q: %w", b.DataDir, err)
	}
	if !info.IsDir() {
		return res, fmt.Errorf("data directory %q is not a directory", b.DataDir)
	}
	res.DataDirExists = true

	marked, err := HasMarker(b.DataDir)
	if err != nil {
		return res, err
	}
	res.MarkerPresent = marked
	return res, nil
}
