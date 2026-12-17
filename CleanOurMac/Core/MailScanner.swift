import Foundation
import AppKit
import UniformTypeIdentifiers

/// 邮件附件缓存中的一个文件
struct MailAttachment: Identifiable, Hashable {
    let url: URL
    let size: Int64
    let modified: Date?
    let category: Category

    var id: String { url.path }
    var name: String { url.lastPathComponent }

    enum Category: String, CaseIterable, Identifiable {
        case image, document, archive, other

        var id: String { rawValue }

        var title: String {
            switch self {
            case .image: return L("图片")
            case .document: return L("文档")
            case .archive: return L("压缩包")
            case .other: return L("其他")
            }
        }

        var icon: String {
            switch self {
            case .image: return "photo"
            case .document: return "doc.text"
            case .archive: return "archivebox"
            case .other: return "paperclip"
            }
        }
    }
}

/// 邮件附件扫描：覆盖沙盒与旧版邮件目录
enum MailScanner {
    /// 「邮件」App 是否正在运行（运行中清理附件缓存可能导致已打开邮件需要重新下载附件）
    static var isMailRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.mail" }
    }

    private static var mailRoots: [URL] {
        let templates = [
            "~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads",
            "~/Library/Mail Downloads",
            "~/Library/Containers/com.apple.mail/Data/Library/Mail/V*/MailData/Attachments",
            "~/Library/Mail/V*/MailData/Attachments",
            "~/Library/Containers/com.apple.mail/Data/Library/Mail/V*/MailData/*/Attachments",
            "~/Library/Mail/V*/MailData/*/Attachments"
        ]

        var roots: [URL] = []
        var seen: Set<String> = []
        for template in templates {
            for url in FS.resolve(template) where !seen.contains(url.path) {
                seen.insert(url.path)
                roots.append(url)
            }
        }
        return roots
    }

    static func scan(token: ScanToken? = nil, progress: @escaping (Double) -> Void) async -> [MailAttachment] {
        let roots = mailRoots
        guard !roots.isEmpty else { return [] }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var attachments: [MailAttachment] = []
                var seen: Set<String> = []
                let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey,
                                              .totalFileAllocatedSizeKey, .fileSizeKey,
                                              .contentModificationDateKey]

                for (index, root) in roots.enumerated() {
                    if attachments.count >= 5000 || ScanToken.cancelled(token) { break }
                    guard let enumerator = FileManager.default.enumerator(
                        at: root,
                        includingPropertiesForKeys: keys,
                        options: [.skipsHiddenFiles, .skipsPackageDescendants],
                        errorHandler: { _, _ in true }
                    ) else { continue }

                    while let url = enumerator.nextObject() as? URL {
                        if ScanToken.cancelled(token) { break }
                        if ExclusionStore.shared.isExcluded(url) { continue }
                        guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                        if values.isSymbolicLink == true {
                            enumerator.skipDescendants()
                            continue
                        }
                        guard values.isRegularFile == true, !seen.contains(url.path) else { continue }
                        let size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
                        guard size > 0 else { continue }
                        seen.insert(url.path)
                        attachments.append(MailAttachment(
                            url: url,
                            size: size,
                            modified: values.contentModificationDate,
                            category: category(for: url)
                        ))
                        if attachments.count >= 5000 { break }
                    }

                    let ratio = Double(index + 1) / Double(roots.count)
                    DispatchQueue.main.async { progress(ratio) }
                }

                continuation.resume(returning: attachments.sorted { $0.size > $1.size })
            }
        }
    }

    static func category(for url: URL) -> MailAttachment.Category {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return .other }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .archive) || type.conforms(to: .zip) { return .archive }
        if type.conforms(to: .pdf) || type.conforms(to: .text)
            || type.conforms(to: .spreadsheet) || type.conforms(to: .presentation) {
            return .document
        }
        return .other
    }
}
