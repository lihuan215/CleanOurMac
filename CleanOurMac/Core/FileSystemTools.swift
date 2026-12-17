import Foundation

/// 文件系统工具：路径解析、体积统计
enum FS {
    /// 展开 ~ 并对含通配符的路径做 glob
    static func expand(_ raw: String) -> String {
        (raw as NSString).expandingTildeInPath
    }

    /// 把规则里的路径模板解析成真实存在的 URL 列表（支持任意层级通配）
    static func resolve(_ template: String) -> [URL] {
        let expanded = expand(template)
        guard expanded.contains("*") || expanded.contains("?") || expanded.contains("[") else {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir) else { return [] }
            return [URL(fileURLWithPath: expanded, isDirectory: isDir.boolValue)]
        }

        var globResult = glob_t()
        defer { globfree(&globResult) }
        guard glob(expanded, 0, nil, &globResult) == 0 else { return [] }

        var urls: [URL] = []
        if let paths = globResult.gl_pathv {
            for index in 0..<Int(globResult.gl_pathc) {
                guard let cPath = paths[index] else { continue }
                urls.append(URL(fileURLWithPath: String(cString: cPath)))
            }
        }
        return urls
    }

    /// 递归统计体积（分配大小），跳过符号链接
    static func allocatedSize(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
                                      .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return 0 }
        if values.isSymbolicLink == true { return 0 }
        if values.isDirectory != true {
            return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
        }
        var total: Int64 = 0
        let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in true }
        )
        while let child = enumerator?.nextObject() as? URL {
            guard let v = try? child.resourceValues(forKeys: Set(keys)) else { continue }
            if v.isSymbolicLink == true || v.isDirectory == true { continue }
            total += Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? v.fileSize ?? 0)
        }
        return total
    }

    /// 单个条目的元信息
    static func info(of url: URL) -> (size: Int64, modified: Date?, isDirectory: Bool) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .isSymbolicLinkKey,
                                      .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey, .isPackageKey]
        guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return (0, nil, false) }
        if v.isSymbolicLink == true { return (0, v.contentModificationDate, false) }
        let isDir = v.isDirectory == true
        let size: Int64
        if isDir {
            size = allocatedSize(of: url)
        } else {
            size = Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? v.fileSize ?? 0)
        }
        return (size, v.contentModificationDate, isDir)
    }

    /// 目录下的第一层条目
    static func children(of url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        )) ?? []
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }
}

/// 把 shell 参数安全包成单引号字面量
enum Quote {
    static func shell(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScript(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }
}
