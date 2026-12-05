"""打补丁流程的回归测试（纯 Python，不需要 IPA 也不需要编译器）。

`Tools/karaoke/patch_export.py` 决定往 Spotify 二进制里写哪些字节。它写错
一个字节，症状是设备上 `blr` 跳飞、Spotify 起不来，而那时离改动已经隔了
一次 CI 构建 + 一次签名 + 一次安装。

所以这里用一个**自己造的最小 Mach-O** 走完整条路径：造一个带 `__TEXT`
尾部填充、一个 dlsym stub、九个观察点的假二进制，打补丁，再逐条验证：

- 入口换成 `b <cave>`，被搬走的其余字节原样留在原地；
- cave 里放的是 `trampoline()` 算出来的那段机器码；
- cave 末尾那条 `b` 跳回 `entry + len(displaced)`；
- 除了这些位置，文件一个字节都没变。

假二进制的字段布局照着真实 9.2.2 的那份（`__TEXT` 可执行、cave 在最后一个
section 之后的零填充里），所以这条路径与真机走的是同一段代码。
"""

import hashlib
import json
import pathlib
import struct
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools/karaoke"))

import patch_export as P  # noqa: E402
import trampoline as T  # noqa: E402

failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


# ── 造一个最小可用的 arm64 Mach-O ─────────────────────────────────────────
#
# 布局：header + LC_SEGMENT_64(__TEXT, 1 section) + LC_UUID + LC_SYMTAB
#       + LC_DYSYMTAB，后面是文件体。
#   __text 从 0x1000 开始，长 0x2000；之后是 0x1000 的零填充（cave 区）。
#   dlsym stub 放在 __text 里，用一段 12 字节的 `adrp; ldr; br` 表示，
#   并把它的符号索引指到 symtab 里的 `_dlsym`。

TEXT_VM = 0x100000000
TEXT_FILE = 0
TEXT_SIZE = 0x6000        # __TEXT 段（含尾部 cave 填充）
SECTION_AT = 0x1000
SECTION_SIZE = 0x1000     # __text 只有 0x1000，之后到 0x6000 全是 cave 区
CAVE_AT = 0x2000          # 最后一个 section 之后
DLSYM_AT = 0x1800
ENTRY_AT = 0x1200
DISPLACED = bytes.fromhex("ff0301d1fd7b03a9fdc30091e20308aa")   # 4 条，非 pc 相对

# 字符串表：\0_dlsym\0
STRINGS = b"\0_dlsym\0"
SYMTAB_INDEX_DLSYM = 1


def build_image() -> bytes:
    # 文件体 = __TEXT（含 cave 填充）+ 符号表 + 字符串表 + indirect table。
    data = bytearray(TEXT_SIZE + 0x200)

    segment_size = 72 + 80 * 2
    segment = struct.pack("<II", 0x19, segment_size)
    segment += b"__TEXT".ljust(16, b"\0")
    segment += struct.pack("<QQQQ", TEXT_VM, TEXT_SIZE, TEXT_FILE, TEXT_SIZE)
    segment += struct.pack("<IIII", 5, 5, 2, 0)
    # __text
    segment += b"__text".ljust(16, b"\0") + b"__TEXT".ljust(16, b"\0")
    segment += struct.pack("<QQ", TEXT_VM + SECTION_AT, SECTION_SIZE)
    segment += struct.pack("<II", SECTION_AT, 2)
    segment += struct.pack("<II", 0, 0)
    segment += struct.pack("<III", 0, 0, 0)
    segment += struct.pack("<I", 0)
    # __stubs：reserved1 是 indirect symbol table 的起始索引，reserved2 是 stub 宽度。
    segment += b"__stubs".ljust(16, b"\0") + b"__TEXT".ljust(16, b"\0")
    segment += struct.pack("<QQ", TEXT_VM + DLSYM_AT, 12)
    segment += struct.pack("<II", DLSYM_AT, 2)
    segment += struct.pack("<II", 0, 0)
    segment += struct.pack("<III", 0, SYMTAB_INDEX_DLSYM, 12)
    segment += struct.pack("<I", 0)

    uuid = struct.pack("<II", 0x1B, 24) + bytes(range(16))

    # 两处偏移稍后回填，先占位。
    symtab_cmd = struct.pack("<II", 0x02, 24) + struct.pack("<IIII", 0, 1, 0, 0)
    dysymtab_cmd = struct.pack("<II", 0x0B, 80) + struct.pack("<18I", *([0] * 18))

    commands = segment + uuid + symtab_cmd + dysymtab_cmd
    header = struct.pack("<8I", 0xFEEDFACF, 0x0100000C, 0, 6, 4, len(commands), 0, 0)
    data[0:len(header)] = header
    data[len(header):len(header) + len(commands)] = commands

    # 文件体。每个入口各自写一份被搬走的原指令（互不重叠），
    # 字符串表与符号表放在 __text 之后。
    for index in range(9):
        at = ENTRY_AT + index * 0x10
        data[at:at + len(DISPLACED)] = DISPLACED
    data[DLSYM_AT:DLSYM_AT + 12] = bytes.fromhex("909701f0106646f900021fd6")

    # 符号表放在文件末尾：nlist + 字符串表 + indirect table。
    # 注意用切片赋值会把 bytearray 截断，所以只写自己那一段。
    nlist = struct.pack("<IBBHQ", SYMTAB_INDEX_DLSYM, 0x01, 0, 0, 0)
    strings_at = TEXT_SIZE
    nlist_at = strings_at - len(nlist)
    data[nlist_at:strings_at] = nlist
    data[strings_at:strings_at + len(STRINGS)] = STRINGS

    # indirect symbol table：__stubs 的 reserved1 指向这里。
    indirect_at = strings_at + len(STRINGS)
    struct.pack_into("<I", data, indirect_at, SYMTAB_INDEX_DLSYM)

    # 回填 LC_SYMTAB：symoff / nsyms / stroff / strsize。
    # 位置 = header + segment + uuid + cmd(4) + cmdsize(4)。
    symtab_off = len(header) + segment_size + 24 + 8
    struct.pack_into("<IIII", data, symtab_off,
                     nlist_at, 1, strings_at, len(STRINGS))
    # 回填 LC_DYSYMTAB 的 indirectsymoff（18 个 u32 里的第 13 个，0-based 12）。
    dysymtab_off = len(header) + segment_size + 24 + 24 + 8
    struct.pack_into("<I", data, dysymtab_off + 12 * 4, indirect_at)

    return bytes(data)


def build_profile() -> dict:
    # 九个点各自一个入口（互不覆盖）与一个 cave，形状与真实 9.2.2 一致：
    # 入口分散在 __text 里，cave 落在最后一个 section 之后的零填充里。
    names = ["CacheKey", "StreamKey", "CacheCipher", "CacheCipherApple",
             "MediaKeyPath", "MediaKeyBlob", "MediaContext", "MediaRecord",
             "UnsealedMediaKey"]
    points = {}
    for index, name in enumerate(names):
        points[name] = {
            "address": hex(TEXT_VM + ENTRY_AT + index * 0x10),
            "original": DISPLACED.hex(),
            "kind": 10 if name == "UnsealedMediaKey" else index,
            "cave": hex(TEXT_VM + CAVE_AT + index * 512),
        }
    return {
        "spotify_version": "test",
        "uuid": bytes(range(16)).hex(),
        "preferred_address": hex(TEXT_VM),
        "native": {"dlsym_stub": hex(TEXT_VM + DLSYM_AT),
                   "dlsym_stub_head": "909701f0106646f900021fd6"},
        "export": {"cave_base": hex(TEXT_VM + CAVE_AT), "cave_stride": 512,
                   "points": points, "windows": {}},
    }


image = build_image()
profile = build_profile()
patched, report = P.patch(image, profile)

check(len(patched) == len(image), "打补丁改变了文件长度")


# ── 逐条验证 ───────────────────────────────────────────────────────────────

parsed = P.Image(patched)
stub = int(profile["native"]["dlsym_stub"], 16)

for name, point in profile["export"]["points"].items():
    entry = int(point["address"], 16)
    cave = P.cave_of(profile["export"], point)
    displaced = bytes.fromhex(point["original"])
    code = T.trampoline(int(point["kind"]), cave, stub, entry, displaced)

    entry_at = parsed.offset(entry, len(displaced))
    word = struct.unpack_from("<I", patched, entry_at)[0]
    check(word & 0xFC000000 == 0x14000000, f"{name}: 入口不是一条 b")
    offset = word & 0x3FFFFFF
    if offset >= 1 << 25:
        offset -= 1 << 26
    check(entry + offset * 4 == cave, f"{name}: 入口的 b 没跳到 cave")
    check(patched[entry_at + 4:entry_at + len(displaced)] == displaced[4:],
          f"{name}: 被搬走的指令没有原样留在入口")

    cave_at = parsed.offset(cave, len(code))
    check(patched[cave_at:cave_at + len(code)] == code, f"{name}: cave 里的机器码不对")

    # cave 末尾那条 b 必须跳回 entry + len(displaced)。
    resume_at = cave + len(code) - len(T.SYMBOL) - 4
    tail = struct.unpack_from("<I", patched, parsed.offset(resume_at, 4))[0]
    check(tail & 0xFC000000 == 0x14000000, f"{name}: 结尾不是一条 b")
    tail_offset = tail & 0x3FFFFFF
    if tail_offset >= 1 << 25:
        tail_offset -= 1 << 26
    check(resume_at + tail_offset * 4 == entry + len(displaced),
          f"{name}: 结尾的 b 没跳回 entry+len(displaced)")


# ── 只有预期位置被改动 ────────────────────────────────────────────────────

allowed = set()
for name, point in profile["export"]["points"].items():
    entry = int(point["address"], 16)
    cave = P.cave_of(profile["export"], point)
    displaced = bytes.fromhex(point["original"])
    code = T.trampoline(int(point["kind"]), cave, stub, entry, displaced)
    start = parsed.offset(entry, len(displaced))
    allowed |= set(range(start, start + len(displaced)))
    start = parsed.offset(cave, len(code))
    allowed |= set(range(start, start + len(code)))

changed = [i for i in range(len(image)) if image[i] != patched[i]]
stray = [i for i in changed if i not in allowed]
check(not stray, f"改动了预期之外的位置：{[hex(i) for i in stray[:5]]}")


# ── 拒绝不该打的补丁 ──────────────────────────────────────────────────────

# UUID 不符
wrong = dict(profile)
wrong["uuid"] = "00" * 16
try:
    P.patch(image, wrong)
    failures.append("UUID 不符时没有拒绝")
except P.ProfileError:
    pass

# 入口原指令不符（模拟换了 Spotify 版本）
tampered = bytearray(image)
tampered[ENTRY_AT] ^= 0xFF
try:
    P.patch(bytes(tampered), profile)
    failures.append("入口原指令不符时没有拒绝")
except P.ProfileError:
    pass

# cave 被占用
tampered = bytearray(image)
tampered[CAVE_AT] = 0x41
try:
    P.patch(bytes(tampered), profile)
    failures.append("cave 被占用时没有拒绝")
except P.ProfileError:
    pass

# cave 落进已声明的 section 里
bad = build_profile()
first = next(iter(bad["export"]["points"]))
bad["export"]["points"][first]["cave"] = hex(TEXT_VM + SECTION_AT + 0x100)
try:
    P.patch(image, bad)
    failures.append("cave 落在 section 里时没有拒绝")
except P.ProfileError:
    pass


if failures:
    print("打补丁回归测试失败：")
    for failure in failures:
        print(f"  · {failure}")
    raise SystemExit(1)

print(f"打补丁回归测试通过：{len(profile['export']['points'])} 个观察点的入口、"
      f"cave 与跳回地址都正确，改动 {len(changed)} 字节且无越界，"
      "四种错误 profile 都被拒绝。")
