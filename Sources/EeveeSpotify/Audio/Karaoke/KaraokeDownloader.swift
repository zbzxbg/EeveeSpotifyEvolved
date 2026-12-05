import CryptoKit
import Foundation

/// 模型文件的后台下载器：字节级进度、断点续传、退到后台也不断。
///
/// 为什么不用 `URLSession.shared.data(from:)`：那是「整个文件读进内存再落盘」。
/// 209 MB 的 `weights/weight.bin` 会让内存峰值翻倍，而且一旦失败（切后台、网络抖动、
/// App 被回收）已经下完的部分全部作废，只能从 0 重来 —— 用户看到的就是"下载/导入不动"。
///
/// 这里改用 `URLSessionDownloadTask` + 后台会话：
/// · 字节直接落到系统临时目录，不经过我们的内存；
/// · 进度按字节回报（`didWriteData`），所以进度条是真的，不是按文件跳 5 下；
/// · 失败时把 `resumeData` 存进容器，下次点「下载」从断点继续；
/// · 后台会话在 App 挂起期间由系统继续传输。
///
/// 一次只跑一个任务：模型目录是「全下完再整体搬走」的，两个任务并发写同一个 staging
/// 只会互相覆盖。第二个请求直接抛 `.busy`。
///
/// 会话标识固定：App 被系统回收后重新拉起时，只有用同一个标识重建会话才能收到上一次
/// 没跑完的事件。本进程内只建一次，不 invalidate（后台会话本身要活到进程结束）。
final class KaraokeDownloader: NSObject {

    static let shared = KaraokeDownloader()

    /// 后台会话标识。换掉它等于丢掉所有进行中的下载。
    static let sessionIdentifier = "com.eeveespotify.karaoke.download"

    enum DownloadError: LocalizedError {
        case busy
        case cancelled
        case noSpace(need: Int, have: Int)
        case badStatus(Int, String)
        case sizeMismatch(String, Int, Int)
        case digestMismatch(String)
        case moveFailed(String, String)

        var errorDescription: String? {
            switch self {
            case .busy:
                return "another download is already running"
            case .cancelled:
                return "cancelled"
            case .noSpace(let need, let have):
                return "needs about \(need / 1_000_000) MB free, this device has \(have / 1_000_000) MB"
            case .badStatus(let code, let path):
                return "HTTP \(code) on \(path)"
            case .sizeMismatch(let path, let want, let got):
                return "\(path): expected \(want) bytes, got \(got)"
            case .digestMismatch(let path):
                return "\(path): SHA-256 mismatch"
            case .moveFailed(let path, let detail):
                return "\(path): could not be stored — \(detail)"
            }
        }
    }

    // MARK: - 任务状态

    /// 一次下载的全部可变状态。只在 `stateQueue` 上读写。
    private final class Job {
        let kind: KaraokeModelStore.Kind
        let files: [KaraokeModelStore.File]
        let staging: URL
        let totalBytes: Double
        let progress: (Double, String) -> Void

        var index = 0
        /// 已经落盘的前几个文件加起来的字节数。
        var doneBytes: Double = 0
        var task: URLSessionDownloadTask?
        var continuation: CheckedContinuation<Void, Error>?
        var cancelled = false

        init(
            kind: KaraokeModelStore.Kind,
            files: [KaraokeModelStore.File],
            staging: URL,
            progress: @escaping (Double, String) -> Void
        ) {
            self.kind = kind
            self.files = files
            self.staging = staging
            self.totalBytes = Double(files.reduce(0) { $0 + $1.bytes })
            self.progress = progress
        }

        var currentFile: KaraokeModelStore.File? {
            index < files.count ? files[index] : nil
        }
    }

    /// 串行队列：任务状态、委托回调、续传数据的读写全在这上面。
    private let stateQueue = DispatchQueue(label: "com.eeveespotify.karaoke.download.state")

    /// 校验单独一条队列：209 MB 的 SHA-256 要一秒左右，压在委托队列上会卡住所有回调。
    private let verifyQueue = DispatchQueue(
        label: "com.eeveespotify.karaoke.download.verify",
        qos: .utility
    )

    /// 只在 `stateQueue` 上访问。
    private var activeJob: Job?

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(
            withIdentifier: KaraokeDownloader.sessionIdentifier
        )
        // 交给系统按"合适时机"调度会让进度条长时间不动 —— 用户点了下载就该开始传。
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.waitsForConnectivity = true
        configuration.httpMaximumConnectionsPerHost = 1

        // 委托回调必须串行：一个任务一个任务地下，状态机才有意义。
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.underlyingQueue = stateQueue
        return URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }()

    private override init() {
        super.init()
    }

    // MARK: - 入口

    /// 下载一个模型到正式目录。`progress` 的第一个参数是 0…1 的整体进度。
    ///
    /// 成功返回时模型已经通过大小与 SHA-256 校验并整体搬进了正式目录；
    /// 失败抛出的错误会带上具体是哪个文件、为什么。
    ///
    /// 同一个模型已经在下载时再点一次，会拿到 `.busy` 而不是**另起一份** ——
    /// 两条任务写同一个 staging 会互相覆盖，结果是一份谁也不认识的半成品。
    func download(
        _ kind: KaraokeModelStore.Kind,
        progress: @escaping (Double, String) -> Void
    ) async throws {
        let files = KaraokeModelStore.files(of: kind)
        try prepareContainer()

        // 后台会话要真的被创建出来，否则 delegate 收不到任何东西。
        _ = session

        try checkSpace(for: kind)

        let staging = KaraokeModelStore.stagingURL(for: kind)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        let job = Job(kind: kind, files: files, staging: staging, progress: progress)

        // 强引用 `self`：这是个单例，不存在"活着的时候被释放"的情况，而 `[weak self]`
        // 一旦真的取到 nil，`continuation` 就永远没人 resume —— 调用方永久挂起。
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stateQueue.async {
                guard self.activeJob == nil else {
                    continuation.resume(throwing: DownloadError.busy)
                    return
                }
                job.continuation = continuation
                self.activeJob = job
                self.startNextFile(job)
            }
        }

        // ⚠️ 走到这里**不代表成功**：取消也是"continuation 被 resume 成 error 然后抛出去"，
        // 而取消发生在 `didFinishDownloadingTo` 与 `verify` 之间时，`withCheckedThrowingContinuation`
        // 已经返回，控制流会继续往下 —— 于是把一个刚被取消的暂存目录搬进正式目录。
        // 表现就是"点了取消，模型却装上了"或"删除之后又冒出来"。
        // 所以 commit 之前必须再确认一次：这次 job 还是活的、且没被取消。
        try stateQueue.sync {
            guard activeJob == nil, !job.cancelled else {
                throw DownloadError.cancelled
            }
        }
        try commit(kind)
    }

    /// 取消当前任务。已经下完的部分留在 staging，半截的由 `resumeData` 记着。
    ///
    /// 用 `sync` 而不是 `async`：用户点取消之后界面要**立刻**回到可操作状态，
    /// 而 `async` 只是排进队列 —— 如果此刻队列上正压着一次 209 MB 的 SHA-256 校验
    /// （在 `verifyQueue` 上跑，但结果要回 `stateQueue` 落地），那一下取消要等它读完才生效。
    ///
    /// 死锁边界：`stateQueue` 同时是 URLSession 的 delegate 队列，所以这条**只能在主线程**调，
    /// `dispatchPrecondition` 把约束变成运行期可查的。
    func cancel() {
        dispatchPrecondition(condition: .onQueue(.main))
        stateQueue.sync {
            guard let job = self.activeJob else { return }
            job.cancelled = true
            if let task = job.task {
                task.cancel()
            }
            // 无论有没有正在跑的任务，都当场收尾：等 URLSession 的
            // `didCompleteWithError` 回来可能还要一拍，而界面已经显示"取消中"了。
            finish(job, error: DownloadError.cancelled)
        }
    }

    /// 丢掉某个模型残留的续传数据与暂存目录。
    ///
    /// **同步等它做完再返回**：调用方紧接着要删正式目录，而这两步都碰同一个
    /// `Application Support/EeveeSpotify/Karaoke`。异步排进去的话，删除可能先跑完、
    /// 而这里再把 `.staging-*` 写回来 —— 下一次 `missingFiles` 就会读到一半的目录。
    ///
    /// ⚠️ 只在主线程上调。`stateQueue` 同时是 URLSession 的 delegate 队列，
    /// 从 delegate 回调里 `sync` 到它自己会当场死锁；`dispatchPrecondition` 把这条
    /// 约束变成运行期可查的，而不是靠注释。
    func reset(_ kind: KaraokeModelStore.Kind) {
        dispatchPrecondition(condition: .onQueue(.main))
        stateQueue.sync {
            if let job = self.activeJob, job.kind == kind {
                job.cancelled = true
                job.task?.cancel()
                // 任务已取消，但它可能还挂在 `activeJob` 上：直接收尾，
                // 否则下一次 `download` 会撞上 `.busy`。
                finish(job, error: DownloadError.cancelled)
            }
            KaraokeModelStore.clearResumeData(of: kind)
            try? FileManager.default.removeItem(at: KaraokeModelStore.stagingURL(for: kind))
        }
    }

    // MARK: - 状态机（全部在 stateQueue 上）

    private func startNextFile(_ job: Job) {
        guard !job.cancelled else {
            finish(job, error: DownloadError.cancelled)
            return
        }
        guard let file = job.currentFile else {
            finish(job, error: nil)
            return
        }

        let destination = job.staging.appendingPathComponent(file.relativePath)

        // 上次已经下完、只是没轮到搬走的文件：大小对就跳过。
        // 这里不比 SHA-256 —— 与 `KaraokeModelStore.missingFiles` 的取舍一致：
        // 内容在下载时验过一次，之后只比大小，省掉几百 MB 的哈希。
        if let size = sizeOf(destination), size == file.bytes {
            job.doneBytes += Double(file.bytes)
            job.index += 1
            report(job, fraction: job.doneBytes / job.totalBytes, file: file)
            startNextFile(job)
            return
        }

        // 半截文件不能留：Core ML 读到缺文件的编译模型会在编译后端断言、把进程带走。
        try? FileManager.default.removeItem(at: destination)

        let remote = URL(string: KaraokeModelStore.remoteRoot + job.kind.rawValue + "/" + file.relativePath)!
        let task: URLSessionDownloadTask
        if let resume = try? Data(contentsOf: KaraokeModelStore.resumeURL(for: job.kind, file: file)),
           !resume.isEmpty {
            task = session.downloadTask(withResumeData: resume)
        } else {
            task = session.downloadTask(with: URLRequest(url: remote))
        }
        job.task = task
        task.resume()
    }

    private func report(_ job: Job, fraction: Double, file: KaraokeModelStore.File) {
        let clamped = min(max(fraction, 0), 1)
        job.progress(clamped, file.relativePath)
    }

    private func finish(_ job: Job, error: Error?) {
        guard activeJob === job else { return }
        activeJob = nil
        job.task = nil
        let continuation = job.continuation
        job.continuation = nil
        if let error = error {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
    }

    private func sizeOf(_ url: URL) -> Int? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.intValue
    }

    // MARK: - 落盘前后

    private func prepareContainer() throws {
        try FileManager.default.createDirectory(
            at: KaraokeModelStore.containerURL,
            withIntermediateDirectories: true
        )
    }

    /// 空间预检。要按「暂存目录 + 正式目录短暂并存」的两倍算 —— 搬完才删暂存。
    private func checkSpace(for kind: KaraokeModelStore.Kind) throws {
        let need = KaraokeModelStore.installedBytes(kind)
        let values = try? KaraokeModelStore.containerURL.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        )
        guard let available = values?.volumeAvailableCapacityForImportantUsage else { return }
        guard available >= Int64(need) * 2 else {
            throw DownloadError.noSpace(need: need, have: Int(available))
        }
    }

    /// 把整份暂存目录搬进正式目录。先删旧的：半成品目录会让 `isInstalled` 误判。
    private func commit(_ kind: KaraokeModelStore.Kind) throws {
        let staging = KaraokeModelStore.stagingURL(for: kind)
        let root = KaraokeModelStore.modelURL(for: kind)
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: root)
        try fileManager.createDirectory(at: KaraokeModelStore.containerURL, withIntermediateDirectories: true)
        do {
            try fileManager.moveItem(at: staging, to: root)
        } catch {
            throw DownloadError.moveFailed(kind.rawValue, error.localizedDescription)
        }
        KaraokeModelStore.clearResumeData(of: kind)
    }

    private func verify(_ job: Job, file: KaraokeModelStore.File, at url: URL) {
        verifyQueue.async {
            let result = Self.check(file, at: url)
            self.stateQueue.async {
                guard self.activeJob === job else { return }
                guard !job.cancelled else {
                    self.finish(job, error: DownloadError.cancelled)
                    return
                }
                switch result {
                case .success:
                    try? FileManager.default.removeItem(
                        at: KaraokeModelStore.resumeURL(for: job.kind, file: file)
                    )
                    job.doneBytes += Double(file.bytes)
                    job.index += 1
                    self.report(job, fraction: job.doneBytes / job.totalBytes, file: file)
                    self.startNextFile(job)
                case .failure(let error):
                    // 校验失败的字节没有留着的价值：删掉，下次从 0 下这一个文件。
                    try? FileManager.default.removeItem(at: url)
                    try? FileManager.default.removeItem(
                        at: KaraokeModelStore.resumeURL(for: job.kind, file: file)
                    )
                    self.finish(job, error: error)
                }
            }
        }
    }

    private static func check(
        _ file: KaraokeModelStore.File,
        at url: URL
    ) -> Result<Void, DownloadError> {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
              size.intValue == file.bytes else {
            let got = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
            return .failure(.sizeMismatch(file.relativePath, file.bytes, got))
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .failure(.moveFailed(file.relativePath, "could not be read back"))
        }
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try? handle.read(upToCount: 1 << 20)
            guard let data = chunk, !data.isEmpty else { break }
            hasher.update(data: data)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == file.sha256 else {
            return .failure(.digestMismatch(file.relativePath))
        }
        return .success(())
    }
}

// MARK: - URLSessionDownloadDelegate

extension KaraokeDownloader: URLSessionDownloadDelegate {

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let job = activeJob, job.task === downloadTask, let file = job.currentFile else { return }
        // 续传时 `totalBytesWritten` 含已经下过的部分，所以直接拿它比整份文件大小。
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : Int64(file.bytes)
        let withinFile = Double(totalBytesWritten) / Double(max(expected, 1))
        let overall = (job.doneBytes + min(withinFile, 1) * Double(file.bytes)) / job.totalBytes
        report(job, fraction: overall, file: file)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didResumeAtOffset fileOffset: Int64,
        expectedTotalBytes: Int64
    ) {
        guard let job = activeJob, job.task === downloadTask, let file = job.currentFile else { return }
        let resumed = job.doneBytes + Double(fileOffset)
        report(job, fraction: resumed / job.totalBytes, file: file)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let job = activeJob, job.task === downloadTask, let file = job.currentFile else { return }

        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            finish(job, error: DownloadError.badStatus(http.statusCode, file.relativePath))
            return
        }

        let destination = job.staging.appendingPathComponent(file.relativePath)
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? FileManager.default.removeItem(at: destination)
            // `location` 只在这个回调里有效，必须当场搬走。
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            finish(job, error: DownloadError.moveFailed(file.relativePath, error.localizedDescription))
            return
        }
        verify(job, file: file, at: destination)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let job = activeJob, job.task === task else { return }
        // 成功的那条由 `didFinishDownloadingTo` 接管 —— 它已经把任务推进到下一个文件了。
        // 失败才会走到这里。
        guard let error = error else { return }
        let nsError = error as NSError
        job.task = nil

        if let file = job.currentFile,
           let resume = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data,
           !resume.isEmpty {
            try? resume.write(to: KaraokeModelStore.resumeURL(for: job.kind, file: file))
        }

        if job.cancelled || nsError.code == NSURLErrorCancelled {
            finish(job, error: DownloadError.cancelled)
        } else {
            finish(job, error: error)
        }
    }
}
