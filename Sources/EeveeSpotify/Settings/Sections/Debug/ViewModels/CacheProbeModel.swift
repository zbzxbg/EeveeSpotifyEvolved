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
        // 这个设备上流式缓存是常态：0 表示缓存映射没给出分块（连拼的机会都没有），
        // 非 0 却仍解不开，才说明问题在密钥或解密假设上。
        if let pieces = details["chunk_pieces"] { lines.append("分块总数：\(pieces)") }
        // 缓存映射与密钥观察看到的是两套标识：这个数字非零、却仍然解不开，
        // 说明密钥确实抓到了，问题在解密假设而不是密钥来源。
        if let owners = details["key_owners"] { lines.append("持有密钥的资源：\(owners)") }
        if let failure = details["envelope_failure"] as? String {
            lines.append("容器解不开：\(failure)")
        }
        if let failures = details["allocation_failures"] as? NSNumber, failures.intValue > 0 {
            lines.append("⚠️ 分配失败：\(failures) 个文件被跳过")
        }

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
            if let owners = failure["key_owners"] { lines.append("参与组合的密钥：\(owners)") }
        }

        // 「试 0」的分诊：调用 → 遍历到的密钥资源 → 取到的密钥/记录 → 构造出的假设，
        // 逐层往下数。哪一层的数字先停住，问题就在那一层。
        if let diag = details["diag"] as? [String: Any] {
            func number(_ key: String) -> String {
                diag[key].map { "\($0)" } ?? "?"
            }
            lines.append("分诊：调用 \(number("try_calls")) · 遍历 \(number("owners_visited"))"
                         + " · 取钥 \(number("keys_matched")) · 取记录 \(number("blobs_matched"))"
                         + " · 假设 \(number("variants_built")) · 有钥 \(number("any_key"))")
            if let alloc = diag["variant_alloc_failures"] as? NSNumber, alloc.intValue > 0 {
                lines.append("　└ 假设表分配失败：\(alloc)")
            }
            if let early = diag["early_returns"] as? NSNumber, early.intValue > 0 {
                lines.append("　└ 早退（stat 失败 / 尺寸异常）：\(early) 个文件")
            }
        }
        // 密钥挂在哪些 file ID 上（只报 ID 前缀，不含密钥字节）。与缓存侧那套
        // 标识是不是同一个空间，看这组字符串最快。
        if let ids = details["key_owner_ids"] as? [String], !ids.isEmpty {
            lines.append("密钥资源：\(ids.joined(separator: " · "))")
        }

        // 容器路线：缓存文件是不是「64 字节头 + 块表 + 负载」那种容器、头解出来长什么样。
        // 整文件假设全失败时，这一组字段是唯一能把「密钥不对」和「文件不是那种容器」
        // 分开的东西。
        if let container = details["container"] as? [String: Any] {
            let kind = container["kind"].map { "\($0)" } ?? "?"
            let index = container["index"].map { "\($0)" } ?? "?"
            let storage = (container["storage_key"] as? NSNumber)?.boolValue == true ? "有" : "无"
            let keys = container["keys"].map { "\($0)" } ?? "?"
            lines.append("容器：kind \(kind) · 序号 \(index) · 存储密钥 \(storage) · 钥匙 \(keys) 把")
            let decoded = container["decoded"] as? [String: Any] ?? [:]
            if !decoded.isEmpty {
                let mark = decoded["watermark"].map { "\($0)" } ?? "?"
                let key = decoded["key"] as? String ?? "?"
                let tail = (decoded["at_tail"] as? NSNumber)?.intValue == 1
                let size = decoded["declared_size"].map { "\($0)" } ?? "?"
                let kindByte = decoded["kind"].map { "\($0)" } ?? "?"
                let reserved = decoded["reserved"].map { "\($0)" } ?? "?"
                let padding = decoded["padding"].map { "\($0)" } ?? "?"
                lines.append("　└ 头解出来了（\(tail ? "文件尾" : "文件头") · \(key)）："
                             + "类型字节 \(mark) · 声明 \(size)B")
                lines.append("　└ 头字段：种类 \(kindByte) · 保留 \(reserved) · 填充 \(padding)")
            } else {
                lines.append("　└ 头没解出来：256 个类型字节 × 两个位序 × 每把钥匙均未通过魔数校验")
            }
            let pieceCount = (container["pieces"] as? NSNumber)?.intValue ?? 0
            if pieceCount > 0 {
                let first = container["first_chunk"] as? [String: Any] ?? [:]
                let length = first["length"].map { "\($0)" } ?? "?"
                let sequence = first["sequence"].map { "\($0)" } ?? "?"
                let bos = (first["bos"] as? NSNumber)?.boolValue == true
                let pageOffset = first["page_offset"].map { "\($0)" } ?? "?"
                lines.append("　└ 解出 \(pieceCount) 块 · 首块 \(length) 字节 · "
                             + "Ogg 页 seq \(sequence) · BOS \(bos ? "是" : "否") · 页偏移 \(pageOffset)")
            }
            if let head = container["head"] as? [String: Any], !head.isEmpty {
                let hex = head["head_hex"] as? String ?? ""
                let tail = (head["at_tail"] as? NSNumber)?.intValue == 1
                lines.append("　└ 裸头（\(tail ? "文件尾" : "文件头")）32 字节：\(String(hex.prefix(64)))")
            }
            if let status = container["status"] as? String {
                lines.append("　└ 容器状态：\(status)")
            }
            if let envelope = container["envelope"] as? [String: Any] {
                let physical = envelope["physical_bytes"].map { "\($0)" } ?? "?"
                let blocks = envelope["blocks"].map { "\($0)" } ?? "?"
                let encrypted = (envelope["encrypted"] as? NSNumber)?.boolValue == true
                let status = envelope["status"] as? String ?? "?"
                lines.append("　└ 提取器：读到 \(physical)B · 块 \(blocks) · 头解密 \(encrypted ? "是" : "否")"
                             + " · \(status)")
            }
        }

        if let map = details["cache_map"] as? [String: Any] {
            if let entries = map["entries"] { lines.append("映射条目：\(entries)") }
            if let observations = map["observations"] { lines.append("观察次数：\(observations)") }
            if let guardFailures = map["body_guard_failures"] { lines.append("指纹不符：\(guardFailures)") }
        }

        if let store = details["key_store"] as? [String: Any] {
            if let unsealed = store["native_unsealed_keys_observed"] { lines.append("解封密钥：\(unsealed)") }
            if let blobs = store["media_key_blobs_stored"] { lines.append("密钥记录：\(blobs)") }
            // 解封观察点内部的分步计数：哪一项非零，就是哪一道判据把它挡住了。
            if let calls = store["unseal_calls"] { lines.append("解封调用：\(calls)") }
            if let guardFailures = store["unseal_guard_failures"] as? NSNumber, guardFailures.intValue > 0 {
                lines.append("　└ 指令指纹不符：\(guardFailures)")
            }
            if let frameFailures = store["unseal_frame_failures"] as? NSNumber, frameFailures.intValue > 0 {
                lines.append("　└ 栈帧指针无效：\(frameFailures)")
            }
            if let mismatch = store["unseal_caller_mismatch"] as? NSNumber, mismatch.intValue > 0 {
                lines.append("　└ 调用者不是已验证的那条：\(mismatch)")
            }
            if let readFailures = store["unseal_read_failures"] as? NSNumber, readFailures.intValue > 0 {
                lines.append("　└ 内存读失败：\(readFailures)")
            }
        }

        if let storage = details["key_storage"] as? [String: Any] {
            if let keys = storage["contexts"] { lines.append("存储密钥：\(keys)") }
            if let captures = storage["captures"] { lines.append("存储密钥捕获：\(captures)") }
            if let keys24 = storage["media_keys_24"] { lines.append("24 字节密钥：\(keys24)") }
            if let contexts = storage["media_contexts"] { lines.append("上下文：\(contexts)") }
            if let records = storage["media_records"] { lines.append("媒体记录：\(records)") }
            if let failures = storage["guard_failures"] { lines.append("存储指纹不符：\(failures)") }
        }

        // 头几个文件的明细：预算是不是在前几个就被吃光、每个文件试了多少假设。
        if let trace = details["file_trace"] as? [[String: Any]], !trace.isEmpty {
            lines.append("前几个文件：")
            for entry in trace.prefix(5) {
                let id = entry["cache_id"] as? String ?? "?"
                let bytes = entry["bytes"] ?? "?"
                let tried = entry["tried"] ?? "?"
                let left = entry["budget_left"] ?? "?"
                lines.append("  \(id)… \(bytes)B 试\(tried) 余\(left)")
            }
        }

        // 每个观察点被触发了多少次。区分「hook 没装上」与「装上了但守卫拒绝」
        // 全靠这一组数字：全是 0 说明 trampoline 根本没被调用。
        if let observation = details["observation"] as? [String: Any] {
            let keys = ["cache_boundary_calls", "stream_success_boundary_calls",
                        "media_key_blob_boundary_calls", "media_record_boundary_calls"]
            let counts = keys.compactMap { observation[$0] as? NSNumber }
            if counts.count == keys.count {
                lines.append("观察点命中：缓存 \(counts[0]) / 流 \(counts[1]) / 记录 \(counts[2]) / 密钥尾 \(counts[3])")
            }
            if let verified = observation["image_verified"] as? Bool, !verified {
                lines.append("⚠️ UUID 未通过 —— 观察层整体不工作")
            }
        }

        return lines
    }
}
