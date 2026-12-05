#include "OggValidate.h"

#include <string.h>

// Ogg 的 CRC 是多项式 0x04c11db7 的**非反射**变体：不补零、不取反，
// 初值由调用方给（分页头与段表要分段累加）。表在这里现算，省掉 256 个
// 手抄常量 —— 抄错一位的症状是"所有页都 CRC 不匹配"，很难往表上想。
static uint32_t crcTable[256];
static int crcReady;

static void crcInit(void) {
    if (crcReady) return;
    for (uint32_t i = 0; i < 256; i++) {
        uint32_t value = i << 24;
        for (int bit = 0; bit < 8; bit++)
            value = (value & 0x80000000u) ? (value << 1) ^ 0x04c11db7u : (value << 1);
        crcTable[i] = value;
    }
    crcReady = 1;
}

uint32_t SAPOggChecksum(const uint8_t *bytes, size_t length, uint32_t initial) {
    crcInit();
    for (size_t i = 0; i < length; i++)
        initial = (initial << 8) ^ crcTable[((initial >> 24) ^ bytes[i]) & 255];
    return initial;
}

static uint32_t le32(const uint8_t *p) {
    return p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

int SAPOggBufferHasVorbisBOS(const uint8_t *buffer, size_t length, size_t *offset) {
    if (!buffer || length < 27 + 1 + 30) return 0;
    for (size_t i = 0; i + 27 + 1 + 30 <= length; i++) {
        const uint8_t *head = buffer + i;
        // 识别页必须是 BOS（flags == 2）、只有一个段、该段正好 30 字节。
        if (memcmp(head, "OggS", 4) || head[4] || head[5] != 2) continue;
        unsigned laces = head[26];
        if (laces != 1 || head[27] != 30) continue;
        const uint8_t *body = head + 28;
        if (memcmp(body, "\1vorbis", 7)) continue;
        // CRC 覆盖"分页头（CRC 字段置零）+ 段表 + 页体"，分三段累加。
        uint32_t stored = le32(head + 22);
        uint8_t copy[27];
        memcpy(copy, head, 27);
        memset(copy + 22, 0, 4);
        if (stored != SAPOggChecksum(body, 30, SAPOggChecksum(head + 27, 1, SAPOggChecksum(copy, 27, 0))))
            continue;
        // 版本必须为 0，声道数非 0，采样率在合理范围内，且帧的末位是 1（Vorbis 规范要求）。
        uint32_t rate = le32(body + 12);
        if (le32(body + 7) || !body[11] || !rate || rate > 384000 || !(body[29] & 1)) continue;
        if (offset) *offset = i;
        return 1;
    }
    return 0;
}
