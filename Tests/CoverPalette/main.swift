import Foundation

// MARK: - 封面取色（`CoverPalette`）
//
// 跑法（CI 里就是这条）：
//   swiftc Sources/EeveeSpotify/Screens/CoverPalette.swift \
//          Tests/CoverPalette/main.swift -o cover-palette-tests
//
// 钉住的是：
//   ① OKLab 往返（sRGB → OKLab → sRGB）不跑偏，白/黑落在两端；
//   ② 多色封面挑的是**一个簇**，不是各色混出来的平均（红 + 蓝 不能变成紫灰）；
//   ③ 灰封面不伪造色相；
//   ④ 定稿只压 L、色度封顶，色相不变，且结果一定在 sRGB 色域里。

var failures = 0

func require(_ condition: Bool, _ message: String) {
    if condition {
        print("  ok   \(message)")
    } else {
        failures += 1
        print("  FAIL \(message)")
    }
}

func near(_ actual: Double, _ expected: Double, _ tolerance: Double = 1e-4) -> Bool {
    abs(actual - expected) <= tolerance
}

func rgb(_ hex: String) -> CoverPalette.RGB {
    let text = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
    let value = UInt32(text, radix: 16) ?? 0
    return CoverPalette.RGB(
        red: Double((value >> 16) & 0xFF) / 255,
        green: Double((value >> 8) & 0xFF) / 255,
        blue: Double(value & 0xFF) / 255
    )
}

func hex(_ colour: CoverPalette.RGB) -> String {
    let red = Int((min(1, max(0, colour.red)) * 255).rounded())
    let green = Int((min(1, max(0, colour.green)) * 255).rounded())
    let blue = Int((min(1, max(0, colour.blue)) * 255).rounded())
    return String(format: "#%02X%02X%02X", red, green, blue)
}

func distance(_ first: CoverPalette.RGB, _ second: CoverPalette.RGB) -> Double {
    let red = first.red - second.red
    let green = first.green - second.green
    let blue = first.blue - second.blue
    return (red * red + green * green + blue * blue).squareRoot()
}

func hue(_ lab: CoverPalette.Lab) -> Double {
    atan2(lab.blueYellow, lab.greenRed)
}

// MARK: - ① OKLab 往返

let roundTrip: [String] = ["#FFFFFF", "#000000", "#8E6D59", "#E63946", "#1E3A8A", "#F2F7FB"]
for text in roundTrip {
    let source = rgb(text)
    guard let back = CoverPalette.colour(CoverPalette.lab(source)) else {
        failures += 1
        print("  FAIL \(text) does not map back into sRGB")
        continue
    }
    require(
        distance(source, back) < 1e-3,
        "\(text) survives the OKLab round trip (\(hex(back)))"
    )
}

require(near(CoverPalette.lab(rgb("#FFFFFF")).lightness, 1, 1e-3), "white has L = 1")
require(near(CoverPalette.lab(rgb("#000000")).lightness, 0, 1e-3), "black has L = 0")
require(CoverPalette.lab(rgb("#7A7A7A")).chroma < 1e-4, "a grey has no chroma")

// MARK: - ② 多色封面：挑一个簇，不做平均

let uniformRed = Array(repeating: rgb("#E63946"), count: 120)
let redSeed = CoverPalette.seed(from: uniformRed)
require(redSeed != nil, "a uniform cover yields a seed")
if let redSeed {
    require(distance(redSeed, rgb("#E63946")) < 0.02, "a uniform cover seeds its own colour")
}

var mixed: [CoverPalette.RGB] = []
mixed += Array(repeating: rgb("#1E3A8A"), count: 70)
mixed += Array(repeating: rgb("#E63946"), count: 30)
let mixedSeed = CoverPalette.seed(from: mixed)
require(mixedSeed != nil, "a two-colour cover yields a seed")
if let mixedSeed {
    require(
        distance(mixedSeed, rgb("#1E3A8A")) < 0.12,
        "the dominant colour wins instead of an average (\(hex(mixedSeed)))"
    )
    let average = CoverPalette.RGB(
        red: mixed.reduce(0.0) { $0 + $1.red } / Double(mixed.count),
        green: mixed.reduce(0.0) { $0 + $1.green } / Double(mixed.count),
        blue: mixed.reduce(0.0) { $0 + $1.blue } / Double(mixed.count)
    )
    require(
        distance(mixedSeed, average) > 0.05,
        "the seed is not the muddy average (\(hex(average)))"
    )
}

// 灰封面：种子是灰的（不凭空造一个色相出来）。
let greySeed = CoverPalette.seed(from: Array(repeating: rgb("#7A7A7A"), count: 60))
require(greySeed != nil, "a grey cover yields a seed")
if let greySeed {
    require(CoverPalette.lab(greySeed).chroma < 1e-3, "a grey cover keeps its chroma at zero")
}

require(CoverPalette.seed(from: []) == nil, "no samples yields no seed")

// MARK: - ③ 定稿：压 L、色度封顶、色相不变

if let field = CoverPalette.fieldColour(seed: rgb("#E63946"), lightness: 0.41) {
    let lab = CoverPalette.lab(field)
    require(lab.lightness <= 0.41 + 1e-6, "the field is no lighter than its ceiling (\(hex(field)))")
    require(lab.chroma <= 0.14 + 1e-6, "the chroma stays under its cap (\(lab.chroma))")
    require(
        abs(hue(lab) - hue(CoverPalette.lab(rgb("#E63946")))) < 0.01,
        "the hue survives the mapping"
    )
} else {
    failures += 1
    print("  FAIL a saturated cover produces no field colour")
}

if let white = CoverPalette.fieldColour(seed: rgb("#FFFFFF"), lightness: 0.41) {
    let lab = CoverPalette.lab(white)
    require(near(lab.lightness, 0.41, 0.01), "a white cover lands on the ceiling (\(hex(white)))")
    require(lab.chroma < 1e-4, "a white cover produces a neutral field")
} else {
    failures += 1
    print("  FAIL a white cover produces no field colour")
}

if let dark = CoverPalette.fieldColour(seed: rgb("#1E1B4B"), lightness: 0.41) {
    require(
        CoverPalette.lab(dark).lightness <= 0.41 + 1e-6,
        "a dark cover is left alone (\(hex(dark)))"
    )
} else {
    failures += 1
    print("  FAIL a dark cover produces no field colour")
}

// 极端色相（纯绿）压到很暗的一档也要落在 sRGB 里。
if let extreme = CoverPalette.fieldColour(seed: rgb("#00FF00"), lightness: 0.2) {
    let lab = CoverPalette.lab(extreme)
    let inside = extreme.red >= -1e-6 && extreme.green >= -1e-6 && extreme.blue >= -1e-6
    require(lab.lightness <= 0.2 + 1e-6, "an out-of-gamut request is pulled back (\(hex(extreme)))")
    require(inside, "the field stays inside sRGB")
} else {
    failures += 1
    print("  FAIL an extreme cover produces no field colour")
}

if failures == 0 {
    print("CoverPalette: all assertions passed")
} else {
    print("CoverPalette: \(failures) failure(s)")
    exit(1)
}
