#import "ExportKeyStore.h"
#import "ExportRegisterFrame.h"
#import "ExportTargets.h"
#import <mach/mach.h>
#import <os/lock.h>
#include <stdatomic.h>
#include <string.h>

// 这个观察者不建文件、不建队列、不发网络请求、不起定时器。它只把密钥
// 复制进一块有界的进程内存，供后续解密查询。

static os_unfair_lock keyLock = OS_UNFAIR_LOCK_INIT;

// 16 字节逐文件密钥。`unsealed` 标记来源：解封函数给出的是真正可用的那份，
// 后来的成功回调携带的是保护态，不能覆盖它。
static struct { uint8_t file[20], key[16]; BOOL used, unsealed; } keys[1024];

// native 的 28 字节媒体密钥记录是不透明值。保留原样，解密时按有界解释去试，
// 而不是断言一种已知布局。
static struct { uint8_t file[20], blob[28]; BOOL used; } keyBlobs[256];

static unsigned nextKey, nextKeyBlob;
static atomic_uint_fast64_t storedKeyCallbacks, streamKeys, keyBlobCaptures,
                            unsealedKeyCaptures, unsealedScopeRejections;
// 解封观察点内部的失败分步计数。全为零说明这条观察点根本没被调用；
// 只有某一项非零就精确定位到是哪个判据把它挡住了。
static atomic_uint_fast64_t unsealCalls, unsealGuardFailures, unsealFrameFailures,
                            unsealCallerMismatch, unsealReadFailures;

static BOOL readMemory(uintptr_t pointer, void *out, size_t count) {
    vm_size_t copied = 0;
    return pointer && vm_read_overwrite(mach_task_self(), pointer, count,
                                        (vm_address_t)out, &copied) == KERN_SUCCESS
           && copied == count;
}

static void storeKeyWithOrigin(const uint8_t file[20], const uint8_t key[16], BOOL unsealed) {
    os_unfair_lock_lock(&keyLock);
    unsigned slot = 1024;
    for (unsigned i = 0; i < 1024; i++)
        if (keys[i].used && !memcmp(keys[i].file, file, 20)) { slot = i; break; }
    // 解封结果不能被保护态覆盖 —— 后者是同一把密钥的加密表示，拿去解密必然失败。
    if (slot != 1024 && keys[slot].unsealed && !unsealed) {
        os_unfair_lock_unlock(&keyLock);
        return;
    }
    if (slot == 1024) slot = nextKey++ % 1024;
    memcpy(keys[slot].file, file, 20);
    memcpy(keys[slot].key, key, 16);
    keys[slot].used = YES;
    keys[slot].unsealed = unsealed;
    os_unfair_lock_unlock(&keyLock);
    atomic_fetch_add(&storedKeyCallbacks, 1);
}

void SAPExportObserveUnsealedMediaKey(const SAPExportRegisterFrame *frame, uintptr_t imageBase) {
    if (!frame || !imageBase) return;
    atomic_fetch_add(&unsealCalls, 1);
    const SAPExportTarget *target = SAPExportTargetForImage(imageBase);
    if (!target) {
        atomic_fetch_add(&unsealGuardFailures, 1);
        return;
    }
    // 两段指纹：解封函数自身，以及调用它的那条 native 密钥存储调用。
    // 后者是唯一能证明「x20 里确实是这个 file ID」的依据。
    uint8_t code[256];
    if (target->unsealCodeSize > sizeof(code) ||
        target->unsealCallerCodeSize > sizeof(code) ||
        !readMemory(imageBase + target->unsealCodeOffset, code, target->unsealCodeSize) ||
        memcmp(code, target->unsealCode, target->unsealCodeSize) ||
        !readMemory(imageBase + target->unsealCallerOffset, code, target->unsealCallerCodeSize) ||
        memcmp(code, target->unsealCallerCode, target->unsealCallerCodeSize)) {
        atomic_fetch_add(&unsealGuardFailures, 1);
        return;
    }

    // 解封函数把调用者的 x20 存在 [fp-16]、返回地址存在 [fp+8]。
    // 只有那一处 native 密钥存储调用的返回地址是我们验证过的值，
    // 也只有它的 x20 是已证实的 file ID。
    uintptr_t framePointer = (uintptr_t)frame->x[29], caller = 0, fileAddress = 0;
    uint8_t file[20] = {0}, key[16] = {0};
    if (framePointer < 16 || framePointer > UINTPTR_MAX - 8) {
        atomic_fetch_add(&unsealFrameFailures, 1);
        return;
    }
    if (!readMemory(framePointer + 8, &caller, 8)) {
        atomic_fetch_add(&unsealReadFailures, 1);
        return;
    }
    if (caller != imageBase + target->unsealCallerReturnOffset) {
        // 这一项非零最值得注意：解封点确实被调用了，但调用者不是我们验证过的那条
        // native 密钥存储，所以拿不到可信的 file ID。
        atomic_fetch_add(&unsealCallerMismatch, 1);
        return;
    }
    if (!readMemory(framePointer - 16, &fileAddress, 8) || !readMemory(fileAddress, file, sizeof(file))) {
        atomic_fetch_add(&unsealReadFailures, 1);
        return;
    }
    // 解封结果在 q0（返回的 16 字节向量）里，就在密钥存储记录加密之前。
    memcpy(key, frame->q[0], sizeof(key));
    storeKeyWithOrigin(file, key, YES);
    atomic_fetch_add(&unsealedKeyCaptures, 1);
    memset(key, 0, sizeof(key));
}

void SAPExportObserveStreamSuccess(const uint64_t *registers, uintptr_t imageBase) {
    const SAPExportTarget *target = SAPExportTargetForImage(imageBase);
    uint8_t body[64];
    if (!target ||
        target->layoutCode2Size > sizeof(body) ||
        target->layoutCode3Size > sizeof(body) ||
        !readMemory(imageBase + target->layoutOffset2, body, target->layoutCode2Size) ||
        memcmp(body, target->layoutCode2, target->layoutCode2Size) ||
        !readMemory(imageBase + target->layoutOffset3, body, target->layoutCode3Size) ||
        memcmp(body, target->layoutCode3, target->layoutCode3Size))
        return;
    uintptr_t capture = 0;
    uint8_t file[20], key[16];
    if (!registers || !readMemory(registers[0], &capture, 8) ||
        !readMemory(capture + 8, file, 20) || !readMemory(registers[1], key, 16))
        return;
    storeKeyWithOrigin(file, key, NO);
    atomic_fetch_add(&streamKeys, 1);
    memset(key, 0, sizeof(key));
}

// 在 native 缓存密钥 setter 的入口调用，参数是（cipher 对象, file ID, 密钥材料）。
// 只复制那个不透明的 28 字节值，不调用也不改动 native 代码。
void SAPExportObserveMediaKeyBlob(const uint64_t *registers, uintptr_t imageBase) {
    if (!registers || !imageBase) return;
    uint8_t file[20], blob[28];
    if (!readMemory(registers[1], file, sizeof(file)) || !readMemory(registers[2], blob, sizeof(blob)))
        return;
    os_unfair_lock_lock(&keyLock);
    unsigned slot = 256;
    for (unsigned i = 0; i < 256; i++)
        if (keyBlobs[i].used && !memcmp(keyBlobs[i].file, file, 20)) { slot = i; break; }
    if (slot == 256) slot = nextKeyBlob++ % 256;
    memcpy(keyBlobs[slot].file, file, 20);
    memcpy(keyBlobs[slot].blob, blob, 28);
    keyBlobs[slot].used = YES;
    os_unfair_lock_unlock(&keyLock);
    atomic_fetch_add(&keyBlobCaptures, 1);
    memset(blob, 0, sizeof(blob));
}

BOOL SAPExportKeyStoreCopyBlob(NSData *file, uint8_t blob[28]) {
    if (![file isKindOfClass:NSData.class] || file.length != 20 || !blob) return NO;
    BOOL found = NO;
    os_unfair_lock_lock(&keyLock);
    for (unsigned i = 0; i < 256; i++)
        if (keyBlobs[i].used && !memcmp(keyBlobs[i].file, file.bytes, 20)) {
            memcpy(blob, keyBlobs[i].blob, 28);
            found = YES;
            break;
        }
    os_unfair_lock_unlock(&keyLock);
    return found;
}

BOOL SAPExportKeyStoreCopyKey(NSData *file, uint8_t key[16]) {
    if (![file isKindOfClass:NSData.class] || file.length != 20 || !key) return NO;
    BOOL found = NO;
    os_unfair_lock_lock(&keyLock);
    for (unsigned i = 0; i < 1024; i++)
        if (keys[i].used && !memcmp(keys[i].file, file.bytes, 20)) {
            memcpy(key, keys[i].key, 16);
            found = YES;
            break;
        }
    os_unfair_lock_unlock(&keyLock);
    return found;
}

BOOL SAPExportKeyStoreIsUnsealed(NSData *file) {
    if (![file isKindOfClass:NSData.class] || file.length != 20) return NO;
    BOOL unsealed = NO;
    os_unfair_lock_lock(&keyLock);
    for (unsigned i = 0; i < 1024; i++)
        if (keys[i].used && !memcmp(keys[i].file, file.bytes, 20)) {
            unsealed = keys[i].unsealed;
            break;
        }
    os_unfair_lock_unlock(&keyLock);
    return unsealed;
}

NSArray<NSData *> *SAPExportKeyStoreFileIDs(void) {
    NSMutableArray<NSData *> *result = [NSMutableArray array];
    NSMutableSet<NSData *> *seen = [NSMutableSet set];
    os_unfair_lock_lock(&keyLock);
    // 两张表都要看：16 字节密钥在 `keys`，28 字节记录在 `keyBlobs`。只遍历
    // 前者会漏掉「只有记录、没有 16 字节密钥」的文件 —— 那种文件在探测里
    // 会被当成没有密钥，而它其实是有的，只是形态不同。
    for (unsigned i = 0; i < 1024; i++) {
        if (!keys[i].used) continue;
        NSData *file = [NSData dataWithBytes:keys[i].file length:20];
        if ([seen containsObject:file]) continue;
        [seen addObject:file];
        [result addObject:file];
    }
    for (unsigned i = 0; i < 256; i++) {
        if (!keyBlobs[i].used) continue;
        NSData *file = [NSData dataWithBytes:keyBlobs[i].file length:20];
        if ([seen containsObject:file]) continue;
        [seen addObject:file];
        [result addObject:file];
    }
    os_unfair_lock_unlock(&keyLock);
    return result;
}

NSDictionary *SAPExportKeyStoreReport(void) {
    return @{@"key_callbacks_stored": @(atomic_load(&storedKeyCallbacks)),
             @"stream_key_callbacks_stored": @(atomic_load(&streamKeys)),
             @"media_key_blobs_stored": @(atomic_load(&keyBlobCaptures)),
             @"native_unsealed_keys_observed": @(atomic_load(&unsealedKeyCaptures)),
             @"native_unsealed_scope_rejections": @(atomic_load(&unsealedScopeRejections)),
             @"unseal_calls": @(atomic_load(&unsealCalls)),
             @"unseal_guard_failures": @(atomic_load(&unsealGuardFailures)),
             @"unseal_frame_failures": @(atomic_load(&unsealFrameFailures)),
             @"unseal_caller_mismatch": @(atomic_load(&unsealCallerMismatch)),
             @"unseal_read_failures": @(atomic_load(&unsealReadFailures)),
             @"persistent_storage": @NO};
}
