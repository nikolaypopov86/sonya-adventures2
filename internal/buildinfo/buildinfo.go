// Package buildinfo holds the release identity shared by the sidecar and the
// content pipeline. app_build_id must be identical for every OS of one release,
// so it is derived from these constants and the content source label only, never
// from a platform binary hash.
package buildinfo

// AppVersion is the user-visible game version of this release.
const AppVersion = "0.6.0"

// ProtocolVersion is the Go sidecar JSON Lines protocol version. The LAN
// protocol carries its own version (see godot/net/net_protocol.gd) and is
// checked independently.
const ProtocolVersion = 3
