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
        lines = ["Probing… (a few dozen decryption hypotheses; this can take tens of seconds)"]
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

        if let files = details["files"] { lines.append("Known resources: \(files)") }
        if let candidates = details["candidates"] { lines.append("Cache candidates: \(candidates)") }
        if let opened = details["opened"] { lines.append("Opened: \(opened)") }
        // 这个设备上流式缓存是常态：0 表示缓存映射没给出分块（连拼的机会都没有），
        // 非 0 却仍解不开，才说明问题在密钥或解密假设上。
        if let pieces = details["chunk_pieces"] { lines.append("Chunk pieces: \(pieces)") }
        // 缓存映射与密钥观察看到的是两套标识：这个数字非零、却仍然解不开，
        // 说明密钥确实抓到了，问题在解密假设而不是密钥来源。
        if let owners = details["key_owners"] { lines.append("Resources holding keys: \(owners)") }
        if let failure = details["envelope_failure"] as? String {
            lines.append("Container not decrypted: \(failure)")
        }
        if let failures = details["allocation_failures"] as? NSNumber, failures.intValue > 0 {
            lines.append("⚠️ allocation failures: \(failures) file(s) skipped")
        }

        if let winner = details["winner"] as? [String: Any] {
            lines.append("Key source: \(winner["key_source"] as? String ?? "?")")
            lines.append("IV source: \(winner["iv_source"] as? String ?? "?")")
            if let bytes = winner["decrypted_bytes"] { lines.append("Decrypted bytes: \(bytes)") }
            if let offset = winner["stream_offset"] { lines.append("Stream offset: \(offset)") }
            if let file = details["file_identifier"] as? String {
                lines.append("Matched resource: \(file.prefix(16))…")
            }
        }

        if let first = details["first_bytes_hex"] as? String {
            lines.append("First bytes: \(first)")
        }

        if let failure = details["decrypt_failure"] as? [String: Any] {
            if let tried = failure["variants_tried"] { lines.append("Hypotheses tried: \(tried)") }
            if let total = failure["variants_total"] { lines.append("Hypotheses total: \(total)") }
            if let owners = failure["key_owners"] { lines.append("Keys combined: \(owners)") }
        }

        // 「试 0」的分诊：调用 → 遍历到的密钥资源 → 取到的密钥/记录 → 构造出的假设，
        // 逐层往下数。哪一层的数字先停住，问题就在那一层。
        if let diag = details["diag"] as? [String: Any] {
            func number(_ key: String) -> String {
                diag[key].map { "\($0)" } ?? "?"
            }
            lines.append("Triage: calls \(number("try_calls")) · owners visited \(number("owners_visited"))"
                         + " · keys \(number("keys_matched")) · blobs \(number("blobs_matched"))"
                         + " · variants \(number("variants_built")) · any key \(number("any_key"))")
            if let alloc = diag["variant_alloc_failures"] as? NSNumber, alloc.intValue > 0 {
                lines.append("　└ variant table allocation failures: \(alloc)")
            }
            if let early = diag["early_returns"] as? NSNumber, early.intValue > 0 {
                lines.append("　└ early returns (stat failed / bad size): \(early) file(s)")
            }
        }
        // 密钥挂在哪些 file ID 上（只报 ID 前缀，不含密钥字节）。与缓存侧那套
        // 标识是不是同一个空间，看这组字符串最快。
        if let ids = details["key_owner_ids"] as? [String], !ids.isEmpty {
            lines.append("Key owners: \(ids.joined(separator: " · "))")
        }

        // 容器路线：缓存文件是不是「64 字节头 + 块表 + 负载」那种容器、头解出来长什么样。
        // 整文件假设全失败时，这一组字段是唯一能把「密钥不对」和「文件不是那种容器」
        // 分开的东西。
        if let container = details["container"] as? [String: Any] {
            let kind = container["kind"].map { "\($0)" } ?? "?"
            let index = container["index"].map { "\($0)" } ?? "?"
            let storage = (container["storage_key"] as? NSNumber)?.boolValue == true ? "yes" : "no"
            let keys = container["keys"].map { "\($0)" } ?? "?"
            lines.append("Container: kind \(kind) · index \(index) · storage key \(storage) · keys \(keys)")
            let decoded = container["decoded"] as? [String: Any] ?? [:]
            if !decoded.isEmpty {
                let mark = decoded["watermark"].map { "\($0)" } ?? "?"
                let key = decoded["key"] as? String ?? "?"
                let tail = (decoded["at_tail"] as? NSNumber)?.intValue == 1
                let size = decoded["declared_size"].map { "\($0)" } ?? "?"
                let kindByte = decoded["kind"].map { "\($0)" } ?? "?"
                let reserved = decoded["reserved"].map { "\($0)" } ?? "?"
                let padding = decoded["padding"].map { "\($0)" } ?? "?"
                lines.append("　└ header decoded (\(tail ? "tail" : "head") · \(key)): "
                             + "type byte \(mark) · declared \(size)B")
                lines.append("　└ header fields: kind \(kindByte) · reserved \(reserved) · padding \(padding)")
            } else {
                lines.append("　└ header not decoded: 256 type bytes × both bit orders × every key failed the magic check")
            }
            let pieceCount = (container["pieces"] as? NSNumber)?.intValue ?? 0
            if pieceCount > 0 {
                let first = container["first_chunk"] as? [String: Any] ?? [:]
                let length = first["length"].map { "\($0)" } ?? "?"
                let sequence = first["sequence"].map { "\($0)" } ?? "?"
                let bos = (first["bos"] as? NSNumber)?.boolValue == true
                let pageOffset = first["page_offset"].map { "\($0)" } ?? "?"
                lines.append("　└ \(pieceCount) piece(s) · first \(length) bytes · "
                             + "Ogg page seq \(sequence) · BOS \(bos ? "yes" : "no") · page offset \(pageOffset)")
            }
            if let head = container["head"] as? [String: Any], !head.isEmpty {
                let hex = head["head_hex"] as? String ?? ""
                let tail = (head["at_tail"] as? NSNumber)?.intValue == 1
                lines.append("　└ raw head (\(tail ? "tail" : "head")) 32 bytes: \(String(hex.prefix(64)))")
            }
            if let status = container["status"] as? String {
                lines.append("　└ container status: \(status)")
            }
            if let envelope = container["envelope"] as? [String: Any] {
                let physical = envelope["physical_bytes"].map { "\($0)" } ?? "?"
                let blocks = envelope["blocks"].map { "\($0)" } ?? "?"
                let encrypted = (envelope["encrypted"] as? NSNumber)?.boolValue == true
                let status = envelope["status"] as? String ?? "?"
                lines.append("　└ extractor: read \(physical)B · blocks \(blocks) · head decrypted \(encrypted ? "yes" : "no")"
                             + " · \(status)")
            }
        }

        if let map = details["cache_map"] as? [String: Any] {
            if let entries = map["entries"] { lines.append("Map entries: \(entries)") }
            if let observations = map["observations"] { lines.append("Observations: \(observations)") }
            if let guardFailures = map["body_guard_failures"] { lines.append("Guard failures: \(guardFailures)") }
        }

        if let store = details["key_store"] as? [String: Any] {
            if let unsealed = store["native_unsealed_keys_observed"] { lines.append("Unsealed keys: \(unsealed)") }
            if let blobs = store["media_key_blobs_stored"] { lines.append("Key blobs: \(blobs)") }
            // 解封观察点内部的分步计数：哪一项非零，就是哪一道判据把它挡住了。
            if let calls = store["unseal_calls"] { lines.append("Unseal calls: \(calls)") }
            if let guardFailures = store["unseal_guard_failures"] as? NSNumber, guardFailures.intValue > 0 {
                lines.append("　└ instruction guard mismatch: \(guardFailures)")
            }
            if let frameFailures = store["unseal_frame_failures"] as? NSNumber, frameFailures.intValue > 0 {
                lines.append("　└ invalid frame pointer: \(frameFailures)")
            }
            if let mismatch = store["unseal_caller_mismatch"] as? NSNumber, mismatch.intValue > 0 {
                lines.append("　└ caller is not the verified site: \(mismatch)")
            }
            if let readFailures = store["unseal_read_failures"] as? NSNumber, readFailures.intValue > 0 {
                lines.append("　└ memory read failures: \(readFailures)")
            }
        }

        if let storage = details["key_storage"] as? [String: Any] {
            if let keys = storage["contexts"] { lines.append("Storage keys: \(keys)") }
            if let captures = storage["captures"] { lines.append("Storage key captures: \(captures)") }
            if let keys24 = storage["media_keys_24"] { lines.append("24-byte keys: \(keys24)") }
            if let contexts = storage["media_contexts"] { lines.append("Contexts: \(contexts)") }
            if let records = storage["media_records"] { lines.append("Media records: \(records)") }
            if let failures = storage["guard_failures"] { lines.append("Storage guard failures: \(failures)") }
        }

        // 头几个文件的明细：预算是不是在前几个就被吃光、每个文件试了多少假设。
        if let trace = details["file_trace"] as? [[String: Any]], !trace.isEmpty {
            lines.append("First files:")
            for entry in trace.prefix(5) {
                let id = entry["cache_id"] as? String ?? "?"
                let bytes = entry["bytes"] ?? "?"
                let tried = entry["tried"] ?? "?"
                let left = entry["budget_left"] ?? "?"
                lines.append("  \(id)… \(bytes)B tried \(tried) left \(left)")
            }
        }

        // 每个观察点被触发了多少次。区分「hook 没装上」与「装上了但守卫拒绝」
        // 全靠这一组数字：全是 0 说明 trampoline 根本没被调用。
        if let observation = details["observation"] as? [String: Any] {
            // 观察点只对某一份二进制定位，而 App 可能跑在别的版本上（那些点根本不存在）。
            // 两行分开报：跑的版本、点是对着谁定位的 —— 只看到一个版本号会把 0 命中读成 bug。
            if let runtime = observation["spotify_version"] as? String {
                lines.append("Spotify version: \(runtime)")
            }
            if let profile = observation["observation_profile"] as? String {
                lines.append("Observation points: located for \(profile)")
            }
            let keys = ["cache_boundary_calls", "stream_success_boundary_calls",
                        "media_key_blob_boundary_calls", "media_record_boundary_calls"]
            let counts = keys.compactMap { observation[$0] as? NSNumber }
            if counts.count == keys.count {
                lines.append("Observation hits: cache \(counts[0]) / stream \(counts[1]) / record \(counts[2]) / key tail \(counts[3])")
            }
            if let verified = observation["image_verified"] as? Bool, !verified {
                lines.append("⚠️ UUID verification failed — the whole observation layer is inert")
            }
        }

        return lines
    }
}
