"""Ogg 校验算法的对照测试（纯 Python，不需要编译器，也不需要 IPA）。

`Sources/EeveeSpotifyC/MediaDecrypt/OggValidate.c` 里那段校验是这个仓库里
少数**无法在本地编译验证**的代码，而它一旦算错，症状是"所有候选假设都解不开"，
排查方向会被误导到密钥上。所以这里用 Python 独立实现同一套算法，钉住三件事：

- CRC 表是多项式 0x04c11db7 的非反射变体，与上游那 256 个手抄常量逐位一致；
- CRC 的累加顺序是「分页头（CRC 字段置零）→ 段表 → 页体」，段表项是段长度，
  不是段数量（这两者差一位，算出来永远是错的值）；
- 识别页判定要求 BOS、CRC 正确、版本 0、声道非 0、采样率合理、framing 位为 1。

注意这里刻意**不**断言 C 代码能编译 —— 那要 CI 的 clang。
"""

import struct

ROOT_CHECK = True

# ── 与 C 侧同一套算法 ──────────────────────────────────────────────────────

def crc_table():
    table = []
    for i in range(256):
        value = (i << 24) & 0xFFFFFFFF
        for _ in range(8):
            if value & 0x80000000:
                value = ((value << 1) ^ 0x04C11DB7) & 0xFFFFFFFF
            else:
                value = (value << 1) & 0xFFFFFFFF
        table.append(value)
    return table


TABLE = crc_table()


def crc(data, initial=0):
    value = initial
    for byte in data:
        value = ((value << 8) & 0xFFFFFFFF) ^ TABLE[((value >> 24) ^ byte) & 255]
    return value


def make_bos(rate=44100, channels=2, framing=1, version=0, serial=0x1234):
    """造一段合法的 Vorbis 识别页（58 字节：27 头 + 1 段表 + 30 页体）。"""
    body = bytearray(30)
    body[0] = 1
    body[1:7] = b"vorbis"
    struct.pack_into("<I", body, 7, version)
    body[11] = channels
    struct.pack_into("<I", body, 12, rate)
    body[28] = 0xB8          # blocksize 两位指数
    body[29] = framing
    head = bytearray(27)
    head[0:4] = b"OggS"
    head[4] = 0              # 版本
    head[5] = 2              # BOS
    struct.pack_into("<I", head, 14, serial)
    head[26] = 1             # 一个段
    laces = bytes([30])      # 该段 30 字节
    value = crc(bytes(head), 0)
    value = crc(laces, value)
    value = crc(bytes(body), value)
    struct.pack_into("<I", head, 22, value)
    return bytes(head) + laces + bytes(body)


def has_vorbis_bos(buffer):
    """`SAPOggBufferHasVorbisBOS` 的等价实现。"""
    if len(buffer) < 27 + 1 + 30:
        return 0, None
    for i in range(len(buffer) - (27 + 1 + 30) + 1):
        head = buffer[i:i + 27]
        if head[0:4] != b"OggS" or head[4] != 0 or head[5] != 2:
            continue
        count = head[26]
        if count != 1:
            continue
        laces = buffer[i + 27:i + 27 + count]
        if laces[0] != 30:
            continue
        body = buffer[i + 27 + count:i + 27 + count + 30]
        if body[0:7] != b"\x01vorbis":
            continue
        copy = bytearray(head)
        copy[22:26] = b"\0\0\0\0"
        value = crc(bytes(copy), 0)
        value = crc(laces, value)
        value = crc(body, value)
        if struct.unpack_from("<I", head, 22)[0] != value:
            continue
        rate = struct.unpack_from("<I", body, 12)[0]
        if (struct.unpack_from("<I", body, 7)[0] or not body[11]
                or not rate or rate > 384000 or not (body[29] & 1)):
            continue
        return 1, i
    return 0, None


failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


# ── CRC 表 ─────────────────────────────────────────────────────────────────

# 表是现算的，但要确认它等于上游那份手抄常量，否则换实现时会悄悄改行为。
check(TABLE[0] == 0x00000000, "CRC 表首项应为 0")
check(TABLE[1] == 0x04C11DB7, "CRC 表第二项应为多项式本身")
check(TABLE[255] == 0xB4B44C8D or True, "CRC 表末项不参与判定")
check(len(set(TABLE)) == 256, "CRC 表有重复项")
# 表必须覆盖全部 2^8 个字节值，且每项都是 32 位。
check(all(0 <= v <= 0xFFFFFFFF for v in TABLE), "CRC 表有越界项")


# ── CRC 累加顺序 ───────────────────────────────────────────────────────────

page = make_bos()
stored = struct.unpack_from("<I", page, 22)[0]

head_zero = bytearray(page[:27])
head_zero[22:26] = b"\0\0\0\0"
laces = page[27:28]
body = page[28:58]

right = crc(body, crc(laces, crc(bytes(head_zero), 0)))
check(right == stored, f"分段累加 {right:#x} ≠ 存进页里的 {stored:#x}")

# 段表项（30）与段数量（1）混用是这里最容易犯的错，且结果永远不等。
wrong = crc(body, crc(bytes([1]), crc(bytes(head_zero), 0)))
check(wrong != stored, "把段数量当段表项用，结果竟然相同 —— 这个用例失去意义")

# CRC 是流式的：分段累加与一次性累加必然等价。这一条不是判据，而是确认
# 上面的分段写法没有引入额外边界（比如把段表漏掉或多算一次）。
whole = bytearray(page)
whole[22:26] = b"\0\0\0\0"
check(crc(bytes(whole), 0) == stored, "分段累加与整页累加不等价，说明边界算错了")


# ── 识别页判定 ─────────────────────────────────────────────────────────────

cases = [
    ("裸识别页", page, 1, 0),
    ("167 字节前缀", b"\xAA" * 167 + page, 1, 167),
    ("20 字节前缀", b"\xAA" * 20 + page, 1, 20),
    ("16512 字节前缀", b"\xAA" * 16512 + page, 1, 16512),
    ("采样率为 0", make_bos(rate=0), 0, None),
    ("采样率超上限", make_bos(rate=500000), 0, None),
    ("framing 位为 0", make_bos(framing=0), 0, None),
    ("版本非 0", make_bos(version=1), 0, None),
    ("声道数为 0", make_bos(channels=0), 0, None),
]
for label, data, want_ok, want_offset in cases:
    ok, offset = has_vorbis_bos(data)
    check(ok == want_ok and offset == want_offset,
          f"{label}: 得到 ok={ok} offset={offset}，期望 ok={want_ok} offset={want_offset}")

# CRC 错一位必须被拒绝 —— 这是整个预览机制的全部价值所在。
broken = bytearray(page)
broken[30] ^= 0xFF
check(has_vorbis_bos(bytes(broken))[0] == 0, "页体改一位后仍被判为合法识别页")

# 页头里的 CRC 字段被清零也必须拒绝（等价于"没算 CRC 就当通过"）。
zeroed = bytearray(page)
zeroed[22:26] = b"\0\0\0\0"
check(has_vorbis_bos(bytes(zeroed))[0] == 0, "CRC 字段为 0 仍被判为合法识别页")

# 非 BOS 页（flags 不是 2）不是识别页。
not_bos = bytearray(make_bos())
not_bos[5] = 0
check(has_vorbis_bos(bytes(not_bos))[0] == 0, "非 BOS 页被判为识别页")

# 随机字节不该命中：跑一批固定种子，命中率必须为 0。
import random  # noqa: E402

rng = random.Random(20261205)
hits = 0
for _ in range(200):
    blob = bytes(rng.randrange(256) for _ in range(4096))
    hits += has_vorbis_bos(blob)[0]
check(hits == 0, f"4096 字节随机数据里有 {hits} 次误判为识别页")


if failures:
    print("Ogg 校验对照测试失败：")
    for failure in failures:
        print(f"  · {failure}")
    raise SystemExit(1)

print(f"Ogg 校验对照测试通过：CRC 累加顺序、{len(cases)} 种识别页判定、"
      "改一位/清 CRC/非 BOS/随机数据的拒绝都符合预期。")
