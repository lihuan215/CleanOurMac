import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ActivityView: View {
    @EnvironmentObject private var history: HistoryStore
    @EnvironmentObject private var state: AppState
    @State private var filter: ActivityRecord.Kind?
    @State private var confirmClear = false
    /// 记录 ID -> 仍在废纸篓中、可还原的条目数
    @State private var restoreCounts: [UUID: Int] = [:]

    private var records: [ActivityRecord] {
        guard let filter else { return history.records }
        return history.records.filter { $0.kind == filter }
    }

    private func refreshRestoreCounts() {
        var counts: [UUID: Int] = [:]
        for record in history.records {
            guard let map = record.restoreMap, !map.isEmpty else { continue }
            counts[record.id] = map.values.filter { FileManager.default.fileExists(atPath: $0) }.count
        }
        restoreCounts = counts
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("活动记录"))
                        .font(.display(26, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text(L("累计释放 {0} · {1} 条记录", [String(describing: (Format.bytes(history.totalFreed))), String(describing: (history.records.count))]))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textFaint)
                }
                Spacer()
                Button(L("导出记录")) { exportRecords() }
                    .buttonStyle(GhostButtonStyle(compact: true))
                    .disabled(history.records.isEmpty)
                Button(L("清除记录")) { confirmClear = true }
                    .buttonStyle(GhostButtonStyle(compact: true))
                    .disabled(history.records.isEmpty)
            }
            .onAppear { refreshRestoreCounts() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refreshRestoreCounts()
            }
            .alert(L("清除全部活动记录？"), isPresented: $confirmClear) {
                Button(L("取消"), role: .cancel) {}
                Button(L("清除"), role: .destructive) {
                    history.clear()
                    restoreCounts = [:]
                }
            } message: {
                Text(L("清除后将无法再从活动记录把文件放回原处，此操作不可撤销。"))
            }
            .padding(.horizontal, 26)
            .padding(.top, 22)
            .padding(.bottom, 14)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip(L("全部"), kind: nil)
                    chip(L("系统垃圾"), kind: .cleanup)
                    chip(L("智能扫描"), kind: .smartCare)
                    chip(L("隐私清理"), kind: .privacy)
                    chip(L("重复文件"), kind: .duplicates)
                    chip(L("相似图片"), kind: .similarImages)
                    chip(L("大文件"), kind: .largeFiles)
                    chip(L("邮件附件"), kind: .mail)
                    chip(L("应用卸载"), kind: .uninstall)
                    chip(L("应用更新"), kind: .updater)
                    chip(L("系统维护"), kind: .optimize)
                    chip(L("登录项"), kind: .loginItem)
                }
                .padding(.horizontal, 26)
            }
            .padding(.bottom, 12)

            Divider().overlay(Theme.stroke)

            if records.isEmpty {
                EmptyHint(symbol: "clock", title: L("还没有记录"), detail: L("完成清理或维护后会在这里留下痕迹"))
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(records) { record in
                            HStack(spacing: 12) {
                                IconBadge(symbol: symbol(for: record.kind),
                                          gradient: gradient(for: record.kind),
                                          size: 32)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(Theme.text)
                                    Text(record.detail)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(Theme.textFaint)
                                    if let restored = record.restoredCount, restored > 0 {
                                        Text(L("已还原 {0} 项", [String(describing: (restored))]))
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(Theme.accent.opacity(0.85))
                                    }
                                }
                                Spacer()
                                if let map = record.restoreMap, !map.isEmpty {
                                    let available = restoreCounts[record.id] ?? map.count
                                    if available > 0 {
                                        Button(L("放回原处（{0}）", [String(describing: (available))])) {
                                            let outcome = history.restore(record)
                                            refreshRestoreCounts()
                                            if let first = outcome.failures.first {
                                                state.showToast(L("已还原 {0} 项，失败 {1} 项：{2}", [String(describing: (outcome.restored)), String(describing: (outcome.failed)), String(describing: (first.reason))]))
                                            } else if outcome.restored == 0 && outcome.missing > 0 {
                                                state.showToast(L("这些条目已不在废纸篓中（可能已被清空）"))
                                            } else {
                                                state.showToast(L("已还原 {0} 项", [String(describing: (outcome.restored))]))
                                            }
                                        }
                                        .buttonStyle(GhostButtonStyle(compact: true))
                                        .help(L("把移入废纸篓的条目放回原位置"))
                                    } else {
                                        Text(L("已不可还原"))
                                            .font(.system(size: 10))
                                            .foregroundStyle(Theme.textFaint)
                                            .help(L("相关文件已不在废纸篓中"))
                                    }
                                }
                                if record.freed > 0 {
                                    Text("+\(Format.bytes(record.freed))")
                                        .font(.numeric(11.5, weight: .semibold))
                                        .foregroundStyle(Theme.accent)
                                }
                                Text(Format.date(record.date))
                                    .font(.system(size: 10))
                                    .foregroundStyle(Theme.textFaint)
                                    .frame(width: 110, alignment: .trailing)
                            }
                            .card(padding: 12, radius: 12)
                        }
                    }
                    .padding(20)
                }
            }
        }
    }

    private func exportRecords() {
        let panel = NSSavePanel()
        panel.title = L("导出活动记录")
        panel.nameFieldStringValue = "CleanOurMac-Activity.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let formatter = ISO8601DateFormatter()
        var lines = ["date,kind,title,detail,freed_bytes,item_count,restorable_count"]
        for record in history.records {
            let fields = [
                formatter.string(from: record.date),
                record.kind.rawValue,
                record.title,
                record.detail,
                String(record.freed),
                String(record.itemCount),
                String(record.restoreMap?.count ?? 0)
            ].map(csvEscape)
            lines.append(fields.joined(separator: ","))
        }
        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            state.showToast(L("已导出 {0} 条记录", [String(describing: (history.records.count))]))
        } catch {
            state.showToast(L("导出失败：{0}", [String(describing: (error.localizedDescription))]))
        }
    }

    private func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    private func chip(_ title: String, kind: ActivityRecord.Kind?) -> some View {
        Button {
            filter = kind
        } label: {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(filter == kind ? .white : Theme.textDim)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(filter == kind ? AnyShapeStyle(Theme.accentGradient)
                                   : AnyShapeStyle(Theme.surface(0.06)))
                )
        }
        .buttonStyle(.plain)
    }

    private func symbol(for kind: ActivityRecord.Kind) -> String {
        switch kind {
        case .cleanup: return "bubbles.and.sparkles"
        case .uninstall: return "trash.slash"
        case .optimize: return "bolt.badge.clock"
        case .smartCare: return "wand.and.stars"
        case .privacy: return "hand.raised"
        case .duplicates: return "doc.on.doc"
        case .similarImages: return "photo.on.rectangle.angled"
        case .largeFiles: return "externaldrive.fill"
        case .mail: return "envelope.open"
        case .loginItem: return "person.badge.key"
        case .updater: return "arrow.down.circle"
        }
    }

    /// 卸载/登录项等“非释放空间”的操作使用暖色，其余保持主色
    private func gradient(for kind: ActivityRecord.Kind) -> LinearGradient {
        switch kind {
        case .uninstall, .loginItem: return Theme.warmGradient
        default: return Theme.accentGradient
        }
    }
}
