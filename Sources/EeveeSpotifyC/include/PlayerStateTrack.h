#import <Foundation/Foundation.h>

// 当前曲目 + 播放位置的第三条来源：`SPTPlayerState` 的 `-position` / `-track`。
// 两个 hook 都会把值缓存下来，供 Swift 侧读取（歌词取词、逐词进度）。
//
// 缓存是跨线程写的（主线程的播放状态 diff、歌词后台队列），内部用锁；
// 下面这些函数自己也是线程安全的。
//
// 装了返回 YES；类或两个 getter 都不在返回 NO。
BOOL EeveePlayerStateTrackInstall(void);

// 当前曲目的**一份持有引用**（+1）。没有就是 NULL。
// 调用方负责释放：C 侧用 CFRelease，Swift 侧用 `Unmanaged.takeRetainedValue()`。
// 交 +1 而不是裸指针：缓存随时会被别的线程换掉，+0 的指针拿出去就可能已经悬空。
void *EeveePlayerStateTrackCopy(void);

// 最近一次记下的播放位置（秒）。
double EeveePlayerStatePositionCurrent(void);

// 是否已经收到过至少一次 -position 回调（钩子安装后第一帧前为 NO）。
BOOL EeveePlayerStatePositionAvailable(void);
