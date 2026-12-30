#!/usr/bin/env python3
"""Generate every platform icon of Sonya Adventures from the root ``paw.png``.

The one and only icon source is ``paw.png`` in the repository root.  This
generator reads nothing else and never redraws anything: every larger/smaller
variant is a nearest-neighbour scaling of that image, with the alpha channel
carried through untouched.  A future larger or RGBA ``paw.png`` is picked up
automatically.

Outputs (relative to ``--out``, default ``godot/``)::

    paw.png                                             byte-identical copy of paw.png
    icons/icon.ico                                      Windows: 16/24/32/48/64/128/256 px
    icons/icon.icns                                     macOS: 16..1024 px, @1x and @2x
    icons/hicolor/<size>/apps/sonya-adventures.png      Linux: 16/24/32/48/64/128/256/512 px

``godot/icons/`` is the single canonical location for the generated platform
icons (the Godot presets refer to them as ``res://icons/...``).  No copy is
kept under ``tools/release/icons/`` on purpose: one canonical set only.

Requirements: Python 3 standard library only (zlib + struct implement the PNG
codec; Pillow is not used and not needed).  The PNG encoder writes no
timestamps or other ancillary chunks, so the same source always produces the
same bytes.

Usage (normally run from the repository root)::

    python3 tools/release/gen_icons.py                          # write all outputs
    python3 tools/release/gen_icons.py --check                  # verify, write nothing
    python3 tools/release/gen_icons.py --source PATH --out DIR  # override locations

Without overrides, ``paw.png`` and ``godot/`` are resolved against the
repository root that contains this script (which is simply ``./paw.png`` and
``godot/`` when the command is run from the repository root).  Explicit
``--source``/``--out`` paths are resolved against the current directory.

``--check`` regenerates everything in memory and exits 1 if any committed
output is missing or differs byte-for-byte from the regenerated data.

Supported source PNGs: bit depth 8, non-interlaced, colour types 0 (greyscale),
2 (RGB), 3 (palette), 4 (greyscale+alpha) and 6 (RGBA); tRNS transparency is
honoured.  Outputs are always 8-bit RGBA PNGs (ICO/ICNS entries are PNG
payloads).  Scaling uses nearest-neighbour with pixel-centre sampling.
"""

from __future__ import annotations

import argparse
import collections
import hashlib
import struct
import sys
import zlib
from pathlib import Path

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"

#: Repository root = tools/release/gen_icons.py -> tools/release -> tools -> root.
REPO_ROOT = Path(__file__).resolve().parents[2]

#: Windows .ico sizes; every entry is a PNG-compressed image.
ICO_SIZES = (16, 24, 32, 48, 64, 128, 256)

#: Linux hicolor theme sizes (icons/hicolor/<size>/apps/sonya-adventures.png).
HICOLOR_SIZES = (16, 24, 32, 48, 64, 128, 256, 512)

HICOLOR_APP_NAME = "sonya-adventures"

#: ICNS chunks as (OSType, pixel size, iconset member).  Apple's mapping of
#: OSTypes to iconset members is fixed: icp4/icp5/icp6 are 16/32/64 px PNGs,
#: ic07..ic09 are 128/256/512 px, ic10 is 512@2x (1024 px) and ic11..ic14 are
#: the @2x variants of 16/32/128/256 px (32/64/256/512 px).  iconutil (and
#: macOS itself) expects exactly these sizes for these OSTypes.
ICNS_CHUNKS = (
    ("icp4", 16, "16x16"),
    ("icp5", 32, "32x32"),
    ("icp6", 64, "64x64"),
    ("ic07", 128, "128x128"),
    ("ic08", 256, "256x256"),
    ("ic09", 512, "512x512"),
    ("ic10", 1024, "512x512@2x"),
    ("ic11", 32, "16x16@2x"),
    ("ic12", 64, "32x32@2x"),
    ("ic13", 256, "128x128@2x"),
    ("ic14", 512, "256x256@2x"),
)

_COLOR_TYPE_CHANNELS = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}
_COLOR_TYPE_NAMES = {
    0: "greyscale",
    2: "RGB",
    3: "palette",
    4: "greyscale+alpha",
    6: "RGBA",
}

#: A loaded source image: original file bytes plus decoded RGBA rows.
SourceImage = collections.namedtuple("SourceImage", "data width height rows")


class IconError(Exception):
    """Raised for invalid/unsupported PNG data, ICO or ICNS containers."""


# ---------------------------------------------------------------------------
# PNG decoding
# ---------------------------------------------------------------------------


def _iter_png_chunks(data):
    """Yield (type, body) for each PNG chunk, validating lengths and CRCs."""
    if not isinstance(data, (bytes, bytearray)) or not data.startswith(PNG_SIGNATURE):
        raise IconError("not a PNG file (bad signature)")
    pos = 8
    while pos < len(data):
        if pos + 8 > len(data):
            raise IconError("truncated PNG chunk header")
        length, ctype = struct.unpack(">I4s", data[pos:pos + 8])
        end = pos + 8 + length
        if end + 4 > len(data):
            raise IconError("truncated PNG chunk %r" % (ctype,))
        body = data[pos + 8:end]
        (crc,) = struct.unpack(">I", data[end:end + 4])
        if (zlib.crc32(ctype + body) & 0xFFFFFFFF) != crc:
            raise IconError("bad CRC in PNG chunk %r" % (ctype,))
        yield ctype, body
        pos = end + 4
        if ctype == b"IEND":
            break


def _collect_png(data):
    """Parse the PNG container; returns header fields plus IDAT/PLTE/tRNS."""
    ihdr = None
    idat = bytearray()
    palette = None
    trns = None
    seen_iend = False
    chunk_types = []
    for ctype, body in _iter_png_chunks(data):
        chunk_types.append(ctype.decode("latin-1"))
        if ctype == b"IHDR":
            if ihdr is not None:
                raise IconError("duplicate PNG IHDR chunk")
            if len(body) != 13:
                raise IconError("invalid PNG IHDR length")
            ihdr = struct.unpack(">IIBBBBB", body)
        elif ctype == b"IDAT":
            idat += body
        elif ctype == b"PLTE":
            palette = body
        elif ctype == b"tRNS":
            trns = body
        elif ctype == b"IEND":
            seen_iend = True
    if ihdr is None:
        raise IconError("missing PNG IHDR chunk")
    if not seen_iend:
        raise IconError("missing PNG IEND chunk")
    width, height, bit_depth, color_type, compression, filter_method, interlace = ihdr
    if width == 0 or height == 0:
        raise IconError("PNG has a zero dimension")
    if compression != 0 or filter_method != 0:
        raise IconError("unsupported PNG compression/filter method")
    if interlace != 0:
        raise IconError("interlaced PNGs are not supported; save paw.png non-interlaced")
    if color_type not in _COLOR_TYPE_CHANNELS:
        raise IconError("unsupported PNG color type %d" % color_type)
    if bit_depth != 8:
        raise IconError(
            "unsupported PNG bit depth %d; only 8-bit PNGs are supported" % bit_depth
        )
    if not idat:
        raise IconError("PNG has no IDAT data")
    if color_type == 3 and (
        palette is None or not palette or len(palette) % 3 != 0 or len(palette) > 768
    ):
        raise IconError("palette PNG without a valid PLTE chunk")
    return {
        "width": width,
        "height": height,
        "bit_depth": bit_depth,
        "color_type": color_type,
        "interlace": interlace,
        "chunks": chunk_types,
        "idat": bytes(idat),
        "palette": palette,
        "trns": trns,
    }


def png_info(data):
    """Return header information about a PNG without decoding its pixels."""
    info = _collect_png(data)
    return {
        "width": info["width"],
        "height": info["height"],
        "bit_depth": info["bit_depth"],
        "color_type": info["color_type"],
        "interlace": info["interlace"],
        "chunks": list(info["chunks"]),
    }


def _unfilter(raw, width, height, bpp):
    """Undo the PNG scanline filters; returns one bytearray per row."""
    stride = width * bpp
    expected = height * (stride + 1)
    if len(raw) != expected:
        raise IconError(
            "PNG image data has %d bytes, expected %d" % (len(raw), expected)
        )
    rows = []
    prev = bytearray(stride)
    pos = 0
    for _ in range(height):
        filter_type = raw[pos]
        pos += 1
        line = bytearray(raw[pos:pos + stride])
        pos += stride
        if filter_type == 0:
            pass
        elif filter_type == 1:  # Sub
            for i in range(bpp, stride):
                line[i] = (line[i] + line[i - bpp]) & 0xFF
        elif filter_type == 2:  # Up
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 0xFF
        elif filter_type == 3:  # Average
            for i in range(stride):
                left = line[i - bpp] if i >= bpp else 0
                line[i] = (line[i] + ((left + prev[i]) >> 1)) & 0xFF
        elif filter_type == 4:  # Paeth
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                p = a + b - c
                pa = abs(p - a)
                pb = abs(p - b)
                pc = abs(p - c)
                if pa <= pb and pa <= pc:
                    pred = a
                elif pb <= pc:
                    pred = b
                else:
                    pred = c
                line[i] = (line[i] + pred) & 0xFF
        else:
            raise IconError("invalid PNG filter type %d" % filter_type)
        rows.append(line)
        prev = line
    return rows


def decode_png(data):
    """Decode an 8-bit, non-interlaced PNG into ``(width, height, rgba_rows)``.

    ``rgba_rows`` is a list of ``height`` ``bytes`` objects of ``width * 4``
    bytes (R, G, B, A).  Colour types 0, 2, 3, 4 and 6 are supported.
    """
    info = _collect_png(data)
    width = info["width"]
    height = info["height"]
    color_type = info["color_type"]
    channels = _COLOR_TYPE_CHANNELS[color_type]
    try:
        raw = zlib.decompress(info["idat"])
    except zlib.error as exc:
        raise IconError("cannot inflate PNG image data: %s" % exc)
    lines = _unfilter(raw, width, height, channels)

    rows = []
    if color_type == 6:  # RGBA
        rows = [bytes(line) for line in lines]
    elif color_type == 4:  # greyscale + alpha
        for line in lines:
            out = bytearray(width * 4)
            for x in range(width):
                grey = line[2 * x]
                o = 4 * x
                out[o] = grey
                out[o + 1] = grey
                out[o + 2] = grey
                out[o + 3] = line[2 * x + 1]
            rows.append(bytes(out))
    elif color_type == 0:  # greyscale (+ optional tRNS key colour)
        transparent = None
        if info["trns"] is not None:
            if len(info["trns"]) != 2:
                raise IconError("invalid tRNS chunk for greyscale PNG")
            transparent = struct.unpack(">H", info["trns"])[0]
            if transparent > 0xFF:
                raise IconError("invalid tRNS grey level for an 8-bit PNG")
        for line in lines:
            out = bytearray(width * 4)
            for x in range(width):
                grey = line[x]
                o = 4 * x
                out[o] = grey
                out[o + 1] = grey
                out[o + 2] = grey
                out[o + 3] = 0 if (transparent is not None and grey == transparent) else 255
            rows.append(bytes(out))
    elif color_type == 2:  # RGB (+ optional tRNS key colour)
        transparent = None
        if info["trns"] is not None:
            if len(info["trns"]) != 6:
                raise IconError("invalid tRNS chunk for RGB PNG")
            trns_rgb = struct.unpack(">HHH", info["trns"])
            if max(trns_rgb) > 0xFF:
                raise IconError("invalid tRNS colour for an 8-bit RGB PNG")
            transparent = trns_rgb
        for line in lines:
            out = bytearray(width * 4)
            for x in range(width):
                o = 4 * x
                r = line[3 * x]
                g = line[3 * x + 1]
                b = line[3 * x + 2]
                out[o] = r
                out[o + 1] = g
                out[o + 2] = b
                out[o + 3] = (
                    0 if (transparent is not None and (r, g, b) == transparent) else 255
                )
            rows.append(bytes(out))
    else:  # color_type == 3, palette
        palette = info["palette"]
        trns = info["trns"] or b""
        for line in lines:
            out = bytearray(width * 4)
            for x in range(width):
                idx = line[x]
                if idx * 3 + 3 > len(palette):
                    raise IconError("PNG palette index %d out of range" % idx)
                o = 4 * x
                out[o] = palette[idx * 3]
                out[o + 1] = palette[idx * 3 + 1]
                out[o + 2] = palette[idx * 3 + 2]
                out[o + 3] = trns[idx] if idx < len(trns) else 255
            rows.append(bytes(out))
    return width, height, rows


def load_source(path):
    """Read and decode the icon source PNG; returns a :class:`SourceImage`."""
    try:
        data = Path(path).read_bytes()
    except OSError as exc:
        raise IconError("cannot read icon source %s: %s" % (path, exc))
    width, height, rows = decode_png(data)
    return SourceImage(data=data, width=width, height=height, rows=rows)


def describe_source(source):
    """Short human-readable description of a loaded source image."""
    info = png_info(source.data)
    return "%dx%d, PNG color type %d (%s), 8-bit" % (
        source.width,
        source.height,
        info["color_type"],
        _COLOR_TYPE_NAMES[info["color_type"]],
    )


# ---------------------------------------------------------------------------
# Scaling and PNG encoding
# ---------------------------------------------------------------------------


def scale_nearest(width, height, rows, new_width, new_height):
    """Nearest-neighbour resize of RGBA rows (pixel-centre sampling).

    No blending, filtering or redrawing: every output pixel is an exact copy
    of one source pixel (all four channels, alpha included).
    """
    if new_width <= 0 or new_height <= 0:
        raise IconError("output size must be positive")
    if width <= 0 or height <= 0 or len(rows) != height:
        raise IconError("invalid source image geometry")
    if new_width == width and new_height == height:
        return list(rows)
    xmap = [
        min(width - 1, ((2 * x + 1) * width) // (2 * new_width))
        for x in range(new_width)
    ]
    out_rows = []
    prev_sy = -1
    for y in range(new_height):
        sy = min(height - 1, ((2 * y + 1) * height) // (2 * new_height))
        if sy == prev_sy:
            # Repeated source row: share the immutable bytes object.
            out_rows.append(out_rows[-1])
            continue
        src = rows[sy]
        out = bytearray(new_width * 4)
        for dx, sx in enumerate(xmap):
            src_o = sx * 4
            dst_o = dx * 4
            out[dst_o:dst_o + 4] = src[src_o:src_o + 4]
        out_rows.append(bytes(out))
        prev_sy = sy
    return out_rows


def encode_png_rgba(width, height, rows):
    """Encode 8-bit RGBA rows as a deterministic PNG (no ancillary chunks)."""
    if width <= 0 or height <= 0 or len(rows) != height:
        raise IconError("invalid image geometry for PNG encoding")
    raw = bytearray()
    for row in rows:
        if len(row) != width * 4:
            raise IconError("row has %d bytes, expected %d" % (len(row), width * 4))
        raw.append(0)  # filter type 0 (None) on every scanline
        raw += row
    compressed = zlib.compress(bytes(raw), 9)

    def chunk(ctype, body):
        return (
            struct.pack(">I", len(body))
            + ctype
            + body
            + struct.pack(">I", zlib.crc32(ctype + body) & 0xFFFFFFFF)
        )

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    return (
        PNG_SIGNATURE
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", compressed)
        + chunk(b"IEND", b"")
    )


# ---------------------------------------------------------------------------
# ICO / ICNS containers
# ---------------------------------------------------------------------------


def build_ico(images):
    """Build a multi-size .ico from ``[(size, png_bytes), ...]`` (PNG entries)."""
    header = struct.pack("<HHH", 0, 1, len(images))
    offset = 6 + 16 * len(images)
    entries = bytearray()
    payload = bytearray()
    for size, png in images:
        if size <= 0 or size > 256:
            raise IconError("ICO entry size %d out of range" % size)
        dimension = 0 if size == 256 else size
        entries += struct.pack(
            "<BBBBHHII", dimension, dimension, 0, 0, 1, 32, len(png), offset
        )
        offset += len(png)
        payload += png
    return bytes(header + entries + payload)


def parse_ico(data):
    """Parse an ICO container whose entries are PNG images.

    Returns a list of dicts: width, height (0 resolved to 256), raw_width,
    raw_height, color_count, planes, bit_count, size, offset, png and the PNG
    payload dimensions (png_width/png_height, or None when not a PNG entry).
    """
    if len(data) < 6:
        raise IconError("ICO: truncated header")
    reserved, kind, count = struct.unpack("<HHH", data[:6])
    if reserved != 0 or kind != 1:
        raise IconError("ICO: bad header (reserved=%d type=%d)" % (reserved, kind))
    if count == 0:
        raise IconError("ICO: no entries")
    if 6 + 16 * count > len(data):
        raise IconError("ICO: truncated directory")
    entries = []
    for i in range(count):
        raw_width, raw_height, colors, res, planes, bpp, size, offset = struct.unpack(
            "<BBBBHHII", data[6 + 16 * i:6 + 16 * (i + 1)]
        )
        if offset < 6 + 16 * count or offset + size > len(data) or size == 0:
            raise IconError("ICO: entry %d points outside the file" % i)
        payload = data[offset:offset + size]
        entry = {
            "width": raw_width or 256,
            "height": raw_height or 256,
            "raw_width": raw_width,
            "raw_height": raw_height,
            "color_count": colors,
            "planes": planes,
            "bit_count": bpp,
            "size": size,
            "offset": offset,
            "png": payload,
            "png_width": None,
            "png_height": None,
        }
        if payload.startswith(PNG_SIGNATURE):
            payload_info = png_info(payload)
            entry["png_width"] = payload_info["width"]
            entry["png_height"] = payload_info["height"]
        entries.append(entry)
    return entries


def build_icns(chunks):
    """Build an .icns from ``[(ostype_bytes, png_bytes), ...]`` chunks."""
    body = bytearray()
    for ostype, png in chunks:
        if len(ostype) != 4:
            raise IconError("ICNS chunk type must be 4 characters, got %r" % (ostype,))
        body += ostype + struct.pack(">I", len(png) + 8) + png
    return b"icns" + struct.pack(">I", len(body) + 8) + bytes(body)


def parse_icns(data):
    """Parse an ICNS container.  Returns a list of chunk dicts.

    Each dict has type (OSType), length (including the 8-byte header), data
    (payload), png (bool) and png_width/png_height when the payload is PNG.
    """
    if len(data) < 8 or data[:4] != b"icns":
        raise IconError("ICNS: bad magic")
    (total,) = struct.unpack(">I", data[4:8])
    if total != len(data):
        raise IconError(
            "ICNS: declared length %d != file size %d" % (total, len(data))
        )
    chunks = []
    pos = 8
    while pos < len(data):
        if pos + 8 > len(data):
            raise IconError("ICNS: truncated chunk header")
        ostype = data[pos:pos + 4]
        (length,) = struct.unpack(">I", data[pos + 4:pos + 8])
        if length < 8 or pos + length > len(data):
            raise IconError("ICNS: invalid chunk length %d" % length)
        payload = data[pos + 8:pos + length]
        chunk = {
            "type": ostype.decode("latin-1"),
            "length": length,
            "data": payload,
            "png": payload.startswith(PNG_SIGNATURE),
            "png_width": None,
            "png_height": None,
        }
        if chunk["png"]:
            payload_info = png_info(payload)
            chunk["png_width"] = payload_info["width"]
            chunk["png_height"] = payload_info["height"]
        chunks.append(chunk)
        pos += length
    return chunks


# ---------------------------------------------------------------------------
# Output set
# ---------------------------------------------------------------------------


def build_outputs(source):
    """Return an ordered mapping ``relative path -> file bytes`` for one source."""
    png_cache = {}

    def png_for(size):
        if size not in png_cache:
            rows = scale_nearest(source.width, source.height, source.rows, size, size)
            png_cache[size] = encode_png_rgba(size, size, rows)
        return png_cache[size]

    ico_images = [(size, png_for(size)) for size in ICO_SIZES]
    icns_chunks = [
        (ostype.encode("ascii"), png_for(size))
        for ostype, size, _label in ICNS_CHUNKS
    ]

    outputs = {}
    outputs["paw.png"] = source.data
    outputs["icons/icon.ico"] = build_ico(ico_images)
    outputs["icons/icon.icns"] = build_icns(icns_chunks)
    for size in HICOLOR_SIZES:
        outputs[
            "icons/hicolor/%d/apps/%s.png" % (size, HICOLOR_APP_NAME)
        ] = png_for(size)
    return outputs


def verify_outputs(expected, out_dir):
    """Compare expected bytes with the files under out_dir; return problems."""
    problems = []
    for rel, data in expected.items():
        path = Path(out_dir) / rel
        if not path.is_file():
            problems.append("missing: %s" % path)
            continue
        try:
            actual = path.read_bytes()
        except OSError as exc:
            problems.append("cannot read %s: %s" % (path, exc))
            continue
        if actual != data:
            problems.append(
                "differs: %s (on disk: %d bytes sha256 %s; regenerated: %d bytes sha256 %s)"
                % (
                    path,
                    len(actual),
                    hashlib.sha256(actual).hexdigest(),
                    len(data),
                    hashlib.sha256(data).hexdigest(),
                )
            )
    return problems


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------


def main(argv=None):
    parser = argparse.ArgumentParser(
        description=(
            "Generate all Sonya Adventures icons from the root paw.png "
            "(nearest-neighbour scaling only, Python stdlib only)."
        ),
        epilog=(
            "Outputs go to <out>/paw.png, <out>/icons/icon.ico, "
            "<out>/icons/icon.icns and <out>/icons/hicolor/<size>/apps/"
            "sonya-adventures.png for sizes %s.  "
            "godot/icons/ is the single canonical set; nothing is copied to "
            "tools/release/icons/." % ", ".join(str(s) for s in HICOLOR_SIZES)
        ),
    )
    parser.add_argument(
        "--source",
        default=None,
        help="icon source PNG, the only input (default: <repo root>/paw.png, "
        "i.e. ./paw.png when run from the repository root)",
    )
    parser.add_argument(
        "--out",
        default=None,
        help="Godot project directory to write into (default: "
        "<repo root>/godot, i.e. ./godot when run from the repository root)",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="write nothing; exit 1 if any output is missing or differs from "
        "the freshly regenerated bytes",
    )
    args = parser.parse_args(argv)

    source_path = Path(args.source) if args.source is not None else REPO_ROOT / "paw.png"
    out_dir = Path(args.out) if args.out is not None else REPO_ROOT / "godot"

    cwd = Path.cwd().resolve()

    def show(path):
        """Display a path relative to the current directory when possible."""
        try:
            return str(Path(path).resolve().relative_to(cwd))
        except ValueError:
            return str(path)

    if not source_path.is_file():
        print("error: icon source not found: %s" % source_path, file=sys.stderr)
        print(
            "hint: pass --source PATH --out DIR (defaults are resolved against %s)"
            % REPO_ROOT,
            file=sys.stderr,
        )
        return 1
    try:
        source = load_source(source_path)
        expected = build_outputs(source)
    except IconError as exc:
        print("error: %s: %s" % (source_path, exc), file=sys.stderr)
        return 1

    if args.check:
        problems = verify_outputs(expected, out_dir)
        if problems:
            for problem in problems:
                print("error: %s" % problem, file=sys.stderr)
            print(
                "FAILED: %d of %d icon files under %s are missing or stale; "
                "run: python3 tools/release/gen_icons.py"
                % (len(problems), len(expected), show(out_dir)),
                file=sys.stderr,
            )
            return 1
        print(
            "OK: %d icon files under %s match %s (%s)"
            % (len(expected), show(out_dir), show(source_path), describe_source(source))
        )
        return 0

    try:
        for rel, data in expected.items():
            path = out_dir / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
    except OSError as exc:
        print("error: cannot write icons: %s" % exc, file=sys.stderr)
        return 1

    print(
        "Generated %d icon files from %s (%s) into %s/"
        % (len(expected), show(source_path), describe_source(source), show(out_dir))
    )
    for rel, data in expected.items():
        print("  %-62s %7d bytes" % (show(out_dir / rel), len(data)))
    print("paw.png sha256: %s" % hashlib.sha256(source.data).hexdigest())
    return 0


if __name__ == "__main__":
    sys.exit(main())
