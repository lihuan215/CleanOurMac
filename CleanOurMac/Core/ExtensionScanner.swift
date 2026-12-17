import Foundation

/// 一个第三方扩展（appex）
struct HostExtension: Identifiable {
    enum Kind: String, CaseIterable, Identifiable {
        case finder, safari, quickLook, spotlight, other

        var id: String { rawValue }

        var title: String {
            switch self {
            case .finder: return L("访达扩展")
            case .safari: return L("Safari 扩展")
            case .quickLook: return L("快速查看")
            case .spotlight: return "Spotlight"
            case .other: return L("其他扩展")
            }
        }

        var icon: String {
            switch self {
            case .finder: return "folder.badge.gearshape"
            case .safari: return "safari"
            case .quickLook: return "eye"
            case .spotlight: return "magnifyingglass"
            case .other: return "puzzlepiece.extension"
            }
        }
    }

    let id: String
    let identifier: String
    let version: String
    let path: String
    let date: String
    /// NSExtensionPointIdentifier（扩展点），读取失败时为 nil
    let extensionPoint: String?
    var enabled: Bool
    let kind: Kind

    /// 从 appex 路径推断宿主应用名
    var hostName: String {
        let components = path.components(separatedBy: "/")
        if let app = components.first(where: { $0.hasSuffix(".app") }) {
            return String(app.dropLast(4))
        }
        return identifier
    }

    var extensionName: String {
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? identifier : String(name.dropLast(6))
    }
}

/// 读取与管理第三方扩展（pluginkit）
enum ExtensionScanner {
    struct ActionResult {
        let ok: Bool
        let message: String
    }

    struct ScanOutcome {
        var items: [HostExtension] = []
        var error: String?
    }

    static func scan() async -> ScanOutcome {
        let result = await Shell.run("/usr/bin/pluginkit", ["-m", "-v"], timeout: 15)
        guard result.ok else {
            let detail = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            return ScanOutcome(error: detail.isEmpty ? L("读取扩展失败") : detail)
        }

        var items: [HostExtension] = []
        var seen: Set<String> = []

        for line in result.output.components(separatedBy: "\n") where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let item = parse(line), !seen.contains(item.id) else { continue }
            seen.insert(item.id)
            items.append(item)
        }

        let sorted = items.sorted {
            if $0.kind != $1.kind {
                return KindOrder.index(of: $0.kind) < KindOrder.index(of: $1.kind)
            }
            return $0.hostName.localizedStandardCompare($1.hostName) == .orderedAscending
        }
        return ScanOutcome(items: sorted, error: nil)
    }

    private enum KindOrder {
        static func index(of kind: HostExtension.Kind) -> Int {
            HostExtension.Kind.allCases.firstIndex(of: kind) ?? 99
        }
    }

    private static func parse(_ line: String) -> HostExtension? {
        // 行首可能是 + / - / ! / = 状态标记（未标状态的行以空格对齐），先把状态列剥掉
        let stripped = line.trimmingCharacters(in: .whitespaces)
        let statusChars: Set<Character> = ["+", "-", "!", "="]
        let enabled: Bool
        let body: String
        if let first = stripped.first, statusChars.contains(first) {
            enabled = !(first == "-" || first == "!")
            body = String(stripped.dropFirst())
        } else {
            enabled = true
            body = line
        }

        var fields = body
            .components(separatedBy: "\t")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        if fields.count < 3 {
            // 少数系统版本用多空格分隔，退化处理
            fields = body
                .split(separator: " ", omittingEmptySubsequences: true)
                .map(String.init)
            guard fields.count >= 2 else { return nil }
        }

        // 第一列形如 com.foo.bar(1.0)
        guard let identifierField = fields.first else { return nil }
        var identifier = identifierField
        var version = ""
        if let open = identifierField.firstIndex(of: "("),
           let close = identifierField.lastIndex(of: ")"),
           open < close {
            identifier = String(identifierField[identifierField.startIndex..<open])
                .trimmingCharacters(in: .whitespaces)
            version = String(identifierField[identifierField.index(after: open)..<close])
        }
        // 系统对没有版本号的扩展会输出 (null)，归一化为空
        if version == "null" || version == "(null)" { version = "" }
        guard identifier.contains("."), !identifier.hasPrefix("(") else { return nil }

        guard let path = fields.last, path.hasPrefix("/") else { return nil }
        // 系统自带扩展不在管理范围内
        guard !path.hasPrefix("/System/") else { return nil }

        let date = fields.count >= 3 ? fields[fields.count - 2] : ""
        let id = "\(identifier)@\(path)"

        let point = extensionPointIdentifier(path: path)
        return HostExtension(
            id: id,
            identifier: identifier,
            version: version,
            path: path,
            date: date,
            extensionPoint: point,
            enabled: enabled,
            kind: kind(identifier: identifier, path: path, extensionPoint: point)
        )
    }

    /// 读取 .appex 的 NSExtensionPointIdentifier
    private static func extensionPointIdentifier(path: String) -> String? {
        guard path.hasSuffix(".appex") else { return nil }
        let infoURL = URL(fileURLWithPath: path).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil
              ) as? [String: Any],
              let extensionInfo = plist["NSExtension"] as? [String: Any],
              let point = extensionInfo["NSExtensionPointIdentifier"] as? String else {
            return nil
        }
        return point
    }

    private static func kind(identifier: String, path: String, extensionPoint: String?) -> HostExtension.Kind {
        if let point = extensionPoint {
            let lower = point.lowercased()
            if lower.contains("findersync") || lower.contains("finder") { return .finder }
            if lower.contains("safari") { return .safari }
            if lower.contains("quicklook") { return .quickLook }
            if lower.contains("spotlight") { return .spotlight }
        }
        let haystack = (identifier + " " + path).lowercased()
        if haystack.contains("findersync") || haystack.contains("finder") { return .finder }
        if haystack.contains("safari") { return .safari }
        if haystack.contains("quicklook") || haystack.contains("qlgenerator") { return .quickLook }
        if haystack.contains("spotlight") { return .spotlight }
        return .other
    }

    static func setEnabled(_ item: HostExtension, enabled: Bool) async -> ActionResult {
        let result = await Shell.run("/usr/bin/pluginkit",
                                     ["-e", enabled ? "use" : "ignore", "-i", item.identifier],
                                     timeout: 15)
        if result.ok {
            return ActionResult(ok: true, message: enabled ? L("已启用 {0}", [String(describing: (item.hostName))]) : L("已停用 {0}", [String(describing: (item.hostName))]))
        }
        if result.output.contains("Operation not permitted") {
            return ActionResult(ok: false, message: L("系统保护了这个扩展，需要在系统设置中调整"))
        }
        return ActionResult(ok: false, message: result.output.isEmpty ? L("操作失败") : result.output)
    }
}
