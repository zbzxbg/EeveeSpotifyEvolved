import Foundation

// 歌词逐行释义（Genius referents）的解析与行匹配回归测试（纯 Foundation，不联网）。
//
// 跑法（需要 Swift 工具链；本仓库本机没有，所以由 CI 跑）：
//   swiftc Sources/EeveeSpotify/Artists/ArtistReleaseDisambiguation.swift \
//          Sources/EeveeSpotify/Lyrics/Meanings/LyricsMeanings.swift \
//          Tests/LyricsMeanings/main.swift \
//          -o /tmp/lyrics-meanings-tests && /tmp/lyrics-meanings-tests

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError("FAIL: \(message)") }
}

// MARK: - referents 解析

let referentsJSON = """
{
  "meta": { "status": 200 },
  "response": {
    "referents": [
      {
        "id": 1,
        "fragment": "and the walls kept tumbling down",
        "annotations": [
          {
            "id": 9001,
            "verified": true,
            "authors": [{ "user": { "name": "Bastille" } }],
            "body": { "dom": "<p>This is about the 2011 riots.<br>He wrote it in one night.</p>" }
          }
        ]
      },
      {
        "id": 2,
        "fragment": "romanos &amp; kings",
        "annotations": [
          {
            "id": 9002,
            "verified": false,
            "authors": [{ "user": { "name": "someone" } }],
            "body": { "dom": "<p>Two households, both alike in dignity.</p>" }
          }
        ]
      },
      {
        "id": 3,
        "fragment": "no annotation yet",
        "annotations": []
      },
      {
        "id": 4,
        "fragment": "written later",
        "annotations": [
          { "id": 9003, "verified": true, "body": { "dom": "" } }
        ]
      }
    ]
  }
}
"""

let parsed = LyricsMeanings.meanings(fromReferents: Data(referentsJSON.utf8))
require(parsed.count == 2, "only the entries with readable text survive, got \(parsed.count)")
require(parsed[0].identifier == "9001", "the annotation id is kept")
require(parsed[0].artistVerified, "verified annotations are flagged")
require(parsed[0].author == "Bastille", "the author name comes from authors[].user.name")
require(
    parsed[0].body == "This is about the 2011 riots. He wrote it in one night.",
    "the DOM is flattened, <br> splits the paragraphs, and tags are dropped: \(parsed[0].body)"
)

require(parsed[1].identifier == "9002", "unverified annotations are kept too, one tier lower")
require(parsed[1].fragment == "romanos & kings", "HTML entities in the fragment are decoded")
require(parsed[1].artistVerified == false, "unverified annotations stay unverified")

require(
    LyricsMeanings.meanings(fromReferents: Data("not json".utf8)).isEmpty,
    "a body that is not JSON yields nothing"
)

// 线上 `body.dom` 是富文本树（`{tag, children}`），不是 HTML 串。
let richTextJSON = """
{
  "response": {
    "referents": [
      {
        "id": 5,
        "fragment": "I used to think I was smart\\nBut you made me look so naive",
        "annotations": [
          {
            "id": 9005,
            "verified": false,
            "body": {
              "dom": {
                "tag": "root",
                "children": [
                  {
                    "tag": "p",
                    "children": [
                      "Self-deprecation runs through her music, for example in ",
                      { "tag": "a", "children": "“brutal”" },
                      " on the first album."
                    ]
                  }
                ]
              }
            }
          }
        ]
      }
    ]
  }
}
"""

let richParsed = LyricsMeanings.meanings(fromReferents: Data(richTextJSON.utf8))
require(richParsed.count == 1, "a rich-text body still yields an annotation, got \(richParsed.count)")
require(
    richParsed[0].body
        == "Self-deprecation runs through her music, for example in “brutal” on the first album.",
    "the rich-text tree is flattened into one line: \(richParsed[0].body.isEmpty ? "<empty>" : richParsed[0].body)"
)
require(
    richParsed[0].fragment.contains("\n"),
    "a multi-line fragment keeps its line break for the line matcher"
)

// MARK: - 多注解 / 审核状态 / 分页计数

// 同一句挂多条解释时全收；被删、被否决的整条丢。三者混在同一个 referent 上，
// 才测得出"按 annotation 逐条判"与"按 referent 整体判"的差别。
let multiAnnotationJSON = """
{
  "response": {
    "referents": [
      {
        "id": 11,
        "fragment": "two households",
        "annotations": [
          { "id": 9101, "verified": false, "body": { "dom": "<p>first</p>" } },
          { "id": 9102, "verified": true, "body": { "dom": "<p>second</p>" } },
          { "id": 9103, "deleted": true, "body": { "dom": "<p>deleted</p>" } },
          { "id": 9104, "state": "rejected", "body": { "dom": "<p>rejected</p>" } }
        ]
      },
      {
        "id": 12,
        "fragment": "in fair verona",
        "annotations": [
          { "id": 9105, "body": { "dom": "<p>third</p>" } }
        ]
      }
    ]
  }
}
"""

let multiPage = LyricsMeanings.page(fromReferents: Data(multiAnnotationJSON.utf8))
require(multiPage.referentCount == 2, "the raw referent count drives pagination: \(multiPage.referentCount)")
require(
    multiPage.meanings.count == 3,
    "every readable annotation survives, deleted / rejected ones are dropped: \(multiPage.meanings.count)"
)
require(
    multiPage.meanings.map(\.identifier) == ["9101", "9102", "9105"],
    "each annotation keeps its own id, in order: \(multiPage.meanings.map(\.identifier))"
)
require(
    multiPage.meanings[1].artistVerified,
    "the verified flag is read per annotation, not per referent"
)

// MARK: - 行匹配

let lines = [
    "I had a dream",
    "and the walls kept tumbling down",
    "in the city that we love",
    "and the walls kept tumbling down",
    "romanos & kings are playing",
    "ashes to ashes",
]

let meanings = [
    LyricMeaning(identifier: "a", fragment: "walls kept tumbling", body: "one", author: nil, artistVerified: false),
    LyricMeaning(identifier: "b", fragment: "romanos & kings", body: "two", author: nil, artistVerified: true),
    LyricMeaning(identifier: "c", fragment: "a", body: "three", author: nil, artistVerified: false),
    LyricMeaning(identifier: "d", fragment: "not in this song at all", body: "four", author: nil, artistVerified: false),
]

let byLine = LyricsMeanings.associate(meanings, withLines: lines)
require(byLine[1]?.map(\.identifier) == ["a"], "a partial fragment lands on its line")
require(byLine[3] == nil, "a fragment that repeats is not attached to every occurrence")
require(byLine[4]?.map(\.identifier) == ["b"], "the entity in the lyric line does not stop the match")
require(byLine.values.flatMap { $0 }.contains(where: { $0.identifier == "c" }) == false,
        "a one-letter fragment is too weak to attach")
require(byLine.values.flatMap { $0 }.contains(where: { $0.identifier == "d" }) == false,
        "a fragment from another song attaches nowhere")

// 同一行挂两条：都留着，顺序按输入顺序。
let stacked = LyricsMeanings.associate(
    [
        LyricMeaning(identifier: "x", fragment: "I had a dream", body: "x", author: nil, artistVerified: false),
        LyricMeaning(identifier: "y", fragment: "had a dream", body: "y", author: nil, artistVerified: false),
    ],
    withLines: lines
)
require(stacked[0]?.map(\.identifier) == ["x", "y"], "two annotations on one line both stay, in order")

// 覆盖两行的 referent：整段对不上任何一行，要退到逐行去对。
let spanning = LyricsMeanings.associate(
    [
        LyricMeaning(
            identifier: "s",
            fragment: "I had a dream\nashes to ashes",
            body: "s",
            author: nil,
            artistVerified: false
        )
    ],
    withLines: lines
)
require(
    spanning[0]?.map(\.identifier) == ["s"],
    "a fragment spanning two lines lands on the first line it matches"
)


// MARK: - 搜歌 → id

let searchJSON = """
{"response":{"sections":[{"hits":[
  {"result":{"id":11,"title":"Pompeii (Live)"}},
  {"result":{"id":12,"title":"Pompeii"}}
]}]}}
"""

require(
    LyricsMeanings.songID(fromSearch: Data(searchJSON.utf8), title: "Pompeii") == 12,
    "the exact title wins over an earlier live version"
)
require(
    LyricsMeanings.songID(fromSearch: Data(searchJSON.utf8), title: "Another Song") == nil,
    "a title that appears in no hit yields no id"
)
require(
    LyricsMeanings.songID(fromSearch: Data("{}".utf8), title: "Pompeii") == nil,
    "a body without sections yields no id"
)

// 带 `(feat. …)` 的标题：Genius 的正主没有这段后缀，而前排往往是译文条目。
let featJSON = """
{"response":{"sections":[{"hits":[
  {"result":{"id":31,"title":"Taylor Swift - Fortnight ft. Post Malone (Traducción al Español)","primary_artist":{"name":"Genius Traducciones al Español"}}},
  {"result":{"id":32,"title":"Fortnight (Srpski Prevod)","primary_artist":{"name":"Genius srpski prevodi"}}},
  {"result":{"id":33,"title":"Fortnight","primary_artist":{"name":"Taylor Swift"}}}
]}]}}
"""
require(
    LyricsMeanings.songID(
        fromSearch: Data(featJSON.utf8),
        title: "Fortnight (feat. Post Malone)",
        artist: "Taylor Swift"
    ) == 33,
    "a feat. suffix in the Spotify title does not pick a translation entry"
)
require(
    LyricsMeanings.titleKey("Fortnight (feat. Post Malone)") == "fortnight",
    "the title key drops the bracketed feat. part"
)

print("lyrics meanings: all checks passed")
