#!/usr/bin/env python3
"""Verify the generated icons and their wiring into the Godot project.

Runs with the Python 3 standard library only, from any directory::

    python3 tools/release/check_icons.py

Everything is checked against the repository-root ``paw.png``, which is the only
allowed icon source.  Exit code 0 means all checks passed; otherwise the
failures are listed on stderr and the exit code is 1.

Checks:
  * paw.png exists in the repository root and is a supported PNG;
  * godot/paw.png is a byte-identical copy of paw.png;
  * every generated icon (ICO, ICNS, hicolor PNGs) exists and is byte-for-byte
    what gen_icons.py produces from paw.png right now (catches stale or
    hand-edited icons and proves the generator is deterministic);
  * hicolor PNGs are 8-bit RGBA, have the right dimensions, keep the alpha
    channel and are pixel-identical to nearest-neighbour-scaled paw.png; the
    32 px output equals the 32x32 source pixels exactly;
  * icon.ico has PNG entries for 16/24/32/48/64/128/256 px (256 stored as 0),
    each payload has the right dimensions and pixels, 32 bpp, and the payloads
    tile the file without gaps;
  * icon.icns is a valid container with the Apple OSTypes for an iconset
    16..1024 px @1x/@2x (icp4, icp5, icp6, ic07, ic08, ic09, ic10, ic11, ic12,
    ic13, ic14) and each PNG payload has the right dimensions and pixels;
  * godot/project.godot [application] config/icon == "res://paw.png" and that
    file is the byte-identical copy;
  * godot/export_presets.cfg: all presets have binary_format/embed_pck=true;
    Linux stays x86_64 and has no preset icon (hicolor is the Linux icon);
    Windows Desktop uses res://icons/icon.ico, modifies resources, uses
    nearest interpolation, carries the Sonya Adventures metadata with versions
    derived from project.godot, and disables Godot code signing; macOS is
    universal, uses res://icons/icon.icns, keeps bundle id
    com.sonya.adventures2, versions match project.godot and Godot code signing
    is disabled;
  * no icon files other than the generated set exist in godot/icons/ or as
    .ico/.icns files under godot/ (one canonical set: godot/icons/; nothing is
    copied to tools/release/icons/).
"""

from __future__ import annotations

import hashlib
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO_ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))

import gen_icons  # noqa: E402  (same-directory helper module)

PRODUCT_NAME = "Sonya Adventures"
BUNDLE_ID = "com.sonya.adventures2"
RES_ICON_WINDOWS = "res://icons/icon.ico"
RES_ICON_MACOS = "res://icons/icon.icns"
RES_ICON_PROJECT = "res://paw.png"


def parse_godot_cfg(path):
    """Parse the flat ``[section]`` / ``key=value`` text of a Godot cfg file."""
    sections = {}
    current = None
    with Path(path).open("r", encoding="utf-8") as handle:
        for raw in handle:
            line = raw.strip()
            if not line or line.startswith(";"):
                continue
            if line.startswith("[") and line.endswith("]"):
                current = line[1:-1]
                sections.setdefault(current, {})
                continue
            if current is None or "=" not in line:
                continue
            key, value = line.split("=", 1)
            sections[current][key.strip()] = value.strip()
    return sections


def unquote(value):
    """Strip the optional double quotes Godot puts around string values."""
    if value is None:
        return None
    value = value.strip()
    if len(value) >= 2 and value[0] == '"' and value[-1] == '"':
        return value[1:-1]
    return value


def sha256_hex(data):
    return hashlib.sha256(data).hexdigest()


def main():
    errors = []

    def check(condition, message):
        if not condition:
            errors.append(message)
        return bool(condition)

    out_dir = REPO_ROOT / "godot"
    source_path = REPO_ROOT / "paw.png"
    if not source_path.is_file():
        print("FAIL: icon source is missing: %s" % source_path, file=sys.stderr)
        return 1
    try:
        source_bytes = source_path.read_bytes()
        source = gen_icons.load_source(source_path)
        expected = gen_icons.build_outputs(source)
    except (OSError, gen_icons.IconError) as exc:
        print("FAIL: %s: %s" % (source_path, exc), file=sys.stderr)
        return 1

    # -- 1. generated files exist and equal a fresh regeneration -------------
    matched = 0
    for rel, data in expected.items():
        path = out_dir / rel
        if not path.is_file():
            errors.append("missing generated icon: %s" % path.relative_to(REPO_ROOT))
            continue
        try:
            actual = path.read_bytes()
        except OSError as exc:
            errors.append("cannot read %s: %s" % (path.relative_to(REPO_ROOT), exc))
            continue
        if actual == data:
            matched += 1
        else:
            errors.append(
                "stale/edited icon %s: on disk %d bytes sha256 %s, regenerated from "
                "paw.png %d bytes sha256 %s (run: python3 tools/release/gen_icons.py)"
                % (
                    path.relative_to(REPO_ROOT),
                    len(actual),
                    sha256_hex(actual),
                    len(data),
                    sha256_hex(data),
                )
            )

    # -- shared PNG checker --------------------------------------------------
    scaled_cache = {}

    def scaled_rows(size):
        if size not in scaled_cache:
            scaled_cache[size] = gen_icons.scale_nearest(
                source.width, source.height, source.rows, size, size
            )
        return scaled_cache[size]

    def verify_png(label, data, size):
        """Check a generated PNG: RGBA, size, pixels/alpha vs scaled paw.png."""
        try:
            info = gen_icons.png_info(data)
            width, height, rows = gen_icons.decode_png(data)
        except gen_icons.IconError as exc:
            errors.append("%s: %s" % (label, exc))
            return None
        check(
            (width, height) == (size, size),
            "%s: expected %dx%d, got %dx%d" % (label, size, size, width, height),
        )
        check(
            info["bit_depth"] == 8
            and info["color_type"] == 6
            and info["interlace"] == 0,
            "%s: expected non-interlaced 8-bit RGBA PNG, got color type %d, "
            "%d-bit, interlace %d"
            % (label, info["color_type"], info["bit_depth"], info["interlace"]),
        )
        if (width, height) == (size, size):
            check(
                rows == scaled_rows(size),
                "%s: pixels (including alpha) differ from nearest-neighbour "
                "scaling of paw.png to %dx%d" % (label, size, size),
            )
            if size == 32:
                check(
                    rows == scaled_rows(32),
                    "%s: 32x32 pixels are not identical to paw.png" % label,
                )
        return rows

    # -- 2. godot/paw.png is the byte-identical source copy ------------------
    copy_path = out_dir / "paw.png"
    if check(copy_path.is_file(), "missing generated icon: godot/paw.png"):
        check(
            copy_path.read_bytes() == source_bytes,
            "godot/paw.png is not a byte-identical copy of root paw.png",
        )

    # -- 3. hicolor PNGs (Linux icon set) ------------------------------------
    source_alpha_values = {
        row[i] for row in source.rows for i in range(3, len(row), 4)
    }
    for size in gen_icons.HICOLOR_SIZES:
        rel = "icons/hicolor/%d/apps/%s.png" % (size, gen_icons.HICOLOR_APP_NAME)
        path = out_dir / rel
        if not check(path.is_file(), "missing generated icon: godot/%s" % rel):
            continue
        try:
            data = path.read_bytes()
        except OSError as exc:
            errors.append("cannot read godot/%s: %s" % (rel, exc))
            continue
        rows = verify_png("godot/" + rel, data, size)
        if rows is not None:
            out_alphas = {row[i] for row in rows for i in range(3, len(row), 4)}
            check(
                out_alphas <= source_alpha_values,
                "godot/%s: alpha values %s are not a subset of paw.png alpha "
                "values %s" % (rel, sorted(out_alphas), sorted(source_alpha_values)),
            )

    # -- 4. Windows icon: ICO directory + PNG payloads -----------------------
    ico_rel = "icons/icon.ico"
    ico_path = out_dir / ico_rel
    if check(ico_path.is_file(), "missing generated icon: godot/%s" % ico_rel):
        try:
            ico_bytes = ico_path.read_bytes()
            entries = gen_icons.parse_ico(ico_bytes)
        except (OSError, gen_icons.IconError) as exc:
            errors.append("godot/%s: %s" % (ico_rel, exc))
            entries = None
        except Exception as exc:  # pragma: no cover - defensive
            errors.append("godot/%s: cannot parse ICO: %s" % (ico_rel, exc))
            entries = None
        if entries is not None:
            check(
                [entry["width"] for entry in entries] == list(gen_icons.ICO_SIZES),
                "godot/%s: entries must be sizes %s, got %s"
                % (
                    ico_rel,
                    list(gen_icons.ICO_SIZES),
                    [entry["width"] for entry in entries],
                ),
            )
            for entry in entries:
                size = entry["width"]
                label = "godot/%s[%d px]" % (ico_rel, size)
                check(
                    entry["height"] == size,
                    "%s: entry height is %d" % (label, entry["height"]),
                )
                check(
                    entry["bit_count"] == 32 and entry["planes"] == 1,
                    "%s: expected 32 bpp / 1 plane, got %d bpp / %d plane(s)"
                    % (label, entry["bit_count"], entry["planes"]),
                )
                if size == 256:
                    check(
                        entry["raw_width"] == 0 and entry["raw_height"] == 0,
                        "%s: a 256 px entry must store width and height as 0, "
                        "got %d and %d"
                        % (label, entry["raw_width"], entry["raw_height"]),
                    )
                is_png_entry = entry["png"].startswith(gen_icons.PNG_SIGNATURE)
                check(
                    is_png_entry,
                    "%s: entry is not a PNG-compressed image" % label,
                )
                if is_png_entry:
                    check(
                        entry["png_width"] == size and entry["png_height"] == size,
                        "%s: PNG payload is %sx%s, expected %dx%d"
                        % (
                            label,
                            entry["png_width"],
                            entry["png_height"],
                            size,
                            size,
                        ),
                    )
                    if entry["png_width"] == size and entry["png_height"] == size:
                        verify_png(label, entry["png"], size)
                        check(
                            gen_icons.png_info(entry["png"])["color_type"] == 6,
                            "%s: PNG payload must be RGBA" % label,
                        )
            # Payloads must tile the file after the directory (no gaps/overlap).
            ordered = sorted(entries, key=lambda entry: entry["offset"])
            cursor = 6 + 16 * len(entries)
            tiled = True
            for entry in ordered:
                if entry["offset"] != cursor:
                    tiled = False
                cursor = entry["offset"] + entry["size"]
            check(
                tiled and cursor == len(ico_bytes),
                "godot/%s: entry payloads must tile the file after the ICO "
                "directory without gaps or overlap" % ico_rel,
            )

    # -- 5. macOS icon: ICNS chunks + PNG payloads ---------------------------
    icns_rel = "icons/icon.icns"
    icns_path = out_dir / icns_rel
    if check(icns_path.is_file(), "missing generated icon: godot/%s" % icns_rel):
        try:
            icns_bytes = icns_path.read_bytes()
            chunks = gen_icons.parse_icns(icns_bytes)
        except (OSError, gen_icons.IconError) as exc:
            errors.append("godot/%s: %s" % (icns_rel, exc))
            chunks = None
        if chunks is not None:
            expected_types = [
                ostype for ostype, _size, _member in gen_icons.ICNS_CHUNKS
            ]
            actual_types = [chunk["type"] for chunk in chunks]
            check(
                actual_types == expected_types,
                "godot/%s: chunks must be %s, got %s"
                % (icns_rel, expected_types, actual_types),
            )
            for chunk, (ostype, size, member) in zip(
                chunks, gen_icons.ICNS_CHUNKS
            ):
                if chunk["type"] != ostype:
                    continue  # already reported by the chunk-list check
                label = "godot/%s[%s %s]" % (icns_rel, ostype, member)
                is_png_chunk = chunk["png"]
                check(
                    is_png_chunk,
                    "%s: chunk is not PNG-compressed" % label,
                )
                if is_png_chunk:
                    check(
                        chunk["png_width"] == size and chunk["png_height"] == size,
                        "%s: PNG payload is %sx%s, expected %dx%d"
                        % (
                            label,
                            chunk["png_width"],
                            chunk["png_height"],
                            size,
                            size,
                        ),
                    )
                    if chunk["png_width"] == size and chunk["png_height"] == size:
                        verify_png(label, chunk["data"], size)

    # -- 6. godot/project.godot ----------------------------------------------
    project_path = out_dir / "project.godot"
    project_cfg = {}
    if check(project_path.is_file(), "missing godot/project.godot"):
        try:
            project_cfg = parse_godot_cfg(project_path)
        except (OSError, UnicodeDecodeError) as exc:
            errors.append("cannot read godot/project.godot: %s" % exc)
    application = project_cfg.get("application", {})
    project_icon = unquote(application.get("config/icon", ""))
    check(
        project_icon == RES_ICON_PROJECT,
        'godot/project.godot: [application] config/icon must be "%s", got %r'
        % (RES_ICON_PROJECT, project_icon),
    )
    if project_icon.startswith("res://"):
        icon_file = out_dir / project_icon[len("res://"):]
        if check(
            icon_file.is_file(),
            "godot/project.godot: config/icon points to a missing file: %s"
            % project_icon,
        ):
            check(
                icon_file.read_bytes() == source_bytes,
                "godot/project.godot: config/icon target %s is not a "
                "byte-identical copy of paw.png" % project_icon,
            )
    project_version = unquote(application.get("config/version", ""))

    # -- 7. godot/export_presets.cfg -----------------------------------------
    presets_path = out_dir / "export_presets.cfg"
    presets = {}
    if check(presets_path.is_file(), "missing godot/export_presets.cfg"):
        try:
            presets = parse_godot_cfg(presets_path)
        except (OSError, UnicodeDecodeError) as exc:
            errors.append("cannot read godot/export_presets.cfg: %s" % exc)

    by_name = {}
    for section, values in presets.items():
        match = re.match(r"^preset\.(\d+)$", section)
        if not match:
            continue
        index = match.group(1)
        name = unquote(values.get("name", ""))
        by_name[name] = (values, presets.get("preset.%s.options" % index, {}))

    for name in ("Linux", "Windows Desktop", "macOS"):
        check(
            name in by_name,
            "godot/export_presets.cfg: preset %r not found (found: %s)"
            % (name, ", ".join(sorted(by_name)) or "none"),
        )

    def expect_opt(label, options, key, expected):
        actual = options.get(key)
        check(
            unquote(actual) == expected,
            "%s: %s must be %r, got %r" % (label, key, expected, actual),
        )

    expected_abs = {(out_dir / rel).resolve() for rel in expected}

    if "Linux" in by_name:
        label = "export_presets.cfg [Linux]"
        _preset, options = by_name["Linux"]
        expect_opt(label, options, "binary_format/embed_pck", "true")
        expect_opt(label, options, "binary_format/architecture", "x86_64")
        check(
            unquote(options.get("application/icon", "")) == "",
            "%s: must not set application/icon (the Linux icon is the hicolor "
            "PNG set), got %r" % (label, options.get("application/icon")),
        )

    if "Windows Desktop" in by_name:
        label = "export_presets.cfg [Windows Desktop]"
        _preset, options = by_name["Windows Desktop"]
        expect_opt(label, options, "binary_format/embed_pck", "true")
        expect_opt(label, options, "application/icon", RES_ICON_WINDOWS)
        expect_opt(label, options, "application/modify_resources", "true")
        expect_opt(label, options, "application/icon_interpolation", "0")
        expect_opt(label, options, "application/company_name", PRODUCT_NAME)
        expect_opt(label, options, "application/product_name", PRODUCT_NAME)
        expect_opt(label, options, "codesign/enable", "false")
        check(
            bool(unquote(options.get("application/file_description", ""))),
            "%s: application/file_description must not be empty" % label,
        )
        check(
            bool(unquote(options.get("application/copyright", ""))),
            "%s: application/copyright must not be empty" % label,
        )
        file_version = unquote(options.get("application/file_version", ""))
        product_version = unquote(options.get("application/product_version", ""))
        check(
            bool(file_version) and file_version == product_version,
            "%s: application/file_version and application/product_version must "
            "be equal, non-empty numeric versions, got %r and %r"
            % (label, file_version, product_version),
        )
        check(
            bool(re.match(r"^\d+\.\d+\.\d+\.\d+$", file_version or "")),
            "%s: application/file_version must be a numeric 4-part version "
            "(e.g. 0.8.0.0), got %r" % (label, file_version),
        )
        if re.match(r"^\d+\.\d+\.\d+$", project_version or ""):
            expect_opt(label, options, "application/file_version", project_version + ".0")
            expect_opt(label, options, "application/product_version", project_version + ".0")

    if "macOS" in by_name:
        label = "export_presets.cfg [macOS]"
        _preset, options = by_name["macOS"]
        expect_opt(label, options, "binary_format/embed_pck", "true")
        expect_opt(label, options, "binary_format/architecture", "universal")
        expect_opt(label, options, "application/icon", RES_ICON_MACOS)
        expect_opt(label, options, "application/bundle_identifier", BUNDLE_ID)
        expect_opt(label, options, "codesign/codesign", "0")
        if project_version:
            expect_opt(label, options, "application/short_version", project_version)
            expect_opt(label, options, "application/version", project_version)

    # Every preset icon reference must resolve to a generated file (never to an
    # alternative drawing or a placeholder).
    for name, (_preset, options) in sorted(by_name.items()):
        icon_option = unquote(options.get("application/icon", ""))
        if not icon_option.startswith("res://"):
            continue
        target = (out_dir / icon_option[len("res://"):]).resolve()
        check(
            target in expected_abs and target.is_file(),
            "export_presets.cfg [%s]: application/icon=%r must point to a "
            "generated icon (godot/icons/icon.ico or icon.icns)"
            % (name, icon_option),
        )

    # -- 8. one canonical icon set only --------------------------------------
    icons_dir = out_dir / "icons"
    if icons_dir.is_dir():
        for path in sorted(out_dir.rglob("*")):
            if not path.is_file():
                continue
            suffix = path.suffix.lower()
            is_icon_file = suffix in (".ico", ".icns") or (
                suffix == ".png" and icons_dir in path.parents
            )
            if is_icon_file and path.resolve() not in expected_abs:
                errors.append(
                    "unexpected icon file not generated from paw.png: %s "
                    "(the canonical set is godot/paw.png + godot/icons/ from "
                    "tools/release/gen_icons.py)"
                    % path.relative_to(REPO_ROOT)
                )

    # -- result --------------------------------------------------------------
    if errors:
        print("FAIL: %d icon verification error(s):" % len(errors), file=sys.stderr)
        for error in errors:
            print("  - %s" % error, file=sys.stderr)
        return 1

    print("OK: icons verified")
    print(
        "  source:   paw.png (%s), sha256 %s"
        % (gen_icons.describe_source(source), sha256_hex(source_bytes))
    )
    print(
        "  outputs:  %d/%d generated files match a fresh regeneration "
        "(byte-for-byte)" % (matched, len(expected))
    )
    print("  godot/paw.png: byte-identical copy of root paw.png")
    print(
        "  ICO:      %d PNG entries %s (256 stored as width/height 0)"
        % (
            len(gen_icons.ICO_SIZES),
            "/".join(str(size) for size in gen_icons.ICO_SIZES),
        )
    )
    print(
        "  ICNS:     %d PNG chunks: %s"
        % (
            len(gen_icons.ICNS_CHUNKS),
            " ".join(
                "%s=%d(%s)" % (ostype, size, member)
                for ostype, size, member in gen_icons.ICNS_CHUNKS
            ),
        )
    )
    print(
        "  hicolor:  %s px 8-bit RGBA PNGs, alpha preserved, pixel-identical to "
        "nearest-neighbour-scaled paw.png; 32 px equals the source pixels"
        % "/".join(str(size) for size in gen_icons.HICOLOR_SIZES)
    )
    print(
        '  project.godot: [application] config/icon="%s" (godot/paw.png is '
        "the byte-identical source copy)" % RES_ICON_PROJECT
    )
    print(
        "  export_presets.cfg: embed_pck=true in all 3 presets; Windows "
        "Desktop -> %s (+ metadata, nearest interpolation, Godot codesign "
        "off); macOS universal -> %s (codesign off); Linux x86_64, hicolor "
        "icon" % (RES_ICON_WINDOWS, RES_ICON_MACOS)
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
