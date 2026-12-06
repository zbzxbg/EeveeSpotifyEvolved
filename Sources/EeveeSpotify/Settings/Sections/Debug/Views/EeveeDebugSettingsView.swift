import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 「调试」页：排查/验证型开关 + 只读转储工具（见 `EeveeDebugSettingsViewModel`）。
///
/// 现在的几行都是一次性的排查工具：
/// · **只读转储**（更详细的日志记录 = 视图树 + customize 响应体 **+ 所有只读探针**）—— 不改任何行为；
/// · **探针 / 自检 / 类转储** —— 验证完就可以关掉。
///
/// 「开启记录 / 导出 / 清除」不在这一页：它们属于"遇到问题 → 记录 → 导出"的日常路径，
/// 入口在根页（`SettingsLogSection`，紧挨重置）。**「导出前脱敏」留在这里** ——
/// 它是那个导出按钮的隐私默认值，和排查开关放在一起，不跟着日常入口走。
///
/// 所有 UserDefaults 键**都沿用旧的**（`redactSharedLog` / `dumpViewTree` /
/// `dumpCustomizeBody` 等）⇒ 设备上已设的值原样保留；只有合并后的 `detailed_logging`
/// 是新增的一条 l10n。
struct EeveeDebugSettingsView: View {
    @StateObject var viewModel = EeveeDebugSettingsViewModel()

    /// 「转储某个类」那个输入框的内容（本页唯一一处不需要 view model 的状态，
    /// 照 `dumpClassSection` 自己的先例直接用 `@State`）。
    @State private var dumpClassName = ""

    /// 「测试 Apple Music 令牌」的结果（每步一行，失败停在那一步）。
    @State private var appleSelfTestLines: [String] = []

    /// 「卡拉OK人声分离」的运行状态。**不是** `@State`：自检一跑几分钟，用户会切走再回来，
    /// 而任务本身挂在单例上 —— 见 `KaraokeProbeModel` 的说明。
    @StateObject private var karaoke = KaraokeProbeModel.shared

    /// 「缓存探测」的运行状态，同样是单例：一次探测要试几十个解密假设。
    @StateObject private var cacheProbe = CacheProbeModel.shared

    /// 试听文件的系统选择器。宿主 App 没开文件共享，所以只能从这里把文件拿进沙盒。
    @State private var karaokeImportShown = false

    /// 计算单元选择器：初值取已存的那一档，改完写回 `UserDefaults`。
    @State private var karaokeUnits = KaraokeComputeUnits.current

    var body: some View {
        List {
            // 顶部警示：这一页是排查开关，不是日常设置。
            // 这里的开关会改行为（转储视图树 / 响应体、音频探针、类转储），也会持续把
            // 视图树与响应体写进调试日志（文件变大，且可能带上曲目与账号相关信息）。
            // 日志只在本机，导出时才离开设备 —— 所以"导出前脱敏"必须留在开的位置。
            // 不弹窗、不拦操作，只把后果写在最上面。
            debugWarningSection()

            // 「更详细的日志记录」：视图树 + customize 响应体两条转储合并成一颗。
            detailedLoggingSection()

            // 「音频输出探针」：只读诊断，确认 9.2.0 的 RemoteIO 能不能拿到 PCM。
            audioTapProbeSection()

            // 「测试 Apple Music 令牌」：把令牌 / storefront / 搜索 / 取词四步各跑一遍。
            appleMusicSelfTestSection()

            // 「卡拉OK人声分离自检」：模型能不能加载、一窗要多久、整曲分离成什么样。
            karaokeSection()

            // 「实时链路」：正在播的这一首，每个窗实际算了多久、有没有欠载。
            karaokeRealtimeSection()

            // 「计算单元」：决定推理落在哪几颗芯片上 —— 一个窗必须在 hop 内算完。
            karaokeComputeUnitsSection()

            // 「缓存探测」：密钥抓不抓得到、缓存文件解不解得开。
            cacheProbeSection()

            // 「转储某个类的方法/ivar」：与上面同一目的、答的是另一半问题
            // —— 视图树给"谁在谁里面"，这个给"这个类里有什么"。
            dumpClassSection()

            // 「分享日志前脱敏」：导出的隐私默认值。导出按钮在根页的「日志」一节
            // （`SettingsLogSection`），但这一条留在这里 —— 它是"把日志发出去之前先假名化"，
            // 属于排查链的最后一环，不跟着日常入口走。
            redactSharedLogSection()
        }
                // inset-grouped（胶囊卡片）—— 为什么、怎么做的见 `EeveeSettingsView` 顶部那段
        .listStyle(InsetGroupedListStyle())
        .animation(.default, value: viewModel.animationValues)
        // 试听文件的入口。这是唯一能把文件送进这个沙盒的路 —— 宿主 Spotify.app 的
        // Info.plist 没有开文件共享，「文件」App 里看不到它的 Documents。
        .fileImporter(
            isPresented: $karaokeImportShown,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                karaoke.importMix(from: url)
            case .failure(let error):
                karaoke.reportImportFailure(error)
            }
        }
    }

    /// 「分享日志前脱敏」。
    ///
    /// 默认**开**（`UserDefaults.redactSharedLog` 的 getter：键不存在 ⇒ true）：
    /// 导出这个动作 99% 是为了把日志发给别人，而日志主体就是"你听了哪些歌"。
    ///
    /// 只影响**导出**的那一份（`DebugLogSanitizer.sharedLogFile(from:redact:)`，出口是根页
    /// 「日志」一节里的导出按钮）；写入口的凭证/设备标识脱敏没有开关、也不受它控制。
    /// 脱敏版生成失败时导出会**直接报错**，绝不回退明文（fail-closed）。
    ///
    /// ⚠️ 这一节不是"验证完就删"的临时件，而是**导出的隐私默认值**。它不在
    /// `EeveeDebugSettingsViewModel` 里（沿用 `dumpClassSection` 的先例，用 `Binding` 直接读写）。
    @ViewBuilder private func redactSharedLogSection() -> some View {
        Section {
            Toggle(
                "redact_shared_log".localized,
                isOn: Binding<Bool>(
                    get: { UserDefaults.redactSharedLog },
                    set: { UserDefaults.redactSharedLog = $0 }
                )
            )
        }
    }

    /// 顶部警示：只陈述后果，不拦操作（排查时它不该碍事）。
    ///
    /// 写法照「实验」页那一格：独立 Section、footnote、次要色、左对齐、长文本自动换行。
    /// 文字直接用字面量，**不走本地化** —— 这一页是给排查的人看的，26 种语言各翻一遍没有意义。
    @ViewBuilder private func debugWarningSection() -> some View {
        Section {
            Text(verbatim: "Note: the switches on this page change how Spotify behaves. Unless you know what an option does, do not toggle it and do not edit any value — otherwise you can end up with bloated logs, leaked privacy data and other problems that should never happen in normal use.")
                .font(.footnote)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 「更详细的日志记录」：把**视图树**与**customize 响应体**两条转储合成一颗，
    /// 同时是**只读探针的总闸**（标签栏/页头/艺人页结构转储、一次性类问答、响应体扫描）。
    ///
    /// 打开 ⇒ 同时写视图树（`ViewTreeDumper`，每 2s 一行）与 customize 响应体
    /// （`SpotifyResponsePatcher.dumpCustomizeBodyIfEnabled`，只在你需要换种子快照时用），
    /// 并装回那些探针。关上 ⇒ 只开「启用日志记录」时只剩功能事件与失败。
    /// 底下仍是原来的两个键，备份与已设值不受影响（见 `UserDefaults.detailedLogging`）。
    @ViewBuilder private func detailedLoggingSection() -> some View {
        Section {
            Toggle(
                "detailed_logging".localized,
                isOn: $viewModel.detailedLogging
            )
        }
    }

    /// 「音频输出探针」—— 只读：记录 RemoteIO 的格式 + PostRender 的 RMS，
    /// 用来确认 9.2.0 上能不能拿到解码后的 PCM（见 `AudioTapProbe`）。
    ///
    /// 默认关；打开即装 hook，不需要重启 —— 第一次拿到数据要等下一次
    /// `AudioOutputUnitStart`（开始播放 / 换歌 / 暂停再播）。
    ///
    /// 页脚说明已删掉（这一页只留开关与顶部那一句警示）。
    @ViewBuilder private func audioTapProbeSection() -> some View {
        Section {
            Toggle(
                "audio_tap_probe".localized,
                isOn: $viewModel.audioTapProbe
            )
        }
    }

    /// 「转储某个类」—— 把类名 + 方法表 + ivar 表写进调试日志（见 `ClassDumper`）。
    ///
    /// 与上面那节的分工：`ViewTreeDumper` 答"谁在谁里面"，这里答"这个类里有什么"。
    /// 界面工作反复卡在后半句上（AMOLED 的导航栏、隐藏区块、播放器手势都卡过）。
    ///
    /// ⚠️ 只读：runtime 反射**枚举**而已，找到的方法一个都不会被调用 ——
    /// 猜 `value(forKey:)` 在键不存在时会抛不可捕获的异常、把 Spotify 直接弄崩。
    /// 同样属于"验证完就删"的临时工具（本页定位）。
    @ViewBuilder private func dumpClassSection() -> some View {
        Section {
            TextField("dump_class_placeholder".localized, text: $dumpClassName)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

            Button("dump_class_action".localized) {
                ClassDumper.dump(name: dumpClassName)
            }
            .disabled(dumpClassName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    /// 「缓存探测」：验证「密钥抓得到 + 缓存文件解得开」这一条链路。
    ///
    /// 只读且只解到内存：不写文件、不产生可分享的东西。解出来的字节在
    /// `SAPCacheProbe` 里校验完立刻清掉，这一页只显示判定与来源标签。
    ///
    /// 必须先播一首歌并让它缓存一会儿 —— 观察层要等 Spotify 自己走过
    /// 缓存键构造与密钥设置，才有映射和密钥可用。
    @ViewBuilder private func cacheProbeSection() -> some View {
        Section(
            header: Text("cache_probe_section".localized),
            footer: Text("cache_probe_description".localized)
        ) {
            if cacheProbe.isRunning {
                Button("cache_probe_cancel_hint".localized, role: .destructive) {}
                    .disabled(true)
            } else {
                Button("cache_probe_run".localized) {
                    cacheProbe.run()
                }
            }

            if !cacheProbe.lines.isEmpty {
                ForEach(Array(cacheProbe.lines.enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line)
                        .font(.footnote)
                        .foregroundStyle(
                            cacheProbe.succeeded ? Color.primary : Color.secondary
                        )
                }
            }
        }
    }

    /// 「卡拉OK人声分离自检」：模型加载、单窗耗时、静音往返，以及（放了 `mix.wav` 时）整曲分离。
    ///
    /// 这一节的用途是**决定要不要做实时链路**：一窗必须明显快过 hop，否则提前拉缓冲的方案不成立。
    /// 重活在 `KaraokeProbe` 里 detach 出去跑；状态在 `KaraokeProbeModel` 上，所以切走再回来
    /// 进度还在。按钮在跑动期间换成「取消」—— 一轮完整扫描几分钟，没有出口等于逼用户杀 App。
    /// 「计算单元」：同一个模型换芯片，单窗耗时能差一到两个数量级。
    ///
    /// 一个窗必须在 hop 之内算完，所以这是这条链路唯一的硬开关。改完要重新加载模型才生效
    /// —— 人声消除开着时就关开一次，让它按新设置重建。
    @ViewBuilder private func karaokeComputeUnitsSection() -> some View {
        Section(header: Text("karaoke_compute_unit_picker".localized)) {
            Picker("karaoke_compute_unit_picker".localized, selection: $karaokeUnits) {
                ForEach(KaraokeComputeUnits.selectable, id: \.self) { units in
                    Text(units.title).tag(units)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: karaokeUnits) { _, units in
                UserDefaults.container.set(units.rawValue, forKey: KaraokeComputeUnits.defaultsKey)
                guard KaraokeEngine.isEnabled else { return }
                KaraokeEngine.setEnabled(false)
                KaraokeEngine.setEnabled(true)
            }
        }
    }

    /// 「实时链路」：自检回答的是"这个模型能不能用"，这一行回答的是"现在这首是否跟得上"。
    ///
    /// 数据来自 `KaraokeEngine` 的每窗计时：一个窗必须明显快过 hop，否则欠载次数会涨、
    /// 输出会跳。每秒刷一次只在页面上跑 —— 退出页面订阅随视图一起消失。
    @ViewBuilder private func karaokeRealtimeSection() -> some View {
        Section(header: Text("karaoke_realtime".localized)) {
            Text(verbatim: karaoke.realtime.isEmpty ? "…" : karaoke.realtime)
                .font(.footnote)
                .monospacedDigit()
        }
        .onAppear { karaoke.refreshRealtime() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            karaoke.refreshRealtime()
        }
    }

    @ViewBuilder private func karaokeSection() -> some View {
        Section(
            header: Text("karaoke_section".localized),
            footer: Text("karaoke_description".localized)
        ) {
            ForEach(KaraokeModelStore.Kind.allCases, id: \.rawValue) { kind in
                HStack {
                    // 读的是 `karaoke.installed`（`@Published`）而不是当场问磁盘：
                    // 后者删完模型这一行不会重算，看起来就像删除键没生效。
                    Text(verbatim: Self.modelTitle(kind, installed: karaoke.installed[kind] ?? false))
                        .font(.footnote)
                    Spacer()
                    // 两颗键按状态**只出现一颗**。
                    //
                    // 并排放的时候它们都是绿色的、只差一个字，靠右又贴在一起，
                    // 想删模型却点中"下载"是很容易发生的事 —— 而"下载"在已装好的
                    // 模型上会把整份重下一遍。装好了就没有可下的，没装就没有可删的。
                    if karaoke.installed[kind] == true {
                        Button("karaoke_remove".localized, role: .destructive) {
                            karaoke.remove(kind)
                        }
                        .disabled(karaoke.activity.isBusy)
                    } else {
                        Button("karaoke_download".localized) {
                            karaoke.startDownload(kind)
                        }
                        .disabled(karaoke.activity.isBusy)
                    }
                }
            }

            Button("karaoke_import".localized) {
                karaokeImportShown = true
            }
            .disabled(karaoke.activity.isBusy)

            // 跑动期间（下载或自检）这两颗换成「取消」：一轮完整扫描几分钟，
            // 没有出口等于逼用户杀 App。
            if karaoke.activity.isBusy {
                Button("karaoke_cancel".localized, role: .destructive) {
                    karaoke.cancel()
                }
            } else {
                Button("karaoke_run".localized) {
                    karaoke.startSelfTest()
                }

                // 「算子落在哪个设备上」：单独一颗，不进自检的扫描循环 —— 它要为每份模型
                // 重新编译一次，并进去等于把本来几分钟的自检再拖长一倍。
                Button("karaoke_compute_units".localized) {
                    karaoke.checkComputeUnits()
                }
            }

            // 进度：下载与自检共用一条。`fraction` 为 nil 时画不定态 —— 自检的
            // 「首窗编译」那一段真的测不出比例，画一条假的确定进度只会骗人。
            if karaoke.activity.isBusy {
                VStack(alignment: .leading, spacing: 6) {
                    if let fraction = karaoke.fraction {
                        ProgressView(value: fraction) {
                            Text(verbatim: karaoke.status)
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } currentValueLabel: {
                            Text(verbatim: "\(Int((fraction * 100).rounded()))%")
                                .font(.caption)
                                .monospacedDigit()
                        }
                    } else {
                        ProgressView {
                            Text(verbatim: karaoke.status)
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            if !karaoke.lines.isEmpty {
                Text(karaoke.lines.joined(separator: "\n"))
                    .font(.caption)
                    .monospaced()
                    .textSelection(.enabled)
            }
        }
        // 进页面先问一遍磁盘：下载可能在别的页面完成过。
        .onAppear { karaoke.refreshInstalled() }
    }

    /// 一行「模型名 + 装没装」。状态由 `karaoke.installed` 传入，视图不直接碰磁盘。
    private static func modelTitle(_ kind: KaraokeModelStore.Kind, installed: Bool) -> String {
        installed
            ? "\(kind.displayName): ready"
            : "\(kind.displayName): not downloaded"
    }

    /// 「测试 Apple Music 令牌」：结果直接画在按钮下面，同时写调试日志。
    @ViewBuilder private func appleMusicSelfTestSection() -> some View {
        Section(
            header: Text("apple_self_test_section".localized),
            footer: Text("apple_self_test_description".localized)
        ) {
            Button("apple_self_test_run".localized) {
                appleSelfTestLines = AppleMusicOfficialTtmlLyricsRepository.runTokenSelfTest()
            }
            if !appleSelfTestLines.isEmpty {
                Text(appleSelfTestLines.joined(separator: "\n"))
                    .font(.caption)
                    .monospaced()
                    .textSelection(.enabled)
            }
        }
    }
}
