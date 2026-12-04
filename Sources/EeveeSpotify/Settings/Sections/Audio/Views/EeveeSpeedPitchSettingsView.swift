import SwiftUI

/// 「变速变调」设置页那一行推进来的页面。
///
/// 内容与播放页 `⋯` 菜单里那面板完全同一份（`SpeedPitchPanelContent`）：这里不套第二层
/// 导航栈、也不放标题 —— 标题由设置页那一行给。速度/音高同样不落盘，重启回 1×。
struct EeveeSpeedPitchSettingsView: View {

    var body: some View {
        SpeedPitchPanelContent()
    }
}
