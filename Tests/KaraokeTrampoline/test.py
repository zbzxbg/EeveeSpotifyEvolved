"""trampoline 编码器的回归测试（纯 Python，不需要工具链，也不需要 IPA）。

这里的期望值是**上游用 `xcrun clang` 编出来的那 9 段机器码的 sha256**。
钉住它有两个作用：改了编码器时立刻知道有没有动到产物；以及把四个容易
重犯的编码错误变成会红的东西 —— 每个错误都改得出"看起来合理"的字节。

- `adrp` 存的是**页数差**：两个地址先各自右移 12 位再相减。直接对字节差
  右移，在 pc 低 12 位不为 0 时会少一页，`blr` 就跳飞。
- 跳回原函数必须用 `b`。用 `bl` 会覆盖 x30，原函数 `ret` 回 cave。
- 骨架里要给 displaced 原指令留位，否则 `adr` 指进符号串中间。
- 符号串偏移不受 displaced 长度影响：displaced 与 `b` 都插在占位之前。
"""

import hashlib
import pathlib
import struct
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools/karaoke"))

import trampoline as T  # noqa: E402

# Spotify 9.2.0 的 profile：cave 在头部填充里、dlsym stub 也在附近，
# 页数差为正；9.2.2 是负的（cave 在 __TEXT 尾部）。两种符号都要覆盖。
PROFILE = {"base": 0x100000000, "cave_base": 0x10001E000, "stride": 512, "stub": 0x10A7BC268}
POINTS = [
    ("CacheKey", 0, 0x10001E000, 0x10559A704, "ff0301d1fd7b03a9fdc30091e20308aa", 407,
     "a3449894fb825021dfb6dfa8f410a894c7e1724b92c1e78cdc980790f4fd6583"),
    ("StreamKey", 1, 0x10D11F000, 0x10985AAD8, "ff0302d1f65705a9f44f06a9fd7b07a9", 407,
     "d4c60fd3c4a855e912f44bef1957e69bba7061d6f274e509de1c442eda9531b1"),
    ("CacheCipher", 2, 0x10001E400, 0x101A51D8C, "f657bda9f44f01a9fd7b02a9fd830091", 407,
     "c7c04bf248faa8a6126ff6769822cef3b5ce03f492d14e80120c9061d91d2c9f"),
    ("CacheCipherApple", 3, 0x10001E600, 0x1027929F4, "fa67bba9f85f01a9f65702a9f44f03a9", 407,
     "7947e8cb6f54fc2a02837ee1f201d1691aa1432a48191b0ad078b9aa928d1046"),
    ("MediaKeyPath", 4, 0x10001E800, 0x1061407A4, "ff4305d1fc6f0fa9fa6710a9f85f11a9", 407,
     "f4450fd0c3d497a336899f5d295553e5d564eeebd96dc589405f6b00502dd397"),
    ("MediaKeyBlob", 5, 0x10001EA00, 0x10774139C, "f657bda9f44f01a9fd7b02a9fd830091", 407,
     "f3c3f2222c27d0c7e56bcdf33874cf7fa92815dfbae84c9a56551ffd6d4d45e5"),
    ("MediaContext", 6, 0x10001EC00, 0x10503253C, "a15e4039", 395,
     "9977d1a6fbb0c5f3501f5b9fa8d00f6b9e9fca4176015c725d07bb3a28cec017"),
    ("MediaRecord", 7, 0x10001EE00, 0x10774142C, "fd7b42a9", 395,
     "f280f8bea72150fc30bf57b09ccf1c6210fc4717732abd29c4eb0ff011a9b8e9"),
    ("UnsealedMediaKey", 10, 0x10001F400, 0x1059344F4, "e003803d", 395,
     "8274e17cd57326c0b6b94fe5cb0a9adc66363deddd8d23e8e7220ae76410e5f9"),
]

failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


def build(name, kind, cave, entry, original):
    return T.trampoline(kind, cave, PROFILE["stub"], entry, bytes.fromhex(original))


# ── 产物逐字节 ──────────────────────────────────────────────────────────────

for name, kind, cave, entry, original, length, digest in POINTS:
    code = build(name, kind, cave, entry, original)
    check(len(code) == length, f"{name}: 长度 {len(code)} ≠ {length}")
    check(hashlib.sha256(code).hexdigest() == digest, f"{name}: 机器码与上游不一致")


# ── 骨架的形状 ──────────────────────────────────────────────────────────────

def words(code, count):
    return [struct.unpack_from("<I", code, index * 4)[0] for index in range(count)]


name, kind, cave, entry, original, *_ = POINTS[-1]
code = build(name, kind, cave, entry, original)
symbol = code.index(T.SYMBOL)
body = words(code, symbol // 4)
displaced = bytes.fromhex(original)

check(body[0] == 0xD10003FF | (T.FRAME_SIZE << 10), "骨架第一条不是 sub sp, sp, #800")

# displaced 原指令占 [symbol-size-4, symbol-4)，跳回的那条 b 紧贴符号串。
displaced_at = symbol - len(displaced) - 4
b_at = symbol - 4
check(code[displaced_at:b_at] == displaced, "displaced 原指令没有原样留在骨架里")
resume = struct.unpack_from("<I", code, b_at)[0]
check(resume & 0xFC000000 == 0x14000000, "跳回原函数那条不是 b（用 bl 会覆盖 x30）")
target = cave + b_at
offset = resume & 0x3FFFFFF
if offset >= 1 << 25:
    offset -= 1 << 26
check(target + offset * 4 == entry + len(displaced),
      f"跳回地址是 {target + offset * 4:#x}，应为 {entry + len(displaced):#x}")


def decode_adr(word, pc):
    imm = (((word >> 5) & 0x7FFFF) << 2) | ((word >> 29) & 3)
    if imm >= 1 << 20:
        imm -= 1 << 21
    return pc + imm


adr_word = next(word for word in body if word & 0x9F00001F == 0x10000001)
adr_pc = cave + body.index(adr_word) * 4
check(decode_adr(adr_word, adr_pc) == cave + symbol, "adr 没有指到符号串开头")


def decode_adrp(word, pc):
    imm = (((word >> 5) & 0x7FFFF) << 2) | ((word >> 29) & 3)
    if imm >= 1 << 20:
        imm -= 1 << 21
    return (pc & ~0xFFF) + (imm << 12)


adrp_index = next(index for index, word in enumerate(body) if word & 0x9F00001F == 0x90000010)
adrp_pc = cave + adrp_index * 4
page = decode_adrp(body[adrp_index], adrp_pc)
low = (body[adrp_index + 1] >> 10) & 0xFFF
check(page + low == PROFILE["stub"], f"adrp+add 解出 {page + low:#x}，应为 {PROFILE['stub']:#x}")

# 页数差必须按"各自右移 12 位再相减"编码：pc 低 12 位不为 0 时两者不同。
wrong_pages = ((PROFILE["stub"] - adrp_pc) >> 12)
right_pages = (PROFILE["stub"] >> 12) - (adrp_pc >> 12)
check(adrp_pc & 0xFFF != 0, "这个用例没能覆盖 pc 低 12 位不为 0 的情形")
check(wrong_pages != right_pages, "页数差的两种算法在这里恰好相同，用例失去意义")
check(T.adrp(16, adrp_pc, PROFILE["stub"]) == body[adrp_index], "adrp 编码不是按页数差算的")


# ── 符号串偏移与 displaced 长度无关 ────────────────────────────────────────

lengths = [4, 8, 12, 16]
for size in lengths:
    template, tail_index = T.build(kind, cave, PROFILE["stub"], size)
    # 符号串紧跟 displaced 之后那条 b；这两个都插在占位之前，所以它相对
    # **骨架**的位置不随 displaced 变，只有相对文件末尾的位置会变。
    check(tail_index * 4 + size + 4 == len(template) - len(T.SYMBOL),
          f"displaced={size}: 符号串没有紧跟 b")
    check(tail_index * 4 == len(template) - len(T.SYMBOL) - size - 4,
          f"displaced={size}: displaced 的占位没跟上长度")


# ── 边界 ────────────────────────────────────────────────────────────────────

# 395 = 骨架 368 + displaced 4 + b 4 + 符号串 19（含结尾 NUL）
for size, expected in ((4, 395), (8, 399), (12, 403)):
    check(len(T.trampoline(kind, cave, PROFILE["stub"], entry, bytes(size))) == expected,
          f"displaced={size} 时总长不符")

try:
    T.jump(0x1000, 0x1001)
    failures.append("未对齐的分支目标没有被拒绝")
except ValueError:
    pass

try:
    T.jump(0x100000000, 0x200000000)
    failures.append("超范围分支没有被拒绝")
except ValueError:
    pass


# ── 装补丁：相对 pc 编码的指令不能搬 ──────────────────────────────────────

import patch_export as P  # noqa: E402

# 每种 pc 相对形态各给一条，它们搬到 cave 后 pc 变了就会指向别处。
for label, word in (("B", 0x14000010), ("BL", 0x94000010), ("ADRP", 0x90000010),
                    ("ADR", 0x10000010), ("LDR-literal", 0x18000010),
                    ("CBZ", 0x34000010), ("TBZ", 0x36000010)):
    try:
        P.check_relocatable("probe", struct.pack("<I", word))
        failures.append(f"pc 相对的 {label} 没有被拒绝")
    except P.ProfileError:
        pass

# 现有 profile 里那 9 个点的原指令都必须是可搬的，否则打补丁会中途失败。
for name, _kind, _cave, _entry, original, *_ in POINTS:
    try:
        P.check_relocatable(name, bytes.fromhex(original))
    except P.ProfileError as error:
        failures.append(f"现有 profile 的点被误判：{error}")

# 非 pc 相对、且长度不是 4 的倍数的尾巴不该被当成指令去扫。
try:
    P.check_relocatable("tail", bytes.fromhex("e003803d") + b"\x00\x00")
except P.ProfileError:
    failures.append("尾部不足一条指令的字节被误扫")


# ── 装补丁：Mach-O 布局解析 ────────────────────────────────────────────────

# 造一个最小的 thin arm64 Mach-O：__TEXT 里一个 section + 尾部填充。
def minimal_image(padding: int = 0x200) -> bytes:
    text_vm, text_size = 0x100000000, 0x4000 + padding
    section_at, section_size = 0x1000, 0x1000
    segment = struct.pack("<II", 0x19, 72 + 80)
    segment += b"__TEXT".ljust(16, b"\0")
    segment += struct.pack("<QQQQ", text_vm, text_size, 0, text_size)
    segment += struct.pack("<IIII", 5, 5, 1, 0)          # maxprot, initprot, nsects, flags
    segment += b"__text".ljust(16, b"\0") + b"__TEXT".ljust(16, b"\0")
    segment += struct.pack("<QQ", text_vm + section_at, section_size)
    segment += struct.pack("<II", section_at, 2)          # offset, align
    segment += struct.pack("<II", 0, 0)                   # reloff, nreloc
    segment += struct.pack("<III", 0, 0, 0)               # flags, reserved1, reserved2
    segment += struct.pack("<I", 0)                       # reserved3
    uuid = struct.pack("<II", 0x1B, 24) + bytes(range(16))
    # mach_header_64 是 8 个 u32：magic / cputype / cpusubtype / filetype /
    # ncmds / sizeofcmds / flags / reserved。
    header = struct.pack("<8I", 0xFEEDFACF, 0x0100000C, 0, 6, 2, len(segment) + len(uuid), 0, 0)
    data = bytearray(header + segment + uuid)
    data += b"\0" * (text_size - len(data))
    return bytes(data)


image = P.Image(minimal_image())
check(image.uuid == bytes(range(16)), "UUID 没解出来")
check(P.text_tail_padding(image.segments) == (0x1000 + 0x1000, 0x4000 + 0x200),
      "尾部填充的起止不对")
check(image.offset(0x100001000, 4) == 0x1000, "vm→文件偏移的换算不对")
try:
    image.offset(0x200000000, 4)
    failures.append("越界地址没有被拒绝")
except P.ProfileError:
    pass

try:
    P.branch(0x1000, 0x1001)
    failures.append("未对齐的分支没有被拒绝")
except P.ProfileError:
    pass

check(P.branch(0x1000, 0x1004) == 0x14000001, "短距离分支编码不对")
check(P.branch(0x1004, 0x1000) == 0x17FFFFFF, "反向分支编码不对")


if failures:
    print("trampoline 回归测试失败：")
    for failure in failures:
        print(f"  · {failure}")
    raise SystemExit(1)

print(f"trampoline 回归测试通过：{len(POINTS)} 段机器码逐字节一致，"
      f"骨架形状、pc 相对指令的拒绝、Mach-O 布局解析与分支编码都符合预期。")
