#import "ExportObservation.h"
#import "ExportRegisterFrame.h"
#import "ExportTargets.h"
#import "NativeCacheMap.h"
#import "ExportKeyStore.h"
#import "CacheStorageKey.h"
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
// `Dl_info` / `dladdr` 属于 `Darwin.POSIX.dlfcn`：不显式导入时，模块化编译会报
// "declaration of 'Dl_info' must be imported from module ... before it is required"。
#import <dlfcn.h>
#include <stdatomic.h>
#include <string.h>

// 观察层本身不做判断，只分发。每个观察函数自己带守卫（UUID、指令指纹），
// 所以某一处的二进制对不上时，只有那一个观察点失效，其余照常工作。
//
// ⚠️ 这段代码跑在 Spotify 自己的线程上 —— 可能是音频渲染线程、也可能是
// 解密 worker。三条纪律由此而来：
//
//   · dladdr() 只在**第一次**调用。它要拿 dyld 的锁并遍历所有 image，
//     在实时线程上每次观察都调一遍是自找麻烦；解析结果缓存下来。
//   · 不建 autorelease pool。实时线程上 push/pop 一个池会牵扯到该线程的
//     TLS 与运行时状态，而这些线程不是我们创建的。
//   · 不抛不接异常。@try 会引入 unwind 表与 personality 调用，而这发生在被
//     改写过的函数入口上 —— 一旦出问题，栈回溯会指到我们的 trampoline 上。
//
// 观察函数自己只用 vm_read_overwrite 读内存（失败即放弃）与原子计数，
// 不做 ObjC 分配，也不在锁里调外部代码。

static atomic_uintptr_t verifiedImage;
static atomic_uintptr_t cachedImage;
static const SAPExportTarget *activeTarget;
static atomic_uint_fast64_t cacheBoundaries, streamBoundaries, blobBoundaries, recordBoundaries,
                            dispatchCalls, unsupportedCalls;

static BOOL readBytes(uintptr_t pointer, void *out, size_t size) {
    vm_size_t copied = 0;
    return pointer && vm_read_overwrite(mach_task_self(), pointer, size,
                                        (vm_address_t)out, &copied) == KERN_SUCCESS
           && copied == size;
}

// 用 LC_UUID 选择这份二进制对应的 export 观察 profile。只在第一次命中时读一遍
// 加载命令，之后走缓存 —— 这条路径在每个边界上都会跑，不能每次都遍历。
const SAPExportTarget *SAPExportTargetForImage(uintptr_t image) {
    if (!image) return NULL;
    struct mach_header_64 header;
    if (!readBytes(image, &header, sizeof(header)) || header.magic != MH_MAGIC_64 ||
        header.ncmds > 1024 || header.sizeofcmds > 1048576)
        return NULL;
    uintptr_t cursor = image + sizeof(header), end = cursor + header.sizeofcmds;
    for (unsigned i = 0; i < header.ncmds; i++) {
        struct load_command command;
        if (cursor > end || end - cursor < sizeof(command) ||
            !readBytes(cursor, &command, sizeof(command)) ||
            command.cmdsize < sizeof(command) || command.cmdsize > end - cursor)
            return NULL;
        if (command.cmd == LC_UUID) {
            struct uuid_command value;
            if (command.cmdsize < sizeof(value) || !readBytes(cursor, &value, sizeof(value)))
                return NULL;
            for (unsigned target = 0; target < SAP_EXPORT_TARGET_COUNT; target++) {
                if (!memcmp(value.uuid, SAPExportTargets[target]->uuid, 16))
                    return SAPExportTargets[target];
            }
            return NULL;
        }
        cursor += command.cmdsize;
    }
    return NULL;
}

static BOOL supported(uintptr_t image) {
    if (image && image == atomic_load(&verifiedImage)) return YES;
    const SAPExportTarget *target = SAPExportTargetForImage(image);
    if (!target) return NO;
    activeTarget = target;
    atomic_store(&verifiedImage, image);
    return YES;
}

static void dispatchBoundary(unsigned kind, const uint64_t *registers, uintptr_t image) {
    atomic_fetch_add(&dispatchCalls, 1);
    if ((kind > 7 && kind != 10) || !registers || !supported(image)) {
        atomic_fetch_add(&unsupportedCalls, 1);
        return;
    }
    if (kind == 0) {
        atomic_fetch_add(&cacheBoundaries, 1);
        SAPNativeCacheObserve(registers, image);
    } else if (kind == 1) {
        atomic_fetch_add(&streamBoundaries, 1);
        SAPExportObserveStreamSuccess(registers, image);
    } else if (kind >= 2 && kind <= 4) {
        // kind 2 / 3 是两处缓存密文设置点，kind 4 是媒体密钥路径；
        // 三者共用同一个观察函数，由它按调用者返回地址与参数长度区分形态。
        SAPObserveCacheStorageKey(registers, image);
    } else if (kind == 5) {
        atomic_fetch_add(&blobBoundaries, 1);
        SAPExportObserveMediaKeyBlob(registers, image);
    } else if (kind == 6) {
        SAPObserveMediaContext(registers, image);
    } else if (kind == 7) {
        atomic_fetch_add(&recordBoundaries, 1);
        SAPObserveMediaRecord(registers, image);
    } else if (kind == 10) {
        SAPExportObserveUnsealedMediaKey((const SAPExportRegisterFrame *)registers, image);
    }
}

__attribute__((visibility("default")))
void SAPObserveExportBoundaryV2(unsigned kind, const SAPExportRegisterFrame *frame) {
    if (!frame) return;
    // cave 在 Spotify 的 __TEXT 里，trampoline 在 cave 内 blr 到本函数，
    // 所以这里的返回地址是 cave 的下一条指令 —— 它属于 Spotify 的 image，
    // dladdr 因此给出宿主二进制的基址。解析一次就够：整个进程里 cave 的位置
    // 不变，image 也不会重新加载。
    uintptr_t image = atomic_load(&cachedImage);
    if (!image) {
        Dl_info info = {0};
        if (!dladdr(__builtin_return_address(0), &info) || !info.dli_fbase) return;
        image = (uintptr_t)info.dli_fbase;
        atomic_store(&cachedImage, image);
    }
    dispatchBoundary(kind, frame->x, image);
}

NSDictionary *SAPExportObservationReport(void) {
    uintptr_t base = atomic_load(&verifiedImage);
    // 两个版本号都给：`spotify_version` 是 App **现在**跑的版本，`observation_profile`
    // 是观察点**按哪一份二进制**定位的。观察点只装进匹配 profile 的包，装在别的版本上时
    // 两者不同，而且那几个点根本不存在 —— 读报告的人要先能看出来这一点。
    NSString *runtimeVersion =
        [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    const SAPExportTarget *target = activeTarget ?: SAPExportTargetForImage(base);
    NSString *profile = target ? [NSString stringWithUTF8String:target->version] : @"unmatched";
    return @{@"cache_boundary_calls": @(atomic_load(&cacheBoundaries)),
             @"stream_success_boundary_calls": @(atomic_load(&streamBoundaries)),
             @"media_key_blob_boundary_calls": @(atomic_load(&blobBoundaries)),
             @"media_record_boundary_calls": @(atomic_load(&recordBoundaries)),
             @"dispatch_calls": @(atomic_load(&dispatchCalls)),
             @"unsupported_calls": @(atomic_load(&unsupportedCalls)),
             @"image_verified": @(base != 0),
             @"spotify_version": runtimeVersion ?: @"?",
             @"observation_profile": profile,
             @"counter_scope": @"process lifetime"};
}
