// 当前曲目 + 播放位置：从 `SPTPlayerState` 那几拍里顺手读出来。
//
// 为什么要这一层：9.2.6 的 `NowPlayingPlatformSwiftServiceImplementation` 不提供
// `provideStatefulPlayer*`，工厂那条路断了，歌词取词要「当前曲目的标题/歌手」。
//
// 对着 9.2.6 的 `__objc_classlist` 逐字核过：`SPTPlayerState` 同时有
// `-position`（`d16@0:8`）与 `-track`（`@16@0:8`），实例变量 `_track` 的类型就是
// `@"SPTPlayerTrack"`。`-track` 的实现只有一句 `ldr x0, [x0, #0x40]; ret`
// —— 取的是 ivar，返回值是**借来的**（+0，不入 autorelease 池）。
//
// ⚠️ 缓存这个变量必须自己上锁。`-track` 会被**不同线程**同时问：
// 主线程上 Spotify 拿新状态和旧状态做 diff（`spt_hasDifferentTrack…ThanState:`），
// 歌词取词的后台队列则会顺着 `statefulPlayer -currentTrack` 问进同一个 state。
// 两边都写同一个静态 `id` 时，`objc_storeStrong` 的「释放旧值」会在两个线程上各跑一次，
// 旧 track 被多释放一次 → 之后 `-track` 交回来的就是一块已经回收的内存，
// 再 `objc_retain` / `objc_release` 时读到野 isa 直接 SIGSEGV。
// 所以这里既不用 `static id`（ARC 的 storeStrong 不可分），也不在 hook 返回路径上
// 做任何引用计数：槽里存裸指针 + 显式 CFRetain/CFRelease，换值在锁内、释放旧值在锁外。
//
// 两条都只是**兜底**：主来源是 `StatefulPlayerInstanceHook` 抓到的活播放器实例。
%config(generator=internal);

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <os/lock.h>
#import "PlayerStateTrack.h"

// 只声明我们要用的选择器；其它方法不在这里。
@interface SPTPlayerState : NSObject
- (double)position;
- (id)track;
@end

// 下面这几个都只在 sg_lock 内读写。track 槽持有一个 +1，换值时把旧的 +1 交给局部变量，
// 出了锁再释放 —— 免得 release 触发的 dealloc 在我们持锁时跑。
static os_unfair_lock sg_lock = OS_UNFAIR_LOCK_INIT;
static void  *sg_track;          // +1；NULL 表示还没人交过 track
static double sg_position;
static double sg_lastPosition;
static BOOL   sg_positionSeen;
static CFAbsoluteTime sg_lastTrackRead;

double EeveePlayerStatePositionCurrent(void) {
    os_unfair_lock_lock(&sg_lock);
    double value = sg_position;
    os_unfair_lock_unlock(&sg_lock);
    return value;
}

BOOL EeveePlayerStatePositionAvailable(void) {
    os_unfair_lock_lock(&sg_lock);
    BOOL seen = sg_positionSeen;
    os_unfair_lock_unlock(&sg_lock);
    return seen;
}

void *EeveePlayerStateTrackCopy(void) {
    os_unfair_lock_lock(&sg_lock);
    void *track = sg_track;
    if (track) {
        CFRetain((CFTypeRef)track);
    }
    os_unfair_lock_unlock(&sg_lock);
    return track;
}

// 记一次 track。传进来的是**借来的**引用：这里只在锁内 CFRetain，不碰调用方的所有权。
static void eeveeTrackStore(void *track) {
    if (track == NULL) {
        return;
    }

    os_unfair_lock_lock(&sg_lock);
    void *previous = sg_track;
    if (track == previous) {
        os_unfair_lock_unlock(&sg_lock);
        return;
    }
    sg_track = (void *)CFRetain((CFTypeRef)track);
    os_unfair_lock_unlock(&sg_lock);

    if (previous) {
        CFRelease((CFTypeRef)previous);
    }
}

// 问一次 state 要曲目。走 `objc_msgSend` 而不是 `performSelector:`：选择器是变量，
// 后者会让 ARC 无从判断返回值所有权，`-Warc-performSelector-leaks` 在 `-Werror` 下直接失败。
//
// 返回值先落到 `__unsafe_unretained`：`-track` / `-currentTrack` 交回来的都是 +0，
// 声明成 `id` 会多出一对 retain/autorelease（`objc_claimAutoreleasedReturnValue` +
// `objc_autoreleaseReturnValue`），而 claim 的快速路径按线程 TLS 里的 handoff 值判归属，
// 拿到的是借来的 ivar 时可能空领一次 —— 那正好是多释放。这里只用不改引用计数的指针。
static void eeveeTrackReadFrom(__unsafe_unretained id state) {
    SEL trackSel = @selector(track);
    if (![state respondsToSelector:trackSel]) {
        trackSel = @selector(currentTrack);
        if (![state respondsToSelector:trackSel]) {
            return;
        }
    }

    __unsafe_unretained id track = ((id (*)(id, SEL))objc_msgSend)(state, trackSel);
    eeveeTrackStore((__bridge void *)track);
}

%group EeveePlayerStateTrack
%hook SPTPlayerState
- (double)position {
    double value = %orig;

    // 位置每帧都更新，供 Swift 侧 WordByWordPositionResolver 读取。
    //
    // 曲目**不**每帧都问：一帧一次 `respondsToSelector` + `objc_msgSend` 换来的只是同一个
    // `_track`。只在两种边界上补读一次 —— 缓存还空（没人问过 `-track`）或者位置跳回开头
    // （换歌/换 state）。`-track` 自身被 Spotify 问到时会实时更新缓存，这条路只是兜底。
    BOOL refresh = NO;
    os_unfair_lock_lock(&sg_lock);
    if (sg_track == NULL) {
        refresh = YES;
    } else if (sg_positionSeen && value + 1.0 < sg_lastPosition) {
        refresh = YES;
    }
    sg_position     = value;
    sg_lastPosition = value;
    sg_positionSeen = YES;
    if (refresh) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        // 同一秒内不重复补读：多个 state 交替被问时位置会来回跳，否则每帧都进这个分支。
        if (now - sg_lastTrackRead < 1.0) {
            refresh = NO;
        } else {
            sg_lastTrackRead = now;
        }
    }
    os_unfair_lock_unlock(&sg_lock);

    if (refresh) {
        eeveeTrackReadFrom(self);
    }

    return value;
}

// `-track` 被谁问到就记谁：播放状态 diff、歌词客户端都会问，是当前曲目的主要来源。
// 直接把借来的值原样交回去，不在这条热路径上做任何引用计数。
- (id)track {
    __unsafe_unretained id track = %orig;
    eeveeTrackStore((__bridge void *)track);
    return track;
}
%end
%end

BOOL EeveePlayerStateTrackInstall(void) {
    Class cls = NSClassFromString(@"SPTPlayerState");
    if (cls == Nil) {
        return NO;
    }
    // `-position` 与 `-track` 都在（9.2.6 已核对）；只要有一个在就装得成。
    if (![cls instancesRespondToSelector:@selector(position)] &&
        ![cls instancesRespondToSelector:@selector(track)]) {
        return NO;
    }
    %init(EeveePlayerStateTrack);
    return YES;
}
