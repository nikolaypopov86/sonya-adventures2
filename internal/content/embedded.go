package content

import (
	_ "embed"

	"github.com/nikolaypopov86/sonya-adventures2/internal/game"
)

// The two generated JSON files are the only content embedded in the server
// binary; level data and textures stay in godot/content and godot/assets.
//
//go:embed embedded/manifest.json
var embeddedManifestJSON []byte

//go:embed embedded/gameplay.json
var embeddedGameplayJSON []byte

// EmbeddedManifest returns the manifest compiled into the binary. The result
// implements game.Manifest.
func EmbeddedManifest() (*Manifest, error) {
	return parseManifest(embeddedManifestJSON)
}

// EmbeddedRules returns the gameplay rules compiled into the binary.
func EmbeddedRules() (game.Rules, error) {
	return parseRules(embeddedGameplayJSON)
}
