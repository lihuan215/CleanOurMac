import Foundation
import AppKit
import Darwin

extension Notification.Name {
    /// 废纸篓里新出现了一个 .app，根视图据此提示清理残留
    static let trashDidReceiveApp = Notification.Name("trashDidReceiveApp")
}

/// 一次“应用已被拖进废纸篓”的卸载请求
struct UninstallRequest: Identifiable {
    let id = UUID()
    let appName: String
    let bundleID: String
    let appURL: URL
    let leftovers: [ScanEntry]

    var leftoverSize: Int64 { leftovers.reduce(0) { $0 + $1.size } }
}

/// 监看废纸篓：用户把 .app 拖进去后，主动提示还有哪些残留可以一起清理
final class TrashSentinel {
    static let shared = TrashSentinel()

    private var source: DispatchSourceFileSystemObject?
    private var descriptor: Int32 = -1
    private var known: Set<String> = []
    private var pending: DispatchWorkItem?

    private var trashURL: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".Trash", isDirectory: true)
    }

    private init() {}

    func start() {
        guard source == nil else { return }
        known = currentApps()

        let path = trashURL.path
        descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .extend, .rename, .delete],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            self?.scheduleCheck()
        }
        source.setCancelHandler { [weak self] in
            guard let self, self.descriptor >= 0 else { return }
            close(self.descriptor)
            self.descriptor = -1
        }
        source.resume()
        self.source = source
    }

    func stop() {
        source?.cancel()
        source = nil
        pending?.cancel()
        pending = nil
    }

    // MARK: - 检测

    private func currentApps() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: trashURL.path)) ?? []
        return Set(names.filter { $0.hasSuffix(".app") })
    }

    /// 拖入多个文件时会连续触发事件，合并成一次检查
    private func scheduleCheck() {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.check() }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: item)
    }

    private func check() {
        let apps = currentApps()
        let added = apps.subtracting(known)
        known = apps
        guard !added.isEmpty else { return }

        Task { @MainActor in
            for name in added {
                let url = trashURL.appendingPathComponent(name)
                guard let app = AppScanner.readApp(url) else { continue }
                let leftovers = await Task.detached(priority: .utility) {
                    AppScanner.leftovers(for: app)
                }.value

                let request = UninstallRequest(
                    appName: app.name,
                    bundleID: app.bundleID,
                    appURL: url,
                    leftovers: leftovers
                )
                NotificationCenter.default.post(name: .trashDidReceiveApp, object: request)

                guard !leftovers.isEmpty else { continue }
                await CleanScheduler.postNotification(
                    title: L("{0} 已移到废纸篓", [String(describing: (app.name))]),
                    body: L("还发现 {0} 项残留（偏好、缓存等，共 {1}），可以一并清理。", [String(describing: (leftovers.count)), String(describing: (Format.bytes(request.leftoverSize)))])
                )
            }
        }
    }
}
