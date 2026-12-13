import Foundation

/// 导入的 IR 在设置页与渲染线程之间的那一层：读盘、记名字、把"该不该在链上"告诉 `AudioDSP`。
///
/// 与 `AudioDSPAutoEq` 同一个分工 —— 这条文件管存储与状态，实时线程那半边在 `AudioDSP` 里。
/// 载体不同：参数均衡是几行文本，存 `UserDefaults`；IR 是几十 KB 到几 MB 的波形，存在容器里
/// 的一个固定文件（`AudioDSPImpulseStore`），键里只留显示名。
///
/// 状态用一把自己的锁包住：写入在设置页（主线程），读取除了主线程还有音频控制线程
/// （`AudioDSP.noteFormat` 换采样率时会重算抽头）。`current` 是一份带数组的结构体，
/// 无锁跨线程读到的可能是写了一半的值。
enum AudioDSPImpulseLibrary {

    private static let lock = NSLock()
    private static var stored: AudioDSPImpulse?
    private static var storedToken = 0
    /// 盘上的那份只读一次：`syncWithSettings()` 会在进页面、开关、导入之后各调一次，
    /// 每次都从磁盘读一遍 IR 没有意义。
    private static var didLoad = false

    /// 上一次导入是否失败（设置页据此显示一行提示）。
    private(set) static var lastImportFailed = false

    /// 每次换文件 / 移除都 +1：`AudioDSP` 用它判断"该重新算抽头了"，不必逐样本比数组。
    static var token: Int {
        lock.lock(); defer { lock.unlock() }
        return storedToken
    }

    /// 已经解析好的那一份；`nil` = 没装或读不出来。
    static var current: AudioDSPImpulse? {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    static var name: String? { UserDefaults.dspImpulseName }
    static var hasProfile: Bool { current != nil && name != nil }

    /// 按盘上的文件接上当前该生效的那一份。读不出来就按"没装"处理，并清掉名字与文件 ——
    /// 只清一半会让设置页显示一个永远不生效的档名。
    static func loadStored() {
        lock.lock()
        let alreadyLoaded = didLoad
        didLoad = true
        lock.unlock()
        guard !alreadyLoaded else { return }

        guard let data = AudioDSPImpulseStore.load(),
              let impulse = AudioDSPImpulse.wav(
                  data,
                  name: UserDefaults.dspImpulseName ?? "impulse.wav"
              ) else {
            lock.lock()
            stored = nil
            lock.unlock()
            UserDefaults.dspImpulseName = nil
            AudioDSPImpulseStore.remove()
            return
        }

        lock.lock()
        stored = impulse
        storedToken &+= 1
        lock.unlock()
    }

    /// 导入一份 `.wav`。解析与落盘都成功才换档；失败只留一行提示，不动现有的那一份。
    @discardableResult
    static func importProfile(data: Data, name: String) -> Bool {
        guard let impulse = AudioDSPImpulse.wav(data, name: name),
              AudioDSPImpulseStore.save(data) else {
            lastImportFailed = true
            return false
        }
        lastImportFailed = false
        lock.lock()
        stored = impulse
        storedToken &+= 1
        didLoad = true
        lock.unlock()
        UserDefaults.dspImpulseName = name
        // 先在锁外落盘键与重算，再走一次同步：`syncWithSettings()` 会回头读 `current`，
        // 拿着锁调它就是把两把锁的顺序交给调用方。
        AudioDSP.syncWithSettings()
        return true
    }

    static func removeProfile() {
        lastImportFailed = false
        lock.lock()
        stored = nil
        storedToken &+= 1
        didLoad = true
        lock.unlock()
        UserDefaults.dspImpulseName = nil
        UserDefaults.dspImpulseEnabled = false
        AudioDSPImpulseStore.remove()
        AudioDSP.syncWithSettings()
    }
}
