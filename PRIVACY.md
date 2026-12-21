# 隐私说明

CleanOurMac 是一个**本地运行**的 macOS 清理工具：

- 不收集遥测、使用统计或崩溃上报
- 不需要账号，也不会上传文件内容、文件名或扫描结果
- 没有广告、跟踪 SDK 或第三方分析服务

## 何时会联网

只有以下场景会发起网络请求，且均由你的操作触发或与更新检查相关：

| 场景 | 目标 | 说明 |
| --- | --- | --- |
| 检查 CleanOurMac 自身更新 | `https://github.com/lihuan215/CleanOurMac/releases/latest/download/appcast.xml`（Sparkle） | 读取 appcast 并校验 Ed25519 签名 |
| 检查已安装应用更新（应用更新模块） | `https://itunes.apple.com/lookup?...` | 仅对带 App Store 收据的应用，查询最新版本号与商店页面链接 |
| 检查 Sparkle 分发的第三方应用更新 | 各应用自身 `Info.plist` 中的 `SUFeedURL`（仅 HTTPS） | 解析 appcast 获取最新版本；只有你点击「更新」才会下载 |
| 下载第三方应用更新直链 | appcast 中的更新包 URL | 仅允许 HTTPS 且必须通过应用自身 `SUPublicEDKey` 的 Ed25519 签名校验才会落盘；不满足条件时改为在系统浏览器中打开 |
| 状态面板网络测速 | 系统 `/usr/bin/networkQuality` 及其测量服务 | 仅在你点击「开始测速」时运行，临时进行上下行测速；不常驻、不上传文件 |

除上述请求外，应用不会与其他服务器通信。状态面板中的 SSID、VPN、路由接口、蓝牙设备与硬件温度等信息均为本机读取，不会上传。

## 本地保存的数据

| 数据 | 位置 | 用途 |
| --- | --- | --- |
| 偏好设置、排除项路径、排除的规则 ID | `UserDefaults`（`com.cleanourmac.app`） | 保存你的选择 |
| 主程序与菜单栏 helper 共享状态 | `UserDefaults` suite `com.cleanourmac.shared` | 打开设置请求、主动退出标记与已关闭的建议记录（不包含文件内容） |
| 活动记录（最多 300 条） | `~/Library/Application Support/CleanOurMac/history.json` | 展示最近清理/卸载记录，支持把废纸篓里的条目放回原处 |
| 系统服务备份 | `~/Library/Application Support/CleanOurMac/LoginBackups/` | 移除需要管理员权限的后台服务 plist 前保留备份，可在登录项页恢复或删除 |
| 磁盘分析缓存 | `~/Library/Application Support/CleanOurMac/SpaceCache/` | 缓存最近分析结果（24 小时内复用），仅保存路径与体积统计 |
| 计划清理配置 | `~/Library/LaunchAgents/com.cleanourmac.app.autoclean.plist`（开启计划清理时） | 每天定时执行一次安全规则快速清理 |
| 诊断日志 | 仅在你点击「导出诊断日志」时写入 `~/Downloads/CleanOurMac-诊断日志-*.txt` | 包含版本、系统、设置开关、FDA 状态与最近 10 条活动记录标题/摘要，不含文件内容 |

历史记录中的原始路径和废纸篓路径仅保存在本机；卸载/清理记录会把原路径保存在 `history.json` 中以便还原。你可以随时在「活动记录」里清除记录，或手动删除该文件。

## 需要的系统权限及用途

- **完全磁盘访问（可选）**：读取邮件附件、Safari 历史与其他应用沙盒容器；未授权时这些位置会被跳过
- **管理员授权（按次弹出）**：清理 `/Library` 等系统级缓存/残留，移除系统级后台服务配置，以及移除已保存的 Wi-Fi 网络。系统级项目会被永久删除，界面与授权弹窗会明确提示
- **自动化 / System Events（可选）**：读取和管理「登录 App」
- **辅助功能（默认开启，仅应用更新）**：首次点击更新时会弹出系统辅助功能授权引导，授权后需重启 CleanOurMac 生效；该权限仅用于在 App Store 更新页点击「更新」按钮，不读取其他应用内容。你可以在设置中关闭该开关，关闭后只打开 App Store 更新页由你手动确认
- **照片图库（可选）**：仅在你切换到「相似图片 › 照片图库」并点击扫描时请求；特征比对全部在本地完成，删除由系统弹窗确认并移入照片 App 的「最近删除」

个人文件默认移入废纸篓，可在废纸篓中恢复；管理员权限下的系统级清理为永久删除。

## 隐私清单

仓库内的 `CleanOurMac/Resources/PrivacyInfo.xcprivacy` 声明了所需的 Required Reason API 用途（UserDefaults、文件时间戳、磁盘空间、系统启动时间）。

## 联系方式

隐私相关问题请通过 [lihuan_215@hotmail.com](mailto:lihuan_215@hotmail.com) 或 GitHub Issues 联系维护者 `lihuan215`。
