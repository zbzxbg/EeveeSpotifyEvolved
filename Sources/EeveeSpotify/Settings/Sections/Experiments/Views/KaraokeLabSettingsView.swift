import Combine
import SwiftUI
import UniformTypeIdentifiers

/// 「卡拉OK 自检与诊断」：从「实验」页的卡拉OK开关进来的二级页。
///
/// 这一页收的是**验证工具**，不是日常设置：
/// · 模型的下载 / 删除，导入一首歌做整曲分离、自检；
/// · 实时链路 —— 正在播的这一首每个窗实际算了多久、有没有欠载；
/// · 计算单元 —— 一个窗必须在 hop 内算完，这是这条链路唯一的硬开关；
/// · 缓存探测 —— 密钥抓不抓得到、缓存文件解不解得开。
///
/// 整页挂在 `ExperimentsOptions.karaokeVocalRemoval` 后面：开关关着时只显示一句提示，
/// 不给下载、不给跑自检 —— 这些工具只对打开了卡拉OK的人有意义。
struct KaraokeLabSettingsView: View {
    /// 自检 / 下载的状态挂在单例上：一跑几分钟，切走再回来不能丢（见 `KaraokeProbeModel`）。
    @StateObject private var karaoke = KaraokeProbeModel.shared

    /// 缓存探测的状态，同样是单例：一次探测要试几十个解密假设。
    @StateObject private var cacheProbe = CacheProbeModel.shared

    /// 模型文件的系统选择器。宿主 Spotify.app 没开文件共享，「文件」App 里看不到它的
    /// Documents，所以只能从这里把文件送进沙盒。
    @State private var importShown = false

    /// 计算单元选择器：初值取已存的那一档，改完写回 `UserDefaults`。
    @State private var units = KaraokeComputeUnits.current

    private var isUnlocked: Bool {
        UserDefaults.experimentsOptions.karaokeVocalRemoval
    }

    var body: some View {
        List {
            if isUnlocked {
                modelsSection()
                realtimeSection()
                computeUnitsSection()
                cacheProbeSection()
            } else {
                Section {
                    Text("karaoke_lab_needs_switch".localized)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
                // inset-grouped（胶囊卡片）—— 与其余自建页一致
        .listStyle(InsetGroupedListStyle())
        // 试听文件的入口。这是唯一能把文件送进这个沙盒的路 —— 宿主 App 的 Info.plist
        // 没有开文件共享。
        .fileImporter(
            isPresented: $importShown,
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

    // MARK: - 模型与自检

    /// 模型下载 / 删除 + 导入 + 自检 + 算子落点查询。
    ///
    /// 按钮在跑动期间换成「取消」—— 一轮完整扫描几分钟，没有出口等于逼用户杀 App。
    @ViewBuilder private func modelsSection() -> some View {
        Section(
            header: Text("karaoke_section".localized),
            footer: Text("karaoke_description".localized)
        ) {
            ForEach(KaraokeModelStore.Kind.allCases, id: \.rawValue) { kind in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: kind.displayName)
                        // 读 `karaoke.installed`（`@Published`）而不是当场问磁盘：
                        // 删完模型这一行不重算的话，看起来就像删除键没生效。
                        Text(verbatim: karaoke.installed[kind] == true
                            ? "karaoke_model_downloaded".localized
                            : "karaoke_model_missing".localized)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    // 两颗键按状态**只出现一颗**：并排放的时候它们只差一个字，
                    // 想删模型却点中「下载」会把整份重下一遍。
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
                importShown = true
            }
            .disabled(karaoke.activity.isBusy)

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
            // 「首窗编译」那一段真的测不出比例，画假的确定进度只会骗人。
            if karaoke.activity.isBusy {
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

    // MARK: - 实时链路

    /// 自检回答"这个模型能不能用"，这一行回答"现在这首是否跟得上"。
    ///
    /// 数据来自 `KaraokeEngine` 的每窗计时。每秒刷一次只在页面上跑 ——
    /// 退出页面订阅随视图一起消失。
    @ViewBuilder private func realtimeSection() -> some View {
        Section(header: Text("karaoke_realtime".localized)) {
            Text(verbatim: karaoke.realtime.isEmpty ? "…" : karaoke.realtime)
                .font(.footnote)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { karaoke.refreshRealtime() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            karaoke.refreshRealtime()
        }
    }

    // MARK: - 计算单元

    /// 同一个模型换芯片，单窗耗时能差一到两个数量级。
    ///
    /// 改完要重新加载模型才生效 —— 人声消除开着时就关开一次，让它按新设置重建。
    @ViewBuilder private func computeUnitsSection() -> some View {
        Section(header: Text("karaoke_compute_unit_picker".localized)) {
            Picker("karaoke_compute_unit_picker".localized, selection: $units) {
                ForEach(KaraokeComputeUnits.selectable, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: units) { _, next in
                UserDefaults.container.set(next.rawValue, forKey: KaraokeComputeUnits.defaultsKey)
                guard KaraokeEngine.isEnabled else { return }
                KaraokeEngine.setEnabled(false)
                KaraokeEngine.setEnabled(true)
            }
        }
    }

    // MARK: - 缓存探测

    /// 只读且只解到内存：不写文件、不产生可分享的东西。解出来的字节在 `SAPCacheProbe`
    /// 里校验完立刻清掉，这一页只显示判定与来源标签。
    ///
    /// 必须先播一首歌并让它缓存一会儿 —— 观察层要等 Spotify 自己走过缓存键构造与
    /// 密钥设置，才有映射和密钥可用。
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
}
