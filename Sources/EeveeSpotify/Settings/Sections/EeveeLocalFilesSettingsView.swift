import SwiftUI
import UniformTypeIdentifiers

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
                    isImporting = true
                } label: {
                    Label("local_files_import".localized, systemImage: "square.and.arrow.down")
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
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.mp3, .mpeg4Audio, .aiff, .wav, .audio],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                let copied = urls.filter { copyIntoDocuments($0) != nil }.count
                importResult = copied > 0
                    ? "local_files_import_done".localized
                    : "local_files_import_failed".localized
            case .failure:
                importResult = "local_files_import_failed".localized
            }
        }
    }

    // MARK: - 导入

    /// 把选中的文件拷进 Spotify 自己的 `Documents/`。
    ///
    /// 本地文件列表跟着这个目录走（拷进去就会出现在列表里），所以我们只做拷贝：
    /// 不碰它自己的导入记录，也就不需要调它的私有导入管理器。
    private func copyIntoDocuments(_ url: URL) -> URL? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }

        var destination = documents.appendingPathComponent(url.lastPathComponent)
        var suffix = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            let base = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension
            let name = ext.isEmpty ? "\(base) \(suffix)" : "\(base) \(suffix).\(ext)"
            destination = documents.appendingPathComponent(name)
            suffix += 1
        }

        do {
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        } catch {
            writeDebugLog("[LocalFiles] import failed: \(error.localizedDescription)")
            return nil
        }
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
