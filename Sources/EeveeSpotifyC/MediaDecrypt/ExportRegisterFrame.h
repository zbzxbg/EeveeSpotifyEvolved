// 观察式 trampoline 的寄存器现场布局（ABI 2）。这是 ABI，不是密钥格式。
//
// 800 字节：31 个通用寄存器 + 原始 sp + 32 个向量寄存器 + 四个状态字。
// 布局必须与 `Tools/karaoke/trampoline.py` 的 FRAME_SIZE / 偏移逐字节对应，
// 下面四条静态断言就是那个对应关系的守门人 —— 改了任何一边都会编译失败。
#pragma once
#include <stdint.h>
#include <stddef.h>

typedef struct {
    uint64_t x[31];
    uint64_t original_sp;
    uint8_t q[32][16];
    uint64_t nzcv;
    uint64_t fpcr;
    uint64_t fpsr;
    uint64_t reserved;
} SAPExportRegisterFrame;

_Static_assert(offsetof(SAPExportRegisterFrame, original_sp) == 248, "native SP ABI");
_Static_assert(offsetof(SAPExportRegisterFrame, q) == 256, "native vector ABI");
_Static_assert(offsetof(SAPExportRegisterFrame, nzcv) == 768, "native flags ABI");
_Static_assert(sizeof(SAPExportRegisterFrame) == 800, "native observation frame ABI");
