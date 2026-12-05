#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>

// 把「Spotify 的 file ID」映射到「磁盘上缓存文件的 ID」。
//
// 为什么需要这一层：播放时 Spotify 用 file ID 标识一个音频资源，而缓存文件
// 在磁盘上按 cache ID 命名，两者之间是 SHA1 算出来的，算法没有符号可查。
// 唯一可靠的办法是在它自己算的时候把结果抄下来 —— 也就是在缓存键的构造
// 点挂一个观察者，从寄存器现场里读出 file ID，再读它接下来要用的缓冲区。
//
// 只读：观察者不改任何 native 状态，也不碰磁盘。

// 由 UUID 校验过的 trampoline 在缓存键构造点调用。
// registers[0] 是存储所有者，registers[1] 是它的描述符。
void SAPNativeCacheObserve(const uint64_t *registers, uintptr_t imageBase);

// 某个 file ID 已知的全部缓存候选（cache ID、命名空间、描述符种类与序号）。
NSArray<NSDictionary *> *SAPNativeCacheCandidates(NSData *fileID);

// 进程里目前见过的全部 file ID。探测要「不指定哪首歌」地扫一遍时用这个 ——
// 拿不到当前曲目的 file ID 时，它是唯一能工作的入口。
NSArray<NSData *> *SAPNativeCacheKnownFileIDs(void);

NSDictionary *SAPNativeCacheMapReport(void);
