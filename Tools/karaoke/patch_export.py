#!/usr/bin/env python3
r"""把观察式 trampoline 装进 Spotify 可执行文件（纯字节补丁，不改运行时内存）。

上游在构建期做同一件事，但它依赖 `xcrun clang` 编一段 .S 再抽 `__text`。
`trampoline.py` 已经把那段指令的编码算出来了，这里补上另一半：**改哪个字节**。

一个观察点 = 两处写入：

  · 入口：原函数开头的 `displaced` 条指令换成一条 `b <cave>`；
  · cave：`__TEXT` 的零填充区里放 trampoline，骨架末尾接回被搬走的原指令，
    再一条 `b` 跳回 `entry + len(displaced)`。

cave 的地址、每个点的 kind、被搬走的原指令都来自 target profile 的 `export` 段，
不是猜的。补丁前逐条核对，任一处不符就整体拒绝 —— 半套补丁比没有补丁更难查。

用法：
    python Tools/karaoke/patch_export.py <Spotify二进制> --profile <targets/spotify-9.2.2.json>
    python Tools/karaoke/patch_export.py <Spotify二进制> --profile ... -o Spotify.patched

不给 `-o` 时只核对与试算，不落盘。
"""

from __future__ import annotations

import argparse
import json
import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import trampoline as T  # noqa: E402

LC_SEGMENT_64 = 0x19
LC_SYMTAB = 0x02
LC_DYSYMTAB = 0x0B
LC_UUID = 0x1B
MH_MAGIC_64 = 0xFEEDFACF
CPU_TYPE_ARM64 = 0x0100000C
VM_PROT_EXECUTE = 0x04
VM_PROT_READ = 0x01


class ProfileError(RuntimeError):
    """profile 与实际二进制对不上。"""


# ── Mach-O 布局 ─────────────────────────────────────────────────────────────

def layout(data: bytes):
    """返回 (load commands 结束偏移, 第一个 section 的文件偏移, segments, uuid)。"""
    magic, cpu, _, _, count, size = struct.unpack_from("<6I", data)
    if magic != MH_MAGIC_64 or cpu != CPU_TYPE_ARM64:
        raise ProfileError("需要 thin arm64 Mach-O")
    cursor = 32
    segments = []
    first_section = len(data)
    uuid = None
    symtab = dysymtab = None
    for _ in range(count):
        command, length = struct.unpack_from("<II", data, cursor)
        if length < 8 or cursor + length > 32 + size:
            raise ProfileError("load command 长度非法")
        if command == LC_SEGMENT_64:
            name = data[cursor + 8:cursor + 24].split(b"\0")[0]
            vm, vmsize, fileoff, filesize = struct.unpack_from("<QQQQ", data, cursor + 24)
            _, initprot, nsections = struct.unpack_from("<III", data, cursor + 56)
            sections = []
            for index in range(nsections):
                section = cursor + 72 + index * 80
                sectname = data[section:section + 16].split(b"\0")[0]
                addr, secsize = struct.unpack_from("<QQ", data, section + 32)
                offset = struct.unpack_from("<I", data, section + 48)[0]
                reserved = struct.unpack_from("<III", data, section + 68)
                sections.append((sectname, addr, secsize, offset, reserved))
                if offset:
                    first_section = min(first_section, offset)
            segments.append((name, vm, vmsize, fileoff, filesize, initprot, sections))
        elif command == LC_SYMTAB:
            symtab = struct.unpack_from("<IIII", data, cursor + 8)
        elif command == LC_DYSYMTAB:
            dysymtab = struct.unpack_from("<18I", data, cursor + 8)
        elif command == LC_UUID:
            uuid = data[cursor + 8:cursor + 24]
        cursor += length
    if cursor != 32 + size:
        raise ProfileError("load commands 总长与头部不符")
    return cursor, first_section, segments, uuid, symtab, dysymtab


def text_segment(segments):
    for segment in segments:
        if segment[0] == b"__TEXT":
            return segment
    raise ProfileError("没有 __TEXT 段")


def text_tail_padding(segments) -> tuple[int, int]:
    """`__TEXT` 里最后一个 section 之后、段末尾之前的零填充区（文件偏移）。

    Spotify 的 `__TEXT` 尾部留了一截不属于任何 section 的页，补丁就住在这里：
    它在段内、可执行、且没有任何符号指向它。
    """
    name, vm, vmsize, fileoff, filesize, initprot, sections = text_segment(segments)
    section_end = fileoff
    for _, _, size, offset, _ in sections:
        if offset:
            if offset < fileoff or offset + size > fileoff + filesize:
                raise ProfileError(f"section 超出 __TEXT 的文件范围")
            section_end = max(section_end, offset + size)
    return section_end, fileoff + filesize


class Image:
    """把 vm 地址翻译成文件偏移，并保证落在可读可执行的 __TEXT 里。"""

    def __init__(self, data: bytes):
        self.data = data
        self.commands_end, self.first_section, self.segments, self.uuid, self.symtab, self.dysymtab = layout(data)
        _, vm, _, fileoff, filesize, initprot, _ = text_segment(self.segments)
        self.vm = vm
        self.fileoff = fileoff
        self.filesize = filesize
        self.protection = initprot

    def offset(self, address: int, length: int) -> int:
        if not (self.vm <= address and address + length <= self.vm + self.filesize):
            raise ProfileError(f"地址 {address:#x} 不在 __TEXT 的文件范围内")
        return self.fileoff + address - self.vm

    def is_executable(self) -> bool:
        return self.protection & (VM_PROT_READ | VM_PROT_EXECUTE) == VM_PROT_READ | VM_PROT_EXECUTE

    def stub_binding(self, address: int) -> bytes:
        """返回 `address` 处那个 stub 实际绑定的符号名。

        trampoline 靠 `dlsym` 解析自己的入口符号；如果这个 stub 绑的是别的导入，
        观察点会在运行时跳到不相干的函数上，而静态检查完全看不出来。
        """
        stubs = None
        for _, _, _, _, _, _, sections in self.segments:
            for sectname, addr, size, _, reserved in sections:
                if sectname == b"__stubs" and addr <= address < addr + size:
                    stubs = (addr, reserved[0], reserved[1])
        if stubs is None or not self.symtab or not self.dysymtab:
            raise ProfileError("找不到 __stubs / symtab，无法核对 dlsym 绑定")
        addr, first, width = stubs
        width = width or 12
        if (address - addr) % width:
            raise ProfileError("__stubs 布局与预期不符")
        index_at = self.dysymtab[12] + 4 * (first + (address - addr) // width)
        index = struct.unpack_from("<I", self.data, index_at)[0]
        if index >= self.symtab[1]:
            raise ProfileError("间接符号索引越界")
        string = self.symtab[2] + struct.unpack_from("<I", self.data, self.symtab[0] + 16 * index)[0]
        return self.data[string:self.data.index(b"\0", string)]


# ── profile ─────────────────────────────────────────────────────────────────

def cave_of(export: dict, point: dict) -> int:
    if "cave" in point:
        return int(point["cave"], 16)
    return int(export["cave_base"], 16) + int(point["kind"]) * int(export["cave_stride"])


def branch(source: int, destination: int) -> int:
    delta = destination - source
    if delta % 4 or not -(1 << 27) <= delta < (1 << 27):
        raise ProfileError(f"分支超出 ±128 MiB：{source:#x} → {destination:#x}")
    return 0x14000000 | ((delta // 4) & 0x3FFFFFF)


# 这些指令的立即数相对 **pc** 编码。搬到 cave 里执行时 pc 变了，同样的
# 机器字会指向别处 —— 它们不能出现在被搬走的那几条里，必须留在原地。
PC_RELATIVE_MASKS = (
    (0x7C000000, 0x14000000, "B/BL"),
    (0x1F000000, 0x10000000, "ADR/ADRP"),
    (0x3B000000, 0x18000000, "LDR (literal)"),
    (0x7E000000, 0x34000000, "CBZ/CBNZ"),
    (0x7E000000, 0x36000000, "TBZ/TBNZ"),
)


def check_relocatable(name: str, displaced: bytes) -> None:
    for index in range(0, len(displaced) - len(displaced) % 4, 4):
        word = struct.unpack_from("<I", displaced, index)[0]
        for mask, value, label in PC_RELATIVE_MASKS:
            if word & mask == value:
                raise ProfileError(f"{name} 的第 {index // 4} 条是 {label}，相对 pc 编码，不能搬到 cave")


def plan(image: Image, profile: dict) -> list[dict]:
    """逐点核对 profile 与二进制，返回每个点的入口、cave 与机器码。"""
    if image.uuid != bytes.fromhex(profile["uuid"]):
        raise ProfileError(f"UUID 不符：{image.uuid.hex()} ≠ {profile['uuid']}")
    if not image.is_executable():
        raise ProfileError("__TEXT 不是可执行段")

    native = profile["native"]
    stub = int(native["dlsym_stub"], 16)
    stub_head = bytes.fromhex(native["dlsym_stub_head"])
    at = image.offset(stub, len(stub_head))
    if image.data[at:at + len(stub_head)] != stub_head:
        raise ProfileError("dlsym stub 的字节与 profile 不符")
    if image.stub_binding(stub) != b"_dlsym":
        raise ProfileError(f"stub {stub:#x} 绑定的不是 _dlsym")

    export = profile["export"]
    for name, window in export.get("windows", {}).items():
        expected = bytes.fromhex(window["bytes"])
        start = image.offset(int(window["address"], 16), len(expected))
        if image.data[start:start + len(expected)] != expected:
            raise ProfileError(f"窗口 {name} 的字节与 profile 不符")

    tail_start, tail_end = text_tail_padding(image.segments)
    points = []
    for name, point in export["points"].items():
        entry = int(point["address"], 16)
        cave = cave_of(export, point)
        displaced = bytes.fromhex(point["original"])
        check_relocatable(name, displaced)
        code = T.trampoline(int(point["kind"]), cave, stub, entry, displaced)

        entry_at = image.offset(entry, len(displaced))
        if image.data[entry_at:entry_at + len(displaced)] != displaced:
            raise ProfileError(f"{name} 入口的原指令与 profile 不符")
        cave_at = image.offset(cave, len(code))
        in_header = image.commands_end <= cave_at and cave_at + len(code) <= image.first_section
        in_tail = tail_start <= cave_at and cave_at + len(code) <= tail_end
        if not (in_header or in_tail):
            raise ProfileError(f"{name} 的 cave 落在已声明的 section 里")
        if any(image.data[cave_at:cave_at + len(code)]):
            raise ProfileError(f"{name} 的 cave 不是空的")

        points.append({"name": name, "kind": int(point["kind"]), "entry": entry, "cave": cave,
                       "entry_at": entry_at, "cave_at": cave_at, "displaced": displaced, "code": code})
    return points


def patch(data: bytes, profile: dict) -> tuple[bytes, dict]:
    image = Image(data)
    points = plan(image, profile)
    out = bytearray(data)
    changes = []
    for point in points:
        out[point["cave_at"]:point["cave_at"] + len(point["code"])] = point["code"]
        head = struct.pack("<I", branch(point["entry"], point["cave"]))
        out[point["entry_at"]:point["entry_at"] + len(point["displaced"])] = head + point["displaced"][4:]
        changes.append({"boundary": point["name"], "kind": point["kind"],
                        "entry": hex(point["entry"]), "cave": hex(point["cave"]),
                        "trampoline_bytes": len(point["code"])})
    return bytes(out), {"spotify_version": profile.get("spotify_version"), "uuid": image.uuid.hex(),
                        "register_frame_bytes": T.FRAME_SIZE, "boundaries": changes}


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="把观察式 trampoline 装进 Spotify 可执行文件")
    parser.add_argument("binary", type=Path, help="Payload/Spotify.app/Spotify")
    parser.add_argument("--profile", type=Path, required=True, help="target profile 的 JSON")
    parser.add_argument("-o", "--output", type=Path, help="输出路径；省略则只核对")
    args = parser.parse_args(argv)

    profile = json.loads(args.profile.read_text(encoding="utf-8"))
    data = args.binary.read_bytes()
    try:
        patched, report = patch(data, profile)
    except ProfileError as error:
        print(f"拒绝打补丁：{error}", file=sys.stderr)
        return 1

    for change in report["boundaries"]:
        print(f"  {change['boundary']:18s} kind={change['kind']:2d} "
              f"{change['entry']} → {change['cave']}  {change['trampoline_bytes']} bytes")
    print(f"\n{len(report['boundaries'])} 个观察点核对通过")

    if args.output:
        args.output.write_bytes(patched)
        print(f"已写入 {args.output}")
    else:
        print("未指定 -o，只核对不落盘")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
