# 架构说明

CleanOurMac 是一个原生 macOS 14+ SwiftUI 应用（主窗口 + 内嵌的独立常驻菜单栏 helper 进程），使用 XcodeGen 管理工程，使用 Swift Package Manager 引入 Sparkle 2 做自更新。

## 目录结构

```
CleanOurMac/
├── App/                # 应用入口、AppState、RootView（侧栏与模块缓存）与菜单命令
├── Core/               # 扫描器、清理执行器、安全校验、硬件读取、菜单栏 helper 管理与系统集成
├── Features/           # 各功能模块的 SwiftUI 视图与 Model
│   ├── Dashboard/      # 概览磁贴与最近活动
│   ├── SmartCare/      # 智能扫描 Bento 结果板
│   ├── Cleanup/        # 系统垃圾清理
│   ├── LargeFiles/     # 大文件扫描
│   ├── Duplicates/     # 重复文件（SHA-256）
│   ├── SimilarImages/  # 相似图片（Vision 特征向量）
│   ├── Privacy/        # 浏览器痕迹与最近项目
│   ├── Mail/           # 邮件附件
│   ├── Uninstaller/    # 卸载、残留扫描
│   ├── Updater/        # 应用更新检查
│   ├── LoginItems/     # 登录项与后台服务
│   ├── Extensions/     # pluginkit 扩展
│   ├── SpaceLens/      # 磁盘占用树图
│   ├── Optimize/       # 系统维护任务
│   ├── Status/         # 实时 CPU/内存/网络/电池/磁盘与硬件诊断
│   ├── Activity/       # 活动记录与还原
│   ├── Settings/       # 设置（通用/权限/通知与计划/排除项/关于）
│   └── Onboarding/     # 首次引导
├── Design/             # Theme、通用组件、动效
├── Resources/          # Rules.json、Localizable.strings（zh-Hans/en）、PrivacyInfo.xcprivacy、Assets
├── CleanOurMac.entitlements
└── Info.plist
CleanOurMacMenu/        # 独立菜单栏 helper（LSUIElement）：状态面板 UI、健康度评分、采样器与模型
CleanOurMacTests/       # 单元测试（DeletionGuard、ScanEngine 规则语义、硬件诊断、菜单栏单实例仲裁、本地化等）
scripts/release.sh      # 归档 → DMG → 签名/公证（可选）→ Sparkle appcast
project.yml             # XcodeGen 工程定义（唯一工程配置来源）
```

## 核心组件

| 组件 | 职责 |
| --- | --- |
| `ScanEngine` | 按 `Rules.json` 扫描：通配路径的匹配项本身作为条目，非通配目录取第一层子项；支持超时、取消与条目上限 |
| `Cleaner` | 统一删除入口：排除项过滤 → `DeletionGuard` 校验 → 废纸篓 / 管理员批量删除；卸载时额外处理进程、登录项、launchd 服务 |
| `DeletionGuard` | 删除安全边界：白名单、受保护路径、符号链接逃逸、路径段校验、媒体资料库保护（详见 [SAFETY.md](SAFETY.md)） |
| `ExclusionStore` | 用户排除的路径与规则（`UserDefaults`，线程安全） |
| `HistoryStore` | 活动记录持久化（`history.json`，最多 300 条）与「放回原处」还原 |
| `FullDiskAccess` | FDA 状态探测（读取代表性受保护目录） |
| `MediaLibraryGuard` | 避免触碰照片图库与 Music/TV 资料库 |
| `ScanToken` / `ScanCancellation` | 扫描取消令牌与全局取消开关 |
| `SmartCare` | 智能扫描：汇总安全规则垃圾、隐私、大文件与重复文件结果，支持一键清理 |
| `DuplicateScanner` | 体积分组 → 首尾 4KB 预哈希 → 全量 SHA-256 |
| `SimilarImageScanner` | Vision `VNGenerateImageFeaturePrintRequest` + 并查集聚类 |
| `PrivacyScanner` | Safari/Chrome/Edge/Brave/Firefox 历史与 Cookie、最近使用文件；运行中的浏览器默认跳过（浏览器缓存由用户缓存规则统一清理） |
| `MailScanner` | 邮件附件（沙盒与旧版目录） |
| `AppScanner` / `OrphanScanner` | 已安装应用、残留文件与已卸载残留扫描（启发式匹配，见 [SAFETY.md](SAFETY.md)） |
| `LoginItems` / `ExtensionScanner` | launchd 登录项 / 后台服务与 pluginkit 扩展管理 |
| `UpdateChecker` / `AppUpdater` | App Store Lookup、第三方 Sparkle appcast 检查；自身通过 Sparkle 2 更新 |
| `CleanScheduler` | 通过 `~/Library/LaunchAgents` 注册每日计划清理，以 `--scheduled-clean` 静默运行安全规则快速清理 |
| `SpaceScanner` | 目录树体积统计与 treemap 布局 |
| `SystemSampler` | 主程序状态页的 CPU / 内存 / 压缩内存 / swap / 网络 / 电池 / 负载采样（仅状态页可见时运行） |
| `HardwareMonitor` / `HardwareReader` | 进程内直接调用 IOKit：内置 NVMe SSD SMART 健康与温度、Apple Silicon HID 温度传感器、电池温度，以及 `mach_vm_purgable_control` 释放可回收内存 |
| `MenuBarHelper` / `MenuBarShared` / `MenuBarInstancePolicy` | 独立菜单栏 helper 的 `SMAppService` 登录项注册、拉起与保活、单实例仲裁、设置 / 退出请求共享 |
| `HelperMonitorModel` / `HelperSystemSampler` | helper 内状态面板的采样与动作执行（面板展开才轮询，收起即停止；能耗 Top 仅按需调用 `top`） |

## 主要数据流

```
Rules.json ──> ScanEngine.scanRule ──> RuleResult(ScanEntry[])
                                          │
用户勾选 ──> 各 Feature Model ──> Cleaner.trash / Cleaner.uninstall
                                          │
                              ExclusionStore 过滤
                                          │
                              DeletionGuard.authorize
                                          │
                    ┌─────────────────────┴─────────────────────┐
             FileManager.trashItem                    需管理员权限的路径
             （记录 trashMap 可还原）                 Privileged.remove（永久删除）
```

- 卸载先执行 `terminateProcesses` → `LoginItems.cleanupForUninstall` → `bootout` 用户服务 → 再删除本体与残留
- 清理失败会通过 `cleanReportDidFail` 通知由 `RootView` 统一展示失败列表与原因
- 视图按访问顺序缓存（最多 6 个模块），离开后保留扫描结果；`deinit` 时取消仍在执行的扫描

## 并发与性能

- 规则扫描最多 4 条规则并发；阻塞文件系统调用放到全局队列并带超时（`OnceResume` 防止 continuation 重复 resume）
- 大文件/重复文件/相似图片在独立队列或 `Task.detached` 中执行，通过 `ScanToken` 取消
- 视觉与哈希在本地完成，不上传任何数据
- 独立菜单栏 helper 只在状态面板展开时采样：关闭面板后 CPU 占用为 0%、不拉起任何子进程；面板打开时每 1.5 秒采样轻量指标，温度/磁盘健康/蓝牙等按 10–30 秒节流，能耗排行仅在展开电池详情时按需刷新

## 存储与配置

- 偏好设置：`UserDefaults`（`com.cleanourmac.app`）
- 主程序与菜单栏 helper 共享状态：`UserDefaults` suite `com.cleanourmac.shared`（打开设置请求、主动退出标记、已关闭的建议）
- 活动记录：`~/Library/Application Support/CleanOurMac/history.json`
- 计划清理：`~/Library/LaunchAgents/com.cleanourmac.app.autoclean.plist`（仅应用位于 `/Applications/CleanOurMac.app` 时启用）
- 清理规则：`CleanOurMac/Resources/Rules.json`（字段与语义见 [RULES.md](RULES.md)）

## 构建与发布

- `xcodegen generate` 从 `project.yml` 生成工程（`.xcodeproj` 不入库）
- 默认 ad-hoc 签名（`CODE_SIGN_IDENTITY = "-"`），贡献者无需开发者证书
- 菜单栏 helper（target `CleanOurMacMenu`，bundle id `com.cleanourmac.menu`）会由构建脚本复制到 `CleanOurMac.app/Contents/Library/LoginItems/` 并重新签名主程序，确保封存一致；发布构建同时生成 `arm64 + x86_64` 通用二进制
- 发布脚本 `scripts/release.sh` 支持 Developer ID 签名/公证或 ad-hoc 未公证模式，并生成 Sparkle appcast；详见 [RELEASE.md](RELEASE.md)
- 自身更新：`Info.plist` 中 `SUFeedURL` + `SUPublicEDKey`，由 Sparkle 2 处理

更多删除安全细节见 [SAFETY.md](SAFETY.md)，规则扩展见 [RULES.md](RULES.md)。
