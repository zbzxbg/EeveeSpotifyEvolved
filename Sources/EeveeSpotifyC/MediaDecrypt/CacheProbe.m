#import "CacheProbe.h"
#import "MediaDecode.h"
#import "NativeCacheMap.h"
#import "ExportKeyStore.h"
#import "CacheStorageKey.h"
#import "OggValidate.h"
#include <fcntl.h>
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

// 对一个已打开的缓存文件试全部解密假设。命中就返回 YES，并把解出来的
// 字节留在 `payload` 里（调用方负责清）。
static BOOL tryDecrypt(FILE *input, NSData *identifier, NSDictionary *candidate,
                       NSMutableData **payload, NSDictionary **winner,
                       NSUInteger *tried, NSUInteger *total) {
    uint8_t key[16] = {0}, blob[28] = {0};
    BOOL haveKey = SAPExportKeyStoreCopyKey(identifier, key);
    BOOL haveBlob = SAPExportKeyStoreCopyBlob(identifier, blob);
    if (!haveKey && !haveBlob) {
        memset(key, 0, sizeof(key));
        memset(blob, 0, sizeof(blob));
        return NO;
    }

    unsigned kind = [candidate[@"descriptor_kind"] unsignedIntValue];
    unsigned index = [candidate[@"index"] unsignedIntValue];

    // 24 字节媒体密钥、上下文、以及 28 字节记录都作为额外候选来源。
    uint8_t keys24[4 * 24] = {0}, contexts[4 * 64] = {0}, lengths[4] = {0};
    NSUInteger key24Count = SAPCopyRecentMediaKeys24(keys24, contexts, lengths, 4);
    uint8_t recentContexts[4 * 64] = {0}, recentLengths[4] = {0};
    NSUInteger contextCount = SAPCopyRecentMediaContexts(recentContexts, recentLengths, 4);

    SAPMediaVariant *variants = calloc(4096, sizeof(SAPMediaVariant));
    if (!variants) {
        memset(key, 0, sizeof(key));
        memset(blob, 0, sizeof(blob));
        return NO;
    }
    size_t count = SAPMediaBuildVariants(identifier.bytes, kind, index,
                                         haveKey ? key : NULL,
                                         haveBlob ? blob : NULL,
                                         key24Count ? keys24 : NULL, key24Count,
                                         contextCount ? recentContexts : NULL, recentLengths, contextCount,
                                         variants, 4096);
    *total = count;

    // 解密输出要有地方放。用一块按源文件大小分配的堆缓冲，配合 fmemopen
    // 当作临时文件用 —— 这样既不用落盘，也不用改 `SAPMediaDecryptFile`
    // 的 FILE* 接口。
    struct stat info;
    size_t capacity = 0;
    if (!fstat(fileno(input), &info) || info.st_size <= 0) {
        free(variants);
        memset(key, 0, sizeof(key));
        memset(blob, 0, sizeof(blob));
        return NO;
    }
    capacity = (size_t)info.st_size;
    uint8_t *buffer = calloc(1, capacity);
    uint8_t *head = malloc(128 * 1024);
    BOOL found = NO;
    if (buffer && head) {
        for (size_t i = 0; i < count && !found; i++) {
            (*tried)++;
            // 先用识别页否掉错的假设：整文件解密太贵，而错的假设在第一页就会失败。
            if (!SAPMediaPreview(input, &variants[i], 128 * 1024)) continue;

            FILE *output = fmemopen(buffer, capacity, "w+b");
            if (!output) break;
            rewind(input);
            BOOL copied = SAPMediaDecryptFile(input, output, &variants[i]);
            long produced = ftell(output);
            if (copied && produced > 0) {
                // 用识别页确认解出来的确实是 Vorbis，而不只是"第一页碰巧对了"。
                rewind(output);
                size_t got = fread(head, 1, 128 * 1024, output);
                size_t offset = 0;
                if (got >= 64 && SAPOggBufferHasVorbisBOS(head, got, &offset)) {
                    *payload = [NSMutableData dataWithBytes:buffer length:(NSUInteger)produced];
                    *winner = @{@"key_source": @(variants[i].keyLabel),
                                @"iv_source": @(variants[i].ivLabel),
                                @"skip": @(variants[i].skip),
                                @"counter": @(variants[i].counter),
                                @"little_endian": @(variants[i].little_endian != 0),
                                @"stream_offset": @(offset),
                                @"decrypted_bytes": @(produced)};
                    found = YES;
                }
            }
            fclose(output);
        }
    }

    // 密钥材料与解出的字节用完立刻清，不留在这块内存上。
    if (buffer) {
        memset(buffer, 0, capacity);
        free(buffer);
    }
    free(head);
    memset(key, 0, sizeof(key));
    memset(blob, 0, sizeof(blob));
    memset(keys24, 0, sizeof(keys24));
    memset(contexts, 0, sizeof(contexts));
    memset(recentContexts, 0, sizeof(recentContexts));
    free(variants);
    if (!found) {
        *winner = @{@"had_key": @(haveKey), @"had_blob": @(haveBlob),
                    @"variants_tried": @(*tried), @"variants_total": @(count)};
    }
    return found;
}

@implementation SAPCacheProbe

+ (SAPCacheProbeResult *)probeFileIDs:(NSArray<NSData *> *)fileIDs expectedDurationMs:(uint64_t)durationMs {
    SAPCacheProbeResult *result = [SAPCacheProbeResult new];
    result.stage = SAPCacheProbeStageNoFile;
    NSMutableDictionary *details = [NSMutableDictionary dictionary];

    // 没指定就扫进程里见过的全部 file ID。
    NSArray<NSData *> *targets = fileIDs.count ? fileIDs : SAPNativeCacheKnownFileIDs();
    NSUInteger fileCount = 0, candidateCount = 0, openedCount = 0;
    NSUInteger bestTried = 0, bestTotal = 0;
    BOOL anyKey = NO, anyBlob = NO;

    for (NSData *identifier in targets) {
        if (![identifier isKindOfClass:NSData.class] || identifier.length != 20) continue;
        fileCount++;
        NSArray *candidates = SAPNativeCacheCandidates(identifier);
        candidateCount += candidates.count;
        for (NSDictionary *candidate in candidates) {
            NSString *cacheID = candidate[@"cache_id_hex"];
            if (cacheID.length != 40) continue;
            for (NSString *root in cacheRoots()) {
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
                BOOL ok = tryDecrypt(input, identifier, candidate, &payload, &winner, &tried, &total);
                fclose(input);
                bestTried = MAX(bestTried, tried);
                bestTotal = MAX(bestTotal, total);
                anyKey |= [winner[@"had_key"] boolValue];
                anyBlob |= [winner[@"had_blob"] boolValue];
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

    details[@"files"] = @(fileCount);
    details[@"candidates"] = @(candidateCount);
    details[@"opened"] = @(openedCount);
    details[@"cache_map"] = SAPNativeCacheMapReport();
    details[@"key_store"] = SAPExportKeyStoreReport();
    details[@"key_storage"] = SAPCacheStorageKeyReport();
    result.details = details;

    if (openedCount == 0) {
        result.stage = SAPCacheProbeStageNoFile;
        result.summary = candidateCount
            ? [NSString stringWithFormat:@"缓存文件打不开（%lu 个候选）", (unsigned long)candidateCount]
            : [NSString stringWithFormat:@"没有缓存映射（%lu 个已知资源）—— 先播一首歌", (unsigned long)fileCount];
    } else if (anyKey || anyBlob) {
        result.stage = SAPCacheProbeStageDecryptFailed;
        details[@"decrypt_failure"] = @{@"had_key": @(anyKey), @"had_blob": @(anyBlob),
                                        @"variants_tried": @(bestTried), @"variants_total": @(bestTotal)};
        result.summary = [NSString stringWithFormat:@"有密钥但解不开（试了 %lu 个假设）",
                          (unsigned long)bestTried];
    } else {
        result.stage = SAPCacheProbeStageNoKey;
        result.summary = @"找到缓存文件，但没有密钥 —— 继续播放一会儿再试";
    }
    return result;
}

@end
