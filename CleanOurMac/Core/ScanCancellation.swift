import Foundation

/// 全局扫描取消开关
///
/// 同一时间只会有一个前台扫描在跑，所以用应用级开关即可；
/// 各扫描器在循环里轮询它，取消后返回已扫到的部分结果。
final class ScanCancellation {
    static let shared = ScanCancellation()

    private let lock = NSLock()
    private var flag = false

    private init() {}

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    /// 开始新扫描时复位
    func begin() {
        lock.lock()
        flag = false
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}
