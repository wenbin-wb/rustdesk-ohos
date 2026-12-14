# 发版流程

## 1. 版本号只有一个来源

`AppScope/app.json5` 的 `versionCode` / `versionName` 是唯一事实来源。
`entry/oh-package.json5` 与 `entry/src/main/types/librustdesk_ohos/oh-package.json5` 里的
`version` 是它的副本，发版前必须一致（未来由脚本校验）。

- `versionCode`：整数，每次发版递增。当前 `1001000` / `1.1.0`。
- `versionName`：用户可见版本，与 tag 一致（`v1.1.0`）。
- `core/src/version.rs` 的 `VERSION` / `BUILD_DATE` 是**构建脚本生成的**：取自 `app.json5` 的
  `versionName` 与当前时间。所以改版本号只需要改 `app.json5`，然后重编两个原生库（设置页「关于」显示的就是它）。

## 2. 发版前检查（一条都不能跳）

```powershell
pwsh -File build_bridge.ps1
.\hvigorw.bat assembleHap --mode module -p product=default -p module=entry@default
pwsh -File check_hap_native.ps1            # 包内必须有 .so 与 libc++_shared.so
pwsh -File check_bridge_surface.ps1        # 三层导出数量一致（当前 99）
pwsh -File check_ui_consistency.ps1        # 样式字面量归零
pwsh -File check_pure_helpers.ps1          # 纯函数断言
```

然后按 `VERIFY.md` 在真机上过一遍；**只有真机验过的项才能写进发行说明**。

## 3. 签名

- 上架/分发必须用**发布证书 + 发布 profile**（debug 证书只能装单台设备，商店不收）。
- 签名材料只放本机 `~/.ohos/config` 或 CI 的 `release` Environment secret；
  **不要**写进 `build-profile.json5`（已发生一次，见 issue #8）。
- 发布包内 `module.json` 的 `debug` 必须是 `false`。

## 4. 产物命名与归档

```
RDRemote-<versionName>-<versionCode>-<yyyyMMdd>-<git短sha>.hap
RDRemote-…-<…>.hap.sha256
```

归档内容：HAP、sha256、`CHANGELOG.md` 对应条目、`licenses/INVENTORY.md`。
签名包与未签名包不要混放。

## 5. tag 与 Release

1. 更新 `CHANGELOG.md`（`[Unreleased]` 改成本次版本号并补日期）；
2. 提交 `chore(release): vX.Y.Z`；
3. `git tag vX.Y.Z && git push origin vX.Y.Z`；
4. 在 GitHub Release 里贴 CHANGELOG 段落（分类由 `.github/release.yml` 生成）；
5. 附上 HAP + sha256（大文件不进 git）。

## 6. 上架前

见 `RELEASE_READINESS.md` 与 issue #1 的验收清单：隐私政策、权限文案、自有图标、
应用内开源许可页、商店素材、release 证书/profile。**任何一条没勾都不能提交审核。**

## 7. 回滚

- 应用市场侧：用上一版 HAP 重新提交，`versionCode` 仍要递增。
- 代码侧：`git revert` 对应提交，不要强推 `main`。

## 3. 上架应用市场（AppGallery）

### 3.1 代码侧已就绪

| 项 | 状态 | 位置 |
|---|---|---|
| 权限最小化 | 只有 INTERNET / GET_NETWORK_INFO / READ_PASTEBOARD 等必需项，且每项带 reason | `entry/src/main/module.json5` |
| 隐私政策入口 | 设置 → 关于 → 开源许可；**隐私政策本身待补**（见 3.2） | `SettingsTab` |
| 非官方声明 | 关于页写明「非官方客户端」与 AGPL-3.0 | `settings_licence` |
| 应用图标 | 鸿蒙分层图标（前景 / 背景 + layered_image），1024×1024 | `AppScope/resources/base/media/` |
| 启动页 | 增强启动页配置（`$profile:start_window`），深浅色跟随应用 | `entry/src/main/module.json5` |
| 崩溃与日志 | 应用日志落盘 + 诊断报告（应用内可看、可导出） | `common/AppLog.ets`、`platform/DiagnosticsReport.ets` |
| 加密传输提示 | 自建服务器填 http:// 时，服务器设置里显式提示明文风险 | `Index.serverApiIsCleartext` |

### 3.2.1 申请发布证书与 Profile（只有所有者能做，约半天 + 审批）

> 这一步必须由开发者账号所有者操作：证书与 Profile 绑定 AGC 账号，私钥（.p12）必须留在自己手里。
> 任何在仓库里出现的密钥都有泄露风险，因此签名材料不入库（.gitignore 已覆盖 *.p12 / *.p7b / *.cer / *.csr）。

1. **生成密钥与证书请求文件**（DevEco Studio）：主菜单 **Build → Generate Key and CSR**。
   - 新建密钥库（.p12），记下密码与别名（后续签名字段要用）；
   - 有效期建议 ≥ 25 年（官方建议，覆盖应用完整生命周期）；
   - 继续生成 .csr，输出目录会得到 .p12 + .csr。
2. **申请发布证书**：AGC → 我的项目 → 证书、APP ID 和 Profile → 证书 → 新增**发布证书**，
   上传上一步的 .csr，下载 .cer。
3. **注册应用**（若尚未注册）：AGC → 创建 HarmonyOS 应用，包名保持 com.wenbin.rdremote。
4. **申请发布 Profile**：AGC → Profile → 新增**发布** Profile，选择刚注册的应用与刚申请的证书，
   下载 .p7b（Release 类型 Profile 不含设备列表，只能用于打包上架，不能跑调试）。
5. **在工程里配置签名**：DevEco Studio → **File → Project Structure → Project → Signing Configs**
   → 取消勾选 "Automatically generate signature"，依次填入：
   Store file（.p12）、Store password、Key alias、Key password；
   Profile file（.p7b）、Certpath file（.cer）；点击 Apply。签名算法固定 SHA256withECDSA。
6. **受限权限**：`KEEP_BACKGROUND_RUNNING` 需要在 AGC 的 **ACL 权限申请**里勾选并说明用途
   （远程会话保活：切到其他应用时不中断连接）。
   未授予时，会话建立时申请连续任务会失败，日志为 `9800005 Continuous Task verification failed.`
   （实测于平板模拟器；真机同样需要该 ACL）。提交审核的说明里也要写上这条用途。
7. **打包**：assembleHap 产出的 entry-default-signed.hap 即可上传商店。

**凭据存放**（所有者本人）：.p12 / .p7b / .cer 与三个密码放在仓库外的固定目录
（例如 `%USERPROFILE%\.rdremote-signing\`）。仓库里的 signingConfigs 只写相对路径、不写密码，
密码在签名时手工输入。

### 3.2 只有账号所有者能提供的

1. **release 证书与 profile**：在 AppGallery Connect 申请发布证书，并在 DevEco 里生成 `release` 签名配置
   （当前构建用的是 debug 证书，不能用于商店包）。
2. **隐私政策**：已决定走**华为隐私托管（标准化隐私声明托管服务）**。在 AGC 里按模板填写本应用
   使用的数据与权限，AppGallery 会生成并托管政策链接。代码侧已接入 `隐私管理服务`
   （`platform/PrivacyService.ets`）：设置 → 系统 → 隐私政策 / 用户协议 两行从服务查询链接并打开；
   拿不到链接时显示「暂未接入」。
   **重要**：走托管时首启隐私弹窗由系统统一弹，应用内**不得**自行实现隐私弹窗（官方明确说会驳回），
   所以本应用没有自己的同意弹窗。
3. **首启同意**：走托管后由系统统一弹，应用内**不要**自己实现（见 3.2 第 2 条）。
4. **应用信息**：包名（现为 `com.wenbin.rdremote`）、应用名称、分类、年龄分级、截图（至少 3 张，
   建议首页 / 会话画面 / 设置）、一句话简介与详细描述。
5. **版权与商标决定**：图标沿用上游 RustDesk 的标识形状。对上架而言这是**需要所有者拍板**的风险项：
   要么取得授权/确认可接受，要么换成自有标识。
6. **资质**：远程控制类应用在国内商店通常需要填写类目资质（是否涉及「远程协助/办公」类目需按 AG 后台
   当前表单填写）。

### 3.3 打包与上传

```powershell
pwsh -File build_bridge.ps1            # arm64
pwsh -File build_bridge_x86_64.ps1     # x86_64（模拟器与部分平板）
.\hvigorw.bat assembleHap --mode module -p product=default -p module=entry@default
pwsh -File check_hap_native.ps1 -Hap entry\build\default\outputs\default\entry-default-signed.hap
```

产物是 `entry-default-signed.hap`；上传到 AppGallery Connect 后在「版本管理」里提交审核。
审核前建议先在真机上过一遍 `VERIFY.md`，并把结论写进发行说明（只写验过的）。

### 3.3.1 商店包：只用一条命令（arm64，发布签名）

```powershell
pwsh -File build_store.ps1
```

它做四件事，并保证失败也不留半成品：

1. 把 `entry/build-profile.json5` 的 `abiFilters` 收窄到 `arm64-v8a`；
2. 把 `entry/libs/x86_64` **临时移出**（实测：只改 abiFilters 不够，`entry/libs/` 下的预编译库会被
   原样打进包——第一次尝试仍是 48.5 MB、sha256 未变）；
3. 先 `hvigorw clean` 再 `assembleHap -p buildMode=release`（不清就会拿到上一次的包）；
4. 用 `check_hap_native.ps1` 与 `hap-sign-tool verify-app` 校验，产物落到
   `out/release/rdremote-<版本号>-arm64.hap` 并写 `.sha256`。

`finally` 里无论成败都会恢复 `abiFilters` 与 `entry/libs/x86_64`，所以模拟器构建不受影响。

**前置条件**：DevEco「Project Structure → Signing Configs」里已配置发布证书，且
`build-profile.json5` 的 `products[].signingConfig` 指向那个配置名（当前本机是 `rdremote`）。
这条配置含本机绝对路径，**不提交仓库**——换机器重新配置一次即可。

实测结果（2026-12-12）：23.9 MB（双 ABI 时 48.5 MB），`libs/` 仅 `arm64-v8a`，
`debug` 为 false，profile 类型 release，签名校验通过。

### 3.3.2 上传商店的是 .app（App Pack），不是 .hap

AppGallery 上传时报「您所上传的软件包不是HarmonyOS应用后缀.app，请重新上传」，因为商店收的是
**App Pack（.app）**——它是各模块 HAP 的容器；`.hap` 只用于直接装机。

```powershell
pwsh -File build_store_app.ps1     # 产出 out/release/rdremote-<版本>-arm64.app
```

- 与 build_store.ps1 同样的收窄（arm64 only + 移出 entry/libs/x86_64 + clean + release 签名），
  只是最后跑 `assembleApp --mode project`；
- **输出位置在项目级** `build/outputs/<product>/<name>-<product>-signed.app`，不在 `entry/build/` 下
  （第一次找错目录，脚本报 no .app produced）；
- `finally` 里恢复 abiFilters 与 entry/libs/x86_64。

实测（2026-12-14）：`rdremote-1.0.0-arm64.app` 9.8 MB，内含 `entry-default.hap` 24.8 MB，
该 HAP 只含 arm64-v8a、debug=false；`hap-sign-tool verify-app` 报 verify-app success。

### 3.3.3 hvigor 必须加 --no-daemon，否则脚本会假死

现象：`hvigorw assembleApp` 已打印 BUILD SUCCESSFUL，但外层 PowerShell 一小时不返回。
原因：启用守护进程时 hvigor 留下长驻子进程持有被重定向的 stdout 句柄，PowerShell 一直等该句柄关闭。
实测同一构建加 `--no-daemon` 后 16 秒返回。仓库里两个打包脚本的 hvigor 调用都已加该参数。
