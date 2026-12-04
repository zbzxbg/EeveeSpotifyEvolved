// 当前曲目 + 播放位置：从 `SPTPlayerState` 那一拍 `-position` 里顺手读出来。
//
// 为什么要这一层：9.2.6 的 `NowPlayingPlatformSwiftServiceImplementation` 不提供
// `provideStatefulPlayer*`，`statefulPlayer` 因此恒为 nil；而歌词取词要「当前曲目的标题/歌手」。
// `SPTPlayerState` 仍响应 `-position`，播放页每帧都问它，借那一拍：
//   ① 把 position 值缓存下来，供 WordByWordPositionResolver 用（解决按钮图标反问题）；
//   ② 若 `-track` 或 `-currentTrack` 仍响应，就顺手把曲目记下来（歌词链路用）。
//
// 9.2.6 实测 `-track` 已不在，所以安装条件**只要求 `-position`**；
// `-track` 改为在 hook 内部 `respondsToSelector:` 后再调，不再是前提条件。
%config(generator=internal);

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import "PlayerStateTrack.h"

// 只声明我们要用的选择器；其它方法不在这里。
@interface SPTPlayerState : NSObject
- (double)position;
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

    // ② 曲目：-track 在 9.2.6 已消失，退而试 -currentTrack；都没有就跳过。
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
%end
%end

BOOL EeveePlayerStateTrackInstall(void) {
    Class cls = NSClassFromString(@"SPTPlayerState");
    if (cls == Nil) {
        return NO;
    }
    // 只要 -position 存在就装：-track 已在 hook 内部按需调用，不再是前提条件。
    if (![cls instancesRespondToSelector:@selector(position)]) {
        return NO;
    }
    %init(EeveePlayerStateTrack);
    return YES;
}
