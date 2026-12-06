import CoreGraphics
import Foundation

// 「几何随屏幕尺寸自适应」的回归测试（Foundation + CoreGraphics，不需要 iOS SDK）。
//
// 跑法（需要 Swift 工具链）：
//   swiftc Tests/LayoutGeometry/main.swift \
//          Sources/EeveeSpotify/Design/LayoutGeometry.swift \
//          -o /tmp/layout-geometry-tests && /tmp/layout-geometry-tests
//
// 钉的是「换任何屏幕宽度都不越界、不错位」：
//   · 比例落在 clamp 区间里；
//   · 底排三颗中心严格递增，整颗字形都留在页面宽度内；
//   · frame 是正方形、以 midY 居中；
//   · 迷你条玻璃宽度不超过宿主、不小于 160；
//   · 标签栏只在紧凑宽度让高度，取整方式与旧实现一致（向上取整）。

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError("FAIL: \(message)") }
}

private struct ScreenSize {
    let name: String
    let width: CGFloat
    let height: CGFloat
}

private let sizes: [ScreenSize] = [
    ScreenSize(name: "SE", width: 320, height: 568),
    ScreenSize(name: "mini", width: 375, height: 812),
    ScreenSize(name: "regular", width: 393, height: 852),
    ScreenSize(name: "Plus", width: 428, height: 926),
    ScreenSize(name: "Pro Max", width: 430, height: 932),
    ScreenSize(name: "iPad split", width: 507, height: 700),
    ScreenSize(name: "iPad full", width: 744, height: 1024),
]

private let glyphBox: CGFloat = 26
private let glyphMidY: CGFloat = 800
private let tolerance: CGFloat = 0.001

private func near(_ value: CGFloat, _ expected: CGFloat) -> Bool {
    abs(value - expected) <= tolerance
}

// ── 底排三颗
for size in sizes {
    let scale = LayoutGeometry.scale(forWidth: size.width)
    require(scale >= LayoutGeometry.minScale, "\(size.name): scale below clamp")
    require(scale <= LayoutGeometry.maxScale, "\(size.name): scale above clamp")

    let raw = size.width / LayoutGeometry.referenceWidth
    let expected = min(max(raw, LayoutGeometry.minScale), LayoutGeometry.maxScale)
    require(near(scale, expected), "\(size.name): scale \(scale) != \(expected)")

    let centres = LayoutGeometry.footerCentres(containerWidth: size.width)
    require(centres.count == 3, "\(size.name): expected three centres")
    require(centres[0] < centres[1] && centres[1] < centres[2], "\(size.name): centres not ascending")

    for centre in centres {
        require(centre - glyphBox / 2 >= 0, "\(size.name): glyph runs off the left edge")
        require(centre + glyphBox / 2 <= size.width + tolerance, "\(size.name): glyph runs off the right edge")
    }

    let frames = LayoutGeometry.footerFrames(
        containerWidth: size.width,
        midY: glyphMidY,
        box: glyphBox
    )
    require(frames.count == 3, "\(size.name): expected three frames")

    for frame in frames {
        require(near(frame.width, glyphBox) && near(frame.height, glyphBox), "\(size.name): frame not square")
        require(frame.minX >= 0, "\(size.name): frame starts before the page")
        require(frame.maxX <= size.width + tolerance, "\(size.name): frame ends past the page")
        require(near(frame.midY, glyphMidY.rounded()), "\(size.name): frame not centred on midY")
    }
}

// 同一页面宽度下，六组尺寸的间距都应该随宽度变化（不是写死坐标）。
let narrow = LayoutGeometry.footerCentres(containerWidth: 320)
let wide = LayoutGeometry.footerCentres(containerWidth: 430)
require(wide[0] > narrow[0] && wide[2] > narrow[2], "centres do not follow the page width")

// ── 迷你条玻璃宽度
require(near(LayoutGeometry.miniPlateWidth(hostWidth: 414, usableRatio: 1), 414), "mini plate not capped by host")
require(near(LayoutGeometry.miniPlateWidth(hostWidth: 414, usableRatio: 0), 160), "mini plate below minimum")
require(near(LayoutGeometry.miniPlateWidth(hostWidth: 320, usableRatio: 0.5), 160), "small host plate below minimum")
require(near(LayoutGeometry.miniPlateWidth(hostWidth: 414, usableRatio: 0.87), 360.18), "mini plate ratio mismatch")

// ── 标签栏让出的高度
require(near(LayoutGeometry.tabBarRoom(containerHeight: 83, stockRowHeight: 49, bottomInset: 34, compact: true), 0), "room on Face ID bar")
require(near(LayoutGeometry.tabBarRoom(containerHeight: 96.4, stockRowHeight: 49, bottomInset: 34, compact: true), 14), "room should round up")
require(near(LayoutGeometry.tabBarRoom(containerHeight: 96, stockRowHeight: 49, bottomInset: 34, compact: false), 0), "regular width should not make room")
require(near(LayoutGeometry.tabBarRoom(containerHeight: 20, stockRowHeight: 49, bottomInset: 34, compact: true), 0), "room should not go negative")

// ── 标签栏收起：一颗圆钮（不是"把整条压矮"）
//
// 真机那条栏是 414×83，展开态胶囊 27…387 × 60。收起之后：
//   · 宽高同值（圆），边长不超过栏高；
//   · 左沿贴住展开态胶囊的左沿（那一沿就是第 1 格，用户刚才按的位置）；
//   · 纵向与展开态同一条中线；
//   · 整颗留在栏里 —— 越界只会让命中区域跑到栏外。
let stockBar = CGRect(x: 0, y: 0, width: 414, height: 83)
let expandedPill = CGRect(x: 27, y: 0, width: 360, height: 60)
let collapsed = LayoutGeometry.collapsedPillRect(expanded: expandedPill, in: stockBar, side: 44)
require(near(collapsed.width, collapsed.height), "the collapsed pill is not round")
require(near(collapsed.width, 44), "the collapsed pill is not the configured side")
require(near(collapsed.minX, expandedPill.minX), "the collapsed pill does not sit on the row's first slot")
require(near(collapsed.midY, expandedPill.midY), "the collapsed pill is not on the row's centre line")
require(collapsed.minY >= stockBar.minY - tolerance, "the collapsed pill starts above the bar")
require(collapsed.maxY <= stockBar.maxY + tolerance, "the collapsed pill runs past the bar")

// 屏宽再窄、栏再矮也不越界；边长夹在栏高里。
for width in [320, 375, 393, 414, 430] {
    for barHeight in [49, 60, 83] {
        let bar = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(barHeight))
        let pill = LayoutGeometry.collapsedPillRect(
            expanded: CGRect(x: 24, y: 0, width: CGFloat(width) - 48, height: 60),
            in: bar,
            side: 44
        )
        require(pill.minX >= bar.minX - tolerance, "\(width)x\(barHeight): pill before the bar")
        require(pill.maxX <= bar.maxX + tolerance, "\(width)x\(barHeight): pill past the bar")
        require(pill.minY >= bar.minY - tolerance, "\(width)x\(barHeight): pill above the bar")
        require(pill.maxY <= bar.maxY + tolerance, "\(width)x\(barHeight): pill below the bar")
        require(near(pill.width, pill.height), "\(width)x\(barHeight): pill is not round")
        require(pill.width <= min(44, CGFloat(barHeight)) + tolerance, "\(width)x\(barHeight): pill grew")
    }
}
print("OK: the collapsed tab bar is one round pill on the row's first slot")

// ── 底排三颗在横屏左栏里（位置相对左栏，再整体挪过去）
for size in sizes {
    let columnX: CGFloat = 28
    let columnWidth: CGFloat = 302
    let frames = LayoutGeometry.footerFrames(
        containerWidth: columnWidth,
        originX: columnX,
        midY: glyphMidY,
        box: glyphBox
    )
    require(frames.count == 3, "\(size.name): lateral footer needs three frames")
    for frame in frames {
        require(frame.minX >= columnX - tolerance, "\(size.name): lateral glyph before the column")
        require(frame.maxX <= columnX + columnWidth + tolerance, "\(size.name): lateral glyph past the column")
    }
    // 不给 originX 时行为与旧实现逐字一致。
    let legacy = LayoutGeometry.footerFrames(containerWidth: columnWidth, midY: glyphMidY, box: glyphBox)
    require(near(legacy[0].minX, (LayoutGeometry.footerCentres(containerWidth: columnWidth)[0] - glyphBox / 2).rounded()),
            "\(size.name): default origin changed the legacy frame")
}

// ── 横屏两栏：封面 / 控件在左栏，歌词在右栏，谁都不出页面
private struct LandscapeSize {
    let name: String
    let width: CGFloat
    let height: CGFloat
}

private let landscapeSizes: [LandscapeSize] = [
    LandscapeSize(name: "iPhone 8", width: 667, height: 375),
    LandscapeSize(name: "iPhone mini", width: 812, height: 375),
    LandscapeSize(name: "iPhone regular", width: 852, height: 393),
    LandscapeSize(name: "iPhone Pro Max", width: 932, height: 430),
    LandscapeSize(name: "iPhone XR", width: 896, height: 414),
]

for size in landscapeSizes {
    let leftInset: CGFloat = 28
    let topInset: CGFloat = 16
    let bottomInset: CGFloat = 18
    let rightInset: CGFloat = 28
    // 414×896 的页面转成横屏后 `npv.bottomStackView` 的高度：歌名 56 + 进度 41
    // + 传输 64 + 工具行 44，再加三处间距 = 245。
    let stackHeight: CGFloat = 245
    let layout = LayoutGeometry.landscapeColumns(
        size: CGSize(width: size.width, height: size.height),
        leftInset: leftInset,
        topInset: topInset,
        bottomInset: bottomInset,
        rightInset: rightInset,
        stackHeight: stackHeight,
        lyricsMaxWidth: 440
    )

    require(layout.column.minX >= leftInset - tolerance, "\(size.name): column before the left inset")
    require(layout.column.maxX <= size.width - rightInset + tolerance, "\(size.name): column past the right inset")
    require(layout.column.width >= LayoutGeometry.landscapeColumnMinWidth - tolerance,
            "\(size.name): column narrower than the minimum")
    require(layout.column.height > 0, "\(size.name): column has no height")

    require(layout.cover.minX >= layout.column.minX - tolerance, "\(size.name): cover before the column")
    require(layout.cover.maxX <= layout.column.maxX + tolerance, "\(size.name): cover wider than the column")
    require(layout.cover.maxY <= layout.column.maxY + tolerance, "\(size.name): cover taller than the column")
    require(near(layout.cover.width, layout.cover.height), "\(size.name): cover is not a square")

    require(layout.lyrics.minX >= layout.column.maxX + LayoutGeometry.landscapeColumnGap - tolerance,
            "\(size.name): lyrics overlap the column")
    require(layout.lyrics.maxX <= size.width - rightInset + tolerance, "\(size.name): lyrics past the right inset")
    require(layout.lyrics.width > layout.cover.width, "\(size.name): lyrics column narrower than the cover")
    require(layout.lyrics.width <= 440 + tolerance, "\(size.name): lyrics column wider than the cap")
    require(layout.lyrics.height > 0, "\(size.name): lyrics has no height")

    // 封面 + 空隙 + 那一坨（歌名 / 进度 / 传输 / 工具行）必须整块放得下 ——
    // 放不下的话 `placeLandscapeStack` 会把整坨顶回去，歌名就压在封面上。
    let stackTop = layout.cover.maxY + LayoutGeometry.landscapeCoverStackGap
    require(stackTop + stackHeight <= topInset + layout.column.height + tolerance,
            "\(size.name): the control stack does not fit under the cover")
    // 封面也不能被压成一颗邮票。
    require(layout.cover.width >= LayoutGeometry.landscapeMinCoverSide - tolerance,
            "\(size.name): cover smaller than the minimum")
    require(layout.cover.height <= (layout.column.height) * 0.5 + tolerance,
            "\(size.name): cover eats the control rows")
}

// ── 工具行折起来之后（横屏把那一格 `isHidden`）：封面吃满高度预算，栏宽不动
//
// 那一格是歌名 / 进度 / 传输下面那 44pt。折掉它，封面该长一截，而进度条所在的那一栏
// （栏宽）不该跟着变 —— 变的是封面，不是控件。
for size in landscapeSizes {
    let leftInset: CGFloat = 64
    let topInset: CGFloat = 16
    let bottomInset: CGFloat = 27
    let rightInset: CGFloat = 60
    let foldedStackHeight: CGFloat = 188
    let full = LayoutGeometry.landscapeColumns(
        size: CGSize(width: size.width, height: size.height),
        leftInset: leftInset, topInset: topInset,
        bottomInset: bottomInset, rightInset: rightInset,
        stackHeight: 245, lyricsMaxWidth: 440
    )
    let folded = LayoutGeometry.landscapeColumns(
        size: CGSize(width: size.width, height: size.height),
        leftInset: leftInset, topInset: topInset,
        bottomInset: bottomInset, rightInset: rightInset,
        stackHeight: foldedStackHeight, lyricsMaxWidth: 440
    )
    require(folded.cover.width > full.cover.width,
            "\(size.name): folding the tool row did not grow the cover")
    // 栏宽**跟着封面**（横屏那一坨已经由 `placeLandscapeRows` 接管）。
    require(folded.column.width >= folded.cover.width - tolerance,
            "\(size.name): the column is narrower than the cover")
    let expectedColumn = min(max(folded.cover.width, LayoutGeometry.landscapeColumnMinWidth),
                             LayoutGeometry.landscapeColumnMaxWidth)
    require(near(folded.column.width, expectedColumn),
            "\(size.name): the column does not follow the cover")
    let budget = size.height - topInset - bottomInset - foldedStackHeight - LayoutGeometry.landscapeCoverStackGap
    let expected = min(max(budget, LayoutGeometry.landscapeMinCoverSide),
                       LayoutGeometry.landscapeCoverMaxSide)
    require(near(folded.cover.width, expected),
            "\(size.name): the cover does not take the height budget")
    let foldedStackBottom = folded.cover.maxY + LayoutGeometry.landscapeCoverStackGap + foldedStackHeight
    let columnBottom = topInset + folded.column.height
    require(foldedStackBottom <= columnBottom + tolerance,
            "\(size.name): the folded stack does not fit under the cover")
    require(folded.column.width >= LayoutGeometry.landscapeColumnMinWidth - tolerance,
            "\(size.name): the column gave up its width to the cover")
}

// ── 横屏真正的那一版：左栏只剩歌名 + 进度（≈103pt），传输行搬到页码底部（预留 64+16）
//
// 这一版要的就是「封面 = 播放条」：栏宽跟着封面，歌词紧贴封面右沿。
for size in landscapeSizes {
    let layout = LayoutGeometry.landscapeColumns(
        size: CGSize(width: size.width, height: size.height),
        leftInset: 64, topInset: 16, bottomInset: 27 + 80, rightInset: 60,
        stackHeight: 103, lyricsMaxWidth: 440
    )
    let budget = size.height - 16 - 107 - 103 - LayoutGeometry.landscapeCoverStackGap
    let expected = min(max(budget, LayoutGeometry.landscapeMinCoverSide),
                       LayoutGeometry.landscapeCoverMaxSide)
    require(near(layout.cover.width, expected),
            "\(size.name): the cover does not take the height budget")
    require(layout.column.width >= layout.cover.width - tolerance,
            "\(size.name): the column is narrower than the cover")
    require(abs(layout.column.width - layout.cover.width) <= 20 + tolerance,
            "\(size.name): the bar and the cover are not the same width")
    require(layout.lyrics.minX >= layout.column.maxX + LayoutGeometry.landscapeColumnGap - tolerance,
            "\(size.name): lyrics overlap the column")
}

print("OK: \(sizes.count) screen sizes, footer / mini bar / tab bar geometry")
print("OK: \(landscapeSizes.count) landscape sizes, two-column geometry")

// ── 歌词贴右：宽度封顶之后，多出来的宽度留在**左边**
//
// 回归断言。原来的算法把歌词左沿钉在左栏右边、宽度封顶 ⇒ 左栏一窄（封面吃高度预算、
// 栏宽落到下限），整块就滑到页面正中间，而右边界还空着 160 多 pt。
for size in landscapeSizes {
    let leftInset: CGFloat = 64
    let rightInset: CGFloat = 60
    let layout = LayoutGeometry.landscapeColumns(
        size: CGSize(width: size.width, height: size.height),
        leftInset: leftInset, topInset: 16, bottomInset: 27, rightInset: rightInset,
        stackHeight: 238, lyricsMaxWidth: 440
    )
    let rightLimit = size.width - rightInset
    require(near(layout.lyrics.maxX, rightLimit),
            "\(size.name): the lyrics do not sit on the right edge")
    require(layout.lyrics.minX >= layout.column.maxX + LayoutGeometry.landscapeColumnGap - tolerance,
            "\(size.name): the right-anchored lyrics overlap the column")
    if layout.lyrics.width >= 440 - tolerance {
        require(layout.lyrics.midX > size.width / 2,
                "\(size.name): the capped lyrics block is still left of the page centre")
    }
}
print("OK: \(landscapeSizes.count) landscape sizes, lyrics hug the right edge")

// ── 封面圆角：跟边长走，夹在 10…16，取到 0.5pt
require(near(LayoutGeometry.artworkCornerRadius(side: 0), 0), "a zero side has no corner")
require(near(LayoutGeometry.artworkCornerRadius(side: 64), 10), "a thumbnail-sized side hits the floor")
require(near(LayoutGeometry.artworkCornerRadius(side: 127), 10), "127pt hits the 10pt floor")
require(near(LayoutGeometry.artworkCornerRadius(side: 179), 10.5), "179pt is 6% of its side")
require(near(LayoutGeometry.artworkCornerRadius(side: 262), 15.5), "262pt is 6% of its side")
require(near(LayoutGeometry.artworkCornerRadius(side: 400), 16), "a huge side hits the 16pt cap")
var previousRadius: CGFloat = 0
for side in [32, 40, 64, 100, 127, 150, 179, 200, 262, 300, 400] {
    let radius = LayoutGeometry.artworkCornerRadius(side: CGFloat(side))
    require(radius >= previousRadius, "corner radius is not monotonic at \(side)pt")
    require(near(radius * 2, (radius * 2).rounded()), "corner radius is not a multiple of 0.5 at \(side)pt")
    previousRadius = radius
}
print("OK: cover corner radius follows the side")

