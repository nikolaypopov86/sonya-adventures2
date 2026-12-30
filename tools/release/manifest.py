#!/usr/bin/env python3
"""Builds release-manifest.json and SHA256SUMS from a finished dist/ directory.

Inputs:
  --dist    directory with final release artifacts
  --parts   directory with JSON fragments written by record_artifact()
  --root    repository root (for icon metadata / build_info.json)
  --version expected version
  --out     path of release-manifest.json (default <dist>/release-manifest.json)
  --sums    path of SHA256SUMS (default <dist>/SHA256SUMS)
  --sign-requested 0|1 (informational)
  --require-signing 0|1 (fail unless every artifact is recorded as signed)

Only stdlib Python 3 is used, so the script runs both in the Debian/Ubuntu
release container and on the macOS runner.
"""

import argparse
import datetime
import hashlib
import json
import os
import subprocess
import sys

EXPECTED_KINDS = {
    "windows": {"msi"},
    "linux": {"appimage", "deb", "uninstaller"},
    "macos": {"pkg", "dmg", "appzip"},
}
MANIFEST_NAME = "release-manifest.json"
SUMS_NAME = "SHA256SUMS"
MINIMUM_OS = {
    "windows": "10 (x86_64)",
    "macos": "11.0 (universal: arm64 + x86_64)",
    "linux": "glibc 2.36+ (Debian 12 / Ubuntu 22.04+), x86_64",
}
ICON_SOURCE = "paw.png"
ICON_EXTENSIONS = (".png", ".ico", ".icns")


def fail(message: str) -> None:
    print("manifest: ERROR: " + message, file=sys.stderr)
    sys.exit(1)


def sha256_file(path: str) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def load_json(path: str):
    with open(path, "r", encoding="utf-8") as fh:
        return json.load(fh)


def release_commit(root: str) -> str:
    try:
        out = subprocess.check_output(
            ["git", "-C", root, "rev-parse", "--short", "HEAD"],
            stderr=subprocess.DEVNULL,
        )
        return out.decode("utf-8").strip() or "unknown"
    except Exception:
        return "unknown"


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--dist", required=True)
    parser.add_argument("--parts", required=True)
    parser.add_argument("--root", required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--out", default="")
    parser.add_argument("--sums", default="")
    parser.add_argument("--sign-requested", type=int, default=0)
    parser.add_argument("--require-signing", type=int, default=0)
    args = parser.parse_args()

    dist = os.path.abspath(args.dist)
    parts = os.path.abspath(args.parts)
    root = os.path.abspath(args.root)
    if not os.path.isdir(dist):
        fail("dist directory does not exist: " + dist)

    fragments = []
    if os.path.isdir(parts):
        for name in sorted(os.listdir(parts)):
            if name.endswith(".json"):
                path = os.path.join(parts, name)
                try:
                    fragments.append(load_json(path))
                except Exception as exc:  # noqa: BLE001
                    fail("cannot parse manifest fragment %s: %s" % (path, exc))

    artifacts = {}
    for rec in fragments:
        for key in ("name", "platform", "arch", "kind", "size", "sha256"):
            if key not in rec:
                fail("manifest fragment is missing %r: %r" % (key, rec))
        name = rec["name"]
        if os.path.basename(name) != name:
            fail("artifact name must be a plain file name: %r" % name)
        artifacts[name] = rec
    if not artifacts:
        fail("no artifacts recorded in %s (nothing was built or the fragments were not uploaded)" % parts)

    sums_path = os.path.abspath(args.sums or os.path.join(dist, SUMS_NAME))
    manifest_path = os.path.abspath(args.out or os.path.join(dist, MANIFEST_NAME))
    ignored = {SUMS_NAME}
    if os.path.dirname(manifest_path) == dist:
        ignored.add(os.path.basename(manifest_path))

    present = []
    for name in sorted(os.listdir(dist)):
        path = os.path.join(dist, name)
        if os.path.isdir(path):
            fail("unexpected directory in dist/: " + name)
        if name in ignored:
            continue
        present.append(name)

    problems = []
    for name in present:
        rec = artifacts.get(name)
        path = os.path.join(dist, name)
        size = os.path.getsize(path)
        if size == 0:
            problems.append("empty file in dist/: " + name)
            continue
        if rec is None:
            problems.append("file in dist/ has no manifest fragment: " + name)
            continue
        if int(rec["size"]) != size:
            problems.append("size mismatch for %s (recorded %s, actual %s)" % (name, rec["size"], size))
        if rec["sha256"] != sha256_file(path):
            problems.append("sha256 mismatch for " + name)
    for name in sorted(artifacts):
        if name not in present:
            problems.append("manifest fragment references a missing file: " + name)
    if problems:
        for problem in problems:
            print("manifest: ERROR: " + problem, file=sys.stderr)
        fail("dist/ and its manifest fragments are inconsistent")

    # Platform completeness: every target platform present in dist must carry
    # all of its expected kinds (e.g. a partial Linux build is an error).
    platforms_present = {}
    for rec in artifacts.values():
        platforms_present.setdefault(rec["platform"], set()).add(rec["kind"])
    for platform, kinds in sorted(platforms_present.items()):
        expected = EXPECTED_KINDS.get(platform)
        if expected is None:
            fail("unknown platform in manifest fragment: " + platform)
        missing = expected - kinds
        if missing:
            fail("platform %s is missing artifacts of kind(s): %s" % (platform, ", ".join(sorted(missing))))

    unsigned = [rec["name"] for rec in artifacts.values() if not rec.get("signed", False)]
    unnotarized_macos = [
        rec["name"]
        for rec in artifacts.values()
        if rec["platform"] == "macos" and not rec.get("notarized", False)
    ]
    if args.require_signing and unsigned:
        fail("signing is required but these artifacts are unsigned: " + ", ".join(sorted(unsigned)))

    icon_source_path = os.path.join(root, ICON_SOURCE)
    if not os.path.isfile(icon_source_path):
        fail("icon source not found: " + icon_source_path)
    icons = []
    base = os.path.join(root, "godot", "icons")
    if os.path.isdir(base):
        for dirpath, _dirnames, filenames in os.walk(base):
            for filename in sorted(filenames):
                if not filename.lower().endswith(ICON_EXTENSIONS):
                    continue
                full = os.path.join(dirpath, filename)
                rel = os.path.relpath(full, root).replace(os.sep, "/")
                icons.append({"path": rel, "size": os.path.getsize(full), "sha256": sha256_file(full)})
    paw_copy = os.path.join(root, "godot", "paw.png")
    if os.path.isfile(paw_copy):
        icons.append(
            {
                "path": "godot/paw.png",
                "size": os.path.getsize(paw_copy),
                "sha256": sha256_file(paw_copy),
            }
        )
    icons.sort(key=lambda item: item["path"])

    try:
        build_info = load_json(os.path.join(root, "godot", "content", "build_info.json"))
    except Exception as exc:  # noqa: BLE001
        fail("cannot read godot/content/build_info.json: %s" % exc)

    generated_at = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    epoch = os.environ.get("SOURCE_DATE_EPOCH", "").strip()
    if epoch.isdigit():
        generated_at = datetime.datetime.fromtimestamp(
            int(epoch), tz=datetime.timezone.utc
        ).strftime("%Y-%m-%dT%H:%M:%SZ")

    manifest = {
        "schema_version": 1,
        "name": "sonya-adventures",
        "version": args.version,
        "commit": release_commit(root),
        "app_build_id": build_info.get("app_build_id", ""),
        "content_fingerprint": build_info.get("content_fingerprint", ""),
        "generated_at": generated_at,
        "signing": {
            "requested": bool(args.sign_requested),
            "require_signing": bool(args.require_signing),
            "all_signed": not unsigned,
            "unsigned_artifacts": sorted(unsigned),
            "not_notarized_macos_artifacts": sorted(unnotarized_macos),
        },
        "minimum_os": MINIMUM_OS,
        "icon_source": {
            "path": ICON_SOURCE,
            "sha256": sha256_file(icon_source_path),
        },
        "icons": icons,
        "artifacts": [dict(artifacts[name]) for name in sorted(artifacts)],
        "files": [
            {
                "name": name,
                "size": os.path.getsize(os.path.join(dist, name)),
                "sha256": sha256_file(os.path.join(dist, name)),
            }
            for name in present
        ],
    }

    with open(manifest_path, "w", encoding="utf-8") as fh:
        json.dump(manifest, fh, ensure_ascii=False, indent=2, sort_keys=True)
        fh.write("\n")

    # SHA256SUMS covers every file in dist/ except itself, including the manifest.
    lines = []
    for name in sorted(os.listdir(dist)):
        path = os.path.join(dist, name)
        if os.path.isdir(path) or name == os.path.basename(sums_path):
            continue
        if os.path.dirname(sums_path) == dist and name == os.path.basename(sums_path):
            continue
        lines.append("%s  %s" % (sha256_file(path), name))
    with open(sums_path, "w", encoding="utf-8") as fh:
        fh.write("\n".join(lines) + ("\n" if lines else ""))

    print(
        "manifest: %s (%d artifacts, %d files, %d unsigned)"
        % (manifest_path, len(artifacts), len(present), len(unsigned))
    )
    print("manifest: %s" % sums_path)


if __name__ == "__main__":
    main()
