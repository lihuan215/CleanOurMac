# 安全设计（防误删模型）

CleanOurMac 的删除能力全部经过 `Cleaner` → `DeletionGuard`。任何新功能都不应绕开这条链路。

## 删除原则

1. **个人文件默认进入废纸篓**
   - `Cleaner.trash` / `Cleaner.uninstall` 优先调用 `FileManager.trashItem`，可在废纸篓中恢复
   - 卸载与残留清理会记录原路径 → 废纸篓路径映射，可在「活动记录 → 放回原处」还原（会重新校验来源与目标路径）
2. **废纸篓内的条目直接彻底删除**，避免对已在废纸篓中的项目再次 `trashItem`
3. **系统级路径需要管理员授权**
   - `/Library`、`/Applications`、`/private/var/db/receipts` 等位置若无法移入废纸篓，会合并为一次管理员授权后 `rm -rf`
   - 授权弹窗与界面文案会明确说明「永久删除，无法从废纸篓恢复」

## DeletionGuard 校验

`DeletionGuard.authorize(_:)` 在删除前执行以下检查，任何一条不通过都会拒绝并返回本地化原因：

- 路径必须是绝对路径，不允许控制字符、双斜杠、`.` 或 `..` 路径段
- 只解析**父目录**中的符号链接（最后一段保持原样，删除的是链接本身而不是其目标），阻止 `symlink/../` 逃逸
- 受保护路径与前缀拒绝：用户主目录本身、`~/Library`、`~/Library/Application Support/MobileSync/Backup` 目录本身、`~/Library/Preferences/SystemConfiguration`、`~/Library/Application Support/Apple`、Xcode 根目录、`/System`、`/usr`、`/bin`、`/etc`、`/var` 等
- Apple 自己的容器根拒绝整体删除：`~/Library/Containers/com.apple.*`、`~/Library/Group Containers/(group.)?com.apple.*`（其内部具体缓存仍可按规则清理）
- **媒体资料库整体受保护**（`MediaLibraryGuard`）：照片图库、Music/TV 资料库与容器不会被扫描或删除
- 允许删除的范围：
  - 白名单系统/库目录的子项：`~/.Trash`、`~/Downloads`、`~/Desktop`、`~/Documents`、`~/Pictures`、`~/Movies`、`~/Music`、`~/Applications`、`~/Library/Safari`、`~/Library/Mail`、`~/Library/Caches`、`~/Library/Logs`、`~/Library/Preferences`、`~/Library/Application Support`、`~/Library/Application Scripts`、`~/Library/Saved Application State`、`~/Library/Containers`、`~/Library/Group Containers`、`~/Library/HTTPStorages`、`~/Library/WebKit`、`~/Library/Cookies`、开发缓存子目录，以及 `/Applications`、`/Library/*` 对应位置与 `/private/var/db/receipts`
  - 主目录下的普通目录（非隐藏、非 `Library`）的**子项**（供大文件、重复文件、相似图片、磁盘分析使用）；顶层目录本身（如 `~/Desktop`、`~/Documents`、`~/Downloads`）永不允许被删除
- 白名单目录本身永远不会被删除，只能删除其子项
- 登录项配置额外限制：`DeletionGuard.authorizeLaunchdPlist` 仅允许 `~/Library/LaunchAgents`、`/Library/LaunchAgents`、`/Library/LaunchDaemons` 下的**直接** `.plist` 文件

## 扫描阶段保护

- **规则驱动扫描**：`Rules.json` 中的规则与路径按风险等级分类；快速清理、智能扫描和计划清理只处理 `risk == safe && defaultSelected` 的规则
- **排除项**：用户在设置中添加的文件夹与关闭的规则在扫描与删除阶段都会被跳过（`ExclusionStore`）
- **扫描超时**：单条规则有 45 秒预算、单条目 6 秒超时，避免云盘或异常挂载点卡死；超时/无权限条目会被跳过并统计
- **媒体资料库**：扫描器跳过照片图库、Music/TV 等位置，避免触发系统授权弹窗

## 卸载流程

- 卸载前先验证所有目标（应用本体与残留）通过 `DeletionGuard`
- 退出应用本体及 bundle 内辅助进程：优先使用 `NSWorkspace` 的运行中应用信息，兜底使用 `ps -axo pid=,comm=` 按**可执行文件路径**匹配，避免误杀仅在命令行参数中提到该路径的其它进程
- 通过 `launchctl bootout` 停止相关 LaunchAgent/LaunchDaemon 服务，再移除 plist
- 先尝试移入废纸篓；只有确实无权处理的系统级残留才合并进一次管理员授权
- 与其它已安装应用共用的组容器 / 应用脚本目录默认不勾选，并标注「其他应用共用」

## 菜单栏状态面板与硬件读取

- 状态面板由随应用内嵌的独立 helper 进程提供（`Contents/Library/LoginItems/CleanOurMacMenu.app`），不需要安装任何外部组件，也不申请额外权限
- 磁盘健康、CPU/电池温度通过 IOKit 只读查询（NVMe SMART / HID sensor / `AppleSmartBattery`），仅用于展示，不修改磁盘或系统配置
- “释放内存”调用 `mach_vm_purgable_control` 请求内核丢弃可回收内存，不关闭应用、不删除文件、不需要管理员权限
- 状态面板清空废纸篓前会弹出确认框，并明确提示“永久删除，无法恢复”；清空内容直接删除 `~/.Trash` 下的顶层条目，不经过系统级授权
- 状态面板退出时同时退出主程序；网络测速仅在手动点击时调用系统 `/usr/bin/networkQuality`，不常驻联网

## 已知边界

- 管理员权限下的系统级清理（`rm -rf`）不可通过废纸篓恢复，这是 macOS 权限模型的限制；界面与授权弹窗已明确说明
- 未开启「完全磁盘访问」时，受 TCC 保护的位置（邮件、Safari、其他应用容器）会被跳过或报错，不会回退到管理员删除
- 「按名称推测」的已卸载残留是启发式匹配，默认不勾选，清理前会显示风险提示并要求二次确认
