#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>

// 对「当前正在播的这首歌」做一次缓存探测：找到缓存文件、抓密钥、试解密、
// 校验解出来的是不是合法 Vorbis。
//
// 产物只留在内存里，算完就丢 —— 不写文件、不产生可分享的东西。
// 这个类型存在的意义是**证明整条链路通**，不是提供导出能力。
//
// 返回值是一份可展示的诊断字典：找到几个候选、密钥有没有、哪一步失败。

typedef NS_ENUM(NSInteger, SAPCacheProbeStage) {
    SAPCacheProbeStageNoFile = 0,      // 没找到缓存文件
    SAPCacheProbeStageNoKey,           // 找到了文件，但没有任何可用密钥
    SAPCacheProbeStageDecryptFailed,   // 有密钥，但所有假设都解不出 Vorbis
    SAPCacheProbeStageValid,           // 解出了合法的 Vorbis 流
};

@interface SAPCacheProbeResult : NSObject
@property (nonatomic) SAPCacheProbeStage stage;
@property (nonatomic, copy) NSString *summary;
@property (nonatomic, copy) NSDictionary *details;
@end

// `fileIDs` 是 20 字节 NSData 的数组（一首曲可能有多个资源）。
// 探测本身是同步且可能较慢的（要试几十个解密假设），调用方应当放在后台队列。
@interface SAPCacheProbe : NSObject
+ (SAPCacheProbeResult *)probeFileIDs:(NSArray<NSData *> *)fileIDs expectedDurationMs:(uint64_t)durationMs;
@end
