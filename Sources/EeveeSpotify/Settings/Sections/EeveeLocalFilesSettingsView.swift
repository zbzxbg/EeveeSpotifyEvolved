import Foundation
import SwiftUI

/// 「本地文件」页：给导入的本地音频补「艺人 / 歌名 / Spotify 曲目 id」。
///
/// 为什么需要手填：导入的本地文件可能既没有标签也没有封面，Spotify 给我们的那一份
/// 元数据只有文件名（"艺人 - 歌名"整串、艺人为空）。只按标题去搜，最容易落到翻唱/卡拉
/// OK 版上；补上艺人或者一个真实的 Spotify 曲目 id 之后，取词链路就能和普通曲目一样走。
///
/// 填的条目按**文件路径**保存，只在本地文件上生效，不影响任何在线曲目。已保存的条目
/// 可以再点开改（不必等那首歌重新播放）。
struct EeveeLocalFilesSettingsView: View {

    /// 正在播放的本地文件（进页面时算一次）。
    @State private var currentPath: String?
    /// 当前正在编辑的那一条；默认就是正在播放的文件。
    @State private var editingPath: String?
    @State private var title = ""
    @State private var artist = ""
    @State private var spotifyID = ""
    @State private var saved: [(path: String, override: LocalTrackOverride)] = []
    @State private var errorText: String?
    @State private var isImporting = false
    @State private var importResult: String?

    var body: some View {
        List {
            Section(
                header: Text("local_files_import".localized),
                footer: Text("local_files_import_footer".localized)
            ) {
                Button {
                    beginImport()
                } label: {
                    Label("local_files_import".localized, systemImage: "square.and.arrow.down")
                }
                .disabled(isImporting)

                if isImporting {
                    ProgressView()
                        .accessibilityLabel(Text("local_files_import".localized))
                }

                if let importResult {
                    Text(importResult)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }

            Section(header: Text("local_files_now_playing".localized)) {
                if let currentPath {
                    HStack {
                        Text(fileName(currentPath))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("local_files_edit_now_playing".localized) {
                            load(path: currentPath)
                        }
                        .font(.footnote)
                    }
                } else {
                    Text("local_files_no_local_track".localized)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }

            if let editingPath {
                Section(
                    header: Text(
                        "local_files_editing".localized + " · " + fileName(editingPath)
                    ),
                    footer: Text("local_files_spotify_id_footer".localized)
                ) {
                    TextField("local_files_title".localized, text: $title)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                    TextField("local_files_artist".localized, text: $artist)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                    TextField("local_files_spotify_id".localized, text: $spotifyID)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)

                    Button("local_files_save".localized) {
                        save(path: editingPath)
                    }
                    Button("local_files_clear".localized, role: .destructive) {
                        LocalTrackOverrides.remove(for: editingPath)
                        load(path: editingPath)
                        reloadSaved()
                    }

                    if let errorText {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }
            }

            Section(
                header: Text("local_files_saved".localized),
                footer: Text("local_files_saved_footer".localized)
            ) {
                if saved.isEmpty {
                    Text("local_files_empty".localized)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(saved, id: \.path) { item in
                        Button {
                            load(path: item.path)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(displayName(for: item))
                                    .foregroundColor(.primary)
                                Text(fileName(item.path))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            let path = saved[index].path
                            LocalTrackOverrides.remove(for: path)
                            if path == editingPath { editingPath = nil }
                        }
                        reloadSaved()
                    }
                }
            }
        }
        .onAppear(perform: reload)
    }

    // MARK: - 导入

    /// 打开系统文件选择器。
    ///
    /// 不用 SwiftUI `.fileImporter`：设置页挂在 Spotify 的 sheet 里，文档选择器是系统远程
    /// VC，点「打开」可能根本不回调；`.fileImporter` 又是 in-place 语义，iCloud 里的文件
    /// 还可能让两个回调都不来。这两条在本仓库「导入听歌历史」上都发生过，见
    /// `LocalAudioPickerPresenter` 的注释。这里走和它相同的路：从最上层 VC 直接 present，
    /// `asCopy: true` 先拿到系统复制到 App 临时目录的副本。
    private func beginImport() {
        guard !isImporting else { return }
        importResult = nil
        isImporting = true
        LocalAudioPickerPresenter.present(
            onPick: { urls in
                handlePicked(urls)
            },
            onCancel: {
                isImporting = false
            },
            onFailure: { _ in
                isImporting = false
                importResult = "local_files_import_failed".localized
            }
        )
    }

    /// 选择器回调（主线程）→ 后台拷贝 → 主线程更新结果。
    ///
    /// 失败时逐文件记日志，不在主线程碰几十 MB 的文件；临时副本拷完就删。
    private func handlePicked(_ urls: [URL]) {
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = LocalAudioImporter.copyIntoDocuments(urls)
            LocalAudioImporter.removeTemporaryCopies(urls)

            var message = importMessage(for: outcome)
            if !outcome.copied.isEmpty {
                // 文件进的是 Spotify 的 `Documents`，但正在运行的 Spotify 会不会立刻
                // 重扫这个目录不由我们控制（官方给的刷新方式是重启 App）。只提示，
                // 不谎称「列表里马上出现」。
                message += "\n" + "restart_is_required_description".localized
            }

            let copiedNames = outcome.copied.map(\.lastPathComponent).joined(separator: ", ")
            let failedNames = outcome.failures.map { $0.url.lastPathComponent }.joined(separator: ", ")
            writeDebugLog(
                "[LocalFiles] import done — copied=\(outcome.copied.count) [\(copiedNames)]"
                    + " failed=\(outcome.failures.count) [\(failedNames)]"
            )

            DispatchQueue.main.async {
                isImporting = false
                importResult = message
                reloadSaved()
            }
        }
    }

    /// 给用户看的结果：成功的文件逐个列文件名；部分失败时两类都列出来。
    private func importMessage(for outcome: LocalAudioImporter.Outcome) -> String {
        var lines: [String] = []
        if !outcome.copied.isEmpty {
            lines.append("local_files_import_done".localized)
            lines.append(contentsOf: outcome.copied.map(\.lastPathComponent))
        }
        if !outcome.failures.isEmpty {
            lines.append("local_files_import_failed".localized)
            lines.append(contentsOf: outcome.failures.map { $0.url.lastPathComponent })
        }
        if lines.isEmpty {
            lines.append("local_files_import_failed".localized)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 数据

    private func reload() {
        currentPath = playingLocalPath()
        reloadSaved()
        if editingPath == nil { editingPath = currentPath }
        if let editingPath { load(path: editingPath) }
    }

    private func reloadSaved() {
        saved = LocalTrackOverrides.all()
    }

    /// 当前正在播放的本地文件路径；不是本地曲目时 nil。
    private func playingLocalPath() -> String? {
        guard let track = eeveeCurrentTrack() else { return nil }
        let metadata = track.metadata()
        guard LocalTrackMetadata.isLocal(metadata: metadata) else { return nil }
        let path = metadata["local_file_path"] ?? ""
        return path.isEmpty ? nil : path
    }

    /// 把某一条（正在播放的或已保存的）读进编辑框。
    private func load(path: String) {
        editingPath = path
        let current = LocalTrackOverrides.override(for: path)
        title = current?.title ?? ""
        artist = current?.artist ?? ""
        spotifyID = current?.spotifyTrackID ?? ""
        errorText = nil
    }

    private func save(path: String) {
        // 曲目 id 是选填的：填了就必须是 22 位 base62，否则本地文件会以它为键去问
        // 一个不存在的曲目，取词链路只会拿到 404。
        let trimmedID = spotifyID.trimmingCharacters(in: .whitespacesAndNewlines)
        var identifier: String?
        if !trimmedID.isEmpty {
            guard let valid = LocalTrackOverrides.validSpotifyID(trimmedID) else {
                errorText = "local_files_spotify_id_invalid".localized
                return
            }
            identifier = valid
        }

        let override = LocalTrackOverride(
            title: trimmed(title),
            artist: trimmed(artist),
            spotifyTrackID: identifier
        )
        LocalTrackOverrides.set(override, for: path)
        errorText = nil
        reloadSaved()
        load(path: path)
    }

    private func trimmed(_ value: String) -> String? {
        let result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private func fileName(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }

    private func displayName(for item: (path: String, override: LocalTrackOverride)) -> String {
        let title = item.override.title ?? fileName(item.path)
        guard let artist = item.override.artist else { return title }
        return "\(artist) – \(title)"
    }
}
