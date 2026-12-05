import Foundation
import SwiftUI
import EeveeSpotifyC
// 探测的入口与结果对象在 `MediaDecrypt/CacheProbe.h`：那个目录不在 `EeveeSpotifyC`
// 的 umbrella（只覆盖 `include/`）里，因此单独声明了模块（见该目录的 module.modulemap）。
import EeveeSpotifyCMediaDecrypt

/// 「缓存探测」这一节的状态。
///
/// 做成单例的理由和 `KaraokeProbeModel` 一样：一次探测要试几十个解密假设，
/// 用户在等待期间会切走再回来，而任务挂在后台 —— 页面只是观察者。
///
/// 这个模型只**报告**结果，不提供任何「保存 / 分享 / 导出」入口：
/// 探测的目的是确认解密链路通，解出来的字节算完就丢。
final class CacheProbeModel: ObservableObject {

    static let shared = CacheProbeModel()

    @Published private(set) var isRunning = false
    @Published private(set) var lines: [String] = []
    @Published private(set) var succeeded = false

    private let queue = DispatchQueue(label: "com.eeveespotify.cacheprobe", qos: .userInitiated)

    /// 扫进程里见过的全部资源，而不是当前曲目。
    ///
    /// 音频资源的 file ID 不在 `SPTPlayerTrack` 上（那里只有
    /// `spt_canvasVideoFileID` 这类视频字段），它由播放/下载编排层自己维护。
    /// 探测要回答的是「这套密钥与缓存文件能不能解开」，不需要先知道是哪首歌；
    /// 结果里会给出命中的 file ID，可自行核对。
    func run() {
        guard !isRunning else { return }
        isRunning = true
        lines = ["探测中……（要试几十个解密假设，可能要几十秒）"]
        succeeded = false

        queue.async { [weak self] in
            let result = SAPCacheProbe.probeFileIDs([], expectedDurationMs: 0)
            // ObjC 头没标 nullability，Swift 把返回值导成可选；实现里总是新建一个
            // 结果对象返回，所以 nil 只可能是导入层面的，按"没结果"处理即可。
            let report = result.map { Self.render($0) } ?? ["probe returned no result"]
            DispatchQueue.main.async {
                guard let self else { return }
                self.lines = report
                self.succeeded = result?.stage == .valid
                self.isRunning = false
            }
        }
    }

    /// 把结果摊成几行可读的文本。密钥与解出的字节**一律不进日志**，
    /// 这里只报来源标签、长度与判定。
    private static func render(_ result: SAPCacheProbeResult) -> [String] {
        var lines: [String] = [result.summary ?? ""]
        // 有些阶段只写 summary、不写 details（见 CacheProbe.m 的 NoKey 分支），
        // 直接下标会解包 nil —— 空字典兜底。
        let details = result.details as? [String: Any] ?? [:]

        if let files = details["files"] { lines.append("已知资源：\(files)") }
        if let candidates = details["candidates"] { lines.append("缓存候选：\(candidates)") }
        if let opened = details["opened"] { lines.append("打开成功：\(opened)") }

        if let winner = details["winner"] as? [String: Any] {
            lines.append("密钥来源：\(winner["key_source"] as? String ?? "?")")
            lines.append("IV 来源：\(winner["iv_source"] as? String ?? "?")")
            if let bytes = winner["decrypted_bytes"] { lines.append("解密字节：\(bytes)") }
            if let offset = winner["stream_offset"] { lines.append("流起始偏移：\(offset)") }
            if let file = details["file_identifier"] as? String {
                lines.append("命中资源：\(file.prefix(16))…")
            }
        }

        if let first = details["first_bytes_hex"] as? String {
            lines.append("前几字节：\(first)")
        }

        if let failure = details["decrypt_failure"] as? [String: Any] {
            if let tried = failure["variants_tried"] { lines.append("试过的假设：\(tried)") }
            if let total = failure["variants_total"] { lines.append("假设总数：\(total)") }
            let hadKey = failure["had_key"] as? Bool ?? false
            let hadBlob = failure["had_blob"] as? Bool ?? false
            lines.append("有密钥：\(hadKey ? "是" : "否")　有记录：\(hadBlob ? "是" : "否")")
        }

        if let map = details["cache_map"] as? [String: Any] {
            if let entries = map["entries"] { lines.append("映射条目：\(entries)") }
            if let observations = map["observations"] { lines.append("观察次数：\(observations)") }
            if let guardFailures = map["body_guard_failures"] { lines.append("指纹不符：\(guardFailures)") }
        }

        if let store = details["key_store"] as? [String: Any] {
            if let unsealed = store["native_unsealed_keys_observed"] { lines.append("解封密钥：\(unsealed)") }
            if let rejected = store["native_unsealed_scope_rejections"] { lines.append("作用域拒绝：\(rejected)") }
            if let blobs = store["media_key_blobs_stored"] { lines.append("密钥记录：\(blobs)") }
        }

        if let storage = details["key_storage"] as? [String: Any] {
            if let keys24 = storage["media_keys_24"] { lines.append("24 字节密钥：\(keys24)") }
            if let contexts = storage["media_contexts"] { lines.append("上下文：\(contexts)") }
            if let records = storage["media_records"] { lines.append("媒体记录：\(records)") }
        }

        return lines
    }
}
