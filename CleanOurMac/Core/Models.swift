import Foundation

// MARK: - 风险等级

enum Risk: String, Codable {
    case safe
    case caution

    var label: String {
        switch self {
        case .safe: return L("安全")
        case .caution: return L("注意")
        }
    }
}

enum ItemKind: String, Codable {
    /// 清理条目的集合：通配路径的匹配项本身作为条目，非通配目录取第一层子项
    case entries
    /// 递归取目录下的文件
    case files
}

// MARK: - 扫描规则

/// 一条清理规则，全部数据来自 Resources/Rules.json，便于后续扩展
struct ScanRule: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let subtitle: String
    let icon: String
    let group: String
    let risk: Risk
    let requiresAdmin: Bool
    /// 支持 ~ 展开与结尾 /* 通配
    let paths: [String]
    let kind: ItemKind
    /// 只保留修改时间早于 N 天的条目
    let minAgeDays: Int?
    /// 只保留大于 N 字节的条目
    let minSize: Int64?
    let defaultSelected: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, subtitle, icon, group, risk, requiresAdmin
        case paths, kind, minAgeDays, minSize, defaultSelected
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "trash"
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? "系统垃圾"
        risk = try c.decodeIfPresent(Risk.self, forKey: .risk) ?? .safe
        requiresAdmin = try c.decodeIfPresent(Bool.self, forKey: .requiresAdmin) ?? false
        paths = try c.decode([String].self, forKey: .paths)
        kind = try c.decodeIfPresent(ItemKind.self, forKey: .kind) ?? .entries
        minAgeDays = try c.decodeIfPresent(Int.self, forKey: .minAgeDays)
        minSize = try c.decodeIfPresent(Int64.self, forKey: .minSize)
        defaultSelected = try c.decodeIfPresent(Bool.self, forKey: .defaultSelected) ?? true
    }

    private static var cache: [ScanRule]?

    /// 从 App Bundle 读取规则
    static func catalog() -> [ScanRule] {
        if let cache { return cache }
        guard let url = Bundle.main.url(forResource: "Rules", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let rules = try? JSONDecoder().decode([ScanRule].self, from: data) else {
            cache = []
            return []
        }
        cache = rules
        return rules
    }
}

// MARK: - 扫描结果

struct ScanEntry: Identifiable, Hashable {
    let url: URL
    let size: Int64
    let modified: Date?
    let isDirectory: Bool

    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var path: String { url.path }
}

struct RuleResult: Identifiable {
    let rule: ScanRule
    var entries: [ScanEntry] = []
    var totalSize: Int64 = 0
    /// 统计超时或无权限而被跳过的条目数
    var skipped: Int = 0
    /// 因连续超时提前放弃扫描
    var truncated: Bool = false

    var id: String { rule.id }
    var selectedByDefault: Bool { rule.defaultSelected && rule.risk == .safe }
}

// MARK: - 安全规则扫描缓存

/// 概览、智能扫描、菜单栏快速清理共用的安全规则体检缓存，避免同一轮操作重复遍历磁盘
@MainActor
final class SafeScanCache {
    static let shared = SafeScanCache()

    private var results: [RuleResult] = []
    private var storedAt: Date?
    private let ttl: TimeInterval = 120

    func cached() -> [RuleResult]? {
        guard let storedAt, Date().timeIntervalSince(storedAt) < ttl else { return nil }
        return results
    }

    func store(_ results: [RuleResult]) {
        self.results = results
        storedAt = Date()
    }

    func invalidate() {
        results = []
        storedAt = nil
    }
}

// MARK: - 清理报告

struct CleanReport {
    var freed: Int64 = 0
    var removed: [String] = []
    var failures: [(path: String, reason: String)] = []
    /// 试运行：只统计与列出，不实际删除
    var preview = false
    /// 命中排除项而被跳过的条目数
    var skipped = 0
    /// 原路径 -> 废纸篓路径，用于撤销还原
    var trashMap: [String: String] = [:]
    /// 其中被移到废纸篓的条目体积：只有清空废纸篓后才真正释放
    var trashedBytes: Int64 = 0

    var removedCount: Int { removed.count }
    var isPreview: Bool { preview }

    /// 试运行不能写“已释放”，否则等于骗人
    var freedSummary: String {
        preview ? L("试运行：本可释放 {0}", [String(describing: (Format.bytes(freed)))]) : L("已释放 {0}", [String(describing: (Format.bytes(freed)))])
    }
}

// MARK: - 格式化

enum Format {
    static func bytes(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: max(0, value))
    }

    /// 网络速率（每秒字节数），用于菜单栏与状态页
    static func rate(_ bytesPerSecond: Double) -> String {
        let value = max(0, bytesPerSecond)
        if value < 1024 { return String(format: "%.0f B/s", value) }
        if value < 1024 * 1024 { return String(format: "%.1f KB/s", value / 1024) }
        return String(format: "%.1f MB/s", value / 1024 / 1024)
    }

    static func count(_ value: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func date(_ date: Date?) -> String {
        guard let date else { return "—" }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }
}
