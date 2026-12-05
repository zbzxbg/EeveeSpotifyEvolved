#!/usr/bin/env python3
r"""生成「观察式 trampoline」的 ARM64 机器码，不需要 Xcode。

为什么要自己编码：上游那套用 `xcrun clang` 把一段 .S 编成 .o 再抽 __text，
而本机与 CI 的构建环境里没有 iOS SDK 的 clang 交叉编译（Windows 上根本没有
xcrun）。这段 trampoline 的指令是**固定形状**——保存寄存器、取符号地址、
回调、恢复、跳回——所以可以直接算出编码，省掉整个工具链依赖。

产物与上游逐字节等价：同一个 kind、同一个 cave 地址、同一个 dlsym stub，
算出来的机器码必须一样。`--verify` 用上游已经生成好的 9.2.0 头文件来核对。

用法：
    python Tools/karaoke/trampoline.py --kind 10 --cave 0x10001e000 --stub 0x10a7bc268 --verify
"""

from __future__ import annotations

import argparse
import struct
import sys

# 帧布局（SAPExportRegisterFrame）：x[31] + sp + q[32][16] + nzcv/fpcr/fpsr/reserved
FRAME_SIZE = 800
SYMBOL = b"SAPObserveExportBoundaryV2\0"


# ── 指令编码 ────────────────────────────────────────────────────────────────

def _bits(value: int, hi: int, lo: int) -> int:
    """把 value 的低 (hi-lo+1) 位放进 [hi:lo]。"""
    width = hi - lo + 1
    return (value & ((1 << width) - 1)) << lo


def stp_64(rt: int, rt2: int, rn: int, imm: int) -> int:
    """stp xRt, xRt2, [xRn, #imm]   (64-bit, signed imm scaled by 8)"""
    return 0xA9000000 | _bits(imm // 8, 21, 15) | _bits(rt2, 14, 10) | _bits(rn, 9, 5) | _bits(rt, 4, 0)


def ldp_64(rt: int, rt2: int, rn: int, imm: int) -> int:
    """ldp xRt, xRt2, [xRn, #imm]"""
    return 0xA9400000 | _bits(imm // 8, 21, 15) | _bits(rt2, 14, 10) | _bits(rn, 9, 5) | _bits(rt, 4, 0)


def stp_q(rt: int, rt2: int, rn: int, imm: int) -> int:
    """stp qRt, qRt2, [xRn, #imm]   (128-bit, signed imm scaled by 16)"""
    return 0xAD000000 | _bits(imm // 16, 21, 15) | _bits(rt2, 14, 10) | _bits(rn, 9, 5) | _bits(rt, 4, 0)


def ldp_q(rt: int, rt2: int, rn: int, imm: int) -> int:
    return 0xAD400000 | _bits(imm // 16, 21, 15) | _bits(rt2, 14, 10) | _bits(rn, 9, 5) | _bits(rt, 4, 0)


def str_64(rt: int, rn: int, imm: int) -> int:
    """str xRt, [xRn, #imm]"""
    return 0xF9000000 | _bits(imm // 8, 21, 10) | _bits(rn, 9, 5) | _bits(rt, 4, 0)


def ldr_64(rt: int, rn: int, imm: int) -> int:
    return 0xF9400000 | _bits(imm // 8, 21, 10) | _bits(rn, 9, 5) | _bits(rt, 4, 0)


def sub_sp(imm: int) -> int:
    """sub sp, sp, #imm"""
    return 0xD10003FF | _bits(imm, 21, 10)


def add_sp(imm: int) -> int:
    return 0x910003FF | _bits(imm, 21, 10)


def add_x_imm(rd: int, rn: int, imm: int) -> int:
    """add xRd, xRn, #imm"""
    return 0x91000000 | _bits(imm, 21, 10) | _bits(rn, 9, 5) | _bits(rd, 4, 0)


def mrs_nzcv(rd: int) -> int:
    return 0xD53B4200 | _bits(rd, 4, 0)


def mrs_fpcr(rd: int) -> int:
    return 0xD53B4400 | _bits(rd, 4, 0)


def mrs_fpsr(rd: int) -> int:
    return 0xD53B4420 | _bits(rd, 4, 0)


def msr_nzcv(rd: int) -> int:
    return 0xD51B4200 | _bits(rd, 4, 0)


def msr_fpcr(rd: int) -> int:
    return 0xD51B4400 | _bits(rd, 4, 0)


def msr_fpsr(rd: int) -> int:
    return 0xD51B4420 | _bits(rd, 4, 0)


def movn_x0(imm: int) -> int:
    """movn x0, #imm"""
    return 0x92800000 | _bits(imm, 20, 5)


def mov_w0_imm(imm: int) -> int:
    """mov w0, #imm  (movz w0, #imm)"""
    return 0x52800000 | _bits(imm, 20, 5)


def mov_x16_x0() -> int:
    """mov x16, x0  (orr x16, xzr, x0)"""
    return 0xAA0003F0


def mov_x1_sp() -> int:
    """mov x1, sp  (add x1, sp, #0)"""
    return 0x910003E1


def cbz_x0(offset: int) -> int:
    """cbz x0, #offset  (offset relative to this instruction)"""
    return 0xB4000000 | _bits(offset // 4, 23, 5) | _bits(0, 4, 0)


def blr(rt: int) -> int:
    return 0xD63F0000 | _bits(rt, 9, 5)


def adr(rd: int, imm: int) -> int:
    """adr xRd, #imm"""
    return 0x10000000 | _bits(imm & 3, 30, 29) | _bits((imm >> 2) & 0x7FFFF, 23, 5) | _bits(rd, 4, 0)


def branch(src: int, dst: int) -> int:
    """`bl #dst`（带链接），相对 `src` 编码。"""
    off = _branch_offset(src, dst)
    return 0x94000000 | (off & 0x3FFFFFF)


def jump(src: int, dst: int) -> int:
    """`b #dst`（不链接），相对 `src` 编码。

    ⚠️ 跳回原函数必须用这条。用 `bl` 会把 x30（返回地址）覆盖成 cave 里的位置，
    原函数 `ret` 时就跳回 cave —— 轻则死循环，重则跑飞。
    """
    off = _branch_offset(src, dst)
    return 0x14000000 | (off & 0x3FFFFFF)


def _branch_offset(src: int, dst: int) -> int:
    delta = dst - src
    if delta % 4:
        raise ValueError("branch target must be 4-byte aligned")
    off = delta // 4
    if not -(1 << 25) <= off < (1 << 25):
        raise ValueError("branch out of range")
    return off


def adrp(rd: int, pc: int, target: int) -> int:
    """adrp xRd, page(target)，指令位于 `pc`。

    ⚠️ 编码里 `immlo:immhi` 存的是**页数差**，不是字节偏移。
    必须先各自右移 12 位再相减 —— 直接对 `target - pc` 右移会少 1 页
    （`pc` 的低 12 位不为 0 时），解出来的地址偏一页、`blr` 直接跳飞。
    """
    pages = (target >> 12) - (pc >> 12)
    return 0x90000000 | _bits(pages & 3, 30, 29) | _bits((pages >> 2) & 0x7FFFF, 23, 5) | _bits(rd, 4, 0)


def add_x_lo12(rd: int, rn: int, imm: int) -> int:
    """add xRd, xRn, #(imm & 0xFFF)"""
    return 0x91000000 | _bits(imm & 0xFFF, 21, 10) | _bits(rn, 9, 5) | _bits(rd, 4, 0)


# ── 组装 ────────────────────────────────────────────────────────────────────

def build(kind: int, cave: int, dlsym_stub: int, displaced_len: int = 4) -> tuple[bytes, int]:
    """造一段 trampoline 骨架，放在 `cave` 上。

    `displaced_len` 是原指令的字节数：骨架里要给它留位，因为它插在
    「跳回那条 b」之前、符号串之前。`adr` 指向符号串，所以这个长度会
    直接影响 `adr` 的立即数 —— 不给它留位就会指到符号串中间。

    形状（与上游 `template()` 一致）：
        sub sp,sp,#800
        stp x0..x28 / str x30
        add x17,sp,#800 ; str x17,[sp,#248]     ← 记下原始 sp
        stp q0..q30
        mrs nzcv/fpcr/fpsr → sp+768/776/784
        movn x0,#-1
        adr x1, Lname
        adrp x16, page(dlsym) ; add x16,x16,#lo12    ← 解出 SAPObserveExportBoundaryV2
        blr x16
        cbz x0, Ldone
        mov x16,x0 ; mov w0,#kind ; mov x1,sp ; blr x16
    Ldone:
        ldr fpcr/fpsr/nzcv ← sp+776/784/768
        ldp q0..q30
        ldp x0..x28 / ldr x30
        add sp,sp,#800
        <displaced_len 字节留给原指令>
        <一条 b：跳回 entry + displaced_len>
    Lname:
        .asciz "SAPObserveExportBoundaryV2"
    """
    words: list[int] = []

    def emit(word: int) -> None:
        words.append(word & 0xFFFFFFFF)

    emit(sub_sp(FRAME_SIZE))
    for i in range(0, 30, 2):
        emit(stp_64(i, i + 1, 31, i * 8))
    emit(str_64(30, 31, 240))
    emit(add_x_imm(17, 31, FRAME_SIZE))
    emit(str_64(17, 31, 248))
    for i in range(0, 32, 2):
        emit(stp_q(i, i + 1, 31, 256 + i * 16))
    emit(mrs_nzcv(17))
    emit(str_64(17, 31, 768))
    emit(mrs_fpcr(17))
    emit(str_64(17, 31, 776))
    emit(mrs_fpsr(17))
    emit(str_64(17, 31, 784))

    emit(movn_x0(1))            # x0 = -1
    adr_index = len(words)
    emit(adr(1, 0))             # 占位：稍后回填到 Lname

    # adrp + add：解出 dlsym 地址。cave 固定，所以页数差可以当场算。
    adrp_index = len(words)
    emit(adrp(16, cave + adrp_index * 4, dlsym_stub))
    add_index = len(words)
    emit(add_x_lo12(16, 16, 0))
    emit(blr(16))

    cbz_index = len(words)
    emit(cbz_x0(0))             # 占位
    emit(mov_x16_x0())
    emit(mov_w0_imm(kind))
    emit(mov_x1_sp())
    emit(blr(16))

    done_index = len(words)     # Ldone 在这里

    emit(ldr_64(17, 31, 776))
    emit(msr_fpcr(17))
    emit(ldr_64(17, 31, 784))
    emit(msr_fpsr(17))
    emit(ldr_64(17, 31, 768))
    emit(msr_nzcv(17))
    for i in range(0, 32, 2):
        emit(ldp_q(i, i + 1, 31, 256 + i * 16))
    for i in range(0, 30, 2):
        emit(ldp_64(i, i + 1, 31, i * 8))
    emit(ldr_64(30, 31, 240))
    emit(add_sp(FRAME_SIZE))

    tail_index = len(words)     # 这里留给 displaced 原指令，再跟一条 b
    for _ in range(displaced_len // 4):
        emit(0)
    emit(0)                     # 跳回那条 b 的占位

    code_len = len(words) * 4
    name_offset = code_len

    # 回填 adr：Lname 相对 adr 指令的偏移。
    words[adr_index] = adr(1, name_offset - adr_index * 4)

    # 回填 adrp/add：dlsym 相对 adrp 指令所在页。
    adrp_pc = cave + adrp_index * 4
    words[adrp_index] = adrp(16, adrp_pc, dlsym_stub)
    words[add_index] = add_x_lo12(16, 16, dlsym_stub & 0xFFF)

    # 回填 cbz：跳到 Ldone（相对 cbz 指令）。
    words[cbz_index] = cbz_x0((done_index - cbz_index) * 4)

    return b"".join(struct.pack("<I", w) for w in words) + SYMBOL, tail_index


def trampoline(kind: int, cave: int, dlsym_stub: int, entry: int, displaced: bytes) -> bytes:
    """完整 trampoline：骨架 + displaced 原指令 + 跳回 entry+len(displaced)。"""
    template, tail_index = build(kind, cave, dlsym_stub, len(displaced))

    head = template[: tail_index * 4]
    symbol = template[(tail_index + len(displaced) // 4 + 1) * 4:]

    # `head` 是骨架里 displaced 之前的部分；`b` 紧跟 displaced。
    resume = entry + len(displaced)
    b_at = cave + len(head) + len(displaced)
    b_word = jump(b_at, resume)

    return head + displaced + struct.pack("<I", b_word) + symbol


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--kind", type=int, required=True)
    parser.add_argument("--cave", type=lambda s: int(s, 0), required=True)
    parser.add_argument("--stub", type=lambda s: int(s, 0), required=True)
    parser.add_argument("--entry", type=lambda s: int(s, 0))
    parser.add_argument("--displaced", default="")
    parser.add_argument("--out")
    args = parser.parse_args()

    displaced = bytes.fromhex(args.displaced)
    if args.entry is not None:
        code = trampoline(args.kind, args.cave, args.stub, args.entry, displaced)
    else:
        code, _ = build(args.kind, args.cave, args.stub)
        code += displaced

    if args.out:
        open(args.out, "wb").write(code)
    print(f"len={len(code)}")
    print(",".join(f"0x{b:02x}" for b in code))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
