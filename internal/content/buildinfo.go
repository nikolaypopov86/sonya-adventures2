package content

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"sort"
	"strconv"
	"strings"

	"github.com/nikolaypopov86/sonya-adventures2/internal/buildinfo"
)

// BuildInfo is content/build_info.json: the compatibility descriptor shared by
// the Godot build and the embedded Go sidecar. It is generated after the
// content fingerprint and is deliberately not part of that fingerprint, so
// there is no self-reference.
type BuildInfo struct {
	Schema             int    `json:"schema"`
	ContentVersion     string `json:"content_version"`
	ContentFingerprint string `json:"content_fingerprint"`
	AppBuildID         string `json:"app_build_id"`
}

const buildInfoSchema = 1

// AppBuildID derives the release build identifier. It depends only on the
// release version, the sidecar protocol version and the content source label,
// never on the platform binary, so Windows/Linux/macOS of one release agree.
func AppBuildID(source LockSource) string {
	id := fmt.Sprintf("%s+protocol.%d", buildinfo.AppVersion, buildinfo.ProtocolVersion)
	if commit := strings.TrimSpace(source.Commit); commit != "" {
		id += "+" + commit
	}
	return id
}

// NewBuildInfo assembles the descriptor for a built content set.
func NewBuildInfo(fingerprint string, source LockSource) BuildInfo {
	return BuildInfo{
		Schema:             buildInfoSchema,
		ContentVersion:     strconv.Itoa(formatVersion),
		ContentFingerprint: fingerprint,
		AppBuildID:         AppBuildID(source),
	}
}

// ValidateBuildInfo checks that a descriptor is structurally usable. It is
// used on embedded data and by tests of generated files.
func ValidateBuildInfo(info BuildInfo) error {
	if info.Schema != buildInfoSchema {
		return fmt.Errorf("build_info: unsupported schema %d (want %d)", info.Schema, buildInfoSchema)
	}
	if info.ContentVersion == "" {
		return fmt.Errorf("build_info: content_version is empty")
	}
	if len(info.ContentFingerprint) != 64 {
		return fmt.Errorf("build_info: content_fingerprint must be a 64-char sha256 hex string, got %q", info.ContentFingerprint)
	}
	if _, err := hex.DecodeString(info.ContentFingerprint); err != nil {
		return fmt.Errorf("build_info: content_fingerprint is not hex: %w", err)
	}
	if info.AppBuildID == "" {
		return fmt.Errorf("build_info: app_build_id is empty")
	}
	return nil
}

// fingerprintEntry is one logical file participating in the fingerprint.
type fingerprintEntry struct {
	path string
	hash string
}

// contentFingerprint hashes the canonical sorted list of (logical path,
// sha256(content)) pairs. Paths are slash-separated and independent of the
// host OS. It covers gameplay.json, manifest.json, every level JSON and every
// managed runtime asset (output assets include the generated palette PNGs); it
// never covers Godot .import/.uid sidecars, render layers, minimaps or
// build_info.json itself.
func contentFingerprint(gameplayJSON, manifestJSON []byte, levels, assets map[string][]byte) string {
	entries := make([]fingerprintEntry, 0, len(levels)+len(assets)+2)
	add := func(logicalPath string, data []byte) {
		sum := sha256.Sum256(data)
		entries = append(entries, fingerprintEntry{path: logicalPath, hash: hex.EncodeToString(sum[:])})
	}
	add("content/gameplay.json", gameplayJSON)
	add("content/manifest.json", manifestJSON)
	for rel, data := range levels {
		add("content/"+rel, data)
	}
	for rel, data := range assets {
		add("assets/"+rel, data)
	}
	sort.Slice(entries, func(i, j int) bool { return entries[i].path < entries[j].path })
	h := sha256.New()
	for _, e := range entries {
		// "<path> NUL <sha256hex> LF" cannot collide across different paths
		// because the path is NUL-terminated and contains no NUL bytes.
		fmt.Fprintf(h, "%s\x00%s\n", e.path, e.hash)
	}
	return hex.EncodeToString(h.Sum(nil))
}
