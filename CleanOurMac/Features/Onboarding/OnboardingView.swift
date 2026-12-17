import SwiftUI
import AppKit
import ServiceManagement

/// 首次启动引导：说明能力边界、需要哪些权限、以及“默认只进废纸篓”的承诺
struct OnboardingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var prefs = Preferences.shared

    /// 以浮层方式展示时由宿主关闭；直接作为 sheet 使用时走 dismiss
    var onClose: (() -> Void)? = nil

    @State private var page = 0
    @State private var fdStatus: FullDiskAccess.Status = .unknown
    @State private var launchAtLogin = true

    private let pages = 3

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().overlay(Theme.stroke)
            footer
        }
        .frame(width: 700, height: 520)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .onAppear {
            fdStatus = FullDiskAccess.probe()
            // 首次引导默认建议开启；从设置重新查看时按当前真实状态显示
            if prefs.onboardingDone {
                launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch page {
        case 0: capabilityPage
        case 1: permissionPage
        default: readyPage
        }
    }

    // MARK: - 第 1 屏

    private var capabilityPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            hero(symbol: "wand.and.stars", title: L("欢迎使用 CleanOurMac"),
                 detail: L("一个本地处理、不上传文件、默认把文件放进废纸篓的 macOS 清理工具。"))

            VStack(spacing: 10) {
                capability(icon: "bubbles.and.sparkles", title: L("清理垃圾与残留"),
                           detail: L("缓存、日志、废纸篓、开发缓存与旧安装包"))
                capability(icon: "doc.on.doc", title: L("整理大文件与重复内容"),
                           detail: L("按体积排序大文件，按内容哈希找出重复文件与相似照片"))
                capability(icon: "trash.slash", title: L("彻底卸载应用"),
                           detail: L("找出应用本体、偏好、缓存与后台服务，一次清干净"))
                capability(icon: "waveform.path.ecg", title: L("看清系统状态"),
                           detail: L("磁盘、内存、CPU、网络与电池，随时掌握"))
            }
        }
        .padding(.horizontal, 34)
        .padding(.top, 34)
    }

    // MARK: - 第 2 屏

    private var permissionPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            hero(symbol: "lock.shield", title: L("按需授权，随时可撤销"),
                 detail: L("CleanOurMac 只在需要时请求权限，不授权也能用，只是扫到的内容会少一些。"))

            VStack(spacing: 12) {
                permissionCard(
                    icon: "externaldrive.badge.checkmark",
                    title: L("完全磁盘访问"),
                    detail: L("读取邮件附件、Safari 数据与其他用户目录时必需。未授权时这些目录会被跳过。"),
                    status: fdStatus == .granted ? L("已授权") : L("未授权"),
                    ok: fdStatus == .granted,
                    actionTitle: fdStatus == .granted ? nil : L("去授权"),
                    action: { FullDiskAccess.openSettings() }
                )

                permissionCard(
                    icon: "gearshape.badge.clock",
                    title: L("管理员授权（按次弹出）"),
                    detail: L("清理 /Library 下的系统级缓存或残留时，会弹出一次系统密码框，只对当次生效。"),
                    status: L("按需弹出"),
                    ok: true,
                    actionTitle: nil,
                    action: nil
                )

                permissionCard(
                    icon: "app.badge.checkmark",
                    title: L("自动化（可选）"),
                    detail: L("读取登录 App 的名称与路径时用到；读完即弃，不会常驻。"),
                    status: L("可选"),
                    ok: true,
                    actionTitle: L("系统设置"),
                    action: {
                        NSWorkspace.shared.open(URL(
                            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
                        )!)
                    }
                )
            }
        }
        .padding(.horizontal, 34)
        .padding(.top, 34)
    }

    // MARK: - 第 3 屏

    private var readyPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            hero(symbol: "checkmark.seal", title: L("准备好了"),
                 detail: L("先开一次试运行看看会删掉什么，确认没问题再关掉它。"))

            VStack(alignment: .leading, spacing: 14) {
                Toggle(isOn: $launchAtLogin) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("登录时自动启动 CleanOurMac"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.text)
                        Text(L("开机登录后在状态栏自动运行，可随时在设置中关闭"))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textFaint)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(Theme.accentDeep)

                Toggle(isOn: $prefs.previewOnly) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("试运行模式"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.text)
                        Text(L("只列出将被删除的条目，不真的删除，适合第一次使用"))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textFaint)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(Theme.accentDeep)

                Toggle(isOn: $prefs.confirmBeforeClean) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("清理前再次确认"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.text)
                        Text(L("每次清理前显示将删除的条目数与体积"))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textFaint)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(Theme.accentDeep)

                Toggle(isOn: $prefs.notificationsEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("清理完成后发送通知"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.text)
                        Text(L("包含释放空间与条目数，不包含文件路径"))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textFaint)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(Theme.accentDeep)
                .onChange(of: prefs.notificationsEnabled) { _, enabled in
                    guard enabled else { return }
                    Task { _ = await CleanScheduler.requestNotificationPermission() }
                }
            }
            .card(padding: 18, radius: 16)

            Text(L("清理的记录会保存在「活动记录」，个人文件默认移入废纸篓并可放回原处；需要管理员授权的系统级清理为永久删除。"))
                .font(.system(size: 11))
                .foregroundStyle(Theme.textFaint)
        }
        .padding(.horizontal, 34)
        .padding(.top, 34)
    }

    // MARK: - 页脚

    private var footer: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                ForEach(0..<pages, id: \.self) { index in
                    Capsule()
                        .fill(index == page ? Theme.accent : Theme.surface(0.14))
                        .frame(width: index == page ? 18 : 6, height: 6)
                        .animation(Motion.easeInOut(0.2, reduceMotion: reduceMotion), value: page)
                }
            }

            Spacer()

            if page > 0 {
                Button(L("上一步")) {
                    withAnimation(Motion.easeInOut(0.2, reduceMotion: reduceMotion)) { page -= 1 }
                }
                .buttonStyle(GhostButtonStyle(compact: true))
            }

            Button {
                if page < pages - 1 {
                    withAnimation(Motion.easeInOut(0.2, reduceMotion: reduceMotion)) { page += 1 }
                } else {
                    finish()
                }
            } label: {
                Text(page < pages - 1 ? L("继续") : L("开始使用"))
            }
            .buttonStyle(PrimaryButtonStyle(compact: true))
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 16)
        .background(Theme.backgroundLift.opacity(0.6))
    }

    private func finish() {
        if launchAtLogin {
            if SMAppService.mainApp.status != .enabled {
                try? SMAppService.mainApp.register()
            }
        } else if SMAppService.mainApp.status == .enabled {
            try? SMAppService.mainApp.unregister()
        }
        prefs.onboardingDone = true
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    // MARK: - 小块

    private func hero(symbol: String, title: String, detail: String) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Theme.accentGradient)
                Image(systemName: symbol)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 54, height: 54)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.display(21, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
    }

    private func capability(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            IconBadge(symbol: icon, gradient: Theme.accentGradient, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textFaint)
            }
            Spacer()
        }
        .card(padding: 14, radius: 14)
    }

    private func permissionCard(
        icon: String,
        title: String,
        detail: String,
        status: String,
        ok: Bool,
        actionTitle: String?,
        action: (() -> Void)?
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconBadge(symbol: icon,
                      gradient: ok ? Theme.accentGradient : Theme.warmGradient,
                      size: 32)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Tag(text: status, color: ok ? Theme.accent : Theme.warn)
                }
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(GhostButtonStyle(compact: true))
            }
        }
        .card(padding: 15, radius: 14)
    }
}
