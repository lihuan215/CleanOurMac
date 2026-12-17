import Foundation

/// 避免扫描触碰 Apple Music / TV 等媒体资料库，否则 macOS 会反复弹出媒体资料库授权框
enum MediaLibraryGuard {
    static func isProtected(_ url: URL) -> Bool {
        let home = NSHomeDirectory()
        let path = url.standardizedFileURL.path
        let directPrefixes = [
            home + "/Music/Music",
            home + "/Music/TV",
            home + "/Music/MusicMedia",
            home + "/Library/Caches/com.apple.Music",
            home + "/Library/Caches/com.apple.MusicMedia",
            home + "/Library/Application Support/Music",
            home + "/Library/Application Support/com.apple.Music",
            home + "/Library/Application Support/com.apple.MusicMedia",
            home + "/Pictures/Photos Library.photoslibrary"
        ]
        for prefix in directPrefixes where path == prefix || path.hasPrefix(prefix + "/") {
            return true
        }

        if let rest = path.components(separatedBy: "/Library/Containers/").last,
           rest != path {
            let name = (rest.split(separator: "/").first.map(String.init) ?? "").lowercased()
            if name.hasPrefix("com.apple.music") || name.hasPrefix("com.apple.tv")
                || name.hasPrefix("com.apple.itunes") {
                return true
            }
        }
        if let rest = path.components(separatedBy: "/Library/Group Containers/").last,
           rest != path {
            let name = (rest.split(separator: "/").first.map(String.init) ?? "").lowercased()
            if name.hasPrefix("group.com.apple.music") || name.hasPrefix("group.com.apple.tv")
                || name.hasPrefix("group.com.apple.itunes") {
                return true
            }
        }
        return false
    }
}
