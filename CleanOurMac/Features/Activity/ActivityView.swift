import SwiftUI

struct ActivityView: View {
    @EnvironmentObject private var history: HistoryStore
    @EnvironmentObject private var state: AppState
    @State private var filter: ActivityRecord.Kind?

    private var records: [ActivityRecord] {
        guard let filter else { return history.records }
        return history.records.filter { $0.kind == filter }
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
                Button(L("清除记录")) { history.clear() }
                    .buttonStyle(GhostButtonStyle(compact: true))
                    .disabled(history.records.isEmpty)
            }
            .padding(.horizontal, 26)
            .padding(.top, 22)
            .padding(.bottom, 14)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip(L("全部"), kind: nil)
                    chip(L("清理"), kind: .cleanup)
                    chip(L("智能扫描"), kind: .smartCare)
                    chip(L("隐私"), kind: .privacy)
                    chip(L("重复文件"), kind: .duplicates)
                    chip(L("大文件"), kind: .largeFiles)
                    chip(L("邮件附件"), kind: .mail)
                    chip(L("卸载"), kind: .uninstall)
                    chip(L("优化"), kind: .optimize)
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
                                }
                                Spacer()
                                if let map = record.restoreMap, !map.isEmpty {
                                    Button(L("放回原处")) {
                                        let result = history.restore(record)
                                        state.showToast(L("已还原 {0} 项，失败 {1} 项", [String(describing: (result.restored)), String(describing: (result.failed))]))
                                    }
                                    .buttonStyle(GhostButtonStyle(compact: true))
                                    .help(L("把移入废纸篓的条目放回原位置"))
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
        case .largeFiles: return "externaldrive.fill"
        case .mail: return "envelope.open"
        case .loginItem: return "person.badge.key"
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
