# ArkTS 工程质量审计（RD远控 / HarmonyOS NEXT）

- 审计对象：`entry/src/main/ets`（**28 个 .ets，13,157 行**；任务书给的 27 个/1.2 万行略旧，`DevicesTab.ets` 已被删除，见 §4.1）
- 审计方式：**只读静态审查**。读了 `DEV_STANDARD.md`、`HANDOFF.md`（含「🧨 必须知道的坑」全 34 条）、`DEVICE_TESTS.md`、`GESTURES.md`；逐行通读了 6 个重点文件（RemoteSessionPage 2,997 / Index 1,158 / AddressBookTab 1,172 / VideoSurface 1,007 / RustDeskBridge 1,159 / RemoteInput 306 / RemoteCursor 340 / FileTransferPage 865 / ConfigStorage 383 / AccountService 636 / ClipboardSync+Bridge / Breakpoint / SessionToolbar / RemoteTab / SettingsTab / PeerCard / EntryAbility），其余文件的未读部分用精确检索覆盖。
- 未执行：`hvigorw` 构建、`codelinter`、真机。**凡结论依赖真机行为的，均标注「静态推断，需真机复核」**（DEV_STANDARD §8）。
- 量化基线（本次实测）：28 文件 13,157 行；`JSON.stringify(e)` 出现在错误日志 **57 处**（只有 1 个文件另有 `messageOf` 正确写法）；导出符号 155 个，**14 个无跨文件调用者**；`$r('app.string.*')` 引用 213 个键，**31 个键定义了但无人引用**、**1 个键（`session_resolution`）缺失 en_US**。

### 分级口径（重要）

| 级别 | 含义 |
|---|---|
| **P0** | 真实缺陷：导致功能错误/崩溃/卡死，用户可感知且核心流程受损 |
| **P1** | 真实缺陷或上架强相关：功能受损、功耗/合规、阻塞 UI、可导致崩溃逃逸 |
| **P2** | 中等技术债：不影响主流程但有可量化代价（重复重建、重复 IO、内存、诊断能力、i18n/a11y 缺口） |
| **P3** | 技术债/清理：死代码、魔法数、文档漂移、命名与注释 |

每条标注 **【缺陷】** 或 **【债务】**；风格问题不进 P0/P1。

---

## 一、最影响上架体验的 5 条

| # | 条目 | 级别 | 一句话 | 主证据 |
|---|---|---|---|---|
| 1 | 触摸/光标映射在「原始尺寸 1:1」与「自定义比例」下**差一个屏幕密度倍数**（约 3×），捏合之后「点哪都不准」 | **P0**【缺陷】 | `desktopScale()` 在 vp↔远端像素之间直接比，而渲染器在物理像素里算；FIT/FILL 恰好抵消，ORIGINAL/CUSTOM 不抵消 | `platform/RemoteInput.ets:97-114`、`platform/RemoteInput.ets:107-112`、对照 `native/src/surface.rs:618-635`、`components/VideoSurface.ets:691-708`、`components/RemoteCursor.ets:264-265` |
| 2 | 会话/地址簿/剪贴板定时器在**应用切后台后继续跑**（20ms、200ms、500ms、15s），全仓无 `onPageHide`/`onBackground` | **P1**【缺陷】 | 后台保守估计每秒 85+ 次同步 napi + 每 500ms 读剪贴板；功耗与隐私合规双风险 | `pages/RemoteSessionPage.ets:546-551`、`components/AddressBookTab.ets:195-200`、`platform/ClipboardSync.ets:80-82`、`entryability/EntryAbility.ets`（全文 167 行，无 `onBackground`） |
| 3 | 捏合手势**每个 update 事件都写 `@State pinchPreview`**，整页（约 3,000 行）build 重跑——与 HANDOFF 声称「手势中不碰 state」相反 | **P1**【缺陷】 | 上一轮「捏合太卡」的根因之一仍在；`.scale()` 挂在页面属性上，只有页面重建才能变 | `pages/RemoteSessionPage.ets:1555`、`:1767`、`:1810`、`components/VideoSurface.ets:331-339` |
| 4 | 第三方设备密码、账号 token **明文存 preferences** | **P1**【缺陷】 | 应用市场对凭据存储有明确要求；任何有 root/备份访问权的工具都能直接读出 | `platform/ConfigStorage.ets:351-382`（`peer_pwd_<id>`）、`:262-280`（`user_token`）、`:203-208` |
| 5 | 文件传输「本地」栏用**同步目录读取阻塞 UI 线程** | **P1**【缺陷】 | `sessionReadLocalDirSync` 在点击回调里同步读目录 + JSON 解析；本地根目录/相册目录（数千项）会明显卡帧 | `pages/FileTransferPage.ets:385-398`、`platform/RustDeskBridge.ets:897-899`、`:145` |

> 第 6 名（差一步进前 5）：会话内打开「全屏（隐藏系统栏）」后退出会话**不复原系统栏**，`P1`，见 `P1-5`。

---

## 二、分级发现

### P0

#### P0-1 缩放模式下触摸映射与渲染比例不一致（差一个屏幕密度倍数）【缺陷】

- **证据**
  - `platform/RemoteInput.ets:97-114` `desktopScale()`：以 **vp** 为单位做 `surfaceWidth_vp / display.width`，`DISPLAY_ORIGINAL` 直接返回 `1`（:107-109），`DISPLAY_CUSTOM` 返回 `customScale/100`（:110-112）。
  - 对照 `native/src/surface.rs:618-635`：渲染器用 **buffer 物理像素** `dst_w` 与远端像素 `src_w` 求比例，`Original => 1.0`（:630）、`Custom => percent/100`（:632）。
  - `components/VideoSurface.ets:691-708`、`:272`：ArkTS 侧把 surface 的 **px 全用 `px2vp()` 折成 vp** 之后才交给 `desktopRect()`。
  - `components/RemoteCursor.ets:264-265`：叠加层复用同一套 rect/scale，所以错位是「整体一致地错」，不是光标与手指互不一致——肉眼表现为「手指移动 3 倍距离，指针才走 1 倍」。
  - 数值推演（本机实测密度 3.0、`px2vp(1276px)=425vp`）：FIT 时 ArkTS 得 `425/2560=0.166vpx/远端px`，渲染器 `1276/2560=0.498px/远端px`，两边折成 vp 后**恰好相等**（比例型自动约掉密度）。CUSTOM=100% 时渲染器把画面画成 2560 **px**（=853 vp），ArkTS 却按 2560 **vp** 建 rect——**差 3 倍**。ORIGINAL 同理。
- **影响**：`FIT`/`FILL` 正常（这也是历次真机「点得准」的原因）；一旦用户捏合（`commitZoom` → `DISPLAY_CUSTOM`，`RemoteSessionPage.ets:1601-1603`）或选了「原始尺寸/自定义缩放」，所有触摸只覆盖可见画面中间约 1/3 区域，越靠边越偏。**这正是「捏合/填充/1:1 之后触摸全偏」的数学根因**，HANDOFF 本轮声明「映射与 surface.rs 的 display_scale 一一对应」只在比例型模式成立。
- **建议**
  1. `desktopScale()` 对 `DISPLAY_ORIGINAL`/`DISPLAY_CUSTOM` 乘 `1/density`（density 用 `getUIContext().vp2px(1)` 或 `px2vp(1)` 的倒数，一次取好缓存），或**统一在物理像素空间建模**：`desktopRect/scursor` 全用 px，只在最终绘制/命中时 `px2vp`。
  2. 抽 `common/DesktopGeometry.ets`，把 `desktopScale/desktopRect/toRemotePoint/toRemoteDelta` 保持纯函数（现在已是纯函数，正好适合单测），新增单测断言「density=3 时 CUSTOM=100% 的 rect.w == display.width/3」。
  3. 真机复核（5 分钟）：进会话 → 捏合到 ~200% → 点右上角与左下角的可见按钮，看指针落点是否与手指重合；再切「原始尺寸」重复一次。
- **工作量**：**M**（改动集中，但涉及输入、光标、捏合基准三处，需真机回归 3 项）

---

### P1

#### P1-1 后台仍全速轮询，无任何生命周期暂停【缺陷】

- **证据**
  - `pages/RemoteSessionPage.ets:546-551` 两个 `setInterval`（20ms/200ms），仅在 `aboutToDisappear`（:561-574）清理；全文件无 `onPageHide/onPageShow`。
  - `components/AddressBookTab.ets:195-200`（500ms 事件轮询 + 15s 在线查询），只在 `aboutToDisappear` 清理。
  - `platform/ClipboardSync.ets:80-82`（500ms），仅由会话页 `aboutToDisappear` 停（`RemoteSessionPage.ets:585`）。
  - `pages/FileTransferPage.ets:163-165`（200ms）、`components/RemoteTab.ets:74-80`（2000ms，仅 LAN 子页在跑）。
  - 全仓检索 `onPageShow|onPageHide|onBackground|onForeground` → **0 命中**；`entryability/EntryAbility.ets` 只有 `onCreate/onWindowStageCreate/onDestroy`。
- **影响**：用户切到别的应用（或下拉通知）时，会话页仍在每秒约 50 次 `pollUiEvents()` + 每 200ms 6~7 次同步 napi（估算 **85+ 次/秒**），并每 500ms 读一次系统剪贴板。功耗、发热、以及「后台频繁读剪贴板」的隐私合规风险（应用市场审核项）。
- **建议**：页面 `onPageHide` → 停/降频所有定时器；`onPageShow` → 恢复（会话连接本身不需要断）。`EntryAbility.onBackground` 里用一个 `AppStorage` 开关作为兜底（页面级钩子在 `@Component` 里可用 `onPageShow`）。剪贴板同步在后台直接 `stop()`。
- **工作量**：**S**

#### P1-2 文件浏览器在 UI 线程同步读目录【缺陷】

- **证据**：`pages/FileTransferPage.ets:385-398`（`readLocalDir()` 同步返回字符串并现场 `JSON.parse`）；`platform/RustDeskBridge.ets:897-899` → `native.sessionReadLocalDirSync(...)`；桥接声明见 `:145`。调用点：`:375`（切到「本地」栏）、`:404`（reload）、`:442`（进入子目录）。
- **影响**：本地根目录（`getHomeDir()`，`FileTransferPage.ets:203`）或含数千项的目录，一次点击就是一次主线程 IO + 全量 JSON 解析；「本地」栏首次打开必然卡顿，且没有任何 loading 反馈（`busy` 只在远端路径置位，`:358`）。
- **建议**：改用 `taskpool.execute()` 把「读目录 + 解析」挪到 worker（`sessionReadLocalDirSync` 本身是同步 napi，可整段放进 taskpool 的 `execute` 里）；或让核心提供异步版本 + 事件回推（远端侧已是这个模型，`:296-308`）。至少先加 `busy` 与骨架屏，并在 >200 项时给出「正在读取」。
- **工作量**：**M**

#### P1-3 捏合每事件写 @State，整页重建仍在【缺陷】

- **证据**：`components/VideoSurface.ets:331-339`（`PinchGesture.onActionUpdate` 每事件调 `this.onZoom(event.scale)`，无节流）→ `pages/RemoteSessionPage.ets:1744-1746` → `applyZoom()`（`:1535-1557`）在 `:1555` 直接写 `this.pinchPreview`（**`@State`**，声明在 `:457`）；该值只被两个 **页面级** 属性读取：`:1767`（VideoSurface 的 `.scale()`）与 `:1810`（RemoteCursor 的 `.scale()`）。
- **影响**：`@State` 写入 → 页面 `build()` 重跑（含 7 个 `@Builder`、`ForEach` 的 options/displays/resolutions 列表、`bindSheet` 内容），60~120 次/秒。HANDOFF 第二轮称「手势中完全不碰 state，比例只进普通字段按 16ms 节流推给渲染器」，与 `:1555` 的实际写法**相反**（那份优化只对 `customScale/displayMode` 生效了）。
- **建议**：把预览比例下移成 `VideoSurface` 自己的 `@State`（并给 `RemoteCursor` 传一个 `@Prop`），让重建范围收缩到两个子树；或坚持「页面不重建」就改用 `CursorFeed` 式的命令式推送 + 在子组件内部 `animateTo`。同时给 `onZoom` 加 16ms 节流（原计划里有，代码里没有）。
- **工作量**：**S/M**

#### P1-4 凭据明文落盘【缺陷】

- **证据**：`platform/ConfigStorage.ets:351-382`（`getPeerPassword/savePeerPassword` 用 preferences 键 `peer_pwd_<id>` 存**对端设备密码**）、`:262-280`（`user_token`）、`:203-208`（服务器配置）。`preferences` 是普通 XML/DB 存储，未加密。
- **影响**：设备被 root、或被 `hdc file recv` 读取应用沙箱（本项目 HANDOFF 自己就在用 `hdc file recv` 拉日志）即可拿到全部对端密码与账号 token。上架审核与用户信任都是硬项。
- **建议**：迁移到 `@ohos.security.asset`（系统凭据库，支持「仅本应用可读」）；或至少 HUKS 生成密钥 + AES-GCM 加密后再写入 preferences，密钥存 HUKS。注意向后兼容：启动时把旧的明文键读一次、加密重写、删除明文（`clearUserProfile`/`savePeerPassword` 同步改）。
- **工作量**：**M**

#### P1-5 会话内「全屏（隐藏系统栏）」退出后不复原【缺陷】

- **证据**：`pages/RemoteSessionPage.ets:2348-2362` `applyFullscreen()` 调 `setSpecificSystemBarEnabled('status', !fullscreen)` 与 `('navigationIndicator', ...)`；入口在显示面板 `:2605-2610`。`aboutToDisappear`（`:561-592`）只还原 `holdScreenOn(false)`（`:576`）与 `releaseOrientation()`（`:582`），**没有** `applyFullscreen()` 的反向调用，`this.fullscreen` 也不复位。
- **影响**：用户在会话里开过全屏，退出后回到地址簿/设置页仍是「无状态栏」窗口（窗口级设置，页面回退不会自动撤销），与 `Index` 自己的 `statusBarInsetPx` 内边距叠加后表现为顶部贴边/留白错位。
- **建议**：`aboutToDisappear` 里 `this.fullscreen = false; this.applyFullscreen();`（幂等），并把「窗口级副作用」收敛成一对 `applyWindowState/restoreWindowState`，与 orientation、keepScreenOn 一起成对登记（目前三处副作用分散在四个方法里，正是漏一处的原因）。
- **工作量**：**S**

---

### P2

#### P2-1 质量状态每秒整页重建【债务】
- **证据**：`pages/RemoteSessionPage.ets:1151-1173`——`update_quality_status`（约 1 次/秒）**无条件**把 `this.stats` 赋成新对象字面量（`@State`，`:533`）；即使「质量监视」关着（`showQualityMonitor` 为假，`:1769` 才渲染）也照样重建。
- **影响**：会话稳定态每秒一次约 3,000 行页面的 build 重跑；与 P1-3 叠加时更明显。
- **建议**：先在 `applyQualityStatus` 里比对（或仅当 `showQualityMonitor` 为真才写 state），并把 `stats` 拆成 6 个标量 `@State`（标量相等即不重建）。
- **工作量**：**S**

#### P2-2 文件传输进度每事件整页重建【债务】
- **证据**：`pages/FileTransferPage.ets:326-338`，`job_progress` 每来一条就 `this.progress = {...}` 新对象（`@State`，`:134`）；轮询本身 200ms（`:163-165`）。
- **影响**：传输大文件时进度事件密集，页面（含 `ForEach` 整个目录列表、`.bindMenu` 每行）反复重建，正是「传输时整页发卡」的机制。
- **建议**：进度值改用 3 个标量 state（或把进度条做成独立子组件，只让它重建）。
- **工作量**：**S**

#### P2-3 密码提示的「取消」按钮没有任何效果；`passwordPromptOpen` 写而不读【债务】
- **证据**：`pages/RemoteSessionPage.ets:1983`（取消按钮只 `this.passwordPromptOpen = false`）；sheet 的显示条件却是 `this.activeSheet !== 'none'`（`:1921`）。`passwordPromptOpen` 声明于 `:323`，赋值于 `:863/:885/:1931/:1983`，**全仓无任何读取**。
- **影响**：用户在密码弹窗点「取消」看不出反应（sheet 还开着，要再点右上角关闭）；`passwordPromptOpen` 是上一版驱动的残留状态，误导后续维护者以为它是有效开关。
- **建议**：取消按钮改 `this.activeSheet = 'none'; this.passwordPromptOpen = false;`（或删掉该 flag，由 `activeSheet` 单一驱动，与 HANDOFF 坑 45 的结论一致）。
- **工作量**：**S**

#### P2-4 退出会话不释放光标 PixelMap，注释却声称会释放【债务/内存】
- **证据**：`pages/RemoteSessionPage.ets:420`（`cursorCache: Map<string, CursorBitmap>`）、`:1308`（`image.createPixelMap`）、`:1332-1339`（注释明写「The cache owns the bitmaps. They are released when it is, which is when the session ends.」）；但 `aboutToDisappear`（`:561-592`）无任何 `release()`/`cursorCache.clear()`，全仓检索 `.release(` 只命中 `ScreenCaptureBridge.ets:46`。
- **影响**：每场会话解码的若干张光标位图（原生内存）只能等 GC 终结器回收；长时间反复进出会话时形成「不可控的内存水位」。注释与实现不一致，比泄漏本身更危险（下一个维护者会相信注释）。
- **建议**：`aboutToDisappear` 里遍历 `cursorCache` 调 `bitmap.release()` 再 `clear()`；`applyCursorData` 替换 bitmap 时按引用计数释放（注意 HANDOFF 记录的「release 后回不去」教训——用 `Map` 引用计数而不是立即释放）。
- **工作量**：**S**

#### P2-5 会话页每 200ms 仍有 6~7 次同步 napi，且有无条件浪费调用【债务】
- **证据**：`pages/RemoteSessionPage.ets:965-995`：`refreshDisplaySize()`（:967，尺寸已知后早退，:686-688）+ `getToggleOption×3`（:971-973）+ `getImageQuality`（:976）+ `refreshCodecs`（:980，问过就早退）+ `getLastRemoteId`（:982）+ `getConnectStatus`（:984，**无条件调用**，而结果仅在 `!statusReported` 时使用，:985）。
- **影响**：约 35 次/秒的同步跨 N-API 调用；`getConnectStatus` 属于纯浪费（会话建立后永远不用）。真实机上有 IPC 成本。
- **建议**：`getConnectStatus` 移到「未连上」分支内；把 3 个 `getToggleOption` 合并成一次批量读（桥接侧加一个 `sessionGetToggles(names)`）；或改为事件驱动（核心本就会推 `update_quality_status` 这类事件）。
- **工作量**：**M**

#### P2-6 地址簿 reload 做了 2~3 倍重复 IO【债务】
- **证据**：`components/AddressBookTab.ets:225-256` `reload()`：`loadAddressBook()`（:227）→ `shapeOf()`（:985，逐 peer 调 `peerHasPassword()`，:1095）→ `favouritesOf()`（:1111）**再读一次** `loadAddressBook()`（:1117，再逐 peer `rowOf`/`peerHasPassword`）→ `recentOf()`（:1143）`loadStoredPeers` + 逐条 `peerHasPassword()`（:1155）。触发点：`aboutToAppear`（:193）、`peersRevision`（@Watch :96）、`saveEdit`（:462）——每次都是**同步**全量。
- **影响**：22 台设备约 60+ 次同步 napi + 2 次全量 JSON 解析，全部在主线程；`peersRevision` 每次连接都会 bump（`Index.ets:465`、`:373`）。
- **建议**：`reload` 只读一次 book 并把它传进 `favouritesOf()`/`recentOf()`；`peerHasPassword` 结果随 book 一次取回（或核心侧批量接口）。
- **工作量**：**M**

#### P2-7 Index 的两个 Tab 共用一个 `Scroller`【债务/潜在缺陷】
- **证据**：`pages/Index.ets:173`（`private shellScroller: Scroller` 单例）、`:1097`（`Scroll(this.shellScroller)`）、而 `buildScrollableTab(index)` 被 **tab0（`:1020`）与 tab2（`:1030`）各调一次**，即两个 `TabContent` 各自的 `Scroll` 共用同一个 `Scroller` 实例；同一个 scroller 还交给 `HdsNavigation.bindToScrollable([shellScroller, bookScroller])`（`:675`）。
- **影响**：一个 `Scroller` 同时绑定两个 `Scroll` 组件在 ArkUI 上语义未定义（谁生效取决于最后挂载），标题栏的收缩跟随可能在切 tab 后跟错列表；这也是「标题栏有时不收缩」类问题的常见来源。
- **建议**：按 tab 各建一个 `Scroller`，`bindToScrollable` 传数组（API 允许传多个）。
- **工作量**：**S**

#### P2-8 `openServerSettings()` 的 Promise 未被 catch，存在崩溃逃逸路径【缺陷（窄）】
- **证据**：`pages/Index.ets:435-442`（`async` 方法内 `this.serverSettingsDialogController.open()` 未 try/catch）；调用处 `:890`、`:1106`、`:1119` 都是 `this.openServerSettings();`（无 `.catch`）。HANDOFF 与 `Index.ets:477` 自己的注释都记录了「未处理的 rejection 会直接崩掉进程」。
- **影响**：`CustomDialogController.open()` 抛出时（例如控制器未完成绑定、页面临近销毁），异常变成未处理 rejection → 直接退出应用，而用户只看到「点设置就闪退」。
- **建议**：`open()` 包 try/catch（照 `:497-501` 的 `openPasswordDialog` 写法），调用处不 `await` 也可以安全。
- **工作量**：**S**

#### P2-9 i18n 缺口：英文语境下漏中文句、代码内硬编码英文标签【债务】
- **证据**
  - `resources/base/element/string.json` 有 `session_resolution`，`resources/en_US/element/string.json` **没有该键**（实测：base 244 键 / en 243 键，差集仅此一个）；该键被 `pages/RemoteSessionPage.ets:2576`、`:2630` 使用 → 英文系统下回落到 base 即**中文「分辨率」**。
  - 硬编码英文、未走资源：`pages/RemoteSessionPage.ets:2907`（`'Ctrl'/'Alt'/'Shift'`）、`:2966-2980`（`'Esc'/'Tab'/'Home'/'End'/'Del'/'Enter'`）、`:2388-2409`（`'FPS'/'Speed'/'Delay'/'Codec'/'Chroma'/'Bitrate'`）。
  - 已修正项（勿再按 HANDOFF 处理）：全仓检索 CJK 字符**只命中注释与版权头**，`AddressBookTab` 的「筛选/重命名/备注」等已全部资源化（`:811-816`、`:884-899`），`AccountService` 的 `message` 已全部 `$r()`（`:181-328`）——HANDOFF 下一步建议里「AddressBookTab 仍有多处硬编码中文」**已过时**。
- **影响**：英文/繁体用户会看到中文；技术名词（FPS/Delay）尚可接受，按键名（Home/End/Del）与修饰键（Ctrl）至少应进资源以便本地化。
- **建议**：补 `session_resolution` 的 en_US 条目（一个键）；把上列标签提成 `app.string.session_key_*`/`stat_*`；CI 加一个「键集合相等」检查脚本（本次审计用的 diff 脚本可直接复用）。
- **工作量**：**S**

#### P2-10 可访问性：触控热区低于平台最小值、资源令牌定义了却未用、部分可点元素无标签【债务】
- **证据**
  - 项目**自己定义了** `touch_target_min = 40vp`（`resources/base/element/float.json`），但全仓**零引用**（实测 float 23 键 / 20 被引用，未引用者含 `touch_target_min`、`font_headline`、`page_padding_min`）。
  - 低于 40vp 的可点元素：`pages/RemoteSessionPage.ets:2925` 特殊键 `.height(38)`（同一面板修饰键 `:2910` 为 40vp）；`pages/FileTransferPage.ets:745` 侧栏切换 `.height(38)`；`pages/LoginDialog.ets:139`、`pages/PasswordDialog.ets:129`、`:140` 为 `.height(42)`。刚好卡 40vp 的：`components/SessionToolbar.ets:177-178`、`:217`、`:245-246`（会话页最常用的 5 个图标按钮）、`pages/FileTransferPage.ets:677/698/715`、`components/AddressBookTab.ets:571`（搜索框）。
  - 无 `accessibilityText` 的可点元素：`components/AddressBookTab.ets:598-639` 标签筛选片（`Row().onClick`，内部 `Circle` 装饰点也未 `accessibilityLevel('no')`，与 `PeerCard.ets:151-165` 的写法不一致）；`components/AddressBookTab.ets:822-835` 侧滑「重命名/备注」按钮（`Text` + `onClick` 只有文字，尚可）；`components/AddressBookTab.ets` 全文 `accessibilityText` 0 处、`accessibilityLevel` 0 处（对比 `RemoteTab` 3+1+4、`PeerCard` 2+2）。
- **影响**：无障碍测试项（应用市场/鸿蒙无障碍规范）不合格；40vp 是平台下限，38vp 已低于下限，手指命中率下降（会话键盘面板恰恰是手指最密的区域）。
- **建议**：把 `touch_target_min` 提为 44vp 并全量替换 `.height(40/38)`；给标签片与侧滑按钮补 `accessibilityText`，装饰 `Circle` 补 `accessibilityLevel('no')`；加一条 lint 规则禁止可点元素 < 40vp。
- **工作量**：**M**（机械但面广）

#### P2-11 巨型文件与职责混杂（维护性）【债务】
- **证据**：`pages/RemoteSessionPage.ets` 2,997 行：常量区（:34-137）、10 个 interface（:147-266）、**47 个 `@State`**（:302-535 与 :1458 等处分段声明）、输入/光标（:359-1429）、缩放（:1515-1632）、窗口副作用（:2298-2362）、8 个 sheet builder（:1937-2880）、键盘面板（:2888-2942）。`pages/Index.ets` 1,158 行同时承担路由（:615-645）、转场（:564-571）、三个对话框控制器（:254-328）、shell 布局（:667-748）、菜单/sheet（:783-1002）。`components/AddressBookTab.ets` 1,172 行同时做数据整形（:985-1172 纯函数）、筛选（:334-402）、对话框（:406-467）、列表与标签行（:480-878）。
- **影响**：任何一处状态改动都要通读近 3,000 行（HANDOFF 自己记录「4 个 bug 是前面的修复引入的」）。`RemoteSessionPage` 的单次 build 成本也直接由文件规模决定（与 P1-3/P2-1 相乘）。
- **建议**（分步、可独立上线，每步都能编译验证）：
  1. 抽 `session/SessionInputController.ets`：`handleThumb*`、手势状态机、`cursorFeed`/`cursorCache`（约 :359-1429，减 ~500 行）；
  2. 抽 `session/SessionDisplayController.ets`：`applyZoom/commitZoom/pushDisplayScale/chooseDisplayMode/currentScalePercent`（:1515-1632 + :2266-2276）；
  3. 抽 `session/SessionWindowEffects.ets`：`holdScreenOn/releaseOrientation/applyOrientation/applyFullscreen`（:2298-2362，顺带修 P1-5）；
  4. 抽 `session/EchoSheets.ets`（8 个 sheet builder + `buildChoiceSheet` + `sheetHeight`，:1937-2880）；
  5. `AddressBookTab` 把 :985-1172 的纯函数搬到 `common/AddressBookShape.ets`（同时可单测）；
  6. `Index` 把三个 `CustomDialogController` 与 `beginConnect/beginFileTransfer/handlePasswordVerified` 搬进 `pages/ShellController.ets`。
- **风险**：① `@State` 数量多、跨文件后需改成 `@Link`/回调，容易漏传 → 建议**一次只搬一块并真机过一轮**（DEV_STANDARD §3 分层验证）；② `build()` 里大量 `this.xxx()` 调用，搬动时 `@Builder` 只能有一个根节点（坑 17）；③ 搬迁会改变 UI 元素的挂载顺序，`zIndex/hitTestBehavior` 那 4 处真机教训（:1662-1667、:1781-1808、:1901-1907）必须逐条复核；④ 不要顺手改行为（DEV_STANDARD §6）。
- **工作量**：**L**（按上面 6 步拆，每步 S~M）

#### P2-12 无自动化测试（0 个测试文件）【债务】
- **证据**：`entry/src` 下无 `ohosTest`/`test` 目录（实测目录树只有 `main/ets`、`main/resources`、`main/types`）；`TESTING.md` 存在但描述的是手工/脚本验证。对比：Rust 侧有 10 个宿主单测（HANDOFF §1 提到 `blit.rs`），ArkTS 侧 13,000 行**零**单测。
- **影响**：P0-1 这种纯算术缺陷本可被一个单测抓住；每轮「改完只能上真机」的成本与回归风险都由此放大。
- **建议**：建 `entry/src/test/`（Hypium）+ 把下列纯函数集中到 `common/` 后逐个覆盖（清单见 §5）。最低优先级是 UI，最高是坐标映射与筛选。
- **工作量**：**M**（先覆盖 §5 前 4 项约 S）

#### P2-13 错误日志普遍 `JSON.stringify(e)` → 记成 `{}`【债务（诊断）】
- **证据**：57 处（`pages/RemoteSessionPage.ets:650/751/846/889/954/992/1193/2304/2323/2341/2357`、`pages/Index.ets:339/342/345/419/439/480/500/546/585/595`、`platform/AccountService.ets:198/299` 等）；正确的写法只有 `components/AddressBookTab.ets:934-946` 的 `messageOf()`（并在本文件 :243-464 用了 8 次）。DEV_STANDARD「必须知道的坑」第 11 条正是这条，且 DEV_STANDARD §4 要求「诊断优先于修改」。
- **影响**：真机出问题时日志里只剩 `{}`，等于没有日志；这与「不许连续猜两次」的规范直接冲突。
- **建议**：把 `messageOf` 提到 `common/Errors.ets` 并导出，全量替换 57 处；`catch (e)` 的形参在 ArkTS 里是 `Object`，函数签名保持 `messageOf(e: Object): string` 即可（含 `Error` 与非 `Error` 两条分支）。
- **工作量**：**M**（机械替换，可用正则+人工复核）

---

### P3

| # | 条目 | 证据 | 现状/影响 | 建议 | 量 |
|---|---|---|---|---|---|
| P3-1 | 会话页两个方法**零调用** | `pages/RemoteSessionPage.ets:2234 openQualitySheet()`、`:2247 openDisplaySheet()` | 质量/显示 sheet 实际由工具栏回调直接 `activeSheet = 'quality'/'display'`（`:1866`、`:1869`）打开，这两个「打开前从核心读回 customQuality/customFps」的方法从未执行 → 自定义画质面板显示的是上次的本地值 | 删掉，或把 `openQualitySheet` 的读取逻辑并进 `onQualitySheet` 回调（推荐后者：那 3 行读取是真有用的） | S |
| P3-2 | 地址簿两个方法/一个 Builder **零调用** | `components/AddressBookTab.ets:727 buildActiveFilters()`、`:793 activeFilterCount()` | 注释自己写了「strip of removable 'active filter' chips … is gone」，实现留在文件里；`AppliedFilter` 接口/`clearFilter`（:798）只服务于它 | 删 `buildActiveFilters`+`activeFilterCount`+`clearFilter`+`AppliedFilter`（`activeFilters()` 仍被空态判断使用，保留） | S |
| P3-3 | `VideoSurface.attachIfNeeded()` 零调用 | `components/VideoSurface.ets:404` | 组件内部 `attach()` 已由 `onLoad`/`onSurfaceChanged` 调用 | 删 | S |
| P3-4 | `CursorFeed.hide()` 零调用 | `components/RemoteCursor.ets:115-121` | 光标永不隐藏（`visible` 用 `@Prop` 实现）；`hide()` 是残留 | 删，或接上「点画面即隐藏光标」 | S |
| P3-5 | `ClipboardSync.isRunning()` 零调用 | `platform/ClipboardSync.ets:99-101` | — | 删 | S |
| P3-6 | `ConfigManager.removeRecentPeer/clearRecentPeers` 零调用 | `platform/ConfigStorage.ets:340-349`、`:331-338` | 二者都是「读-改-写」，注释已警示并发丢更新（`:322-330`），且现在无人调用 | 删（等有 UI 需求时按「一次写空表」的思路重做） | S |
| P3-7 | 桥接 10 个导出**无调用者** | `platform/RustDeskBridge.ets:226 getAppName`、`:231 isUsingPublicServer`、`:251 getStoredPeers`、`:460 peerExists`、`:512 getAsyncStatus`、`:790 setSurfaceSize`、`:966 confirmOverrideFile`、`:1142 isSessionRecording`、`:1152 peerGetSessionsCount`、`:1157 getNextTextureKey` | 与 HANDOFF 记录的「删掉没人读的 `peerGetSessionsCount` 每轮调用」同源：调用点删了，转发层留下（`getStoredPeers/setSurfaceSize/isSessionRecording` 全仓 0 命中） | 成批删（三层一致性检查的导出数会从 107 降到 ~97，`build_bridge.ps1` 末尾的期望值需同步更新） | S |
| P3-8 | **整模块死代码**：`FilePickerBridge`、`ScreenCaptureBridge` | `platform/FilePickerBridge.ets`（38 行）、`platform/ScreenCaptureBridge.ets`（53 行）；实例化于 `entryability/EntryAbility.ets:43-44`，`pickFiles()`/`startCapture()` 全仓无调用，只有 `onDestroy` 里的 `isRunning()`（`:163`） | 104 行完全不产生价值的模块 + 一个只在销毁时判空的 `@State` 无、字段 | 随「文件传输 UI / 远程截图」功能落地时再建；在此之前删除或在 EntryAbility 里注释说明为何保留 | S |
| P3-9 | `ClipboardBridge` 的剪贴板监听**不可达** | `platform/ClipboardBridge.ets:57-67`（只有传入 callback 才 `board.on('update')`）、`:106-117` `notifyClipboardUpdate`；唯一调用 `init()` 的地方 `entryability/EntryAbility.ets:45` **不传 callback** | 订阅分支与回调链路永不执行；若将来有人传 callback，`off('update')` 也没实现（监听器会跨页面积累） | 删除不可达分支（剪贴板同步是轮询实现，`ClipboardSync` 已覆盖需求）；或在 `init` 里保存 listener 并在 `onDestroy` 里 `off` | S |
| P3-10 | `SessionToolbar` 三个 `@Prop` 回调**从未被组件调用** | `components/SessionToolbar.ets:49 onQuality(value)`、`:54 onDisplayMode(mode)`、`:55 onDisplayScale()`；页面照常在 `pages/RemoteSessionPage.ets:1862/1871/1874` 传入 | 死接线：读者会以为工具栏能直接选画质/模式 | 删除三个 prop 与页面的三个传参；或让菜单真正调用它们 | S |
| P3-11 | 悬空注释/JSDoc 与被删除字段的残骸 | `pages/RemoteSessionPage.ets:411-412`（「Whether the gesture that just ended was a drag…」后无字段）、`:428`（「Whether the input path's state has been written to the log yet.」后无字段）、`:1460-1472`（同一条注释写了两遍）、`:2079-2090`（`sheetHeight()` 里 `'resolution'` 分支与默认分支返回值相同，冗余）；`components/VideoSurface.ets:189`（「Fractions of a remote pixel…」悬空）、`:416-428`（三段 JSDoc 挂在 `isSecondTap` 之前但描述的是被删的 `handleTouch`）；`pages/Index.ets:65-75`（两个注释头后面没有常量，`SEARCH_BAR_HEIGHT`/`SEARCH_BAR_TOP_INSET` 已移走） | 误导性最强的是 `Index.ets:65-75`（读者会以为 `CONTENT_TOP_INSET` 之外还有搜索栏高度） | 清理悬空注释；`sheetHeight()` 合并两个返回 `MEDIUM` 的分支 | S |
| P3-12 | 魔法数重复且未走令牌 | `pages/Index.ets:63 CONTENT_TOP_INSET=136` 与 `components/AddressBookTab.ets:117 contentTopInset=136`；`pages/Index.ets:1088` 与 `:1137` 的 `104`、`components/AddressBookTab.ets:106` 的 `104`；`Index.ets:1049` 的 `{260,320,420}`；`RemoteSessionPage.ets:1485/1498-1500` 的 `8`/`+8`；`FileTransferPage.ets:614/625/745/843` 的 `44/38/40` | `float.json` 已有 `row_height=52`、`field_height=48`、`control_height=40`、`space_*`，代码里仍写裸数字；两处 104/136 必须手工同步，改一处就会露出「半截空白带」 | 把 136/104 提为 `resource`float 或 `common/Layout.ets` 常量；`.height(48)` 等换成已有令牌；`fontSize` 已经 100% 走 `app.float.*`（这点做得好，保持） | S |
| P3-13 | 会话 ID 生成用 `Math.random()`，且**两份实现重复** | `pages/RemoteSessionPage.ets:601-615`、`pages/FileTransferPage.ets:229-243`（逐字符相同的 v4 UUID 拼装） | 会话 id 只在本机/核心内唯一，不参与鉴权，故不是安全问题；但两份副本将来一定漂移（改版本位、改大小写只改一边） | 抽 `common/Uuid.ets` 单份实现（顺带可单测 v4 布局与位掩码：`bytes[6]&0x0f|0x40`、`bytes[8]&0x3f|0x80`） | S |
| P3-14 | 类型戏法与多态字符串字段 | `pages/FileTransferPage.ets:854`（`typeof this.status === 'string' && (this.status as string).length > 0`）；`pages/RemoteSessionPage.ets:343`（`fail(event.err as ResourceStr)` 把核心英文原文当资源串） | `ResourceStr = Resource | string` 的联合被 `typeof` 手工拆开，属 ArkTS 反模式；核心英文错误直显给用户（未走 `translateCore`） | 统一用「`statusIsError` + 文案来源标记」两个字段表达（页面已在 `statusIsError` 上做过同样的事，`RemoteSessionPage.ets:311`），文案走 `translateCore()` | S |
| P3-15 | `hilog` 域固定 `0x0000` | 全部 20 个文件的 `const DOMAIN = 0x0000` | 与系统其它应用共用域，过滤日志困难 | 申请/约定一个业务域（如 `0xRD00`）集中定义到 `common/Log.ets` | S |
| P3-16 | 文档漂移（详见 §6） | `HANDOFF.md:293`、`PLAN.md:207`、`components/RemoteTab.ets:184`、`DEVICE_TESTS.md:159` | 见 §6 | 见 §6 | S |

---

## 三、10 项审计逐条结论

### 1. 巨型文件与可维护性 → **P2-11**
应抽离的职责与行号边界（六块，顺序即建议顺序）已列在 P2-11；`RemoteSessionPage` 里最该先动的是「窗口副作用」（`:2298-2362`，只有 4 个方法，搬走成本最低且顺手修 P1-5）。风险点（`zIndex`/`hitTestBehavior` 的 4 处真机教训、`@Builder` 单根、`@State`→`@Link` 传递）也列在同一处。

### 2. 状态与重渲染正确性 → **P1-3（P0 级根因）、P2-1、P2-2、P2-3**
- 逐帧/逐事件重建的三条已定位：`pinchPreview`（每 gesture update）、`stats`（1/s）、`progress`（每进度事件）。
- **做得对的**：`cursorX/cursorY/cursorKnown` 已从 `@State` 改成普通字段并用 `CursorFeed` 命令式推送（`RemoteSessionPage.ets:369-380`，注释把教训写清了）；手势状态全是普通字段（`VideoSurface.ets:226-237`）；`RemoteCursor` 只重绘脏矩形（`RemoteCursor.ets:246-309`）。这三处是 HANDOFF 教训真正落地的地方。
- **定时器**：拆分（20ms 事件 / 200ms 设置）已落地（`:44-51`、`:546-551`）；`aboutToDisappear` 成对清理且带守卫（`:561-574`）——**清理是正确的，缺的是后台暂停**（P1-1）。
- `onPageShow/onPageHide` 全仓 **0 处**；`aboutToAppear/aboutToDisappear` 在 6 个组件里成对（`RemoteSessionPage`、`AddressBookTab`、`RemoteTab`、`FileTransferPage`、`Index`、`VideoSurface`/`RemoteCursor` 局部），**没有发现只写一半的**。
- `@Observed/@ObjectLink` **零使用**：`groups/favourites/recent` 都以整体数组替换刷新（`AddressBookTab.ets:230-233`），因此每次 reload 都是全列表重建——当前数据量（22 台）可接受，若地址簿到数百台需换 `@Observed`+`ObjectLink` 或 `LazyForEach`。

### 3. 内存与泄漏 → **P2-4（光标 PixelMap）、P3-4、P3-9**
- `XComponent` surface 生命周期**处理到位**：`onSurfaceCreated/onChanged/onDestroyed` 三件套齐全（`VideoSurface.ets:83-99`、`:260-284`），销毁时 `videoDetach()` + `input=null`（`:277-283`）；`attachWith()` 幂等（`:370-401`）。
- `emitter`/`board.on` 只有 1 处注册（`ClipboardBridge.ets:61`）且不可达（P3-9）；`mediaquery` 监听有 disposer 且被调用（`Breakpoint.ets:103-124` + 5 个组件的 `stopObservingBreakpoint`）。
- `setInterval` 共 7 处，全部有对应 `clearInterval`；`setTimeout` 仅 `zoomCommitTimer` 一处，两处清理（`:1570`、`:1572` 自清、`:1586`）。
- napi 回调注册：无（本项目是 ArkTS 轮询核心，不做回调注册），因此没有「回调闭包持有页面」类泄漏。
- **无 `image.PixelMap.release()`**（P2-4），`Buffer`/`ArrayBuffer` 都是局部变量。

### 4. 错误处理 → **P2-13（日志）、P2-8（崩溃逃逸）、P2-3（交互）**
- 覆盖率其实很高：`try/catch` 与 `.catch()` 遍布（实测 `catch (` **139 处**、`JSON.stringify/parse` **95 处**），`beginSession`（`RemoteSessionPage.ets:623-653`）、`pollEvents`（`:906-956`）、`pollSettings`（`:965-995`）、`aboutToAppear` 启动读（`Index.ets:338-346`）都成对防护；`JSON.parse` 后普遍有 `=== null || typeof !== 'object'` 守卫（`:1074`、`FileTransferPage.ets:271`），这正是坑 12/坑 4 的落地。
- 缺口：① `openServerSettings`（P2-8）；② `AddressBookTab.showEditDialog()`（`:435-452`）里 `new CustomDialogController(...).open()` 未 guard（同 P2-8 类，窄）；③ `RemoteSessionPage` 65 处 `JSON.stringify(e)`（P2-13）；④ 核心返回的英文错误直接当 UI 文案（P3-14，`:343`）；⑤ `coreMessage` 对「是 JSON 但无 `name` 字段」（核心的 `{"status_num":N}` 那类）会**把原始 JSON 显示到状态行**（`:790-809`：非 `msgbox` 返回 null，但 `box.name === undefined` 时掉到 `:809` 返回原文）——坑 26 修了 `msgbox` 分支，这一类漏了。
- `-1`/空数组/null：`getCustomQuality` 返回 `[q,fps]` 用 `[0]/[1]` 判 >0（`:2237-2242`）；`displaySize()` 返回 `undefined` 且有守卫（`RemoteInput.ets:199-205`）；`Object.keys` 前有 `?? {}`（`AddressBookTab.ets:1005`）。数组下标访问在 `for` 循环里是安全的（未用 `[i]` 直取可空元素）。

### 5. 线程/阻塞 → **P1-2（同步目录 IO）、P2-5（同步 napi 频率）**
- 全部同步 napi 调用点（`native.*Sync` 语义）分类：
  - **UI 线程上的真 IO**：`sessionReadLocalDirSync`（`RustDeskBridge.ets:897` → `FileTransferPage.ets:389`）——**P1-2**。
  - **UI 线程上的轻量状态读**：`mainGetOptionSync`（`ConfigStorage.ets:147-150`，启动 4 次）、`getDisplaySize`（`VideoSurface.ets:672`，每手势 1 次，`:666-671` 已做「一次手势读一次」的优化）、`getMyId/getTemporaryPassword/getCoreVersion...`（`RemoteTab.ets:119-120`、`SettingsTab.ets:74-78`，各一次）。
  - **高频**：`pollSettings` 的 6~7 次/200ms（P2-5）；`AddressBookTab.reload` 的 60+ 次（P2-6）；`pollUiEvents` 50 次/秒（`RemoteSessionPage.ets:908`）。
- 没有发现 `await` 包着同步 IO 的假异步，也没有在 `build()` 里做 IO（`AddressBookTab` 的整形全在 `reload()`，`:882-983` 的注释明确说了理由；`PeerCard`/`SettingsTab` 的 `build()` 只读 state）。

### 6. 死代码与重复 → **见 §4 + P3-1~P3-13**
- `DevicesTab.ets`：**文件已不存在**（见 §4.1）。
- 重复实现：UUID 两份（P3-13）；`formatId()` 在两个入口各调一次（`Index.ets:455`、`RemoteTab.ets:251`，不构成缺陷）；`messageOf` 只有一份却只服务一个文件（P2-13）。
- 魔法数：P3-12；重复常量 `ROW_GAP=12`/`LIST_GAP=12`/`space_md=12` 三处同值不同源（`AddressBookTab.ets:40`、`SettingsTab.ets:39`、`float.json`）。

### 7. 硬编码 → **P2-9（i18n）、P2-10（尺寸 a11y）、P3-12（令牌）**
- **中文 UI 字面量：0 处**（CJK 检索仅命中注释）——HANDOFF 的对应条目已过时，这一轮已资源化。
- 颜色：**31/31 全部走 `$r('app.color.*')`**，且 base/dark 各 38 键**完全对齐**（实测差集为空），无硬编码色值（`RemoteCursor.ets:331/334` 的 `'#FFFFFF'/'#000000'` 是手绘回退箭头，属画布绘制而非主题色，可接受但建议令牌化）。
- 字号：**100% 走 `app.float.*`**（无 `.fontSize(数字)`）。
- 宽高/间距：仍有 54 处裸数字（实测 `.width/.height(数字)` **54 命中**），折叠屏/平板溢出风险点：`Index.ets:1049` 的 `barWidth { smallWidth: 260 }`（窄 260vp 页签栏 + 折叠屏 320vp 半展开时按钮文字会挤）；
  `RemoteSessionPage.ets:1759-1760` 用 `'100%'`（正确）；`FileTransferPage.ets:656` 用 `constraintSize(maxWidth)`（正确，折叠屏适配已考虑）。
- 结论：**本项目在折叠屏适配上的写法是对的（maxContentWidth + breakpoint + '100%'）**，真正的溢出风险来自「写死的 38/40vp 高度 + 中文/英文文案长度差异」（切英文时 `modeButton` 的 `Touch mode`/`Mouse mode` 更宽，`SessionToolbar.ets:210-218` 在 compact 下隐藏文字，非 compact 且宽度 600vp 时可能挤出——属 P2 观察项）。

### 8. ArkTS 规范 → 基本干净（**P3-14** 是唯一类型戏法）
- `any`/`unknown`：**0 处**（检索仅命中注释里的英文单词）。
- 静态方法内 `this`：**0 处**（`AccountService.ets:34-36` 注释说明这是刻意规避的；`ClipboardSync/ConfigManager/ClipboardBridge` 的 `getInstance()` 只碰静态成员）。
- 索引类型/按下标访问属性：`Record<string, T>` + `map[key]` 是 ArkTS 允许的写法，全仓 20+ 处均配 `?? 默认值`（`AddressBookTab.ets:685`、`RemoteSessionPage.ets:1157`）。
- 对象字面量类型标注：**接口全声明**（`MouseMessage`、`ChoiceRow`、`SessionEvent`、`MenuItemOptions`、`ChipGroupItemOptions` 等），无裸字面量传给未声明类型；`PeerCard.ets:197` `bindMenu(this.menuItems)` 的 `MenuElement[]` 有类型。
- 唯一违规感强的是 `FileTransferPage.ets:854` 的 `typeof` + `as`（P3-14）。
- `codelinter` 未运行（无审批权限执行构建工具），以上为静态检索结论。

### 9. 可访问性 → **P2-10**
- 分组/装饰覆盖：`RemoteTab`（3 文本 + 1 `level('no')` + 4 group）、`PeerCard`（2 + 2）、`SessionToolbar`（3 + 1 + 1）、`RemoteSessionPage`（3 + 1）——**首页/列表/会话栏是达标的**（HANDOFF 真机 `dumpLayout` 也验证过 `Column '本机设备 ID, 193 043 126 0'` 合成为一条）。
- 明显缺口：`AddressBookTab`（0/0/0）；`FileTransferPage` 3 个纯图标按钮都有 `accessibilityText`（`:681`、`:702`、`:719`），但侧栏切换与「下载/上传」按钮靠可见文字兜底、无朗读标签；四个对话框（`LoginDialog`/`PasswordDialog`/`ServerSettingsDialog`/`PeerTextDialog`）均 0，靠按钮文字兜底，可接受但建议给「确定/取消」加 `accessibilityText` 以免与系统 `OK/Cancel` 冲突。
- 触控热区：见 P2-10（38vp×2、42vp×3、40vp×9 恰好下限）。
- 对比度：深色下 `bg_card #262626` 与 `text_secondary` 的比值未实测（无真机），`color.json` 未提供对比度工具；建议把 `text_hint/input_placeholder` 这类最浅的色号单独过一遍 WCAG AA（`PeerCard.ets:137` 用它画副标题，12fp 小字风险最高）。**静态审查，需截图取色确认。**

### 10. 测试缺口 → **P2-12 + §5 清单**

---

## 四、死代码确认清单

### 4.1 `DevicesTab.ets` —— **确认已不存在（已被删除），但残留未清**

| 检索 | 结果 |
|---|---|
| 文件 | `entry/src/main/ets/**/DevicesTab.ets` **不存在**（全仓 `Get-ChildItem -Filter DevicesTab*` 无结果） |
| 代码引用 | **0 处 import / 0 处组件使用**（`.ets/.ts/.json/.json5` 全量检索） |
| 残留引用 | `components/RemoteTab.ets:184`（注释「Guarded like DevicesTab's identical call」——指向不存在的文件，误导）；`PLAN.md:207`（计划里仍列该组件）；`HANDOFF.md:293`（坑 25「`DevicesTab.ets` 是死代码」**已过时**，应改为「已删除」） |
| 残留资源 | `resources/base/element/string.json` 与 `en_US` 里仍有它的 6 个键：`devices_title`、`devices_empty`、`devices_empty_hint`、`devices_clear_all`、`devices_delete`、`peers_count`（均在「定义但无人引用」的 31 个键里） |

**建议**：更新 `HANDOFF.md:293` 与 `PLAN.md:207`；删 `RemoteTab.ets:184` 的类比；删 6 个资源键。

### 4.2 未引用的资源键（实测）

- **字符串 31 个**（base 244 / en 243，引用 213）：
  `entry_desc`、`EntryAbility_desc`、`EntryAbility_label`（**这 3 个在 `module.json5`/`app.json5` 里用，勿删**）、`status_offline`、`home_server`、`peers_count`、`devices_title`、`devices_empty`、`devices_empty_hint`、`devices_clear_all`、`devices_delete`、`settings_login`、`settings_server_configure_hint`、`session_target`、`session_core_status`、`session_idle`、`session_last_remote`、`session_peer_sessions`、`session_pending_title`、`session_pending_body`、`common_retry`、`peer_rename`、`peer_rename_hint`、`peer_note`、`peer_note_hint`、`peer_remove`、`peer_saved`、`peer_save_failed`、`peer_remove_confirm`、`ab_all_books`、`session_keyboard_hide`
  → 扣除 3 个描述键：**28 个可删**（其中 `peer_*` 一组是 `address_book_*` 的旧同义键，属重复资源）。
- **颜色 7 个**：`start_window_background`、`brand_pressed`、`brand_disabled`、`bg_card_pressed`、`status_online_bg`、`status_offline_bg`、`warning`（`danger` 已在用，`warning` 没人用）。
- **float 3 个**：`font_headline`、`touch_target_min`、`page_padding_min`（后两个尤其可惜，见 P2-10）。
- **缺失键 1 个**：`session_resolution` 缺 `en_US`（P2-9）。

### 4.3 无调用者的导出 / 方法 / 模块

- 桥接函数 10 个 → **P3-7**（逐一验证过「仅定义处出现」）
- 组件内方法 5 个 → **P3-1/2/3/4/5**
- 配置方法 2 个 → **P3-6**
- 整模块 2 个 → **P3-8**
- 不可达链路 1 条 → **P3-9**
- 死接线 3 个 prop → **P3-10**

---

## 五、测试缺口：最值得补的纯逻辑单测（按性价比排序）

> 全部是**现成的纯函数/近似纯函数**，不需要设备、不需要 mock 系统服务，最适合先做。当前 ArkTS 侧 0 个测试文件。

| # | 目标 | 现状位置 | 断言要点 | 能抓住的缺陷 |
|---|---|---|---|---|
| 1 | `desktopScale/desktopRect/toRemotePoint/toRemoteDelta` | `platform/RemoteInput.ets:97-172`（已 `export`） | ① FIT/FILL/ORIGINAL/CUSTOM 四模式下 `rect.w` 应等于「渲染器实际画出的 vp 宽度」；② `density=3`、`CUSTOM=100` 时 `rect.w === display.width/3`；③ `toRemotePoint` 圆点/边角往返；④ `toRemoteDelta` 与 `toRemotePoint` 的一致性（同一 rect，`Δ` 与点映射的斜率必须相同） | **P0-1**，一个用例即可拦住 |
| 2 | `Breakpoint.atLeast/usesSideNavigation/pagePadding/maxContentWidth` | `common/Breakpoint.ets:40-86`（已 `export`） | 四个档位边界值（599/600/839/840/1439/1440）；`pagePadding` 单调不减且 ≥16 | 折叠屏/平板断点回归 |
| 3 | 地址簿整形与筛选 | `components/AddressBookTab.ets:985-1172`（`hitsTags/splitIds/argbToHex/parseTagColors/shapeOf/rowOf`，目前是文件私有） | `hitsTags` 的「并集语义 + untagged 折叠」（`:1037-1058` 的注释就是 4 条规则）；`argbToHex` 负数→`#RRGGBBAA`（`:1076-1081` 的 `>>>0` 是为此写的）；`splitIds` 空串/尾部逗号；`shapeOf` 缺 `id` 的 peer 被丢弃（`:1019`） | 筛选/颜色回归；`>>>0` 这类边界 |
| 4 | 文件传输的纯字符串逻辑 | `pages/FileTransferPage.ets:83-107`（`joinPath/formatSize`）、`:416-435`（`separatorOf/goUp`） | Windows `C:\` 根、尾部分隔符、`\\`/`/` 混用、`C:\Users\me` 上跳、`formatSize` 的 1023/1024/1TB 边界 | 文件传输「进不去/退不出目录」类回归 |
| 5 | 滚动手势状态机（可提取） | `components/VideoSurface.ets:989-1002`（`accumulateScroll`，符号翻转 + 余数累积） | 累加 100 个 `0.9vp` 位移应产生与 90vp 相同的 notch 数（余数不丢）；符号与「手指上滑=内容下移」一致 | 方向反了（HANDOFF 记录过两次）、慢滑「滚不动」 |
| 6 | 核心事件解析 | `pages/RemoteSessionPage.ets:790-810`（`coreMessage`）、`:819-825`（`isPasswordChallenge`）、`:1077-1099`（`handleSessionEvent` 分派） | `msgbox`/无 `name` 的 JSON/纯字符串/`null`/数字 五种输入的输出；5 种 password 类型 | **P2-13/§3.4⑤**（把 JSON 印到状态行） |
| 7 | 主题/语言解析 | `platform/RustDeskBridge.ets:603-622`（`deviceLanguage`） | `zh-Hans-CN→zh-cn`、`zh-Hant-TW→zh-tw`、`en-US→en`、空 tag→'' | 繁体误判成简体 |
| 8 | UUID v4 生成 | `pages/RemoteSessionPage.ets:601-615`（建议抽到 `common/Uuid.ets`） | 长度 36、版本位 `4`、变体位 `[89ab]`、1000 次的分布不重复 | P3-13 重构的守门测试 |

实现建议：`entry/src/test/`（Hypium，`@ohos/hypium`）——第 1~4 项属于 `LocalUnit`，可在 DevEco 里点一下就跑；第 5~8 项需要先把函数从 `.ets` 私有区搬到 `common/`（与 P2-11 拆分合并做，一次搬动一次测）。

---

## 六、文档漂移（代码与 HANDOFF/PLAN/DEVICE_TESTS 不一致，建议同步）

| # | 文档说法 | 代码实际情况 | 建议 |
|---|---|---|---|
| D1 | `HANDOFF.md:293` 坑 25：`DevicesTab.ets` 是死代码，要么删要么补齐 | **文件已删**，只剩注释/计划/资源残留 | 改写为「已删除」，清 `PLAN.md:207`、`RemoteTab.ets:184` 与 6 个资源键 |
| D2 | `HANDOFF.md:220-222` 下一步：`AddressBookTab` 仍有多处硬编码中文，`AccountService` 的 `message` 同理 | **全部已资源化**（CJK 检索 0 处 UI 字面量；`AccountService.ets:181-328` 全 `$r()`） | 删该条；改列真正剩下的 P2-9（`session_resolution` 缺 en_US + 三组英文标签：修饰键 / 特殊键名 / 质量监视表头） |
| D3 | `HANDOFF.md:58-61` 第二轮：CursorFeed 已解决「每 move 重建整页」；「手势中不碰 state」 | 指针位置确实改好了（`cursorX/Y` 是普通字段）；但**捏合预览 `pinchPreview` 仍是 `@State` 且每事件写**（`RemoteSessionPage.ets:1555`） | 更新该条，并保留 P1-3 为待办 |
| D4 | `HANDOFF.md:46`：设置读 200ms「十次 napi」 | 现在约 6~7 次（`getConnectStatus` 仍是无条件浪费） | 顺手修 P2-5 后更新数字 |
| D5 | `DEVICE_TESTS.md:159` 用例 53「静置 4s 后点一下画面，工具条回来」 | 代码**已取消**「触摸画面唤回」（`RemoteSessionPage.ets:1709-1711`），唯一入口是右上角悬浮钮（`:1642-1696`、`DEVICE_TESTS.md:182`） | 删/改用例 53，避免下一轮按旧用例测出「失败」 |
| D6 | `RemoteSessionPage.ets:1663-1667` 注释：handle「真机上点不动」 | `HANDOFF.md:89` 真机记录「悬浮钮可点 ✅ 通过」 | 代码注释过时，删掉那三行（否则会诱导下一次重构去改 zIndex） |
| D7 | `RemoteSessionPage.ets:1332-1339` 注释：光标位图「会话结束时释放」 | **无任何 `release()`**（P2-4） | 要么补代码，要么改注释——二者必须一致 |
| D8 | `components/VideoSurface.ets:984-988` 注释：notch 是 40vp | 常量 `SCROLL_NOTCH_VP = 20`（`:48`，HANDOFF 记录了从 40 调到 20） | 改注释 |
| D9 | `HANDOFF.md:399-400`：三层导出数 107=107=107 | 若按 P3-7 清理 10 个死导出，需同步改 `build_bridge.ps1` 的期望值与本章节 | 与 P3-7 一起做 |

---

## 附：建议的真机复核清单（30 分钟内可跑完，均针对本文档的 P0/P1）

1. **P0-1**：进会话 → 点画面四角测试（FIT 基准）→ 捏合到 ~200% → 再点四角可见按钮 → 切「原始尺寸」→ 再点。判据：指针落点与手指偏差应 < 20 远端像素；若约 3 倍偏差，即 confirms P0-1。
2. **P1-1**：进会话 → 按 Home 键（或切到设置）→ 用 `hdc shell hidumper -s 1215 -a batteryinfo` 前后对比 / 或看 `hdc shell hilog` 里 `RustDeskSession` 的 20ms 轮询是否继续 → 回前台看是否断连（不应断）。
3. **P1-3**：会话中往复捏合，用 `performance_start_trace`（DevTools）或用 `hdc shell hidumper -s 4600 -a perf` 观察掉帧；对比「捏合时」与「静置时」的 jank 帧数。
4. **P1-5**：会话内开「全屏」→ 退出会话 → 看地址簿顶部是否还有状态栏。
5. **P1-2**：文件传输 → 切「本地」→ 打开 `/storage/Users/currentUser` 或 `Download`（先塞 3000 个文件）→ 看点击到列表出现的延迟与是否卡帧。
6. **P2-10**：开系统读屏（无障碍）走一遍地址簿标签行与文件传输页；用 `uitest dumpLayout` 检查可点节点 `width/height` 是否 ≥ 40vp。
