#import "NativeCacheMap.h"
#import "ExportTargets.h"
#import <CommonCrypto/CommonDigest.h>
#import <mach/mach.h>
#import <os/lock.h>
#include <string.h>

// file ID → cache ID 的映射表。容量固定，满了按环覆盖：这一层只服务于
// 「刚播过的那几首」，不做持久化，也不做全库索引。
enum { SAPCacheMapCapacity = 4096 };

typedef struct {
    uint8_t fileID[20], cacheID[20], namespaceID[20], kind;
    uint16_t index;
} SAPCacheMapping;

static SAPCacheMapping mappings[SAPCacheMapCapacity];
static os_unfair_lock mappingLock = OS_UNFAIR_LOCK_INIT;
static unsigned mappingCount, nextMapping;
static uint64_t observations, duplicates, evictions, readFailures, guardFailures;
static BOOL guardVerified;

static void clearMemory(void *pointer, size_t length) {
    volatile uint8_t *bytes = pointer;
    while (length--) *bytes++ = 0;
}

// 读别人的进程内内存要防着地址失效：vm_read_overwrite 失败就当作没读到，
// 绝不解引用。观察者跑在 Spotify 的线程上，一次野指针就是一次崩溃。
static BOOL readMemory(uintptr_t pointer, void *out, size_t count) {
    if (!pointer || pointer > UINTPTR_MAX - count) return NO;
    vm_size_t copied = 0;
    return vm_read_overwrite(mach_task_self(), pointer, count, (vm_address_t)out, &copied) == KERN_SUCCESS
           && copied == count;
}

static NSString *hex20(const uint8_t *bytes) {
    char out[41];
    static const char chars[] = "0123456789abcdef";
    for (unsigned i = 0; i < 20; i++) {
        out[2 * i] = chars[bytes[i] >> 4];
        out[2 * i + 1] = chars[bytes[i] & 15];
    }
    out[40] = 0;
    return [NSString stringWithUTF8String:out];
}

void SAPNativeCacheObserve(const uint64_t *registers, uintptr_t imageBase) {
    // 入口本身已被改写，所以拿入口之后**没被改过**的那几条指令当指纹，
    // 确认这份二进制确实是 profile 对应的那一版。对不上就不观察。
    const SAPExportTarget *target = SAPExportTargetForImage(imageBase);
    uint8_t code[256];
    if (!registers || !target || target->cacheKeyBodySize > sizeof(code) ||
        imageBase > UINTPTR_MAX - target->cacheKeyBodyOffset ||
        !readMemory(imageBase + target->cacheKeyBodyOffset, code, target->cacheKeyBodySize) ||
        memcmp(code, target->cacheKeyBody, target->cacheKeyBodySize)) {
        os_unfair_lock_lock(&mappingLock);
        guardFailures++;
        os_unfair_lock_unlock(&mappingLock);
        return;
    }
    uint8_t material[44] = {0}, descriptor[24] = {0};
    uintptr_t owner = (uintptr_t)registers[0];
    // 命名空间在所有者对象里固定偏移处；描述符是 registers[1] 指向的 24 字节。
    if (owner > UINTPTR_MAX - target->cacheNamespaceOffset ||
        !readMemory(owner + target->cacheNamespaceOffset, material, 20) ||
        !readMemory((uintptr_t)registers[1], descriptor, sizeof(descriptor))) {
        clearMemory(material, sizeof(material));
        clearMemory(descriptor, sizeof(descriptor));
        os_unfair_lock_lock(&mappingLock);
        guardVerified = YES;
        readFailures++;
        os_unfair_lock_unlock(&mappingLock);
        return;
    }
    SAPCacheMapping entry = {0};
    memcpy(entry.fileID, descriptor, 20);
    entry.kind = descriptor[20];
    entry.index = (uint16_t)(descriptor[22] | ((uint16_t)descriptor[23] << 8));
    // cache ID = SHA1(命名空间 ‖ 描述符)，namespace ID = SHA1(命名空间)。
    // 拼法照着 native 那边的输入顺序：20 字节命名空间 + 21 字节描述符 + 2 字节序号。
    memcpy(material + 20, descriptor, 21);
    material[41] = 0;
    memcpy(material + 42, descriptor + 22, 2);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_SHA1(material, sizeof(material), entry.cacheID);
    CC_SHA1(material, 20, entry.namespaceID);
#pragma clang diagnostic pop
    clearMemory(material, sizeof(material));
    clearMemory(descriptor, sizeof(descriptor));

    BOOL added = YES;
    os_unfair_lock_lock(&mappingLock);
    guardVerified = YES;
    observations++;
    for (unsigned i = 0; i < mappingCount; i++) {
        SAPCacheMapping *prior = &mappings[i];
        if (prior->kind == entry.kind && prior->index == entry.index &&
            !memcmp(prior->fileID, entry.fileID, 20) && !memcmp(prior->cacheID, entry.cacheID, 20) &&
            !memcmp(prior->namespaceID, entry.namespaceID, 20)) {
            duplicates++;
            added = NO;
            break;
        }
    }
    if (added) {
        if (mappingCount == SAPCacheMapCapacity) evictions++;
        else mappingCount++;
        mappings[nextMapping] = entry;
        nextMapping = (nextMapping + 1) % SAPCacheMapCapacity;
    }
    os_unfair_lock_unlock(&mappingLock);
    clearMemory(&entry, sizeof(entry));
}

NSArray<NSDictionary *> *SAPNativeCacheCandidates(NSData *fileID) {
    if (![fileID isKindOfClass:NSData.class] || fileID.length != 20) return @[];
    uint8_t identifier[20];
    memcpy(identifier, fileID.bytes, 20);
    NSMutableArray *result = [NSMutableArray array];
    os_unfair_lock_lock(&mappingLock);
    for (unsigned i = 0; i < mappingCount; i++) {
        if (memcmp(identifier, mappings[i].fileID, 20)) continue;
        SAPCacheMapping *entry = &mappings[i];
        [result addObject:@{@"cache_id_hex": hex20(entry->cacheID),
                            @"descriptor_kind": @(entry->kind),
                            @"index": @(entry->index),
                            @"namespace_id_hex": hex20(entry->namespaceID)}];
    }
    os_unfair_lock_unlock(&mappingLock);
    return result;
}

NSArray<NSData *> *SAPNativeCacheKnownFileIDs(void) {
    NSMutableArray<NSData *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    os_unfair_lock_lock(&mappingLock);
    for (unsigned i = 0; i < mappingCount; i++) {
        // 同一个 file ID 可能有多条映射（不同 kind / index），去重后再交出去。
        NSString *key = hex20(mappings[i].fileID);
        if ([seen containsObject:key]) continue;
        [seen addObject:key];
        [result addObject:[NSData dataWithBytes:mappings[i].fileID length:20]];
    }
    os_unfair_lock_unlock(&mappingLock);
    return result;
}

NSDictionary *SAPNativeCacheMapReport(void) {
    os_unfair_lock_lock(&mappingLock);
    NSDictionary *report = @{@"status": observations ? @"observing" : @"awaiting_native_read",
                             @"body_guard_verified": @(guardVerified),
                             @"capacity": @(SAPCacheMapCapacity),
                             @"entries": @(mappingCount),
                             @"observations": @(observations),
                             @"duplicate_observations": @(duplicates),
                             @"ring_evictions": @(evictions),
                             @"read_failures": @(readFailures),
                             @"body_guard_failures": @(guardFailures),
                             @"persistent_storage": @NO};
    os_unfair_lock_unlock(&mappingLock);
    return report;
}
