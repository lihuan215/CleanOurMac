import Foundation

/// 独立菜单栏进程的单实例仲裁（移植自 MacSai，BSD-3-Clause）。
/// macOS 不会像普通应用那样对 LSUIElement 应用按 bundle id 去重，
/// 而 SMAppService 与 NSWorkspace 两条启动路径可能同时拉起两份进程。
struct MenuBarInstance: Equatable {
    let pid: Int32
    let launchDate: Date?

    init(pid: Int32, launchDate: Date?) {
        self.pid = pid
        self.launchDate = launchDate
    }
}

enum MenuBarInstancePolicy {
    /// 保留启动时间最早的一份（启动时间相同则保留 PID 最小的一份），避免两份进程互相退出
    static func shouldExitAsDuplicate(
        selfPID: Int32,
        selfLaunchDate: Date?,
        siblings: [MenuBarInstance]
    ) -> Bool {
        guard !siblings.isEmpty else { return false }
        let selfInstance = MenuBarInstance(pid: selfPID, launchDate: selfLaunchDate)
        let keeper = (siblings + [selfInstance]).min { rank($0) < rank($1) }
        return keeper?.pid != selfPID
    }

    /// 缺少启动时间的进程排在后面；两个未知时间再按 PID 排序，保证全序
    private static func rank(_ instance: MenuBarInstance) -> (Date, Int32) {
        (instance.launchDate ?? .distantFuture, instance.pid)
    }
}
