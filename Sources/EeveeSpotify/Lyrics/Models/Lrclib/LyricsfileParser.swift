import Foundation

/// LRCLIB 记录的 `lyricsfile`：一份 YAML，`lines:` 下面是逐行条目，每行有
/// `start_ms` / `end_ms` 与 `words:`（词各自的 `start_ms`，没有结束时间）。
///
/// 为什么手写而不上 YAML 库：只认 LRCLIB 生成器这一种形状，几十行就够；
/// 而且本文件必须**只依赖 Foundation**，才能进 `Tests/` 单独编译（本机没有 Swift 工具链，
/// CI 那一步是它打包之前唯一被真编译过的地方）。
enum LyricsfileParser {

    struct Line {
        var text: String
        var startMs: Int
        var words: [(text: String, startMs: Int)] = []
    }

    /// 行文本的比较形态：去首尾空白、小写、连续空白压成一个。
    ///
    /// 逐行配对用它 —— 两边是同一份歌词的两份记录，差别只在大小写与空格。
    static func normalizedText(_ text: String) -> String {
        text
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    static func lines(from yaml: String) -> [Line] {
        var parsed: [Line] = []
        var inLinesList = false
        var inWords = false

        for rawLine in yaml.components(separatedBy: "\n") {
            if !inLinesList {
                if rawLine.trimmingCharacters(in: .whitespaces) == "lines:" {
                    inLinesList = true
                }
                continue
            }

            // 顶格的 `- ` 是新的一行歌词（缩进的那些才是词）。
            if rawLine.hasPrefix("- ") || (rawLine.hasPrefix("-") && rawLine.count == 1) {
                let body = rawLine.hasPrefix("- ") ? String(rawLine.dropFirst(2)) : ""

                guard body.hasPrefix("text:") else { continue }

                parsed.append(Line(
                    text: scalar(String(body.dropFirst("text:".count))),
                    startMs: 0
                ))
                inWords = false
                continue
            }

            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("- ") {
                let body = String(trimmed.dropFirst(2))

                guard body.hasPrefix("text:"), !parsed.isEmpty else { continue }

                parsed[parsed.count - 1].words.append((
                    text: scalar(String(body.dropFirst("text:".count))),
                    startMs: 0
                ))
                continue
            }

            if trimmed == "words:" {
                inWords = true
                continue
            }

            if trimmed.hasPrefix("start_ms:"), !parsed.isEmpty {
                let value = Int(trimmed.dropFirst("start_ms:".count)
                    .trimmingCharacters(in: .whitespaces)) ?? 0

                // `words:` 之后、且已经有词条目 ⇒ 这个 `start_ms` 是**上一个词**的；
                // 否则是这一行自己的。
                if inWords, !parsed[parsed.count - 1].words.isEmpty {
                    parsed[parsed.count - 1].words[parsed[parsed.count - 1].words.count - 1].startMs = value
                } else {
                    parsed[parsed.count - 1].startMs = value
                }
            }
        }

        return parsed
    }

    /// 读一个 YAML 标量：单引号（`''` 表示一个撇号）、双引号（反斜杠转义，含 LRCLIB
    /// 生成器会写的 `\'`）、或裸文本。引号**外面**的空白去掉，引号**里面**的保留
    /// （词的尾随空格是原文的一部分）。
    static func scalar(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespaces)

        if value.hasPrefix("'"), value.hasSuffix("'"), value.count >= 2 {
            return String(value.dropFirst().dropLast())
                .replacingOccurrences(of: "''", with: "'")
        }

        if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
            var result = ""
            var iterator = value.dropFirst().dropLast().makeIterator()
            var escaped = false

            while let character = iterator.next() {
                if escaped {
                    switch character {
                    case "n": result.append("\n")
                    case "t": result.append("\t")
                    default: result.append(character)
                    }
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else {
                    result.append(character)
                }
            }

            if escaped {
                result.append("\\")
            }

            return result
        }

        return value
    }
}
