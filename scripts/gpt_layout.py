#!/usr/bin/env python3
"""
R36S GPT Multiboot partition planner, writer, and strict andr36oid layout auditor.

Implements the exact GPT contract verified by andr36oid Season 4:
  - PortMaster/erofs-tools/andr36oid-layout.h (layout_audit)
  - firstresize/andr36oid-firstresize.sh      (prepared_layout_valid)
  - andr36oid_sdflasher/internal/layout/table.go & flash/prepared.go
"""

import argparse
import json
import os
import struct
import sys
import uuid
import zlib

SECTOR = 512
MIB_SECTORS = 2048
GIB_SECTORS = 2097152
GPT_ENTRIES = 128
GPT_ENTRY_SIZE = 128

LINUX_TYPE = bytes.fromhex("af3dc60f838472478e793d69d8477de4")
BASIC_TYPE = bytes.fromhex("a2a0d0ebe5b9334487c068b6b72699c7")
NO_DRIVE_LETTER = 1 << 63

SYSTEM_END = 5701008
USERDATA_START = 5701632

FROZEN_PARTS = {
    1: ("BOOT", 32768, 557055, BASIC_TYPE, 0),
    2: ("system", 1081344, 5701008, LINUX_TYPE, NO_DRIVE_LETTER),
    3: ("idbloader", 64, 16383, LINUX_TYPE, NO_DRIVE_LETTER),
    4: ("uboot", 16384, 24575, LINUX_TYPE, NO_DRIVE_LETTER),
    5: ("trust", 24576, 32767, LINUX_TYPE, NO_DRIVE_LETTER),
    8: ("vendor", 557056, 884735, LINUX_TYPE, NO_DRIVE_LETTER),
    9: ("metadata", 884736, 917503, LINUX_TYPE, NO_DRIVE_LETTER),
    10: ("misc", 917504, 925695, LINUX_TYPE, NO_DRIVE_LETTER),
    11: ("cache", 925696, 1081343, LINUX_TYPE, NO_DRIVE_LETTER),
}

EXPECTED_NAMES = [
    "BOOT", "system", "idbloader", "uboot", "trust",
    "userdata", "EASYROMS", "vendor", "metadata", "misc",
    "cache", "AUTOAPK", "AUTOAPK", "LINUX",
]


def crc32(data: bytes) -> int:
    return zlib.crc32(data) & 0xFFFFFFFF


def random_guid() -> bytes:
    return uuid.uuid4().bytes_le


def get_size_bytes(path: str) -> int:
    fd = os.open(path, os.O_RDONLY)
    try:
        return os.lseek(fd, 0, os.SEEK_END)
    finally:
        os.close(fd)


def read_gpt(path: str, verify_backup: bool = True):
    size = get_size_bytes(path)
    if size < 68 * SECTOR or size % SECTOR != 0:
        raise ValueError(f"Unsupported disk size {size}")
    total_sectors = size // SECTOR
    with open(path, "rb") as f:
        mbr = f.read(512)
        if mbr[510:512] != b"\x55\xaa":
            raise ValueError("Missing MBR boot signature")
        hdr = bytearray(f.read(512))
        if hdr[:8] != b"EFI PART":
            raise ValueError("Missing primary GPT signature")
        hdr_size = struct.unpack_from("<I", hdr, 12)[0]
        if hdr_size < 92 or hdr_size > 512:
            raise ValueError(f"Invalid GPT header size {hdr_size}")
        hdr_crc = struct.unpack_from("<I", hdr, 16)[0]
        hdr[16:20] = b"\x00\x00\x00\x00"
        if crc32(hdr[:hdr_size]) != hdr_crc:
            raise ValueError("Primary GPT header CRC32 mismatch")
        my_lba, alt_lba, first_usable, last_usable = struct.unpack_from("<QQQQ", hdr, 24)
        disk_guid = bytes(hdr[56:72])
        entries_lba, num_entries, entry_size, entries_crc = struct.unpack_from("<QIII", hdr, 72)
        if my_lba != 1 or entries_lba != 2 or num_entries != GPT_ENTRIES or entry_size != GPT_ENTRY_SIZE:
            raise ValueError("Unsupported primary GPT geometry")

        f.seek(entries_lba * SECTOR)
        raw_entries = f.read(num_entries * entry_size)
        if crc32(raw_entries) != entries_crc:
            raise ValueError("Primary GPT entries CRC32 mismatch")

        if verify_backup:
            expected_alt = total_sectors - 1
            if alt_lba != expected_alt:
                raise ValueError(f"Backup GPT LBA {alt_lba} != disk end {expected_alt}")
            f.seek(alt_lba * SECTOR)
            bhdr = bytearray(f.read(512))
            if bhdr[:8] != b"EFI PART":
                raise ValueError("Missing backup GPT signature")
            bhdr_crc = struct.unpack_from("<I", bhdr, 16)[0]
            bhdr[16:20] = b"\x00\x00\x00\x00"
            if crc32(bhdr[:hdr_size]) != bhdr_crc:
                raise ValueError("Backup GPT header CRC32 mismatch")
            b_my, b_alt, b_first, b_last = struct.unpack_from("<QQQQ", bhdr, 24)
            b_entries_lba, _, _, b_entries_crc = struct.unpack_from("<QIII", bhdr, 72)
            if b_my != alt_lba or b_alt != 1 or b_first != first_usable or b_last != last_usable:
                raise ValueError("Backup GPT header disagrees with primary")
            if b_entries_lba != alt_lba - 32 or b_entries_crc != entries_crc:
                raise ValueError("Backup GPT entries location or CRC mismatch")
            f.seek(b_entries_lba * SECTOR)
            b_raw = f.read(num_entries * entry_size)
            if b_raw != raw_entries:
                raise ValueError("Backup GPT entries differ from primary")

    parts = {}
    for i in range(GPT_ENTRIES):
        e = raw_entries[i * GPT_ENTRY_SIZE:(i + 1) * GPT_ENTRY_SIZE]
        if not any(e[:16]):
            continue
        ptype = e[:16]
        pguid = e[16:32]
        start, end, flags = struct.unpack_from("<QQQ", e, 32)
        name = e[56:128].decode("utf-16-le").rstrip("\x00")
        parts[i + 1] = {
            "number": i + 1,
            "name": name,
            "start": start,
            "end": end,
            "size": end - start + 1,
            "type": ptype,
            "guid": pguid,
            "flags": flags,
        }
    return {
        "disk_size": size,
        "total_sectors": total_sectors,
        "first_usable": first_usable,
        "last_usable": last_usable,
        "disk_guid": disk_guid,
        "parts": parts,
    }


def validate_source_image(src_path: str):
    gpt = read_gpt(src_path, verify_backup=False)
    parts = gpt["parts"]
    for num, (exp_name, exp_start, exp_end, exp_type, _) in FROZEN_PARTS.items():
        if num not in parts:
            raise ValueError(f"Source andr36oid image missing partition p{num} ({exp_name})")
        p = parts[num]
        if p["name"] != exp_name or p["start"] != exp_start or p["end"] != exp_end or p["type"] != exp_type:
            raise ValueError(
                f"Source p{num} mismatch: got {p['name']} {p['start']}..{p['end']}, "
                f"expected {exp_name} {exp_start}..{exp_end}"
            )
    if 12 not in parts or parts[12]["name"] != "AUTOAPK" or parts[12]["start"] != USERDATA_START:
        raise ValueError("Source andr36oid image missing expected p12 AUTOAPK at sector 5701632 (not prepared-1)")
    return gpt


def plan_layout(src_path: str, target_bytes: int, archr_gib: int, android_gib: int, no_roms: bool):
    if target_bytes % SECTOR != 0:
        raise ValueError("Target size must be a multiple of 512 bytes")
    src = validate_source_image(src_path)
    apps_src = src["parts"][12]
    apps_sectors = apps_src["size"]
    if apps_sectors % MIB_SECTORS != 0:
        raise ValueError(f"AUTOAPK size ({apps_sectors}s) is not 1 MiB aligned")

    total_sectors = target_bytes // SECTOR
    last_usable = total_sectors - 34

    # 1. Place p14 (LINUX / Arch-R root+storage) at the end of the disk, 1 MiB aligned.
    archr_sectors = archr_gib * GIB_SECTORS
    if archr_gib < 8:
        raise ValueError("Arch-R size (--archr-gib) must be at least 8 GiB")
    p14_start = ((last_usable + 1 - archr_sectors) // MIB_SECTORS) * MIB_SECTORS
    p14_end = last_usable
    if p14_start <= USERDATA_START + apps_sectors * 2:
        raise ValueError("Target disk too small for both andr36oid and Arch-R")

    # Remaining span [USERDATA_START .. p14_start - 1] is shared by userdata + AUTOAPK + optional EASYROMS.
    avail_end = p14_start - 1
    free_sectors = avail_end - USERDATA_START + 1
    min_android_sectors = 8 * GIB_SECTORS
    if free_sectors < min_android_sectors:
        raise ValueError(
            f"Only {free_sectors / GIB_SECTORS:.2f} GiB left for Android (need >= 8 GiB)"
        )

    # 2. Place Android (p6 userdata + p13 AUTOAPK) starting at USERDATA_START.
    if no_roms:
        android_end = avail_end
    else:
        if android_gib <= 0:
            want_sectors = min(free_sectors // 2, 64 * GIB_SECTORS)
        else:
            want_sectors = android_gib * GIB_SECTORS
        want_sectors = max(want_sectors, min_android_sectors)
        android_end = ((USERDATA_START + want_sectors) // MIB_SECTORS) * MIB_SECTORS - 1
        if android_end > avail_end or (avail_end - android_end) < GIB_SECTORS:
            if android_gib > 0 and (avail_end - android_end) < GIB_SECTORS:
                # If requested Android size leaves < 1 GiB for EASYROMS, drop EASYROMS or clamp
                android_end = avail_end
            else:
                android_end = avail_end

    p13_start = ((android_end + 1 - apps_sectors) // MIB_SECTORS) * MIB_SECTORS
    p13_end = android_end
    p6_start = USERDATA_START
    p6_end = p13_start - 1

    if p6_end - p6_start + 1 < apps_sectors:
        raise ValueError("Not enough space for Android userdata before AUTOAPK")

    # 3. Optional p7 (EASYROMS) fills [p13_end + 1 .. p14_start - 1].
    p7 = None
    if not no_roms and p13_end < avail_end:
        p7_start = p13_end + 1
        p7_end = avail_end
        if p7_start % MIB_SECTORS != 0:
            raise ValueError("Internal alignment error on EASYROMS start")
        if p7_end - p7_start + 1 >= GIB_SECTORS:
            p7 = {"number": 7, "name": "EASYROMS", "start": p7_start, "end": p7_end, "size": p7_end - p7_start + 1}

    plan = {
        "target_bytes": target_bytes,
        "total_sectors": total_sectors,
        "last_usable": last_usable,
        "copy_prefix_bytes": USERDATA_START * SECTOR,
        "apps_src_offset": apps_src["start"] * SECTOR,
        "apps_size_bytes": apps_sectors * SECTOR,
        "partitions": {
            "userdata": {"number": 6, "name": "userdata", "start": p6_start, "end": p6_end, "size": p6_end - p6_start + 1},
            "AUTOAPK": {"number": 13, "name": "AUTOAPK", "start": p13_start, "end": p13_end, "size": p13_end - p13_start + 1},
            "LINUX": {"number": 14, "name": "LINUX", "start": p14_start, "end": p14_end, "size": p14_end - p14_start + 1},
        },
    }
    if p7:
        plan["partitions"]["EASYROMS"] = p7

    lines = ["prepared-1"]
    for key in ("userdata", "AUTOAPK", "EASYROMS", "LINUX"):
        if key in plan["partitions"]:
            p = plan["partitions"][key]
            lines.append(f"{key} {p['start']} {p['end']}")
    plan["layout_txt"] = "\n".join(lines) + "\n"
    return src, plan


def encode_gpt(total_sectors: int, disk_guid: bytes, parts_map: dict):
    raw = bytearray(GPT_ENTRIES * GPT_ENTRY_SIZE)
    for num, p in parts_map.items():
        idx = num - 1
        off = idx * GPT_ENTRY_SIZE
        raw[off:off + 16] = p["type"]
        raw[off + 16:off + 32] = p["guid"]
        struct.pack_into("<QQQ", raw, off + 32, p["start"], p["end"], p["flags"])
        name_u16 = p["name"].encode("utf-16-le")
        if len(name_u16) > 72:
            raise ValueError(f"Partition name too long: {p['name']}")
        raw[off + 56:off + 56 + len(name_u16)] = name_u16

    last_lba = total_sectors - 1
    first_usable = 34
    last_usable = last_lba - 33
    entries_crc = crc32(raw)

    def make_header(my_lba: int, alt_lba: int, entries_lba: int) -> bytes:
        h = bytearray(512)
        h[0:8] = b"EFI PART"
        struct.pack_into("<II", h, 8, 0x00010000, 92)
        struct.pack_into("<QQQQ", h, 24, my_lba, alt_lba, first_usable, last_usable)
        h[56:72] = disk_guid
        struct.pack_into("<QIII", h, 72, entries_lba, GPT_ENTRIES, GPT_ENTRY_SIZE, entries_crc)
        struct.pack_into("<I", h, 16, crc32(h[:92]))
        return bytes(h)

    mbr = bytearray(512)
    mbr[510:512] = b"\x55\xaa"
    mbr[447:454] = bytes([0x00, 0x02, 0x00, 0xEE, 0xFF, 0xFF, 0xFF])
    struct.pack_into("<II", mbr, 454, 1, min(last_lba, 0xFFFFFFFF))

    head = bytes(mbr) + make_header(1, last_lba, 2) + bytes(raw)
    tail = bytes(raw) + make_header(last_lba, 1, last_lba - 32)
    return head, tail


def write_gpt(src_path: str, target_path: str, archr_gib: int, android_gib: int, no_roms: bool):
    target_bytes = get_size_bytes(target_path)
    src, plan = plan_layout(src_path, target_bytes, archr_gib, android_gib, no_roms)

    parts_map = {}
    for num in FROZEN_PARTS:
        parts_map[num] = dict(src["parts"][num])

    p6 = plan["partitions"]["userdata"]
    parts_map[6] = {
        "number": 6, "name": "userdata",
        "start": p6["start"], "end": p6["end"],
        "type": LINUX_TYPE, "guid": random_guid(), "flags": NO_DRIVE_LETTER,
    }
    p13 = plan["partitions"]["AUTOAPK"]
    parts_map[13] = {
        "number": 13, "name": "AUTOAPK",
        "start": p13["start"], "end": p13["end"],
        "type": BASIC_TYPE, "guid": random_guid(), "flags": 0,
    }
    if "EASYROMS" in plan["partitions"]:
        p7 = plan["partitions"]["EASYROMS"]
        parts_map[7] = {
            "number": 7, "name": "EASYROMS",
            "start": p7["start"], "end": p7["end"],
            "type": BASIC_TYPE, "guid": random_guid(), "flags": 0,
        }
    p14 = plan["partitions"]["LINUX"]
    parts_map[14] = {
        "number": 14, "name": "LINUX",
        "start": p14["start"], "end": p14["end"],
        "type": LINUX_TYPE, "guid": random_guid(), "flags": NO_DRIVE_LETTER,
    }

    disk_guid = random_guid()
    head, tail = encode_gpt(plan["total_sectors"], disk_guid, parts_map)

    fd = os.open(target_path, os.O_RDWR)
    try:
        os.pwrite(fd, head, 0)
        os.pwrite(fd, tail, (plan["total_sectors"] - 33) * SECTOR)
        os.fsync(fd)
    finally:
        os.close(fd)

    return plan


def audit_target(target_path: str, boot_dir: str | None = None):
    """Exact verification of andr36oid layout_audit() + prepared_layout_valid()."""
    gpt = read_gpt(target_path, verify_backup=True)
    parts = gpt["parts"]
    total = gpt["total_sectors"]
    last_usable = total - 34

    if gpt["last_usable"] != last_usable:
        raise AssertionError(f"GPT last_usable={gpt['last_usable']} != {last_usable}")

    # 1. Exact partition numbers, names, types, bounds, non-overlap (layout_audit)
    seen_ranges = []
    for num, p in sorted(parts.items()):
        if num < 1 or num > 14:
            raise AssertionError(f"Unexpected GPT partition p{num} ({p['name']})")
        exp_name = EXPECTED_NAMES[num - 1]
        if p["name"] != exp_name:
            raise AssertionError(f"GPT p{num} expected {exp_name}, got {p['name']}")
        exp_type = BASIC_TYPE if num in (1, 7, 12, 13) else LINUX_TYPE
        if p["type"] != exp_type:
            raise AssertionError(f"GPT p{num} ({p['name']}) type GUID mismatch")
        if p["start"] < 34 or p["end"] < p["start"] or p["end"] > last_usable:
            raise AssertionError(f"GPT p{num} out of usable bounds")
        if num in FROZEN_PARTS:
            _, fs, fe, _, _ = FROZEN_PARTS[num]
            if p["start"] != fs or p["end"] != fe:
                raise AssertionError(f"Frozen p{num} changed: {p['start']}..{p['end']} != {fs}..{fe}")
        if num in (6, 12) and p["start"] != USERDATA_START:
            raise AssertionError(f"p{num} start {p['start']} != {USERDATA_START}")
        if num in (7, 13, 14) and p["start"] <= USERDATA_START:
            raise AssertionError(f"p{num} overlaps system")
        for onum, os_, oe_ in seen_ranges:
            if not (p["end"] < os_ or p["start"] > oe_):
                raise AssertionError(f"Partitions p{num} and p{onum} overlap")
        seen_ranges.append((num, p["start"], p["end"]))

    for num in FROZEN_PARTS:
        if num not in parts:
            raise AssertionError(f"Missing frozen partition p{num}")
    if 12 in parts:
        raise AssertionError("p12 AUTOAPK must not exist on a prepared-1 card")
    if 6 not in parts or 13 not in parts or 14 not in parts:
        raise AssertionError("Prepared multiboot card must contain p6 (userdata), p13 (AUTOAPK), p14 (LINUX)")

    # 2. prepared_layout_valid() checks
    if parts[2]["end"] != SYSTEM_END:
        raise AssertionError("p2 system end != SYSTEM_END")
    if parts[6]["start"] != USERDATA_START:
        raise AssertionError("p6 userdata start != USERDATA_START")
    if parts[6]["flags"] != NO_DRIVE_LETTER:
        raise AssertionError("p6 userdata missing NoDriveLetter (bit 63)")
    if parts[13]["start"] != parts[6]["end"] + 1 or parts[13]["start"] % MIB_SECTORS != 0:
        raise AssertionError("p13 AUTOAPK must start immediately after p6 on 1 MiB boundary")
    if parts[14]["end"] != last_usable or parts[14]["start"] % MIB_SECTORS != 0:
        raise AssertionError("p14 LINUX must be 1 MiB aligned and end at total_sectors - 34")

    expected_tail = parts[14]["start"] - 1
    if 7 in parts:
        if parts[7]["start"] != parts[13]["end"] + 1 or parts[7]["start"] % MIB_SECTORS != 0:
            raise AssertionError("p7 EASYROMS must start immediately after p13 on 1 MiB boundary")
        if parts[7]["end"] != expected_tail:
            raise AssertionError(f"p7 EASYROMS end {parts[7]['end']} != {expected_tail}")
    else:
        if parts[13]["end"] != expected_tail:
            raise AssertionError(f"p13 AUTOAPK end {parts[13]['end']} != {expected_tail}")

    # 3. Verify userdata first 1 MiB is zeroed (triggers fresh Android f2fs format)
    with open(target_path, "rb") as f:
        f.seek(parts[6]["start"] * SECTOR)
        head_mb = f.read(1024 * 1024)
        if any(head_mb):
            raise AssertionError("p6 userdata first 1 MiB is not zeroed")

    # 4. Verify BOOT/andr36oid-layout.txt if boot_dir provided
    if boot_dir:
        lpath = os.path.join(boot_dir, "andr36oid-layout.txt")
        if not os.path.isfile(lpath):
            raise AssertionError(f"Missing {lpath}")
        lines = [l.strip() for l in open(lpath, "r", encoding="utf-8") if l.strip()]
        if lines[0] != "prepared-1":
            raise AssertionError(f"andr36oid-layout.txt header is {lines[0]!r}, expected 'prepared-1'")
        spans = {}
        for line in lines[1:]:
            toks = line.split()
            if len(toks) != 3:
                raise AssertionError(f"Malformed line in andr36oid-layout.txt: {line!r}")
            spans[toks[0]] = (int(toks[1]), int(toks[2]))
        for key, num in (("userdata", 6), ("AUTOAPK", 13), ("LINUX", 14)):
            if spans.get(key) != (parts[num]["start"], parts[num]["end"]):
                raise AssertionError(f"andr36oid-layout.txt mismatch for {key}")
        if 7 in parts:
            if spans.get("EASYROMS") != (parts[7]["start"], parts[7]["end"]):
                raise AssertionError("andr36oid-layout.txt mismatch for EASYROMS")
        elif "EASYROMS" in spans:
            raise AssertionError("andr36oid-layout.txt lists EASYROMS but p7 is absent")

    return gpt


def main():
    ap = argparse.ArgumentParser(description="R36S GPT Multiboot layout tool")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_plan = sub.add_parser("plan")
    p_plan.add_argument("--src", required=True)
    p_plan.add_argument("--target-bytes", type=int, required=True)
    p_plan.add_argument("--archr-gib", type=int, default=20)
    p_plan.add_argument("--android-gib", type=int, default=20)
    p_plan.add_argument("--no-roms", action="store_true")

    p_write = sub.add_parser("write")
    p_write.add_argument("--src", required=True)
    p_write.add_argument("--target", required=True)
    p_write.add_argument("--archr-gib", type=int, default=20)
    p_write.add_argument("--android-gib", type=int, default=20)
    p_write.add_argument("--no-roms", action="store_true")

    p_audit = sub.add_parser("audit")
    p_audit.add_argument("--target", required=True)
    p_audit.add_argument("--boot-dir", default=None)

    args = ap.parse_args()
    if args.cmd == "plan":
        _, plan = plan_layout(args.src, args.target_bytes, args.archr_gib, args.android_gib, args.no_roms)
        print(json.dumps(plan, indent=2))
    elif args.cmd == "write":
        plan = write_gpt(args.src, args.target, args.archr_gib, args.android_gib, args.no_roms)
        print(json.dumps(plan, indent=2))
    elif args.cmd == "audit":
        gpt = audit_target(args.target, args.boot_dir)
        print(f"AUDIT OK: {len(gpt['parts'])} GPT partitions verified (total {gpt['total_sectors']}s)")
        for num in sorted(gpt["parts"]):
            p = gpt["parts"][num]
            mib = p["size"] * SECTOR / (1024 * 1024)
            print(f"  p{num:2d}  {p['name']:10s}  {p['start']:10d}..{p['end']:10d}  ({mib:8.1f} MiB)")


if __name__ == "__main__":
    main()
