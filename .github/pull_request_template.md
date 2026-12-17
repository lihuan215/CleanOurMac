## 变更说明

<!-- 这个 PR 做了什么？为什么需要？ -->

## 验证方式

<!-- 运行了哪些命令 / 手动验证了哪些界面与场景 -->

- [ ] `xcodebuild -project CleanOurMac.xcodeproj -scheme CleanOurMac -configuration Debug -derivedDataPath build/DerivedData test` 通过
- [ ] 界面改动已附截图（如有）

## 自查清单

- [ ] 改动未绕过 `Cleaner` / `DeletionGuard`（如有新的删除路径，已说明安全边界并补充测试）
- [ ] 新增/修改清理规则已按 `RULES.md` 检查路径语义、风险等级与本地化
- [ ] 中英文文案均已更新（`zh-Hans.lproj` / `en.lproj`）
- [ ] 未提交 `CleanOurMac.xcodeproj/`、`build/`、`dist/`、`*.dmg`、`.DS_Store` 或任何私钥/个人签名信息
- [ ] 涉及安全或数据丢失风险的改动已在说明中写明
