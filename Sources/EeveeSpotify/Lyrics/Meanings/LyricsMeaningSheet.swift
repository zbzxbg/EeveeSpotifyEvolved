import SwiftUI

/// 长按一行歌词时弹的那一页：被标注的原文 + 标注正文 + 作者。
///
/// 条目来自 Genius（数据与匹配见 `LyricsMeanings` / `LyricsMeaningsSource`）。
/// `Identifiable` 让它可以挂 `.sheet(item:)` —— 每次长按都是一份新的。
struct LyricsMeaningDetail: Identifiable {
    let id = UUID()
    let meanings: [LyricMeaning]
}

struct LyricsMeaningSheet: View {
    let detail: LyricsMeaningDetail
    let primaryColor: Color

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(detail.meanings, id: \.identifier) { meaning in
                        VStack(alignment: .leading, spacing: 8) {
                            // 被标注的那一句原文：斜体 + 主色，和歌词页同一套色。
                            Text(meaning.fragment)
                                .font(.system(size: 15, weight: .semibold))
                                .italic()
                                .foregroundColor(primaryColor)
                                .fixedSize(horizontal: false, vertical: true)

                            Text(meaning.body)
                                .font(.system(size: 15))
                                .foregroundColor(.primary)
                                .fixedSize(horizontal: false, vertical: true)

                            HStack(spacing: 6) {
                                if meaning.artistVerified {
                                    Image(systemName: "checkmark.seal.fill")
                                        .font(.system(size: 11))
                                        .foregroundColor(.accentColor)
                                }
                                Text(attribution(for: meaning))
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                            }
                        }

                        if meaning.identifier != detail.meanings.last?.identifier {
                            Divider()
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .navigationTitle("lyrics_meanings_title".localized)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK".localized) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// 「艺人本人 / 艺人认可」与「Genius 用户」两档分开写，不要只说"来自 Genius"。
    private func attribution(for meaning: LyricMeaning) -> String {
        if meaning.artistVerified {
            return meaning.author.map { "\($0) · \("lyrics_meanings_artist".localized)" }
                ?? "lyrics_meanings_artist".localized
        }
        return meaning.author.map { "\($0) · \("lyrics_meanings_genius".localized)" }
            ?? "lyrics_meanings_genius".localized
    }
}
