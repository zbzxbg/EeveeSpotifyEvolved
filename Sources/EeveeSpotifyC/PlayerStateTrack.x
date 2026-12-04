// 当前曲目 + 播放位置：从 `SPTPlayerState` 那几拍里顺手读出来。
//
// 为什么要这一层：9.2.6 的 `NowPlayingPlatformSwiftServiceImplementation` 不提供
// `provideStatefulPlayer*`，工厂那条路断了，歌词取词要「当前曲目的标题/歌手」。
//
// ⚠️ 之前这里写着「9.2.6 实测 `-track` 已不在」—— **那是错的**。对着 9.2.6 的
// `__objc_classlist` 逐字核过：`SPTPlayerState` 仍然同时有
// `-position`（`d16@0:8`）与 `-track`（`@16@0:8`），实例变量 `_track` 的类型就是
// `@"SPTPlayerTrack"`。所以 `-track` 也挂上，别只指望 `-position` 那一拍
// （9.2.6 的播放页可能压根不问 `-position`，位置由本地时钟推）。
//
// 两条都只是**兜底**：主来源是 `StatefulPlayerInstanceHook` 抓到的活播放器实例。
%config(generator=internal);

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import "PlayerStateTrack.h"

// 只声明我们要用的选择器；其它方法不在这里。
@interface SPTPlayerState : NSObject
- (double)position;
- (id)track;
@end

static id     sg_track;
static double sg_position;
static BOOL   sg_positionSeen;

id     EeveePlayerStateTrackCurrent(void)      { return sg_track; }
double EeveePlayerStatePositionCurrent(void)   { return sg_position; }
BOOL   EeveePlayerStatePositionAvailable(void) { return sg_positionSeen; }

%group EeveePlayerStateTrack
%hook SPTPlayerState
- (double)position {
    double value = %orig;

    // ① 位置：每帧更新，供 Swift 侧 WordByWordPositionResolver 读取。
    sg_position     = value;
    sg_positionSeen = YES;

    // ② 曲目：`-track` 仍在（见文件头），顺手记一次；`-currentTrack` 只是保险。
    //
    // 走 `objc_msgSend` 而不是 `performSelector:`：选择器是变量，后者会让 ARC
    // 无从判断返回值所有权，`-Warc-performSelector-leaks` 在 `-Werror` 下直接失败。
    SEL trackSel        = @selector(track);
    SEL currentTrackSel = @selector(currentTrack);
    id track = nil;
    if ([self respondsToSelector:trackSel]) {
        track = ((id (*)(id, SEL))objc_msgSend)(self, trackSel);
    } else if ([self respondsToSelector:currentTrackSel]) {
        track = ((id (*)(id, SEL))objc_msgSend)(self, currentTrackSel);
    }
    if (track && track != sg_track) {
        sg_track = track;
    }

    return value;
}

// `-track` 被谁问到就记谁：播放页 / 歌词客户端都会问，比 `-position` 更容易撞上。
- (id)track {
    id track = %orig;
    if (track && track != sg_track) {
        sg_track = track;
    }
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
