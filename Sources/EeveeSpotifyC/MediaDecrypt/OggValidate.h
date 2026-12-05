#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>

// 解密结果的 Ogg/Vorbis 校验。只做两件事：算 CRC，确认一段字节里是不是
// 完整的 Vorbis 识别页。解密有几十个假设要试，每个都整文件解一遍太贵，
// 先用识别页把错的否掉。
//
// 校验强度是有意的：识别页要过 CRC，采样率要合理，而且必须是 BOS 页。
// 随机字节凑巧通过的概率可以忽略，所以「预览命中」就足够说明密钥与 IV 配对了。

uint32_t SAPOggChecksum(const uint8_t *bytes, size_t length, uint32_t initial);

// 在 buffer 里找一段完整的、CRC 正确的 Vorbis 识别页。找到返回 1 并写出偏移。
int SAPOggBufferHasVorbisBOS(const uint8_t *buffer, size_t length, size_t *offset);
