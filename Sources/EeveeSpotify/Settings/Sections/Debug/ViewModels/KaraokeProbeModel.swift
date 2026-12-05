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

    private let cancelToken = KaraokeCancelToken()

    /// 进度回调每秒能来几十次，全推给 SwiftUI 会把主线程压住。
    /// 只在这一档以上才更新界面；1.0 无条件写。
    private static let publishStep = 0.005

    private var lastPublished: Double = -1

    private init() {}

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

    /// 取消当前这一轮。自检在下一轮循环里退出；下载由 `KaraokeDownloader` 立刻停。
    func cancel() {
        cancelToken.cancel()
        KaraokeProbe.cancelDownload()
        status = "cancelling…"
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

    /// 从系统选择器失败回来的那条。
    func reportImportFailure(_ error: Error) {
        lines = ["import failed: \(error.localizedDescription)"]
    }

    // MARK: - 计算单元（算子落在哪个设备上）

    /// 单独一个动作，不进自检的扫描循环：`MLComputePlan` 要为每份模型重新编译一次，
    /// 塞进计时扫描会让本来就要几分钟的自检再翻一倍。
    func checkComputeUnits() {
        guard !activity.isBusy else { return }
        activity = .selfTest
        lines = []
        publish(nil, "reading the compute plan")

        Task {
            let result = await KaraokeProbe.checkComputeUnits()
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
