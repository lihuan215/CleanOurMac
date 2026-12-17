# 发布流程

本项目通过 `scripts/release.sh` 归档、打包 DMG、生成 Sparkle appcast，再由 GitHub Actions（或本地手动）上传到 GitHub Releases。

## 当前签名策略

- 维护者暂无 Apple Developer ID 证书，因此发布包为 **ad-hoc 签名、未公证**。
- 用户首次打开需在「系统设置 → 隐私与安全性」点击 **仍要打开**（详见 README FAQ）。
- Sparkle 2 允许在 Ed25519 公钥（`Info.plist` 的 `SUPublicEDKey`）保持一致的情况下更换代码签名身份，ad-hoc 签名下仍可使用自更新；但每次发布必须使用**同一把 EdDSA 私钥**生成 appcast。

## 前置准备（仅首次）

1. **EdDSA 签名密钥**（已在维护者本地，切勿提交到仓库）：
   - 私钥默认位置：`~/.config/cleanourmac/sparkle_ed_private_key`
   - 对应公钥必须与 `Info.plist` 中的 `SUPublicEDKey`（`XW/0y0KMJpZsEWhzb9ZaO5e+1OtzzTt5sR991Oce/a8=`）一致
   - 可用 `sparkle-tools/sign_update` 验证签名或用 `generate_keys` 重新生成（重新生成需要同步更新 `Info.plist`）
2. **Sparkle 发布工具**（`generate_appcast` 与 `sign_update`）：
   - 从 [Sparkle Releases](https://github.com/sparkle-project/Sparkle/releases) 下载对应版本（当前 Package 依赖为 2.11.0）的 `Sparkle-2.11.0.tar.xz`，解压后的 `bin/` 即包含工具
   - 本地默认目录：`~/.config/cleanourmac/sparkle-tools/`
3. **GitHub Actions Secret**（使用自动发布 workflow 时）：
   - 在仓库 `Settings → Secrets and variables → Actions` 新增 `SPARKLE_ED_PRIVATE_KEY`
   - 值为 `~/.config/cleanourmac/sparkle_ed_private_key` 文件里的完整内容（44 字符左右的 base64 字符串）
   - 也可用命令设置：`gh secret set SPARKLE_ED_PRIVATE_KEY < ~/.config/cleanourmac/sparkle_ed_private_key`

## 自动化发布（推荐）

仓库包含 `.github/workflows/release.yml`：推送形如 `v1.0.0` 的 tag 时自动：

1. `brew install xcodegen` 并 `xcodegen generate`
2. 下载 Sparkle 2.11.0 工具、写入 EdDSA 私钥
3. 以 ad-hoc 签名构建并生成 `dist/CleanOurMac-<version>.dmg` 与 `dist/appcast.xml`（构建号取自 `project.yml` 的 `CURRENT_PROJECT_VERSION`，需随版本单调递增）
4. 创建 GitHub Release 并上传 DMG 与 `appcast.xml`

> 说明：workflow 使用 `macos-15-intel` runner，避开 GitHub arm64 macOS runner 的容量排队；构建产物仍为 Universal（arm64 + x86_64）。发布前请确认 `project.yml` 的 `MARKETING_VERSION` 与 `CURRENT_PROJECT_VERSION` 已递增，否则 Sparkle 不会向旧版本推送更新。

发布步骤：

```bash
# 确认 CHANGELOG.md 已更新、工作区干净
git tag v1.0.0
git push origin v1.0.0
```

然后可在仓库 Actions 页面查看进度；完成后 `https://github.com/lihuan215/CleanOurMac/releases/latest/download/appcast.xml` 即为 Sparkle 更新源。

> workflow 目前只支持推送 `v*` tag 触发；如需重跑，可在 Actions 页面 Re-run jobs 或重新打 tag。

## 本地手动发布

```bash
FEED_URL="https://github.com/lihuan215/CleanOurMac/releases/latest/download/appcast.xml" \
SIGN_IDENTITY="-" SKIP_NOTARIZE=1 \
SPARKLE_KEY_FILE="$HOME/.config/cleanourmac/sparkle_ed_private_key" \
SPARKLE_TOOLS_DIR="$HOME/.config/cleanourmac/sparkle-tools" \
./scripts/release.sh 1.0.0 1
```

产物在 `dist/`：`CleanOurMac-1.0.0.dmg` 与 `appcast.xml`。随后手动创建 Release（tag 必须是 `v1.0.0`，与 appcast 中的下载前缀一致）并上传这两个文件：

```bash
gh release create v1.0.0 dist/CleanOurMac-1.0.0.dmg dist/appcast.xml \
  --title "CleanOurMac 1.0.0" --generate-notes
```

## 将来启用 Developer ID 签名与公证

拿到 Developer ID Application 证书后：

```bash
FEED_URL="https://github.com/lihuan215/CleanOurMac/releases/latest/download/appcast.xml" \
TEAM_ID="<团队ID>" NOTARY_PROFILE="cleanourmac-notary" \
./scripts/release.sh 1.0.0 1
```

`release.sh` 会执行 Developer ID 签名、DMG 公证与装订；GitHub Actions workflow 中相应地把 `SIGN_IDENTITY` / `TEAM_ID` / 公证凭据改为仓库 Secret 并去掉 `SKIP_NOTARIZE=1`。

## 官网与 OSS 下载同步（每次发布必做）

官网为纯静态页，源码在本地 `website/`（已加入 `.gitignore`，**不提交到 GitHub**），线上直接由阿里云服务器 `120.26.200.221` 的系统 nginx 托管静态目录 `/usr/share/nginx/cleanourmac`（配置 `/etc/nginx/conf.d/cleanourmac.conf`，不走 Docker）。正式访问域名：<https://cleanourmac.viju.cn>。

官网下载文件托管在阿里云 OSS（Bucket `viju`，对象前缀 `cleanourmac/`，公共读），下载地址形如 `https://viju.oss-cn-beijing.aliyuncs.com/cleanourmac/CleanOurMac-<版本>.dmg`。

OSS 访问密钥只保存在维护者本机 `~/.config/cleanourmac/oss.env`（权限 600，不入库、不上传），部署脚本启动时自动读取。

每次发布新版本、拿到 `dist/CleanOurMac-<版本>.dmg` 与 `dist/appcast.xml` 后执行：

```bash
# 上传 DMG 与 appcast 到 OSS → 更新官网版本/大小/SHA-256/下载链接 → 重新部署官网
./website/publish-release.sh <版本号>

# 仅上传 OSS 并更新官网页面，不部署服务器
SKIP_DEPLOY=1 ./website/publish-release.sh <版本号>
```

脚本会覆盖 OSS 上的 `cleanourmac/CleanOurMac-<版本>.dmg` 与 `cleanourmac/appcast.xml`，并同步更新 `website/index.html` 中的下载链接、版本号、安装包大小与 SHA-256；随后调用 `website/deploy.sh` 将页面同步到阿里云服务器的 nginx 静态目录并重载 nginx。部署需要本机私钥 `~/.ssh/cleanourmac_deploy_ed25519`（`~/.ssh/config` 别名 `cleanourmac-aliyun`）。

## 检查清单

- [ ] `CHANGELOG.md` 已更新并写好发布日期
- [ ] 本地或 CI 测试全部通过
- [ ] `Info.plist` 的 `SUPublicEDKey` 与发布所用 EdDSA 私钥匹配
- [ ] 发布 tag 为 `v<版本号>`（与 `SPARKLE_FEED_URL` 版本路径一致）
- [ ] GitHub Release 同时包含 `CleanOurMac-<version>.dmg` 与 `appcast.xml`
- [ ] 已执行 `./website/publish-release.sh <版本号>`，OSS 与官网下载地址已同步
- [ ] 使用旧版本应用点击「检查更新」能发现新版本并完成签名校验

## Homebrew Cask（预留）

目前尚未提交到 Homebrew。若将来提供 Cask，由于安装包未公证，用户需使用：

```bash
brew install --cask --no-quarantine cleanourmac
```

Cask 定义建议放在独立的 `homebrew-tap` 仓库，并在 README 中补充正式安装命令。
