import Foundation

/// 用户废纸篓的统计与清空：移到废纸篓的条目在清空后才会真正释放磁盘空间
enum TrashService {
    struct Snapshot: Equatable {
        var count: Int = 0
        var size: Int64 = 0
        /// 是否能读取废纸篓目录：macOS 需要完全磁盘访问权限，拒绝时无法列出或统计
        var accessible: Bool = true

        var isEmpty: Bool { count == 0 }
    }

    static var trashURL: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".Trash", isDirectory: true)
    }

    /// 统计废纸篓中的顶层条目数与占用体积（递归统计目录，跳过符号链接）
    static func snapshot() -> Snapshot {
        var snapshot = Snapshot()
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(
                at: trashURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: []
            )
        } catch {
            let code = (error as NSError).code
            // 没有废纸篓目录视为空；权限不足单独标记，便于界面引导授权
            snapshot.accessible = code == NSFileReadNoSuchFileError
            return snapshot
        }
        for url in urls {
            snapshot.count += 1
            snapshot.size += FS.info(of: url).size
        }
        return snapshot
    }

    /// 清空废纸篓：逐项永久删除，复用 Cleaner 的排除项过滤、安全校验与失败提示
    static func empty() async -> CleanReport {
        let entries = FS.children(of: trashURL).map { url -> ScanEntry in
            let info = FS.info(of: url)
            return ScanEntry(url: url, size: info.size, modified: info.modified, isDirectory: info.isDirectory)
        }
        return await Cleaner.trash(entries)
    }
}
