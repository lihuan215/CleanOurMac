import Foundation

/// 扫描取消令牌：跨线程安全，供后台扫描循环轮询
final class ScanToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

extension ScanToken {
    /// 统一取消判断：优先看本次扫描自己的令牌，同时兼容全局开关
    static func cancelled(_ token: ScanToken?) -> Bool {
        token?.isCancelled == true || ScanCancellation.shared.isCancelled
    }
}
