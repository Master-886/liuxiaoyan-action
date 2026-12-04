# iOS IPA 云打包说明（GitHub Actions）

本目录配套仓库根目录的 [.github/workflows/ios-ipa.yml](../../.github/workflows/ios-ipa.yml)。
目标：**全程在 GitHub 自带的 macOS runner 上编译、签名、出 IPA**，本地只用 Windows 下载成品并安装到 iPad。

```
拉取源码 → Godot 4.5.1 导出 Xcode 工程 → xcodebuild archive
→ 用 Secrets 中的 p12 + mobileprovision 手动签名 → 导出 IPA → 上传 Artifact
```

> 不使用网页打包、PWA、Windows 本地编译、zsign 离线重签名。

---

## 0. 离线运行说明（已解决）

玩法逻辑已全部从 Node.js 子进程迁移为 **GDScript 内置实现**：

- [game_bridge.gd](../../godot/scripts/game_bridge.gd) 不再启动任何外部进程，也不再访问本地 HTTP 服务；
- 原 `godot/bridge/*.mjs` 的业务规则按模块移植到 [godot/scripts/bridge_core](../../godot/scripts/bridge_core)：
  `session.gd`（动作路由 / 存档 / 快照）、`study_planner.gd`（FSRS 复习排程）、`duel_engine.gd`（战斗）、
  `wordbooks.gd`、`recruitment.gd`、`progression.gd` 等；
- 词书数据以 `godot/assets/wordbooks/*.json.txt` 打进 PCK，用 `FileAccess` 读取；
- 存档仍写入 `user://`，iOS 沙盒下可正常读写。

因此装到 iPad 后**无需 Node.js、无需局域网、无需外部服务，打开即可游玩**。

workflow 第 6 步「离线运行依赖审计」现在是**硬校验**：一旦源码中再次出现外部子进程或本地 HTTP 服务调用，构建会直接失败。

---

## 1. 提交哪些文件

| 文件 | 作用 |
| --- | --- |
| `.github/workflows/ios-ipa.yml` | GitHub Actions 云打包流程 |
| `godot/export_presets.cfg` | 新增 `[preset.1] name="iOS"` 预设（全资源导出、iPad、占位签名） |
| `godot/project.godot` | 显式横屏 `display/window/handheld/orientation=0` |
| `docs/ios-ipa/README.md` | 本文档 |

提交命令（在仓库根目录）：

```bash
git add .github/workflows/ios-ipa.yml godot/export_presets.cfg godot/project.godot docs/ios-ipa/README.md
git commit -m "ci: add Godot iOS IPA cloud build workflow"
git push origin main
```

---

## 2. 在 GitHub 配置 Secrets

打开：`仓库 → Settings → Secrets and variables → Actions → New repository secret`。

### 2.1 必需

| Secret | 内容 | 说明 |
| --- | --- | --- |
| `BUILD_CERTIFICATE_BASE64` | 导出的 `.p12` 文件 Base64 | 必须同时包含证书和私钥 |
| `P12_PASSWORD` | `.p12` 导出密码 | 没有密码就填一个你设置的值，不能留空 |
| `BUILD_PROVISION_PROFILE_BASE64` | `.mobileprovision` 文件 Base64 | 必须与 Bundle ID / Team ID / 设备匹配 |
| `KEYCHAIN_PASSWORD` | 任意随机字符串 | 仅用于 runner 上的临时 keychain，不需要和 Apple 有关 |
| `APPLE_TEAM_ID` | 10 位 Team ID | 例如 `A1B2C3D4E5`，在 Apple Developer → Membership 查看 |
| `BUNDLE_ID` | App 的唯一标识 | 例如 `com.yourcompany.liuxiaoyan`，必须与描述文件匹配 |

### 2.2 可选

| Secret | 内容 | 何时需要 |
| --- | --- | --- |
| `PROVISIONING_PROFILE_SPECIFIER` | 描述文件 Name | 一般不用填；workflow 会自动读取描述文件的 `Name`。只有归档报「找不到描述文件」时才用它覆盖 |
| `CODE_SIGN_IDENTITY` | 证书完整名称 | 一般不用填；workflow 会按描述文件类型自动选择 |

### 2.3 生成 Base64（Windows PowerShell）

```powershell
# p12
[Convert]::ToBase64String([IO.File]::ReadAllBytes("C:\certs\distribution.p12")) | Set-Clipboard

# mobileprovision
[Convert]::ToBase64String([IO.File]::ReadAllBytes("C:\certs\liuxiaoyan.mobileprovision")) | Set-Clipboard
```

粘贴到 GitHub Secret 输入框即可。workflow 内部用 Python 解码，Base64 含换行也能处理，但建议先确认复制完整。

> 不要把 `.p12`、`.mobileprovision`、密码提交进仓库。

---

## 3. 证书、描述文件、Bundle ID 的匹配关系

workflow 第 7 步会逐项校验，任何一项不匹配都会**在编译前失败**，并打印具体原因。

### 3.1 必须同时满足

1. **Team ID 一致**
   - `APPLE_TEAM_ID` 必须出现在描述文件的 `TeamIdentifier` 数组中。
   - 签名证书名称末尾的 `(XXXXXXXXXX)` 必须等于 `APPLE_TEAM_ID`。
2. **App ID 一致**
   - 描述文件 `Entitlements.application-identifier` 必须是 `TEAMID.BUNDLE_ID`。
   - 支持通配符描述文件：`TEAMID.com.yourcompany.*` 可以匹配 `com.yourcompany.liuxiaoyan`。
   - 不支持跨段通配：`TEAMID.com.*` 不能匹配 `com.yourcompany.liuxiaoyan`。
3. **描述文件未过期**
   - 校验 `ExpirationDate`，过期直接失败。
4. **证书在描述文件内**
   - workflow 会计算 p12 中证书的 SHA1，并和描述文件 `DeveloperCertificates` 对比。
   - 不匹配时，去 Apple Developer 后台重新编辑描述文件，勾选这张证书后重新下载。
5. **安装设备已注册（仅 development / ad-hoc）**
   - 描述文件 `ProvisionedDevices` 必须包含目标 iPad 的 UDID。
   - App Store / Enterprise 类型不需要设备列表。

### 3.2 导出方式自动判断

| 描述文件特征 | 自动导出方式 | ExportOptions method |
| --- | --- | --- |
| `ProvisionsAllDevices = true` | `enterprise` | `enterprise` |
| `get-task-allow = true` | `development` | `debugging` |
| 有 `ProvisionedDevices` | `ad-hoc` | `release-testing` |
| 以上都没有 | `app-store` | `app-store-connect` |

手动触发 workflow 时如果选了非 `auto` 的 `export_method`，必须和描述文件类型一致，否则会报错。
**日常建议保持 `auto`。**

### 3.3 Bundle ID 怎么改

优先级：手动触发时填写的 `bundle_id` > Secret `BUNDLE_ID`。

修改后要同时确认：

- 描述文件的 App ID 与之匹配；
- 如果要上架或长期使用，在 Apple Developer → Identifiers 中已注册该 Bundle ID。

### 3.4 iPad 设备注册

1. Windows 上用 iTunes / iMazing / 3uTools 连接 iPad，复制 **UDID**。
2. Apple Developer → Certificates, Identifiers & Profiles → Devices → 添加 UDID。
3. 回到 Profiles，编辑（或新建）iOS App Development / Ad Hoc 描述文件，勾选这台设备。
4. 重新下载 `.mobileprovision`，重新生成 `BUILD_PROVISION_PROFILE_BASE64`。

> 设备列表变更后，**必须重新生成描述文件**，旧文件不会自动包含新设备。

---

## 4. 触发构建

### 方式一：手动

`Actions → Build iOS IPA → Run workflow`

可覆盖的参数：

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| `bundle_id` | 空（用 Secret） | 临时覆盖 Bundle ID |
| `export_method` | `auto` | 一般保持 auto |
| `godot_version` | `4.5.1` | 与工程版本一致 |
| `project_dir` | `godot` | Godot 项目在本仓库的子目录 |
| `export_preset` | `iOS` | 对应 `export_presets.cfg` 中的预设名 |
| `export_name` | `LiuXiaoyanAction` | Xcode 工程 / 二进制名，不能有中文和空格 |

### 方式二：打 tag

```bash
git tag ios-v1.0.0
git push origin ios-v1.0.0
```

tag 触发时使用 workflow 内的默认值。

### 产物位置

运行结束后，在本次 run 页面底部 **Artifacts** 下载：

- `LiuXiaoyanAction-iOS-IPA-<run_number>`：IPA + dSYM + `SHA256SUMS.txt`
- 失败时额外有 `ios-build-logs-<run_number>`：Godot / Xcode 日志

---

## 5. Windows 安装 IPA 到 iPad

IPA 是 ad-hoc / development 签名时，Windows 上可用：

- **iMazing**：设备 → 安装 App，选择 IPA
- **3uTools**：应用 → 导入 IPA
- **Sideloadly**：拖入 IPA，使用同一套证书签名安装

注意：

- **App Store 类型（`app-store`）的 IPA 不能直接安装**，它只能上传 App Store Connect。
- development / ad-hoc 的 IPA 只有在描述文件设备列表中的 iPad 才能安装。
- 首次安装后如果提示「不受信任的开发者」，到 iPad `设置 → 通用 → VPN 与设备管理` 信任对应证书。

---

## 6. Godot iOS 导出常见坑与处理

workflow 已经处理了下面这些：

| 问题 | 处理方式 |
| --- | --- |
| 资源没打进包 | iOS 预设 `export_filter="all_resources"`，`exclude_filter` 为空；Web 预设里的音频/图片排除规则不会影响 iOS |
| 音频缺失 | 先 `--import` 再导出；导出后检查 `.pck` 非空 |
| 纹理缺失 / 花屏 | 工程开启 `import_etc2_astc`；iOS 导出强制 arm64；`--import` 生成 ETC2/ASTC 缓存 |
| 首次导出缺 `.godot` 缓存 | 第 5 步 `godot --headless --path . --import` |
| 存档写不进去 | 使用 `user://`（工程当前写 `user://learning.json`）；`res://` 在 iOS 上是只读的 |
| 横屏不生效 | `project.godot` 设 `orientation=0`，导出后再用 plistlib 强制 `UISupportedInterfaceOrientations~ipad` 为左右横屏 |
| 分屏导致布局被压缩 | 写入 `UIRequiresFullScreen=true` |
| 空权限说明触发校验警告 | 导出后删除空的 `NSCameraUsageDescription` / `NSMicrophoneUsageDescription` / `NSPhotoLibraryUsageDescription` |
| 图标发虚 | 当前源图 `demulan-emblem-v17.png` 只有 256×256，会被插值到 1024。建议补一张 1024×1024 的源图，再把 `icons/icon_1024x1024` 指向它 |
| 手动签名不生效 | workflow 运行时写入 `provisioning_profile_uuid_release` / `code_sign_identity_release`，Godot 会生成 `CODE_SIGN_STYLE=Manual` |
| Xcode 16 脚本沙盒报错 | archive 时传 `ENABLE_USER_SCRIPT_SANDBOXING=NO` |
| `-exportArchive` 偶发失败 | 失败时自动回退为 `Payload/` 直接 zip 成 IPA，并保留日志 |

---

## 7. 排错清单

按报错位置查：

| 报错 / 现象 | 原因 | 处理 |
| --- | --- | --- |
| `缺少必需 Secret：XXX` | Secret 未配置或名字拼错 | 按第 2 节补齐 |
| `APPLE_TEAM_ID 必须是 10 位大写字母/数字` | Team ID 填错 | Apple Developer → Membership 复制 |
| `BUNDLE_ID 格式不合法` | 含非法字符 | 只用字母、数字、点、连字符 |
| `export_presets.cfg 中没有名为 iOS 的预设` | 预设未提交或名字不一致 | 确认 `godot/export_presets.cfg` 有 `name="iOS"` |
| `描述文件 TeamIdentifier=... 不包含 ...` | 描述文件与 Team 不匹配 | 重新生成描述文件 |
| `描述文件 application-identifier=... 不匹配` | Bundle ID 或通配符不匹配 | 改 Bundle ID 或重新生成描述文件 |
| `描述文件已过期` | 描述文件过期 | 重新生成并更新 Secret |
| `development/ad-hoc 描述文件没有 ProvisionedDevices` | 设备未注册 | 添加 iPad UDID 后重新生成 |
| `Keychain 中没有可用的 codesigning identity` | p12 不含私钥 / 密码错 / 缺 WWDR | 重新导出含私钥的 p12；确认密码；runner 自带 Apple WWDR |
| `证书 ... 不在描述文件的 DeveloperCertificates 中` | 描述文件没勾选这张证书 | 编辑描述文件并勾选 |
| `证书 Team ID 与 APPLE_TEAM_ID 不一致` | 混用了别家证书 | 换成同 Team 的证书 |
| `Xcode 工程不是 Manual 签名` | 预设没写入 UUID / 证书 | 检查第 8 步日志 |
| `找不到 AppIcon.appiconset` | 图标未导出 | 检查 `icons/icon_1024x1024` 路径 |
| `找不到 data pck` | 资源没打包 | 检查 `export_filter` 和 `--import` 日志 |
| archive 报 `No signing certificate` | 证书未进 keychain 或 identity 名称错 | 看第 7 步「可用签名身份」输出 |
| archive 报 `Provisioning profile ... doesn't match` | 设备/证书/Bundle ID 不匹配 | 按第 3 节逐项核对 |
| `xcodebuild -exportArchive 失败` | ExportOptions 或签名环境问题 | 下载 `ios-build-logs`，看 `xcode_export.log`；同时检查回退生成的 IPA 是否可用 |
| 安装时报 `Unable to install` | IPA 未签名 / 设备不在描述文件 / 类型是 app-store | 用 ad-hoc/development 描述文件；确认 UDID |
| 安装成功但进不去玩法 | 先检查 workflow 第 6 步「离线运行依赖审计」是否通过 | 见第 0 节，玩法已内置，构建时若发现外部进程依赖会直接失败 |

---

## 8. 和旧「错题管理工作台」方案的对齐

本 workflow 沿用同一套云打包思路：

- **Secrets 命名与读取方式一致**：`BUILD_CERTIFICATE_BASE64`、`P12_PASSWORD`、`BUILD_PROVISION_PROFILE_BASE64`、`KEYCHAIN_PASSWORD`、`APPLE_TEAM_ID`、`BUNDLE_ID`。
- **签名流程一致**：临时 keychain → `security import` p12 → `set-key-partition-list` → 安装 mobileprovision → `xcodebuild` 手动签名。
- **产物上传方式一致**：`actions/upload-artifact@v4`，IPA、dSYM、校验值一起上传，失败时上传日志。
- **不硬编码证书**：仓库里只有占位值，真实签名信息只在 runner 内存/临时目录中使用，任务结束 `if: always()` 清理。

本仓库没有把旧 workflow 原文件带进来，因此如果旧方案里还有额外的自定义步骤（例如自动创建 Release、发送通知、上传到某个分发平台），可以：

1. 在 `上传 IPA 产物` 之后追加对应 step；
2. 复用本文件已经导出的 `IPA_PATH`、`EXPORT_METHOD`、`SIGN_IDENTITY`、`APPLE_TEAM_ID` 等环境变量；
3. 如果旧方案使用的 Secret 名字不同，只改本文件顶部的 `env` 映射即可，不需要改签名逻辑。

---

## 9. 常用可调项

| 需求 | 改哪里 |
| --- | --- |
| 只做 iPad（不含 iPhone） | workflow `env.TARGETED_DEVICE_FAMILY` 改为 `"1"`；同时把 `godot/export_presets.cfg` 的 `application/targeted_device_family` 改为 `1` |
| 改最低 iOS 版本 | workflow 第 8 步 `application/min_ios_version` 与第 13 步 `IPHONEOS_DEPLOYMENT_TARGET` 一起改 |
| 改 Bundle ID | GitHub Secret `BUNDLE_ID`，或手动触发时填 `bundle_id` |
| 改 App 显示名 | `godot/project.godot` 的 `config/name`（当前「刘晓艳行动」） |
| 改导出文件名 | 手动触发参数 `export_name`（不要用中文/空格） |
| 换 Godot 版本 | 手动触发参数 `godot_version`，必须与工程 `config/features` 一致 |

---

## 10. 校验产物

workflow 出包前会自动检查：

- IPA 内 `Info.plist`：`CFBundleIdentifier` 等于目标 Bundle ID；
- `UIDeviceFamily` 包含 iPad；
- `UISupportedInterfaceOrientations~ipad` 只有左右横屏；
- `embedded.mobileprovision` 的 UUID 与 Secret 描述文件一致；
- `codesign --verify` 通过；
- 可执行文件是 `arm64`；
- `.pck` 存在且非空。

下载后可自行复核：

```powershell
Get-FileHash .\LiuXiaoyanAction-*.ipa -Algorithm SHA256
```

和 Artifact 里的 `SHA256SUMS.txt` 对比即可。
