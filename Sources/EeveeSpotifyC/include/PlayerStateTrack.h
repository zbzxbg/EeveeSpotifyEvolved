#import <Foundation/Foundation.h>

// 当前曲目 + 播放位置的第三条来源：9.2.6 上 `SPTPlayerState` 仍响应 `-position`，
// 播放页每帧都问它，借那一拍缓存位置与曲目，供 Swift 侧读取。
//
// 装了返回 YES；类或 -position 不在返回 NO。
BOOL EeveePlayerStateTrackInstall(void);

// 最近一次记下的曲目，没有就是 nil。主线程与音频线程都会调，只做一次指针读。
id _Nullable EeveePlayerStateTrackCurrent(void);

// 最近一次记下的播放位置（秒）。`EeveePlayerStatePositionAvailable()` 为 NO 时值无意义。
double EeveePlayerStatePositionCurrent(void);

// 是否已经收到过至少一次 -position 回调（钩子安装后第一帧前为 NO）。
BOOL EeveePlayerStatePositionAvailable(void);
