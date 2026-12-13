import Foundation

// 本地曲目的两个纯函数：从文件名拆「艺人 - 歌名」，以及合成曲目 id。
//
// 跑法（需要 Swift 工具链）：
//   swiftc Tests/LocalTrackNaming/main.swift \
//          Sources/EeveeSpotify/LocalFiles/LocalTrackNaming.swift \
//          -o local-track-naming-tests && ./local-track-naming-tests
//
// 读文件标签那半（`LocalTrackMetadata`）依赖 AVFoundation / UIKit，进不了这个目标，
// 所以这里钉的是它下游用到的两个约定：
//   · 拆出来的两侧都必须非空，拿不准（多段分隔符）就返回 nil，让调用方继续用整串；
//   · 合成 id 对同一个键稳定、长度 22、字符集是纯 base62 —— 缓存键与 Spotify 自己的
//     id 同形，日志里也认得出来。

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError("FAIL: \(message)") }
}

// MARK: - 文件名拆分

let hyphen = LocalTrackNaming.splitArtistTitle("bxkq和AVARU - VAI DESCENDO")
require(hyphen?.artist == "bxkq和AVARU", "half-width separator splits the artist")
require(hyphen?.title == "VAI DESCENDO", "half-width separator splits the title")

let enDash = LocalTrackNaming.splitArtistTitle("Ado – 唱")
require(enDash?.artist == "Ado", "en dash is a separator too")
require(enDash?.title == "唱", "en dash keeps the title intact")

let emDash = LocalTrackNaming.splitArtistTitle("KuroUsa — 千本桜")
require(emDash?.artist == "KuroUsa", "em dash is a separator too")
require(emDash?.title == "千本桜", "em dash keeps the title intact")

let fullWidth = LocalTrackNaming.splitArtistTitle("ゆある － アイムピープル")
require(fullWidth?.artist == "ゆある", "full-width hyphen is a separator too")

require(
    LocalTrackNaming.splitArtistTitle("Love - Reprise - Live") == nil,
    "two separators are ambiguous and must not be guessed"
)
require(
    LocalTrackNaming.splitArtistTitle(" - VAI DESCENDO") == nil,
    "an empty artist side is not a split"
)
require(
    LocalTrackNaming.splitArtistTitle("VAI DESCENDO") == nil,
    "a name without a separator is not a split"
)
require(LocalTrackNaming.splitArtistTitle("   ") == nil, "blank input is not a split")

// MARK: - 合成 id

let path = "/var/mobile/Containers/Data/Application/AAAA/Library/Spotify/local/VAI DESCENDO.m4a"
let identifier = LocalTrackNaming.syntheticIdentifier(for: path)

require(identifier.count == 22, "the synthetic id matches Spotify's 22-character id length")
require(
    identifier == LocalTrackNaming.syntheticIdentifier(for: path),
    "the same path always hashes to the same id"
)
require(
    identifier != LocalTrackNaming.syntheticIdentifier(for: path + ".copy"),
    "two different files do not share an id"
)
require(
    identifier != LocalTrackNaming.syntheticIdentifier(for: "bxkq和AVARU - VAI DESCENDO"),
    "a URI key and a path key are different keys"
)

let allowed = CharacterSet(charactersIn: "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
require(
    identifier.unicodeScalars.allSatisfy { allowed.contains($0) },
    "the synthetic id stays inside base62"
)
require(
    !identifier.contains("=") && !identifier.contains("+") && !identifier.contains("/")
        && !identifier.contains("-") && !identifier.contains("_"),
    "base64 padding and the characters outside base62 are gone"
)

print("LocalTrackNaming: all checks passed")
