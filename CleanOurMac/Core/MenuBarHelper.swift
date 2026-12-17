import Foundation
import AppKit
import ServiceManagement

/// 独立菜单栏进程的注册、拉起与保活（移植自 MacSai，BSD-3-Clause）。
/// helper 内嵌在 `CleanOurMac.app/Contents/Library/LoginItems/CleanOurMacMenu.app`，
/// 通过 `SMAppService.loginItem(identifier:)` 注册为登录项，退出主程序后仍常驻菜单栏。
@MainActor
final class MenuBarHelper {
    static let shared = MenuBarHelper()

    private let service = SMAppService.loginItem(identifier: MenuBarShared.helperBundleIdentifier)
    private var terminationObserver: NSObjectProtocol?
    private var launchInFlight = false

    private init() {}

    private var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: MenuBarShared.helperBundleIdentifier).isEmpty
    }

    private var helperURL: URL {
        Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/LoginItems/\(MenuBarShared.helperAppName).app")
    }

    /// 主程序启动时调用：注册登录项，并在 helper 未运行时将其拉起
    func start() {
        observeTerminationIfNeeded()
        MenuBarShared.setUserQuit(false)
        Task { @MainActor in
            try? registerIfNeeded()
            await ensureRunning(registerIfNeeded: false)
        }
    }

    // MARK: - 注册与启动

    private func registerIfNeeded() throws {
        guard service.status != .enabled else { return }
        try service.register()
    }

    private func ensureRunning(registerIfNeeded shouldRegister: Bool) async {
        guard !MenuBarShared.isUserQuit() else { return }
        if shouldRegister {
            try? registerIfNeeded()
        }
        // 等待宽限，避免与 SMAppService 自身的拉起竞争
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard !MenuBarShared.isUserQuit(), !isRunning else { return }
        try? launchHelper()
    }

    private func launchHelper() throws {
        guard !isRunning, !launchInFlight else { return }
        guard FileManager.default.fileExists(atPath: helperURL.path) else {
            throw NSError(
                domain: "CleanOurMac.MenuBarHelper",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: L("找不到内嵌的菜单栏组件")]
            )
        }
        launchInFlight = true
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: helperURL, configuration: configuration) { [weak self] _, error in
            Task { @MainActor in
                self?.launchInFlight = false
                if let error {
                    NSLog("CleanOurMac: 无法启动菜单栏组件：\(error.localizedDescription)")
                }
            }
        }
    }

    private func observeTerminationIfNeeded() {
        guard terminationObserver == nil else { return }
        terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == MenuBarShared.helperBundleIdentifier else { return }
            Task { @MainActor in
                guard let self else { return }
                guard !MenuBarShared.isUserQuit() else { return }
                await self.ensureRunning(registerIfNeeded: false)
            }
        }
    }
}
