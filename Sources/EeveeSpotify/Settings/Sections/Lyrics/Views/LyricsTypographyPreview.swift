import SwiftUI

/// 设置页「歌词 → 文字」那一块里的实时预览。
///
/// 直接把**生产那一页**（`AppleMusicLyricsPage`）缩小塞进来，而不是另画一份替身：
/// 字号 / 行距的全部效果 —— 折行位置、译文行跟着缩、块与块之间那道空隙 —— 都发生在
/// 那一页里。替身只能预览出"看起来差不多、真机上差很多"，而这恰好是设置项最需要说清的。
///
/// 它同时也是**逐词的**：样例行带作者音节轴（`LyricSyllable`），`playbackTime` 由一个
/// `TimelineView` 循环推进，于是原文、罗马字那一行都按"正在唱到哪个词"逐块点亮 ——
/// 字号改完能直接看出"这个字号下这一行会折成几行、填到哪一格"。
///
/// 三句样例取自同一首歌（`アルビレオ`），前后两句不能省：焦点行在中间，
/// 它们同时演示了「行距」那一档（块与块之间的间距）和焦点行前后两句如何变淡。
///
/// 代价有两个，都是刻意接受的：
/// · 要 iOS 26（那一页本身就门禁在 26，调用点先 `#available`）；
/// · 页面里带着 `ScrollView`，所以手指落在预览上会先滚这块小卡片。三句 ×
///   （罗马字 + 原文 + 译文）比卡片高，滚动才看得全第三句；点行不跳转（预览没接 `onSeek`）。
@available(iOS 26.0, *)
struct LyricsTypographyPreview: View {

    /// 当前两档倍率套上全屏分档之后的排版。由设置页传进来，滑一下就会重算。
    let typography: LyricsTypographyScale

    /// 一轮循环的长度：三句各 4.4s 的唱点 + 句尾 0.6s 的呼吸。
    ///
    /// 循环而不是"停在半句"：停在某一帧时新旧字号看不出差别 —— 填充前沿、
    /// 焦点行的前后变淡都要动起来才像生产页。
    private static let cycle: TimeInterval = 18

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
            AppleMusicLyricsPage(
                lines: Self.lines,
                playbackTime: Self.playbackTime(at: context.date),
                background: AnyView(Color.black),
                contentInsets: EdgeInsets(top: 20, leading: 16, bottom: 20, trailing: 16),
                typography: typography,
                // 译文开着：这一项最容易和字号打架（译文不跟着缩就会顶掉正文的高度）。
                showsTranslation: true
            )
        }
        .frame(height: 210)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// 把"现在"折进一轮循环里。用绝对时间取模，所以预览一出现就已经在唱，
    /// 不需要额外的启动状态。
    private static func playbackTime(at date: Date) -> TimeInterval {
        let elapsed = date.timeIntervalSinceReferenceDate
        guard elapsed.isFinite, cycle > 0 else { return 0 }
        return elapsed.truncatingRemainder(dividingBy: cycle)
    }

    /// 预览用的三句样例（取《アルビレオ》里连续的三句），第二句是焦点行。
    ///
    /// 每句带**作者音节轴**：文本按词切开、罗马字按词切开，两组时间一一对应，
    /// 于是原文与罗马字那一行都逐词点亮（与 TTML 源的显示同一条路径）。
    /// 三句都用日文：以前前后两句是英文样例，混在正文上下会把"正在看的是哪一句"搅乱。
    private static let lines: [LyricLine] = [
        line(
            at: 0,
            words: [("心が", "kokoro ga"), ("余った", "amatta"), ("言い訳を", "iiwake wo")],
            translation: "心中多余的借口"
        ),
        line(
            at: 6,
            words: [("君は", "kimi wa"), ("藍に", "ai ni"), ("浮かんだ", "ukanda"), ("アルビレオ", "arubireo")],
            translation: "你就是浮现在蔚蓝中的天鹅座β"
        ),
        line(
            at: 12,
            words: [("この", "kono"), ("心を", "kokoro wo"), ("奪ったまま", "ubatta mama")],
            translation: "已将我的心完全占据"
        )
    ]

    /// 一行样例：`words` 是（原文词、罗马字词）对，时间按词数均分在这一句的唱点里。
    ///
    /// 均分只是样例数据 —— 这里要的是"逐词点亮"这个形态，不是这一句真实的演唱节奏；
    /// 词与词之间留 15% 的空隙，否则填充前沿会连成一条匀速直线，看不出"一个一个词"。
    private static func line(
        at time: TimeInterval,
        words: [(String, String)],
        translation: String
    ) -> LyricLine {
        let duration: TimeInterval = 4.4
        let step = duration / Double(max(words.count, 1))
        var syllables: [LyricSyllable] = []
        var romanizationSyllables: [LyricSyllable] = []

        for (index, word) in words.enumerated() {
            let start = time + step * Double(index)
            let end = min(start + step * 0.85, time + duration)
            syllables.append(LyricSyllable(text: word.0, startTime: start, endTime: end))
            romanizationSyllables.append(
                LyricSyllable(
                    // 词间带一个空格：罗马字那一行的分组**按空间拼接**，最后一块不带。
                    text: index + 1 < words.count ? word.1 + " " : word.1,
                    startTime: start,
                    endTime: end
                )
            )
        }

        return LyricLine(
            time: time,
            duration: duration,
            text: words.map { $0.0 }.joined(),
            syllables: syllables,
            romanization: words.map { $0.1 }.joined(separator: " "),
            romanizationSyllables: romanizationSyllables,
            translation: translation
        )
    }
}
