import Foundation

/// 删除前的安全边界校验：
/// 1. 只允许白名单目录下的子项（不允许删除白名单目录本身）
/// 2. 解析父目录中的符号链接，防止通过符号链接逃逸到受保护目录
/// 3. 拒绝根路径、相对路径、`.`/`..` 路径段与控制字符
/// 4. 系统关键位置与白名单内的敏感子项强制保护
enum DeletionGuard {

    /// 允许删除其“子项”的目录（目录本身永远不会被删除）
    private static let allowedRoots: [String] = {
        let home = NSHomeDirectory()
        return [
            // 用户目录
            home + "/.Trash",
            home + "/Downloads",
            home + "/Desktop",
            home + "/Documents",
            home + "/Pictures",
            home + "/Movies",
            home + "/Music",
            home + "/Applications",
            // 隐私与邮件模块会清理 Safari 历史、邮件附件
            home + "/Library/Safari",
            home + "/Library/Mail",
            home + "/Library/Mail Downloads",
            home + "/Library/Caches",
            home + "/Library/Logs",
            home + "/Library/Preferences",
            home + "/Library/Application Support",
            home + "/Library/Application Scripts",
            home + "/Library/Saved Application State",
            home + "/Library/Containers",
            home + "/Library/Group Containers",
            home + "/Library/HTTPStorages",
            home + "/Library/WebKit",
            home + "/Library/Cookies",
            home + "/Library/Internet Plug-Ins",
            home + "/Library/PreferencePanes",
            home + "/Library/QuickLook",
            home + "/Library/Screen Savers",
            home + "/Library/Services",
            home + "/Library/LaunchAgents",
            home + "/Library/pnpm",
            home + "/.npm",
            home + "/.cargo",
            home + "/.gradle",
            // 开发缓存限制到具体子目录，避免误删整个 Xcode 目录
            home + "/Library/Developer/Xcode/DerivedData",
            home + "/Library/Developer/Xcode/ModuleCache.noindex",
            home + "/Library/Developer/Xcode/iOS DeviceSupport",
            home + "/Library/Developer/Xcode/watchOS DeviceSupport",
            home + "/Library/Developer/Xcode/Archives",
            home + "/Library/Developer/CoreSimulator/Caches",
            // 系统级共享目录
            "/Applications",
            "/Library/Caches",
            "/Library/Logs",
            "/Library/Preferences",
            "/Library/Application Support",
            "/Library/PrivilegedHelperTools",
            "/Library/LaunchAgents",
            "/Library/LaunchDaemons",
            "/Library/Internet Plug-Ins",
            "/Library/PreferencePanes",
            "/Library/QuickLook",
            "/Library/Screen Savers",
            "/Library/Services",
            "/Library/Extensions",
            "/private/var/db/receipts",
            // 外接卷：仅允许删除卷内子项，卷根目录本身受保护
            "/Volumes"
        ].map(canonicalPath)
    }()

    /// 允许直接删除的特定叶子路径（本身就是一个缓存目录，而不是目录的子项）
    private static let allowedExactPaths: Set<String> = Set([
        NSHomeDirectory() + "/Library/Developer/Xcode/ModuleCache.noindex",
        // 隐私清理中的 Shell 命令历史文件
        NSHomeDirectory() + "/.zsh_history",
        NSHomeDirectory() + "/.zhistory",
        NSHomeDirectory() + "/.bash_history",
        NSHomeDirectory() + "/.local/share/fish/fish_history"
    ].map(canonicalPath))

    /// 即使位于白名单目录内也绝对不可删除的关键路径（精确匹配）
    private static let protectedExactPaths: Set<String> = {
        let home = NSHomeDirectory()
        let paths = [
            home,
            home + "/Library",
            home + "/Library/Application Support/MobileSync",
            // 备份目录整体不可删，但其中的单份备份（由规则清理）仍可删除
            home + "/Library/Application Support/MobileSync/Backup",
            home + "/Library/Application Support/CrashReporter",
            home + "/Library/Preferences/SystemConfiguration",
            home + "/Library/Developer/Xcode",
            home + "/Library/Developer/Xcode/DerivedData",
            home + "/Library/Developer/CoreSimulator",
            home + "/Library/Containers",
            home + "/Library/Group Containers",
            home + "/Library/Containers/com.apple.Safari",
            home + "/Library/Group Containers/group.com.apple",
            "/Applications",
            "/Library",
            "/Library/Application Support/Apple",
            "/Library/Preferences/SystemConfiguration",
            "/System",
            "/usr",
            "/bin",
            "/sbin",
            "/private",
            "/etc",
            "/var",
            "/tmp",
            "/dev",
            "/Volumes",
            "/cores"
        ]
        return Set(paths.map(canonicalPath))
    }()

    /// 连同其下所有内容一起保护的路径前缀
    private static let protectedPrefixes: [String] = {
        let home = NSHomeDirectory()
        return [
            home + "/Library/Preferences/SystemConfiguration",
            home + "/Library/Application Support/Apple",
            "/Library/Preferences/SystemConfiguration",
            "/Library/Application Support/Apple"
        ].map(canonicalPath)
    }()

    private static let homeContainersRoot = canonicalPath(NSHomeDirectory() + "/Library/Containers")
    private static let homeGroupContainersRoot = canonicalPath(NSHomeDirectory() + "/Library/Group Containers")

    /// 校验并返回删除用的规范化 URL；不通过时返回原因
    static func authorize(_ url: URL) -> (url: URL?, reason: String?) {
        let raw = url.path
        guard raw.hasPrefix("/"),
              !raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return (nil, L("安全校验未通过：路径无效"))
        }

        // 先在不做词法折叠的前提下检查路径段，避免 `symlink/../` 这类路径绕过
        let trimmed = raw.count > 1 && raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        guard !trimmed.contains("//") else {
            return (nil, L("安全校验未通过：路径无效"))
        }
        let components = trimmed.split(separator: "/").map(String.init)
        guard let name = components.last, !name.isEmpty,
              !components.contains("."), !components.contains("..") else {
            return (nil, L("安全校验未通过：路径无效"))
        }

        // 只解析父目录中的符号链接；最后一段保持原样（要删的是链接本身而不是目标）
        let parentPath = components.count > 1
            ? "/" + components.dropLast().joined(separator: "/")
            : "/"
        let resolvedParent = URL(fileURLWithPath: parentPath).resolvingSymlinksInPath().path
        let canonicalPath = (resolvedParent == "/" ? "" : resolvedParent) + "/" + name
        let canonical = URL(fileURLWithPath: canonicalPath)

        guard canonicalPath != "/", !isProtected(canonicalPath) else {
            return (nil, L("安全校验未通过：受保护路径"))
        }
        let allowed = allowedExactPaths.contains(canonicalPath)
            || allowedRoots.contains { isStrictDescendant(canonicalPath, of: $0) }
            || isOrdinaryHomePath(canonicalPath)
        guard allowed else {
            return (nil, L("安全校验未通过：目标不在允许清理的目录内"))
        }
        return (canonical, nil)
    }

    /// 用户主目录下的普通目录（非隐藏、非 Library）允许用户主动选择后清理其子项，
    /// 供大文件、重复文件、相似图片与磁盘分析等模块使用；隐藏目录与 ~/Library 仍受白名单限制
    private static func isOrdinaryHomePath(_ path: String) -> Bool {
        let home = canonicalPath(NSHomeDirectory())
        guard isStrictDescendant(path, of: home) else { return false }
        let components = path.dropFirst(home.count + 1).split(separator: "/")
        // 顶层目录本身（如 ~/Desktop、~/Documents）永远不允许被删除，只能删其子项
        guard components.count >= 2 else { return false }
        let first = String(components[0])
        return !first.hasPrefix(".") && first != "Library"
    }

    /// 登录项 / 后台服务配置文件的额外约束：只能是 LaunchAgents / LaunchDaemons 下的直接 plist
    static func authorizeLaunchdPlist(_ url: URL) -> (url: URL?, reason: String?) {
        let verdict = authorize(url)
        guard let canonical = verdict.url else { return verdict }
        let home = NSHomeDirectory()
        let parents = [
            home + "/Library/LaunchAgents",
            "/Library/LaunchAgents",
            "/Library/LaunchDaemons"
        ].map(canonicalPath)
        guard parents.contains(where: { isImmediateChild(canonical.path, of: $0) }),
              canonical.pathExtension.lowercased() == "plist" else {
            return (nil, L("安全校验未通过：不是合法的后台服务配置"))
        }
        return (canonical, nil)
    }

    // MARK: - 规则判断

    private static func isProtected(_ path: String) -> Bool {
        // 媒体资料库（照片图库、音乐/视频资料库）整体不可删
        if MediaLibraryGuard.isProtected(URL(fileURLWithPath: path)) { return true }
        if protectedExactPaths.contains(path) { return true }
        // 外接卷的卷根目录本身不可删除，只允许删除卷内子项
        if immediateChildName(of: "/Volumes", in: path) != nil { return true }
        for prefix in protectedPrefixes where path == prefix || path.hasPrefix(prefix + "/") {
            return true
        }
        // Apple 自己的容器整体不可删（其子路径可以清理，例如 Safari 缓存）
        if let name = immediateChildName(of: homeContainersRoot, in: path), name.hasPrefix("com.apple.") {
            return true
        }
        if let name = immediateChildName(of: homeGroupContainersRoot, in: path),
           name.hasPrefix("com.apple.") || name.hasPrefix("group.com.apple.") {
            return true
        }
        return false
    }

    private static func isStrictDescendant(_ path: String, of root: String) -> Bool {
        guard root != "/" else { return false }
        return path.hasPrefix(root + "/") && path.count > root.count + 1
    }

    private static func isImmediateChild(_ path: String, of root: String) -> Bool {
        immediateChildName(of: root, in: path) != nil
    }

    private static func immediateChildName(of root: String, in path: String) -> String? {
        guard path.hasPrefix(root + "/") else { return nil }
        let rest = path.dropFirst(root.count + 1)
        guard !rest.isEmpty, !rest.contains("/") else { return nil }
        return String(rest)
    }

    private static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}
