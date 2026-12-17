import SwiftUI

struct MaintenanceTask: Identifiable {
    enum State: Equatable {
        case idle
        case running
        case done(String)
        case failed(String)
    }

    let id: String
    let name: String
    let detail: String
    let icon: String
    let command: String
    let requiresAdmin: Bool
    let risk: Risk
    var state: State = .idle

    static let all: [MaintenanceTask] = [
        MaintenanceTask(
            id: "dns",
            name: L("刷新 DNS 缓存"),
            detail: L("清空域名解析缓存并重启 mDNSResponder，解决网络解析异常"),
            icon: "network",
            command: "dscacheutil -flushcache; killall -HUP mDNSResponder",
            requiresAdmin: true,
            risk: .safe
        ),
        MaintenanceTask(
            id: "launchservices",
            name: L("重建 Launch Services 数据库"),
            detail: L("修复“打开方式”重复、应用图标错乱等问题"),
            icon: "square.stack.3d.up",
            command: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -kill -r -domain local -domain system -domain user",
            requiresAdmin: false,
            risk: .safe
        ),
        MaintenanceTask(
            id: "snapshots",
            name: L("精简本地时间机器快照"),
            detail: L("清理超过 10GB 的本地快照，只保留最近 4 个"),
            icon: "clock.arrow.circlepath",
            command: "tmutil thinlocalsnapshots / 10000000000 4",
            requiresAdmin: true,
            risk: .caution
        ),
        MaintenanceTask(
            id: "spotlight",
            name: L("重建 Spotlight 索引"),
            detail: L("搜索不到文件时使用，重建期间索引会暂时变慢"),
            icon: "magnifyingglass.circle",
            command: "mdutil -E /",
            requiresAdmin: true,
            risk: .caution
        ),
        MaintenanceTask(
            id: "periodic",
            name: L("执行系统维护脚本"),
            detail: L("手动触发 macOS 每日/每周/每月的例行维护脚本"),
            icon: "calendar.badge.clock",
            command: "periodic daily weekly monthly",
            requiresAdmin: true,
            risk: .safe
        ),
        MaintenanceTask(
            id: "verify",
            name: L("校验启动磁盘"),
            detail: L("只读校验 APFS 卷结构，不会修改任何文件"),
            icon: "checkmark.shield",
            command: "diskutil verifyVolume /System/Volumes/Data",
            requiresAdmin: true,
            risk: .safe
        )
    ]
}

@MainActor
final class OptimizeModel: ObservableObject {
    @Published var tasks: [MaintenanceTask] = MaintenanceTask.all

    func run(_ task: MaintenanceTask) async {
        guard let index = tasks.firstIndex(where: { $0.id == task.id }) else { return }
        tasks[index].state = .running

        let result: Shell.Result
        if task.requiresAdmin {
            result = await Privileged.run(task.command, prompt: L("CleanOurMac 需要管理员权限来执行「{0}」。", [String(describing: (task.name))]))
        } else {
            result = await Shell.runShell(task.command)
        }

        let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.ok {
            tasks[index].state = .done(output.isEmpty ? L("已完成") : String(output.suffix(400)))
            HistoryStore.shared.append(ActivityRecord(
                kind: .optimize,
                title: task.name,
                detail: L("系统维护任务执行成功"),
                freed: 0,
                itemCount: 1
            ))
        } else {
            tasks[index].state = .failed(output.isEmpty ? L("执行失败（退出码 {0}）", [String(describing: (result.status))]) : String(output.suffix(400)))
        }
    }
}

struct OptimizeView: View {
    @StateObject private var model = OptimizeModel()
    @EnvironmentObject private var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("优化"))
                        .font(.display(26, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text(L("系统维护脚本与数据库重建，全部操作可单独执行"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textFaint)
                }
                Spacer()
            }
            .padding(.horizontal, 26)
            .padding(.top, 22)
            .padding(.bottom, 16)

            Divider().overlay(Theme.stroke)

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(model.tasks) { task in
                        TaskCard(task: task) {
                            Task {
                                await model.run(task)
                                if case .done = model.tasks.first(where: { $0.id == task.id })?.state {
                                    state.showToast(L("「{0}」已完成", [String(describing: (task.name))]))
                                }
                            }
                        }
                    }
                }
                .padding(20)
            }
        }
    }
}

private struct TaskCard: View {
    let task: MaintenanceTask
    let onRun: () -> Void

    var body: some View {
        HStack(spacing: 13) {
            IconBadge(symbol: task.icon, gradient: Theme.gradient(forRisk: task.risk), size: 36)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(task.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.text)
                    if task.requiresAdmin {
                        Tag(text: L("需授权"), color: Theme.secondary)
                    }
                    if task.risk == .caution {
                        Tag(text: L("注意"), color: Theme.warn)
                    }
                }
                Text(task.detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(2)

                if case .done(let message) = task.state {
                    Text(message)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Theme.accent.opacity(0.85))
                        .lineLimit(2)
                } else if case .failed(let message) = task.state {
                    Text(message)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Theme.danger.opacity(0.9))
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            switch task.state {
            case .running:
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text(L("执行中")).font(.system(size: 11)).foregroundStyle(Theme.textDim)
                }
            default:
                Button(L("执行"), action: onRun)
                    .buttonStyle(GhostButtonStyle(compact: true))
            }
        }
        .card(padding: 14, radius: 14)
    }
}
