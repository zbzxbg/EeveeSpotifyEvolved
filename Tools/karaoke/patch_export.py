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
        raise ProfileError(
            f"UUID 不符：{image.uuid.hex()} ≠ {profile['uuid']}"
            f"（profile 针对 Spotify {profile.get('spotify_version', '?')}；"
            "换版本要重新定位观察点，不能沿用这份 profile）"
        )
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


# ── 生成头文件 ──────────────────────────────────────────────────────────────
#
# C 侧要知道的东西全在这里，而且全部从 profile 的窗口字节**推导**出来，
# 不写死偏移。换一份 profile 时，如果 Spotify 改了字段布局，推导会失败而不是
# 悄悄读错内存。

def _word(code: bytes, index: int) -> int:
    return struct.unpack_from("<I", code, index * 4)[0]


def _is_bl(word: int) -> bool:
    return word >> 26 == 0b100101


def _bytes(value: bytes) -> str:
    return ",".join(f"0x{x:02x}" for x in value)


def _window(profile: dict, name: str) -> tuple[int, bytes]:
    value = profile["export"]["windows"][name]
    return int(value["address"], 16), bytes.fromhex(value["bytes"])


def _points_header(profile: dict, points, prefix: str, title: str) -> str:
    lines = [f"// {title}", "#pragma once", "#include <stdint.h>"]
    base = int(profile["preferred_address"], 16)
    for point in points:
        head = struct.pack("<I", branch(point["entry"], point["cave"]))
        lines += [
            f"static const uintptr_t {prefix}{point['name']}Offset=0x{point['entry'] - base:x};",
            f"static const uintptr_t {prefix}{point['name']}CaveOffset=0x{point['cave'] - base:x};",
            f"static const uint8_t {prefix}{point['name']}Head[]={{{_bytes(head)}}};",
            f"static const uint8_t {prefix}{point['name']}Code[]={{{_bytes(point['code'])}}};",
        ]
    return "\n".join(lines) + "\n"


def observation_header(profile: dict, points) -> str:
    """八个 V2 观察点的入口地址、cave 与整段机器码。"""
    return _points_header(profile, [p for p in points if p["kind"] != 10],
                          "SAPExportV2", "观察式 trampoline 的入口与 cave（解密观察用）。")


def unseal_header(profile: dict, points) -> str:
    """UnsealedMediaKey 观察点，外加它前后两段用于自证的原始指令。"""
    base = int(profile["preferred_address"], 16)
    unseal = [p for p in points if p["kind"] == 10]
    guard_address, guard = _window(profile, "unseal_guard")
    caller_address, caller = _window(profile, "unseal_caller")
    text = _points_header(profile, unseal, "SAPExportV2", "解封密钥观察点（UnsealedMediaKey）。")
    text += (f"static const uintptr_t SAPMediaUnsealCodeOffset=0x{guard_address - base:x};\n"
             f"static const uint8_t SAPMediaUnsealCode[]={{{_bytes(guard[:8])}}};\n"
             f"static const uintptr_t SAPMediaUnsealCallerOffset=0x{caller_address - base:x};\n"
             f"static const uint8_t SAPMediaUnsealCallerCode[]={{{_bytes(caller)}}};\n")
    return text


def layout_header(profile: dict) -> str:
    """回调字段访问的原始指令，用来在运行时确认 ABI 没变。"""
    base = int(profile["preferred_address"], 16)
    lines = ["// 回调字段访问的原始指令（运行时自证 ABI）。", "#pragma once", "#include <stdint.h>"]
    for index in range(4):
        address, code = _window(profile, f"layout{index}")
        lines += [f"static const uintptr_t SAPExportLayoutOffset{index}=0x{address - base:x};",
                  f"static const uint8_t SAPExportLayoutCode{index}[]={{{_bytes(code)}}};"]
    return "\n".join(lines) + "\n"


def storage_layout_header(profile: dict) -> str:
    """缓存所有者里的 SHA1 / AES 设置 / 命名空间构造。"""
    base = int(profile["preferred_address"], 16)
    address, code = _window(profile, "cache_storage_owner")
    return "\n".join(["// 缓存所有者的 SHA1、AES 密钥设置与命名空间构造。", "#pragma once",
                      "#include <stdint.h>",
                      f"static const uintptr_t SAPCacheStorageOwnerOffset=0x{address - base:x};",
                      f"static const uint8_t SAPCacheStorageOwnerCode[]={{{_bytes(code)}}};"]) + "\n"


def sites_header(profile: dict, points) -> str:
    """运行时要用、但只能从窗口字节推出来的字段偏移。"""
    base = int(profile["preferred_address"], 16)
    layout1_address, layout1 = _window(profile, "layout1")
    second = _word(layout1, 1)
    if _is_bl(second):
        # 9.2.6 把描述符读取 outlining 成 helper：bl helper; ldr x9,[x9,#0x10]; add x2,x8,#4。
        helper_address, helper = _window(profile, "layout1_helper")
        delta = second & 0x3FFFFFF
        if delta & (1 << 25):
            delta -= 1 << 26
        if (layout1_address + 4 + delta * 4 != helper_address
                or _word(helper, 3) != 0xD65F03C0
                or _word(layout1, 3) != 0x91001102):
            raise ProfileError("layout1 里的 outlined 所有者描述符访问与预期不符")
        second = _word(helper, 1)
    elif _word(layout1, 4) != 0x91001101:
        raise ProfileError("layout1 里的所有者描述符访问与预期不符")
    if second & 0xFFC003FF != 0xF9400268:
        raise ProfileError("layout1 里的所有者描述符读取与预期不符")
    descriptor = ((second >> 10) & 0xFFF) * 8

    caller, caller_code = _window(profile, "unseal_caller")
    if _word(caller_code, 5) != 0xD63F0100:
        raise ProfileError("unseal_caller 窗口没有以 blr x8 结束")

    owner, owner_code = _window(profile, "cache_storage_owner")
    for offset in (0x20, 0x2C):
        if not _is_bl(_word(owner_code, offset // 4 - 1)):
            raise ProfileError("缓存所有者的返回地址前面不是一条调用")

    body_address, body = _window(profile, "cache_key_body")
    first = _word(body, 0)
    if first & 0xFFC003FF == 0x3DC00000:      # ldr q0,[x0,#imm*16]
        namespace = ((first >> 10) & 0xFFF) * 16
        if _word(body, 2) != 0xB9400008 | ((namespace + 16) // 4 << 10):
            raise ProfileError("缓存命名空间的尾随读取与预期不符")
    elif first & 0xFFC003FF == 0xB9400008 and len(body) >= 28:
        add = _word(body, 2)                   # add x8,x0,#member ; ldr q0,[x8]
        if add & 0xFFC003FF != 0x91000008 or _word(body, 3) != 0x3DC00100:
            raise ProfileError("缓存命名空间的向量读取与预期不符")
        namespace = (add >> 10) & 0xFFF
        if ((first >> 10) & 0xFFF) * 4 != namespace + 16:
            raise ProfileError("缓存命名空间成员不连续")
    else:
        raise ProfileError("不支持的缓存命名空间读取布局")

    context = int(profile["export"]["points"]["MediaContext"]["address"], 16)
    return "\n".join([
        "// 从已验证的窗口推导出的运行时字段偏移。", "#pragma once", "#include <stdint.h>",
        f"static const uintptr_t SAPExportOwnerDescriptorOffset=0x{descriptor:x};",
        f"static const uintptr_t SAPExportCacheNamespaceOffset=0x{namespace:x};",
        f"static const uintptr_t SAPExportUnsealCallerReturnOffset=0x{caller - base + 0x18:x};",
        f"static const uintptr_t SAPExportCacheKeyBodyOffset=0x{body_address - base:x};",
        f"static const uint8_t SAPExportCacheKeyBody[]={{{_bytes(body)}}};",
        f"static const uintptr_t SAPCacheStorageOwnerReturnA=0x{owner - base + 0x20:x};",
        f"static const uintptr_t SAPCacheStorageOwnerReturnB=0x{owner - base + 0x2C:x};",
        f"static const uintptr_t SAPExportMediaContextOffset=0x{context - base:x};"]) + "\n"


def target_header(profile: dict) -> str:
    """Spotify 版本与 UUID：观察层用它拒绝在不匹配的二进制上工作。"""
    return "\n".join([
        "// 目标 Spotify 的版本与 UUID。", "#pragma once", "#include <stdint.h>",
        f'#define SAP_SPOTIFY_VERSION "{profile["spotify_version"]}"',
        f'#define SAP_SPOTIFY_UUID_HEX "{profile["uuid"]}"',
        f'#define SAP_SPOTIFY_UUID_BYTES {{{_bytes(bytes.fromhex(profile["uuid"]))}}}']) + "\n"


def headers(profile: dict, points) -> dict[str, str]:
    """生成全部头文件的内容；构建时与仓库里的逐字节比对。

    `points` 必须来自 `plan()` —— 头文件里的机器码和入口偏移都是实际要写进
    二进制的那一份，不能另算一遍，否则两边可能悄悄分叉。
    """
    return {
        "ExportObservationV2Patch.h": observation_header(profile, points),
        "ExportMediaUnsealPatch.h": unseal_header(profile, points),
        "ExportLayout.h": layout_header(profile),
        "CacheStorageLayout.h": storage_layout_header(profile),
        "ExportSites.h": sites_header(profile, points),
        "TargetProfile.h": target_header(profile),
    }


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="把观察式 trampoline 装进 Spotify 可执行文件")
    parser.add_argument("binary", type=Path, help="Payload/Spotify.app/Spotify")
    parser.add_argument("--profile", type=Path, required=True, help="target profile 的 JSON")
    parser.add_argument("-o", "--output", type=Path, help="输出路径；省略则只核对")
    parser.add_argument("--headers", type=Path, metavar="DIR",
                        help="生成 C 侧头文件到 DIR（通常是 Sources/EeveeSpotifyC/Generated）")
    parser.add_argument("--check-headers", action="store_true",
                        help="只校验 DIR 里的头文件与当前 profile 一致；不一致时退出码 1")
    args = parser.parse_args(argv)

    profile = json.loads(args.profile.read_text(encoding="utf-8"))
    data = args.binary.read_bytes()
    try:
        image = Image(data)
        points = plan(image, profile)
        patched, report = patch(data, profile)
        generated = headers(profile, points)
    except ProfileError as error:
        print(f"拒绝打补丁：{error}", file=sys.stderr)
        return 1

    if args.headers or args.check_headers:
        folder = args.headers
        if folder is None:
            print("--check-headers 需要同时给出 --headers DIR", file=sys.stderr)
            return 1
        stale = []
        for name, expected in generated.items():
            path = folder / name
            if args.check_headers:
                if not path.is_file() or path.read_text(encoding="utf-8") != expected:
                    stale.append(name)
            else:
                folder.mkdir(parents=True, exist_ok=True)
                path.write_text(expected, encoding="utf-8")
                print(f"  写出 {name}")
        if stale:
            print("头文件已过期，请重新生成：" + "、".join(stale), file=sys.stderr)
            return 1
        if args.check_headers:
            print(f"头文件一致（{len(generated)} 个）")
        return 0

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
