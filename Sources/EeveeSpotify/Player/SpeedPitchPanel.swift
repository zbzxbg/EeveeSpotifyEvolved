import Foundation
import SwiftUI

/// 变速变调的控件本体：播放页 `⋯` 菜单里那一行点开的面板，和设置页那一行，用的是同一份。
///
/// 滑杆只服务"这一首听着不对劲"的即时场景：取值立刻交给引擎，不写盘 ——
/// 收起面板、切歌都保留当前速度，重启回到 1×。
///
/// 速度要等 Spotify 把 mixer 接上输出之后才可设（第一次播放开始之前不满足），
/// 那种情况下速度滑杆禁用并给一行说明，不做"假装能设"。
struct SpeedPitchPanelContent: View {

    @State private var speed: Double
    @State private var semitones: Double
    @State private var follows: Bool
    @State private var available: Bool

    init() {
        let follows = SpeedPitch.pitchFollowsSpeed
        _speed = State(initialValue: SpeedPitch.snapped(SpeedPitch.speed, semitones: follows))
        _semitones = State(initialValue: SpeedPitch.rounded(SpeedPitch.semitones))
        _follows = State(initialValue: follows)
        _available = State(initialValue: SpeedPitch.speedAvailable)
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Text(speedText)
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.eeveeNumericText)

                    Slider(
                        value: $speed,
                        in: SpeedPitch.speedRange,
                        step: SpeedPitch.speedStep
                    ) {
                        Text("speed_pitch_speed".localized)
                    } minimumValueLabel: {
                        Text("0.5×").font(.caption).foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Text("2×").font(.caption).foregroundStyle(.secondary)
                    }
                    .disabled(!available)
                }
                .padding(.vertical, 6)
            } header: {
                Text("speed_pitch_speed".localized)
            } footer: {
                if available {
                    Text("speed_pitch_speed_footer".localized)
                } else {
                    Text("speed_pitch_speed_unavailable".localized)
                }
            }

            Section {
                VStack(spacing: 10) {
                    Text(pitchText)
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.eeveeNumericText)

                    Slider(
                        value: $semitones,
                        in: SpeedPitch.pitchRange,
                        step: 1
                    ) {
                        Text("speed_pitch_pitch".localized)
                    } minimumValueLabel: {
                        Text("−12").font(.caption).foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Text("+12").font(.caption).foregroundStyle(.secondary)
                    }
                    .disabled(!SpeedPitch.pitchAvailable || (follows && speed != 1))
                }

                Toggle("speed_pitch_follows_speed".localized, isOn: $follows)

                if follows && speed != 1 {
                    Text("speed_pitch_follows_hint".localized)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("speed_pitch_pitch".localized)
            }

            Section {
                Button("speed_pitch_reset".localized) {
                    speed = 1
                    semitones = 0
                }
                .disabled(speed == 1 && semitones == 0)
            }
        }
        .onChange(of: speed) { value in
            let snapped = SpeedPitch.snapped(value, semitones: follows)
            if snapped != speed { speed = snapped }
            SpeedPitch.speed = snapped
        }
        .onChange(of: semitones) { value in
            let rounded = SpeedPitch.rounded(value)
            semitones = rounded
            SpeedPitch.semitones = rounded
        }
        .onChange(of: follows) { value in
            SpeedPitch.pitchFollowsSpeed = value
            if value && speed != 1 {
                let snapped = SpeedPitch.snapped(speed, semitones: true)
                if snapped != speed { speed = snapped }
                SpeedPitch.speed = snapped
            }
        }
        .onAppear {
            available = SpeedPitch.speedAvailable
        }
        // Speed becomes adjustable when Spotify connects its output — possibly after this
        // panel was built (opened before playback, or the audio graph was rebuilt). Re-read
        // it while the panel is on screen so the slider cannot stay disabled for the session.
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in
            let now = SpeedPitch.speedAvailable
            if now != available { available = now }
        }
    }

    private var speedText: String {
        String(format: "%.2f×", speed)
    }

    private var pitchText: String {
        if follows && speed != 1 {
            let notch = (12 * log2(speed)).rounded()
            let value = Int(notch)
            return value > 0 ? "+\(value) st" : "\(value) st"
        }
        let value = Int(semitones.rounded())
        return value > 0 ? "+\(value) st" : "\(value) st"
    }
}

/// 播放页 `⋯` 菜单那一行点开时用的 sheet：给控件本体套一层导航栈，右上角一个「完成」。
struct SpeedPitchPanel: View {

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SpeedPitchPanelContent()
                .navigationTitle("speed_pitch_title".localized)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("speed_pitch_done".localized) { dismiss() }
                    }
                }
        }
    }
}

extension SpeedPitchPanel {

    /// 包成 `UIHostingController` 再 present。宿主 VC 从窗口根往下取最上面那个 ——
    /// `⋯` 菜单正在收起，不能从它身上 present。
    static func present() {
        guard let window = EntityPageAppearance.frontWindow(),
              var host = window.rootViewController else { return }
        while let presented = host.presentedViewController, !presented.isBeingDismissed {
            host = presented
        }
        let controller = UIHostingController(rootView: SpeedPitchPanel())
        controller.view.backgroundColor = .clear
        if let sheet = controller.sheetPresentationController {
            sheet.detents = [.medium()]
            sheet.prefersGrabberVisible = true
        }
        host.present(controller, animated: true)
        writeDebugLog("[SpeedPitch] panel opened")
    }
}

/// 播放页 `⋯` 菜单里那一行。菜单是一张 sheet（`ContextMenuViewController`），
/// 行挂在它的 `tableFooterView` 上（与「歌词偏移」那几行同一个容器，见
/// `LyricsOffsetMenuRow.attach`）。
enum SpeedPitchMenuRow {

    private static let rowHeight: CGFloat = AMControl.rowHeight

    /// 点开后要先收起菜单再弹面板：这一行自己不持有菜单实例，交给 `Target` 记。
    private static weak var activeMenu: UIViewController?

    static func makeRow(width: CGFloat) -> UIView {
        let row = UIControl(frame: CGRect(x: 0, y: 0, width: max(width, 1), height: rowHeight))
        row.autoresizingMask = [.flexibleWidth]

        let icon = UIImageView(image: UIImage(systemName: "speedometer"))
        icon.tintColor = .secondaryLabel
        icon.contentMode = .scaleAspectFit
        icon.frame = CGRect(x: 20, y: (rowHeight - 22) / 2, width: 22, height: 22)
        row.addSubview(icon)

        let title = UILabel()
        title.text = "speed_pitch_title".localized
        title.font = .systemFont(ofSize: 17)
        title.textColor = .label
        title.frame = CGRect(x: 54, y: 0, width: max(width - 160, 1), height: rowHeight)
        title.autoresizingMask = [.flexibleWidth]
        row.addSubview(title)

        let value = UILabel()
        value.text = summary()
        value.font = .systemFont(ofSize: 15)
        value.textColor = .secondaryLabel
        value.textAlignment = .right
        value.frame = CGRect(x: width - 140, y: 0, width: 104, height: rowHeight)
        value.autoresizingMask = [.flexibleLeftMargin]
        row.addSubview(value)

        let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
        chevron.tintColor = .tertiaryLabel
        chevron.contentMode = .scaleAspectFit
        chevron.frame = CGRect(x: width - 28, y: (rowHeight - 14) / 2, width: 12, height: 14)
        chevron.autoresizingMask = [.flexibleLeftMargin]
        row.addSubview(chevron)

        row.addTarget(Target.shared, action: #selector(Target.tapped), for: .touchUpInside)
        row.accessibilityLabel = "speed_pitch_title".localized
        return row
    }

    /// 行尾巴上那串值：1.00× 且 0 半音时留空，免得菜单里出现一排无意义的默认值。
    private static func summary() -> String {
        let speed = SpeedPitch.snapped(SpeedPitch.speed, semitones: SpeedPitch.pitchFollowsSpeed)
        let semitones = Int(SpeedPitch.semitones.rounded())
        var parts: [String] = []
        if speed != 1 { parts.append(String(format: "%.2f×", speed)) }
        if semitones != 0 { parts.append(semitones > 0 ? "+\(semitones) st" : "\(semitones) st") }
        return parts.joined(separator: " · ")
    }

    /// 由 `LyricsOffsetMenuRow.attach` 挂上去时调用：点行时要把菜单收起来，所以这里记住它。
    static func remember(_ menu: UIViewController) {
        activeMenu = menu
    }

    static func takeMenu() -> UIViewController? {
        defer { activeMenu = nil }
        return activeMenu
    }

    final class Target: NSObject {
        static let shared = Target()

        @objc func tapped() {
            guard let menu = SpeedPitchMenuRow.takeMenu() else { return }
            // `ContextMenuViewController` 通常只是 sheet 里的子 VC，直接 dismiss 它是空操作。
            var top: UIViewController = menu
            while let parent = top.parent { top = parent }
            writeDebugLog("[SpeedPitch] player menu row tapped")
            top.dismiss(animated: true) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    SpeedPitchPanel.present()
                }
            }
        }
    }
}
