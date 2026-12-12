import Foundation

// MARK: - AMLL 整行罗马字 → 逐词分组
//
// 三条路，按顺序试：
//
// ① **侧轨自带逐片计时**（`<transliterations><text for="L1"><span begin end>…`）：
//    每个 span 的时间与主词 span 同源，直接按重叠把片段挂到词上（`timedGroups`）。
//    不需要拿本地读音去猜 —— 官方写 `nan`、本地读 `nani` 也照样对得上。
// ② 行内的 `x-roman` 是**整行一条、不带时间**（`<span ttm:role="x-roman">daitan futeki ni
//    haikara kakumei</span>`），于是把整行罗马字按**原文分词**切成逐词组：
//
// 1. 分词用 `String.japaneseRomajiChunks()`（与本地罗马化同一条 CFStringTokenizer 路径），
//    每个 chunk 有原文区间与自己的罗马字；
// 2. 先把两边的**写法**归一（macron 长音 ↔ ASCII 双元音、`ou`/`oo`、b/p/m 前的拨音
//    `m` ↔ `n`），归一后字母序列一致时按 chunk 的字母数从官方串里切出对应片段，
//    **文本仍用官方那份**；
// 3. 归一后仍对不上（`磊々` 这类字被读成另一个词）时，按**音拍数**把官方 token 分给各
//    chunk：要求存在"连续切分"使每个 chunk 的音拍数正好等于它拿到的 token 之和；
// 4. 连 token 边界也对不上（官方 `utage` ↔ 本地 `en`、官方一个 `kanaiyo` ↔ 本地
//    `kana` + `iyo`，且官方 token 数不多于本地分词数）时，改成**整段对齐**：两边的
//    序列切成同样多段、每段音拍总数尽量接近（`chunkGroupsByBestFit`），段内再按音拍
//    比例分文本；
// 5. 每个 chunk 的文本挂到它覆盖的**第一个词**上（`words` 是 AMLL 的音节时间轴），
//    其余词留空。渲染层按词的时间点亮，效果就是「整词跟唱」；组文本拼起来仍等于官方整行。
//
// 非日语没有日文分词：退化成"按空格切词，词数 == `words` 数才用"。都不成立时返回 nil，
// 调用方保持原来的静态画法。
//
// ⚠️ 输出数组的长度恒等于 `words.count`，组文本可以为空（只在该词不在任何 chunk 起点时）。
// 渲染层（`LyricLinesAdapter.romanizationSyllables`）会跳过空组，但要求组数 == 词数。
enum AmllRomanizationWords {

    /// 一个原文分词：`range` 是原文（`words` 拼起来的那行）的 UTF-16 区间。
    struct Chunk {
        var range: NSRange
        var romaji: String
    }

    /// 官方罗马音的一个**带时间**片段（TTML 侧轨的 `<span begin end>`）。
    struct TimedSpan {
        var text: String
        var startMs: Int
        var endMs: Int
    }

    /// 官方罗马字自带逐片计时时，按时间把片段挂到词上（精确映射，优先于 `groups`）。
    ///
    /// 侧轨的 span 与主词 span 的时间同源，所以这里**不解文本**：官方写 `nan`、本地读
    /// `nani` 也不影响。一个片段挂在重叠最长的那个词上；标点词没有对应片段，留空组。
    static func timedGroups(words: [LyricsWordDto], spans: [TimedSpan]) -> [String]? {
        guard !words.isEmpty, !spans.isEmpty else { return nil }

        var groups = Array(repeating: "", count: words.count)
        var assigned = false

        for span in spans {
            guard span.endMs > span.startMs else { continue }

            var bestIndex: Int?
            var bestOverlap = 0
            for (index, word) in words.enumerated() {
                // 词尾缺失时用下一个词的起点兜底（AMLL 的词一般都有 endMs）。
                let wordEnd = word.endMs
                    ?? (index + 1 < words.count ? words[index + 1].startMs : word.startMs)
                let start = max(span.startMs, word.startMs)
                let end = min(span.endMs, wordEnd)
                guard end > start, end - start > bestOverlap else { continue }
                bestOverlap = end - start
                bestIndex = index
            }
            guard let index = bestIndex else { continue }

            groups[index] += span.text
            assigned = true
        }

        guard assigned else { return nil }
        return groups
    }

    /// 返回每个词一组罗马字；`nil` = 这一行无法可靠切分，保持静态。
    static func groups(
        officialLine: String,
        words: [LyricsWordDto],
        chunks: [Chunk]
    ) -> [String]? {
        let official = officialLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !official.isEmpty, !words.isEmpty else { return nil }

        // 这一行原文里每个词占的 UTF-16 区间（`words` 拼起来 == 原文）。
        var wordRanges: [NSRange] = []
        var wordOffset = 0
        for word in words {
            let length = (word.text as NSString).length
            wordRanges.append(NSRange(location: wordOffset, length: length))
            wordOffset += length
        }

        if let chunked = chunkGroupsByLetters(
            official: official,
            words: words,
            wordRanges: wordRanges,
            chunks: chunks
        ) {
            return chunked
        }
        if let chunked = chunkGroupsByMora(
            official: official,
            words: words,
            wordRanges: wordRanges,
            chunks: chunks
        ) {
            return chunked
        }
        if let chunked = chunkGroupsByBestFit(
            official: official,
            words: words,
            wordRanges: wordRanges,
            chunks: chunks
        ) {
            return chunked
        }
        return tokenGroups(official: official, words: words)
    }

    // MARK: - 官方写法与本地写法的归一

    /// 长音：AMLL 写 macron（`kō`），本地管线一律 ASCII 双元音（`koo`/`kou`）。
    private static let longVowels: [Character: String] = [
        "ā": "aa", "ī": "ii", "ū": "uu", "ē": "ee", "ō": "oo",
    ]

    /// 官方串里参与比较的字母 + 每个字母在**官方串**里的位置（切文本时用后者）。
    ///
    /// 归一的三处都是同一份罗马字的不同写法，不是读音差异：
    /// · 长音 macron ↔ ASCII 双元音（`kō` ↔ `kou`/`koo`）；
    /// · 拨音在 b/p/m 前写作 `m`（`sembon`、`hyakusenremma`），本地一律 `n`；
    /// · `ou` 与 `oo` 都当作长音 o（假名表写 `ou`，汉字读音展开 macron 后是 `oo`）。
    /// 归一后仍不一致（真读了另一个词）才走音拍那条。
    private static func comparableLetters(
        _ text: String
    ) -> (letters: [Character], sources: [String.Index]) {
        var letters: [Character] = []
        var sources: [String.Index] = []
        var previousLetter: Character?
        var index = text.startIndex
        while index < text.endIndex {
            let nextIndex = text.index(after: index)
            let lowered = String(text[index]).lowercased()
            if lowered.count == 1, let single = lowered.first {
                if let expansion = longVowels[single] {
                    for letter in expansion {
                        letters.append(letter)
                        sources.append(index)
                    }
                    previousLetter = expansion.last
                } else if single.isLetter {
                    let ahead: Character? = nextIndex < text.endIndex
                        ? String(text[nextIndex]).lowercased().first
                        : nil
                    if single == "u", previousLetter == "o" {
                        letters.append("o")
                    } else if single == "m", let ahead, "bpm".contains(ahead) {
                        letters.append("n")
                    } else {
                        letters.append(single)
                    }
                    sources.append(index)
                    previousLetter = single
                } else {
                    previousLetter = nil
                }
            } else {
                previousLetter = nil
            }
            index = nextIndex
        }
        return (letters, sources)
    }

    // MARK: - 日文分词路：写法归一后字母对得上

    private static func chunkGroupsByLetters(
        official: String,
        words: [LyricsWordDto],
        wordRanges: [NSRange],
        chunks: [Chunk]
    ) -> [String]? {
        let comparable = comparableLetters(official)
        guard !comparable.letters.isEmpty else { return nil }

        // 只有带字母的 chunk 参与（空白 gap 的 romaji 是空白）。
        var lettersByChunk: [(chunkIndex: Int, text: [Character])] = []
        for (index, chunk) in chunks.enumerated() {
            let letters = comparableLetters(chunk.romaji).letters
            guard !letters.isEmpty else { continue }
            lettersByChunk.append((index, letters))
        }
        guard !lettersByChunk.isEmpty else { return nil }

        let localLetters = lettersByChunk.flatMap { $0.text }
        guard comparable.letters == localLetters else { return nil }

        // 每个 chunk 在"字母序列"里的起止（gap 不占字母）。
        var letterRanges: [(chunkIndex: Int, start: Int, end: Int)] = []
        var cursor = 0
        for item in lettersByChunk {
            letterRanges.append((item.chunkIndex, cursor, cursor + item.text.count))
            cursor += item.text.count
        }

        var groups = Array(repeating: "", count: words.count)
        var lastWordIndex = 0
        for (number, item) in letterRanges.enumerated() {
            let chunk = chunks[item.chunkIndex]
            let wordIndex = firstWordIndex(for: chunk.range, in: wordRanges) ?? lastWordIndex
            guard wordIndex >= 0, wordIndex < groups.count else { return nil }

            let start = comparable.sources[item.start]
            let end = number + 1 < letterRanges.count
                ? comparable.sources[letterRanges[number + 1].start]
                : official.endIndex
            let text = String(official[start..<end])
            groups[wordIndex] += text
            lastWordIndex = wordIndex
        }

        guard groups.contains(where: { !$0.isEmpty }) else { return nil }
        return groups
    }

    // MARK: - 日文分词路：读音不同时按"音拍数"切

    /// 本地分词与官方拼写不一致（读音选择不同，如 `磊々` 的 `rairai` / `ruirui`）时，
    /// 仍按**音拍数**把官方 token 分给各个分词。
    ///
    /// 要求存在一种**连续切分**：每个分词的音拍数正好等于它拿到的那些 token 的音拍之和，
    /// 并且所有 token 都被分完。动态规划找出这种切分；找不到就返回 nil（保持静态）。
    /// 文本仍从官方串里切，所以本地读音不会混进显示。
    private static func chunkGroupsByMora(
        official: String,
        words: [LyricsWordDto],
        wordRanges: [NSRange],
        chunks: [Chunk]
    ) -> [String]? {
        let tokens = tokenRanges(in: official)
        guard !tokens.isEmpty else { return nil }
        let tokenMorae = tokens.map { moraCount(String(official[$0])) }

        var chunksWithMora: [(chunkIndex: Int, mora: Int)] = []
        for (index, chunk) in chunks.enumerated() {
            let mora = moraCount(chunk.romaji)
            guard mora > 0 else { continue }
            chunksWithMora.append((index, mora))
        }
        guard !chunksWithMora.isEmpty else { return nil }

        let chunkCount = chunksWithMora.count
        let tokenCount = tokenMorae.count
        // reachable[c][t]：前 c 个分词正好分掉前 t 个 token。
        var reachable = Array(
            repeating: Array(repeating: false, count: tokenCount + 1),
            count: chunkCount + 1
        )
        var cameFrom = Array(
            repeating: Array(repeating: -1, count: tokenCount + 1),
            count: chunkCount + 1
        )
        reachable[0][0] = true
        for chunkIndex in 0 ..< chunkCount {
            for tokenIndex in 0 ... tokenCount where reachable[chunkIndex][tokenIndex] {
                var sum = 0
                var end = tokenIndex
                while end < tokenCount {
                    sum += tokenMorae[end]
                    end += 1
                    if sum == chunksWithMora[chunkIndex].mora, !reachable[chunkIndex + 1][end] {
                        reachable[chunkIndex + 1][end] = true
                        cameFrom[chunkIndex + 1][end] = tokenIndex
                    }
                    if sum > chunksWithMora[chunkIndex].mora { break }
                }
            }
        }
        guard reachable[chunkCount][tokenCount] else { return nil }

        var bounds = Array(repeating: 0, count: chunkCount + 1)
        bounds[chunkCount] = tokenCount
        var tokenIndex = tokenCount
        for chunkIndex in stride(from: chunkCount, through: 1, by: -1) {
            let from = cameFrom[chunkIndex][tokenIndex]
            guard from >= 0 else { return nil }
            bounds[chunkIndex - 1] = from
            tokenIndex = from
        }

        var groups = Array(repeating: "", count: words.count)
        var lastWordIndex = 0
        for (number, item) in chunksWithMora.enumerated() {
            let chunk = chunks[item.chunkIndex]
            let wordIndex = firstWordIndex(for: chunk.range, in: wordRanges) ?? lastWordIndex
            guard wordIndex >= 0, wordIndex < groups.count else { return nil }

            // 每个分词至少拿到一个 token（DP 只从 `tokenIndex + 1` 起记）。
            // 切片到下**一个**分词的第一个 token 之前（含组尾那个空格），与按字母那条
            // 路的切法一致：组文本拼起来正好是官方整行。
            let start = tokens[bounds[number]].lowerBound
            let end = bounds[number + 1] < tokenCount
                ? tokens[bounds[number + 1]].lowerBound
                : official.endIndex
            groups[wordIndex] += String(official[start..<end])
            lastWordIndex = wordIndex
        }

        guard groups.contains(where: { !$0.isEmpty }) else { return nil }
        return groups
    }

    // MARK: - 日文分词路：整段对齐（读音不同、连 token 边界也不同）

    /// 这一条最多看多少个分词 / token（超过就放弃，长句保持原来的静态画法）。
    ///
    /// 复杂度 O(chunk² × token²)，32×32 是每行几十万次比较、一次性算完；正常一行十来个 token，
    /// 不会走到上限。
    private static let bestFitLimit = 32

    /// 官方行与本地分词**读音不同、token 边界也对不上**时的兜底。
    ///
    /// 上一条（`chunkGroupsByMora`）要求"每个分词的音拍数**正好**等于它拿到的那些 token
    /// 之和"，一旦两边的断词位置不同就整行放弃 —— 汉字词的读音与断词都会遇到这种：
    /// 官方把 `宴` 读成 `utage`（3 拍）、本地读 `en`（2 拍），误差从这里开始往后滚；
    /// 官方把 `kanaiyo` 写成一个 token、本地是 `kana` + `iyo`，token 数少一个。
    ///
    /// ⇒ 这一条把"每个分词一段、每段正好若干 token"放宽成"**两边的序列切成同样多段、
    /// 每段音拍总数尽量接近**"：动态规划取总误差最小的切法，同误差时优先段数更多
    /// （也就是尽量一词一 token）。段内再按音拍比例把文本分给各分词。
    ///
    /// 切不准的地方**不硬切**：一段里有多个分词时，按音拍比例切出来的每一片必须
    /// **开头字母与那个分词自己的读音一致**（见 `piecesMatchLocal`），切在音节中间
    /// （后面是元音、这一片以辅音收尾）也直接放弃 ⇒ 整段文本挂到段里第一个分词，其余留空。
    /// 渲染层跳过空组，所以最坏情况只是"最后那几个词不单独点亮"，不会出现半截音节。
    private static func chunkGroupsByBestFit(
        official: String,
        words: [LyricsWordDto],
        wordRanges: [NSRange],
        chunks: [Chunk]
    ) -> [String]? {
        let tokens = tokenRanges(in: official)
        guard !tokens.isEmpty else { return nil }

        // 空白 gap 的 chunk（读音是空白）不占音拍，也不参与对齐。
        let active = chunks.enumerated().filter { moraCount($0.element.romaji) > 0 }
        guard !active.isEmpty,
              active.count <= bestFitLimit,
              tokens.count <= bestFitLimit else {
            return nil
        }
        // 这条路只处理"本地分词比官方 token 更细"的方向（官方 `kanaiyo` ↔ 本地 `kana` +
        // `iyo`）：token 数不多于分词数，一段一段才对得上。官方 token 更多时，对齐只能把
        // 多个 token 并进一个分词，那是另一个方向的误差、音拍也对不上，不猜。
        guard tokens.count <= active.count else { return nil }

        let chunkMora = active.map { moraCount($0.element.romaji) }
        let tokenMora = tokens.map { moraCount(String(official[$0])) }
        var chunkPrefix = [0]
        for mora in chunkMora { chunkPrefix.append(chunkPrefix[chunkPrefix.count - 1] + mora) }
        var tokenPrefix = [0]
        for mora in tokenMora { tokenPrefix.append(tokenPrefix[tokenPrefix.count - 1] + mora) }

        let chunkCount = chunkMora.count
        let tokenCount = tokenMora.count

        // `cost[i][j]`：前 i 个分词刚好吃掉前 j 个 token 的最小误差。
        var cost = Array(
            repeating: Array(repeating: Double.infinity, count: tokenCount + 1),
            count: chunkCount + 1
        )
        var cameFrom = Array(
            repeating: Array(repeating: (-1, -1), count: tokenCount + 1),
            count: chunkCount + 1
        )
        cost[0][0] = 0
        for chunkEnd in 1...chunkCount {
            for tokenEnd in 1...tokenCount {
                for chunkStart in 0..<chunkEnd {
                    let spanMora = chunkPrefix[chunkEnd] - chunkPrefix[chunkStart]
                    for tokenStart in 0..<tokenEnd {
                        guard cost[chunkStart][tokenStart].isFinite else { continue }
                        let tokenSpan = tokenPrefix[tokenEnd] - tokenPrefix[tokenStart]
                        // 每组 -0.001 是"段数奖励"：音拍误差相同时优先切得更细。
                        // 误差本身是整数，这点偏置只决定平手时谁赢。
                        let candidate = cost[chunkStart][tokenStart]
                            + Double(abs(spanMora - tokenSpan)) - 0.001
                        if candidate < cost[chunkEnd][tokenEnd] {
                            cost[chunkEnd][tokenEnd] = candidate
                            cameFrom[chunkEnd][tokenEnd] = (chunkStart, tokenStart)
                        }
                    }
                }
            }
        }
        guard cost[chunkCount][tokenCount].isFinite else { return nil }

        var spans: [(chunks: Range<Int>, tokens: Range<Int>)] = []
        var chunkEnd = chunkCount
        var tokenEnd = tokenCount
        while chunkEnd > 0, tokenEnd > 0 {
            let previous = cameFrom[chunkEnd][tokenEnd]
            guard previous.0 >= 0 else { return nil }
            spans.append((chunks: previous.0..<chunkEnd, tokens: previous.1..<tokenEnd))
            chunkEnd = previous.0
            tokenEnd = previous.1
        }
        spans.reverse()

        var groups = Array(repeating: "", count: words.count)
        var lastWordIndex = 0
        for span in spans {
            let start = tokens[span.tokens.lowerBound].lowerBound
            let end = span.tokens.upperBound < tokenCount
                ? tokens[span.tokens.upperBound].lowerBound
                : official.endIndex
            let text = String(official[start..<end])

            var pieces: [String]
            if span.chunks.count == 1 {
                pieces = [text]
            } else if span.tokens.count == span.chunks.count {
                // 段内两边数量相同 ⇒ 一个分词一个 token，最自然。
                pieces = (0..<span.tokens.count).map { offset in
                    let tokenIndex = span.tokens.lowerBound + offset
                    let tokenStart = tokens[tokenIndex].lowerBound
                    let tokenStop = tokenIndex + 1 < tokenCount
                        ? tokens[tokenIndex + 1].lowerBound
                        : official.endIndex
                    return String(official[tokenStart..<tokenStop])
                }
            } else {
                let local = span.chunks.map { active[$0].element.romaji }
                let morae = span.chunks.map { chunkMora[$0] }
                let nextStarts = (1..<local.count).map { letter(atStartOf: local[$0]) }
                if let split = splitByMora(text, morae: morae, nextStarts: nextStarts),
                   piecesMatchLocal(split, local: local) {
                    pieces = split
                } else {
                    pieces = [text] + Array(repeating: "", count: local.count - 1)
                }
            }

            for (offset, piece) in pieces.enumerated() where !piece.isEmpty {
                let chunk = active[span.chunks.lowerBound + offset].element
                let wordIndex = firstWordIndex(for: chunk.range, in: wordRanges) ?? lastWordIndex
                guard wordIndex >= 0, wordIndex < groups.count else { return nil }
                groups[wordIndex] += piece
                lastWordIndex = wordIndex
            }
        }

        guard groups.contains(where: { !$0.isEmpty }) else { return nil }
        return groups
    }

    /// 一段官方文本按音拍比例分给段里几个分词；切点切在音节中间时返回 nil。
    ///
    /// 切点候选只有"字符边界"：音拍数最接近目标的优先，其次"切点后的字母 == 下一个分词的
    /// 读音首字母"（这样 `kana`/`iyo` 会切在 `i` 前面，而不是切出 `kan`/`aiyo`），
    /// 最后才按"离按比例算出的字符位置最近"。
    private static func splitByMora(
        _ text: String,
        morae: [Int],
        nextStarts: [String]
    ) -> [String]? {
        let characters = Array(text)
        guard morae.count > 1,
              characters.count >= morae.count,
              !characters.isEmpty else { return nil }
        let total = moraCount(text)
        let localTotal = morae.reduce(0, +)
        guard total > 0, localTotal > 0 else { return nil }

        // 每个字符边界上的累计音拍（`moraCount` 只看字母，前缀长度用字符数即可）。
        var cumulative: [Int] = []
        cumulative.reserveCapacity(characters.count + 1)
        for length in 0...characters.count {
            cumulative.append(moraCount(String(characters[0..<length])))
        }

        let lowered = characters.map { String($0).lowercased() }
        let vowels: Set<String> = ["a", "e", "i", "o", "u", "ā", "ī", "ū", "ē", "ō"]

        var pieces: [String] = []
        var previous = 0
        var accumulated = 0
        for index in 0..<(morae.count - 1) {
            guard previous < characters.count else { return nil }
            accumulated += morae[index]
            let target = Double(accumulated) * Double(total) / Double(localTotal)
            let expected = Double(characters.count) * Double(accumulated) / Double(localTotal)
            let wanted = index < nextStarts.count ? nextStarts[index] : ""

            var best = -1
            var bestScore: (Double, Int, Double)?
            for cut in (previous + 1)...characters.count {
                let next = cut < characters.count ? lowered[cut] : " "
                let matches = (!wanted.isEmpty && next == wanted) ? 0 : 1
                let score = (
                    abs(Double(cumulative[cut]) - target),
                    matches,
                    abs(Double(cut) - expected)
                )
                if let current = bestScore, !(score < current) { continue }
                bestScore = score
                best = cut
            }
            guard best > previous, best <= characters.count else { return nil }

            // 切在音节中间（后面是元音，而这一片以辅音收尾、也不是 ん/っ）⇒ 整段放弃。
            let nextCharacter = best < characters.count ? lowered[best] : " "
            let lastCharacter = lowered[best - 1]
            if vowels.contains(nextCharacter),
               !vowels.contains(lastCharacter),
               lastCharacter != "n",
               lastCharacter != "m" {
                return nil
            }

            pieces.append(String(characters[previous..<best]))
            previous = best
        }
        pieces.append(String(characters[previous...]))
        return pieces
    }

    /// 段内切出来的每一片，**开头字母**必须与那个分词自己的读音开头一致。
    ///
    /// `kana` / `iyo` 这种切出来的就是同一个词；而两边读音完全不同的段（本地 `futarin`、
    /// 官方 `sanzensekai`）能凑出一个"音拍对得上、词却对不上"的切法 —— 那只是把官方串
    /// 切成两截不相干的字母，不如整段交给第一个分词（宁可少亮几个词，也不切出半截音节）。
    private static func piecesMatchLocal(_ pieces: [String], local: [String]) -> Bool {
        guard pieces.count == local.count else { return false }
        for index in pieces.indices {
            let piece = letter(atStartOf: pieces[index])
            let chunk = letter(atStartOf: local[index])
            if !piece.isEmpty, !chunk.isEmpty, piece != chunk { return false }
        }
        return true
    }

    /// 读音的开头一个字母（大写、空白、标点一律返回空串 ⇒ 不参与"切点字母是否吻合"的比较）。
    private static func letter(atStartOf romaji: String) -> String {
        for character in romaji where !character.isWhitespace {
            let lowered = String(character).lowercased()
            guard lowered.count == 1, let first = lowered.first, first.isLetter else { return "" }
            return lowered
        }
        return ""
    }

    /// 日文罗马字的音拍数（近似）：元音各一拍；长音 macron（`ō`）算两拍；
    /// 拨音一拍（`n`，以及在 b/p/m 前写作 `m` 的那种）；促音（同一个辅音连写）一拍。
    /// 长音符 `ー`、标点与空格不算。
    static func moraCount(_ romaji: String) -> Int {
        let vowels = Set("aeiou")
        let longVowelMarks = Set("āīūēō")
        let letters = Array(romaji.lowercased()).filter { $0.isLetter }
        var count = 0
        for index in letters.indices {
            let character = letters[index]
            let next = index + 1 < letters.count ? letters[index + 1] : nil
            let previous = index > 0 ? letters[index - 1] : nil

            if vowels.contains(character) {
                count += 1
                continue
            }
            if longVowelMarks.contains(character) {
                // `kō` = ko + u：macron 自己就是两拍。
                count += 2
                continue
            }
            if character == "n" || character == "m" {
                // 拨音：后面不是元音/ya 行，或后面紧跟另一个 n/m（`onna` 的第一颗，
                // `remma` 的 m 也是这一档）。
                if let next, next == "n" || next == "m" {
                    count += 1
                } else if next == nil || (!vowels.contains(next!) && next != "y") {
                    count += 1
                }
                continue
            }
            if let previous, previous == character {
                // 促音：同一个辅音连写（kitte / gakkou / maccha）。
                count += 1
            }
        }
        return count
    }

    /// 某个原文区间覆盖到的第一个词；区间落在词间空白/标点上时返回 nil。
    private static func firstWordIndex(for range: NSRange, in wordRanges: [NSRange]) -> Int? {
        guard range.length > 0 else { return nil }
        for (index, wordRange) in wordRanges.enumerated()
        where NSIntersectionRange(range, wordRange).length > 0 {
            return index
        }
        return nil
    }

    // MARK: - 通用退路：按空格切词

    private static func tokenRanges(in official: String) -> [Range<String.Index>] {
        var tokens: [Range<String.Index>] = []
        var index = official.startIndex
        while index < official.endIndex {
            while index < official.endIndex, official[index].isWhitespace {
                index = official.index(after: index)
            }
            let start = index
            while index < official.endIndex, !official[index].isWhitespace {
                index = official.index(after: index)
            }
            if start < index { tokens.append(start..<index) }
        }
        return tokens
    }

    private static func tokenGroups(official: String, words: [LyricsWordDto]) -> [String]? {
        let tokens = tokenRanges(in: official)
        guard tokens.count == words.count else { return nil }

        var groups = Array(repeating: "", count: words.count)
        for tokenIndex in tokens.indices {
            let start = tokens[tokenIndex].lowerBound
            let end = tokenIndex + 1 < tokens.count
                ? tokens[tokenIndex + 1].lowerBound
                : official.endIndex
            groups[tokenIndex] = String(official[start..<end])
        }
        return groups
    }
}
