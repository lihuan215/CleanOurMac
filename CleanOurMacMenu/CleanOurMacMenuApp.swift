import SwiftUI
import AppKit

@main
struct CleanOurMacMenuApp: App {
    init() {
        enforceSingleInstance()
    }

    var body: some Scene {
        MenuBarExtra {
            HelperPanelView()
        } label: {
            Image("MenuBarIcon")
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .frame(width: 18, height: 18)
        }
        .menuBarExtraStyle(.window)
    }

    /// 只保留最早启动的一份 helper，避免 SMAppService 与 NSWorkspace 两条启动路径互相打架
    private func enforceSingleInstance() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let myPID = ProcessInfo.processInfo.processIdentifier
        let running = NSWorkspace.shared.runningApplications
        let me = running.first { $0.processIdentifier == myPID }
        let siblings = running.compactMap { app -> MenuBarInstance? in
            guard app.bundleIdentifier == bundleID, app.processIdentifier != myPID else { return nil }
            return MenuBarInstance(pid: app.processIdentifier, launchDate: app.launchDate)
        }
        if MenuBarInstancePolicy.shouldExitAsDuplicate(selfPID: myPID, selfLaunchDate: me?.launchDate, siblings: siblings) {
            exit(0)
        }
    }
}

