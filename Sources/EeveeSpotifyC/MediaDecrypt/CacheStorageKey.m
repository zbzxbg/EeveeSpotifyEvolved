#import "CacheStorageKey.h"
#import "ExportTargets.h"
#import <CommonCrypto/CommonDigest.h>
#import <mach/mach.h>
#import <os/lock.h>
#include <string.h>

// 这一层全是观察者：只在被验证过的 native 调用点上抄走密钥材料，
// 不改 native 状态，也不把任何密钥写进日志或磁盘。

enum { StorageKeyCapacity = 16 };
static os_unfair_lock storageLock = OS_UNFAIR_LOCK_INIT;
static struct { uint8_t namespaceID[20], key[16]; } storageKeys[StorageKeyCapacity];
static unsigned storageCount, nextStorage;
static uint64_t captures, readFailures, guardFailures;

enum { MediaKey24Capacity = 64 };
static struct { uint8_t key[24]; uint8_t context[64]; uint8_t contextLength; BOOL used; }
    mediaKeys24[MediaKey24Capacity];
static unsigned mediaKey24Count, nextMediaKey24;
static uint64_t mediaKey24Captures;

enum { MediaContextCapacity = 64 };
static struct { uint8_t context[64]; uint8_t length; BOOL used; } mediaContexts[MediaContextCapacity];
static unsigned mediaContextCount, nextMediaContext;
static uint64_t mediaContextCaptures;

enum { MediaOutputCapacity = 64 };
static struct { uint8_t bytes[32]; uint8_t length; BOOL used; } mediaOutputs[MediaOutputCapacity];
static unsigned mediaOutputCount, nextMediaOutput;
static uint64_t mediaOutputCaptures;

enum { MediaRecordCapacity = 64 };
static struct { uint8_t file[20], value[36]; BOOL used; } mediaRecords[MediaRecordCapacity];
static unsigned mediaRecordCount, nextMediaRecord;
static uint64_t mediaRecordCaptures;

static BOOL readBytes(uintptr_t address, void *out, size_t size) {
    vm_size_t read = 0;
    return address && address <= UINTPTR_MAX - size &&
           vm_read_overwrite(mach_task_self(), address, size, (vm_address_t)out, &read) == KERN_SUCCESS
           && read == size;
}

void SAPObserveCacheStorageKey(const uint64_t *registers, uintptr_t image) {
    if (!registers || !image) return;
    const SAPExportTarget *target = SAPExportTargetForImage(image);
    if (!target) return;
    uintptr_t caller = registers[30];

    // 24 字节媒体密钥：调用者是已验证的媒体上下文那一条。
    if (registers[2] == 24 && caller >= image && caller - image == target->mediaContextOffset) {
        uint8_t key[24];
        if (!readBytes(registers[1], key, sizeof(key))) {
            memset(key, 0, sizeof(key));
            os_unfair_lock_lock(&storageLock);
            readFailures++;
            os_unfair_lock_unlock(&storageLock);
            return;
        }
        os_unfair_lock_lock(&storageLock);
        BOOL duplicate = NO;
        for (unsigned i = 0; i < mediaKey24Count; i++)
            if (mediaKeys24[i].used && !memcmp(mediaKeys24[i].key, key, 24)) { duplicate = YES; break; }
        if (!duplicate) {
            unsigned slot = nextMediaKey24++ % MediaKey24Capacity;
            memcpy(mediaKeys24[slot].key, key, 24);
            memset(mediaKeys24[slot].context, 0, 64);
            mediaKeys24[slot].contextLength = 0;
            mediaKeys24[slot].used = YES;
            if (mediaKey24Count < MediaKey24Capacity) mediaKey24Count++;
            mediaKey24Captures++;
        }
        os_unfair_lock_unlock(&storageLock);
        memset(key, 0, sizeof(key));
        return;
    }

    // 16 字节缓存存储密钥：只有那两个已验证的返回地址算数。
    if (registers[2] != 16) return;
    if (caller < image ||
        (caller - image != target->storageOwnerReturnA && caller - image != target->storageOwnerReturnB))
        return;
    uint8_t code[256];
    if (target->storageOwnerCodeSize > sizeof(code) ||
        !readBytes(image + target->storageOwnerOffset, code, target->storageOwnerCodeSize) ||
        memcmp(code, target->storageOwnerCode, target->storageOwnerCodeSize)) {
        os_unfair_lock_lock(&storageLock);
        guardFailures++;
        os_unfair_lock_unlock(&storageLock);
        return;
    }
    // 两处调用都把同一个 20 字节 SHA1 缓冲区交给 16 字节 AES setter。
    uint8_t source[20] = {0}, material[21] = {1}, namespaceBytes[20], identifier[20];
    if (!readBytes(registers[1], source, sizeof(source))) {
        memset(source, 0, sizeof(source));
        os_unfair_lock_lock(&storageLock);
        readFailures++;
        os_unfair_lock_unlock(&storageLock);
        return;
    }
    // 命名空间 = SHA1(0x01 ‖ 源)；缓存 ID 前缀 = SHA1(命名空间)。
    memcpy(material + 1, source, 20);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_SHA1(material, sizeof(material), namespaceBytes);
    CC_SHA1(namespaceBytes, sizeof(namespaceBytes), identifier);
#pragma clang diagnostic pop
    os_unfair_lock_lock(&storageLock);
    unsigned slot = StorageKeyCapacity;
    for (unsigned i = 0; i < storageCount; i++)
        if (!memcmp(storageKeys[i].namespaceID, identifier, 20)) { slot = i; break; }
    if (slot == StorageKeyCapacity) {
        slot = nextStorage++ % StorageKeyCapacity;
        if (storageCount < StorageKeyCapacity) storageCount++;
    }
    memcpy(storageKeys[slot].namespaceID, identifier, 20);
    memcpy(storageKeys[slot].key, source, 16);
    captures++;
    os_unfair_lock_unlock(&storageLock);
    memset(source, 0, sizeof(source));
    memset(material, 0, sizeof(material));
    memset(namespaceBytes, 0, sizeof(namespaceBytes));
    memset(identifier, 0, sizeof(identifier));
}

BOOL SAPCopyCacheStorageKey(NSString *identifier, uint8_t output[16]) {
    if (![identifier isKindOfClass:NSString.class] || identifier.length != 40 || !output) return NO;
    uint8_t bytes[20];
    for (unsigned i = 0; i < 20; i++) {
        unsigned value = 0;
        for (unsigned j = 0; j < 2; j++) {
            unichar c = [identifier characterAtIndex:i * 2 + j];
            if (c >= '0' && c <= '9') value = value * 16 + c - '0';
            else if (c >= 'a' && c <= 'f') value = value * 16 + c - 'a' + 10;
            else return NO;
        }
        bytes[i] = (uint8_t)value;
    }
    BOOL found = NO;
    os_unfair_lock_lock(&storageLock);
    for (unsigned i = 0; i < storageCount; i++)
        if (!memcmp(storageKeys[i].namespaceID, bytes, 20)) {
            memcpy(output, storageKeys[i].key, 16);
            found = YES;
            break;
        }
    os_unfair_lock_unlock(&storageLock);
    return found;
}

// 读一个 NSString 的字节。小字符串的字节内联在对象里（flags 低 7 位是长度），
// 长字符串走指针 —— 这两种布局都要认，否则短的上下文读不到。
static void readStringContext(uintptr_t object, uint8_t context[64], uint8_t *length) {
    *length = 0;
    memset(context, 0, 64);
    if (!object) return;
    uint8_t flags = 0;
    if (!readBytes(object + 0x17, &flags, 1)) return;
    uintptr_t data = object;
    uint64_t size = (uint64_t)(flags & 0x7f);
    if (flags & 0x80) {
        uint64_t longSize = 0;
        uintptr_t longData = 0;
        if (!readBytes(object + 8, &longSize, 8) || !readBytes(object, &longData, 8)) return;
        size = longSize;
        data = longData;
    }
    if (size > 64) size = 64;
    if (size && readBytes(data, context, (size_t)size)) *length = (uint8_t)size;
}

void SAPObserveMediaContext(const uint64_t *registers, uintptr_t image) {
    if (!registers || !image) return;
    uint8_t context[64], length = 0;
    readStringContext((uintptr_t)registers[21], context, &length);
    if (!length) return;
    os_unfair_lock_lock(&storageLock);
    BOOL duplicate = NO;
    for (unsigned i = 0; i < mediaContextCount; i++)
        if (mediaContexts[i].used && mediaContexts[i].length == length &&
            !memcmp(mediaContexts[i].context, context, length)) { duplicate = YES; break; }
    if (!duplicate) {
        unsigned slot = nextMediaContext++ % MediaContextCapacity;
        memcpy(mediaContexts[slot].context, context, 64);
        mediaContexts[slot].length = length;
        mediaContexts[slot].used = YES;
        if (mediaContextCount < MediaContextCapacity) mediaContextCount++;
        mediaContextCaptures++;
    }
    os_unfair_lock_unlock(&storageLock);
    memset(context, 0, sizeof(context));
}

NSUInteger SAPCopyRecentMediaContexts(uint8_t *contexts, uint8_t *lengths, size_t maximum) {
    if (!contexts || !lengths || !maximum) return 0;
    NSUInteger written = 0;
    os_unfair_lock_lock(&storageLock);
    NSUInteger available = mediaContextCount < MediaContextCapacity ? mediaContextCount : MediaContextCapacity;
    for (NSUInteger i = 0; i < available && written < maximum; i++) {
        unsigned slot = (nextMediaContext + MediaContextCapacity - 1 - i) % MediaContextCapacity;
        if (!mediaContexts[slot].used) continue;
        memcpy(contexts + written * 64, mediaContexts[slot].context, 64);
        lengths[written] = mediaContexts[slot].length;
        written++;
    }
    os_unfair_lock_unlock(&storageLock);
    return written;
}

void SAPObserveMediaOutput(uintptr_t output) {
    if (!output) return;
    uint8_t bytes[32];
    if (!readBytes(output, bytes, sizeof(bytes))) return;
    os_unfair_lock_lock(&storageLock);
    BOOL duplicate = NO;
    for (unsigned i = 0; i < mediaOutputCount; i++)
        if (mediaOutputs[i].used && !memcmp(mediaOutputs[i].bytes, bytes, 32)) { duplicate = YES; break; }
    if (!duplicate) {
        unsigned slot = nextMediaOutput++ % MediaOutputCapacity;
        memcpy(mediaOutputs[slot].bytes, bytes, 32);
        mediaOutputs[slot].length = 32;
        mediaOutputs[slot].used = YES;
        if (mediaOutputCount < MediaOutputCapacity) mediaOutputCount++;
        mediaOutputCaptures++;
    }
    os_unfair_lock_unlock(&storageLock);
    memset(bytes, 0, sizeof(bytes));
}

void SAPObserveMediaRecord(const uint64_t *registers, uintptr_t image) {
    if (!registers || !image) return;
    uintptr_t vector = (uintptr_t)registers[21];
    uintptr_t fileID = (uintptr_t)registers[20];
    uint64_t offset = registers[22];
    uintptr_t begin = 0;
    if (!vector || !fileID || offset > 0x100000) return;
    if (!readBytes(vector, &begin, sizeof(begin)) || !begin) return;
    uint8_t file[20], value[36];
    if (!readBytes(fileID, file, sizeof(file)) ||
        !readBytes(begin + (uintptr_t)offset, value, sizeof(value)))
        return;
    os_unfair_lock_lock(&storageLock);
    unsigned slot = MediaRecordCapacity;
    for (unsigned i = 0; i < mediaRecordCount; i++)
        if (mediaRecords[i].used && !memcmp(mediaRecords[i].file, file, 20) &&
            !memcmp(mediaRecords[i].value, value, 36)) { slot = i; break; }
    BOOL added = NO;
    if (slot == MediaRecordCapacity) {
        slot = nextMediaRecord++ % MediaRecordCapacity;
        if (mediaRecordCount < MediaRecordCapacity) mediaRecordCount++;
        added = YES;
    }
    memcpy(mediaRecords[slot].file, file, 20);
    memcpy(mediaRecords[slot].value, value, 36);
    mediaRecords[slot].used = YES;
    if (added) mediaRecordCaptures++;
    os_unfair_lock_unlock(&storageLock);
    memset(file, 0, sizeof(file));
    memset(value, 0, sizeof(value));
}

NSUInteger SAPCopyRecentMediaRecords(uint8_t *records, size_t maximum) {
    if (!records || !maximum) return 0;
    NSUInteger written = 0;
    os_unfair_lock_lock(&storageLock);
    NSUInteger available = mediaRecordCount < MediaRecordCapacity ? mediaRecordCount : MediaRecordCapacity;
    for (NSUInteger i = 0; i < available && written < maximum; i++) {
        unsigned slot = (nextMediaRecord + MediaRecordCapacity - 1 - i) % MediaRecordCapacity;
        if (!mediaRecords[slot].used) continue;
        memcpy(records + written * 56, mediaRecords[slot].file, 20);
        memcpy(records + written * 56 + 20, mediaRecords[slot].value, 36);
        written++;
    }
    os_unfair_lock_unlock(&storageLock);
    return written;
}

NSUInteger SAPCopyRecentMediaOutputs(uint8_t *outputs, uint8_t *lengths, size_t maximum) {
    if (!outputs || !lengths || !maximum) return 0;
    NSUInteger written = 0;
    os_unfair_lock_lock(&storageLock);
    NSUInteger available = mediaOutputCount < MediaOutputCapacity ? mediaOutputCount : MediaOutputCapacity;
    for (NSUInteger i = 0; i < available && written < maximum; i++) {
        unsigned slot = (nextMediaOutput + MediaOutputCapacity - 1 - i) % MediaOutputCapacity;
        if (!mediaOutputs[slot].used) continue;
        memcpy(outputs + written * 32, mediaOutputs[slot].bytes, 32);
        lengths[written] = mediaOutputs[slot].length;
        written++;
    }
    os_unfair_lock_unlock(&storageLock);
    return written;
}

NSUInteger SAPMediaKey24Count(void) {
    os_unfair_lock_lock(&storageLock);
    NSUInteger count = mediaKey24Count;
    os_unfair_lock_unlock(&storageLock);
    return count;
}

NSUInteger SAPCopyRecentMediaKeys24(uint8_t *keys, uint8_t *contexts, uint8_t *contextLengths,
                                    size_t maximum) {
    if (!keys || !contexts || !contextLengths || !maximum) return 0;
    NSUInteger written = 0;
    os_unfair_lock_lock(&storageLock);
    NSUInteger available = mediaKey24Count < MediaKey24Capacity ? mediaKey24Count : MediaKey24Capacity;
    for (NSUInteger i = 0; i < available && written < maximum; i++) {
        unsigned slot = (nextMediaKey24 + MediaKey24Capacity - 1 - i) % MediaKey24Capacity;
        if (!mediaKeys24[slot].used) continue;
        memcpy(keys + written * 24, mediaKeys24[slot].key, 24);
        memcpy(contexts + written * 64, mediaKeys24[slot].context, 64);
        contextLengths[written] = mediaKeys24[slot].contextLength;
        written++;
    }
    os_unfair_lock_unlock(&storageLock);
    return written;
}

BOOL SAPCopyMediaKey24(NSUInteger index, uint8_t output[24]) {
    if (!output) return NO;
    BOOL found = NO;
    os_unfair_lock_lock(&storageLock);
    if (index < mediaKey24Count && mediaKeys24[index].used) {
        memcpy(output, mediaKeys24[index].key, 24);
        found = YES;
    }
    os_unfair_lock_unlock(&storageLock);
    return found;
}

NSDictionary *SAPCacheStorageKeyReport(void) {
    os_unfair_lock_lock(&storageLock);
    NSDictionary *result = @{@"contexts": @(storageCount),
                             @"captures": @(captures),
                             @"read_failures": @(readFailures),
                             @"guard_failures": @(guardFailures),
                             @"capacity": @(StorageKeyCapacity),
                             @"media_keys_24": @(mediaKey24Count),
                             @"media_key_24_captures": @(mediaKey24Captures),
                             @"media_contexts": @(mediaContextCount),
                             @"media_context_captures": @(mediaContextCaptures),
                             @"media_outputs": @(mediaOutputCount),
                             @"media_output_captures": @(mediaOutputCaptures),
                             @"media_records": @(mediaRecordCount),
                             @"media_record_captures": @(mediaRecordCaptures),
                             @"persistent_storage": @NO,
                             @"key_material_logged": @NO};
    os_unfair_lock_unlock(&storageLock);
    return result;
}
