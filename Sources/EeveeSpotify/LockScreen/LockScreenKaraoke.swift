import Foundation

/// 一行逐字要放的那几帧：时间点 + 亮到第几个字符。
///
/// 锁屏那一块画面是系统画的，App 只能交出"一段本地视频"，所以逐字**不是**逐帧重绘，
/// 而是**一次性编进这段短片**：每个空格分隔的词开始的那一刻一帧，之前唱完的词是亮白、
/// 没唱到的压暗。这样片段仍是"一行一段"，只是从单帧变成多帧
/// （见 `LyricClipRenderer.writeFrames`）。
struct LockScreenKaraokeFrame: Equatable {
    /// 相对**这一行开始**的毫秒数（第一帧恒为 0）。
    let offsetMs: Int
    /// 这一帧亮到第几个字符（按 `String` 的 Character 计，渲染时再换成 UTF-16 长度）。
    let revealedCharacters: Int
}

/// 对唱叠句时的一帧：当前句与同一时刻还在唱的另一位歌手那句，各自亮到第几个字符。
///
/// 锁屏一次只画一句会漏掉另一半：两个人同时唱时，后开始的那句一接管，先开始的那句
/// 就从画面上消失。这一份把两张帧表按时间并起来，渲染时两句同时画、各自逐词亮。
struct LockScreenKaraokePairFrame: Equatable {
    let offsetMs: Int
    /// 当前句（`LockScreenLyricsController` 选中的那一句）亮到第几个字符。
    let lineCharacters: Int
    /// 另一位歌手那句亮到第几个字符。
    let companionCharacters: Int
}

enum LockScreenKaraoke {

    /// 一帧一个词，再多的歌也用不上；超过就退回单帧（整行点亮）。
    static let maximumFrames = 64
    /// 只有一个词谈不上逐字。
    static let minimumWords = 2

    /// 词级时间轴 → 帧表。返回 nil = 这一行不做逐词（调用方退回单帧）。
    ///
    /// 判据只有一条：**词拼起来必须正好等于这一行要画出来的字**。
    /// 差一个空格都不行 —— 帧里存的是"亮到第几个字符"，文本对不上就会亮错位置；
    /// 而各源的 `content` 与 `words` 之间本来就有空格/括号的细微差别。
    ///
    /// 亮的是**空格分隔的整词**，不是源给的每个音节：TTML / KRC 的 word 常常是
    /// `"Dar"` + `"ling"` 这种音节切分，按它逐帧会看起来一个字母一个字母亮；这里在
    /// 词首那一帧直接亮到这个词的末尾。中日文等 CJK 行即使含空格也保持按源逐词。
    static func frames(words: [LyricsWordDto], lineText: String, lineStartMs: Int? = nil) -> [LockScreenKaraokeFrame]? {
        guard words.count >= minimumWords, words.count <= maximumFrames else { return nil }
        let line = lineText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        guard words.map(\.text).joined() == line else { return nil }

        let characters = Array(line)
        // Spaces in CJK lyrics separate phrases, not syllables. Preserve source timing there;
        // only whitespace-delimited alphabetic lyrics merge syllables into whole words.
        let hasCJK = line.unicodeScalars.contains {
            (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value)
                || (0xAC00...0xD7AF).contains($0.value) || (0x20000...0x323AF).contains($0.value)
        }
        let wordBoundaries = !hasCJK && characters.contains { $0.isWhitespace }
        let base = lineStartMs ?? words[0].startMs
        var frames: [LockScreenKaraokeFrame] = []
        frames.reserveCapacity(words.count)
        var revealed = 0
        var cursor = 0

        for word in words {
            let wordStart = cursor
            cursor += word.text.count
            if !wordBoundaries {
                revealed = cursor
                append(
                    LockScreenKaraokeFrame(
                        offsetMs: max(0, word.startMs - base),
                        revealedCharacters: revealed
                    ),
                    to: &frames
                )
                continue
            }
            // 整词：跳过词首空白，量到下一个空白。帧里存的是"亮到第几个字符"，
            // 词尾空格不亮（看不见），下一词的首帧会把它一起带过去。
            var head = wordStart
            while head < cursor, characters[head].isWhitespace { head += 1 }
            // A standalone whitespace token must not reveal the next word early.
            guard head < cursor else { continue }
            var end = head
            while end < characters.count, !characters[end].isWhitespace { end += 1 }
            guard end > head, end > revealed else { continue }
            revealed = end
            append(
                LockScreenKaraokeFrame(
                    offsetMs: max(0, word.startMs - base),
                    revealedCharacters: revealed
                ),
                to: &frames
            )
        }

        // 第一帧要落在 0：调度器在换行那一刻换片段，动画就从 0 开始放。
        guard frames.count >= 2 else { return nil }
        if frames[0].offsetMs != 0 {
            frames.insert(
                LockScreenKaraokeFrame(offsetMs: 0, revealedCharacters: 0),
                at: 0
            )
        }
        return frames
    }

    /// 追加一帧：同一毫秒合并（留**后来**那个字符数）、时间倒退的丢掉。
    ///
    /// 两帧同一时间戳会被 AVAssetWriter 拒掉，而且看起来也只会亮前一帧。
    private static func append(
        _ frame: LockScreenKaraokeFrame,
        to frames: inout [LockScreenKaraokeFrame]
    ) {
        if let last = frames.last, last.offsetMs == frame.offsetMs {
            frames[frames.count - 1] = frame
            return
        }
        if let last = frames.last, frame.offsetMs < last.offsetMs { return }
        frames.append(frame)
    }

    /// 这一行唱到 `offsetMs`（相对行首）时已经亮到第几个字符。
    ///
    /// 系统来要视频的时机不由我们决定：锁屏重新亮起、暂停后恢复、切回锁屏都会再要一次，
    /// 而那时这一行往往已经唱到中间了。用它把"第 0 帧"换算成"现在这一刻"。
    static func revealedCharacters(
        atMs offsetMs: Int,
        in frames: [LockScreenKaraokeFrame]
    ) -> Int {
        var revealed = 0
        for frame in frames where frame.offsetMs <= offsetMs {
            revealed = frame.revealedCharacters
        }
        return revealed
    }

    /// 把整行的帧表挪到"从 `offsetMs` 开始唱"：第 0 帧 = 已经亮到的字符，后面的帧按剩余
    /// 时间平移。`nil` = 这一行已经唱完（调用方改成单帧：整行亮着，不要从第一个字重播）。
    static func rebased(
        _ frames: [LockScreenKaraokeFrame],
        fromMs offsetMs: Int
    ) -> [LockScreenKaraokeFrame]? {
        guard frames.count >= 2, offsetMs > 0 else { return frames }
        let remaining = frames
            .filter { $0.offsetMs > offsetMs }
            .map {
                LockScreenKaraokeFrame(
                    offsetMs: $0.offsetMs - offsetMs,
                    revealedCharacters: $0.revealedCharacters
                )
            }
        guard !remaining.isEmpty else { return nil }
        let revealed = revealedCharacters(atMs: offsetMs, in: frames)
        return [LockScreenKaraokeFrame(offsetMs: 0, revealedCharacters: revealed)] + remaining
    }

    /// 停住的那一帧。单帧 = 这一段片子不会自己再亮 —— 暂停和"本行已经唱完"用它替换动画，
    /// 否则系统会把整段循环播放，逐词又从第一个字亮一遍。
    static func frozen(revealedCharacters: Int) -> [LockScreenKaraokeFrame] {
        [LockScreenKaraokeFrame(offsetMs: 0, revealedCharacters: max(0, revealedCharacters))]
    }

    /// 两张帧表并成一张（对唱叠句用）。
    ///
    /// 时间取并集；每一句"亮到第几个字符"取该时刻之前**最近**的那一帧（还没开始就是 0）。
    /// 两张表都必须换算到**同一个起点**之后才传进来：另一个声部往往先开口，它的帧偏移
    /// 会是负数（这一段开始前就唱掉的词），这里会把它们算进 0 那一帧的已亮字符数。
    ///
    /// 任何一边少于两帧（没有真正的逐词数据）就返回 nil，调用方退回只画当前句。
    static func combinedFrames(
        line: [LockScreenKaraokeFrame],
        companion: [LockScreenKaraokeFrame]
    ) -> [LockScreenKaraokePairFrame]? {
        guard line.count >= 2, companion.count >= 2 else { return nil }
        let offsets = Set(
            [0] + (line.map(\.offsetMs) + companion.map(\.offsetMs)).filter { $0 >= 0 }
        ).sorted()
        guard offsets.count >= 2 else { return nil }

        var pair: [LockScreenKaraokePairFrame] = []
        pair.reserveCapacity(offsets.count)
        var lineIndex = 0
        var companionIndex = 0
        var lineRevealed = 0
        var companionRevealed = 0
        for offset in offsets {
            while lineIndex < line.count, line[lineIndex].offsetMs <= offset {
                lineRevealed = line[lineIndex].revealedCharacters
                lineIndex += 1
            }
            while companionIndex < companion.count,
                  companion[companionIndex].offsetMs <= offset {
                companionRevealed = companion[companionIndex].revealedCharacters
                companionIndex += 1
            }
            pair.append(
                LockScreenKaraokePairFrame(
                    offsetMs: offset,
                    lineCharacters: lineRevealed,
                    companionCharacters: companionRevealed
                )
            )
        }
        return pair
    }
}
