import Foundation
import SwiftUI

/// 取消标志。探针在每一轮循环里问它一次 —— 模型推理是同步调用，`Task.isCancelled`
/// 在推理期间根本没机会被检查，所以只能用这种主动轮询的旗子。
///
/// 单独成一个类型是为了跨线程：写的一方在界面线程，读的一方在自检的后台任务上。
final class KaraokeCancelToken {
    private let lock = NSLock()
    private var value = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func cancel() {
        lock.lock()
        value = true
        lock.unlock()
    }

    func reset() {
        lock.lock()
        value = false
        lock.unlock()
    }
}

/// 「卡拉OK人声分离」这一节的**运行状态**，从视图里提出来。
///
/// 为什么不能留在视图的 `@State` 里：自检一跑就是几分钟，用户几乎一定会切走再回来。
/// `@State` 在页面重建时就没了 —— 按钮变回可点、进度条消失，而上一轮的后台任务还在跑。
/// 再点一次就是两轮并发推理：更慢、更烫，两个任务还会抢同一份模型目录。
///
/// 所以这里做成单例：任务、进度、结果、取消标志都挂在它上面，页面只是它的观察者。
final class KaraokeProbeModel: ObservableObject {

    static let shared = KaraokeProbeModel()

    enum Activity: Equatable {
        case idle
        case downloading(KaraokeModelStore.Kind)
        case selfTest

        var isBusy: Bool { self != .idle }
    }

    @Published private(set) var activity: Activity = .idle

    /// 0…1；`nil` 表示这一段测不出比例（进度条画成不定态）。
    @Published private(set) var fraction: Double?

    /// 进度条下面那行说明，例如「separator-ane.mlcontrol: first window」。
    @Published private(set) var status: String = ""

    /// 上一次的结果，每步一行。
    @Published private(set) var lines: [String] = []

    /// 模型装没装。
    ///
    /// 单独一个 `@Published` 而不是让视图去调 `KaraokeProbe.modelTitle(kind)`：
    /// 那个函数读的是磁盘，SwiftUI 无从知道它变了 —— 删完模型那一行文字不会重算，
    /// 用户看到的是"删了但还写着 ready"，自然觉得删除键没生效。
    ///
    /// 每次删除 / 下载结束 / 页面出现都重算一次。
    @Published private(set) var installed: [KaraokeModelStore.Kind: Bool] = [:]

    /// 实时链路的一行统计：算过几个窗、每窗平均/最大耗时、欠载次数、hop 与延迟。
    ///
    /// 这一行回答的是「开着人声消除真的跟得上吗」——自检给的是"一个窗要在多久内算完"，
    /// 而这一行给的是**正在播的这首**实际算成了什么。页面每秒刷一次。
    @Published private(set) var realtime: String = ""

    func refreshRealtime() {
        let next = KaraokeEngine.realtimeReport
        if next != realtime { realtime = next }
    }

    private let cancelToken = KaraokeCancelToken()

    /// 进度回调每秒能来几十次，全推给 SwiftUI 会把主线程压住。
    /// 只在这一档以上才更新界面；1.0 无条件写。
    private static let publishStep = 0.005

    private var lastPublished: Double = -1

    private init() {
        // 初始化时先问一遍磁盘。
        //
        // 不能只靠页面的 `onAppear`：那一下要等 SwiftUI 排到第一次布局之后，
        // 而在这之前 `installed` 是空字典 —— 视图拿到 `nil` 就会当成"没装"，
        // 于是**已经装好的模型先显示成可下载**。点下去就是重下一遍。
        var state: [KaraokeModelStore.Kind: Bool] = [:]
        for kind in KaraokeModelStore.Kind.allCases {
            state[kind] = KaraokeModelStore.isInstalled(kind)
        }
        installed = state
    }

    // MARK: - 下载

    func startDownload(_ kind: KaraokeModelStore.Kind) {
        guard !activity.isBusy else { return }
        cancelToken.reset()
        activity = .downloading(kind)
        lines = []
        publish(0, "starting")

        Task {
            let result = await KaraokeProbe.download(kind) { [weak self] fraction, file in
                DispatchQueue.main.async { self?.publish(fraction, file) }
            }
            DispatchQueue.main.async {
                self.lines = result
                self.finish()
                self.refreshInstalled()
            }
        }
    }

    // MARK: - 自检

    func startSelfTest() {
        guard !activity.isBusy else { return }
        cancelToken.reset()
        activity = .selfTest
        lines = []
        publish(0, "starting")

        let token = cancelToken
        Task {
            let result = await KaraokeProbe.run(
                progress: { [weak self] fraction, note in
                    DispatchQueue.main.async { self?.publish(fraction, note) }
                },
                isCancelled: { token.isCancelled }
            )
            DispatchQueue.main.async {
                self.lines = result
                self.finish()
            }
        }
    }

    /// 取消当前这一轮。
    ///
    /// 分两档处理，因为两件事的响应速度不一样：
    /// · **下载**能立刻停（`KaraokeDownloader.cancel` 是同步的），界面当场恢复；
    /// · **自检**只能等当前那一次推理结束 —— Core ML 没有取消入口，最长要等
    ///   `inferenceTimeout`（45 秒）。所以这里先把状态改成"取消中"并把按钮放出来，
    ///   后台任务真回来时再收尾，用户不必对着一个灰按钮干等。
    func cancel() {
        cancelToken.cancel()
        KaraokeProbe.cancelDownload()

        // 下载那条是同步停的，直接把界面收回来。
        if case .downloading = activity {
            finish()
            lines = ["cancelled"]
            return
        }

        // 自检：还在跑就只改文案，等后台任务返回。
        status = "cancelling — waiting for the current window to finish"
    }

    /// 删除模型：顺手把残留的续传数据与暂存目录一起清掉。
    func remove(_ kind: KaraokeModelStore.Kind) {
        guard !activity.isBusy else { return }
        lines = [KaraokeProbe.remove(kind)]
        fraction = nil
        status = ""
        refreshInstalled()
    }

    /// 重新问一遍磁盘：哪些模型装好了。删除 / 下载结束 / 页面出现时各调一次。
    func refreshInstalled() {
        var state: [KaraokeModelStore.Kind: Bool] = [:]
        for kind in KaraokeModelStore.Kind.allCases {
            state[kind] = KaraokeModelStore.isInstalled(kind)
        }
        installed = state
    }

    func importMix(from url: URL) {
        lines = [KaraokeProbe.importMix(from: url)]
    }

    /// 最近一次下载失败的那一行（`KaraokeProbe.download` 把它写成 `failed: …`）。
    ///
    /// 「实验」页没有调试页那种整段输出，失败原因只留这一行 —— 否则一颗"下载"
    /// 点完没反应、也没有任何解释，用户只能以为按键坏了。
    var failureLine: String? {
        guard !activity.isBusy else { return nil }
        return lines.first { $0.hasPrefix("failed:") }
    }

    /// 从系统选择器失败回来的那条。
    func reportImportFailure(_ error: Error) {
        lines = ["import failed: \(error.localizedDescription)"]
    }

    // MARK: - 计算单元（算子落在哪个设备上）

    /// 单独一个动作，不进自检的计时扫描：`MLComputePlan` 要为每一档计算单元把模型
    /// 完整加载并编译一次，塞进扫描会让本来就要几分钟的自检再翻一倍。
    ///
    /// 这一档本身也很慢（30 MB 模型单档几十秒、两档一分钟起），所以和其它动作一样
    /// 报进度、可取消 —— 否则界面只有一个转圈，用户只能干等到怀疑卡死。
    func checkComputeUnits() {
        guard !activity.isBusy else { return }
        cancelToken.reset()
        activity = .selfTest
        lines = []
        publish(nil, "reading the compute plan")

        let token = cancelToken
        Task {
            let result = await KaraokeProbe.checkComputeUnits(
                progress: { [weak self] fraction, note in
                    DispatchQueue.main.async { self?.publish(fraction, note) }
                },
                isCancelled: { token.isCancelled }
            )
            DispatchQueue.main.async {
                self.lines = result
                self.finish()
            }
        }
    }

    // MARK: - 内部

    private func finish() {
        activity = .idle
        fraction = nil
        status = ""
        lastPublished = -1
    }

    private func publish(_ fraction: Double?, _ status: String) {
        self.status = status
        guard let fraction = fraction else {
            self.fraction = nil
            return
        }
        // 百分比文字走上面那行，进度条本身没必要每一帧都重画。
        if fraction >= 1 || fraction - lastPublished >= Self.publishStep {
            lastPublished = fraction
            self.fraction = min(max(fraction, 0), 1)
        }
    }
}
