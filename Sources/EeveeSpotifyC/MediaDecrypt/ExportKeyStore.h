#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>
#include "ExportRegisterFrame.h"

// 进程内的密钥暂存。密钥只在内存里，不落盘、不进 Keychain、不写日志。
//
// 为什么不做持久化：这些密钥只在「刚播过这首歌」的这个进程里有用，
// 一旦写进磁盘就变成一份可被别的东西取用的长期材料，而功能本身并不需要它。
// 进程退出后重新播放会重新捕获，代价只是多等一次播放。

void SAPExportObserveUnsealedMediaKey(const SAPExportRegisterFrame *frame, uintptr_t imageBase);
void SAPExportObserveMediaKeyBlob(const uint64_t *registers, uintptr_t imageBase);
void SAPExportObserveStreamSuccess(const uint64_t *registers, uintptr_t imageBase);

// 取某个 file ID 的 16 字节密钥；没有则返回 NO。
BOOL SAPExportKeyStoreCopyKey(NSData *fileID, uint8_t key[16]);

// 取某个 file ID 的 28 字节 native 记录（不透明值，按有界解释去试）。
BOOL SAPExportKeyStoreCopyBlob(NSData *fileID, uint8_t blob[28]);

// 这条密钥是不是来自解封函数（而不是成功回调携带的保护态）。
BOOL SAPExportKeyStoreIsUnsealed(NSData *fileID);

// 目前持有密钥的全部 file ID。用来回答「抓到的密钥挂在哪个资源上」——
// 缓存映射与密钥观察看到的是两套标识，对不上时这个列表是唯一能定位的依据。
NSArray<NSData *> *SAPExportKeyStoreFileIDs(void);

NSDictionary *SAPExportKeyStoreReport(void);
