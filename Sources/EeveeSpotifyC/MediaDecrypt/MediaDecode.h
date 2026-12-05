#pragma once
#include "ExportCancellation.h"
#include <stdio.h>
#include <stdint.h>
#include <stddef.h>

// Spotify 缓存媒体层的解密方案。密钥与 IV 的确切组合没有公开文档，
// 所以这里不赌一种排布，而是把有界的几种组合都描述出来，逐条试。
// 候选只描述组合，从不持久化密钥，也不写进日志。

typedef struct {
    uint8_t key[32];
    uint8_t keyLength;
    uint8_t iv[16];
    int little_endian;   // 0 = AES-CTR 大端计数器，1 = 小端
    uint64_t skip;       // 加密流在源文件里的起始偏移
    uint64_t counter;    // 初始计数器块；有明文头时可能与 skip 不同
    const char *keyLabel;  // 静态来源标签，不含密钥字节
    const char *ivLabel;
} SAPMediaVariant;

// 从进程内 16 字节回调密钥和/或 native 28 字节密钥材料构造去重、
// 有界、有优先级的候选列表。返回写入的条数（不超过 capacity）。
//
// `fileID` 是缓存文件的标识（用来推描述符相关的 IV）。`keyFileID` 是密钥
// 所属的标识，可以为 NULL：缓存键构造与解封函数看到的是两套标识，媒体层
// 若用密钥那一侧推 IV，只用缓存这侧就永远解不开，所以两套都要试。
size_t SAPMediaBuildVariants(const uint8_t fileID[20], const uint8_t *keyFileID,
                             uint32_t kind, uint32_t index,
                             const uint8_t *callbackKey16,
                             const uint8_t *nativeBlob28,
                             const uint8_t *keys24, size_t key24Count,
                             const uint8_t *contexts, const uint8_t *contextLengths, size_t contextCount,
                             SAPMediaVariant *out, size_t capacity);

// 把 input[skip...] 解密到 output，成功返回 1。源只读，目标由调用方先截断。
int SAPMediaDecryptFile(FILE *input, FILE *output, const SAPMediaVariant *variant);

// 只解密前 `limit` 字节，判断里面有没有完整的 Vorbis 识别页。
// 用来在整文件解密之前否掉明显错误的假设 —— 错假设在第一页 CRC 上就会失败。
int SAPMediaPreview(FILE *input, const SAPMediaVariant *variant, uint64_t limit);

int SAPMediaDecryptFileCancellable(FILE *input, FILE *output, const SAPMediaVariant *variant,
                                   SAPExportContinue keepGoing, void *context);
