#!/usr/bin/env python3
"""Checks (and with --bump, updates) the release version across the repo.

The single source of truth is internal/buildinfo.AppVersion. The release
scripts read it and must refuse to build when the other version markers drift:

  * godot/project.godot                config/version
  * godot/export_presets.cfg           application/short_version / version /
                                       product_version / file_version
  * godot/content/build_info.json      app_build_id prefix ("<version>+...")
  * internal/content/embedded/build_info.json (embedded copy, must match)

Usage:
  python3 tools/release/version_tool.py check --root ROOT --version X
  python3 tools/release/version_tool.py bump  --root ROOT --version X
"""

import argparse
import json
import os
import re
import sys


def fail(message: str) -> None:
    print("version: ERROR: " + message, file=sys.stderr)
    sys.exit(1)


def version4(version: str) -> str:
    core = re.split(r"[-+]", version, maxsplit=1)[0]
    parts = core.split(".")
    while len(parts) < 3:
        parts.append("0")
    return ".".join(parts[:3]) + ".0"


def read(path: str) -> str:
    with open(path, "r", encoding="utf-8") as fh:
        return fh.read()


def write(path: str, text: str) -> None:
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(text)


def update_presets(text: str, version: str) -> str:
    v4 = version4(version)

    def repl(match: "re.Match[str]") -> str:
        key, _old = match.group(1), match.group(2)
        value = v4 if key in ("application/product_version", "application/file_version") else version
        return '%s="%s"' % (key, value)

    pattern = re.compile(
        r'^(application/(?:short_version|version|product_version|file_version))="([^"]*)"',
        re.MULTILINE,
    )
    return pattern.sub(repl, text)


def update_build_info(path: str, version: str) -> None:
    data = json.loads(read(path))
    build_id = str(data.get("app_build_id", ""))
    rest = build_id.split("+", 1)[1] if "+" in build_id else "protocol." + str(data.get("protocol", 3))
    data["app_build_id"] = version + "+" + rest
    write(path, json.dumps(data, ensure_ascii=False, indent=2) + "\n")


def check(root: str, version: str) -> None:
    problems = []

    project_path = os.path.join(root, "godot", "project.godot")
    m = re.search(r'(?m)^config/version="([^"]*)"', read(project_path))
    if not m:
        problems.append("godot/project.godot: config/version is missing")
    elif m.group(1) != version:
        problems.append(
            "godot/project.godot: config/version=%s, expected %s (run --bump)" % (m.group(1), version)
        )

    presets_path = os.path.join(root, "godot", "export_presets.cfg")
    presets = read(presets_path)
    v4 = version4(version)
    found_any = False
    for key in ("application/short_version", "application/version"):
        for value in re.findall(r"(?m)^%s=\"([^\"]*)\"" % re.escape(key), presets):
            found_any = True
            if value != version:
                problems.append(
                    "godot/export_presets.cfg: %s=%s, expected %s (run --bump)" % (key, value, version)
                )
    if not found_any:
        problems.append("godot/export_presets.cfg: no application/short_version or application/version found")
    for key in ("application/product_version", "application/file_version"):
        for value in re.findall(r"(?m)^%s=\"([^\"]*)\"" % re.escape(key), presets):
            if value not in (version, v4):
                problems.append(
                    "godot/export_presets.cfg: %s=%s, expected %s or %s (run --bump)"
                    % (key, value, version, v4)
                )

    for rel in ("godot/content/build_info.json", "internal/content/embedded/build_info.json"):
        path = os.path.join(root, rel)
        if not os.path.isfile(path):
            problems.append(rel + ": missing")
            continue
        try:
            data = json.loads(read(path))
        except Exception as exc:  # noqa: BLE001
            problems.append("%s: invalid JSON (%s)" % (rel, exc))
            continue
        build_id = str(data.get("app_build_id", ""))
        if not build_id.startswith(version + "+"):
            problems.append(
                "%s: app_build_id=%s does not start with %s+ (run --bump)"
                % (rel, build_id, version)
            )
    godot_bi = os.path.join(root, "godot", "content", "build_info.json")
    embedded_bi = os.path.join(root, "internal", "content", "embedded", "build_info.json")
    if os.path.isfile(godot_bi) and os.path.isfile(embedded_bi):
        try:
            if json.loads(read(godot_bi)) != json.loads(read(embedded_bi)):
                problems.append(
                    "godot/content/build_info.json and internal/content/embedded/build_info.json differ"
                )
        except Exception:  # noqa: BLE001
            pass

    if problems:
        for problem in problems:
            print("version: ERROR: " + problem, file=sys.stderr)
        fail("version markers are out of sync with internal/buildinfo.AppVersion=" + version)
    print("version: OK (%s) across project.godot, export_presets.cfg and build_info.json" % version)


def bump(root: str, version: str) -> None:
    project_path = os.path.join(root, "godot", "project.godot")
    text = read(project_path)
    text, count = re.subn(
        r'(?m)^(config/version)="([^"]*)"', lambda m: '%s="%s"' % (m.group(1), version), text
    )
    if count != 1:
        fail("godot/project.godot: expected exactly one config/version line")
    write(project_path, text)

    presets_path = os.path.join(root, "godot", "export_presets.cfg")
    write(presets_path, update_presets(read(presets_path), version))

    for rel in ("godot/content/build_info.json", "internal/content/embedded/build_info.json"):
        path = os.path.join(root, rel)
        if not os.path.isfile(path):
            fail(rel + " is missing")
        update_build_info(path, version)

    print("version: bumped version markers to %s (content fingerprint is unchanged)" % version)
    check(root, version)


def main() -> None:
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)
    for name in ("check", "bump"):
        p = sub.add_parser(name)
        p.add_argument("--root", required=True)
        p.add_argument("--version", required=True)
    args = parser.parse_args()
    if args.command == "check":
        check(os.path.abspath(args.root), args.version)
    else:
        bump(os.path.abspath(args.root), args.version)


if __name__ == "__main__":
    main()
