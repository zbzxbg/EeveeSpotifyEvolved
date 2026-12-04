#import <Foundation/Foundation.h>

// 当前曲目的第三条来源：9.2.6 上 `SPTPlayerState` 仍然响应 `-track`，但播放页不再问它 ——
// 这个钩子在每一拍 `-position` 里替它问一次，把曲目记下来给 Swift 用。
//
// 装了返回 YES；类或方法不在返回 NO（那就只剩前两条来源）。
BOOL EeveePlayerStateTrackInstall(void);

// 最近一次记下的曲目，没有就是 nil。主线程与音频线程都会调，只做一次指针读。
id _Nullable EeveePlayerStateTrackCurrent(void);
