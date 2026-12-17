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

    static func scan() async -> [HostExtension] {
        let result = await Shell.run("/usr/bin/pluginkit", ["-m", "-v"])
        guard result.ok else { return [] }

        var items: [HostExtension] = []
        var seen: Set<String> = []

        for line in result.output.components(separatedBy: "\n") where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let item = parse(line), !seen.contains(item.id) else { continue }
            seen.insert(item.id)
            items.append(item)
        }

        return items.sorted {
            if $0.kind != $1.kind {
                return KindOrder.index(of: $0.kind) < KindOrder.index(of: $1.kind)
            }
            return $0.hostName.localizedStandardCompare($1.hostName) == .orderedAscending
        }
    }

    private enum KindOrder {
        static func index(of kind: HostExtension.Kind) -> Int {
            HostExtension.Kind.allCases.firstIndex(of: kind) ?? 99
        }
    }

    private static func parse(_ line: String) -> HostExtension? {
        // 行首可能带 + / - 启用状态列（未标状态的行以空格对齐），先把状态列剥掉
        let stripped = line.trimmingCharacters(in: .whitespaces)
        let enabled = !stripped.hasPrefix("-")
        let body: String
        if stripped.hasPrefix("-") || stripped.hasPrefix("+") {
            body = String(stripped.dropFirst())
        } else {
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
        guard identifier.contains("."), !identifier.hasPrefix("(") else { return nil }

        guard let path = fields.last, path.hasPrefix("/") else { return nil }
        // 系统自带扩展不在管理范围内
        guard !path.hasPrefix("/System/") else { return nil }

        let date = fields.count >= 3 ? fields[fields.count - 2] : ""
        let id = "\(identifier)@\(path)"

        return HostExtension(
            id: id,
            identifier: identifier,
            version: version,
            path: path,
            date: date,
            enabled: enabled,
            kind: kind(identifier: identifier, path: path)
        )
    }

    private static func kind(identifier: String, path: String) -> HostExtension.Kind {
        let haystack = (identifier + " " + path).lowercased()
        if haystack.contains("findersync") || haystack.contains("finder") { return .finder }
        if haystack.contains("safari") { return .safari }
        if haystack.contains("quicklook") || haystack.contains("qlgenerator") { return .quickLook }
        if haystack.contains("spotlight") { return .spotlight }
        return .other
    }

    static func setEnabled(_ item: HostExtension, enabled: Bool) async -> ActionResult {
        let result = await Shell.run("/usr/bin/pluginkit",
                                     ["-e", enabled ? "use" : "ignore", "-i", item.identifier])
        if result.ok {
            return ActionResult(ok: true, message: enabled ? L("已启用 {0}", [String(describing: (item.hostName))]) : L("已停用 {0}", [String(describing: (item.hostName))]))
        }
        if result.output.contains("Operation not permitted") {
            return ActionResult(ok: false, message: L("系统保护了这个扩展，需要在系统设置中调整"))
        }
        return ActionResult(ok: false, message: result.output.isEmpty ? L("操作失败") : result.output)
    }
}
