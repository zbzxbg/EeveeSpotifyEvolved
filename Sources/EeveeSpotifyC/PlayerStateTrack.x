// 当前曲目：从 `SPTPlayerState` 那一拍 `-position` 里顺手读出来。
//
// 为什么要这一层：9.2.6 的 `NowPlayingPlatformSwiftServiceImplementation` 不提供
// `provideStatefulPlayer*`，`statefulPlayer` 因此恒为 nil；而歌词取词要「当前曲目的标题/歌手」。
// `SPTPlayerState` 仍响应 `-track`，只是没人问它 —— 播放页每帧都问 `-position`，
// 就借那一拍替它问一次。钩子写在 C 侧是因为 `[self track]` 在 ObjC 里天然对 nil 安全，
// Swift 侧那条路要么依赖协议一致性、要么过 `perform` 的空指针边界。
%config(generator=internal);

#import <Foundation/Foundation.h>
#import "PlayerStateTrack.h"

// 只声明这两个读写点；`SPTPlayerState` 的其它方法不在这里。
@interface SPTPlayerState : NSObject
- (double)position;
- (id)track;
@end

static id sg_track;

id EeveePlayerStateTrackCurrent(void) {
    return sg_track;
}

%group EeveePlayerStateTrack
%hook SPTPlayerState
- (double)position {
    double value = %orig;
    id track = [self track];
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
    if (![cls instancesRespondToSelector:@selector(position)]) {
        return NO;
    }
    if (![cls instancesRespondToSelector:@selector(track)]) {
        return NO;
    }
    %init(EeveePlayerStateTrack);
    return YES;
}
