#pragma once

// 可取消的工作边界：非零表示允许继续做下一小段 I/O。
// 传 NULL 时行为等同于不可取消的原始接口。
typedef int (*SAPExportContinue)(void *context);

static inline int SAPExportMayContinue(SAPExportContinue callback, void *context) {
    return !callback || callback(context);
}
