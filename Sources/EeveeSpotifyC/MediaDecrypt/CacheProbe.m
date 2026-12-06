#import "CacheProbe.h"
#import "MediaDecode.h"
#import "NativeCacheMap.h"
#import "ExportKeyStore.h"
#import "CacheStorageKey.h"
#import "ExportObservation.h"
#import "CacheEnvelope.h"
#import "OggValidate.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>
#include <string.h>

// 探测流程：列出进程里见过的全部 file ID → 逐个找缓存文件 → 收集密钥候选
// → 逐个假设试解密 → 用 Vorbis 识别页筛。
//
// 全程只在内存里做：解密结果写进一块临时缓冲，校验完立刻清掉。
// 这里刻意没有任何「保存」入口 —— 探测的目的是证明链路通，不是产出文件。
//
// 为什么按「所有已知 file ID」扫而不是按当前曲目：音频资源的 file ID 不在
// 曲目对象上（`SPTPlayerTrack` 只有 `spt_canvasVideoFileID` 那种视频字段），
// 它由播放/下载编排层自己维护。把曲目和 file ID 关联起来需要另接一条观察链，
// 而探测只需要知道「这套密钥与文件能不能解开」，不需要知道是哪首歌。

@implementation SAPCacheProbeResult
@end

static NSString *hexOf(NSData *data) {
    NSMutableString *text = [NSMutableString string];
    const uint8_t *bytes = data.bytes;
    for (NSUInteger i = 0; i < data.length; i++) [text appendFormat:@"%02x", bytes[i]];
    return text;
}

// Spotify 的缓存分两个根：持久缓存与易失缓存。同一个 cache ID 可能只在其中一个里。
static NSArray<NSString *> *cacheRoots(void) {
    return @[@"Library/Application Support/PersistentCache/Storage",
             @"Library/Caches/VolatileCache"];
}

// 「试 0」的分诊计数。一条链走下来逐层数：进了几次 tryDecrypt → 遍历到几个密钥
// 资源 → 其中几个真的取到了密钥 / 记录 → 一共构造出多少条假设。
// 哪一层的数字在这里先停住，问题就在那一层，不用再从结果去反推。
typedef struct {
    NSUInteger tryCalls;
    NSUInteger ownersVisited;
    NSUInteger keysMatched;
    NSUInteger blobsMatched;
    NSUInteger variantsBuilt;
    NSUInteger variantAllocFailures;
    NSUInteger recordMatches;
    NSUInteger earlyReturns;
} SAPProbeDiagnostics;

static NSString *pathForCacheID(NSString *root, NSString *cacheID) {
    NSString *base = [NSHomeDirectory() stringByAppendingPathComponent:root];
    return [base stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%@/%@.file", [cacheID substringToIndex:2], cacheID]];
}

// 打开缓存文件，拒绝符号链接、非普通文件、以及明显不合理的尺寸。
// 这些检查不是防攻击，是防「路径算错了却读出别的东西」。
static int openCacheFile(NSString *path, struct stat *info) {
    int descriptor = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW);
    if (descriptor < 0) return -1;
    if (fstat(descriptor, info) || !S_ISREG(info->st_mode) ||
        info->st_size < 30 || info->st_size > 1024LL * 1024 * 1024) {
        close(descriptor);
        return -1;
    }
    return descriptor;
}

// 逐个试一组变体。命中就写出 payload 与 winner 并返回 YES。
//
// 先用 `SAPMediaPreview` 否掉错假设：整文件解密太贵，而错的假设在第一页
// CRC 上就会失败。只有预览命中的才值得真解一遍。
static BOOL tryVariants(FILE *input, const SAPMediaVariant *variants, size_t count,
                        uint8_t *buffer, size_t capacity, uint8_t *head,
                        NSMutableData **payload, NSDictionary **winner,
                        NSUInteger *tried, NSUInteger *budget, NSData *owner) {
    for (size_t i = 0; i < count; i++) {
        if (*budget == 0) return NO;
        (*budget)--;
        (*tried)++;
        if (!SAPMediaPreview(input, &variants[i], 128 * 1024)) continue;
        FILE *output = fmemopen(buffer, capacity, "w+b");
        if (!output) return NO;
        rewind(input);
        BOOL copied = SAPMediaDecryptFile(input, output, &variants[i]);
        long produced = ftell(output);
        BOOL found = NO;
        if (copied && produced > 0) {
            rewind(output);
            size_t got = fread(head, 1, 128 * 1024, output);
            size_t offset = 0;
            if (got >= 64 && SAPOggBufferHasVorbisBOS(head, got, &offset)) {
                *payload = [NSMutableData dataWithBytes:buffer length:(NSUInteger)produced];
                *winner = @{@"key_source": @(variants[i].keyLabel),
                            @"iv_source": @(variants[i].ivLabel),
                            @"key_owner": hexOf(owner),
                            @"skip": @(variants[i].skip),
                            @"counter": @(variants[i].counter),
                            @"little_endian": @(variants[i].little_endian != 0),
                            @"stream_offset": @(offset),
                            @"decrypted_bytes": @(produced)};
                found = YES;
            }
        }
        fclose(output);
        if (found) return YES;
    }
    return NO;
}

// 在载荷里找 Ogg 页头，返回偏移、serial、sequence、是否 BOS。
static BOOL oggPageFields(const uint8_t *bytes, size_t length, size_t *offset,
                          uint32_t *serial, uint32_t *sequence, int *bos) {
    for (size_t i = 0; i + 27 <= length; i++) {
        if (memcmp(bytes + i, "OggS", 4) || bytes[i + 4]) continue;
        unsigned laces = bytes[i + 26];
        if (i + 27 + laces > length) continue;
        if (offset) *offset = i;
        if (serial) *serial = (uint32_t)bytes[i + 14] | (uint32_t)bytes[i + 15] << 8 |
                              (uint32_t)bytes[i + 16] << 16 | (uint32_t)bytes[i + 17] << 24;
        if (sequence) *sequence = (uint32_t)bytes[i + 18] | (uint32_t)bytes[i + 19] << 8 |
                                  (uint32_t)bytes[i + 20] << 16 | (uint32_t)bytes[i + 21] << 24;
        if (bos) *bos = (bytes[i + 5] & 2) != 0;
        return YES;
    }
    return NO;
}

// 一块解开后的载荷。
typedef struct {
    uint8_t *payload;
    size_t length;
    uint64_t sequence;
    uint64_t index;
    uint32_t serial;
    int bos;
    size_t offset;
} ChunkPiece;

static int compareChunks(const void *a, const void *b) {
    const ChunkPiece *x = a, *y = b;
    if (x->sequence != y->sequence) return x->sequence < y->sequence ? -1 : 1;
    if (x->index != y->index) return x->index < y->index ? -1 : 1;
    return 0;
}

static void freeChunks(ChunkPiece *pieces, size_t count) {
    if (!pieces) return;
    for (size_t i = 0; i < count; i++) {
        if (pieces[i].payload) {
            memset(pieces[i].payload, 0, pieces[i].length);
            free(pieces[i].payload);
        }
    }
    free(pieces);
}

// 缓存容器的明文头：64 字节，[4..7] 是魔数，[0..3] 是 [4..63] 的 adler32。
//
// 头可能排在文件**开头**（负载在后面），也可能排在文件**尾**（块表与元数据在后、
// 负载在前）。两处都要看：只看开头会把"负载在前"那种容器的前 64 字节密文当成
// 「不是这种容器」，而那种文件的水印字节恰恰只在尾部那 64 字节里。
static uint32_t le32(const uint8_t *p) {
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

static uint32_t adler32(const uint8_t *p, size_t length) {
    uint32_t a = 1, b = 0;
    for (size_t i = 0; i < length; i++) { a = (a + p[i]) % 65521; b = (b + a) % 65521; }
    return b << 16 | a;
}

static NSDictionary *containerHeadInfo(const uint8_t head[64], unsigned tail) {
    return @{@"at_tail": @(tail),
             @"magic": @(le32(head + 4) == 0x617233ab),
             @"adler_ok": @(le32(head) == adler32(head + 4, 60)),
             @"declared_size": @(le32(head + 8)),
             @"descriptor_byte": @(head[32]),
             @"reserved_33": @(head[33]),
             @"padding": @((uint64_t)head[34] | (uint64_t)head[35] << 8 | (uint64_t)head[44] << 16),
             @"head_hex": hexOf([NSData dataWithBytes:head length:64])};
}

static BOOL readContainerHead(FILE *file, NSDictionary **info) {
    uint8_t head[64] = {0};
    if (fseeko(file, 0, SEEK_END)) return NO;
    off_t total = ftello(file);
    if (total < 64) return NO;
    BOOL found = NO;
    for (unsigned tail = 0; tail < 2; tail++) {
        off_t offset = tail ? (off_t)((uint64_t)total - 64) : 0;
        if (fseeko(file, offset, SEEK_SET)) break;
        if (fread(head, 1, sizeof(head), file) != sizeof(head)) break;
        NSDictionary *candidate = containerHeadInfo(head, tail);
        if (info) *info = candidate;   // 两处都没命中时留下的是文件尾那一份
        if ([candidate[@"magic"] boolValue] && [candidate[@"adler_ok"] boolValue]) {
            found = YES;
            break;
        }
    }
    memset(head, 0, sizeof(head));
    return found;
}

// 容器提取的失败状态是**最后一刀**写的：换一把钥匙或换一种位序再试一次，会把上一次
// 走得更远的进度覆盖成「头没验证」。按"走了多远"排序，只留最深的那个 —— 否则页面
// 显示的那一步永远是最后一个尝试，而不是真正卡住的那一步。
static int containerStatusRank(const char *status) {
    if (!status) return 0;
    if (!strcmp(status, "extracted")) return 9;
    if (!strcmp(status, "incomplete_blocks")) return 7;
    if (!strcmp(status, "payload_not_ogg")) return 6;
    if (!strcmp(status, "payload_copy_failed")) return 6;
    if (!strcmp(status, "inconsistent_size")) return 5;
    if (!strcmp(status, "invalid_header")) return 4;
    if (!strcmp(status, "block_table_read_failed")) return 3;
    if (!strcmp(status, "native_header_not_validated")) return 2;
    if (!strcmp(status, "header_read_failed")) return 1;
    return 0;
}

// 把同一首歌的流式分块拼成一条完整流。
//
// 为什么必须有这一步：Spotify 的流式播放只缓存**分块**，不是完整文件。每块是
// 一个独立的缓存容器（有自己的头与校验和），解开之后只有第一块带 Vorbis
// 识别页，其余都是裸数据页 —— 单独拿一块去校验永远不通过。完整曲只出现在用户
// 主动离线下载过的曲目里，而离线下载不在本仓库范围内。
//
// 拼接规则：按 sequence 排序；第一块剥掉自己的页头偏移，后续块若带重复前缀
// （BOS 且偏移很小）也剥掉。
static BOOL assembleChunks(NSData *identifier, NSDictionary *candidate,
                           NSArray<NSData *> *keyOwners,
                           NSMutableData **payload, NSDictionary **winner,
                           NSUInteger *piecesOut, NSUInteger *budget,
                           NSDictionary **containerReport,
                           const char **envelopeFailure) {
    NSString *cacheID = candidate[@"cache_id_hex"];
    if (cacheID.length != 40) return NO;
    unsigned kind = [candidate[@"descriptor_kind"] unsignedIntValue];
    unsigned index = [candidate[@"index"] unsignedIntValue];
    if (![identifier isKindOfClass:NSData.class] || identifier.length != 20) return NO;

    // 容器是**有头**的：64 字节头 + 块表 + 负载。密钥按可核实性排序：按命名空间
    // 取到的存储密钥 → 每个密钥资源的 16 字节密钥 → 28 字节记录的头/尾 16 字节。
    uint8_t keys[8][16] = {{0}};
    const char *labels[8] = {0};
    NSUInteger keyCount = 0;
    uint8_t storageKey[16] = {0};
    BOOL haveStorage = SAPCopyCacheStorageKey(candidate[@"namespace_id_hex"], storageKey);
    if (haveStorage) {
        memcpy(keys[keyCount], storageKey, 16);
        labels[keyCount] = "storage";
        keyCount++;
    }
    memset(storageKey, 0, sizeof(storageKey));
    for (NSData *owner in keyOwners) {
        if (keyCount >= 8) break;
        uint8_t key[16] = {0};
        if (SAPExportKeyStoreCopyKey(owner, key)) {
            memcpy(keys[keyCount], key, 16);
            labels[keyCount] = "callback";
            keyCount++;
        }
        memset(key, 0, sizeof(key));
    }
    if (keyCount == 0) {
        // 只有 28 字节记录时按两个 16 字节窗口去试：长度不同的来源可能是同一条
        // 密钥链上的不同表示，容器头的 adler 校验是唯一能判它对不对的判据。
        for (NSData *owner in keyOwners) {
            if (keyCount >= 8) break;
            uint8_t blob[28] = {0};
            if (SAPExportKeyStoreCopyBlob(owner, blob)) {
                memcpy(keys[keyCount], blob, 16);
                labels[keyCount] = "blob_head";
                keyCount++;
                if (keyCount < 8) {
                    memcpy(keys[keyCount], blob + 12, 16);
                    labels[keyCount] = "blob_tail";
                    keyCount++;
                }
            }
            memset(blob, 0, sizeof(blob));
        }
    }

    ChunkPiece *pieces = calloc(64, sizeof(ChunkPiece));
    if (!pieces) {
        memset(keys, 0, sizeof(keys));
        return NO;
    }
    size_t count = 0;
    NSDictionary *headInfo = nil;
    NSDictionary *decodedInfo = nil;
    NSDictionary *envelopeInfo = nil;
    BOOL plaintextContainer = NO;
    const char *lastStatus = NULL;
    NSUInteger winningKey = 0;

    // 同一个 cache ID 在两个缓存根里都可能存在；只取能解开的那个。
    for (NSString *root in cacheRoots()) {
        if (count >= 64) break;
        struct stat info;
        int descriptor = openCacheFile(pathForCacheID(root, cacheID), &info);
        if (descriptor < 0) continue;
        // 整份拷进一个匿名临时文件再动手：流式缓存会边播边追加，头和块表不是同一时刻
        // 写的 —— 分别去读一次正文与一次文件尾，拿到的是两份彼此对不上的镜像。
        // 快照之后所有读取（头、块表、负载）都来自同一时刻。
        FILE *physical = tmpfile();
        if (!physical) { close(descriptor); continue; }
        {
            uint8_t copy[65536];
            BOOL copied = YES;
            for (;;) {
                ssize_t n = read(descriptor, copy, sizeof(copy));
                if (n < 0) { if (errno == EINTR) continue; copied = NO; break; }
                if (n == 0) break;
                if (fwrite(copy, 1, (size_t)n, physical) != (size_t)n) { copied = NO; break; }
            }
            close(descriptor);
            memset(copy, 0, sizeof(copy));
            // 后续所有读取都走 `pread`，它看见的是磁盘上的字节，不是 stdio 缓冲 ⇒ 必须先刷。
            if (!copied || fflush(physical)) { fclose(physical); continue; }
        }

        NSDictionary *head = nil;
        if (readContainerHead(physical, &head)) plaintextContainer = YES;
        if (!headInfo) headInfo = head;

        // 先照上游 `SAPExportTrackFromCache` 的取法：描述符 = file ID + kind + 序号（小端），
        // 钥匙只用按命名空间取到的存储密钥。只有它不成立时才把类型字节枚举一遍 ——
        // 枚举只碰 64 字节的头，代价可以忽略，但没有理由先付。
        unsigned watermark = (unsigned)kind;
        BOOL collected = NO;
        for (unsigned pass = 0; pass < 2 && !collected; pass++) {
            if (pass == 1) {
                NSDictionary *hit = nil;
                unsigned scanned = watermark;
                for (NSUInteger k = 0; k < keyCount && !hit; k++) {
                    for (unsigned order = 0; order < 2 && !hit; order++) {
                        for (unsigned candidate = 0; candidate < 256; candidate++) {
                            uint8_t probeDescriptor[24] = {0};
                            memcpy(probeDescriptor, identifier.bytes, 20);
                            probeDescriptor[20] = (uint8_t)candidate;
                            probeDescriptor[22] = (uint8_t)(order ? (index >> 8) : index);
                            probeDescriptor[23] = (uint8_t)(order ? index : (index >> 8));
                            SAPCacheEnvelopeHead decoded = {0};
                            if (!SAPCacheEnvelopeDecodeHead(physical, keys[k], probeDescriptor, &decoded)) continue;
                            scanned = candidate;
                            hit = @{@"watermark": @(candidate),
                                    @"key": @(labels[k] ? labels[k] : "unknown"),
                                    @"order": @(order),
                                    @"at_tail": @(decoded.at_tail),
                                    @"encrypted": @(decoded.encrypted),
                                    @"declared_size": @(decoded.declared_size),
                                    @"kind": @(decoded.kind),
                                    @"reserved": @(decoded.reserved),
                                    @"padding": @(decoded.padding)};
                            break;
                        }
                    }
                }
                if (!hit) break;
                watermark = scanned;
                if (!decodedInfo) decodedInfo = hit;
            }

        for (NSUInteger k = 0; k < keyCount && !collected; k++) {
            // 描述符：前 20 字节是 file ID，[20] 类型字节，[22]/[23] 参与计数器。
            // 那两格的位序没被证实，两种都试；判定只看容器头解不解得出来。
            for (unsigned order = 0; order < 2 && !collected; order++) {
                // 严格版先来；它按「头里的种类字节 == 描述符里的类型字节」拒绝时，
                // 再用不查那一条的版本试一次 —— 那两格是否相等取决于客户端，
                // 而"头解出来了"已经把密钥与计数器都证明过了。
                for (unsigned lenient = 0; lenient < 2 && !collected; lenient++) {
                    uint8_t nativeDescriptor[24] = {0};
                    memcpy(nativeDescriptor, identifier.bytes, 20);
                    nativeDescriptor[20] = (uint8_t)watermark;
                    nativeDescriptor[22] = (uint8_t)(order ? (index >> 8) : index);
                    nativeDescriptor[23] = (uint8_t)(order ? index : (index >> 8));
                    // 载荷解到一个临时文件里，再读出来。`tmpfile()` 的文件建完立刻
                    // 就匿名化了，关闭即消失，目录里不留条目。
                    FILE *scratch = tmpfile();
                    if (!scratch) break;
                    SAPCacheEnvelopeDetails details = {0};
                    BOOL decoded;
                    if (pass == 1) {
                        // 头已经由扫描证明解得开：这一遍按头声明的范围直接解负载，
                        // 不再经过提取器的块表/种类/填充校验。
                        decoded = SAPCacheEnvelopeExtractRaw(physical, scratch, keys[k],
                                                             nativeDescriptor, &details);
                    } else {
                        decoded = lenient
                            ? SAPExtractCacheEnvelopeLenient(physical, scratch, keys[k],
                                                             nativeDescriptor, &details)
                            : SAPExtractCacheEnvelopeCancellable(physical, scratch, keys[k],
                                                                 nativeDescriptor, &details,
                                                                 NULL, NULL);
                    }
                    if (!decoded) {
                        // 记下失败的那一步：容器没解出来与「解出来了但不是 Ogg」是两回事，
                        // 前者要查密钥 / 描述符 / 容器格式，后者才轮到密钥对错。
                        // 只保留走得最远的那个状态。
                        const char *next = details.status ? details.status : "unknown";
                        if (containerStatusRank(next) >= containerStatusRank(lastStatus)) lastStatus = next;
                        if (envelopeFailure) *envelopeFailure = lastStatus;
                        // 提取器自己看到的数字：它读到的文件有多大、块表几项、头是不是解密的。
                        // 状态名字之间的差别（头没验证 / 头对但大小不合）全靠这几个数分开。
                        if (!envelopeInfo) {
                            envelopeInfo = @{@"status": @(next),
                                             @"physical_bytes": @(details.physical_bytes),
                                             @"payload_bytes": @(details.payload_bytes),
                                             @"blocks": @(details.blocks),
                                             @"encrypted": @(details.encrypted)};
                        }
                        fclose(scratch);
                        continue;
                    }
                    // 提取成立时补上头字段：走的是上游那套参数（没经过枚举），
                    // 页面上也要能读到声明大小与种类，而不是显示成"头没解出来"。
                    if (!decodedInfo) {
                        SAPCacheEnvelopeHead head = {0};
                        if (SAPCacheEnvelopeDecodeHead(physical, keys[k], nativeDescriptor, &head)) {
                            decodedInfo = @{@"watermark": @(watermark),
                                            @"key": @(labels[k] ? labels[k] : "unknown"),
                                            @"order": @(order),
                                            @"at_tail": @(head.at_tail),
                                            @"encrypted": @(head.encrypted),
                                            @"declared_size": @(head.declared_size),
                                            @"kind": @(head.kind),
                                            @"reserved": @(head.reserved),
                                            @"padding": @(head.padding)};
                        }
                    }
                    long size = ftell(scratch);
                    if (size <= 0) { fclose(scratch); continue; }
                    rewind(scratch);
                    uint8_t *buffer = malloc((size_t)size);
                    if (!buffer) { fclose(scratch); continue; }
                    size_t got = fread(buffer, 1, (size_t)size, scratch);
                    fclose(scratch);
                    if (got != (size_t)size) { free(buffer); continue; }

                    size_t offset = 0;
                    uint32_t serial = 0, sequence = 0;
                    int bos = 0;
                    if (!oggPageFields(buffer, got, &offset, &serial, &sequence, &bos)) {
                        // 容器解开了但载荷不是 Ogg ⇒ 密钥不对（头是明文时就是这样）。
                        if (containerStatusRank("payload_not_ogg") >= containerStatusRank(lastStatus)) {
                            lastStatus = "payload_not_ogg";
                        }
                        if (envelopeFailure) *envelopeFailure = lastStatus;
                        free(buffer);
                        continue;
                    }
                    pieces[count].payload = buffer;
                    pieces[count].length = got;
                    pieces[count].sequence = sequence;
                    pieces[count].index = index;
                    pieces[count].serial = serial;
                    pieces[count].bos = bos;
                    pieces[count].offset = offset;
                    count++;
                    winningKey = k;
                    collected = YES;
                    lastStatus = "extracted";
                }
            }
        }
        }
        fclose(physical);
    }

    // 一块也能说明问题：流的第一块本身就带 Vorbis 识别页，单独校验它就能证明
    // 密钥、描述符与容器格式这三件事都对了。只有一块时不需要拼接。
    BOOL ok = NO;
    NSDictionary *firstChunk = nil;
    if (count > 0) {
        qsort(pieces, count, sizeof(ChunkPiece), compareChunks);
        firstChunk = @{@"length": @(pieces[0].length),
                       @"sequence": @(pieces[0].sequence),
                       @"serial": @(pieces[0].serial),
                       @"bos": @(pieces[0].bos),
                       @"page_offset": @(pieces[0].offset)};
        NSMutableData *assembled = [NSMutableData data];
        for (size_t i = 0; i < count; i++) {
            size_t strip = 0;
            if (i == 0) strip = pieces[i].bos ? pieces[i].offset : 0;
            else if (pieces[i].bos && pieces[i].offset <= 200) strip = pieces[i].offset;
            if (strip >= pieces[i].length) break;
            [assembled appendBytes:pieces[i].payload + strip length:pieces[i].length - strip];
        }
        // 拼完之后整段校验：只有它能证明这些块确实属于同一首曲、顺序也对。
        if (assembled.length >= 64) {
            size_t offset = 0;
            if (SAPOggBufferHasVorbisBOS(assembled.bytes, assembled.length, &offset)) {
                *payload = assembled;
                *winner = @{@"route": @"chunk_assembly",
                            @"chunks": @(count),
                            @"key_source": @(labels[winningKey] ? labels[winningKey] : "none"),
                            @"stream_offset": @(offset),
                            @"decrypted_bytes": @(assembled.length)};
                ok = YES;
            }
        }
    }

    if (containerReport) {
        NSString *status = lastStatus ? [NSString stringWithUTF8String:lastStatus]
                                      : (keyCount ? @"no_payload" : @"no_key");
        NSMutableDictionary *report = [@{@"cache_id": [cacheID substringToIndex:8],
                                         @"kind": @(kind),
                                         @"index": @(index),
                                         @"plaintext_header": @(plaintextContainer),
                                         @"storage_key": @(haveStorage),
                                         @"keys": @(keyCount),
                                         @"head": headInfo ?: @{},
                                         @"decoded": decodedInfo ?: @{},
                                         @"pieces": @(count),
                                         @"status": status} mutableCopy];
        if (firstChunk) report[@"first_chunk"] = firstChunk;
        if (envelopeInfo) report[@"envelope"] = envelopeInfo;
        *containerReport = report;
    }

    if (piecesOut) *piecesOut = count;
    freeChunks(pieces, count);
    memset(keys, 0, sizeof(keys));
    (void)budget;
    return ok;
}

// 对一个已打开的缓存文件试全部解密假设。命中就返回 YES，并把解出来的
// 字节留在 `payload` 里（调用方负责清）。
//
// `identifier` 是缓存映射里的 file ID，用来算描述符相关的 IV；密钥**不要求**
// 挂在它上面 —— 缓存键构造与解封函数看到的是两套标识，密钥常常挂在另一个
// file ID 上。把 `keyOwners` 里每个 file ID 的密钥都拿来配这个文件，
// 才能回答「这套密钥能不能解开这个缓存」。
static BOOL tryDecrypt(FILE *input, NSData *identifier, NSDictionary *candidate,
                       NSArray<NSData *> *keyOwners,
                       NSMutableData **payload, NSDictionary **winner,
                       NSUInteger *tried, NSUInteger *total, BOOL *anyKey,
                       NSUInteger *budget, NSUInteger *allocationFailures,
                       SAPProbeDiagnostics *diag) {
    if (diag) diag->tryCalls += 1;
    unsigned kind = [candidate[@"descriptor_kind"] unsignedIntValue];
    unsigned index = [candidate[@"index"] unsignedIntValue];

    // 24 字节媒体密钥、上下文、以及 28 字节记录都作为额外候选来源。
    uint8_t keys24[4 * 24] = {0}, contexts[4 * 64] = {0}, lengths[4] = {0};
    NSUInteger key24Count = SAPCopyRecentMediaKeys24(keys24, contexts, lengths, 4);
    uint8_t recentContexts[4 * 64] = {0}, recentLengths[4] = {0};
    NSUInteger contextCount = SAPCopyRecentMediaContexts(recentContexts, recentLengths, 4);
    // 密钥 setter 末尾追加的 36 字节记录。它的编码未经证实，所以按上游那套
    // 有界解释去试：3 个密钥窗口 × 2 个 IV 窗口 × 2 种字节序 × 4 种 skip。
    // 这条来源单独存在、不并进 `SAPMediaBuildVariants` 的矩阵 —— 记录里的
    // 20 字节前缀是**它自己的** file ID，与缓存映射那侧未必相同，混在一起
    // 会让「哪个 file ID 配哪把密钥」这个关系丢掉。
    uint8_t records[4 * 56] = {0};
    NSUInteger recordCount = SAPCopyRecentMediaRecords(records, 4);

    SAPMediaVariant *variants = calloc(4096, sizeof(SAPMediaVariant));
    if (!variants) {
        // 这条早期返回也在「静默失败」那一类里：没走到下面的循环，`tried` 就停在 0，
        // 读起来和「没有密钥」一模一样。单独计数。
        if (diag) diag->variantAllocFailures += 1;
        *allocationFailures += 1;
        return NO;
    }

    struct stat info;
    size_t capacity = 0;
    // `fstat` 成功返回 0 —— 判失败要写 `fstat(...) ||`，不能写 `!fstat(...)`
    // （写反了就是每次都当成 stat 失败退出，`tried` 停在 0，读起来像「没有密钥」）。
    if (fstat(fileno(input), &info) || info.st_size <= 0) {
        if (diag) diag->earlyReturns += 1;
        free(variants);
        return NO;
    }
    capacity = (size_t)info.st_size;
    // 解密输出要有地方放。按源文件大小分配，但**上限 8 MB**：缓存文件里有
    // 几百 MB 的整文件条目，逐个按实际大小分配会在几十个文件之后把 4 GB 的
    // 机器顶到 jetsam 线以上 —— 而 `calloc` 失败时下面的循环会被整体跳过，
    // 表现成「一把密钥都没有」，把排查方向引到密钥上去。
    //
    // 8 MB 够覆盖一个完整分块与绝大多数整文件条目；更大的条目本来也解不出
    // 合法 Vorbis 头（Spotify 的曲目没有那么大）。
    enum { DecryptBufferCap = 8 * 1024 * 1024 };
    if (capacity > DecryptBufferCap) capacity = DecryptBufferCap;
    uint8_t *buffer = calloc(1, capacity);
    uint8_t *head = malloc(128 * 1024);
    BOOL found = NO;
    size_t count = 0;

    if (!buffer || !head) {
        // 分配失败要能被看见。静默跳过会让结果读成「没有密钥」。
        free(buffer);
        free(head);
        free(variants);
        *allocationFailures += 1;
        return NO;
    }

    {
        // 先试挂在缓存映射自己这个 file ID 上的密钥（如果恰好有），
        // 再试其它 file ID 的密钥 —— 后者才是常态。
        NSMutableArray<NSData *> *owners = [NSMutableArray arrayWithObject:identifier];
        for (NSData *owner in keyOwners)
            if (![owner isEqualToData:identifier]) [owners addObject:owner];

        for (NSData *owner in owners) {
            if (found || *budget == 0) break;
            if (diag) diag->ownersVisited += 1;
            uint8_t key[16] = {0}, blob[28] = {0};
            BOOL haveKey = SAPExportKeyStoreCopyKey(owner, key);
            BOOL haveBlob = SAPExportKeyStoreCopyBlob(owner, blob);
            if (haveKey) { if (diag) diag->keysMatched += 1; }
            if (haveBlob) { if (diag) diag->blobsMatched += 1; }
            if (haveKey || haveBlob) *anyKey = YES;
            if (!haveKey && !haveBlob) {
                memset(key, 0, sizeof(key));
                memset(blob, 0, sizeof(blob));
                continue;
            }
            count = SAPMediaBuildVariants(identifier.bytes, (const uint8_t *)owner.bytes,
                                          kind, index,
                                          haveKey ? key : NULL,
                                          haveBlob ? blob : NULL,
                                          key24Count ? keys24 : NULL, key24Count,
                                          contextCount ? recentContexts : NULL, recentLengths, contextCount,
                                          variants, 4096);
            if (diag) diag->variantsBuilt += (NSUInteger)count;
            *total = count;
            found = tryVariants(input, variants, count, buffer, capacity, head,
                                payload, winner, tried, budget, owner);
            memset(key, 0, sizeof(key));
            memset(blob, 0, sizeof(blob));
        }

        // 36 字节记录：只有它自己的 file ID 与这个缓存文件一致时才试。
        // 记录里的密钥与 IV 窗口是按「未证实布局」枚举的，所以这一组必须
        // 排在上面的矩阵之后 —— 先试把握大的，预算才不会被它吃光。
        for (NSUInteger q = 0; q < recordCount && !found && *budget > 0; q++) {
            const uint8_t *recordFile = records + q * 56;
            const uint8_t *record = recordFile + 20;
            if (memcmp(recordFile, identifier.bytes, 20)) continue;
            if (diag) diag->recordMatches += 1;
            static const uint8_t keyOffsets[3] = {20, 0, 4};
            static const char *keyLabels[3] = {"record_key", "record_first16", "record_4"};
            static const uint8_t ivOffsets[2] = {0, 4};
            static const char *ivLabels[2] = {"record_iv", "record_iv4"};
            static const uint64_t skips[4] = {0, 167, 0, 167};
            static const uint64_t counters[4] = {0, 0, 167, 167};
            SAPMediaVariant recordVariants[48];
            size_t recordTotal = 0;
            for (unsigned rk = 0; rk < 3; rk++) {
                for (unsigned ri = 0; ri < 2; ri++) {
                    for (unsigned endian = 0; endian < 2; endian++) {
                        for (unsigned sm = 0; sm < 4; sm++) {
                            SAPMediaVariant *rv = &recordVariants[recordTotal++];
                            memset(rv, 0, sizeof(*rv));
                            memcpy(rv->key, record + keyOffsets[rk], 16);
                            rv->keyLength = 16;
                            memcpy(rv->iv, record + ivOffsets[ri], 16);
                            rv->little_endian = (int)endian;
                            rv->skip = skips[sm];
                            rv->counter = counters[sm];
                            rv->keyLabel = keyLabels[rk];
                            rv->ivLabel = ivLabels[ri];
                        }
                    }
                }
            }
            *total = MAX(*total, recordTotal);
            found = tryVariants(input, recordVariants, recordTotal, buffer, capacity, head,
                                payload, winner, tried, budget, identifier);
        }
        memset(records, 0, sizeof(records));
    }

    if (buffer) {
        memset(buffer, 0, capacity);
        free(buffer);
    }
    free(head);
    memset(keys24, 0, sizeof(keys24));
    memset(contexts, 0, sizeof(contexts));
    memset(recentContexts, 0, sizeof(recentContexts));
    free(variants);
    return found;
}

@implementation SAPCacheProbe

+ (SAPCacheProbeResult *)probeFileIDs:(NSArray<NSData *> *)fileIDs expectedDurationMs:(uint64_t)durationMs {
    SAPCacheProbeResult *result = [SAPCacheProbeResult new];
    result.stage = SAPCacheProbeStageNoFile;
    NSMutableDictionary *details = [NSMutableDictionary dictionary];

    // 没指定就扫进程里见过的全部 file ID。
    NSArray<NSData *> *targets = fileIDs.count ? fileIDs : SAPNativeCacheKnownFileIDs();
    // 密钥可能挂在另一个 file ID 上，所以把持有的全部 file ID 都当作密钥来源。
    NSArray<NSData *> *keyOwners = SAPExportKeyStoreFileIDs();
    // `chunkPieces`：分块形态的候选一共多少块（只统计 pieceCount >= 2 的）。
    // 这个设备上流式缓存才是常态，所以"有没有分块可拼"和"拼了几块"是两条独立的
    // 诊断事实 —— 前者为零说明缓存映射根本没给出分块，后者为零说明给了但没拼成。
    NSUInteger fileCount = 0, candidateCount = 0, openedCount = 0, chunkPieces = 0;
    NSUInteger allocationFailures = 0;
    SAPProbeDiagnostics diag = {0};
    NSDictionary *containerReport = nil;
    NSDictionary *containerDecodedReport = nil;
    const char *envelopeFailure = NULL;
    NSUInteger bestTried = 0, bestTotal = 0;
    BOOL anyKey = NO;

    // 一次探测的预览次数上限。候选文件可能有几十个、每个的假设上千条，
    // 全跑一遍要好几分钟；探测只需要回答"能不能解开"，所以设一个硬上限，
    // 到顶就停并在结果里说明。
    enum { PreviewBudget = 6000 };
    NSUInteger previewBudget = PreviewBudget;

    for (NSData *identifier in targets) {
        if (![identifier isKindOfClass:NSData.class] || identifier.length != 20) continue;
        if (previewBudget == 0) break;
        fileCount++;
        NSArray *candidates = SAPNativeCacheCandidates(identifier);
        candidateCount += candidates.count;
        BOOL containerDecoded = NO;
        NSDictionary *containerDecodedAt = nil;

        // 先走容器这条路：分块缓存是"64 字节头 + 块表 + 负载"的容器，
        // 不剥掉头就永远对不上 Ogg 页。
        for (NSDictionary *candidate in candidates) {
            if (previewBudget == 0) break;
            NSUInteger pieceCount = 0;
            NSMutableData *assembled = nil;
            NSDictionary *assembledWinner = nil;
            NSDictionary *containerInfo = nil;
            if (assembleChunks(identifier, candidate, keyOwners,
                               &assembled, &assembledWinner, &pieceCount, &previewBudget,
                               &containerInfo, &envelopeFailure)) {
                result.stage = SAPCacheProbeStageValid;
                details[@"file_identifier"] = hexOf(identifier);
                details[@"cache_id"] = candidate[@"cache_id_hex"];
                details[@"decrypted_bytes"] = @(assembled.length);
                details[@"winner"] = assembledWinner;
                details[@"first_bytes_hex"] =
                    hexOf([assembled subdataWithRange:NSMakeRange(0, MIN((NSUInteger)16, assembled.length))]);
                memset(assembled.mutableBytes, 0, assembled.length);
                details[@"files"] = @(fileCount);
                details[@"candidates"] = @(candidateCount);
                details[@"opened"] = @(openedCount);
                details[@"chunk_pieces"] = @(chunkPieces);
                result.details = details;
                result.summary = [NSString stringWithFormat:@"vorbis: valid (%lu pieces joined)",
                                  (unsigned long)pieceCount];
                return result;
            }
            if (pieceCount > 0) {
                chunkPieces += pieceCount;
                // 解出容器就不是「解不开」了：把这一路失败原因的记录清掉，
                // 免得页面上挂着前一个候选的 invalid_header。
                envelopeFailure = NULL;
            }
            // 只留第一份：它是"这个设备上的缓存文件到底是不是那种容器"的第一个答案。
            if (!containerReport && containerInfo) containerReport = containerInfo;
            if (containerDecodedAt == nil && [containerInfo[@"decoded"] count]) {
                containerDecodedAt = containerInfo;
                containerDecoded = YES;
            }
        }

        // 容器头已经解出来了：这个文件就是那种容器，整文件假设那条路对它没有意义 ——
        // 而它会吃掉整份预览预算（每个文件上千条假设）。跳过。
        if (!containerDecoded) {
            for (NSDictionary *candidate in candidates) {
                NSString *cacheID = candidate[@"cache_id_hex"];
                if (cacheID.length != 40) continue;
                if (previewBudget == 0) break;
            for (NSString *root in cacheRoots()) {
                if (previewBudget == 0) break;
                struct stat info;
                int descriptor = openCacheFile(pathForCacheID(root, cacheID), &info);
                if (descriptor < 0) continue;
                openedCount++;
                FILE *input = fdopen(descriptor, "rb");
                if (!input) {
                    close(descriptor);
                    continue;
                }
                NSMutableData *payload = nil;
                NSDictionary *winner = nil;
                NSUInteger tried = 0, total = 0;
                BOOL ok = tryDecrypt(input, identifier, candidate, keyOwners,
                                     &payload, &winner, &tried, &total, &anyKey, &previewBudget,
                                     &allocationFailures, &diag);
                fclose(input);
                bestTried = MAX(bestTried, tried);
                bestTotal = MAX(bestTotal, total);
                // 头几个文件的明细：预算是不是在前几个就被吃光、每个文件试了多少
                // 假设，只有这组数字能回答。只记前 8 个，免得结果里全是噪声。
                if (openedCount <= 8) {
                    NSMutableArray *trace = details[@"file_trace"] ?: [NSMutableArray array];
                    [trace addObject:@{@"cache_id": [cacheID substringToIndex:8],
                                       @"bytes": @(info.st_size),
                                       @"tried": @(tried),
                                       @"total": @(total),
                                       @"budget_left": @(previewBudget)}];
                    details[@"file_trace"] = trace;
                }
                if (ok) {
                    // 命中即返回：探测只回答"能不能解开"，不需要枚举所有文件。
                    result.stage = SAPCacheProbeStageValid;
                    details[@"file_identifier"] = hexOf(identifier);
                    details[@"cache_id"] = cacheID;
                    details[@"cache_root"] = root;
                    details[@"bytes"] = @(info.st_size);
                    details[@"decrypted_bytes"] = @(payload.length);
                    details[@"winner"] = winner;
                    details[@"first_bytes_hex"] =
                        hexOf([payload subdataWithRange:NSMakeRange(0, MIN((NSUInteger)16, payload.length))]);
                    // 解出来的字节不留：只报告长度与头部信息。
                    memset(payload.mutableBytes, 0, payload.length);
                    details[@"files"] = @(fileCount);
                    details[@"candidates"] = @(candidateCount);
                    details[@"opened"] = @(openedCount);
                    result.details = details;
                    result.summary = [NSString stringWithFormat:@"vorbis: valid（%@ / %@）",
                                      winner[@"key_source"], winner[@"iv_source"]];
                    return result;
                }
            }
        }
        }
        if (containerDecodedAt && !containerDecodedReport) containerDecodedReport = containerDecodedAt;
    }

    details[@"files"] = @(fileCount);
    details[@"candidates"] = @(candidateCount);
    details[@"opened"] = @(openedCount);
    details[@"chunk_pieces"] = @(chunkPieces);
    details[@"key_owners"] = @(keyOwners.count);
    // 分配失败会让整个文件被静默跳过，读起来像「没有密钥」。单独报出来。
    details[@"allocation_failures"] = @(allocationFailures);
    if (containerReport) details[@"container"] = containerReport;
    if (envelopeFailure) details[@"envelope_failure"] = @(envelopeFailure);
    details[@"budget_exhausted"] = @(previewBudget == 0);
    // 「试 0」的分诊：四层计数逐层往下，先停住的那一层就是卡点。
    // 另附密钥资源的 file ID 前缀（不是密钥字节）：核对「密钥挂在哪些 file ID 上」
    // 与缓存侧那套标识是不是同一个空间，只有这组字符串能直接看出来。
    details[@"diag"] = @{@"try_calls": @(diag.tryCalls),
                         @"owners_visited": @(diag.ownersVisited),
                         @"keys_matched": @(diag.keysMatched),
                         @"blobs_matched": @(diag.blobsMatched),
                         @"variants_built": @(diag.variantsBuilt),
                         @"variant_alloc_failures": @(diag.variantAllocFailures),
                         @"record_matches": @(diag.recordMatches),
                         @"early_returns": @(diag.earlyReturns),
                         @"any_key": @(anyKey)};
    NSMutableArray<NSString *> *ownerIDs = [NSMutableArray array];
    for (NSData *owner in keyOwners) {
        if (ownerIDs.count >= 4) break;
        NSString *hex = hexOf(owner);
        [ownerIDs addObject:hex.length > 12 ? [hex substringToIndex:12] : hex];
    }
    if (ownerIDs.count) details[@"key_owner_ids"] = ownerIDs;
    details[@"cache_map"] = SAPNativeCacheMapReport();
    details[@"key_store"] = SAPExportKeyStoreReport();
    details[@"key_storage"] = SAPCacheStorageKeyReport();
    details[@"observation"] = SAPExportObservationReport();
    result.details = details;

    if (chunkPieces > 0) {
        // 容器解开了就是结论：密钥、描述符、容器格式三件事已经对上。还没拿到合法
        // Vorbis 流，只是因为手里这几块不含流首 —— 识别页只出现在第一块里。
        result.stage = SAPCacheProbeStageDecryptFailed;
        details[@"decrypted_chunks"] = @(chunkPieces);
        NSDictionary *first = containerReport[@"first_chunk"];
        result.summary = [NSString stringWithFormat:
            @"cache container decrypted %lu piece(s) (first Ogg page seq=%@ · BOS=%@) — not the stream start; keep playing to fill the cache",
            (unsigned long)chunkPieces,
            first[@"sequence"] ?: @"?",
            [first[@"bos"] boolValue] ? @"yes" : @"no"];
    } else if (containerDecodedReport) {
        // 头解出来了就说明这个文件是那种容器（声明大小、块表与填充和文件长度自洽），
        // 剩下的是还没取出可校验的块 —— 报出卡在提取的哪一步。
        result.stage = SAPCacheProbeStageDecryptFailed;
        NSDictionary *decoded = containerDecodedReport[@"decoded"];
        details[@"decrypted_chunks"] = @(chunkPieces);
        details[@"container_status"] = containerDecodedReport[@"status"] ?: @"?";
        result.summary = [NSString stringWithFormat:
            @"cache container header decoded (declared %@ B · kind %@ · padding %@), but no piece came out yet: %@",
            decoded[@"declared_size"] ?: @"?",
            decoded[@"kind"] ?: @"?",
            decoded[@"padding"] ?: @"?",
            containerDecodedReport[@"status"] ?: @"?"];
    } else if (containerReport) {
        // 候选有了、文件也读到了，但头没能解出来：描述符或钥匙还没对上。
        result.stage = SAPCacheProbeStageDecryptFailed;
        details[@"container_status"] = containerReport[@"status"] ?: @"?";
        result.summary = [NSString stringWithFormat:@"container header not decoded (%@) — the descriptor or the keys still do not match",
                          containerReport[@"status"] ?: @"?"];
    } else if (openedCount == 0) {
        result.stage = SAPCacheProbeStageNoFile;
        result.summary = candidateCount
            ? [NSString stringWithFormat:@"cache file could not be opened (%lu candidate(s))", (unsigned long)candidateCount]
            : [NSString stringWithFormat:@"no cache map (%lu known resource(s)) — play a song first", (unsigned long)fileCount];
    } else if (anyKey) {
        // 有密钥、有文件，但每一组都没解出 Vorbis：假设矩阵不够，或 IV 推导错。
        result.stage = SAPCacheProbeStageDecryptFailed;
        details[@"decrypt_failure"] = @{@"had_key": @YES,
                                        @"variants_tried": @(bestTried),
                                        @"variants_total": @(bestTotal),
                                        @"key_owners": @(keyOwners.count)};
        result.summary = previewBudget == 0
            ? [NSString stringWithFormat:@"keys present, all %lu hypotheses tried with no success (budget exhausted)",
               (unsigned long)PreviewBudget]
            : [NSString stringWithFormat:@"keys present but nothing decrypted (%lu hypotheses tried)", (unsigned long)bestTried];
    } else {
        result.stage = SAPCacheProbeStageNoKey;
        result.summary = @"cache file found, but the process holds no keys — keep playing for a while and retry";
    }
    return result;
}

@end



