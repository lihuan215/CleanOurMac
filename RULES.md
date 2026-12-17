# 清理规则说明（Rules.json）

CleanOurMac 的系统垃圾清理规则全部定义在 `CleanOurMac/Resources/Rules.json`，由 `ScanEngine` 解析执行。

## 字段说明

| 字段 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `id` | String | 是 | 唯一标识，用于排除规则与测试；使用 kebab-case |
| `name` | String | 是 | 规则名（中文原文作为本地化 key，需同步补充 `Localizable.strings`） |
| `subtitle` | String | 否 | 规则说明，同样需要本地化 |
| `icon` | String | 否 | SF Symbols 名称，默认 `trash` |
| `group` | String | 否 | 分组名（如「系统垃圾」「开发垃圾」），需要本地化 |
| `risk` | `safe` / `caution` | 否 | 默认 `safe`。只有 `safe` 且 `defaultSelected == true` 的规则会被「快速清理」「智能扫描」「计划清理」自动处理 |
| `requiresAdmin` | Bool | 否 | 仅用于界面标注「需授权」，实际是否走管理员删除由 `trashItem` 失败决定 |
| `paths` | [String] | 是 | 路径模板，支持 `~` 展开与 glob 通配（`*`、`?`、`[...]`） |
| `kind` | `entries` / `files` | 否 | 默认 `entries`；见下方语义 |
| `minAgeDays` | Int | 否 | 只保留修改时间早于 N 天的条目 |
| `minSize` | Int64 | 否 | 只保留大于等于 N 字节的条目 |
| `defaultSelected` | Bool | 否 | 默认 `true`；`caution` 规则即使为 `true` 也不会被默认勾选 |

## `kind` 与路径语义

- **`entries` + 含通配符的路径**：匹配项**本身**作为待清理条目。
  - 例：`~/Library/Caches/*` 会列出 `~/Library/Caches` 下的每个顶层项目并整体清理
  - 例：`~/.Trash/*` 会列出废纸篓中的每个文件/文件夹，清理即彻底删除
  - 例：`~/Library/Containers/*/Data/Library/Caches/*` 会对每个未受保护的容器展开通配
- **`entries` + 不含通配符的路径**：该路径是一个容器目录，清理其**第一层子项**。
  - 例：`~/.npm/_cacache` 会清理 `_cacache` 下的内容，而保留 `_cacache` 目录本身
- **`files`**：递归列出目录下的常规文件（跳过隐藏文件、符号链接与受保护媒体资料库，最多 5000 个）

> 注意：`paths` 里的 `/*` 会把匹配到的项目整体删除；如果只想清空某个固定目录的内容，请直接写目录路径而不要加 `/*`。新增规则前请确认 `DeletionGuard` 允许该路径（且不会误删用户数据）。

## 安全约束

- 扫描时自动跳过：受保护的媒体资料库（照片图库、Music/TV）、用户排除项（`ExclusionStore`）、符号链接、超时或无权限条目
- 删除前会再次通过 `DeletionGuard` 校验；不在允许范围或被保护的路径会被拒绝并显示原因
- 清理超时保护：单条目 6 秒、单规则 45 秒预算；连续超时会提前结束该规则并标记 `truncated`

## 当前规则（14 条）

- **系统垃圾**：用户缓存（`~/Library/Caches/*`，同时覆盖浏览器缓存目录）、用户日志与诊断报告、窗口恢复状态、沙盒应用缓存、系统级缓存（`/Library/Caches/*`，需授权）、系统级日志（`/Library/Logs/*`，需授权）
- **废纸篓**：`~/.Trash/*`
- **开发垃圾**：Xcode 构建缓存（DerivedData 与 ModuleCache.noindex）、模拟器缓存、iOS 设备支持文件、包管理器缓存（npm/pnpm/Cargo/Gradle）、Xcode 归档包
- **应用缓存**：iOS 设备备份、下载目录中超过 90 天的旧文件（`caution`，默认不勾选）

> 邮件附件由独立的「邮件附件」模块管理，浏览器缓存由「用户缓存」规则覆盖，不再重复配置规则，避免重复计数与清理时互相抢占。

## 新增或修改规则清单

1. 确认目标路径位于 [SAFETY.md](SAFETY.md) 允许的删除范围内，且不属于用户数据
2. 在 `Rules.json` 中新增规则，选择正确的 `kind` 与是否使用通配符
3. 在 `CleanOurMac/Resources/zh-Hans.lproj/Localizable.strings` 与 `en.lproj/Localizable.strings` 补充 `name`、`subtitle`、`group` 文案（key 即中文原文）
4. 谨慎设置 `risk` 与 `defaultSelected`：自动清理（快速清理 / 计划清理 / 智能扫描）只会处理 `safe && defaultSelected`
5. 如涉及新的根目录，请同步更新 `DeletionGuard` 白名单与 `DeletionGuardTests`
6. 运行测试：`xcodebuild -project CleanOurMac.xcodeproj -scheme CleanOurMac -configuration Debug -derivedDataPath build/DerivedData test`
7. 在 PR 中说明规则清理的对象、恢复方式（废纸篓或永久删除）与验证步骤
