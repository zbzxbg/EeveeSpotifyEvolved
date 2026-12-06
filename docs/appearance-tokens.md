# 重设计层的数字：盘点、token 与闸门

目标版本：Spotify **9.2.6**（版本暂时冻结；本机砸壳 IPA 在 `C:\dsh\ipa`）。
盘点脚本：`Scripts/appearance_tokens.py`；token 层：`Sources/EeveeSpotify/Appearance/DesignTokens.swift`。

## 1. 这份文档解决什么

重设计页面的数值一直有两个来源：Apple Music 的截图（量出来）和 pw v0.21.1 的常量（抄过来）。
这本身没问题 —— 我们没有设计稿，截图就是需求。问题在三件事：

1. 同一个意图在不同文件里各写一份（圆角 8、控件 44、交叉淡入 0.35）；
2. 两个值不一样时，读代码判断不了是"有意分档"还是"抄串了"（取色底 0.55 vs 0.50）；
3. 改一个全局决定要翻十几个文件，而且没有闸门阻止新的裸数字继续进来。

这份文档把 Appearance 层的数字分成三类，给出 token 层的边界、迁移状态、待定项和检查方式。

## 2. 盘点

`Scripts/appearance_tokens.py` 扫描 `Sources/EeveeSpotify/Appearance/*.swift`（不含 token 文件），
去掉注释和字符串后统计：

- **85 个文件**、**约 320 个 `static let/var` 声明**带数字；
- 其中真正与"观感"有关的约 120 个，其余是缓存、上限、节拍、日志计数、TTL；
- 跨页**共用**的概念只有 **30 个**（就是 `DesignTokens.swift` 里那些）。

结论：不是"204 个数字都要 token 化"，而是"30 个共用概念重复写、其余是单页参数或观测值"。
把 320 个全搬进 token 层是错的方向 —— 那样 token 文件会变成第二个 metrics 垃圾桶。

## 3. 三类数字

| 类 | 例子 | 放在哪 | 规则 |
|---|---|---|---|
| 设计 token（跨页共用的意图） | 圆角 4/6/8/12、控件 44、行高 56、交叉淡入 0.35、字段色上限 0.55、白 92% | `Appearance/DesignTokens.swift` | 页面只引用，不再写字面量 |
| 页面光学参数（单页手艺） | 封面化开 0.50、标题缩进 28、封面高度 0.58、黑纱中段 0.78 | 该页的 metrics enum | 允许硬编码，但必须有名字和注释；不进 token |
| Spotify 版面观测（事实） | 标签栏行高 49、导航条 48/54、队列歌行 64、歌词卡 374×320 | 该页 metrics，注释写来源 | 允许硬编码；能运行时量就运行时量 |

只有第一类进 token。第二类不是"技术债"，它是 AM 的手感，改它要真机比对；第三类会随
Spotify 版本变，搬进 token 反而会把"观测值"伪装成"设计决定"。

## 4. token 层

`DesignTokens.swift` 六个命名空间、30 个值。值与迁移前**逐字相同**，这一步只建立出处，
不改观感。

| 组 | 成员 | 值 | 主要用在哪 |
|---|---|---|---|
| `AMRadius` | `tile` / `thumb` / `cover` / `artwork` | 4 / 6 / 8 / 12 | Home 方块、列表缩略图、专辑与队列封面、全尺寸播放封面 |
| `AMControl` | `side` / `hitTarget` / `rowHeight` | 44 / 44 / 56 | 页头 `⋯`、歌词页开关、队列按钮；44pt 点击区；速度面板、歌词偏移行 |
| `AMGlass` | `capsuleHeight` / `edgeWidth` / `edgeAlpha` / `sideInset` | 60 / 0.75 / 0.22 / 8 | 迷你条与标签栏的玻璃胶囊 |
| `AMMotion` | `crossfade` / `move` / `layout` / `dismiss` / `fadeIn` / `fadeOut` / `backdrop` / `damping` | 0.35 / 0.45 / 0.38 / 0.28 / 0.24 / 0.18 / 0.8 / 0.85 | 换歌交叉淡入、歌词页位移、控件行四档显隐、取色底换色、歌词跟随 spring |
| `AMField` | `blackFromPage` / `blackFromPlayer` / `blackTo` / `saturationCap` / `backdropTint` / `scrim` | 0.55 / 0.50 / 1 / 0.55 / 0.45 / 0.92 | 取色底与听歌页的可读性层 |
| `AMInk` | `bright` / `played` / `rest` / `hairlineAlpha` / `disabledAlpha` | 白 92% / 95% / 30% / 0.12 / 0.35 | 图标与次要文字、进度条、发丝线、禁用态 |

`blackFromPage` 与 `blackFromPlayer` 是两个具名 profile，不是两个裸值 —— 这就是"差异变成声明"的样子。

## 5. 已迁移

18 个文件、44 处引用：

| 文件 | 迁移的常量 |
|---|---|
| `EntityPageAppearance.x.swift` | `blackFrom` `blackTo` `maxFieldSaturation` `coverCornerRadius` |
| `EntityPageHeader.swift` | `glassCircle` `pinnedMoreSide` |
| `HomeShortcutTiles.x.swift` | `coverRadius` |
| `LibraryRowsAppearance.x.swift` | `thumbRadius` `coverRadius` `hairlineAlpha` |
| `NowPlayingIOS27.swift` | `blackFromRatio` `blackScrimAlpha` `fieldSaturationCap` `backdropTintAlpha` `fieldCrossFadeDuration` `lyricsThumbCorner` |
| `NowPlayingIOS27+Footer.swift` | `footerTapSide` `footerGlyphTint` |
| `NowPlayingIOS27+Progress.swift` | `progressPlayedColour` `progressRestColour` |
| `NowPlayingIOS27+Transport.swift` | `repeatIdleTint` |
| `NowPlayingIOS27+LandscapePage.swift` | `landscapeControlsFadeDuration` |
| `NowPlayingLyricsPlate.swift` | `toggleSide` `toggleDisabledAlpha` `thumbDrawnRadius` `moveDuration` `coverFullRadius` |
| `NowPlayingMetrics.swift` | 四档控件时长、`backdropCrossfadeDuration`、`lyricScrollFollowDamping` |
| `QueuePage.swift` | `buttonSide` `cornerRadius` `buttonRowHeight` |
| `SpeedPitchPanel.swift` / `PlayerMenuOffsetRow.x.swift` | `rowHeight` |
| `GlassCapsule.swift` | `height` `edgeHighlightWidth` `edgeHighlightAlpha` |
| `MiniBarGlass.swift` / `TabBarGlass.x.swift` | `sideInset`（两处同值，原来靠注释"同一个数"维持） |
| `NowPlayingKaraokeButton.swift` | `side` |

迁移只改声明右侧，调用点一个字没动；关掉开关的行为不变，观感按值不变。
**真机验收尚未做**：本机没有 Swift 工具链，语法/成员/Orion 五条守卫已跑，
`swiftc -parse` 与真机比对要等一次 IPA 构建。

## 6. 仍是页面参数（不是 token）

| 页面 | 常量 | 为什么留在这页 |
|---|---|---|
| 实体页 | `meltStartRatio 0.50` `maxFieldLuminance 0.07` `artistFadeFrom 0.62` `minHeroHeight 120` | 封面化开与艺人页亮度是逐页调出来的 |
| 实体页头 | `side 20` `playMinWidth 148` `rowHeight 56` `playSide 84` `glyphSide 24` | AM 页头的专用几何 |
| 听歌页 | `titleLeadInset 28` `artworkFadeStart 0.45` `artworkHeightRatio 0.58` `blackMidAlpha 0.45` `fieldLuminanceCeiling 0.10` `spotifyColourSaturationFloor 0.12` | 播放页自己的光学档位 |
| 歌词层 | `lyricsTop 24` `stageSideInset 20` `controlBandHalfHeight 22` | 与歌词版式绑定 |
| 列表 | `LibraryAppearance.titleScale 1.25` `LibraryRows.textGap 12` `HomeHeaderAppearance.titleSize 32` | 逐页字阶 |
| 观测值 | `TabBarSystemGlass.stockRowHeight 49` `NowPlayingMetrics.navigationBarHeight 48/54` `QueuePage.songRowHeight 64` `lyricsCardSize 374×320` | Spotify 自己的版面事实 |

## 7. 待定（要真机才能定）

| # | 冲突 | 现状 | 建议 | 需要真机 |
|---|---|---|---|---|
| 1 | 页边距 | Home / Library 16、实体页 20、听歌页标题 28 | 先按三个角色命名（列表 / 详情 / 播放），不改值；是否统一等 v3.0 的 Search 页定了再说 | 否（命名）/ 是（统一） |
| 2 | 取色底转黑起点 | 实体页 0.55、听歌页 0.50 | 保留两档（已是 token） | 否 |
| 3 | 字段色亮度上限 | 实体页 0.07、听歌页 0.10 | 可统一到 0.10，但白字对比要逐张封面看 | 是 |
| 4 | 歌词舞台边距 | 旧歌词层 20、新听歌页 26 | 先确认两层是否会同时存在；会就统一，不会就删旧值 | 是 |
| 5 | 行高 | 控件行 56、队列歌曲行 64 | 保留（语义不同） | 否 |
| 6 | 文字间距 | 库行 12、实体页头 14 | 保留（页面不同） | 否 |
| 7 | 44 | 控件直径 / 点击区 | 已拆成 `side` 与 `hitTarget`，值同为 44 | 否 |

第 1、3、4 项是真正会改变观感的；一次只改一项、单独提交、单独出 IPA 比对。

## 8. 闸门

```sh
python Scripts/appearance_tokens.py            # 盘点（人看的摘要）
python Scripts/appearance_tokens.py --check    # CI：每个文件的裸数字只许减不许增
python Scripts/appearance_tokens.py --write-baseline   # 迁移后压低上限
```

基线在 `Scripts/appearance-token-baseline.json`（按文件计"代码里的数字字面量个数"，
注释与字符串不计，token 文件本身不计）。

- **不许先 `--write-baseline` 再 `--check`**：那样会把这次新增的裸数字一起洗白。顺序是先跑
  `--check` 看红了谁，再迁移，最后才压低基线。
- 新增页面：数字要么进 `DesignTokens.swift`，要么留在页面 metrics 并保持基线不变
  （页面本身是新增文件，会以 0 为上限直接红 —— 这是故意的，逼你先想清楚哪几个是共用概念）。
- 一个文件整体迁移完，重跑 `--write-baseline`，把它自己的上限降下来；否则闸门只会越来越松。

## 9. 下一步

1. 打出一次 IPA，确认 18 个文件的迁移零观感变化（重点：页头玻璃圆、听歌页黑纱、队列按钮行）。
2. 待定表第 1 项先做"命名"：把 16/20/28 变成三个具名角色，不动值。
3. 待定表第 3、4 项各出一次真机对比，再决定合并还是保留。
4. v3.0 的新面（Search / 播客 / 菜单 / 顶栏）开工前先过第 8 节的规则。
