import Foundation
import Sparkle

/// CleanOurMac 自身的更新通道（Sparkle 2）：
/// - 菜单「CleanOurMac › 检查更新…」手动检查
/// - Info.plist 的 SUFeedURL 指向 appcast，SUPublicEDKey 校验更新包签名
/// - 自动检查由 SUEnableAutomaticChecks 控制，更新安装界面由 Sparkle 提供
@MainActor
final class AppUpdater: NSObject, ObservableObject {
    static let shared = AppUpdater()

    private let controller: SPUStandardUpdaterController

    override private init() {
        controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        super.init()
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }

    var canCheckForUpdates: Bool {
        controller.updater.canCheckForUpdates
    }
}
