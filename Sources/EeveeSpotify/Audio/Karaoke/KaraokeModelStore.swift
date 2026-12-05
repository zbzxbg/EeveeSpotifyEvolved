import CryptoKit
import Foundation

/// 卡拉OK的人声模型：下载、校验、落盘。
///
/// 模型是 Core ML 的一个**编译好的** `.mlmodelc` 目录，由 5 个文件组成。为什么必须整目录一起校验再搬：
/// Core ML 加载缺文件的编译模型时不是抛错，而是在它自己的编译后端里断言、把进程带走，
/// 所以只能「先全部落到暂存目录、逐个对大小与 SHA-256、全对上再整体搬进正式目录」。
///
/// 校验值来自模型的固定发布表。文件名、字节数、SHA-256 三者任一不符都视为损坏 —— 宁可让用户重下，
/// 也不要把一个半成品喂给 Core ML。
enum KaraokeModelStore {

    enum Kind: String, CaseIterable {
        /// 30 MB，Mini-BS-RoFormer-18M 的人声分支，CPU 也能跑。
        case light = "separator-light.mlmodelc"
        /// 209 MB，同一套 6-bit 量化，全部算子都能落到神经引擎。
        case ane = "separator-ane.mlmodelc"

        var displayName: String {
            switch self {
            case .light: return "Light (30 MB)"
            case .ane: return "Neural Engine (209 MB)"
            }
        }
    }

    struct File {
        let relativePath: String
        let bytes: Int
        let sha256: String
    }

    enum StoreError: LocalizedError {
        case badStatus(Int, String)
        case sizeMismatch(String, Int, Int)
        case digestMismatch(String)
        case incomplete([String])

        var errorDescription: String? {
            switch self {
            case .badStatus(let code, let path):
                return "HTTP \(code) on \(path)"
            case .sizeMismatch(let path, let want, let got):
                return "\(path): expected \(want) bytes, got \(got)"
            case .digestMismatch(let path):
                return "\(path): SHA-256 mismatch"
            case .incomplete(let missing):
                return "missing: " + missing.joined(separator: ", ")
            }
        }
    }

    /// 仓库里模型文件夹的原始前缀。文件路径与下面两张表里的相对路径拼起来就是完整地址。
    private static let repoRoot = "https://huggingface.co/My-Name-Is-Jeff/vitrine-sing/resolve/main/"

    /// 顺序有意为之：小文件先下，校验失败能最快暴露问题，重量级的 `weights/weight.bin` 放最后。
    static let lightFiles: [File] = [
        File(relativePath: "metadata.json", bytes: 2383,
             sha256: "757200c870bd4c5e5b70130c9edbd60029bd81c779b504c57ddcd624597f30e9"),
        File(relativePath: "coremldata.bin", bytes: 484,
             sha256: "e533e0c22c3f185e5b8871d2b897111e64420736daa7dc7c239206ca2519d428"),
        File(relativePath: "analytics/coremldata.bin", bytes: 243,
             sha256: "205b1d1d16603c69b4abdfa54b29df71164a16ca4f16a1cf436e7e33ce0b1407"),
        File(relativePath: "model.mil", bytes: 715945,
             sha256: "d3b62a7972344d1a8eec5de8a21130a19272738bce1135871d8bab098585a841"),
        File(relativePath: "weights/weight.bin", bytes: 30040968,
             sha256: "ad460549f68898eab7fe946e9675efaa2551d37b93f73796958c73d4881897fc"),
    ]

    static let aneFiles: [File] = [
        File(relativePath: "metadata.json", bytes: 2333,
             sha256: "101714d1a37ad29c70bf1705ec25ec99584c3cbce27f2245858ace06dacbfb44"),
        File(relativePath: "coremldata.bin", bytes: 388,
             sha256: "bcfd38a8b121681dfb9fdfe6f9d88ffb29068e0dd6d24d4012f4c3a7bdcbc81b"),
        File(relativePath: "analytics/coremldata.bin", bytes: 243,
             sha256: "55f78aab64f5b1250ce4d6016dff23aee43fb97feb77bbceab4e36b3d9ccffb3"),
        File(relativePath: "model.mil", bytes: 1346642,
             sha256: "957024c1075fe331f7ca3410b8bf5e2f83a58c61763caf154729829ce0a92d08"),
        File(relativePath: "weights/weight.bin", bytes: 209077208,
             sha256: "bb4a0effafb5121b9aaa5ea96371fa14d0d8dc30a5ae44a93e0c15a2f4077635"),
    ]

    static func files(of kind: Kind) -> [File] {
        switch kind {
        case .light: return lightFiles
        case .ane: return aneFiles
        }
    }

    /// `Application Support/EeveeSpotify/Karaoke`，编译模型按 `Kind.rawValue` 各占一个子目录。
    static var containerURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("EeveeSpotify", isDirectory: true)
            .appendingPathComponent("Karaoke", isDirectory: true)
    }

    static func modelURL(for kind: Kind) -> URL {
        containerURL.appendingPathComponent(kind.rawValue, isDirectory: true)
    }

    /// 已落盘且大小全对的文件。大小对不等于内容对 —— 内容在下载时按 SHA-256 验过一次，
    /// 之后每次启动只比大小，省掉 209 MB 的哈希。
    static func missingFiles(of kind: Kind) -> [String] {
        let root = modelURL(for: kind)
        return files(of: kind).compactMap { file in
            let url = root.appendingPathComponent(file.relativePath)
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attributes?[.size] as? NSNumber)?.intValue
            return size == file.bytes ? nil : file.relativePath
        }
    }

    static func isInstalled(_ kind: Kind) -> Bool {
        missingFiles(of: kind).isEmpty
    }

    static func installedBytes(_ kind: Kind) -> Int {
        files(of: kind).reduce(0) { $0 + $1.bytes }
    }

    /// 删掉一个模型的目录（下载失败、切换模型、用户清空间）。不存在就当成功。
    static func remove(_ kind: Kind) throws {
        let url = modelURL(for: kind)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    /// 逐个下载并校验，全部通过后整体搬进正式目录。
    ///
    /// 不落断点续传：单个文件最大 209 MB，重下比维护续传状态简单，失败时也不会留下
    /// 「看起来有一半」的模型目录骗过 `isInstalled`。`progress` 在串行队列上回调，
    /// 收到的第一个参数是 0…1 的整体进度。
    static func download(
        _ kind: Kind,
        progress: @escaping (Double, String) -> Void
    ) async throws {
        let fm = FileManager.default
        let staging = containerURL.appendingPathComponent(".staging-\(kind.rawValue)", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)

        let list = files(of: kind)
        let total = Double(list.reduce(0) { $0 + $1.bytes })
        var done = 0.0

        for file in list {
            let url = URL(string: repoRoot + kind.rawValue + "/" + file.relativePath)!
            let (data, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw StoreError.badStatus(http.statusCode, file.relativePath)
            }
            guard data.count == file.bytes else {
                throw StoreError.sizeMismatch(file.relativePath, file.bytes, data.count)
            }
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == file.sha256 else {
                throw StoreError.digestMismatch(file.relativePath)
            }
            let destination = staging.appendingPathComponent(file.relativePath)
            try fm.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: destination, options: .atomic)
            done += Double(file.bytes)
            progress(done / total, file.relativePath)
        }

        let root = modelURL(for: kind)
        try? fm.removeItem(at: root)
        try fm.createDirectory(at: containerURL, withIntermediateDirectories: true)
        try fm.moveItem(at: staging, to: root)
        progress(1, "done")
    }
}
