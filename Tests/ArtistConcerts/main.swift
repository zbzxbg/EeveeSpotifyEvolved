import Foundation

// 「巡演」卡片的解析与消歧回归测试（纯 Foundation，不联网）。
//
// 跑法（需要 Swift 工具链；本仓库本机没有，所以由 CI 跑）：
//   swiftc Sources/EeveeSpotify/Artists/ArtistReleaseDisambiguation.swift \
//          Sources/EeveeSpotify/Artists/ArtistConcerts.swift \
//          Tests/ArtistConcerts/main.swift \
//          -o /tmp/artist-concerts-tests && /tmp/artist-concerts-tests

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError("FAIL: \(message)") }
}

// MARK: - 搜索页 → 艺人 id

let searchHTML = """
<html><body>
  <a href="/artists/111111">Someone Else</a>
  <a href="https://www.songkick.com/artists/222222">Luz Roja &amp; Friends</a>
  <a href="/artists/333333">LUZ ROJA</a>
</body></html>
"""

require(
    ArtistConcerts.artistID(inSearchHTML: searchHTML, artist: "Luz Roja") == "333333",
    "an exact name match must win over the earlier, unrelated result"
)
require(
    ArtistConcerts.artistID(inSearchHTML: searchHTML, artist: "Luz Roja & Friends") == "222222",
    "HTML entities are decoded before comparing"
)
require(
    ArtistConcerts.artistID(inSearchHTML: searchHTML, artist: "Nobody Here") == nil,
    "an artist that is not on the page must not borrow someone else's id"
)
require(
    ArtistConcerts.artistID(inSearchHTML: "<html></html>", artist: "Luz Roja") == nil,
    "an empty page yields no id"
)

// Songkick 的链接带 slug（`/artists/217815-taylor-swift`）：只认 `<id>"` 会把整页链接漏光。
let slugSearchHTML = """
<html><body>
  <a href="/artists/444444-olivia-rodrigo"><span class="name">Olivia Rodrigo</span></a>
  <a href="https://www.songkick.com/artists/555555-some-other-act">Some Other Act</a>
</body></html>
"""
require(
    ArtistConcerts.artistID(inSearchHTML: slugSearchHTML, artist: "Olivia Rodrigo") == "444444",
    "an artist link with a slug still yields the numeric id"
)

// MARK: - 日历页 → 演出

let now = ISO8601DateFormatter().date(from: "2026-12-11T00:00:00Z")!

let calendarHTML = """
<html><body>
<script type="application/ld+json">
{
  "@context": "https://schema.org",
  "@graph": [
    {
      "@type": "MusicEvent",
      "name": "Luz Roja &amp; Friends",
      "url": "https://www.songkick.com/concerts/1001",
      "startDate": "2026-12-20T20:00:00+0800",
      "eventStatus": "https://schema.org/EventScheduled",
      "location": {
        "@type": "Place",
        "name": "MAO Livehouse",
        "address": { "@type": "PostalAddress", "addressLocality": "Shanghai" }
      },
      "offers": [{ "@type": "Offer", "url": "https://tickets.example/1001" }]
    },
    {
      "@type": "MusicEvent",
      "name": "Luz Roja",
      "url": "https://www.songkick.com/concerts/1002",
      "startDate": "2026-11-01T19:30:00+0800",
      "location": { "@type": "Place", "name": "Old Hall", "address": "Beijing" }
    }
  ]
}
</script>
<script type="application/ld+json">
[
  {
    "@type": "MusicEvent",
    "name": "Luz Roja",
    "url": "https://www.songkick.com/concerts/1003",
    "startDate": "2027-01-09",
    "eventStatus": "https://schema.org/EventCancelled",
    "location": { "@type": "Place", "name": "Neon Space" }
  },
  {
    "@type": "MusicEvent",
    "name": "Duplicate Of 1001",
    "url": "https://www.songkick.com/concerts/1001",
    "startDate": "2026-12-20T20:00:00+0800"
  }
]
</script>
</body></html>
"""

let concerts = ArtistConcerts.concerts(inCalendarHTML: calendarHTML, now: now)
require(concerts.count == 2, "the past show and the duplicate are dropped, got \(concerts.count)")
require(concerts[0].identifier.hasSuffix("1001"), "the soonest show comes first")
require(concerts[0].name == "Luz Roja & Friends", "entities in the event name are decoded")
require(concerts[0].venue == "MAO Livehouse", "the place name is the venue")
require(concerts[0].city == "Shanghai", "the city comes from addressLocality")
require(concerts[0].ticketURL?.absoluteString == "https://tickets.example/1001", "the offer url is the ticket link")
require(concerts[0].cancelled == false, "a scheduled show is not cancelled")

require(concerts[1].identifier.hasSuffix("1003"), "the second show is the cancelled one")
require(concerts[1].cancelled, "EventCancelled is carried through")
require(concerts[1].city == nil, "no address means no city")
require(concerts[1].ticketURL == nil, "no offers means no ticket link")

// 只认 MusicEvent：别的 ld+json（Organization / BreadcrumbList）不参与。
let otherHTML = """
<script type="application/ld+json">{"@type":"Organization","name":"Songkick"}</script>
"""
require(
    ArtistConcerts.concerts(inCalendarHTML: otherHTML, now: now).isEmpty,
    "non-event JSON-LD is ignored"
)

// MARK: - 日期

require(ArtistConcerts.parseDate("2026-12-20T20:00:00+0800") != nil, "ISO 8601 with an offset")
require(ArtistConcerts.parseDate("2027-01-09") != nil, "a bare day")
require(ArtistConcerts.parseDate("20/12/2026") == nil, "an unknown shape stays unparsed")
require(
    ArtistConcerts.parseDate("2026-12-20T20:00:00.500+0800") != nil,
    "fractional seconds are accepted"
)
require(
    ArtistConcerts.parseDate("2026-12-20T20:00:00") != nil,
    "a start date without a time zone is accepted"
)

// 日历页现在的 `startDate` 一律不带时区 ⇒ 这一条断了整页演出都会被丢光。
let untimedHTML = """
<script type="application/ld+json">
{
  "@type": "MusicEvent",
  "name": "Luz Roja",
  "url": "https://www.songkick.com/concerts/2001",
  "startDate": "2026-12-20T20:00:00",
  "location": { "@type": "Place", "name": "MAO Livehouse", "address": { "addressLocality": "Shanghai" } }
}
</script>
"""
require(
    ArtistConcerts.concerts(inCalendarHTML: untimedHTML, now: now).count == 1,
    "a show whose startDate has no time zone survives parsing"
)

print("artist concerts: all checks passed")
