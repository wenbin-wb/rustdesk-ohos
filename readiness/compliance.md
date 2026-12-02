# RD远控上架合规评估（AppGallery）

> **静态审计**：源码 + 构建产物 + 本机签名材料/SDK 元数据。**未连接真机**（本会话 `hdc` 不可执行：`hdc : 无法将"hdc"项识别为 cmdlet...`），下文结论均为代码/产物/配置级判断，不含真机验证。仓库 `D:\Users\USER220350\DevecostudioProjects\rustdesk-ohos`，`com.wenbin.rdremote`，1.5.0(10500)，phone/tablet/2in1。

## 结论摘要

**现在不能提交审核**：会在「签名校验」「包体可用性」「隐私政策」三处被直接挡回。计数 **P0=4 / P1=8 / P2=6 / P3=4**（共 22 条），文件级证据见附录 A，须核实项见附录 B。

最致命的 3 条：
1. **C-01 只有 debug 签名且 profile 绑定单台 UDID** — `build-profile.json5:18-32`（`debugKey` + DevEco 自动 debug profile：profile JSON 内 `"type":"debug"`，`debug-info.device-ids` 仅 1 项）；产物 `entry-default-signed.hap` 的 `module.json` 仍带 `"debug":true`、`"buildMode":"debug"`。发布需 release 证书 + release profile。
2. **C-03 发布 HAP 里没有 `librustdesk_ohos.so`** — `entry/build/.../entry-default-signed.hap` 共 18 个条目，无 `libs/`、无 `.so`；`pkgContextInfo.json` 却声明 `librustdesk_ohos.so`(`isSO:true`)。装到手机 = 核心加载失败、功能全废。
3. **C-04 无隐私政策 / 无首启同意 / 无第三方数据清单** — 对 `entry/src/main` 检索 `privacy|agreement|同意|用户协议` 仅命中「隐私模式」显示选项（`entry/src/main/ets/pages/RemoteSessionPage.ets:2068`）。远程桌面涉及屏幕内容、剪贴板、设备 ID、账号，属审核硬门槛。

（第 4 条 P0：C-02 签名口令与机器路径已进入受版本控制文件且工作区 dirty。）

---

## 方法与证据等级约定

- **【本地可验证】**：证据来自仓库源文件（`path:line`）、构建产物二进制内容、或本机 SDK/签名元数据 —— 可直接复核。
- **【需核实】**：涉及华为商店政策口径（条款、类目资质、Beta SDK 是否受理等）。本会话 `web_search` 工具不可用（返回 `DeepSeek returned no web_search_tool_result blocks`），`web_fetch` 能连通华为文档域名（HTTP 200）但文档中心是 SPA，正文抓不到（返回内容仅为「文档中心」）。**因此本报告不引用任何条款编号、不臆造政策原文**；凡政策口径一律标【需核实】，并给出官方入口 URL 供登录后核对。
- 工作量：S ≈ 0.5 天以内；M ≈ 1–3 天；L ≈ 3 天以上（含跨团队/跨审批）。

官方入口（可访问性已确认 HTTP 200，正文需登录/浏览器渲染）：
- 华为开发者联盟（AppGallery 发布与审核入口）：<https://developer.huawei.com/consumer/cn/appgallery/>
- HarmonyOS 文档中心：<https://developer.huawei.com/consumer/cn/doc/>
- 本仓库（分发义务所需源码位置）：<https://github.com/wenbin-wb/rustdesk-ohos>
- RustDesk 上游：<https://github.com/rustdesk/rustdesk>；AGPL-3.0 全文：<https://www.gnu.org/licenses/agpl-3.0.html>

---

## P0 — 阻断项（不上架 / 严重风险）

### C-01 仅有 debug 签名与 debug 构建，商店发布签名链路完全缺失

**证据【本地可验证】**
- `build-profile.json5:18-32`：`signingConfigs` 只有一项，`"keyAlias": "debugKey"`（`:24`），`certpath`/`profile`/`storeFile` 全指向 `C:\Users\USER220350\.ohos\config\default_rustdesk-ohos_LUeserEt….cer/.p7b/.p12`（`:23`、`:26`、`:28`）。
- 该 profile 内部 JSON（`C:\Users\USER220350\.ohos\config\default_rustdesk-ohos_….p7b`）：`"type": "debug"`；`"bundle-info": {"bundle-name": "com.wenbin.rdremote", "apl": "normal", "app-feature": "hos_normal_app", "developer-id": "540086000300847419"}`；`"debug-info": {"device-ids": ["19ACE3758A9F233F5C97FB2867C981D74419D6172BEA3BB135C0671243ED2131"], "device-id-type": "udid"}`；`"validity": {"not-before": 1796179629, "not-after": 1827715629}`（差值恰 31,536,000 秒 = 365 天，即约 2026-12-02 → 2027-12-02）。
- 已构建产物 `entry/build/default/outputs/default/entry-default-signed.hap` 内 `module.json`：`"debug":true`、`"buildMode":"debug"`、`"apiReleaseType":"Beta2"`、`"compileSdkVersion":"26.0.0.32"`、`"targetAPIVersion":260000026`。
- `.gitignore:27-33` 只忽略 `*.p12/*.cer/*.p7b/*.keystore/*.jks`，即「密钥文件不入库」这条是有的；但**签名配置段落本身**随 `build-profile.json5` 一起是受版本控制文件（`git ls-files` 含 `build-profile.json5`）。

**现状**：debug 签名只对 profile 白名单里的单台 UDID 有效；release 发布要另签发「发布证书 + 发布 profile」（由 AppGallery/AGC 侧申请，`app-feature = hos_normal_app`、`apl = normal` 的普通应用路径）。仓库当前既无发布签名物料，也无任何记录说明发布签名如何获取。
**影响（审核员视角）**：上传包签名校验不通过 / 即便上传成功，包内 `debug:true` 与 debug 构建属性也会触发「非正式构建」判定【需核实：华为对 debug 构建包的具体受理口径】。用户视角：包只能在一台设备上装。
**建议**：
1. 在 AGC 申请发布证书与发布 profile（普通应用、`apl normal`），把 `.p7b/.p12` 放本机 `~/.ohos/config` 或 CI secret。
2. `build-profile.json5` 增加独立的 `signingConfigs` 条目（可命名 `release`），`products.default.signingConfig` 指向它；发布构建固定 `--mode release`。
3. 发布前检查包内 `module.json`：`debug` 必须为 `false`、`buildMode` 为 `release`。
**工作量**：M（含证书/资质审批等待，实际日历时间可能 >1 周）

---

### C-02 签名口令与机器绑定路径进入受版本控制文件（当前已 dirty，未提交）

**证据【本地可验证】**
- `git status --porcelain` → ` M build-profile.json5`。
- `git diff -- build-profile.json5` 原文显示：已提交版本是 `"signingConfigs": [],`，工作区新增了 `keyPassword` / `storePassword` 两行（`build-profile.json5:25`、`:29`），以及三处 `C:\Users\USER220350\...` 绝对路径。
- 当前值形如 `"keyPassword": "0000001BE4C14F6B779597AD50501370547D1268969E677F58B00C4B82CF5A112E3013C41F52D7552D5F3D"` —— 这是 DevEco 自动签名写入的「加密存储形态」口令，不是可直接使用的明文口令（真正的 `.p12` 本体在仓库外，未入库）。**但**：它是机器绑定材料的一部分，一旦随文件提交，等于把「本机签名配置」公开，任何能拿到同 bundleName 发布权限的人都可能尝试复用它签包；同时它会把其他开发者的构建绑定到一台并不存在的机器路径上。
- 已提交历史里没有泄漏：`git log --oneline` 仅 1 个提交（`1784938`），该提交内 `signingConfigs` 为空。

**现状**：现在只是「未提交的脏工作区」，泄漏尚未发生；但 `.gitignore` 未覆盖 `build-profile.json5`，一次 `git add -A` 就会把它带进公开仓库（`origin https://github.com/wenbin-wb/rustdesk-ohos.git` 为公开仓库）。
**影响**：公开仓库出现签名口令字段 + 开发者账号路径 → 供应链/账号安全风险；审核侧本身不查这个，但开源仓库是任何人可检的。
**建议**：
1. 立即把 `build-profile.json5` 的 `signingConfigs` 恢复为 `[]`（提交版本原样），并在 `.gitignore` 增加 `build-profile.json5`（或改为 `build-profile.local.json5` + 模板 `build-profile.example.json5` 双文件方案）。
2. 口令放环境变量（DevEco 支持从环境读取前先确认，【需核实】具体变量名）/ CI secret；脚本侧用 `build_bridge.ps1` 之类入口注入。
3. 本轮无需清洗 git 历史（该内容从未提交）；**一旦误提交就必须清洗**（filter-repo/BFG）。
**工作量**：S

---

### C-03 发布 HAP 不含 native 核心库，装包即不可用

**证据【本地可验证】**
- `entry/build/default/outputs/default/entry-default-signed.hap`（1,412,930 字节）完整条目清单（`Total 18`）：`ets/modules.abc`、`ets/sourceMaps.map`、`module.json`、`pack.info`、`pkgContextInfo.json`、`resources.index`、`resources/base/media/*`、`.pages.info` —— **无 `libs/` 目录、无 `librustdesk_ohos.so`**。
- 同包 `pkgContextInfo.json`：`"librustdesk_ohos.so": {"isSO": true, "entryPath": "index", ...}` → 绑定层按该 SO 注册，实际文件不存在。
- `.gitignore:19`：`entry/libs/`（注释解释为本地编译产物）；本机核对 `Test-Path entry/libs` → `False`。
- `entry/build-profile.json5` 声明 `"abiFilters": ["arm64-v8a"]`，即期望有一个 arm64 的 native 库进包，但构建时未执行 `build_bridge.ps1`。

**现状**：当前 signed HAP 是「只有 ArkTS 壳、没有 Rust 核心」的包；`RustDeskBridge` 在 native 模块加载失败时把错误吞进日志（`entry/src/main/ets/components/RemoteTab.ets:110` 注释提到该失败曾表现为 crash）。
**影响（审核员视角）**：远程连接、文件传输、剪贴板全部不可用；审核必然判定「功能无法使用/应用崩溃」。
**建议**：发布构建流水线固定为 `setup_ohos_toolchain.ps1` → `build_libsodium_ohos.ps1` → `build_bridge.ps1` → `hvigorw assembleHap`，并在 CI 增加产物断言（HAP 内必须存在 `libs/arm64-v8a/librustdesk_ohos.so` 且 `unzip -l | grep .so` 非空）。
**工作量**：M（脚本已有，主要是流水线化 + 断言）

---

### C-04 无隐私政策、无首次启动同意、无第三方数据清单（远程类应用的硬门槛）

**证据【本地可验证】**
- 全量检索 `entry/src/main` 命中 `privacy`/`agreement`/`同意`/`用户协议` 仅 6 处，全部与「隐私模式显示选项」有关：`entry/src/main/ets/pages/RemoteSessionPage.ets:125`、`:2068`，`entry/src/main/resources/base/element/string.json:243`（`option_privacy_mode` = 隐私模式）。
- 仓库文档层同样为零：对 `*.md`、`*.json5` 检索 `隐私|privacy|用户协议|同意`，只命中 `FEATURE_PARITY.md:76` 的 `| Privacy mode | 完成 |`。
- HAP 条目清单中无任何隐私/协议资源（18 个条目见 C-03）。
- 首次启动路径：`entry/src/main/ets/entryability/EntryAbility.ets:33-46`（`onCreate` 直接 `startCore()` → `ConfigManager.init` → 剪贴板桥 `init`），没有「同意前不初始化/不采集」的分支；index 页 `entry/src/main/ets/pages/Index.ets` 也无同意门禁。
- 实际外发与本地处理的数据点（隐私政策必须逐条覆盖）：
  - 公共 rendezvous：`core/libs/hbb_common/src/config.rs:117` `RENDEZVOUS_SERVERS = ["rs-ny.rustdesk.com"]`（第三方基础设施）。
  - 账号 API：由用户/配置提供，无内置默认（`entry/src/main/ets/platform/AccountService.ets:611-623` 依次取 override → 本地选项 → 配置），调用 `/api/login`、`/api/ab/personal`、`/api/ab/peers`（`AccountService.ets:97`、`:103`、`:110`）。
  - 本地持久化：设备 ID（`ConfigStorage.ets:248` `my_id`）、账号 `user_name/user_email/user_token/user_avatar`（`:275-279`）、最近设备列表（`:318`）、对端密码（`:367` `peer_pwd_<id>` 明文）。
  - 剪贴板双向同步：`entry/src/main/ets/platform/ClipboardSync.ets`（读本机剪贴板并推送对端、把对端内容写入本机剪贴板）。
  - 屏幕内容：远端画面解码上屏 `entry/src/main/ets/components/VideoSurface.ets`。
  - 日志落盘：`core/src/flutter_ffi.rs:89-92` 在 ohos 上 `init_log(false, "flutter_ffi")`，级别 `debug`（`core/libs/hbb_common/src/lib.rs:455` `Logger::try_with_env_or_str("debug,...")`，`log_to_file`）。`core/src/client.rs:3480` 有 `log::debug!("remember password of {}", self.id)` 这类带对端 ID 的日志点。

**现状**：应用在首次运行时就初始化核心、生成设备 ID、连接公共服务器，且无任何告知与同意环节；无隐私政策文本/URL，无第三方 SDK 清单，无个人信息收集清单，无账号注销说明。
**影响（审核员视角）**：HarmonyOS 生态对「先同意后收集」是明确要求方向（【需核实】具体条款号与表单字段，请以 AGC 应用信息页的隐私政策/权限说明要求为准）；本应用属于「会处理屏幕内容 + 剪贴板 + 设备标识 + 可选账号」的高敏感类型，缺隐私政策几乎等于必驳。用户视角：无法知道自己的屏幕/剪贴板/设备 ID 会流向哪里。
**建议**（具体动作）：
1. 写正式《隐私政策》（中英双语），必须覆盖：远程画面与剪贴板属敏感数据；设备 ID 与一次性密码；账号 API 与地址簿；公共 `rs-ny.rustdesk.com` 中继（第三方，跨境/基础设施说明）；本地日志文件位置与保留期；对端密码本地存储；不采集/不上报的可观测范围；用户权利（删除最近设备、清空密码、退出登录）与联系方式。
2. 首启同意门禁：`EntryAbility.onCreate` 在同意前**不得** `initCore`/生成 ID/联网；改为同意后初始化（或惰性初始化），并提供「不同意则仅浏览/退出」路径。
3. 在设置页固化入口：隐私政策、用户协议、开源许可、权限说明（含 `READ_PASTEBOARD` 的用途）。
4. AGC 应用信息里填写隐私政策 URL（托管在 https 站点）。
**工作量**：L（政策文本 + 代码门禁 + 文案覆盖）

---

## P1 — 上架前必须修复

### C-05 `READ_PASTEBOARD` 是受限（system_basic）权限：debug 靠 ACL 放行，release 无 ACL 且代码无运行时申请

**证据【本地可验证】**
- `entry/src/main/module.json5:64-73` 声明 `ohos.permission.READ_PASTEBOARD`（`reason` 复用 `$string:entry_desc`，`usedScene.when: inuse`）。
- SDK 权威定义 `D:\OpenHarmony\Sdk\26.0.0\toolchains\lib\PermissionDefinitions.json:5651-5658`：`"name": "ohos.permission.READ_PASTEBOARD"`, `"grantMode": "user_grant"`, **`"availableLevel": "system_basic"`**, `"since": 11`, `"provisionEnable": true`。
- debug profile 的 ACL 放行只在 debug profile 内：p7b 内 `"acls": {"allowed-acls": ["ohos.permission.READ_PASTEBOARD"]}`。
- 代码中**没有**任何运行时申请：对 `entry/src/main` 检索 `requestPermissionsFromUser|abilityAccessCtrl|checkAccessToken|verifyAccessToken` → `No matches found`。
- 调用点：`entry/src/main/ets/platform/ClipboardBridge.ets:6`（`import { pasteboard } from '@kit.BasicServicesKit'`）、`ClipboardSync.ets:75`（读失败只 `hilog.warn`）；SDK 声明该 API 需要 `@permission ohos.permission.READ_PASTEBOARD`（`D:\OpenHarmony\Sdk\26.0.0\ets\api\@ohos.pasteboard.d.ts:1267` 等）。

**现状**：普通应用（`apl normal`）在 release 包中不会自动获得 system_basic 权限；需要在 AGC 侧申请受限权限 ACL（`provisionEnable: true` 说明可申请），并在代码里用 `abilityAccessCtrl.requestPermissionsFromUser` 申请 user_grant。两者当前都缺。
**影响**：release 包剪贴板同步静默失效；审核员还会看到「声明了受限权限但功能没生效/未申请」的不一致。
**建议**：① AGC 受限权限申请（写清远程剪贴板场景）；② `ClipboardSync.start()` 前调用 `requestPermissionsFromUser(['ohos.permission.READ_PASTEBOARD'])`，拒绝时降级并提示；③ 若申请不下来，则移除该权限、关闭读剪贴板功能（只保留「发送剪贴板按键」这类不需读权限的能力）。
**工作量**：M

### C-06 `KEEP_BACKGROUND_RUNNING` 已声明但完全未使用，且缺 `backgroundModes`

**证据【本地可验证】**
- `entry/src/main/module.json5:54-63` 声明 `KEEP_BACKGROUND_RUNNING`。
- 对 `entry/src/main`（含 `*.ets` 与 `module.json5`）检索 `backgroundTaskManager|ContinuousTask|backgroundModes` → **命中数 0**（既无 API 调用，也无 `backgroundModes` 配置）；`module.json5` 全文（76 行）无 `backgroundModes` 键。
- SDK：`backgroundModes` 是 ability 级配置键（`D:\OpenHarmony\Sdk\26.0.0\toolchains\configcheck\configSchema_rich.json:1402`，取值如 `dataTransfer`/`audioPlayback` 见 `:1818-1821`）；该权限的消费方 `backgroundTaskManager.startBackgroundRunning` 才带 `@permission ohos.permission.KEEP_BACKGROUND_RUNNING`（`D:\OpenHarmony\Sdk\26.0.0\ets\api\@ohos.resourceschedule.backgroundTaskManager.d.ts:175`、`:191`）。
- 权限定义 `PermissionDefinitions.json:902-905`：`grantMode system_grant`、`availableLevel normal`。

**现状**：声明了长时任务权限，但既没有 `backgroundModes` 声明，也从未调用 `startBackgroundRunning` → 该权限在本包里是纯静态声明。
**影响**：审核员按「最小必要」逐条核对权限用途时会判定**多申请权限**（这是 HarmonyOS 类目审核常见驳回点【需核实：具体判定话术】）；用户视角看到「后台运行」权限但应用并不后台保活。
**建议**：二选一，不要含糊：
- 若要「被控端/会话跨前后台保活」：补 `backgroundModes: ["dataTransfer"]`（该值需与场景匹配【需核实】），在会话开始/结束对应 `startBackgroundRunning`/`stopBackgroundRunning`，并在隐私政策与权限说明里写清；
- 若不做保活：**删除**该权限声明。
**工作量**：S（删除）/ M（真正实现保活）

### C-07 权限 `reason` 复用了应用描述，`usedScene` 与实际场景不符

**证据【本地可验证】**
- `entry/src/main/module.json5:56`、`:66` 两处 `reason` 都是 `$string:entry_desc`；该字符串值为「RD远控：兼容 RustDesk 的鸿蒙远程桌面」（`entry/src/main/resources/base/element/string.json:3`）—— 这是**应用描述**，不是权限用途说明。
- `usedScene.when: "inuse"`（`:61`、`:71`）对「后台运行」类权限在语义上不成立。
- HAP 内编译后的 `module.json` 复现同构：`"reason":"$string:entry_desc","reasonId":16777321` 同时挂在两个权限上。
- `en_US` 侧同样存在（`entry/src/main/resources/en_US/element/string.json` 有 `entry_desc`）。

**现状**：审核员在权限申请弹窗看到的理由是「这是一个兼容 RustDesk 的远程桌面应用」，不解释为什么要读剪贴板/后台运行。
**影响**：理由不充分 → 权限申请被驳回或要求补充；用户侧弹窗文案无意义。
**建议**：新增 `permission_reason_pasteboard` / `permission_reason_background` 两条中英文案（「用于与远程设备双向同步剪贴板文本，仅在远程会话期间」/「用于远程会话在切到后台后保持连接」），分别挂到对应权限；`usedScene` 按真实场景填（后台保活用 `when: always` 或按场景匹配【需核实】）。
**工作量**：S

### C-08 应用图标与上游 RustDesk 图标字节级相同（商标/素材版权风险）

**证据【本地可验证】**
- `Get-FileHash ... -Algorithm SHA256`：
  - `AppScope/resources/base/media/app_icon.png` → `9DC3EA42B25890C70A1B31D37E89C39A02A4F2BBC1A7D80CBBF6859A40BB4973`
  - `entry/src/main/resources/base/media/icon.png` → 同哈希
  - `core/res/icon.png`（**上游 RustDesk 仓库资源**）→ 同哈希
- 三者同一文件（1024×1024 RGBA，40256 字节，`Pillow` 读取 `im.size` 均为 `(1024, 1024)`）。
- `NOTICE.md:42-45` 已经明确「“RustDesk” 是 RustDesk 项目的名称/商标，不在 AGPL-3.0 的授权范围内」，产品名为 RD远控；但图标本身仍取自上游。

**现状**：应用图标 = RustDesk 官方图标；应用名 `RD远控`，UI 文案里也出现 `RustDesk`（`entry/src/main/resources/base/element/string.json` 的 `session_qr_hint`：「在另一台设备的 RD远控 或 RustDesk 中扫描此二维码」）。
**影响**：AGPL 只授权代码，不授权商标/品牌素材；商店侧存在「冒用他人品牌/图标与既有应用近似」的驳回与投诉风险【需核实：华为对图标近似的判定口径】。用户可能误认为是 RustDesk 官方鸿蒙版。
**建议**：① 设计自有图标（1024×1024 PNG，另配分层前景/背景）并替换三处同源文件；② 保留「兼容 RustDesk 协议」的事实性表述，但应用名/图标/商店文案避免使用 RustDesk 品牌视觉；③ 商店描述首行写「非官方项目，与 RustDesk 团队无关」。
**工作量**：M（设计 + 替换 + 文案核对）

### C-09 发布包携带 `ets/sourceMaps.map`（源码结构与符号泄漏）

**证据【本地可验证】**
- HAP 条目 `ets/sourceMaps.map`，大小 **352,940 字节**（包内第二大文件），内容为 Source Map v3 JSON，`sources` 列出内部路径 `entry/src/main/ets/common/BookNames.ets` 等，`count of ets/ occurrences: 56`。未包含 `sourcesContent`（无源码正文），但含完整文件清单与行列映射。
- HAP 同时含 `ets/modules.abc`（881,448 字节）。
- `entry/build-profile.json5` 未配置任何 `arkOptions` 混淆/裁剪开关（仅 `integratedHsp`、`abiFilters`），`build-profile.json5:42-46` 的 `buildOption` 只有 `strictMode`。

**现状**：debug 构建产物把 source map 打进了 HAP。release 构建默认通常会去掉，但当前配置没有任何显式保证。
**影响**：包体 +340KB；内部文件名/结构/符号对逆向友好；审核侧一般不问，但属发布净化项。
**建议**：release 打包后断言 HAP 内不含 `ets/sourceMaps.map`（`unzip -l` 检查），必要时在 `buildOption.arkOptions` 显式关闭 sourceMap 生成【需核实：字段名，以 SDK `configSchema` 为准】；同时评估开启 ArkTS 混淆。
**工作量**：S

### C-10 构建 SDK 为 **Beta** 版本（API 26 / HarmonyOS 7.0.0-B2），正式上架需换 Release SDK

**证据【本地可验证】**
- HAP `module.json`：`"apiReleaseType":"Beta2"`、`"compileSdkVersion":"26.0.0.32"`、`"minAPIVersion":260000026`、`"targetAPIVersion":260000026`。
- 本机 SDK 元数据 `D:\OpenHarmony\Sdk\26.0.0\ets\oh-uni-package.json`：`"apiVersion": "26"`、`"platformVersion": "26.0.0"`、`"releaseType": "Beta"`、`"version": "26.0.0.38"`。
- 本机系统镜像目录：`C:\Users\USER220350\AppData\Local\Huawei\Sdk\system-image\HarmonyOS-7.0.0-B2`（另有 `HarmonyOS-6.1.1`）；IDE 目录 `DevEcoStudio26.0`。
- `build-profile.json5:39-41`：`compatibleSdkVersion`/`targetSdkVersion` 均为 `26.0.0`。

**现状**：工程基线是 Beta 工具链与 Beta API 级别。
**影响**：正式发布通常要求对已发布版本（Release SDK）构建，Beta SDK 构建包一般只用于 Beta 测试通道；若商店拒绝受理 `apiReleaseType=Beta` 的包，则整个发布链路要重定基线【需核实：AppGallery 对 Beta SDK 构建包的具体受理规则，官方入口见文首】。另一面：`targetSdkVersion 26.0.0` 意味着只面向 HarmonyOS 7 设备，装不上的老设备用户会被过滤（需在商店文案写清最低系统版本）。
**建议**：① 发布前切到 Release SDK（另装 `26.0.0` Release 或最新已发布的 Release 版本）重编，核对 HAP `apiReleaseType` 不再是 Beta；② 若产品确要抢跑 Beta 通道，走 AppGallery 的 Beta 测试流程而非正式发布；③ 在商店信息里声明最低系统版本。
**工作量**：M

### C-11 AGPL-3.0 与第三方许可的分发义务未落到「安装包 / 应用内」

**证据【本地可验证】**
- 仓库侧是齐的：`LICENCE`（35,184 字节，AGPL 全文）、`NOTICE.md`（上游来源、修改清单、第三方组件表、商标声明）、`README.md` 明示「非官方项目」；源码统一带 `SPDX-License-Identifier: AGPL-3.0` 头（如 `entry/src/main/ets/common/BookNames.ets:4`）。配公开仓库 `https://github.com/wenbin-wb/rustdesk-ohos`。
- **但安装包里没有**：HAP 18 个条目中无 `LICENCE`、无 `NOTICE`、无任何许可文本；应用内也没有「开源许可 / 关于本应用 / 源码获取」页面——对 `entry/src/main/ets` 检索 `LICENCE|license|开源|AGPL`，命中全部是文件头注释（如 `BookNames.ets:4`），**无 UI 页面**。设置页只有 `settings_core_version`/`settings_bridge_version`/`settings_arch`/`settings_build`（`entry/src/main/resources/base/element/string.json` 中 `settings_system` 分组），无许可入口。

**现状**：源码与声明在上游仓库里合规，但用户拿到的是 HAP，包里读不到许可与修改声明。
**影响**：AGPL-3.0 §6（对应源码提供）与 §13（网络交互用户可获取源码）的落地证据不在分发物内；MIT 类组件（`core/libs/enigo`、`core/libs/nix`、`core/libs/rdev` 等，见 `NOTICE.md:35-37`）要求分发时保留版权与许可声明，HAP 内同样没有。商店审核对「开源许可页」的口径【需核实】，但这类缺失在合规审计中是明确缺陷。
**建议**：① 新增「关于 / 开源许可」页，展示：产品与版本、AGPL-3.0 摘要、上游 RustDesk 链接与 commit/版本、修改说明、完整第三方许可清单、**源码获取地址**（GitHub 仓库 URL + AppGallery 版本对应 tag）、完整许可全文入口；② 把 `LICENCE`+`NOTICE.md` 作为 rawfile 打进 HAP（`entry/src/main/resources/rawfile/`）并在页面内可读；③ 为每个发布版本打 git tag，保证「对应源码」可精确对应。
**工作量**：M

### C-12 敏感数据明文落地：对端密码、账号 token；debug 级日志落盘含对端 ID

**证据【本地可验证】**
- `entry/src/main/ets/platform/ConfigStorage.ets:360-372` `savePeerPassword` → `await this.pref.put('peer_pwd_' + cleanId, pwd)`（明文写入 preferences，无加密）；`:351-358` 读取同键。
- `ConfigStorage.ets:275-279` 存 `user_token`、`user_email`、`user_name`、`user_avatar` 明文。
- `ConfigStorage.ets:203-208` 存自定义服务器/公钥等。
- 日志：`core/src/flutter_ffi.rs:89-92`（ohos 分支 `hbb_common::init_log(false, "flutter_ffi")`）+ `core/libs/hbb_common/src/lib.rs:446-457`（`Config::log_path()` 下 `log_to_file`，默认过滤级别 `debug`，`Criterion::AgeOrSize(Age::Day, 16*1024*1024)`，保留 90 个文件，见 `:469-474`）；对端 ID 出现在日志里（`core/src/client.rs:3480` `log::debug!("remember password of {}", self.id)`）。
- ArkTS 侧日志用的是 `%{public}` 变体（如 `ClipboardSync.ets:75`），即系统日志对第三方可读；但检索未发现把剪贴板正文/密码正文写入 hilog 的点（`RemoteSessionPage.ets:1297` 仅记 cursor id）。

**现状**：远程设备密码无加密、无访问控制；release 包沿用 debug 级文件日志。
**影响**：设备被物理接触/备份导出时密码可读；日志文件里能还原「连接过谁」。隐私政策若不写「本地日志与密码存储」，属告知缺失；若写了而实际是明文，属安全缺陷。
**建议**：① 用 `@ohos.security.cryptoFramework` 或 HUKS 对 `peer_pwd_*` 与 `user_token` 做静态加密（或至少用 HUKS 派生密钥 + AES-GCM）；② release 构建把日志级别降到 `info`/`warn` 并缩短保留期，同时提供「清除日志」入口；③ 隐私政策明确写出日志内容、位置、保留期、用户可清除。
**工作量**：M

---

## P2 — 应该做

### C-13 无崩溃/异常可观测性，也无用户反馈渠道
**证据【本地可验证】**：对 `entry/src/main/ets` 检索 `faultLogger|hiAppEvent|crash|Crash` → 4 处全部是注释（`RustDeskBridge.ets:589`、`Index.ets:478`、`:491`、`RemoteTab.ets:110`），无任何 `@ohos.faultLogger` / `hiAppEvent` 接入；设置页无「反馈/联系」入口（`string.json` 的 `settings_system` 分组无此类文案）。
**现状**：崩溃只能靠用户口述；核心错误走 `hilog`（默认不落用户可见文件）与 Rust 文件日志（用户不可达）。
**影响**：审核对「最低可运维性」通常要求有故障日志说明或反馈渠道【需核实：是否属硬性必填项】；线上问题基本无法定位。
**建议**：① 至少做「设置 → 问题反馈」入口（复制诊断信息：版本、API 级别、设备型号、核心/桥接版本、最近 50 行日志摘要，用户确认后经邮件或粘贴板发出）；② 视情况接 `hiAppEvent` 崩溃/卡顿事件（本地写文件即可，无需上传）；③ 在隐私政策说明「不采集崩溃数据/或采集哪些」。
**工作量**：M

### C-14 商店素材与资质材料全缺
**证据【本地可验证】**：仓库内图片资源仅图标与 SVG（`Get-ChildItem -Recurse -Include *.png,*.jpg,*.jpeg,*.webp`，除 `core/libs/**` 上游资源外只有 `AppScope/resources/base/media/app_icon.png`、`entry/src/main/resources/base/media/icon.png`）；无 `screenshots/`、无应用描述文件、无隐私政策文件、无软著/资质材料目录；全部 `*.md` 检索 `上架|应用市场|AppGallery|审核` → **0 命中**。
**现状**：只有代码，没有任何「上架交付包」（截图、描述、不同尺寸图标、分级问卷答案、数据安全说明）。
**影响**：提审第一步就卡在应用信息填写；远程控制类目是否要软著/资质另见 C-15。
**建议**：准备 phone/tablet/2in1 三种形态截图各 3–5 张（会话页、设备列表、设置页）；写应用简介/详细描述（含「非官方、兼容协议、需搭配对端」）；准备 216×216/1024×1024 等商店图标规格【需核实：AGC 要求的具体尺寸】；准备隐私政策 URL、权限用途说明、数据安全自评。
**工作量**：M

### C-15 类目准入与资质（远程控制类）【需核实】
**证据【本地可验证】**：仓库无任何资质/类目材料（见 C-14 检索结果 0 命中）；业务形态为「远程控制他人设备」（被控侧自述见 UI 文案 `home_my_device_title` = 本机共享与受控、`home_one_time_password` 一次性密码，`entry/src/main/resources/base/element/string.json`）。
**现状/影响**：远程控制类应用在多数商店属敏感类目，常涉及企业开发者资质、软件著作权、类目准入说明，以及「是否被用于诈骗/远控木马」的安全审查。【需核实：华为对远程控制类目的具体准入条件、是否需软著与企业认证】本报告不做断言。
**建议**：提审前先按官方入口核对类目与资质清单；准备「合法用途说明 + 安全机制说明（连接需对端一次性密码/密码确认、本端可看到被控状态）」，并明确不做隐蔽远控（无隐藏图标、无静默安装、连接必须对方确认）。
**工作量**：L（含外部资质办理）

### C-16 图标体系单薄（仅一张 1024 位图）
**证据【本地可验证】**：`AppScope` 与 `entry` 共用同一 1024×1024 PNG（同哈希，见 C-08）；无分层图标（无前景/背景分层资源）、无多倍图/自适应资源；`app.json5:7-8` 只有 `icon: $media:app_icon`、`label: $string:app_name`。
**现状**：HarmonyOS NExT 的分层图标（前景+背景）与 2in1 桌面图标形态未覆盖。
**影响**：桌面/商店展示效果差，可能不符合商店图标规格【需核实：AGC 是否强制分层图标】。
**建议**：同时产出：① 自有品牌 1024×1024 主图标；② 分层前景 + 背景两张；③ 补 `startWindow` 启动图品牌化（当前 `startWindowIcon` = `$media:icon`，`module.json5:32`）。
**工作量**：S（有设计稿后）

### C-17 多语言与文案一致性
**证据【本地可验证】**：资源只有 `base`（中文）与 `en_US`（`entry/src/main/resources/en_US/element/string.json`，17,013 字节），**没有 `zh_CN` 限定目录**，即中文=base 默认；`AppScope/resources/base/element/string.json` 只有 `app_name`（中文）。
**现状**：中文用户与英文用户都能用，但商店双语listing、`entry_desc` 英文翻译里仍写 "compatible with RustDesk"（需与商标表述统一）。
**影响**：海外/多语言审核会看 listing 与 in-app 文案是否一致；`base` 放中文在某些区域会显示错语言。
**建议**：把中文迁到 `zh_CN`、`base` 用英文，或明确仅面向中文区并只上架对应区域；统一品牌表述（RD远控 vs RustDesk）。
**工作量**：S

### C-18 包体与 deviceTypes 分发策略
**证据【本地可验证】**：`app.json5`/`module.json5:17-21` 声明 phone/tablet/2in1；`deviceTypes` 三形态共用同一 `entry` 模块（`build-profile.json5:58-71` 只有一个 module/target）；当前 signed HAP 1.35MB（缺 .so），加入 `librustdesk_ohos.so` 后实际包体按任务背景约 17MB（**未在本会话验证**）。
**现状**：单包三形态、无按形态裁剪、`installationFree: false`（`module.json5:23`）。
**影响**：2in1/tablet 审核需要各自适配证据（C-21）；大包体影响下载转化。
**建议**：确认 2in1 是否真的适配（键鼠/窗口尺寸/多窗口），不适配就从 `deviceTypes` 移除；评估 `.so` 裁剪与资源精简；商店侧填写「应用大小」。
**工作量**：S

---

## P3 — 可选/建议

### C-19 `ScreenCaptureBridge` 为死代码，与「本机共享与受控」UI 不一致（功能完整性）
**证据【本地可验证】**：`entry/src/main/ets/platform/ScreenCaptureBridge.ets:18-38` 提供 `startCapture`，但 `AVScreenCaptureRecordConfig` 里 `fd: 0` 不可能成立（`:25`）；全量检索 `ScreenCaptureBridge|screenCapture|avScreenCapture` 的调用点只有 `EntryAbility.ets:31`、`:44`（构造）、`:163-164`（`isRunning`/`stopCapture`，即只停不启）。**`startCapture` 无任何调用方。**
**现状/影响**：UI 存在「本机共享与受控 / 一次性密码」叙事，但屏幕采集从未启动；若商店文案暗示「可被远程控制」，属功能与描述不符，审核有驳回风险【需核实】。
**建议**：要么补齐采集→编码→发送链路（并补 `AVScreenCapture` 相关权限与系统授权流程），要么从 UI 明确「本版本仅作为控制端」，商店文案同步收口。
**工作量**：L（补齐）/ S（收口文案）

### C-20 缺上架检查清单与发布流程文档
**证据【本地可验证】**：`*.md` 检索「上架/应用市场/AppGallery/审核」0 命中；`HANDOFF.md`、`DEVICE_TESTS.md`、`TESTING.md` 均为开发/测试视角。
**建议**：新建 `RELEASE_CHECKLIST.md`（签名、SDK 版本、包内断言、隐私门禁、权限清单复核、许可页、商店素材、版本号规则）；把 C-01/C-03/C-09 的产物断言写成脚本（复用 `check_bridge_surface.ps1` 模式）。
**工作量**：S

### C-21 2in1/tablet 适配证据不足【需核实】
**证据【本地可验证】**：`module.json5:17-21` 声明了 `tablet` 与 `2in1`；代码层有断点适配（`entry/src/main/ets/common/Breakpoint.ets`）与折叠/分栏迹象，但仓库文档无 2in1 实机结论（`DEVICE_TESTS.md` 需按设备核对）。
**建议**：2in1 上验证：键鼠右键/滚轮、窗口自由缩放、多窗口、光标反馈；不达标则先只上 phone/tablet。
**工作量**：M（真机）

### C-22 日志脱敏与可关闭性（打磨项）
**证据【本地可验证】**：ArkTS 日志统一 `%{public}`（如 `ClipboardSync.ets:75`、`RemoteSessionPage.ets:648` 记 session id），排查未发现明文剪贴板/密码进 hilog；Rust 侧 debug 级落盘见 C-12。
**建议**：release 下用 `%{private}` 或直接降级；加「诊断日志开关 + 一键清除」。
**工作量**：S

---

## 附录 A — 关键证据原文（可直接复核）

1. `git status --porcelain` → ` M build-profile.json5`（只有这一个改动）。
2. HAP 条目（`entry-default-signed.hap`，18 项，节选）：`ets/modules.abc 881448`、`ets/sourceMaps.map 352940`、`module.json 1833`、`pack.info 568`、`pkgContextInfo.json 294`、`resources.index 29002`、`resources/base/media/app_icon.png 45226`……**无 `libs/**`**。
3. HAP `module.json`（截取）：`"debug":true`、`"buildMode":"debug"`、`"apiReleaseType":"Beta2"`、`"compileSdkVersion":"26.0.0.32"`、`"targetAPIVersion":260000026`、`"requestPermissions":[{INTERNET},{GET_NETWORK_INFO},{KEEP_BACKGROUND_RUNNING, reason=$string:entry_desc, usedScene{abilities:[EntryAbility], when:inuse}},{READ_PASTEBOARD, 同构}]`。
4. HAP `pkgContextInfo.json` → `"librustdesk_ohos.so":{"isSO":true,"entryPath":"index",...}`。
5. `Get-Item entry/libs` → 不存在；`.gitignore:19` → `entry/libs/`。
6. 图标 SHA256 三处一致：`9DC3EA42B25890C70A1B31D37E89C39A02A4F2BBC1A7D80CBBF6859A40BB4973`（`AppScope/...app_icon.png`、`entry/...icon.png`、`core/res/icon.png`）。
7. SDK 权限定义（`D:\OpenHarmony\Sdk\26.0.0\toolchains\lib\PermissionDefinitions.json`）：
   - `:1698` INTERNET（`availableLevel: normal`）
   - `:872` GET_NETWORK_INFO（`availableLevel: normal`）
   - `:902-905` KEEP_BACKGROUND_RUNNING（`system_grant` / `normal`）
   - `:5651-5657` READ_PASTEBOARD（`user_grant` / **`system_basic`** / `since 11` / `provisionEnable: true`）
8. SDK 版本（`D:\OpenHarmony\Sdk\26.0.0\ets\oh-uni-package.json`）：`{"apiVersion":"26","platformVersion":"26.0.0","releaseType":"Beta","version":"26.0.0.38"}`。
9. debug profile（`C:\Users\USER220350\.ohos\config\default_rustdesk-ohos_….p7b` 内 JSON）：`type=debug`；`debug-info.device-ids` 仅 1 项；`acls.allowed-acls=["ohos.permission.READ_PASTEBOARD"]`；`app-feature=hos_normal_app`、`apl=normal`；有效期 1796179629→1827715629（365 天）。
10. 未连接真机：本会话 `hdc list targets` 不可执行（`CommandNotFoundException`），全部结论均为静态判断。
11. `web_search` 不可用：`Error: DeepSeek returned no web_search_tool_result blocks`；`web_fetch` 对 `developer.huawei.com` 返回 HTTP 200 但正文为 SPA 空壳（仅「文档中心」字样）。

## 附录 B — 必须向华为/AGC 核实的口径（勿当作已确认）

| 编号 | 待核实事项 | 官方入口 |
|---|---|---|
| R1 | Beta SDK / `apiReleaseType=Beta` 构建包能否提交正式发布 | <https://developer.huawei.com/consumer/cn/appgallery/> |
| R2 | 远程控制类目准入：是否需软著、企业认证、类目说明 | 同上（类目/资质页） |
| R3 | `READ_PASTEBOARD` 受限权限的 ACL 申请入口、材料与周期 | AGC「权限申请/受限权限」 |
| R4 | 长时任务 `backgroundModes` 取值与远程会话场景是否允许 | <https://developer.huawei.com/consumer/cn/doc/> |
| R5 | 商店图标规格（是否强制分层图标、尺寸矩阵） | AGC 应用信息页 |
| R6 | 崩溃可观测性/反馈渠道是否为硬性必填 | AGC 审核要求页 |
| R7 | release 构建是否受理 `debug:true`、sourceMap 是否禁止 | AGC 包体规范页 |

## 附录 C — 「离可提交审核」还差哪几个大项（执行顺序建议）

1. **签名与构建基线**（C-01/C-02/C-10）：release 证书 + release profile + Release SDK，`build-profile.json5` 去密回滚并 gitignore。
2. **可用包体**（C-03/C-09）：把 `.so` 真的打进去，release 构建去 sourceMap，产物断言进 CI。
3. **隐私合规**（C-04/C-12/C-13）：隐私政策 + 首启同意门禁 + 密码/token 加密 + 日志策略/反馈渠道。
4. **权限治理**（C-05/C-06/C-07）：READ_PASTEBOARD 走 ACL + 运行时申请，KEEP_BACKGROUND_RUNNING 要么真正用要么删，权限理由文案重写。
5. **品牌与许可**（C-08/C-11）：自有图标 + 应用内开源许可页 + 许可文本入包 + 版本 tag。
6. **商店交付物**（C-14/C-15/C-16/C-17）：截图、描述、图标规格、类目资质、双语 listing。
7. **收口**（C-18/C-19/C-20/C-21）：deviceTypes 与功能叙事一致（含 2in1 适配或移除）、发布检查清单。

> 说明：本报告仅新增 `D:\Users\USER220350\DevecostudioProjects\rustdesk-ohos\.findings\compliance.md`，未修改仓库任何源文件，未执行任何 git 提交操作。
