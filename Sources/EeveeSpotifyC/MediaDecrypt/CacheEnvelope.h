#pragma once
#include "ExportCancellation.h"
#include <stdint.h>
#include <stdio.h>

typedef struct {
    const char *status;
    uint64_t physical_bytes,payload_bytes,payload_offset;
    unsigned blocks;
    int encrypted,metadata_at_end;
} SAPCacheEnvelopeDetails;

// Extracts only a complete native cache container. The source is read-only.
// Keys and decoded header contents are never returned in diagnostic details.
int SAPExtractCacheEnvelope(FILE *input,FILE *output,const uint8_t *storageKey,
                           const uint8_t descriptor[24],SAPCacheEnvelopeDetails *details);

int SAPExtractCacheEnvelopeCancellable(FILE *input,FILE *output,const uint8_t *storageKey,const uint8_t descriptor[24],SAPCacheEnvelopeDetails *details,SAPExportContinue keepGoing,void *context);

// 与上面同一个提取器，但不校验「头里的种类字节 == 描述符里的类型字节」这一条。
// 那两格在某些客户端里是两回事：描述符那一格参与计数器，头里那一格只是标记，
// 相等不是提取成立的必要条件。其余校验（大小 / 块表 / 填充 / 解密）照旧。
int SAPExtractCacheEnvelopeLenient(FILE *input,FILE *output,const uint8_t *storageKey,
                                   const uint8_t descriptor[24],SAPCacheEnvelopeDetails *details);

// 只按头里声明的范围解负载：不读块表、不比对种类字节、不检查填充自洽。
// 用来把「校验挡住了提取」与「密钥/计数器不对」分开；解出来的字节仍要过 Ogg 校验。
int SAPCacheEnvelopeExtractRaw(FILE *input,FILE *output,const uint8_t *storageKey,
                               const uint8_t descriptor[24],SAPCacheEnvelopeDetails *details);

// 只解容器头（不碰负载）：魔数与 adler 都对时返回 1，并把头里的标量字段填进 `out`。
// 用途是把「描述符里那几个字节取什么值」用魔数校验当判据定下来 —— 一个字节一个字节
// 试，代价是 64 字节一次的解密。不交出整段头字节。
typedef struct {
    int found;              // 1 = 魔数与 adler 都对
    int at_tail;            // 1 = 头在文件尾
    int encrypted;          // 1 = 头是密钥解出来的
    uint64_t declared_size;
    uint64_t padding;
    unsigned kind, reserved;
} SAPCacheEnvelopeHead;

int SAPCacheEnvelopeDecodeHead(FILE *input,const uint8_t *storageKey,
                               const uint8_t descriptor[24],SAPCacheEnvelopeHead *out);
