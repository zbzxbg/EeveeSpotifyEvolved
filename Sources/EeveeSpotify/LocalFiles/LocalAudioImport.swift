import Foundation
import UIKit
import UniformTypeIdentifiers

/// 本地音频导入：把文件选择器交回来的音频拷进 Spotify 自己的 `Documents`。
///
/// 目标目录不是随便挑的：iOS 上 App 的 `Documents` 在「文件」App 里就是
/// 「我的 iPhone → Spotify」那个文件夹 —— Spotify 官方文档让用户把本地音频放进那里。
/// 拷完之后 Spotify 何时重新扫这个目录不由我们控制（官方给的刷新方式是重启 App），
/// 所以设置页只说「已拷进去」，不承诺本地文件列表会立刻出现。
enum LocalAudioImporter {

    /// 选择器允许的音频类型。保留原先 `.fileImporter` 那一组；`.audio` 是父类型，
    /// flac 等其它音频也一并可选（Spotify 支持的不止 m4a）。
    static let contentTypes: [UTType] = [.mp3, .mpeg4Audio, .aiff, .wav, .audio]

    /// 一次导入的结果：成功拷进去的（`Documents` 里的目标 URL）与逐文件失败原因。
    struct Outcome {
        let copied: [URL]
        let failures: [(url: URL, message: String)]
    }

    /// 把选择器交回来的 URL 逐个拷进 `Documents`。
    ///
    /// 选择器用 `asCopy: true` 时交回来的是 App 临时目录里的副本，本来就能直接读；
    /// 这里仍按需开合一次安全作用域，并把结果写进日志 —— 兼容以后换成 in-place URL，
    /// 也能从日志判断问题是不是出在权限上。
    ///
    /// 同步执行，调用方负责放到后台队列（见设置页）—— 几十 MB 的音频不能卡主线程。
    static func copyIntoDocuments(_ urls: [URL]) -> Outcome {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            let message = "no Documents directory"
            writeDebugLog("[LocalFiles] import failed: \(message)")
            return Outcome(
                copied: [],
                failures: urls.map { (url: $0, message: message) }
            )
        }

        let fileManager = FileManager.default
        var copied: [URL] = []
        var failures: [(url: URL, message: String)] = []

        for url in urls {
            let name = url.lastPathComponent
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            let sourceAttributes = try? fileManager.attributesOfItem(atPath: url.path)
            let sourceBytes = (sourceAttributes?[.size] as? NSNumber)?.int64Value ?? -1

            let destination = documents.appendingPathComponent(
                LocalTrackNaming.uniqueImportFileName(for: name) { candidate in
                    fileManager.fileExists(atPath: documents.appendingPathComponent(candidate).path)
                }
            )
            let destinationAlreadyExists = fileManager.fileExists(atPath: destination.path)
            writeDebugLog(
                "[LocalFiles] copy start — \(name)"
                    + " (source=\(url.path), bytes=\(sourceBytes), securityScoped=\(accessed),"
                    + " destinationExists=\(destinationAlreadyExists))"
            )

            do {
                try fileManager.copyItem(at: url, to: destination)
                let destinationAttributes = try? fileManager.attributesOfItem(atPath: destination.path)
                let destinationBytes = (destinationAttributes?[.size] as? NSNumber)?.int64Value ?? -1
                copied.append(destination)
                writeDebugLog(
                    "[LocalFiles] copied \(name) -> \(destination.path) (\(destinationBytes) bytes)"
                )
            } catch {
                failures.append((url: url, message: error.localizedDescription))
                writeDebugLog("[LocalFiles] import failed — \(name): \(error.localizedDescription)")
            }
        }
        return Outcome(copied: copied, failures: failures)
    }

    /// 删掉 `asCopy: true` 在 App 临时目录里留下的副本。
    ///
    /// 只删临时目录里的文件：万一某个系统版本把副本放在别处，宁可留着也不碰用户的选择。
    static func removeTemporaryCopies(_ urls: [URL]) {
        let temporaryRoot = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let fileManager = FileManager.default
        var removed = 0
        for url in urls where url.standardizedFileURL.path.hasPrefix(temporaryRoot) {
            do {
                try fileManager.removeItem(at: url)
                removed += 1
            } catch {}
        }
        if removed > 0 {
            writeDebugLog("[LocalFiles] removed \(removed) temporary copy/copies")
        }
    }
}

/// 从**最上层 VC** 直接弹系统文档选择器。
///
/// 为什么不用 SwiftUI `.fileImporter`：本仓库的「导入听歌历史」已经为同一件事交过两次学费
/// （见 `StreamingHistoryFilePickerPresenter` 的注释与提交 d6a06254 / 7fc22912）：
///
/// · 设置页本身在 Spotify 的一个 sheet 里，文档选择器是系统的**远程 VC**；把它当
///   SwiftUI 子视图塞进 hosting controller 时，选择器能弹出来，但点「打开」可能
///   根本不回调 —— 手指按下去没有任何反应；
/// · `asCopy: false`（`.fileImporter` 的语义）时，选中的文件如果还在 iCloud 里，
///   点「打开」后选中与取消两个回调都可能不来。
///
/// 所以这里沿用已经验证过的做法：从窗口根找最上层 VC 直接 present，
/// `asCopy: true` 让系统先把文件下载/导出到 App 临时目录（回调一定会来），
/// 再由 `LocalAudioImporter` 拷进 `Documents`。delegate 是 weak，静态变量负责持有。
enum LocalAudioPickerPresenter {

    /// 选择器的 delegate 是 weak：present 期间必须有人强引用它。
    private static var activeCoordinator: Coordinator?

    static func present(
        onPick: @escaping ([URL]) -> Void,
        onCancel: @escaping () -> Void = {},
        onFailure: @escaping (String) -> Void = { _ in }
    ) {
        guard activeCoordinator == nil else {
            writeDebugLog("[LocalFiles] picker skipped — one is already presented")
            onFailure("picker already presented")
            return
        }
        guard let window = EntityPageAppearance.frontWindow(),
              var host = window.rootViewController else {
            let message = "no front window"
            writeDebugLog("[LocalFiles] picker skipped — \(message)")
            onFailure(message)
            return
        }
        while let presented = host.presentedViewController, !presented.isBeingDismissed {
            host = presented
        }

        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: LocalAudioImporter.contentTypes,
            asCopy: true
        )
        picker.allowsMultipleSelection = true

        let coordinator = Coordinator(
            onPick: { urls in
                activeCoordinator = nil
                let names = urls.map(\.lastPathComponent).joined(separator: ", ")
                writeDebugLog("[LocalFiles] picker picked \(urls.count) item(s): \(names)")
                onPick(urls)
            },
            onCancel: {
                activeCoordinator = nil
                writeDebugLog("[LocalFiles] picker cancelled")
                onCancel()
            }
        )
        activeCoordinator = coordinator
        picker.delegate = coordinator
        host.present(picker, animated: true)
        writeDebugLog("[LocalFiles] picker presented from \(NSStringFromClass(type(of: host)))")
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let pick: ([URL]) -> Void
        private let cancel: () -> Void

        init(onPick: @escaping ([URL]) -> Void, onCancel: @escaping () -> Void) {
            self.pick = onPick
            self.cancel = onCancel
        }

        func documentPicker(
            _ controller: UIDocumentPickerViewController,
            didPickDocumentsAt urls: [URL]
        ) {
            guard !urls.isEmpty else {
                cancel()
                return
            }
            pick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            cancel()
        }
    }
}
