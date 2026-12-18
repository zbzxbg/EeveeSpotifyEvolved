import Foundation

/// 歌词源返回 HTTP 429 时的统一错误。
struct LyricsRequestLimitError: Error, CustomStringConvertible {
    var description: String { "lyrics provider rate limited (HTTP 429)" }
}

/// 各歌词源的 429 冷却记录。
///
/// 只用于跳过自动优选里的重复请求与后台预取：用户显式选择的单一来源仍会照常请求，
/// 避免把一次限流误判成持续不可用。冷却只存在进程内，重启后清空。
enum LyricsSourceCooldown {
    static let rateLimitCooldown: TimeInterval = 300

    private static let lock = NSLock()
    private static var limitedAt: [Int: Date] = [:]

    static func recordRateLimit(for source: LyricsSource, at date: Date = Date()) {
        lock.lock()
        limitedAt[source.rawValue] = date
        lock.unlock()
    }

    static func remaining(for source: LyricsSource, at date: Date = Date()) -> TimeInterval {
        lock.lock()
        let recorded = limitedAt[source.rawValue]
        lock.unlock()
        guard let recorded else { return 0 }
        return max(0, rateLimitCooldown - date.timeIntervalSince(recorded))
    }

    static func isCoolingDown(_ source: LyricsSource, at date: Date = Date()) -> Bool {
        remaining(for: source, at: date) > 0
    }

    static func clear(_ source: LyricsSource) {
        lock.lock()
        limitedAt[source.rawValue] = nil
        lock.unlock()
    }
}
