package content

import (
	_ "embed"
	"encoding/json"
	"fmt"

	"github.com/nikolaypopov86/sonya-adventures2/internal/game"
)

// The three generated JSON files are the only content embedded in the server
// binary; level data and textures stay in godot/content and godot/assets.
//
//go:embed embedded/manifest.json
var embeddedManifestJSON []byte

//go:embed embedded/gameplay.json
var embeddedGameplayJSON []byte

//go:embed embedded/build_info.json
var embeddedBuildInfoJSON []byte

// EmbeddedManifest returns the manifest compiled into the binary. The result
// implements game.Manifest.
func EmbeddedManifest() (*Manifest, error) {
	return parseManifest(embeddedManifestJSON)
}

// EmbeddedRules returns the gameplay rules compiled into the binary.
func EmbeddedRules() (game.Rules, error) {
	return parseRules(embeddedGameplayJSON)
}

// EmbeddedBuildInfo returns the content fingerprint and release build id
// compiled into the binary. hello v2 reports them so the host can verify that
// the sidecar and the Godot content belong to the same release.
func EmbeddedBuildInfo() (BuildInfo, error) {
	var info BuildInfo
	if err := json.Unmarshal(embeddedBuildInfoJSON, &info); err != nil {
		return BuildInfo{}, fmt.Errorf("embedded build_info.json: %w", err)
	}
	if err := ValidateBuildInfo(info); err != nil {
		return BuildInfo{}, err
	}
	return info, nil
}
