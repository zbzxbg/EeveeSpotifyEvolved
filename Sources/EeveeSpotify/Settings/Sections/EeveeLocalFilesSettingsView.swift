import SwiftUI

/// 「本地文件」页：给导入的本地音频补「艺人 / 歌名 / Spotify 曲目 id」。
///
/// 为什么需要手填：导入的本地文件可能既没有标签也没有封面，Spotify 给我们的那一份
/// 元数据只有文件名（"艺人 - 歌名"整串、艺人为空）。只按标题去搜，最容易落到翻唱/卡拉
/// OK 版上；补上艺人或者一个真实的 Spotify 曲目 id 之后，取词链路就能和普通曲目一样走。
///
/// 填的条目按**文件路径**保存，只在本地文件上生效，不影响任何在线曲目。
struct EeveeLocalFilesSettingsView: View {

    @State private var currentPath: String?
    @State private var title = ""
    @State private var artist = ""
    @State private var spotifyID = ""
    @State private var saved: [(path: String, override: LocalTrackOverride)] = []
    @State private var errorText: String?

    var body: some View {
        List {
            Section(
                header: Text("local_files_now_playing".localized),
                footer: Text("local_files_spotify_id_footer".localized)
            ) {
                if let currentPath {
                    Text(fileName(currentPath))
                        .font(.footnote)
                        .foregroundColor(.secondary)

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
                        save(path: currentPath)
                    }
                    Button("local_files_clear".localized, role: .destructive) {
                        LocalTrackOverrides.remove(for: currentPath)
                        loadFields(for: currentPath)
                        reloadSaved()
                    }
                } else {
                    Text("local_files_no_local_track".localized)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                if let errorText {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundColor(.red)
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
                        VStack(alignment: .leading, spacing: 2) {
                            Text(displayName(for: item))
                            Text(fileName(item.path))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            LocalTrackOverrides.remove(for: saved[index].path)
                        }
                        reloadSaved()
                    }
                }
            }
        }
        .onAppear(perform: reload)
    }

    // MARK: - 数据

    private func reload() {
        currentPath = playingLocalPath()
        if let currentPath {
            loadFields(for: currentPath)
        }
        reloadSaved()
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

    private func loadFields(for path: String) {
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
        loadFields(for: path)
        reloadSaved()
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
