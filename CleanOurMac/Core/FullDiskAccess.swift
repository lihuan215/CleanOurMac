import Foundation
import AppKit

/// 完全磁盘访问（FDA）状态探测
///
/// macOS 14 起，未授权的应用读取邮件、Safari 数据、其他用户目录等
/// 只会得到“不存在”，扫描器因此会静默少扫。这里用代表性路径做只读探测。
enum FullDiskAccess {
    enum Status {
        /// 已授权
        case granted
        /// 明确被拒绝（读到 EPERM / EACCES）
        case denied
        /// 目录都不存在，无法判断
        case unknown

        var title: String {
            switch self {
            case .granted: return L("已授权")
            case .denied: return L("未授权")
            case .unknown: return L("无法判断")
            }
        }
    }

    static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    )!

    /// 可能因缺少授权而扫描不到的目录，用于界面提示
    static let protectedLocations = [
        "~/Library/Mail",
        "~/Library/Safari",
        "~/Library/Messages",
        "~/Library/Application Support/MobileSync",
        "/Library/Application Support/com.apple.TCC"
    ]

    static func probe() -> Status {
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/Library/Safari",
            "\(home)/Library/Mail",
            "\(home)/Library/Messages",
            "\(home)/Library/Application Support/MobileSync",
            "/Library/Application Support/com.apple.TCC"
        ]

        var sawDenied = false
        var sawReadable = false

        for path in candidates {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
                continue
            }
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: path)
                sawReadable = true
            } catch let error as NSError {
                if error.code == NSFileReadNoPermissionError || error.code == Int(EACCES) || error.code == Int(EPERM) {
                    sawDenied = true
                }
            }
        }

        if sawDenied { return .denied }
        return sawReadable ? .granted : .unknown
    }

    static func openSettings() {
        NSWorkspace.shared.open(settingsURL)
    }
}
