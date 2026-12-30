#!/usr/bin/env python3
"""Check a Windows PE file for an icon group and/or a version resource.

Pure Python standard library: parses the DOS/PE headers, the section table and
the resource directory tree (top level) to find RT_GROUP_ICON (14) and
RT_VERSION (16).

Usage:
    check_pe.py [--require-icon] [--require-version] [--json] FILE.exe [...]

Exit code 0 if every FILE is a PE file that satisfies the requirements,
1 otherwise. Used by tools/release/windows-msi.sh to verify that the Godot
export (or the rcedit fallback) really put the icon and version info into
sonya-adventures.exe, and that uninstall.exe has its icon.
"""

import argparse
import json
import os
import struct
import sys

RT_ICON = 3
RT_GROUP_ICON = 14
RT_VERSION = 16

IMAGE_FILE_MACHINE = {
    0x014C: "x86",
    0x8664: "x64",
    0x01C0: "arm",
    0x01C4: "armv7",
    0xAA64: "arm64",
}


class NotPE(Exception):
    pass


def _u16(data, off):
    if off < 0 or off + 2 > len(data):
        raise NotPE("truncated file")
    return struct.unpack_from("<H", data, off)[0]


def _u32(data, off):
    if off < 0 or off + 4 > len(data):
        raise NotPE("truncated file")
    return struct.unpack_from("<I", data, off)[0]


def inspect_pe(data):
    """Return a dict describing the PE resources. Raises NotPE on bad input."""
    if len(data) < 0x40 or data[:2] != b"MZ":
        raise NotPE("missing MZ header")
    e_lfanew = _u32(data, 0x3C)
    if e_lfanew + 24 > len(data) or data[e_lfanew:e_lfanew + 4] != b"PE\0\0":
        raise NotPE("missing PE signature")
    coff = e_lfanew + 4
    machine = _u16(data, coff)
    number_of_sections = _u16(data, coff + 2)
    size_of_optional_header = _u16(data, coff + 16)

    opt = coff + 20
    if opt + size_of_optional_header > len(data):
        raise NotPE("truncated optional header")
    magic = _u16(data, opt)
    if magic == 0x10B:        # PE32
        dd_off = opt + 96
        nrva_off = opt + 92
    elif magic == 0x20B:      # PE32+
        dd_off = opt + 112
        nrva_off = opt + 108
    else:
        raise NotPE("unknown optional header magic 0x%x" % magic)

    number_of_rva_and_sizes = _u32(data, nrva_off)
    sections = []
    sec_table = opt + size_of_optional_header
    for i in range(number_of_sections):
        s = sec_table + i * 40
        if s + 40 > len(data):
            raise NotPE("truncated section table")
        virtual_size = _u32(data, s + 8)
        virtual_address = _u32(data, s + 12)
        size_of_raw_data = _u32(data, s + 16)
        pointer_to_raw_data = _u32(data, s + 20)
        sections.append((virtual_address, max(virtual_size, size_of_raw_data),
                         size_of_raw_data, pointer_to_raw_data))

    def rva_to_off(rva):
        for va, span, raw_size, raw_ptr in sections:
            if va <= rva < va + span:
                delta = rva - va
                if delta >= raw_size:
                    raise NotPE("RVA 0x%x points into uninitialised section data" % rva)
                off = raw_ptr + delta
                if off >= len(data):
                    raise NotPE("RVA 0x%x maps past EOF" % rva)
                return off
        raise NotPE("RVA 0x%x is not inside any section" % rva)

    resources = {"icon": False, "group_icon": False, "version": False}
    if number_of_rva_and_sizes > 2 and dd_off + 3 * 8 <= len(data):
        res_rva = _u32(data, dd_off + 2 * 8)
        res_size = _u32(data, dd_off + 2 * 8 + 4)
        if res_rva != 0 and res_size != 0:
            root = rva_to_off(res_rva)
            if root + 16 > len(data):
                raise NotPE("truncated resource directory")
            named = _u16(data, root + 12)
            ids = _u16(data, root + 14)
            for i in range(named + ids):
                entry = root + 16 + i * 8
                if entry + 8 > len(data):
                    raise NotPE("truncated resource directory entry")
                name_or_id = _u32(data, entry)
                if name_or_id & 0x80000000:
                    continue  # named entry
                rid = name_or_id & 0xFFFF
                if rid == RT_GROUP_ICON:
                    resources["group_icon"] = True
                elif rid == RT_ICON:
                    resources["icon"] = True
                elif rid == RT_VERSION:
                    resources["version"] = True

    return {
        "machine": IMAGE_FILE_MACHINE.get(machine, "0x%04x" % machine),
        "icon": resources["icon"] or resources["group_icon"],
        "group_icon": resources["group_icon"],
        "version": resources["version"],
    }


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Check PE files for RT_GROUP_ICON and RT_VERSION resources "
                    "(pure Python stdlib).")
    parser.add_argument("--require-icon", action="store_true",
                        help="fail unless an icon group resource is present")
    parser.add_argument("--require-version", action="store_true",
                        help="fail unless a version resource is present")
    parser.add_argument("--json", action="store_true",
                        help="print one JSON object per file")
    parser.add_argument("files", nargs="+")
    args = parser.parse_args(argv)

    ok = True
    for path in args.files:
        try:
            with open(path, "rb") as fh:
                data = fh.read()
            info = inspect_pe(data)
            info["path"] = path
            info["pe"] = True
            problems = []
            if args.require_icon and not info["icon"]:
                problems.append("no icon group resource (RT_GROUP_ICON)")
            if args.require_version and not info["version"]:
                problems.append("no version resource (RT_VERSION)")
            info["ok"] = not problems
        except (OSError, NotPE) as exc:
            info = {"path": path, "pe": False, "ok": False, "error": str(exc)}
            problems = [str(exc)]
        if not info["ok"]:
            ok = False

        if args.json:
            print(json.dumps(info, ensure_ascii=False, sort_keys=True))
        else:
            name = os.path.basename(path)
            if not info.get("pe"):
                print("%s: FAIL not a PE file: %s" % (name, problems[0]), file=sys.stderr)
            elif info["ok"]:
                print("%s: PE %s icon=%s version=%s" % (
                    name, info["machine"],
                    "yes" if info["icon"] else "no",
                    "yes" if info["version"] else "no"))
            else:
                print("%s: FAIL (%s)" % (name, "; ".join(problems)), file=sys.stderr)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
