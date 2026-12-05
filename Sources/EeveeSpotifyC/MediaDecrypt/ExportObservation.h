#pragma once
#import <Foundation/Foundation.h>
#include "ExportRegisterFrame.h"

// 观察层的入口。九个 native 边界各有一条 trampoline，它们都用同一个
// 解析函数取 `SAPObserveExportBoundaryV2`，再按 kind 分发到这里。
//
// 分发本身不做任何判断：真正的守卫（UUID、指令指纹）在各自的观察函数里。
// 这样某一处 guard 失败只关掉那一个观察点，不影响其余八个。

// trampoline 调用的那个符号。kind 是观察点编号，frame 是 800 字节寄存器现场。
void SAPObserveExportBoundaryV2(unsigned kind, const SAPExportRegisterFrame *frame);

// 各观察点的实现（分散在 NativeCacheMap / ExportKeyStore / MediaContext 等文件里）。
void SAPExportObserveStreamSuccess(const uint64_t *registers, uintptr_t imageBase);
void SAPExportObserveMediaKeyBlob(const uint64_t *registers, uintptr_t imageBase);
void SAPExportObserveUnsealedMediaKey(const SAPExportRegisterFrame *frame, uintptr_t imageBase);

// 观察计数与安装状态，给调试页看。
NSDictionary *SAPExportObservationReport(void);
