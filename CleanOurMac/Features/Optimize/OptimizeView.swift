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

    static var all: [MaintenanceTask] {
        var tasks: [MaintenanceTask] = [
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
                detail: L("释放至少 10GB 的本地快照空间（可能移除多个快照，紧急程度 4）"),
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
                id: "verify",
                name: L("校验启动磁盘"),
                detail: L("只读校验 APFS 卷结构，不会修改任何文件"),
                icon: "checkmark.shield",
                command: "diskutil verifyVolume /System/Volumes/Data",
                requiresAdmin: true,
                risk: .safe
            )
        ]
        // macOS 15 起已移除 periodic，仅在系统仍提供该脚本时展示
        if FileManager.default.isExecutableFile(atPath: "/usr/sbin/periodic") {
            tasks.insert(MaintenanceTask(
                id: "periodic",
                name: L("执行系统维护脚本"),
                detail: L("手动触发 macOS 每日/每周/每月的例行维护脚本"),
                icon: "calendar.badge.clock",
                command: "/usr/sbin/periodic daily weekly monthly",
                requiresAdmin: true,
                risk: .safe
            ), at: 4)
        }
        return tasks
    }
}

@MainActor
final class OptimizeModel: ObservableObject {
    @Published var tasks: [MaintenanceTask] = MaintenanceTask.all

    func run(_ task: MaintenanceTask) async {
        guard let index = tasks.firstIndex(where: { $0.id == task.id }) else { return }
        if Preferences.shared.previewOnly {
            tasks[index].state = .done(L("试运行：不会实际执行维护任务"))
            return
        }
        tasks[index].state = .running
        let started = Date()

        let result: Shell.Result
        if task.requiresAdmin {
            result = await Privileged.run(task.command, prompt: L("CleanOurMac 需要管理员权限来执行「{0}」。", [String(describing: (task.name))]))
        } else {
            result = await Shell.runShell(task.command, timeout: 300)
        }

        let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let seconds = String(format: "%.0f", Date().timeIntervalSince(started))
        if result.ok {
            tasks[index].state = .done(output.isEmpty ? L("已完成") : String(output.suffix(400)))
            HistoryStore.shared.append(ActivityRecord(
                kind: .optimize,
                title: task.name,
                detail: L("系统维护任务执行成功（耗时 {0} 秒）", [String(describing: (seconds))]),
                freed: 0,
                itemCount: 1
            ))
        } else {
            let failure = output.isEmpty ? L("执行失败（退出码 {0}）", [String(describing: (result.status))]) : String(output.suffix(400))
            tasks[index].state = .failed(failure)
            HistoryStore.shared.append(ActivityRecord(
                kind: .optimize,
                title: task.name,
                detail: L("系统维护任务执行失败：{0}", [String(describing: (failure))]),
                freed: 0,
                itemCount: 1
            ))
        }
    }
}

struct OptimizeView: View {
    @StateObject private var model = OptimizeModel()
    @EnvironmentObject private var state: AppState
    @ObservedObject private var prefs = Preferences.shared
    @State private var pendingConfirm: CleanConfirmRequest?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("系统维护"))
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
                            requestRun(task)
                        }
                    }
                }
                .padding(20)
            }
        }
        .cleanConfirm($pendingConfirm)
    }

    private func requestRun(_ task: MaintenanceTask) {
        let execute = { runTask(task) }
        // 注意级任务始终确认；安全任务遵循全局「清理前确认」开关
        guard task.risk == .caution || prefs.confirmBeforeClean else {
            execute()
            return
        }
        let warning = task.risk == .caution
            ? L("该操作会修改系统状态，建议先确认当前不需要进行中的系统维护。")
            : L("该操作可能需要管理员授权。")
        pendingConfirm = CleanConfirmRequest(
            title: L("执行「{0}」？", [String(describing: (task.name))]),
            message: warning + "\n\n" + L("将执行命令：") + "\n" + task.command,
            confirmTitle: L("执行"),
            action: execute
        )
    }

    private func runTask(_ task: MaintenanceTask) {
        Task {
            await model.run(task)
            if case .done = model.tasks.first(where: { $0.id == task.id })?.state {
                state.showToast(L("「{0}」已完成", [String(describing: (task.name))]))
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
                        .textSelection(.enabled)
                } else if case .failed(let message) = task.state {
                    Text(message)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Theme.danger.opacity(0.9))
                        .lineLimit(2)
                        .textSelection(.enabled)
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
        .help(task.command)
    }
}
