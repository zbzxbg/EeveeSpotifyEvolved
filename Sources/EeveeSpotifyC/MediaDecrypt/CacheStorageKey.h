#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>

// 解密要用到的各类密钥材料，全部只留进程内存。
//
// 为什么有这么多来源：Spotify 的音频解密密钥在不同路径上以不同形态出现 ——
// 缓存存储用 16 字节 AES 密钥，媒体层用 24 字节密钥，还有 28 字节不透明记录
// 和密钥存储派生的 32 字节结果。没有公开文档说哪一种配哪一个文件，所以把
// 能确认来源的都留下来，解密时按有界顺序去试。

// 缓存所有者初始化里的 16 字节存储密钥。
void SAPObserveCacheStorageKey(const uint64_t *registers, uintptr_t image);
BOOL SAPCopyCacheStorageKey(NSString *namespaceIdentifier, uint8_t output[16]);

// 24 字节媒体 AES 密钥，来自被验证过的 setter 调用者。
NSUInteger SAPMediaKey24Count(void);
BOOL SAPCopyMediaKey24(NSUInteger index, uint8_t output[24]);
NSUInteger SAPCopyRecentMediaKeys24(uint8_t *keys, uint8_t *contexts, uint8_t *contextLengths, size_t maximum);

// 24 字节密钥 setter 之后紧跟的那个上下文字符串，用来推 native IV。
void SAPObserveMediaContext(const uint64_t *registers, uintptr_t image);
NSUInteger SAPCopyRecentMediaContexts(uint8_t *contexts, uint8_t *lengths, size_t maximum);

// 密钥存储派生出的 32 字节结果，前 16 字节是 IV 候选。
void SAPObserveMediaOutput(uintptr_t output);
NSUInteger SAPCopyRecentMediaOutputs(uint8_t *outputs, uint8_t *lengths, size_t maximum);

// 密钥 setter 末尾追加的 36 字节 native 记录。编码未经证实，
// 不要把它前几字节当成媒体 IV —— 整体保留，解密时按有界解释去试。
void SAPObserveMediaRecord(const uint64_t *registers, uintptr_t image);
NSUInteger SAPCopyRecentMediaRecords(uint8_t *records, size_t maximum);

NSDictionary *SAPCacheStorageKeyReport(void);
