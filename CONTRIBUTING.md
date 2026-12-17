# 贡献指南

感谢你愿意改进 CleanOurMac！这是一个会触碰本地文件（甚至需要管理员权限）的工具，提交前请优先阅读 [SAFETY.md](SAFETY.md)。

## 开发环境

- macOS 14.0 或更高版本
- Xcode 16 或更高版本（本项目在 Xcode 26 上开发）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)：`brew install xcodegen`
- 不需要 Apple 开发者证书：`project.yml` 默认使用 ad-hoc 签名（`CODE_SIGN_IDENTITY = "-"`）

## 快速开始

```bash
git clone https://github.com/lihuan215/CleanOurMac.git
cd CleanOurMac
xcodegen generate
open CleanOurMac.xcodeproj
```

命令行运行测试与 Release 构建：

```bash
xcodebuild -project CleanOurMac.xcodeproj -scheme CleanOurMac \
  -configuration Debug -derivedDataPath build/DerivedData test

xcodebuild -project CleanOurMac.xcodeproj -scheme CleanOurMac \
  -configuration Release -derivedDataPath build/DerivedData build
```

> `CleanOurMac.xcodeproj/` 由 `project.yml` 生成，已在 `.gitignore` 中忽略；修改工程配置请改 `project.yml` 后重新 `xcodegen generate`。请勿提交 `build/`、`dist/`、DMG 或任何私钥文件。

## 代码结构

模块划分与核心组件见 [ARCHITECTURE.md](ARCHITECTURE.md)。建议先看：

- `CleanOurMac/Core/DeletionGuard.swift`：删除白名单与路径安全校验
- `CleanOurMac/Core/Cleaner.swift`：统一删除执行器（废纸篓 / 管理员授权）
- `CleanOurMac/Core/ScanEngine.swift`：规则扫描器
- `CleanOurMac/Resources/Rules.json`：清理规则

## 代码约定

- 所有删除路径必须走 `Cleaner`，并在删除前经过 `DeletionGuard.authorize`；不要直接调用 `FileManager.removeItem` 删除扫描结果
- 个人文件优先移入废纸篓；需要管理员权限的永久删除必须在界面和授权弹窗中明确提示
- 注释使用中文，界面文案通过 `L("中文原文")` 本地化；新增或修改文案时同步更新 `zh-Hans.lproj/Localizable.strings` 与 `en.lproj/Localizable.strings`（key 本身就是中文原文）
- 新的扫描/清理功能请补充对应单元测试（至少覆盖路径校验或规则语义）
- 不要在源码、测试或配置中写入个人 Apple ID、Team ID、私钥或本机绝对路径

## 新增清理规则

见 [RULES.md](RULES.md) 的完整流程。重点：

- 确认路径在允许范围内，不碰用户文档/媒体资料库/系统关键文件
- 正确理解 `kind: entries` 的通配符语义（`/*` 会清理匹配项本身）
- 谨慎设置 `risk` 与 `defaultSelected`
- 更新中英文本地化与测试

## 本地化

应用当前支持简体中文（主语言）与英文。新增语言时：

1. 在 `CleanOurMac/Resources/` 下新建 `<lang>.lproj/Localizable.strings` 与 `InfoPlist.strings`，以 `zh-Hans.lproj` 的 key 为基准翻译
2. 如 `Info.plist` 的 `CFBundleLocalizations` 需要新增语言代码，请在 PR 中说明
3. 运行 `LocalizationTests` 并补充目标语言断言

## 提交与 Pull Request

- 一个 PR 聚焦一件事；说明「改了什么、为什么、如何验证」
- 涉及删除逻辑、规则或权限的改动请在 PR 中明确写出风险评估
- 提交前确保 `xcodebuild test` 通过；界面改动请附截图
- 使用 `.github/pull_request_template.md` 的自查清单
- 不要提交 `CleanOurMac.xcodeproj/`、`build/`、`dist/`、`*.dmg`、`.DS_Store`、Sparkle 私钥或诊断日志

## 报告问题

- 普通 Bug / 功能建议：使用 GitHub Issues 模板
- **数据丢失、权限绕过、更新验签等安全问题**：请按 [SECURITY.md](SECURITY.md) 私下报告，不要在公开 Issue 中披露细节
