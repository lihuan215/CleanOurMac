# CleanOurMac

<p align="center">
  <img src="docs/images/app-icon.png" width="128" alt="CleanOurMac App Icon">
</p>

<p align="center">
  广大 macOS 用户苦某 Clean 工具久矣。既然找不到称心的选择，我便自己动手做了一个：<br>
  原生 macOS 清理与系统监控工具，清理垃圾缓存、大文件、重复文件与相似图片，管理隐私痕迹、应用卸载、登录项、扩展与磁盘空间，并提供独立常驻的菜单栏状态面板。
</p>

<p align="center">
  <a href="https://github.com/lihuan215/CleanOurMac/actions/workflows/ci.yml"><img src="https://github.com/lihuan215/CleanOurMac/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg" alt="License: GPL-3.0-or-later">
  <img src="https://img.shields.io/badge/macOS-14.0%2B-purple.svg" alt="macOS 14.0+">
  <img src="https://img.shields.io/badge/SwiftUI-Swift%205-orange.svg" alt="SwiftUI">
  <a href="https://github.com/lihuan215/CleanOurMac/releases"><img src="https://img.shields.io/github/v/release/lihuan215/CleanOurMac" alt="Latest Release"></a>
</p>

[English README](README.en.md) · [官方网站](https://cleanourmac.viju.cn)

CleanOurMac 是一个使用 SwiftUI 编写的原生 macOS 清理工具（macOS 14+，同时支持 Apple Silicon 与 Intel）。它强调**本地处理、废纸篓优先、删除前多层校验**：个人文件默认移入废纸篓，系统级清理需要管理员授权并明确提示永久删除。

> 本项目以 **GPL-3.0-or-later** 开源，欢迎 Issue、PR 与规则/本地化贡献。

---

## 截图

| 概览 | 智能扫描 |
| --- | --- |
| ![概览](docs/images/dashboard.jpg) | ![智能扫描](docs/images/smart-care.jpg) |

| 系统垃圾 | 隐私清理 |
| --- | --- |
| ![系统垃圾](docs/images/cleanup.jpg) | ![隐私清理](docs/images/privacy.jpg) |

| 磁盘分析 | 应用卸载 |
| --- | --- |
| ![磁盘分析](docs/images/space-lens.jpg) | ![应用卸载](docs/images/uninstaller.jpg) |

<p align="center">
  <img src="docs/images/status-panel.png" width="340" alt="菜单栏状态面板"><br>
  <sub>独立常驻菜单栏状态面板：健康度、防护、存储、内存、电池、CPU、网络与连接设备</sub>
</p>

---

## 功能特性

### 清理与整理

- **智能扫描**：一次体检汇总系统垃圾、隐私痕迹、大文件与重复文件，可一键清理安全项
- **系统垃圾**：缓存、日志、窗口恢复状态、沙盒缓存、废纸篓、Xcode 与开发缓存、包管理器缓存（npm / pnpm / Cargo / Gradle）、iOS 备份、下载目录旧文件等 14 条内置规则（浏览器与邮件缓存的重复规则已收敛，浏览器缓存由用户缓存统一覆盖，邮件附件由独立模块管理；见 [RULES.md](RULES.md)）
- **大文件**：扫描桌面、下载、文稿与媒体目录，按体积与类型排序（阈值 100 MB / 500 MB / 1 GB）
- **重复文件**：体积分组 → 首尾 4 KB 预哈希 → 全量 SHA-256，每组自动保留原始文件
- **相似图片**：基于 Vision 特征向量聚类，每组推荐保留最清晰的一张（最多分析 600 张）
- **隐私清理**：Safari / Chrome / Edge / Brave / Firefox 历史与 Cookie、最近使用文件、剪贴板（浏览器缓存由系统垃圾的「用户缓存」规则统一清理）；运行中的浏览器默认跳过并提示
- **邮件附件**：扫描邮件下载的附件缓存，不影响邮件正文
- **磁盘分析**：树图（treemap）可视化磁盘占用，逐层进入目录并支持移入废纸篓

### 应用与系统管理

- **应用卸载**：应用本体 + 残留文件 + 启动项一起清理；识别其他应用共用容器/脚本并默认不勾选
- **已卸载残留扫描**：按 bundle id、签名 Team、容器/脚本目录匹配；对“按名称推测”的残留显示风险提示并要求二次确认
- **应用更新**：检查 App Store（iTunes Lookup）与 Sparkle 分发应用的新版本；支持在后台触发 App Store 更新与进度追踪
- **登录项管理**：管理登录 App、LaunchAgent、LaunchDaemon，支持启用/停用与移除
- **扩展管理**：通过 `pluginkit` 管理访达、Safari、快速查看与 Spotlight 扩展
- **系统维护**：刷新 DNS 缓存、重建 Launch Services、精简本地时间机器快照、重建 Spotlight 索引、执行维护脚本、校验启动磁盘
- **系统状态**：实时 CPU、内存、压缩内存/交换、网络、磁盘、电池与负载；内置硬件诊断卡片，读取 Apple 内置 NVMe SSD 的 SMART 健康与温度、Apple Silicon CPU / 电池温度，并可一键释放可回收内存
- **活动记录**：最多保存 300 条清理/卸载/维护记录；卸载类记录支持将废纸篓中的条目「放回原处」

### 体验与安全

- **独立菜单栏状态面板**：由内嵌的独立 helper 进程提供（无需额外安装），退出主程序后仍常驻菜单栏；包含
  - **Mac 健康度**：本地规则评分（磁盘空间、磁盘寿命、内存压力、电池健康、运行时长、热压力、完全磁盘访问），可展开查看各因素
  - **防护状态**：系统 XProtect 定义版本与完全磁盘访问状态
  - **存储**：启动盘容量与已用比例、废纸篓大小与一键清空、内置 NVMe SSD 的 SMART 寿命 / 温度 / 写入量 / 通电时长
  - **内存**：系统 / 应用 / 可用分配条、内存压力、交换空间、压缩内存、占用 Top 应用（可退出）与一键释放可回收内存
  - **电池**：充电状态与剩余时间、健康度、循环次数、电池温度、高耗电应用（可退出）
  - **CPU**：实时负载曲线、平均 / 最高温度、热压力、运行时长、CPU 占用 Top 应用（可退出）
  - **网络**：SSID、安全协议、VPN、连接时长、实时上下行速率与系统 `networkQuality` 测速
  - **连接设备**：外置磁盘、外接显示器、蓝牙设备与 AirPods 电量（低于 20% 红色提示）
  - **建议卡片**：废纸篓过大、内存压力偏高、磁盘空间不足、运行时间过长等，可单条关闭 30 天
  - 面板仅在展开时采样，收起后停止后台轮询；占用与性能说明见 [ARCHITECTURE.md](ARCHITECTURE.md)
- **计划清理**：每日定时静默执行一次安全规则快速清理（通过 LaunchAgent，仅应用位于 `/Applications` 时启用）
- **清理前确认**、**排除项**（文件夹与规则）与**中英文双语界面**
- **自身更新**：集成 Sparkle 2（Ed25519 验签）
- 详见下方「安全设计」与 [SAFETY.md](SAFETY.md)

---

## 安全设计

CleanOurMac 的所有删除操作都经过 `Cleaner` → `DeletionGuard`：

- **个人文件默认进入废纸篓**，可在废纸篓或活动记录中恢复；废纸篓内的条目直接彻底删除
- **系统级路径**（如 `/Library` 缓存/残留）需要管理员授权，授权弹窗与界面会明确说明「永久删除，无法从废纸篓恢复」
- **路径校验**：拒绝 `..`、双斜杠、控制字符、相对路径；解析父目录符号链接防止逃逸；白名单目录本身永不被删除
- **受保护位置**：用户主目录、关键系统目录、MobileSync 备份目录、Apple 容器根、照片图库与 Music/TV 资料库等
- **扫描保护**：跳过媒体资料库、符号链接、用户排除项；单条目 6 秒超时、单规则 45 秒预算
- **更新校验**：CleanOurMac 自身更新由 Sparkle Ed25519 签名校验；第三方应用更新直链仅允许 HTTPS 且必须通过应用自身公钥验签，不满足时改为在浏览器打开
- **隐私**：不收集遥测、不上传文件；联网行为与本地数据存储见 [PRIVACY.md](PRIVACY.md)

完整删除边界与卸载流程见 [SAFETY.md](SAFETY.md) 与 [ARCHITECTURE.md](ARCHITECTURE.md)。

---

## 系统要求与权限

- macOS 14.0 或更高版本，Universal（Apple Silicon / Intel）
- 权限均为**按需**申请：

| 权限 | 用途 | 是否必需 |
| --- | --- | --- |
| 完全磁盘访问（FDA） | 读取/清理邮件附件、Safari 数据、其他应用沙盒容器 | 可选；不授权时会跳过受保护目录 |
| 管理员授权（按次） | 清理 `/Library` 系统级缓存与残留、移除系统级后台服务与已保存 Wi-Fi 网络 | 按需弹出 |
| 自动化（System Events） | 读取与管理「登录 App」 | 可选 |
| 辅助功能 | 在 App Store 更新页自动点击「更新」 | 默认开启，可在设置关闭；点击更新时会触发系统辅助功能授权提示并需重启生效；关闭后仅打开 App Store 更新页由用户手动确认 |
| 照片图库（Photos） | 扫描照片图库中的相似照片；删除需系统确认并进入「最近删除」 | 可选，仅照片图库相似扫描使用 |

---

## 下载与安装

前往 [官方网站](https://cleanourmac.viju.cn/#download) 或 [GitHub Releases](https://github.com/lihuan215/CleanOurMac/releases) 下载最新的 `CleanOurMac-<版本>.dmg`，打开后将 `CleanOurMac.app` 拖入「应用程序」。官网下载由阿里云 OSS 提供加速。

### 关于未公证应用的首次打开（重要）

当前发布包使用 **ad-hoc 签名且未经过 Apple 公证**，首次从网络下载后 Gatekeeper 会阻止直接打开。这是预期行为，请按以下步骤操作：

1. 在「访达」中右键点击 `CleanOurMac.app` → 选择「打开」，或先尝试双击打开一次
2. 若系统提示无法验证开发者，打开 **系统设置 → 隐私与安全性**，在「安全性」区域找到被阻止的提示，点击 **仍要打开**
3. 输入登录密码确认后即可运行；之后可正常打开

> 如果使用 Homebrew Cask 安装未公证版本，需要加 `--no-quarantine`。官方 Cask 尚未发布，详见 [RELEASE.md](RELEASE.md) 的预留说明。

---

## 从源码构建

依赖：[XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）、Xcode 16 或更高版本（macOS 14+ SDK）。

```bash
git clone https://github.com/lihuan215/CleanOurMac.git
cd CleanOurMac
xcodegen generate
open CleanOurMac.xcodeproj
```

在 Xcode 中选择 `CleanOurMac` scheme 运行即可。工程默认使用 **ad-hoc 签名**（`CODE_SIGN_IDENTITY = "-"`），无需 Apple 开发者证书；`CleanOurMac.xcodeproj/` 由 `project.yml` 生成，不纳入版本管理。

命令行运行测试与 Release 构建：

```bash
# 运行单元测试
xcodebuild -project CleanOurMac.xcodeproj -scheme CleanOurMac \
  -configuration Debug -derivedDataPath build/DerivedData \
  -destination 'platform=macOS' CODE_SIGN_IDENTITY="-" test

# Release 构建
xcodebuild -project CleanOurMac.xcodeproj -scheme CleanOurMac \
  -configuration Release -derivedDataPath build/DerivedData \
  -destination 'platform=macOS' CODE_SIGN_IDENTITY="-" build
```

更多开发与贡献说明见 [CONTRIBUTING.md](CONTRIBUTING.md)。

---

## 参与贡献

- Bug 反馈 / 功能建议：使用 [Issues](https://github.com/lihuan215/CleanOurMac/issues) 模板
- 使用问题与想法：欢迎在 [Discussions](https://github.com/lihuan215/CleanOurMac/discussions) 交流
- **安全漏洞或误删数据问题**：请按 [SECURITY.md](SECURITY.md) 私下报告，不要在公开 Issue 中披露细节
- 新增清理规则：见 [RULES.md](RULES.md)
- 代码结构与删除安全边界：见 [ARCHITECTURE.md](ARCHITECTURE.md)、[SAFETY.md](SAFETY.md)
- 本地化：目前支持简体中文与英文，新增语言方法见 [CONTRIBUTING.md](CONTRIBUTING.md)
- 行为准则：[CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)
- 发布流程：见 [RELEASE.md](RELEASE.md)；更新记录见 [CHANGELOG.md](CHANGELOG.md)

---

## 已知限制

- 发布包未经过 Apple 公证，首次打开需要按上面步骤在「隐私与安全性」中点击「仍要打开」
- Sparkle 自动更新依赖 GitHub Releases 中随版本发布的 `appcast.xml` 与 DMG
- 计划清理仅在应用位于 `/Applications/CleanOurMac.app` 时生效
- 相似图片一次最多分析 600 张图片；大文件与重复文件仅扫描常用用户目录，不遍历全盘
- 需要管理员权限的系统级清理为永久删除，无法通过废纸篓恢复
- 状态面板的磁盘健康仅支持 Apple 内置 NVMe SSD；CPU 温度依赖 Apple Silicon HID 传感器，未匹配到传感器时显示“不可用”；未授予定位权限时 Wi‑Fi 名称显示为“名称需定位权限”；网络测速仅在手动点击时通过系统 `networkQuality` 临时联网

---

## 致谢

- [Sparkle](https://github.com/sparkle-project/Sparkle) — 应用自更新框架（MIT License），完整声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)
- 硬件诊断与独立菜单栏能力参考并原生重写了 [disk-health](https://github.com/editwe/disk-health)、[Stats](https://github.com/exelban/stats)、[FreeRAMMac](https://github.com/RobiiAragon/FreeRAMMac)、[MacSai](https://github.com/iliyami/MacSai) 的实现思路，不依赖、也不要求安装这些项目，许可声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)
- 使用 SwiftUI、AppKit、Vision、ImageIO、IOKit、ServiceManagement、UserNotifications 等系统框架

## 开源许可

CleanOurMac 以 **GNU General Public License v3.0 or later（GPL-3.0-or-later）** 开源。

Copyright (C) 2026 [lihuan215](https://github.com/lihuan215)

本项目是自由软件：你可以依据自由软件基金会发布的 GNU 通用公共许可证（第 3 版或任何更新版本）条款重新分发和/或修改它。分发时请保留 [LICENSE](LICENSE) 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。详见 [LICENSE](LICENSE)。

维护者：lihuan215 · 联系邮箱：[lihuan_215@hotmail.com](mailto:lihuan_215@hotmail.com)
