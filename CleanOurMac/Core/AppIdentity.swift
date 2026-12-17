import Foundation
import Security

/// 应用身份信息：签名 Team、App Group entitlements、vendor 等
enum AppIdentity {
    struct SigningInfo {
        let teamID: String?
        let groupIDs: [String]
    }

    private static let lock = NSLock()
    private static var cache: [String: SigningInfo] = [:]

    static func signingInfo(for url: URL) -> SigningInfo {
        let path = url.standardizedFileURL.path
        lock.lock()
        if let cached = cache[path] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let info = readSigningInfo(path: path)
        lock.lock()
        cache[path] = info
        lock.unlock()
        return info
    }

    private static func readSigningInfo(path: String) -> SigningInfo {
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(
            URL(fileURLWithPath: path) as CFURL, SecCSFlags(rawValue: 0), &staticCode
        )
        guard createStatus == errSecSuccess, let code = staticCode else {
            return SigningInfo(teamID: nil, groupIDs: [])
        }

        var infoCF: CFDictionary?
        let infoStatus = SecCodeCopySigningInformation(
            code, SecCSFlags(rawValue: 0x2), &infoCF
        )
        guard infoStatus == errSecSuccess, let info = infoCF as? [String: Any] else {
            return SigningInfo(teamID: nil, groupIDs: [])
        }

        let team = (info["teamid"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var groups: [String] = []
        if let entitlements = info["entitlements"] as? [String: Any],
           let list = entitlements["com.apple.security.application-groups"] as? [String] {
            groups = list
        }
        return SigningInfo(teamID: team, groupIDs: groups)
    }

    /// "Bartender 6" → "Bartender"
    static func strippingTrailingDigits(_ name: String) -> String {
        name.replacingOccurrences(of: #"\s+\d+(\.\d+)*\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// 从 com.vendor.App 中提取 vendor（跳过过于通用的名称）
    static func vendor(from bundleID: String) -> String? {
        let parts = bundleID.split(separator: ".").map(String.init)
        guard parts.count >= 3 else { return nil }
        let vendor = parts[1]
        guard vendor.count >= 2 else { return nil }
        let generic: Set<String> = ["apple", "google", "microsoft"]
        return generic.contains(vendor.lowercased()) ? nil : vendor
    }

    /// 容器/组容器名里的团队前缀：88L2Q4487U.com.tencent.WeWorkMac → (com.tencent.WeWorkMac, 88L2Q4487U)
    static func splitTeamPrefix(_ value: String) -> (key: String, teamID: String?) {
        guard let dot = value.firstIndex(of: ".") else { return (value, nil) }
        let head = String(value[..<dot])
        guard head.count == 10, head.allSatisfy({ $0.isUppercase || $0.isNumber }) else {
            return (value, nil)
        }
        return (String(value[value.index(after: dot)...]), head)
    }
}
