# RD远控 · 上架就绪度评估与收尾路线图

> 评估日期：2026-12-02 ｜ 基线：`1784938`（唯一提交 + 工作区 1 处未提交改动）
> 结论口径：**能否作为「可正式上架的完成品」交付**（不是「能不能编译」）
> 明细与证据见 [`readiness/`](readiness/)：6 份独立审计（合规 / 功能 / 原生 / ArkTS / 发布 / UX），共约 220 KB、2,100 行、170+ 条带 `文件:行号` 证据的发现。

> **基线更新（2026-12-02 15:50）**：远端 `main` 已前进到 `ac077d3`，比本地基线多 4 个提交（`db2d55a` 服务器名文案、`cfaad53` 保存后标题不刷新、`bafe83a` 捏合、`ac077d3` DEVICE_TESTS）。
> 已按最新 `main` 复核受影响项：
> - **已修复**：捏合"逐事件写 `@State` 整页重建"——`zoomPreview` 下移到 `VideoSurface` 自己的 `@State`，页面侧改用普通字段 `zoomLivePercent` + `ZOOM_COMMIT_MS=150` 延迟提交（见 §4.2 对应行）。
> - **依然成立**（复核过）：文件传输缺 `sessionStart`、缩放模式触摸映射、全屏不复原、`panic=abort`、`signingConfigs:[]` 空转、`CONTENT_TOP_INSET=136`、平板 `HdsTabs` 侧栏。
> 各 issue 的行号已有一条"按 `ac077d3` 更新"的评论；其余 issue 以函数名/符号为准（`Index.ets` / `RemoteSessionPage.ets` 因上述提交整体位移约 13–50 行）。

---

## 0. 一句话结论

**技术底座好于同类移植，但离「能上架」还差一整套"出厂工序"，且当前仓库产出的包装到设备上不能用。**

- **代码质量**高于同类第三方移植：`native/src` 2,390 行里 **0 个** `unwrap`/`expect`/`panic!`，8 个 `unsafe` 块**每块都有前置校验**，surface buffer 的失败路径**全部归还**，桥接三层 **107 = 107 = 107** 实测一致，`blit.rs` 10 个单测用独立参考实现逐像素比对。这些是真实投入，不是文档吹的。
- **但「产包」这一环是断的**：当前的 `entry-default-signed.hap` 只有 1.35 MB、**包内没有任何 `.so`**（解包 18 个条目，无 `libs/`），而构建照样报 `BUILD SUCCESSFUL`。装上后 `import 'librustdesk_ohos.so'` 必然 dlopen 失败 —— **远程连接、文件传输、剪贴板全废**。
- **而且本机现在也造不出这个 `.so`**：`cargo`/`rustup`、`C:\ohos-ndk`、`C:\ohos-libs`、mingw、openssl prelude、vcpkg root **六项前置全部不存在**，本会话 shell 是 **Windows PowerShell 5.1**，而所有构建脚本都以 `& pwsh -File …` 形式互相调用（`pwsh` = PowerShell 7，未安装）。
- **功能层还有一个"少一行代码"级的硬伤**：文件传输是唯一写了 UI 的"另开会话"功能，页面只调 `addFileTransferSession` 而**从不调 `sessionStart`**（`FileTransferPage.ets:194` 对照 `RemoteSessionPage.ets:637`），核心因此不会 spawn `io_loop` → **页面永远停在"正在读取远端目录…"，9 个桥接 API 一个都走不到**。也就是说：现在的文件传输不是"没验证过"，是**确定不可用**。

### 三档目标与当前距离

| 档位 | 定义 | 还差什么 | 预计 |
|---|---|---|---|
| **A. 可演示**（装上就能连） | 真机连接、画面/输入/剪贴板可用 | 恢复工具链 + `build_bridge.ps1` + `verify_hap.ps1` 断言 | **1–2 天**（环境为主） |
| **B. 可内测**（小范围真实用户） | A + 核心缺陷修复 + 真机回归清单清零 | §2 的 B-09~B-13、§3 文件传输验证、真机回归 3 轮 | **+2–3 周** |
| **C. 可上架**（AppGallery） | B + 商店硬门槛（签名/隐私/权限/图标/许可/素材） | §2 的 B-01~B-08、§9 路线图 Phase 1–4 | **+3–6 周**（含证书审批等待） |

**总计：以 1 人全职计，约 4–6 周可到「可上架」；若证书/资质审批不顺，日历时间 6–8 周。**

---

## 1. 评估方法与边界（先说清楚"这份报告凭什么"）

| 项 | 事实 |
|---|---|
| 方式 | 6 路并行静态审计（合规/功能/原生/ArkTS/发布/UX）+ 本机实测脚本与产物解包 |
| 证据分级 | **【本地可验证】** 源码行号、产物二进制、脚本输出 ｜ **【需真机】** 视觉/动效/设备行为 ｜ **【需核实】** 华为商店政策口径 |
| **无真机** | `hdc` 不在 PATH，`hdc list targets` 为空 → **本报告没有任何"真机验证通过"的新结论**，历史真机结论一律标注来源为 `HANDOFF.md` |
| **无原生工具链** | 见 §0；`check_bridge_surface.ps1` 能跑（**107=107=107** 实测通过），`rust_ohos_build.ps1 -Check` 失败（`CommandNotFoundException: cargo.exe`） |
| 政策口径 | 本会话 `web_search` 不可用、华为文档中心为 SPA 抓不到正文 → 凡华为审核条款一律标 **【需核实】**，不给条款编号，只给官方入口 |

---

## 2. 上架硬门槛：8 项阻塞（B-01 ~ B-08）

> 这 8 项**不修完就不能提交审核**，其中 B-01/B-02 是"提交即被拒"，B-03 是"你无法证明你提交的是什么"。

| ID | 问题 | 关键证据 | 为什么阻塞 | 修法 | 工作量 |
|---|---|---|---|---|---|
| **B-01** | **发布包内没有 Rust 核心库**，且打包链路对原生库**零校验** | 解包 signed HAP：18 entries、无 `libs/`、无 `.so`（`readiness/release.md` §P0-1）；`build.log:608-613` `ProcessLibs 7ms`、`:1247` `BUILD SUCCESSFUL`；`.gitignore:19` 忽略 `entry/libs/` | 审核员装机即"应用无法使用/崩溃"；你自己也无法判断交付物是否可用 | ① 发布链固定 5 步（`setup → libsodium → build_bridge → assembleHap → verify`）② 新增 `verify_hap.ps1` 解包断言：`libs/arm64-v8a/librustdesk_ohos.so` + `libc++_shared.so` 存在、release 包无 `sourceMaps.map`、`pack.info` 版本 == `app.json5`、输出 sha256 ③ 把"无 .so/无签名"从 WARN 改 `throw` | **S**（脚本）+ CI |
| **B-02** | **只有 debug 签名与 debug 构建**，profile 绑定**单台 UDID** | `build-profile.json5:18-32` `keyAlias:"debugKey"`；`.p7b` 内 `"type":"debug"`、`device-ids:["19ACE…"]`；HAP 的 `module.json` 仍带 `"debug":true`、`"buildMode":"debug"`、`"apiReleaseType":"Beta2"`（`readiness/compliance.md` C-01） | AppGallery 不接受 debug 证书；该包连换一台设备都装不上 | ① AGC 申请**发布证书 + 发布 profile**（`apl normal`）② `signingConfigs` 增 `release` 条目 ③ 发布固定 `-p buildMode=release` ④ `verify_hap.ps1` 断言 profile `type != debug`、包内 `debug:false` ⑤ 顺带把 SDK 从 **Beta2 固定到 Release 基线** | **M**（代码 S，组织审批占大头） |
| **B-03** | **构建不可复现**：脚本单机绝对路径 + 版本不锁 + 无 CI + 本机环境残缺 | `.cargo/config.toml:30,34,56`、`rust_ohos_build.ps1:22-61`、`build_bridge.ps1:35`、`setup_ohos_toolchain.ps1:32,45,160`（ohos-openssl 取 `refs/heads/main`）、`hvigorw.bat:26-32`（`readiness/release.md` §P0-3） | 换人/换机/上云都造不出同一个 `.so`；浮动分支 + 无 sha256 让供应链可被替换 | ① 路径参数化（`RUSTFLAGS`/CI 生成临时 config 替代文件内绝对路径）② 建 `versions.json` + 下载 sha256 校验 ③ `cargo build --locked` ④ `doctor.ps1` 环境自检（pwsh7/node≥22/6 条路径/cargo target/llvm-readelf）⑤ 自托管 Windows runner（见 `readiness/release.md` §5） | **L** |
| **B-04** | **无隐私政策 / 无首启同意 / 无第三方数据清单** | 全仓 `privacy|agreement|同意` 仅命中"隐私模式"显示项；`EntryAbility.ets:33-46` 首启直接建 ID、联网（`readiness/compliance.md` C-04） | 远程桌面处理**屏幕内容、剪贴板、设备 ID、账号**，属审核硬门槛；首启即联网采集而无同意门禁是典型驳回理由 | ① 应用内隐私政策页 + 用户协议 ② 首启同意弹窗（拒绝则不初始化核心/不联网）③ 第三方清单：RustDesk 公共 rendezvous（`rs-ny.rustdesk.com`）、账号 API、日志落盘 ④ 商店侧填隐私声明 | **M** |
| **B-05** | **凭据明文落盘 + 账号 API 默认走 HTTP** | `ConfigStorage.ets:351-382`（`peer_pwd_<id>`）、`:262-280`（`user_token`，明文 preferences）；`AccountService.ets:628-629` 无 scheme 时补 `http://`（`readiness/arkts.md` P1-4） | 设备被 root / `hdc file recv` 即可读出全部对端密码与 token；HTTP 登录等于明文传账号口令（可被同网段 MITM） | ① 迁移到 `@ohos.security.asset`（或 HUKS 派生密钥 + AES-GCM 加密后存 preferences），旧明文键读一次→加密重写→删除 ② 账号 API 默认 `https`，明文 HTTP 需显式确认 + 界面警示 ③ 剪贴板/密码不进日志（现已基本满足，需加断言） | **M** |
| **B-06** | **权限治理**：`READ_PASTEBOARD` 是受限权限、`KEEP_BACKGROUND_RUNNING` 声明空转、reason 文案复用 | SDK `PermissionDefinitions.json`：`READ_PASTEBOARD` 为 **system_basic/user_grant**（需 ACL + 运行时申请）；`module.json5:55` 声明 `KEEP_BACKGROUND_RUNNING` 但全仓 `backgroundTaskManager/ContinuousTask` **0 命中**；`:56,66` reason 都是 `$string:entry_desc` | ① 只声明不使用 = 过度申请，审核侧直接扣分 ② release 下 ACL 缺失 → 安装/校验失败 ③ 泛化 reason 文案不符"权限用途与文案相符"要求 | ① 要么实现 `startBackgroundRunning`（这才是远程桌面的正确姿势，见 B-12），要么先删权限 ② `READ_PASTEBOARD` 运行时申请 + 失败降级（禁用剪贴板同步而非崩溃）③ 两条 reason 各写专用文案 | **M** |
| **B-07** | **应用图标就是上游 RustDesk 的图标**；应用内**无开源许可页** | `AppScope/.../app_icon.png` 与 `core/res/icon.png` SHA256 **完全相同**（`9DC3EA42…4973`，本会话实测）；HAP 内无许可文本、应用内无许可入口（`readiness/compliance.md` P1） | ① 图标是上游商标资产，产品却自称 **RD远控**（AGPL 只授权代码、不授权商标）→ 审核可能判"冒用/仿冒"② AGPL-3.0 分发义务未在应用内落地 | ① 设计**自有图标**（建议同时做分层图标）② 应用内"关于 → 开源许可"页：AGPL 全文入口、`NOTICE.md`、上游链接、源码地址 ③ 商店描述明确"非官方兼容客户端" | **S**（图标）+ **M**（许可页） |
| **B-08** | **签名口令与本机绝对路径已写进受版本控制文件**（当前未提交） | `git status` → ` M build-profile.json5`；diff 把 `signingConfigs: []` 换成含 `keyPassword`/`storePassword`/`C:\Users\…` 的条目；历史干净（仅 1 提交） | 一次 `git add -A` 就会把签名配置推进**公开仓库**；且该文件一旦入库，别人的构建会绑定到不存在的机器路径 | ① 立即恢复 `signingConfigs: []`，`.gitignore` 增加 `build-profile.json5`（或改 `*.local.json5` + `example` 模板双文件方案）② 口令走 CI secret/环境变量 ③ 本轮无需清历史（从未提交）；**若误提交必须 filter-repo 清洗** | **S** |

> **另外 5 条虽不单独"驳回"，但会让第一批用户直接给差评/卸载**：文件传输打不开（B-13）、缩放后点哪都不准（B-09）、进程级崩溃（B-10）、退会话可能卡死（B-11）、切后台即断且后台耗电（B-12）。见 §2.2。

### 2.2 完成品门槛（不修不算"完成品"）：

| ID | 问题 | 证据 | 用户可见后果 | 修法 | 工作量 |
|---|---|---|---|---|---|
| **B-09** | **缩放模式（1:1 / 自定义 / 捏合落点）下触摸映射差一个屏幕密度倍数（≈3×）** | ArkTS 在 **vp** 空间建模（`RemoteInput.ets:97-114`，`VideoSurface.ets:693/701` `px2vp`），渲染器在 **buffer px** 空间算（`surface.rs:618-635`）。FIT/FILL 因"比例型"自动约掉密度，**ORIGINAL/CUSTOM 不约掉** | 捏合到 200% 后，手指走 1 份指针走 3 份；越靠边越偏 —— 这正是 `HANDOFF.md` 声称"已修"的那一项，**其实只在 FIT/FILL 下成立** | ① `desktopScale()` 对 ORIGINAL/CUSTOM 乘 `1/density`（一次取好缓存），或全链路改物理像素建模、只在绘制/命中时 `px2vp` ② 抽 `common/DesktopGeometry.ets` 纯函数 + 单测（density=3 时 CUSTOM=100% 的 rect.w == display.width/3）③ 真机 5 分钟复核 | **M** |
| **B-10** | **`panic = 'abort'` + 热路径 18 处 `lock().unwrap()` → 任意锁中毒即整进程 abort** | `Cargo.toml` `[profile.release] panic='abort'`；`core/src/flutter.rs:1214,1248,1262,1528,1535,1682,1715…`（鸿蒙路径 18 处）；`native/src` 0 处 `catch_unwind`（`readiness/native.md` P0-1） | 不是"某个功能崩"，是**整个 App 瞬间消失、无栈可读**（HarmonyOS 侧只留 faultlog），且用户正在远程操作时对端会被卡住 | ① 先把 panic 源清掉：`lock().unwrap()` → `unwrap_or_else(|e| e.into_inner())`（渲染路径可接受中毒数据）② 注意：`panic=abort` 下补 `catch_unwind` **无效** ③ 若必须保留 abort，至少给 bridge 单独 unwind profile 并保证不在 FFI 边界 unwind | **M** |
| **B-11** | **渲染线程持锁调用无超时的图形栈 API，`detach()` 要抢同一把锁 → UI 可能永久阻塞（ANR）** | `surface.rs:480-557` `acquire` 在 `draw` 的 `TARGET` 锁内（`:394-427`）；`detach` `:249-255` 先 `stop()` 再等锁；触发路径 `VideoSurface.ets:96` → `RustDeskBridge.ets:683` | 退出会话/转屏时偶发白屏卡死，只能强杀 | ① `detach` 改 `try_lock` + 标记待销毁由渲染线程退出时处理 ② 缩短临界区：拿到窗口指针/借到 buffer 后立即放锁 ③ 一帧转换（数十毫秒）不要占着锁 | **M** |
| **B-12** | **切后台即被系统挂起/断流，且定时器在后台全速空转** | 全仓 `onPageHide/onPageShow/onBackground/onForeground` **0 命中**；会话页 20 ms + 200 ms 两个 `setInterval`（`RemoteSessionPage.ets:546-551`）、地址簿 500 ms/15 s（`AddressBookTab.ets:195-200`）、剪贴板 500 ms（`ClipboardSync.ets:80-82`）；`EntryAbility.ets` 只有 `onCreate/onWindowStageCreate/onDestroy` | ① 远程操作时切出去看一眼微信 → 回来会话掉了 ② 后台估算 **85+ 次/秒**同步 napi、每 500 ms 读剪贴板 → 耗电/发热/隐私合规风险 | ① 实现 `backgroundTaskManager.startBackgroundRunning`（`KEEP_BACKGROUND_RUNNING` 才有意义）② 页面 `onPageHide` 停/降频定时器、`onPageShow` 恢复 ③ 后台停剪贴板同步 ④ 真机验证"切后台 5 分钟会话仍存活" | **M**（与 B-06 合并做） |
| **B-13** | **文件传输整体打不开：会话只 `add` 不 `start`** | `FileTransferPage.ets:194` 只调 `addFileTransferSession`（import 列表 `:8-12` 无 `sessionStart`）；核心 `session_add` 只登记不启动（`core/src/flutter.rs:1339-1418`），只有 `session_start_ohos` 才 spawn `io_loop`（`:1588-1605`）；对照桌面会话 `RemoteSessionPage.ets:629,637` 是 add + start 两步 | 打开文件传输 → 永远"正在读取远端目录…"；无错误提示，用户误判"对端慢"；9 个桥接 API 全不可达 | `openSession()` 里 add 成功后立即 `sessionStart(sessionId, targetId)` 并检查返回值（**S，一行 + 错误分支**）；顺手补一条断言：add 成功后必须收到 `peer_info` | **S** |

---

## 3. 功能完成度（对标 RustDesk 移动端）

**结论：会话内 ≈95%（46 项里 44 项代码闭合），"另开会话"那一层基本空白；按原版功能面加权总体 ≈60%，但若按"用户最先点的两条（文件传输 / 有没有声音）"算只有 ≈25% —— 文件传输 0% 可用、音频 0%。而且相当一部分"已完成"从未上真机。**

| 层 | 代码闭合 | 完成度 | 一句话 |
|---|---|---|---|
| 会话内（桌面控制，46 项） | 44/46 | **≈95%** | 功能面基本齐；平移确定没有；本轮改动几乎全未真机回归 |
| 文件传输 | 界面骨架 + 链路断 5 处 | **界面 ~85%，可用 0%** | 见 3.3：**少一行 `sessionStart`，整体打不开** |
| 音频 | 0 | **0%** | ohos 上两个 `start_audio` 分支互斥，都不存在 |
| 终端 / TCP 隧道 / 相机 | 0 | **0%** | 桥接的 `sessionAddSync` 已支持类型标志，只差包装 + UI |
| 非会话能力（地址簿/主题/i18n/局域网） | 大部分 | **≈85%** | 缺语言切换、更新检查、地址簿共享 |

### 3.1 已具备

| 能力 | 状态 | 备注 |
|---|---|---|
| 视频上屏（硬件解码 H.264/H.265 → XComponent surface，CPU 直写） | 已完成（历史真机确认） | 解码器 `core/libs/scrap/src/common/ohos.rs`，渲染 `native/src/surface.rs` + `blit.rs` |
| 画面质量四档 + 自定义质量/帧率、编解码器选择、质量监视 | 已完成 | 质量监视文案硬编码英文（`RemoteSessionPage.ets:2391-2406`） |
| 缩放四模式（自适应/铺满/原始/自定义）、多显示器、分辨率切换 | 已完成 | **触摸映射在原始/自定义下错位**（B-09） |
| 触摸/滚动/长按右键/长按拖动/双指/三指键盘、触控板模式、软键盘与修饰键 | 已完成（部分未真机） | 手势可发现性差，与系统三指手势竞争 |
| 光标（远端位图 + 7vp 下限 + 脏矩形重绘） | 已完成（历史真机确认形状随上下文变化） | 退出会话不释放 PixelMap（`readiness/arkts.md` P2-4） |
| 剪贴板双向、View Only、隐私模式、锁定后锁定、跟随光标/窗口 | 已完成（部分未真机） | 后台仍读剪贴板（B-12） |
| 刷新/截图/锁屏/留言/重启/切换方向/复制指纹/地址簿/账号登录/一机一密/二维码分享 | 已完成 | |
| 文件传输界面 | **已写，但会话从不 `start` → 0% 可用**（见 3.3） | 影响 `Index.ets:615-625`，`FileTransferPage.ets` 865 行 |

### 3.2 未做（按"上架是否可缺"排序）

| 缺口 | 证据 | 上架可否缺 | 说明 |
|---|---|---|---|
| **音频（Mute 能选但没有声音）** | `core/src/client.rs:2189-2190`（`linux && not(ohos)` PulseAudio）/`:2219-2220`（`not(linux)` cpal）——**ohos 两个分支互斥，都不成立**；启动调用又被 `:2284-2285` 的 `not(ohos)` 关掉，`handle_frame`（`:2294-2341`，`2296/2300/2309/2330/2333` 全部 cfg 排除）在 ohos 上把 Opus 解码后**整段丢弃**；而 `io_loop.rs:2125-2131` 除非显式 `disable-audio`，音频帧仍被送进解码线程（**白耗 CPU**） | **可以缺**，但要在商店描述与实际体验上说明 | 实现需 `OH_AudioRenderer` 或 ArkTS `AudioRenderer` + 格式协商，**必须真机**；约等于一条解码链路的规模（L）。不改实现也应先加 `#[cfg(target_env="ohos")] return;` 省掉无谓解码（S） |
| **平移画面（缩放后拖动无效）** | `native/src/blit.rs:57-86` `ViewRect::new` 只接受 `scale`，`70-71` **硬编码居中**；核心只有 `videoSetDisplayMode/videoSetDisplayScale`（`native/src/lib.rs:714,723-725`），全文无 offset/pan（`readiness/features.md` P1-5） | **可以缺**（但"捏合放大后只能看中心一块"会被当成 bug 报） | 要么给核心加偏移（改渲染路径），要么自写渲染器（放弃核心低延迟）——都是大改动 |
| **终端 / TCP 隧道 / 查看摄像头** | ArkTS 侧 0 命中（本会话检索）；核心有 ConnType 但无 UI | 可以缺 | 独立会话类型 + 独立 UI，各自一轮 |
| **录制 / 扫码添加设备 / 首次引导 / 更新检查 / 深链** | `isSessionRecording` 有桥接无 UI；`ScanKit/scanBarcode` 0 命中；无 onboarding | 可以缺 | 扫码加设备是移动端便利项；引导影响转化 |
| **Request Elevation / OS Password、Block user input** | 核心无对应 FFI（`FEATURE_PARITY.md:138-140`） | 可以缺 | 仅 Windows 对端 + UAC 场景 |
| 对端为安卓时的 Home/Back/音量/电源 | 未做 | 可以缺 | 当前只连过 Windows 对端 |

### 3.3 文件传输：界面在，但**功能确定不可用**（不是"没验证过"）

界面确实存在且已挂载（`FileTransferPage.ets` 865 行，`Index.ets:615-625` 挂载，`Index.ets:534-549` 从密码门进入），但链路断在 5 处、其中一处是"一行代码"级致命：

1. **【P0】会话只 add 不 start**：`openSession()` 只调 `addFileTransferSession`（`FileTransferPage.ets:194`），**import 列表里根本没有 `sessionStart`**（`:8-12`）；核心 `session_add` 只登记、不启动（`core/src/flutter.rs:1339-1418`），只有 `session_start_ohos` 才 `io_loop`（`:1588-1605`）。对照桌面会话 `RemoteSessionPage.ets:629,637` 是 add+start 两步。→ **页面永远停在"正在读取远端目录…"，不报错、不可取消**；`DEVICE_TESTS.md:75` 看到的症状正是这个，当时被归因成"对端没发 home"。
2. **【P1】同名冲突永久挂起**：核心推 `override_file_confirm` 等前端回答（`flutter.rs:840-859`、`io_loop.rs:1773-1808`），页面只认 4 个事件名（`FileTransferPage.ets:274-286`），该事件落进 `else` 被丢弃；`confirmOverrideFile` 有 wrapper（`RustDeskBridge.ets:966`）但**全仓 0 调用者**；连"取消任务"都没导出（核心有 `sessionCancelJob`：`flutter_ffi.rs:805-809`，107 个导出里没有）。
3. **【P1】上传/本地操作误用对端分隔符**：`peerIsWindows()` 被用到**本机路径**上（`FileTransferPage.ets:498,570,593,596`），而只有"进入子目录"用对了自己的分隔符（`:449`）。唯一验证过的对端是 Windows → 本地源路径变 `/sdcard/x\y` → **上传、本地删除、本地改名、本地新建目录全失败**。
4. **【P1】从文件传输入口过密码，落进的是桌面会话**：`beginFileTransfer` 复用密码门（`Index.ets:534-549`），但 `handlePasswordVerified` **无条件** `setSessionOpen(true)`（`Index.ets:583,587`）→ 没有已存密码时，输完密码打开的是**远程桌面**，不是文件传输。
5. **体验债**：本地栏同步读目录阻塞 UI（`:385-398`，且无 loading）；进度事件每来一条整页重建（`:326-338`）；从未上真机（上传/下载/大文件/断线恢复/返回键 全无记录）。

**结论：文件传输是"看起来有、其实一行代码没接、冲突与取消也没做"的半成品。** 修 P0 是 S 级，但要让用户真的能用，还需要 P1 的三处 + 一次完整真机回归（清单见 `readiness/features.md` FT-01…22）。

### 3.4 文档与代码不一致（会误导下一位维护者）

| 文档 | 说法 | 实际 |
|---|---|---|
| `HANDOFF.md:212-219`、`:370-371` | "文件传输：缺界面""ArkTS 零调用点""`onTransferFile` 空函数" | 界面 865 行已挂载（见 3.3） |
| `FEATURE_PARITY.md:102` | "Transfer file 未开始，签名证书 APL normal 给不了权限" | 同文件 `:143` 又写"界面已写未验证"；权限结论已被 `AUDIO_AND_FILE_TRANSFER.md:39` 自我更正 |
| `TESTING.md:118-127` | "远程连接未接通""视频未实现""文件传输未实现" | 都已实现（`RemoteSessionPage.ets` ~3,000 行、`VideoSurface.ets`、`FileTransferPage.ets`） |
| `DEVICE_TESTS.md:75` | 文件传输"停在正在读取远端目录…"，归因"对端没发 home" | 真因是**没有 `sessionStart`**（见 3.3 #1），与对端无关 |
| `TESTING.md:20-22`、`:133` | hbb_common 是 submodule、setup 会 `git am` 打补丁；portable-pty"PR 前恢复" | 无 submodule（`setup_ohos_toolchain.ps1:57-59` 自述）；portable-pty 仍停用且 `NOTICE.md` 未记录 |
| `PLAN.md:210` / `HANDOFF.md:222` | i18n 已资源化 | 无 `zh_CN`；`en_US` 缺 `session_resolution`；质量监视硬编码英文；`HANDOFF.md` 自己已承认不符 |
| `HANDOFF.md:43-47`、`:98-104` | 映射与 `surface.rs` 的 `display_scale` "一一对应"、捏合"手势中完全不碰 state" | 前者只在 FIT/FILL 成立（B-09）；后者 `RemoteSessionPage.ets:1555` 每事件写 `@State`（P1-3） |

> 完整 18 条订正清单见 [`readiness/release.md`](readiness/release.md) §6。

---

## 4. 稳定性、性能与工程质量

### 4.1 原生层（好消息多，坏消息也硬）

**已经做对的（逐条实测）**：`native/src` 0 个 `unwrap/expect/panic!`；8 个 `unsafe` 块全部有 null/容量校验；`LockBuffer` 失败路径**全部归还 buffer**（`surface.rs:500,513,529,543`）；`OH_VideoDecoder` 创建/销毁/stream-change 分支无泄漏无双重释放；畸形码流解析器 `Option+?+checked_*` 不 panic；**渲染线程从不调用 N-API**（无 `ThreadsafeFunction`），N-API 线程亲和性未被破坏；UI 事件队列 256 上限 + 帧到达去重。

**必须修的（除 B-10/B-11 外）**：

| 级别 | 问题 | 证据 | 后果 | 工作量 |
|---|---|---|---|---|
| P1 | 解码输出 buffer 用 `attr.size` 直接切片，**未与 `GetCapacity` 校验** | `ohos.rs:539-546`（输入侧 `:355` 是校验的，输出侧没有） | `offset+size > capacity` 时越界读 → UB/崩溃 | **S** |
| P1 | 输入 buffer 在 3 条 `bail!` 路径上**不归还** | `ohos.rs:351-388`（`:357-361`/`:364-365`/`:383-384`） | 每次错误永久吞一个 codec 输入 buffer，几次后**画面定格、码流停死** | **S** |
| P2 | startup 期单帧预算 300 ms × 30 帧 ⇒ **"接受帧但不出图"最坏阻塞 ~9 秒** | `ohos.rs:132` × `:138` | 表现为"点了连接很久才有反应/黑屏很久" | **M** |
| P2 | 渲染循环**无帧率上限**，空闲 4 ms 轮询（250 次/秒取写锁+查找） | `surface.rs:42`、`:336-370` | 烧机/耗电的主因候选 | **M** |
| P2 | 日志：release 下 **DEBUG 级别是开的**，入队日志 30 次/秒**同步写盘**；`KeepLogFiles(90)` × 16 MB ⇒ **最坏约 1.44 GB** | `hbb_common/src/lib.rs:455,464-478`、`ohos.rs:389-394` | 耗电 + 存储失控 | **S** |
| P2 | `initCore` 在主线程 `onCreate` 里同步执行 | `EntryAbility.ets:37,56-68` | 冷启动叠加首帧；失败只是 hilog | **M** |
| P2 | `mainSetOptions` 是"陷阱 API"：整体覆盖而非合并，却被三层导出 | `lib.rs:498-501` 自述 | 误调用静默清空自建服务器配置 | **S**（删导出，107→106） |

### 4.2 ArkTS 层

| 级别 | 问题 | 证据 |
|---|---|---|
| **P0** | **触摸映射密度错位**（= B-09） | `RemoteInput.ets:97-114` vs `surface.rs:618-635` |
| P1 | 后台不停机（= B-12） | 见上 |
| P1 | ~~捏合每事件写 `@State` → 整页（~3,000 行）重建~~ **已在 `bafe83a` 修复**：`zoomPreview` 下移到 `VideoSurface` 自己的 `@State`，页面侧改为普通字段 `zoomLivePercent` + 150ms 延迟提交 | `VideoSurface.ets:214,324,383`；`RemoteSessionPage.ets:444,1511-1535,558-561`（`ac077d3`） |
| P1 | 会话内开过"全屏"退出后**不复原系统栏** | `RemoteSessionPage.ets:2348-2362` 有开无还原；`aboutToDisappear:561-592` 只还原 keepScreenOn/方向 |
| P1 | 凭据明文（= B-05） | `ConfigStorage.ets:351-382` |
| P2 | 质量状态每秒整页重建；文件传输进度每事件整页重建 | `:1151-1173`、`FileTransferPage.ets:326-338` |
| P2 | 退出会话不释放光标 PixelMap（注释声称会释放） | `readiness/arkts.md` P2-4 |
| P2 | **57 处 `JSON.stringify(e)` 记成 `{}`** | 全仓（`HANDOFF.md:263` 早已记录该坑，仍未全面改） |
| P2 | i18n：`en_US` 缺 1 键、质量监视硬编码英文、`zh_CN` 不存在 | `readiness/arkts.md` P2-9、`readiness/ux.md` U-14 |
| P2 | 0 个自动化测试（`ohosTest`/`test` 均不存在） | `readiness/release.md` P1-1 |

### 4.3 测试与质量门（现状）

- 唯一能跑的自动检查：`check_bridge_surface.ps1`（**实测 107 = 107 = 107**，缺 `declared ⊆ exported` 方向）。
- `build_bridge.ps1:99-211` 的 NEEDED + 未定义符号双向检查**思路正确**，是防 dlopen 失败的现有唯一防线——但它只查 `.so`，**不查 HAP**（所以 B-01 漏过）。
- `blit.rs` 10 个单测质量高（独立参考实现逐像素比对 ±1 + 断言 tail 未被写脏）；`surface.rs`（8 unsafe）与 `lib.rs`（107 导出）**各 0 个测试**。

---

## 5. UI / UX 与多形态适配

**结论：手机竖屏已接近"规范内自洽"；一旦离开手机竖屏（平板 / 折叠展开 / 2in1 / 横屏），掉到"能用但形态明显不对"这一档。距上架级 UI 约 2–3 周专项。**

**做对的部分（不要下轮误伤）**：外壳确实用 `HdsNavigation` + `HdsTabs`；`bindSheet`、`Menu`、`AlertDialog`、`List + ListItemGroup(CARD)`、`swipeAction`、`SymbolGlyph` 都用了官方件；**全仓没有"字符当图标"**（`Text('⋮')`/`Text('✓')` 检索为 0）；**没有违规硬编码颜色**（3 处字面量是 DESIGN 允许的例外）；`base`/`dark` 颜色令牌各 38 个且集合一致；界面中文字面量已清到 0（HANDOFF 那条已过时）。

**差距（P0=1 / P1=7 / P2=12 / P3=9）**：

| 级别 | 问题 | 证据 | 建议 |
|---|---|---|---|
| **P0** | **平板/折叠展开态页签形态错误**：宽断点把 `HdsTabs` 转 `vertical`+`barPosition(Start)`，但 `barHeight(65)`、`barFloatingStyle`、`systemMaterialEffect` 全是按"横向底部悬浮"配的；官方文档明确悬浮样式/材质**仅支持横向 + End** → 平板上是 65vp 窄侧栏 + 材质**静默失效** | `Index.ets:1016,1041-1058`；官方约束 `HdsTabs.md:435,462,509-527`；`HANDOFF.md:337` 自己记过同一结论 | 宽断点改官方 `HdsSideMenu`/`HdsSideBar`（或走 `HdsNavigation` 分栏），尺寸按断点取值 |
| P1 | **没用官方页面栈**：全仓无 `NavPathStack`/`NavDestination`，会话页/文件页靠 `Stack`+`if/else`+手写转场+手写返回；`mode(Stack)` 写死 → **官方分栏能力完全空置** | `Index.ets:602-649,564-571,390-400,673` | 迁到 `HdsNavigation`+`HdsNavDestination`，平板用 `Split`+`divider`+`navBarWidthRange` |
| P1 | 大标题避让靠 **`CONTENT_TOP_INSET = 136vp` 魔数**（余量约 6vp），而官方通道 `enableComponentSafeArea: true` 被回退成 false | `Index.ets:63,723-728,1134,1089`；`HANDOFF.md:327-330` 记录的官方解法 | 打开 `enableComponentSafeArea`，删魔数 |
| P1 | 安全区只在启动读一次，**不监听 `avoidAreaChange`**；文件页**零避让**；会话页默认态不避让手势条 | `EntryAbility.ets:129-130`、`FileTransferPage.ets:645-667`、`RemoteSessionPage.ets:515,1496-1509` | 统一安全区服务 + `avoidAreaChange` 订阅 |
| P1 | **首次连接"黑屏无占位"**：`VideoSurface` 是裸 `XComponent`，唯一状态文案在 4 s 后淡出的工具条里 | `VideoSurface.ets:286-300`、`RemoteSessionPage.ets:1003-1021` | 加加载/骨架/失败三态 |
| P1 | 会话页**强制锁横竖屏**，与声明支持的平板/折叠多形态冲突 | `RemoteSessionPage.ets`（方向锁） | 按断点决定，平板/2in1 不锁 |

**"手搓"13 处，其中 8 处官方有等价组件**：`HdsActionBar`（会话操作条）、`CustomContentDialog`（3 个对话框）、`Chip`、`HdsListItemCard`、`HdsSideMenu/HdsSideBar`、`SegmentButton`、`Navigation`。**这与用户"不希望看到手搓"的口径直接冲突**，需要在下一轮 UI 专项里逐条处理（能换的换，确实不能的写原因——目前只有"带色标签筛选"是 `ChipGroup` 类型上确实不支持）。

**无障碍欠账**：`text_hint` 12 fp 说明文字对比度浅色 4.24:1 / 深色 3.66:1（< 4.5:1）；`danger` 浅色 4.04:1；**地址簿页（主列表页）零无障碍属性**；多处热区 < 44vp（资源里定义了 `touch_target_min=40vp` 却没用）。

---

## 6. 安全与隐私（合并清单）

| 风险 | 现状 | 证据 | 修法 |
|---|---|---|---|
| 签名配置入库 | 口令+绝对路径已进工作区文件 | B-08 | 见 B-08 |
| 凭据明文 | 对端密码、账号 token 明文 preferences | B-05 | 迁移 `@ohos.security.asset` |
| 账号口令走明文 HTTP | 无 scheme 时补 `http://` | `AccountService.ets:628-629` | 默认 https + 显式确认 |
| 日志含可关联标识 | 对端设备 ID 落盘，保留 90 天 | `client.rs:3480/3486/3489`，`hbb_common/src/lib.rs:464-478` | 在隐私政策申报；降低保留份数 |
| 任意文本可写日志 | `debugLog` 导出到 release，无开关 | `lib.rs:898-901` | `debug_assertions` 或配置开关 |
| 源码结构泄漏 | debug HAP 含 `ets/sourceMaps.map`（352 KB ≈ 包 25%） | 解包实测 | `verify_hap.ps1` 断言 release 无 sourceMap |
| 剪贴板后台读 | 每 500 ms 读系统剪贴板 | `ClipboardSync.ets:80-82` | 后台停 + 运行时权限 + 隐私政策说明 |
| 上游图标/商标 | 图标与上游 `icon.png` SHA256 相同 | 实测 | B-07 |
| AGPL 义务 | 有 `LICENCE`/`NOTICE`/`patches`，但分发物无许可、应用内无入口、无第三方清单 | `NOTICE.md:40` 让读者"自行核验" | B-07 + `THIRD_PARTY_LICENSES` |

---

## 7. 发布工程化

| 项 | 现状 | 建议 |
|---|---|---|
| 版本 | `versionCode 10500` / `versionName 1.5.0` 三处手抄（`app.json5`、`entry/oh-package.json5`、`index.d.ts` 的 `oh-package`），无 tag、无 CHANGELOG、产物名无版本 | 单一来源 + 构建时校验一致 + tag `v1.5.0` + CHANGELOG |
| 产物 | signed 1.35 MB（不含 .so）；真包约 17 MB | `verify_hap.ps1` + 命名 `RDRemote-<ver>-<code>-<date>-<sha>.hap` |
| CI | **无**（`.github/workflows` 等 0 命中） | 自托管 Windows runner（DevEco/SDK/NDK 需账号与许可，云端托管不可行），最小流水线见 `readiness/release.md` §5 |
| 供应链 | `ohos-openssl` 取 `refs/heads/main`；mingw 按"最新"下载；opus/libsodium 无 sha256；crates.io 被替换为 `rsproxy.cn` | 锁版本 + sha256 + `--locked` + `cargo vendor` 归档 |
| 构建脚本可用性 | 全部 `& pwsh -File`；本机是 PS 5.1 且无 `pwsh` | `doctor.ps1` 先硬校验 pwsh/node 版本，再跑其余 |
| 产物入库 | `hvigorw.js` 1.21 MB、`hvigor/hvigor-wrapper.js` **0 字节**被跟踪 | 移出 IDE 生成物 |
| 许可 | `Cargo.lock` 已提交（1,033 包），但无第三方许可清单 | 生成 `THIRD_PARTY_LICENSES.md` 随发布归档 |

---

## 8. 优化清单（按投入产出排序，不含上面的必修项）

| 序 | 优化 | 收益 | 工作量 |
|---|---|---|---|
| 1 | 日志：入队 debug 降 `trace` 或 %120 节流；`KeepLogFiles` 90 → 7；`debugLog` 加开关 | 耗电、存储、隐私 | S |
| 2 | 渲染循环：空闲 8–16 ms 或 `native_vsync`；有帧时按刷新周期节流（可丢中间帧） | 发热/耗电（远程桌面最长尾的差评来源） | M |
| 3 | 质量状态/文件传输进度：只在面板可见时写 `@State`，或拆标量 | 秒级整页重建消失 | S |
| 4 | 捏合预览比例下移为子组件 `@State` + 16 ms 节流 | 捏合顺滑（用户已反馈过一次） | S/M |
| 5 | `.so` 体积：feature 裁剪（`unix-file-copy-paste`/`drm`/`virtual_display` 等桌面 feature 对客户端是死代码）；`strip/lto/panic=abort` 已开 | 包体 16.2 MB → 可期 30%+ | M |
| 6 | `initCore` 移出主线程路径 | 冷启动 | M |
| 7 | `sessionReadLocalDirSync` 挪 taskpool，或核心补异步版本 | 文件页首次打开卡顿 | M |
| 8 | 调试/日志：57 处 `JSON.stringify(e)` → `messageOf(e)` | 排障能力（直接影响后续修 bug 的成本） | S |
| 9 | 补单测：`DesktopGeometry`/`RemoteInput` 纯函数、`blit` 边界、`parse_session` | 防回归（当前 0 测试） | M |
| 10 | 死代码清理：`DevicesTab` 残留注释/6 个资源键、10 个无调用者桥接导出、2 个整模块（`FilePickerBridge`/`ScreenCaptureBridge`）、31 个未引用 string 键 | 仓库可维护性 | S |

---

## 9. 收尾路线图（四阶段，每阶段有硬验收门）

### Phase 0 · 恢复出厂能力（1–2 天）
- 安装 PowerShell 7、Rust + `aarch64-unknown-linux-ohos` target、mingw、`setup_ohos_toolchain.ps1`、`build_libsodium_ohos.ps1`
- `build_bridge.ps1` → `entry/libs/arm64-v8a/{librustdesk_ohos.so, libc++_shared.so}`
- **新增 `verify_hap.ps1`**（解包断言：`.so` 存在、release 无 sourceMap、版本一致、签名非 debug、输出 sha256）
- **门：解包后的 HAP 里能看到 `.so`；装机启动不再 dlopen 失败**

### Phase 1 · 上架硬门槛（约 1 周，可与证书审批并行）
- B-08 回滚签名配置 + `.gitignore` + 模板化（**今天就能做，零风险**）
- B-01 `verify_hap` 接入发布链；B-02 AGC 申请 release 证书/profile（**外部等待，尽早提**）
- B-04 隐私政策 + 首启同意 + 第三方清单；B-05 凭据加密 + HTTPS 默认
- B-06 权限治理（reason 文案、ACL、后台任务或删权限）；B-07 自有图标 + 应用内许可页
- **门：商店素材齐、`verify_hap.ps1` 全绿、隐私政策与权限清单能过内部评审**

### Phase 2 · 完成品门槛（1–2 周）
- **先摘"一行代码的果子"**：B-13 文件传输 `sessionStart`（S）+ B-09 触摸映射（先写单测再改）
- B-10 清 `lock().unwrap()`；B-11 渲染锁解耦；B-12 后台生命周期
- 文件传输冲突/取消 + 分隔符 + 密码门流向 + 异步读目录 + 进度不重建，**真机过 `readiness/features.md` 的 FT-01…22**
- `DEVICE_TESTS.md`/`HANDOFF.md` 里所有"只过编译未上真机"的项，按风险排序逐条真机验证
- **门：24 小时连续会话不崩、不泄漏（内存平稳）、切后台回前台会话存活、文件传输可用**

### Phase 3 · UI 多形态 + 功能补齐（1–2 周，可与 Phase 2 部分并行）
- UX P0（宽断点侧栏）+ 手搓 8 处换官方组件 + 安全区统一 + 首次连接占位
- 平板/折叠/2in1 三形态各一轮布局回归
- 视资源决定：音频（L）/ 平移（L）/ 终端与隧道（L）——**不做的要在商店描述里回避**

### Phase 4 · 提交与灰度（约 1 周）
- 性能：启动耗时、内存峰值、发热（真机 Profile）
- 商店素材（截图/描述/分类/分级/数据安全声明）
- 提交审核 → 灰度 → 收集反馈

---

## 10. 上架前验收清单（可直接勾选）

**产物**
- [ ] `verify_hap.ps1` 全绿：`.so` + `libc++_shared.so` 在包内、无 `sourceMaps.map`、`debug:false`、版本一致、sha256 记录
- [ ] 包内 manifest 无 debug 属性；签名 profile `type != debug`
- [ ] 干净机器按 README 能复现出同一个包（`doctor.ps1` 自检通过）

**合规**
- [ ] 隐私政策 + 用户协议（应用内可见、可打开）
- [ ] 首启同意门禁（拒绝不初始化核心、不联网）
- [ ] 权限清单与代码使用逐条对应；reason 文案专用；`READ_PASTEBOARD` 有运行时申请与降级
- [ ] 应用内"开源许可"页（AGPL/NOTICE/源码地址）；`THIRD_PARTY_LICENSES.md` 随发布归档
- [ ] 自有图标（非上游素材）、应用名不与上游混淆、商店描述声明"非官方兼容客户端"
- [ ] 第三方数据清单（rendezvous/账号 API/日志）

**功能与稳定**
- [ ] 文件传输：`sessionStart` 已调用、能收到 `peer_info`/`file_dir`；冲突覆盖/跳过/全部、取消、分隔符、密码门流向 全部真机通过
- [ ] 手势/缩放/光标/剪贴板/多显示器/分辨率切换逐条真机（**含 ORIGINAL/CUSTOM 缩放后点哪准不准**）
- [ ] 24h 连续会话：无崩溃、无内存增长、码流不冻结
- [ ] 切后台 ≥5 分钟回前台会话存活；全屏退出后系统栏复原
- [ ] 弱网/断网/对端重启：可恢复、不崩

**体验**
- [ ] 平板/折叠展开/2in1/横屏各一轮（导航形态、安全区、分栏或列表宽度）
- [ ] 深色 + 浅色双态；系统字体放大一级不重叠
- [ ] 对比度 ≥ 4.5:1（`text_hint`/`danger`）、热区 ≥ 44vp
- [ ] 首次连接有加载态，失败有可读原因与重试

---

## 11. 与用户既定验收口径的对照

| 口径（`HANDOFF.md:420-428`） | 现状 | 差距 |
|---|---|---|
| ① 功能与 API 全部复刻（对标 iOS/mobile） | 会话内基本齐；另开会话层（音频/文件/终端/隧道/摄像头）缺 | **文件传输 0% 可用**（少一行 `sessionStart`）；音频/终端/隧道未做（核心缺 ohos 分支是关键阻塞） |
| ② UI 贴合鸿蒙官方推荐布局与规范 | 骨架合规、官方件用得多；宽断点形态错、页面栈手搓、安全区不全、对比度不达标 | 约 2–3 周专项 |
| ③ 不希望看到手搓（不能的写原因） | 13 处手搓，其中 **8 处官方有等价组件** | 需逐条换或书面说明 |
| ④ 适配折叠屏/平板 | 声明了 `phone/tablet/2in1`，但宽断点只改页签方向；无分栏；安全区不随旋转/折叠更新；会话页锁横屏 | **未达成** |

---

## 12. 需要外部确认的风险（不要当成已知）

1. **华为对远程控制类应用的类目/资质要求**（是否需软著、企业开发者、类目准入）【需核实，官方入口 <https://developer.huawei.com/consumer/cn/appgallery/>】
2. **Beta2 SDK 构建包是否被受理**（当前 `apiReleaseType:"Beta2"`）【需核实】
3. **`READ_PASTEBOARD` 的 ACL 申请流程与 release 侧是否默认放行**【需核实，SDK 定义已是 system_basic/user_grant】
4. **AGPL 衍生作品在 AppGallery 的申报口径**（源码提供方式）【需核实】
5. 上游对"图标 + 兼容协议"的态度（建议尽早换图标，别等）【风险，非政策】

---

## 13. 审计明细索引（证据在这里）

| 文件 | 内容 | 规模 |
|---|---|---|
| [`readiness/compliance.md`](readiness/compliance.md) | 上架合规/商店审核：签名、权限、隐私、素材、AGPL、包体净化 | 332 行 · P0×4/P1×8 |
| [`readiness/features.md`](readiness/features.md) | 功能完成度：文档↔代码双相对照、文件传输 5 处断点、音频/平移/终端、未上真机清单、FT-01…22 测试清单 | 456 行 · P0×1/P1×7 |
| [`readiness/native.md`](readiness/native.md) | Rust/N-API：unsafe、panic、线程与锁、解码器生命周期、日志、体积 | 237 行 · P0×2/P1×4/P2×13 |
| [`readiness/arkts.md`](readiness/arkts.md) | ArkTS：状态与重渲染、定时器、内存、错误处理、死代码、i18n、a11y | 355 行 · P0×1/P1×5/P2×13/P3×16 |
| [`readiness/release.md`](readiness/release.md) | 发布工程化：产包、可复现、CI、供应链、许可、文档订正 18 条 | 322 行 · P0×3/P1×7 |
| [`readiness/ux.md`](readiness/ux.md) | UI/UX：HDS 合规、手搓 13 处、多形态、安全区、对比度 | 553 行 · P0×1/P1×7/P2×12/P3×9 |

> 本报告与以上审计均为**只读产出**：除 `RELEASE_READINESS.md` 与 `readiness/*.md` 外，未修改任何源文件，未执行 git 提交。
