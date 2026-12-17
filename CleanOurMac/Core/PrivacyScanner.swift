import Foundation
import AppKit

/// 一条隐私痕迹
struct PrivacyItem: Identifiable, Hashable {
    let url: URL
    let size: Int64
    let modified: Date?
    let isDirectory: Bool
    let category: Category
    /// 面向用户的说明，例如“Chrome 历史记录”
    let label: String

    var id: String { url.path }
    var name: String { label.isEmpty ? url.lastPathComponent : label }

    enum Category: String, CaseIterable, Identifiable {
        case browser, recent

        var id: String { rawValue }

        var title: String {
            switch self {
            case .browser: return L("浏览器数据")
            case .recent: return L("最近项目")
            }
        }

        var icon: String {
            switch self {
            case .browser: return "safari"
            case .recent: return "clock.arrow.circlepath"
            }
        }

        var detail: String {
            switch self {
            case .browser: return L("浏览历史、Cookie 与网页缓存")
            case .recent: return L("系统记录的最近打开文件与服务器")
            }
        }
    }

    var entry: ScanEntry {
        ScanEntry(url: url, size: size, modified: modified, isDirectory: isDirectory)
    }
}

struct PrivacyScanResult {
    var items: [PrivacyItem] = []
    var runningBrowsers: [String] = []

    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }

    func size(of category: PrivacyItem.Category) -> Int64 {
        items.filter { $0.category == category }.reduce(0) { $0 + $1.size }
    }
}

/// 隐私痕迹扫描：浏览器数据与“最近项目”
enum PrivacyScanner {
    private struct Source {
        let label: String
        let category: PrivacyItem.Category
        let patterns: [String]
    }

    private static let sources: [Source] = [
        Source(label: L("Safari 历史记录"), category: .browser, patterns: [
            "~/Library/Safari/History.db",
            "~/Library/Safari/Downloads.plist"
        ]),
        Source(label: L("Safari 缓存"), category: .browser, patterns: [
            "~/Library/Caches/com.apple.Safari"
        ]),
        Source(label: L("Chrome 历史记录"), category: .browser, patterns: [
            "~/Library/Application Support/Google/Chrome/*/History",
            "~/Library/Application Support/Google/Chrome/*/Cookies",
            "~/Library/Application Support/Google/Chrome/*/Local Storage"
        ]),
        Source(label: L("Chrome 缓存"), category: .browser, patterns: [
            "~/Library/Caches/Google/Chrome"
        ]),
        Source(label: L("Edge 历史记录"), category: .browser, patterns: [
            "~/Library/Application Support/Microsoft Edge/*/History",
            "~/Library/Application Support/Microsoft Edge/*/Cookies",
            "~/Library/Application Support/Microsoft Edge/*/Local Storage"
        ]),
        Source(label: L("Brave 历史记录"), category: .browser, patterns: [
            "~/Library/Application Support/BraveSoftware/Brave-Browser/*/History",
            "~/Library/Application Support/BraveSoftware/Brave-Browser/*/Cookies",
            "~/Library/Application Support/BraveSoftware/Brave-Browser/*/Local Storage"
        ]),
        Source(label: L("Firefox 历史记录"), category: .browser, patterns: [
            "~/Library/Application Support/Firefox/Profiles/*/places.sqlite",
            "~/Library/Application Support/Firefox/Profiles/*/cookies.sqlite"
        ]),
        Source(label: L("Firefox 缓存"), category: .browser, patterns: [
            "~/Library/Caches/Firefox"
        ]),
        Source(label: L("最近使用的文件"), category: .recent, patterns: [
            "~/Library/Application Support/com.apple.sharedfilelist/*.sfl2",
            "~/Library/Application Support/com.apple.sharedfilelist/*.sfl3"
        ])
    ]

    private static let browserBundleIDs: [String: String] = [
        "com.apple.Safari": "Safari",
        "com.google.Chrome": "Chrome",
        "com.microsoft.edgemac": "Edge",
        "com.brave.Browser": "Brave",
        "org.mozilla.firefox": "Firefox"
    ]

    static func scan(token: ScanToken? = nil) async -> PrivacyScanResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var items: [PrivacyItem] = []
                var seen: Set<String> = []

                for source in sources {
                    if ScanToken.cancelled(token) { break }
                    for pattern in source.patterns {
                        for url in FS.resolve(pattern) where !seen.contains(url.path) {
                            seen.insert(url.path)
                            guard !ExclusionStore.shared.isExcluded(url) else { continue }
                            let info = FS.info(of: url)
                            items.append(PrivacyItem(
                                url: url,
                                size: info.size,
                                modified: info.modified,
                                isDirectory: info.isDirectory,
                                category: source.category,
                                label: source.label
                            ))
                        }
                    }
                }

                let running: [String] = NSWorkspace.shared.runningApplications.compactMap { app -> String? in
                    guard let id = app.bundleIdentifier else { return nil }
                    return browserBundleIDs[id]
                }

                let sorted = items
                    .filter { $0.size > 0 }
                    .sorted { $0.size > $1.size }
                continuation.resume(returning: PrivacyScanResult(items: sorted, runningBrowsers: running))
            }
        }
    }

    // MARK: - 剪贴板

    /// 剪贴板上文本内容的字节数，用于展示
    static func clipboardSize() -> Int {
        let pasteboard = NSPasteboard.general
        if let data = pasteboard.data(forType: .string) {
            return data.count
        }
        if let types = pasteboard.types, !types.isEmpty,
           let data = pasteboard.data(forType: types[0]) {
            return data.count
        }
        return 0
    }

    static func clipboardSummary() -> String {
        guard clipboardSize() > 0 else { return L("剪贴板为空") }
        let pasteboard = NSPasteboard.general
        let kind: String
        if pasteboard.data(forType: .string) != nil {
            kind = L("文本")
        } else if pasteboard.data(forType: .tiff) != nil || pasteboard.data(forType: .png) != nil {
            kind = L("图片")
        } else if pasteboard.data(forType: .fileURL) != nil {
            kind = L("文件")
        } else {
            kind = L("其他内容")
        }
        return L("剪贴板中有{0} · {1}", [String(describing: (kind)), String(describing: (Format.bytes(Int64(clipboardSize()))))])
    }

    static func clearClipboard() {
        NSPasteboard.general.clearContents()
    }
}
