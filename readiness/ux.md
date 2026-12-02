# RD远控 UI/UX 规范符合度与多设备形态适配评估

> **静态审计**：源码 + SDK 类型声明（`hms/ets/api/@hms.hds.*`）+ harmony-next 离线文档 + 仓库设计文档。
> **未连接真机**：本会话 `hdc` 不可执行（`hdc : 无法将"hdc"项识别为 cmdlet…`，`hdc list targets` 无输出），
> 因此**本文不含任何真机视觉/动效验证结论**，也不代表已通过官方 UX 检测（`ux_audit_pipeline` 等需真机/截图的手段一律未跑）。
> 凡引用"实测"之处，均标注来源为本仓库 `HANDOFF.md` 的历史记录，而非本次复测。
> 仓库：`D:\Users\USER220350\DevecostudioProjects\rustdesk-ohos`（`com.wenbin.rdremote` 1.5.0/10500，`deviceTypes = phone / tablet / 2in1`）。

---

## 一、结论：距离"上架级 UI"还差多少

**结论：手机竖屏形态已经接近"规范内自洽"的应用；一旦离开手机竖屏（平板、折叠屏展开、2in1、横屏），
UI 会掉到"能用但形态明显不对"这一档。整体距上架级 UI 约 一次中版本 UI 专项（约 2–3 周 / 1 人）。**

- **架构层（骨架）是合规的**：外壳确实是 `HdsNavigation` + `HdsTabs`（`Index.ets:669` / `Index.ets:1015`），
  大标题收缩、`systemMaterialEffect` 沉浸光感、`bindSheet` 半模态、`Menu`、`AlertDialog`、`List + ListItemGroup(CARD)`、
  `swipeAction`、`SymbolGlyph` 全部用了官方件；**没有一处"字符当图标"**（全仓 `Text('⋮')`/`Text('✓')` 检索为 0）；
  **没有一处违规硬编码颜色**（3 处字面量正好是 `DESIGN.md:41-48` 允许的指针/二维码/系统栏图标例外）。
- **差距集中在三件事**：
  1. **平板/折叠屏的导航形态没做完**：宽断点只是把"底部悬浮页签"改成"纵向页签"，而 HDS 的悬浮样式与沉浸材质
     官方只支持"横向 + `barPosition(End)`"，实际会在平板/折叠展开态静默失效；`barHeight(65)` 又没跟着改，
     侧栏宽度被压在 65vp。**这是本次唯一的 P0（仅平板/折叠展开形态）。**
  2. **页面栈是手搓的**：会话页/文件页用 `Stack` 里的 `if/else` + 手写 `transition` + 手写 `onBackPress` 切换，
     没有 `NavPathStack` / `NavDestination`，因此拿不到官方页面栈的返回语义、转场规范，以及**官方分栏（
     `HdsNavigation.mode(Split)` + `divider` + `navBarWidthRange`）能力**——这恰好是平板适配缺的那块。
  3. **沉浸式安全区只做了"外壳一处"**：避免区只在启动读一次、不监听 `avoidAreaChange`；`FileTransferPage` 完全没避让
     （顶栏直接在状态栏下）；会话页默认态（非全屏）不避让手势条。
- **"手搓"并未滥用，但有 8 处官方等价组件在手上没用**（详见 §四清单）。最典型：会话操作条没用 `HdsActionBar`
  （HDS 官方"主按钮 + 展开/收缩动效 + 背板"就是为这个场景做的），而项目自己在 `HANDOFF.md:284-292` 记录过
  `HdsActionBar` 的 `primaryButton` 槽"正常"，后续却整体回退成自绘 `Row`。
- **无障碍与对比度是系统性欠账**：`text_hint`（12fp 说明文字）浅色 4.24:1 / 深色 3.66:1，均不达 4.5:1；
  `danger` 浅色 4.04:1；地址簿页（主列表页）**零无障碍属性**。

**计数：P0 = 1（U-01）/ P1 = 7（U-02…U-08）/ P2 = 12（U-09…U-20）/ P3 = 9（U-21…U-29），共 29 条。**（编号 `U-xx` 为稳定标识，与段号不对应：U-20 为后补项，排在 U-19 之后。）

### 最关键的 5 条

| # | 结论 | 证据 | 级别 |
|---|---|---|---|
| 1 | **平板/折叠展开态的页签栏形态错误**：宽断点把 `HdsTabs` 转成 `vertical` + `barPosition(Start)`，但 `barHeight(65)`、`barFloatingStyle`、`systemMaterialEffect` 都是按"横向底部悬浮"配的，纵向时官方不支持悬浮样式与材质 → 平板上是一个 65vp 宽、文字可能被压掉的侧栏，且材质静默失效 | `entry/src/main/ets/pages/Index.ets:1041-1058`（`barHeight(65)` / `barOverlap` / `vertical` / `barFloatingStyle`）、`:1016`；官方约束见 `HdsTabs.md:435,462` | P0 |
| 2 | **官方页面栈与分栏能力未使用**：全仓无 `NavPathStack` / `NavDestination`，会话页与文件页靠 `Stack`+`if/else`（`Index.ets:615-645`）+ 手写 `TransitionEffect`（`:564-571`）+ 手写 `onBackPress`（`:390-400`）；`HdsNavigation.mode(NavigationMode.Stack)` 写死（`:673`），`divider/navBarWidthRange/minContentWidth/onNavigationModeChange` 全部未用 | `Index.ets:673`；官方 API：SDK `@hms.hds.hdsBaseComponent.d.ets:2270-2345`（`mode/navBarWidthRange/onNavigationModeChange/divider`） | P1 |
| 3 | **大标题与首屏内容的避让靠一个魔数**：`enableComponentSafeArea: false`（`:728`）+ 内容内部 `CONTENT_TOP_INSET = 136vp`（`:63`，`:1134`）。`HANDOFF.md:327-330` 记的官方解法原本是 `enableComponentSafeArea: true`（实测内容起点 616 正好等于标题栏底边），现在被回退成算术常量 → 字体放大/标题换行/不同屏宽下重叠必然复发 | `Index.ets:63,723-728,1134,1089`；`HANDOFF.md:327-330` | P1 |
| 4 | **安全区覆盖不完整**：避免区仅在 `onWindowStageCreate` 读一次（`EntryAbility.ets:129-130`），不监听 `avoidAreaChange`/旋转；`FileTransferPage` 根容器无任何顶部避让（`:645-667`，顶栏 `:669-728` 直接落在状态栏下）；会话页 `topInset()/bottomInset()` 只在 `fullscreen` 为真时生效（`RemoteSessionPage.ets:1496-1509`，而 `fullscreen` 默认 `false`，`:515`） | `EntryAbility.ets:129-130`、`FileTransferPage.ets:645-667`、`RemoteSessionPage.ets:515,1496-1509` | P1 |
| 5 | **会话首连"黑屏无提示"**：视频在打通前没有任何加载占位（`VideoSurface` 是裸 `XComponent`，`:286-300`），唯一的状态文案在工具栏里，而工具栏 4s 后自动淡出（`RemoteSessionPage.ets:53,1018-1020,1898`）→ 用户看到一块纯黑 | `VideoSurface.ets:286-300`、`RemoteSessionPage.ets:53,1003-1021,1819-1898` | P1 |

---

## 二、方法与证据等级

- **【本地可验证】**：源码行号（`path:line`）、资源/令牌文件、SDK `.d.ets` 声明、离线文档条目、命令输出。
- **【需真机】**：任何视觉、动效、字体缩放、折叠/旋转后的实际排版。本会话无设备，全部标 `【需真机】`。
- **【需核实】**：HDS 组件在特定硬件上的降级行为（`ADAPTIVE` 材质在低端机的实际表现）。
- 工作量：**S ≤ 0.5 天 / M ≈ 1–2 天 / L ≥ 3 天**（含回归）。
- 分级口径：**P0** = 特定形态下不可用/必现违反系统规范；**P1** = 明显不合规或高风险回归；**P2** = 规范细节、一致性、无障碍门槛；**P3** = 打磨。
- 令牌事实来源：`entry/src/main/resources/base/element/{color,float,string}.json`、`entry/src/main/resources/dark/element/color.json`
  （**已核对：`base` 与 `dark` 的 color name 集合完全一致，各 38 个**，`dark` 无 `float.json` 但 float 未按深浅分叉，可接受）。

---

## 三、P0 / P1

### U-01 【P0】宽断点下 `HdsTabs` 变成"纵向 65vp 侧栏 + 失效的悬浮材质"

**现状【本地可验证】**
- 断点切换在 `Index.ets:1016`：`barPosition: usesSideNavigation(bp) ? BarPosition.Start : BarPosition.End`；
  `:1042` `barOverlap(!usesSideNavigation(...))`；`:1043` `vertical(usesSideNavigation(...))`。
- 但同一个 `HdsTabs` 上同时挂着 `barHeight(65)`（`:1041`）与整块 `barFloatingStyle({ barWidth: {260/320/420}, barBottomMargin:20, gradientMask:{72}, systemMaterialEffect })`（`:1046-1058`）。
  纵向时 `barHeight` 语义转为"侧栏宽度"，65vp 容纳 `BottomTabBarStyle` 的图标+文字（`:1022-1032`）在平板上会挤压/换行。
- 官方约束（离线文档 `references/JsEtsAPIReference/topics/components/HdsTabs.md`）：
  `:435` 与 `:462` 明确「依赖页签栏位于容器底部，`barPosition` 为 `BarPosition.End`，`vertical` 为 `false`」；
  `barFloatingStyle`（`:509-527`）与悬浮材质都以此为前置。项目自己在 `HANDOFF.md:337` 也记了同一结论（"只有横向且 `barPosition(End)` 的悬浮页签才拿材质"）。
- 结果：`systemMaterialEffect` 在 `lg/xl` 下静默不生效（不报错、编译通过），而 `barOverlap=false` + 65vp 宽又让侧栏形态"既不是悬浮条也不是规范侧栏"。

**影响**：平板 / 折叠屏展开 / 2in1 三种声明支持的形态首屏导航即不合规；侧栏过窄是功能性可用性问题（P0 仅限这些形态）。
**建议**：宽断点不要复用 `HdsTabs` 的悬浮样式，二选一：
①（推荐，改动小）宽断点改用官方 `HdsSideMenu`（`@hms.hds.HdsSideMenu.d.ets`，专为侧边导航；导出见 `@kit.UIDesignKit.d.ts:13` 行 `HdsSideMenu/HdsSideMenuMainItem…`）或 `HdsSideBar`（`@hms.hds.HdsSideBar.d.ets`，可拖拽宽度 `minSideBarWidth/maxSideBarWidth`，默认 200–280vp）；
②（改动大但一次到位）宽断点走 `HdsNavigation` 分栏（见 U-02），页签退化为列表。
同时把 `barHeight(65)`、`barWidth{260/320/420}`、`contentBottomInset 104`（`:1088`、`:1137`）改成按断点取值或交给组件默认值。
**工作量**：M（换侧栏组件 + 断点化尺寸）；若连分栏一起做 → L。

### U-02 【P1】没有用官方页面栈（`NavPathStack`/`NavDestination`），因此也没有官方分栏

**现状【本地可验证】**
- 全仓检索 `NavPathStack|NavDestination|bindContentCover` 命中 0（仅 `Index.ets:669` 的 `HdsNavigation` 自身）。
- 页面切换是 `Stack` 里的 `if/else` + 手写转场：`Index.ets:602-649`，转场 `:564-571`（`translate({x:'100%'})` + `300ms`），
  返回键 `:390-400` 手写（`isInFileTransfer` / `isInRemoteSession` 两个布尔）。
- `HdsNavigation` 只用了 `hideNavBar(false)`/`mode(Stack)`/`titleMode(FULL)`（`:672-674`），
  官方在 `mode` 上提供的分栏配套全部空置：`mode(NavigationMode)`、`divider()`、`navBarWidthRange()`、`minContentWidth()`、
  `onNavigationModeChange()`（SDK `@hms.hds.hdsBaseComponent.d.ets:2270-2330` 区段，含 `@since 6.1.0(23)` 的 `divider` 说明"split mode"）。
- 后果之一：平板点开一台设备 = 整页覆盖，没有任何"列表 + 详情"的分栏可能；后果之二：返回语义、转场时长、标题栏行为与系统其它应用不一致（系统页面栈自带返回栈与转场）。

**影响**：平板/2in1 的"一多"核心体验（分栏）缺失；返回/转场与系统不一致；后续每加一个页面都要再手写一套切换。
**建议**：把会话页与文件页迁到 `HdsNavigation` + `HdsNavDestination`（`@hms.hds.HdsNavDestination`），
`mode` 按断点 `Stack/Split`，桌面/平板用 `Split` + `divider` + `navBarWidthRange` 给"地址簿列表 + 会话预览/详情"两栏；
`onBackPress` 交给 `NavPathStack.pop()`。
**工作量**：L（结构性重构，必须真机回归会话/文件两条链路）。

### U-03 【P1】大标题与首屏内容的重叠靠 `CONTENT_TOP_INSET = 136vp` 魔数兜底

**现状【本地可验证】**
- `Index.ets:63`：`const CONTENT_TOP_INSET = 136;`，注释 `:51-62` 自述"实测 124 时设置页首行 y=595、地址簿 609，
  都高于标题栏底边 616，压住 2–6vp；136 让最紧的页面让开约 6vp"——**这是按一台设备、一个字体档位算出来的余量**。
- 应用方式：`Index.ets:1134`（远程/设置页 `padding.top`）、`:1089`（地址簿 `contentTopInset` 传入）；
  `AddressBookTab.ets:117` 默认值同为 136，`:542` 用 `contentStartOffset` 落下去。
- 同时 `titleBar({ enableComponentSafeArea: false })`（`:723-728`），注释明确说"是刻意关掉，为了内容能滑到标题栏下面"。
  但 `HANDOFF.md:327-330` 记录该开关打开后内容起点正好等于标题栏底边（616），即**官方通道本来是通的**。
- 风险点很具体：`HdsNavigationTitleMode.FULL` 的大标题高度随系统字体缩放、标题行数、副标题（`serverLabel` 服务器地址，`:698`）
  长度变化；136vp 的余量只有约 6vp——**字体放大一级就会重叠**，且没有任何断言会报错。

**影响**：高概率回归（HANDOFF 已实测过一次重叠并被用户肉眼确认），且回归在构建期完全看不出来。
**建议**：①把 `enableComponentSafeArea` 改回 `true`（官方让开重叠的正规开关，SDK `HdsNavigationTitleBarOptions` 内）；
②若为了"内容穿过标题栏"的观感必须关掉它，则把 `CONTENT_TOP_INSET` 改为运行时测量：用 `onAreaChange`/`getTitleBarHeight` 类接口
取标题栏实际高度 + 8vp 余量，并在 `lg/xl` 与字体缩放后重算；③保留一个 136vp 的兜底下限。
**工作量**：S（改开关）／ M（改动态测量）。

### U-04 【P1】`FileTransferPage` 完全没有安全区避让，也没有页面标题栏

**现状【本地可验证】**
- 该页是 `Index.build()` 的兄弟节点（`Index.ets:615-625`），**不经过 `buildShell()` 那段 `statusBarInsetPx/navIndicatorInsetPx` 的 padding**
  （那段 padding 只在 `:735-738`，属于 `buildShell()` 内部）。
- 页面根容器只有 `Column{ pathBar / sideSwitch / listing / actionBar }` + `maxWidth`（`FileTransferPage.ets:645-667`），
  **没有任何 `statusBarInsetPx` / `expandSafeArea` / `padding.top`**；顶栏 `:669-728` 的第一个 `Row` 直接贴窗口顶边。
- 全局窗口是 `setWindowLayoutFullScreen(true)`（`EntryAbility.ets:116`），框架不会再自动缩进 → 顶栏必然与状态栏重叠。
- 该页也没有标题/返回按钮的标题栏，只有一个自绘的 `xmark`（`:710-724`）；`files_title` 字符串存在但页面内未用作标题。

**影响**：任意手机上首屏顶栏被状态栏压住（必现，非概率），返回入口只有一个不具名的小图标。
**建议**：①套 `HdsNavDestination`（官方标题栏自带返回 + 大标题，天然处理安全区），或最小改动加 `padding({top: px2vp(statusBarInsetPx)})`；
②底部 `buildActionBar`（`:862`）同时要加 `navIndicatorInsetPx`，否则"下载/上传"按钮落在手势条下。
**工作量**：S（补 padding）/ M（换 `HdsNavDestination`）。

### U-05 【P1】会话页默认态（非全屏）不避让状态栏与手势条

**现状【本地可验证】**
- `RemoteSessionPage.ets:515`：`@State private fullscreen: boolean = false;`（默认关闭）。
- 避让函数带前置条件：`topInset()` `:1496-1501`、`bottomInset()` `:1504-1509` → `if (!this.fullscreen …) return 8 / 0;`。
  于是默认态下：悬浮钮 `handleY()` 落在 `8vp`（`:1488-1493`）、工具条列的 `padding.bottom` 为 `0`（`:1897`，只剩 `margin 16`，`:1894`）。
- 但窗口一直是 `layoutFullScreen`（`EntryAbility.ets:116`），且非全屏态只是把系统栏**显示**出来（`applyFullscreen` `:2348-2362`
  里 `setSpecificSystemBarEnabled('status'|'navigationIndicator', !fullscreen)`）→ 应用仍画在系统栏下面。
  `HANDOFF.md:245-247` 也记了"不避让时贴到最后一像素行"。

**影响**：默认态下右上角悬浮钮压在状态栏图标上、底部操作条压在手势条上；3 键导航机型更明显。
**建议**：避让与 `fullscreen` 解耦——`statusBarInsetPx/navIndicatorInsetPx` 恒参与计算，`fullscreen` 只负责系统栏可见性
（顺手把两处 `if` 去掉即可，风险低）。
**工作量**：S。

### U-06 【P1】首次连接"无视频"期间没有任何加载/占位/骨架

**现状【本地可验证】**
- `VideoSurface.ets:286-300` 只有 `XComponent(SURFACE)`，无空态 builder、无占位图、无 `LoadingProgress`。
- 会话页 `Stack`（`RemoteSessionPage.ets:1698-1935`）在 surface 之上只叠：质量监控（`:1769-1777`，默认 `showQualityMonitor=false`）、
  光标（`:1789-1810`）、工具条+键盘列（`:1819-1907`）。工具条是唯一带状态文字的地方（`SessionToolbar.ets:148-153`）。
- 工具条会自己消失：`CHROME_IDLE_MS = 4000`（`RemoteSessionPage.ets:53`），`tickChrome` 倒计时到 0 就 `setChromeVisible(false)`
  （`:1003-1021`），隐藏态 `opacity(0)`（`:1898`）。连接失败才保留（`:1004-1008`）。
- 官方 UX 规范要求数据未就绪时给骨架屏/Loading（`references/performanceAndStandards/应用体验与性能规范.md` §4「UX 体验建议：骨架屏与过渡」）。

**影响**：上架观感的最差一屏——黑屏 + 4 秒后什么提示都没有；审核/首评用户第一印象直接受损。
**建议**：①在 `VideoSurface` 之上加"首帧前占位"：`LoadingProgress`（系统组件）+ `session_connecting` 文案 + 目标 ID；
②首帧到达（`VideoSurface` 已有 surface 尺寸回调 `:266-273`）再淡出；
③`tickChrome` 增加一条规则：未收到首帧时不允许自动隐藏（现在只有 `statusIsError`/`keyboardOpen` 两个例外，`:1004`）。
**工作量**：S。

### U-07 【P1】避免区只在启动时读一次，旋转/折叠/窗口改变后不更新

**现状【本地可验证】**
- `EntryAbility.ets:129-130` 在 `onWindowStageCreate` 回调里 `publishAvoidArea(...)` ×2 写 `AppStorage`；
  **全仓无 `on('avoidAreaChange')` 也无 `on('windowSizeChange')`**（检索命中 0）。官方接口存在：
  SDK `@ohos.window.d.ts:5426` `on(type: 'avoidAreaChange', callback: Callback<AvoidAreaOptions>)`、`:5342` `windowSizeChange`。
- 消费方：`Index.ets:248-249`（`@StorageProp`）、`:736-737`（`px2vp`）、`RemoteSessionPage.ets:393-394`。
- 断点本身是活的（`observeBreakpoint` → `mediaquery`，`Breakpoint.ets:95-125`，在三个页面真实使用：
  `Index.ets:331`、`RemoteSessionPage.ets:556`、`FileTransferPage.ets:167`），**但安全区不跟着变**。

**影响**：横竖屏旋转、折叠屏展开/合上、2in1 窗口缩放后，本会话"实测过一次"的结论全部失效——
典型表现是顶栏与状态栏相对关系错误、底部条压手势条。平板/折叠屏恰恰最常触发。
**建议**：`onWindowStageCreate` 里注册 `win.on('avoidAreaChange', …)`（并 `win.on('windowSizeChange')` 兜底），
把两个 Inset 写回 `AppStorage`；页面侧不用改（已经走 `@StorageProp`）。
**工作量**：S。

### U-08 【P1】会话页强制锁横竖屏，与平板/2in1/折叠屏的多形态前提冲突

**现状【本地可验证】**
- `RemoteSessionPage.ets:2333-2346`：`setPreferredOrientation(this.landspace ? LANDSCAPE : PORTRAIT)`，`landspace` 默认 `true`（`:510`），
  并在设置轮询里自动调用（`:929`），退出时 `releaseOrientation()` 恢复 `UNSPECIFIED`（`:2298-2309`、`:582`）。
- 这是给手机做的合理选择，但应用声明了 `phone/tablet/2in1`（`module.json5` `deviceTypes`）：
  2in1 上窗格可自由缩放，强制横屏会与用户窗口形态打架；折叠屏展开态被强制成某一方向。

**影响**：平板/2in1 进入会话瞬间形态跳变；官方"一次开发多端部署"要求大屏尊重窗口尺寸/形态而不是锁方向。
**建议**：仅 `sm` 断点（或 `phone` 设备类型）下锁方向；`md` 及以上交给窗口。
**工作量**：S。

---

## 四、手搓清单（官方组件能否替代）

判定口径：**能替代** = 官方组件覆盖该场景且成本可控；**部分可替代** = 容器/语义有官方件，个别能力没有；**不可替代** = 官方确无等价组件。
共 **13 处**手搓：**能替代 8 处 / 部分可替代 3 处 / 不可替代 2 处**。

| # | 手搓位置 | 官方替代 | 依据来源 | 结论 |
|---|---|---|---|---|
| 1 | **会话操作条**：自绘 `Row + 6 个 Button`，整条 `bg_card + radius_pill + visualEffect`（`SessionToolbar.ets:76-131`、`:167-194`、`:203-235`、`:238-259`） | **`HdsActionBar`**：`startButtons/endButtons/primaryButton` + `isExpand/$isExpand`（官方"展开/收缩动效"）+ `blurStrategy` + 每个按钮自带 `accessibilityText/hoverTips` | SDK `@hms.hds.HdsActionBar.d.ets:22-110`；文档 `components/HdsActionBar.md:3`（"提供多个按钮操作，如果有主按钮则支持展开和收缩的动效，内部含 0/1 主按钮、多个非主按钮和背板"）；**本项目自己实测过 `primaryButton` 槽可用**：`HANDOFF.md:284-292` | **能替代（应替换）**。未用原因：先是 `primaryButtonBuilder` 撑坏面板（`HANDOFF.md:285-288`），随后整体回退成自绘，**没有第二次尝试 `primaryButton` 槽**。建议保留现有按钮视觉，只把容器换成 `HdsActionBar`；收起/展开交 `isExpand`。M |
| 2 | **工具条 4s 淡出 + 右上拖拽悬浮钮**：`Column.opacity 0/1` + `animateTo`（`RemoteSessionPage.ets:1003-1046`、`:1819-1907`）+ `Button` 绝对定位 + `GestureGroup(Tap,Pan)`（`:1642-1696`） | 淡出/收起的**语义**可用 `HdsActionBar.isExpand/$isExpand` 覆盖；**可拖拽悬浮钮无官方组件** | `HdsActionBar.md:37-38`；HDS 导出清单（`@kit.UIDesignKit.d.ts:13`）无"悬浮可拖拽控件" | **部分可替代**。留拖拽钮（合理），但把它与 `HdsActionBar` 的展开态联动，删掉手写的 4s 计时器与 `opacity` 双轨状态。M。⚠️ 该钮"点不动"的历史问题未闭环（`:1662-1667` 注释 + `DEVICE_TESTS.md`），必须真机复验【需真机】 |
| 3 | **4 个 `@CustomDialog`**：`ServerSettingsDialog.ets:34`、`LoginDialog.ets:13`、`PasswordDialog.ets:6`、`PeerTextDialog.ets:25`（均 `customStyle:true`，`Index.ets:254-328`） | **`CustomContentDialog`**（`@kit.ArkUI`，官方"内容自定 + 标题/按钮"对话框容器） | SDK `@ohos.arkui.advanced.Dialog.d.ets`（`CustomContentDialog` 声明，`@since 10/11/18`）、`@kit.ArkUI.json` kit 配置 | **能替代**。项目自己也把它列为"未做项"（`HANDOFF.md:370`）。收益：官方关闭按钮/按钮排布/最大高度/无障碍语义，省掉现在每处自绘 `common_close` 文字按钮（`PasswordDialog.ets:62-68`）。M |
| 4 | **地址簿标签筛选 chip**：`Circle + Text` 自组合、`padding 12/7`、`onClick`（`AddressBookTab.ets:597-639`），注释称"平台组件不能表达"（`:588-592`） | **`Chip`**（`@kit.ArkUI` advanced.Chip）：`prefixIcon.fillColor/activatedFillColor`（SVG，逐项可设色）、`label.fontColor/activatedFontColor`、`selected/selectedColor`、**`accessibilitySelectedType`（SELECTED/RADIO 无障碍选中语义）** | SDK `@ohos.arkui.advanced.Chip.d.ets:104-171`（`fillColor` 说明"覆写颜色…仅 SVG 生效"）、`:589-641`（`LabelOptions` 含 `fontColor`/`activatedFontColor`）、`:53-97`（`AccessibilitySelectedType`） | **能替代**。"不能上色"的结论只在 **`ChipGroup` 限定项**（`ChipGroupItemOptions` 的 `IconOptions` 无 `fillColor`）成立；**单独用 `Chip` 可以逐项上色**，还白捡无障碍选中态。S–M |
| 5 | **设备卡片 `PeerCard`**：`Row + Image(34) + 三段 Text + Circle 标签点 + SymbolGlyph 菜单`（`PeerCard.ets:102-209`），列表里再套 `ListItem` | **`HdsListItemCard`**（项目已在用：`Index.ets:867/883/975`）或 **`HdsListItem`**（含 `HdsSwipeActionOptions`、`MenuStyle`、`IconOptions`） | SDK exports：`@kit.UIDesignKit.d.ts:13`（`HdsListItemCard`, `HdsListItem`, `HdsSwipeActionOptions`）；`HdsListItemCard.md`、`HdsListItem.md` 均已在离线文档中 | **能替代**。现在的两套卡片体系（自绘 `SectionCard`/`PeerCard` vs `ListItemGroup(CARD)`）本身就是 U-16 的不一致来源。M |
| 6 | **文件页顶部路径栏**：`3 个 40vp Button + Text(path)` 自绘（`FileTransferPage.ets:669-728`） | **`HdsNavigation`/`HdsNavDestination` 标题栏**（返回按钮 + 标题 + `menu`）+ 官方 `Navigation` 自带返回栈；抑或 `PageTitleBar` 类组件 | SDK `@hms.hds.hdsBaseComponent.d.ets:2270-2345`（`HdsNavDestination` 系列）、文档 `HdsNavDestination.md` | **能替代**。顺带解决 U-04（标题栏自带安全区）与返回语义。M |
| 7 | **文件页"远程/本地"侧别切换**：两个 `Button(label)` + `layoutWeight`（`FileTransferPage.ets:731-753`） | **`SegmentButton`**（`@kit.ArkUI` advanced.SegmentButton）——官方分段控制器，自带选中态/无障碍 | SDK `@ohos.arkui.advanced.SegmentButton.d.ets`；kit 清单 `@kit.ArkUI.d.ts` | **能替代**。S |
| 8 | **文件页底部操作条**：`Row(文案 + 主 Button) + 背景卡片`（`FileTransferPage.ets:816-864`） | **`HdsActionBar`**（`primaryButton` 放"下载/上传"，`startButtons` 放进度/取消） | 同 #1 | **能替代**。S |
| 9 | **会话键盘面板**：`TextInput + 3 个修饰键 Button + Flex(特殊键 Button 网格)`（`RemoteSessionPage.ets:2888-2942`） | 面板整体**无官方组件**；修饰键可用 **`Chip`（`selected` 态）**；文本输入本就用官方 `TextInput` | `Chip.d.ets:589-641`；HDS 导出清单无键盘面板 | **部分可替代**。面板保留（合理），修饰键换 `Chip` 以获得选中语义 + 统一视觉。M |
| 10 | **远程光标**：`Canvas` 绘制；peer 位图走 `drawImage(PixelMap)`（`RemoteCursor.ets:295`），无位图时自绘箭头路径（`:318-336`） | peer 位图：**无官方组件**（`Image(PixelMap)` 实测不绘制，见 `:134-139` 注释）→ 保留 Canvas 合理；兜底箭头：**可换 SVG + `Image`**（项目已有 SVG 图标先例 `resources/base/media/tab_*.svg`） | `RemoteCursor.ets:134-139`（项目实测记录） | **部分可替代**。主路径正确，兜底形状建议资源化。S。`#FFFFFF/#000000` 属 `DESIGN.md:41-48` 允许例外，不算违规 |
| 11 | **空态**：`Column` + 两行文案（`AddressBookTab.ets:904-920`；同类 `FileTransferPage.ets:799-809`、`RemoteTab.ets:505`） | **官方无 EmptyState 组件**（`@kit.UIDesignKit.d.ts` 导出清单无此项；`@kit.ArkUI` advanced 也无） | `@kit.UIDesignKit.d.ts:13` 全量导出 | **不可替代**（保留自绘）。但需补：图标（`SymbolGlyph`）+ 主操作按钮（未登录态应给"登录"，`:499-502` 现在只有文案）。S |
| 12 | **质量监控浮层**：`Column` + `Text("label value")` 行（`RemoteSessionPage.ets:2371-2387`） | **无官方组件**（`HdsVisualComponent` 是光效场景，不覆盖仪表） | `@kit.UIDesignKit.d.ts:13` | **不可替代**（保留）。S |
| 13 | **页面栈/转场/返回**：`Stack` + `if/else` + 手写 `TransitionEffect` + 手写 `onBackPress`（`Index.ets:390-400`、`:564-571`、`:602-649`） | **`Navigation`/`HdsNavigation` + `NavDestination`/`HdsNavDestination` + `NavPathStack`**（返回栈、转场、标题栏、`Split` 分栏一体化） | SDK `@hms.hds.hdsBaseComponent.d.ets`（`HdsNavDestination*`、`NavDestinationBuilder`、`CustomTransitionDelegate`）、文档 `HdsNavigation.md`/`HdsNavDestination.md` | **能替代，但属结构性重构**（= U-02）。L |

> **补充（不算手搓，但值得改官方的）**：提示目前用 `promptAction.showToast`（`AddressBookTab.ets:461,465`、`PeerTextDialog.ets:55`），
> 这是官方 API **不是**违规；HDS 侧有更贴风格的 **`HdsSnackBar`**（`@hms.hds.HdsSnackBar.d.ets:16-46`，带图标/操作/样式），
> 若要 HDS 视觉统一可换。P3。

---

## 五、P2

### U-09 【P2】对比度：`text_hint` / `danger` / `brand(dark)` 未达 4.5:1

**现状【本地可验证 — 按 WCAG 相对亮度计算，令牌取自资源文件】**

| 令牌 | 前景 / 底色 | 对比度 | 结论 |
|---|---|---|---|
| `text_hint` 浅色 `#99182431` | 白 60% 叠 `#FFFFFF` → 约 `#747C83` | **4.24:1** | < 4.5，不达正文门槛 |
| `text_hint` 浅色 | 叠 `#F1F3F5`（页面底） | **4.09:1** | < 4.5 |
| `text_hint` 深色 `#66FFFFFF` | 40% 叠 `#000000` → `#666666` | **3.66:1** | < 4.5 |
| `text_hint` 深色 | 叠 `#1A1A1A`（卡片） | **3.83:1** | < 4.5 |
| `danger` 浅色 `#E84026` | `#FFFFFF` | **4.04:1** | < 4.5（错误文案正在用它） |
| `brand` 深色 `#317AF7` | `#1A1A1A` | **4.36:1** | 临界不达 |
| `text_secondary` 浅/深 | — | 5.16 / 6.11 | 达标 |
| `status_online` `#64BB5C` | `#FFFFFF` | **2.39:1** | < 3:1（若只作 8vp 圆点图形可接受，作文字不行） |

- 令牌定义：`resources/base/element/color.json:19`（`text_hint`）、`:37`（`danger`）、`:32`（`status_online`）；
  `resources/dark/element/color.json:16`（`text_hint`）、`:4`（`brand`）。
- 实际用途都是 **12fp 小字**：设备卡副标题（`PeerCard.ets:135-140`）、空态提示（`AddressBookTab.ets:910-912`）、
  路径文字（`FileTransferPage.ets:686-690`）、密码错误提示（`PasswordDialog.ets:100-104`，用的 `danger`）。

**影响**：弱视/强光下不可读；华为无障碍与"精品应用"检查项常见失分点。
**建议**：`text_hint` 浅色改 `#66182431`（≈4.7:1 之上按实测调）、深色改 `#99FFFFFF`；`danger` 浅色加深到 `#D6321A` 量级；
或把这类 12fp 说明文字统一改用 `text_secondary`。两端同步改（`base`+`dark` name 集合不变）。
**工作量**：S（改值）+ S（回归截图，需真机）。

### U-10 【P2】自绘卡片与 HDS 卡片的令牌不统一（深色下两套卡片色并存）

**现状【本地可验证 + 引用历史实测】**
- 自绘/Tab 内卡片：`SectionCard.ets:57-59`（`bg_card` + `radius_card`）、`PeerCard.ets:202-208`（`bg_card` + `radius_control`）。
- HDS 卡片：`SettingsTab.ets:106/131/143`、`Index.ets:975` 用 `ListItemGroup({ style: CARD })` / `HdsListItemCard`，底色由组件决定。
- 深色令牌：`bg_card = #1A1A1A`、`bg_card_pressed = #262626`（`dark/element/color.json:9-10`）；
  但 `HANDOFF.md:311` 记录真机实测"页面底 `#000000`、卡片 `#262626`"——即 **HDS 卡片实际取的是系统卡片色，不是本项目的 `bg_card`**。
- 同页并存两套体系：地址簿（`ListItem` + 自绘 `PeerCard`）、设置（`ListItemGroup(CARD)`）、远程首页（自绘 `SectionCard`）。

**影响**：深色下同屏出现两种卡片色/两种圆角（12/16）；与 `DESIGN.md:12-24`"令牌自定、两边成对"的初衷脱节，也与 HDS 视觉体系脱节。
**建议**：二选一并统一——①全面改用 `ListItemGroup(CARD)`/`HdsListItemCard`，自绘卡片消失（推荐，配合 U-16）；
②若要保留自绘卡片，把 HDS 卡片也显式上 `bg_card` 色（`ListItemGroup` 支持 `backgroundColor`，注意 `clip`）。
**工作量**：M。**此项必须在深色+浅色两种主题各截一次图核对**【需真机】。

### U-11 【P2】高度令牌遵守了一半：9 处走 token，仍有 7 处硬编码且取值不一

**现状【本地可验证】**（`float.json:12-14` 定义 `field_height 48 / control_height 40 / row_height 52`）

**已按令牌走（这部分是对的）**：`ServerSettingsDialog.ets:94`、`LoginDialog.ets:84`、`PasswordDialog.ets:89`、
`PeerTextDialog.ets:71`（均 `field_height`）；`PeerTextDialog.ets:84,93`（`control_height`）；
`SettingsTab.ets:229,356`、`RemoteSessionPage.ets:2655`（`row_height`）。

**仍硬编码且与"同角色同值"冲突**：

| 位置 | 实际 | 角色应为 |
|---|---|---|
| 地址簿搜索框 `AddressBookTab.ets:571` | **40** | `field_height 48`（同页输入框也 48：`RemoteTab.ets:278`） |
| 文件页命名输入框 `FileTransferPage.ets:614` | **44** | 48 |
| 会话键盘输入 `RemoteSessionPage.ets:2892` | **44** | 48 |
| 密码弹窗按钮 `PasswordDialog.ets:129,140`、登录弹窗按钮 `LoginDialog.ets:139` | **42** | `control_height 40` |
| 远程首页连接按钮 `RemoteTab.ets:301` | **44** | 40 |
| 文件页侧别按钮 `FileTransferPage.ets:745` | **38** | 40 |
| 会话键盘特殊键 `RemoteSessionPage.ets:2925` | **38** | 40 |

即"输入框 40/44/48 三种、主按钮 42/44 两种"，与 `DESIGN.md:84-89`「所有输入框 48vp」「同一个角色在不同页面必须是同一个值」
（原文自述"之前输入框有 42/44/48 三种，就是这条被违反"）**仍未收敛**。

**影响**：同屏并排的搜索框（40）与连接框（48）不对齐；按钮 42/44 让"主按钮"高度跨页跳变；38vp 同时压触控热区。
**建议**：7 处统一到 token；在 CI 加一个 lint（扫 `.height(<纯数字>)` 白名单仅允许几何例外如 `HANDLE_VP`、圆点尺寸）。
**工作量**：S。

### U-12 【P2】触控热区低于 44vp 验收口径的控件

**现状【本地可验证】**（项目 token `touch_target_min = 40vp`（`float.json:27`）；用户验收口径按 44vp）
- 标签 chip 行：字号 14fp + 上下 `padding 7` → 约 **34vp**（`AddressBookTab.ets:613-624`）。
- 文件页侧别按钮 **38vp**（`FileTransferPage.ets:745`）、会话键盘特殊键 **38vp**（`RemoteSessionPage.ets:2925`）。
- 弹窗按钮 **42vp**（`PasswordDialog.ets:129,140`）。
- 搜索框 40vp（`AddressBookTab.ets:571`）。
- 已达标：40vp 圆钮/图标按钮（`SessionToolbar.ets:177-179`）、悬浮钮 44vp（`RemoteSessionPage.ets:132`）。

**影响**：移动端误触率，尤其 chip 行与相邻卡片（chip 行紧贴列表首项）。
**建议**：chip 与 38vp 控件统一到 `control_height`(40) 并补 `padding` 至 44 热区（可用 `responseRegion` 扩热区而不改视觉，`触摸热区设置.md`）。S。

### U-13 【P2】地址簿页零无障碍属性（主列表页）

**现状【本地可验证】**
- `Select-String` 统计无障碍属性：`AddressBookTab.ets` **0 处**（`accessibilityText/Group/Level/Selected` 全无）；
  其余：`PeerCard.ets` 4、`RemoteTab.ets` 8、`SessionToolbar.ets` 5、`SettingsTab.ets` 1、`FileTransferPage.ets` 3、`RemoteSessionPage.ets` 4。
- 具体缺口：①标签 chip（`:597-639`）无 `accessibilityText`、无 `accessibilitySelected`（选中态只能看颜色）；②自绘卡片 `PeerCard` 的
  `Row.onClick`（`:206-208`）没有 `accessibilityGroup`/`accessibilityText`，读屏会逐段播报三段文本而不报"这台设备可连接"；
  ③滑动操作按钮（`:821-835`）无描述；④空态（`:904-920`）无朗读语义。

**影响**：读屏用户无法完成"筛选 + 选择设备"这条主路径，属于无障碍主干缺失。
**建议**：chip 换官方 `Chip`（自带 `accessibilitySelectedType`，见 §四#4）或手补 `accessibilitySelected`；
卡片加 `accessibilityGroup(true)` + `accessibilityText`（"设备名、在线状态、双击连接"）。M。

### U-14 【P2】`en_US` 缺一条在用字符串 `session_resolution` → 英文设备回落中文

**现状【本地可验证】**
- `base/element/string.json` 244 个 name、`en_US/element/string.json` 243 个；**差集仅 `session_resolution`**（`base` 有、`en_US` 无）。
- 它在代码里被真实使用：`RemoteSessionPage.ets:2576`、`:2630`、`:2672`（分辨率 sheet 标题/入口）。
- 另有约 10 个**只定义未使用**的字符串（`devices_title`、`devices_empty`、`peer_rename`、`session_core_status`、`session_idle`、
  `ab_all_books`、`peer_remove` 等，检索 0 引用）。

**影响**：英文系统上"分辨率"这一项显示中文（`base` 作为兜底），是肉眼可见的本地化破绽。
**建议**：补 `en_US` 缺失项；把未使用字符串清理或用起来；把"两个 string.json 的 name 集合必须一致"加入 CI（与 `DESIGN.md:210` 同一条检查清单思路）。
**工作量**：S。

### U-15 【P2】`bindSheet` 在平板上不约束宽度

**现状【本地可验证】**
- `Index.ets:740-747`（外壳 sheet）、`RemoteSessionPage.ets:1921-1934`（会话 sheet）、`FileTransferPage.ets:658-666`（命名 sheet）
  都只设了 `height/dragBar/showClose/onDisappear`，**没有 `width`**。
- 会话 sheet 高度三档（`sheetHeight()` `:2079-2090`：`FIT_CONTENT/MEDIUM`）；会话内还叠了"关闭按钮避让"的手写
  `padding.top = sheet_top_inset(48)`（`:1952`，理由写在注释里）。

**影响**：平板/2in1 上全宽半模态与"手机式"半模态观感不同，内容被拉满一行；对话/选择类 sheet 应给最大宽度。
**建议**：给 `bindSheet` 加 `width`（按断点，如 `lg` 起 `min(600, '90%')`）；"避让关闭按钮"的 48vp 逻辑若换 `CustomContentDialog`（U-10/#3）可整体删掉。
**工作量**：S–M。

### U-16 【P2】搜索框位置偏离官方"标题栏常驻"，是绕 SDK 缺陷的临时方案

**现状【本地可验证】**
- 搜索框被移进地址簿列表首项（`AddressBookTab.ets:488-497`、`:566-579`），**会随列表一起滚走**；
  标题栏的 `bottomBuilder` 注释明确写了原因：HDS 在"标题栏 + tab 层"下会把 `bottomBuilder` 渲染两次，
  第二份落到页面底部并与页签栏重叠（`Index.ets:701-711`，含 `dumpLayout` 实测描述）。
- 官方位置就是 `titleBar.content.bottomBuilder`（带 `dynamicHideTitleBar` 的"先收搜索框再收大标题"，`Index.ets:684-690` 已配好 `HideMode`，
  但因为槽被撤掉，这条能力现在没有对象可收）。

**影响**：搜索这种"随时要用"的能力滚走即消失（靠标题栏放大镜 `scrollEdge(Top)` 拉回，`:818-821`，多一步）；
且 `HideMode` 配置成了死配置。
**建议**：短期保留（有实测依据，属合理的 SDK 规避）；长期①等 HDS 修复后搬回 `bottomBuilder`；
②或用 `HdsNavDestination` 把列表页抬到 destination，搜索行固定在 destination 标题栏下（不再重复渲染）。
**工作量**：S（现状可接受）/ M（迁移）。

### U-17 【P2】悬浮页签栏尺寸硬编码，不随字号/DPI 自适应

**现状【本地可验证】**
- `Index.ets:1041` `barHeight(65)`、`:1049` `barWidth: {smallWidth:260, mediumWidth:320, largeWidth:420}`、`:1050` `barBottomMargin:20`、
  `:1053` `gradientMask:{maskHeight:72}`；内容端相应写死 `contentBottomInset: 104 / 24`（`:1088`、`:1137`）。
- 官方 `HdsBarWidthRangeOptions` 是**分档宽度**接口，允许不传（用组件推荐值）；`miniBar`（`HdsTabsMiniBar`）还提供官方的
  "页签栏折叠为迷你栏"能力（`HdsTabs.md:576-600`），项目完全未用。

**影响**：系统大字号下页签文字可能溢出 65vp；104vp 的底部留白与真实栏高脱钩（改一处忘另一处就会留空带或压卡片）。
**建议**：`barHeight`/`contentBottomInset` 按断点计算并集中成一个函数（像 `pagePadding` 那样放 `Breakpoint.ets`）；
考虑启用 `miniBar` 对齐官方"小窗折叠"行为。S–M。

### U-18 【P2】深浅色只验证了一半，浅色态没有任何验证记录

**现状【本地可验证 / 引用历史】**
- 令牌成对完整（38/38，已核对），`ThemeService` 走 `setColorMode` 并在入口设两次（`EntryAbility.ets:78-98`，理由见 `DESIGN.md:56-57`）。
- 但 `HANDOFF.md:311-313` 明确："设备当前是深色模式……**所有靠取色做的验证都是深色态，浅色态一次都没看过**"。
- 而 `AddressBookTab.ets:557-564` 的注释又用**浅色**实测值（`242,243,245`）解释了搜索框为什么改底色——即浅色结论只覆盖了搜索框一处。

**影响**：上架前最常见的返工点（浅色态下卡片/分隔/阴影/图标发灰）。
**建议**：把 `DESIGN.md:198-213` 检查清单跑两遍（浅/深各一遍），并截图存档【需真机】。
**工作量**：S（验证本身）+ 修复另计。

### U-19 【P2】隐藏态控件仍占据布局与可达性，`opacity 0` 与 `enabled` 双轨

**现状【本地可验证】**
- 会话工具条：`opacity(chromeVisible?1:0)`（`RemoteSessionPage.ets:1898`）+ `enabled(visible)`（`:1906`）+ `hitTestBehavior` 三件套同时上，
  注释记录了两轮"透明/禁用到底谁生效"的实测（`:1899-1907`、`:1805-1808`）。
- 这是可用的，但属于"用错模式再补补丁"的痕迹：`HitTestMode.None` 让兄弟节点收不到事件（`:1782-1788` 记录），才改用 `enabled(false)`。

**影响**：可维护性风险（新增叠层时极易再踩）；无障碍上"禁用节点"语义化不精确（读屏会跳过，但布局仍在）。
**建议**：统一为"未显示 = 从树上摘掉（`if`）+ `transition` 淡出"或"`visibility(Visibility.None)`"，只保留一种模式；
`allowHitTest` 的注释保留作为团队知识。M。

---

### U-20 【P2】会话手势：与系统三指快捷竞争，且完全不可发现

**现状【本地可验证 / 系统三指快捷需核实】**
- 单指手势全部走原始 `onTouch` 自行判别（`VideoSurface.ets:307-327`，注释自述"tap / double-tap / long-press / drag 必须自己区分"），
  多指才用官方识别器（`:328` 起 `gesture(...)`）。
- 手势集合（`VideoSurface.ets:315-324`，文档口径 `GESTURES.md:8-30`）：单指点击=左键、单击两次=双击、单指长按（不移）=右键、
  单指移动=滚动、单指长按后拖=拖动、双指移动=滚动、捏合=缩放、**三指竖向滑动=滚轮、三指轻按=键盘**。
- 冲突面：①系统存在系统级三指手势（三指下滑截屏等，属系统快捷）【需核实：当前系统版本的具体三指快捷】，应用把三指占作滚轮/键盘，
  两者在同一手势空间竞争，最坏情况是"想滚轮却截了远端画面"；②系统导航为边缘侧滑返回 + 底部上滑，会话页把整块 surface 的触摸都吃掉
  （`onTouch` + `gesture`），远端桌面边缘拖拽与返回手势会互相打断；③"单指长按=右键"与系统"长按=菜单/预览"的普遍语义相反。
- 可发现性：全仓 UI 代码检索 `三指|手势` **命中 0** —— 没有任何一次性手势提示、没有手势说明页；`GESTURES.md` 只写给开发者。
  工具条又会 4s 自动隐藏（U-06），新用户进入会话后没有"右键怎么点"的任何线索。

**影响**：核心操作（右键、滚动、唤回工具条）不可发现 → 首评体验扣分；三指与系统快捷冲突属可用性事故风险。
**建议**：①三指手势让开系统快捷（改四指，或设置项提供"三指手势开关"），并在冲突说明里写清；②首次会话给一次性 coach mark（3 秒，
"长按 = 右键 / 双指 = 滚动"，可用 `promptAction` 或自绘淡出层）；③在既有的"操作"sheet（`RemoteSessionPage.ets:2706` 起 `buildActionSheet`）
  增加"手势说明"条目——入口已存在，零成本。
**工作量**：S（说明条目）/ M（改手势映射 + 引导层）。

---
## 六、P3

### U-21 【P3】动效时长/曲线与 `DESIGN.md` 表格不一致
- `DESIGN.md:130-132`：全屏页面转场 **300/300ms + `Curve.Friction`**；控件 160–180/280–420ms；状态变化 180/280ms。
- 代码：转场 `TransitionEffect…animation({duration:300, curve:Curve.Friction})`（`Index.ets:564-571`）**但外层 `animateTo` 用的是
  `curves.springMotion(0.38,0.86)`**（`:516`、`:523`）——在 `animateTo` 里状态变化时，实际生效的是 `animateTo` 的曲线，两者冲突。
- 会话工具栏淡出：`180/260ms + Curve.FastOutSlowIn`（`RemoteSessionPage.ets:1043`），与 `DESIGN.md` 的 `Friction` 也不一致。
**建议**：确定唯一口径（推荐统一 `springMotion` 用于手势驱动、`Friction` 用于系统式转场），改 `DESIGN.md` 或改代码，二者必须一致。S。

### U-22 【P3】`Index.ets` 头部残留死注释与死配置
- `:65-75`：两段注释（"Height of the search field's row…"、"The same room on the address book page…"）**没有对应的常量声明**（`SEARCH_BAR_HEIGHT`/`ADDRESS_BOOK_TOP_INSET` 已随搜索框迁移删除）。
- `:9-13` 类文档仍写"the system `Tabs` component carries the navigation"，而实现早已是 `HdsTabs`（`:1006` 注释自己指出了替换）。
- `DynamicHideParams` 的 `hideBottomBuilder: true`（`:686`）已无对象（`bottomBuilder` 被撤，`:701-711`）。
**建议**：清理；这类文档漂移会误导下一位接手者（`HANDOFF.md:346-360` 的"待验证"清单同样已过期）。S。

### U-23 【P3】文案与单位不一致（中英混排/字符当箭头）
- `files_download`/`files_upload` 的中文值尾随箭头字符（`下载 →` / `上传 ←`，`base/element/string.json`），而英文值没有；
  而按钮本身已经画了 `SymbolGlyph(arrow_*)`（`FileTransferPage.ets:833-838`）→ **图标 + 字符箭头重复**，且违反 `DESIGN.md:166`「不要把字当图标」。
- `quality_best` 英文 "Good image quality" 与中文"高画质"语义不对等；`option_view_only` 英文 "View mode" 与中文"只看不控"不等；
  `settings_theme` 这一行的标签是"深色模式/ Dark mode"，点开却是三选一（`SettingsTab.ets:133`、`:185` → 跟随系统/浅色/深色）。
- `Ctrl/Alt/Shift`、`H.264` 等专有名保留英文是正确的（键盘键名/H.264 属惯例），无需本地化。
**建议**：去掉字符串里的箭头字符；修正三处英译；主题行改"外观 / Appearance"。S。

### U-24 【P3】2in1（键鼠/悬停）几乎没有考虑
- 全仓检索 `hoverEffect|onHover|MouseAction|onMouse|MouseButton`：**命中 0**；`HdsTabs` 的 `adaptToHandedness` 未用（`HdsTabs.md:531-560` 区段）。
  自绘可点区域（`PeerCard` 的 `Row.onClick`、chip 行、文件行）没有 hover 反馈与光标变化；`Button` 有默认 `hoverEffect`，自绘 Row 没有。
- 官方通用属性 `hoverEffect(HoverEffect.Auto)`、`onHover` 即可，成本极低。
**建议**：给所有自绘可点区域补 `hoverEffect(HoverEffect.Auto)`；列表项在 `xl` 下补 hover 底色。S。

### U-25 【P3】空态信息层级与"下一步"缺失
- 地址簿三种空态只有两行文字（`AddressBookTab.ets:904-920`）；"未登录"空态不给登录按钮（`:499-502`），用户只能去设置页。
- 文件页空态无图标（`FileTransferPage.ets:799-809`），`busy` 与空目录共用同一行文案，用 `files_loading`/`files_empty` 二选一（`:802`）→ 无动效、无区分骨架。
**建议**：空态 = 图标（`SymbolGlyph`）+ 标题 + 说明 + 主操作按钮（官方无组件，自绘但按此结构）。S。

### U-26 【P3】提示（toast）与 HDS 视觉体系不一致
- `promptAction.showToast`（`AddressBookTab.ets:461,465`、`PeerTextDialog.ets:55`）是官方 API，但样式不是 HDS 的。
- HDS 提供 `HdsSnackBar`（图标 + 文案 + 操作 + 样式，`@hms.hds.HdsSnackBar.d.ets:16-46`）。
**建议**：统一换 `HdsSnackBar`（"已保存/保存失败"这类可带"重试"操作）。S。

### U-27 【P3】启动页/图标已合规，但启动观感仍可打磨
- 已合规项：`startWindowIcon = $media:icon`、`startWindowBackground = $color:start_window_background`（`entry/src/main/module.json5`），
  且 `start_window_background` **浅 `#F1F3F5` / 深 `#000000` 成对**（`color.json:3` / `dark/color.json:3`）；
  图标 1024×1024（`entry/src/main/resources/base/media/icon.png`、`AppScope/resources/base/media/app_icon.png`，PNG IHDR 实测 1024×1024）。
- 可打磨：启动背景与应用首帧底色（`bg_page` 浅 `#F1F3F5`）一致 ✓，但深色启动背景 `#000000` 与深色 `bg_page #000000` 一致 ✓——**这一项实际是达标的**，无需改；
  真正缺的是首屏没有品牌/名称（`EntryAbility_label` 只在系统层）。属可选打磨。
**工作量**：—（不改）。

### U-28 【P3】悬浮钮"点不动"的历史问题未闭环，属已知风险项
- 代码注释记录了实测："the handle does not receive taps, and a plain click with no gesture attached does not either,
  while the buttons inside the bar do"（`RemoteSessionPage.ets:1662-1667`），现已改成 `GestureGroup(Tap,Pan)` 独占识别（`:1674-1694`）。
- 静态无法判定新写法是否真的修好：`TapGesture` 与 `PanGesture` 同组 `Exclusive` 在"无位移"时应判 tap，**【需真机】** 复验；
  若不生效，会话内就失去唯一唤回工具条的入口（`onPointerMoved` 已刻意不再抬升工具条，`:1709-1711`），属功能级风险。
**建议**：真机优先验这一条（写入验收清单第 1 项）。

### U-29 【P3】`HANDOFF.md` 中"已真机验证的 HDS 结论"与当前代码存在偏差（文档债）
逐条核对（任务要求项）：

| HANDOFF 结论 | 当前代码 | 是否落实 |
|---|---|---|
| 坑 23 `HdsActionBar.primaryButtonBuilder` 撑坏面板，改用 `primaryButton` | **全仓已无 `HdsActionBar`**（检索 0），操作条改自绘 `Row`（`SessionToolbar.ets:76-131`） | **未落实（绕过）** → U 手搓 #1 |
| 坑 24 主按钮默认品牌色、图标必须纯填充路径 | 现无 `HdsActionBar`，改用 `SymbolGlyph` + 系统符号（`SessionToolbar.ets:173-176`、`:207`、`:241`） | 规避了，结论已失效 |
| 坑 25 `DevicesTab.ets` 是死代码 | 文件已不存在（`entry/src/main/ets/components/` 无此文件） | ✅ 已清理 |
| 坑 31 大标题必须用 `HdsNavigation` | `Index.ets:669-674`（`titleMode(FULL)` + `bindToScrollable`） | ✅ 已落实 |
| 坑 32 标题栏默认浮在内容上，解法 `enableComponentSafeArea: true` | **已回退为 `false`** + 魔数 136vp（`Index.ets:63,728`） | ⚠️ **反向改动**（理由合理但风险高）→ U-03 |
| 坑 33 沉浸光感需 module metadata + 组件侧 `systemMaterialEffect` | `module.json5` `metadata ohos.arkui.UIMaterial.state=enable` ✅；`Index.ets:719`、`:1057` 传参 ✅ | ✅ 已落实（但平板纵向失效 → U-01） |
| 坑 34 两个同名 `ScrollEffectType` 需从 HDS import | `Index.ets:21` 从 `@kit.UIDesignKit` import，`:717` 用 `IMMERSIVE_GRADIENT_BLUR` | ✅ 已落实 |
| `HANDOFF.md:346-360` 待真机验证 5 条 | 其中"搜索框已移进 bottomBuilder / 地址簿 inset = 192vp"**已过期**：搜索框改为列表内首项（`AddressBookTab.ets:488-497`），inset 只有 136（`Index.ets:1089`） | ⚠️ 文档债，需同步 |

**建议**：把上表结论回写 `HANDOFF.md`，避免下一轮按过期指令改错。S。

---

## 七、折叠屏 / 平板 / 2in1 的最大风险（任务评估点 3）

**最大风险：宽断点只改了"页签栏方向"，没有改"页面结构"，叠加安全区不跟随形态变化 → 平板/折叠展开态是"放大的手机 + 一条 65vp 竖条"。**

按风险排序：

1. **导航形态失效（U-01，P0）** — `Index.ets:1041-1058`。65vp 竖向 `HdsTabs` + 官方不支持的纵向悬浮样式/材质；
   官方推荐件 `HdsSideMenu`/`HdsSideBar`（默认 200–280vp，可拖拽宽度）完全没用。
2. **没有分栏（U-02，P1）** — `Index.ets:673` 恒 `Stack`。平板上"列表 → 会话"是整页覆盖，官方 `Split` 能力空置。
3. **避免区不跟随旋转/折叠/窗口改变（U-07，P1）** — `EntryAbility.ets:129-130` 只读一次，无 `avoidAreaChange` 监听。
4. **强制锁方向（U-08，P1）** — `RemoteSessionPage.ets:2333-2346`，2in1 上会与窗口形态冲突。
5. **半模态不约束宽度（U-15，P2）** + **会话/文件页安全区缺口（U-04/U-05，P1）**：大屏上最容易被一眼看出的"没适配"。
6. **内容宽度上限有做，但居中依赖 Scroll 默认对齐** — `Index.ets:1126`（`maxWidth`）作用在内层 `Column` 上，
   外层 `Scroll` 只给了 `.align(Alignment.Top)`（`:1142`）；`FileTransferPage.ets:656` 的 `maxWidth` 直接作用在根 `Column` 上且**没有居中容器**，
   2in1 上大概率贴左（**【需真机】**：截图确认是否居中；若贴左，用父容器 `justifyContent: Center` 包一层）。
7. **没有折叠屏专项**（无 `FoldStatus`/hinge 相关调用，检索 0）：靠宽度断点重排**本身符合官方"按宽度不按设备"的思路**
   （`Breakpoint.ets:6-24` 的注释正确），但要保证 ①折叠展开时媒体查询真的重排（`mediaquery` 监听已注册，`:95-125`），
   ②展开瞬间的安全区正确（= 第 3 条），③展开后 `barOverlap`/`vertical` 切换不留残影（需真机）。
8. **横竖屏**：断点驱动（`sm`→`md` 会触发底部栏↔侧栏切换）逻辑在，但切换瞬间 `contentBottomInset 104 ↔ 24` 与 `barHeight 65` 的对应关系没有集中定义，易出现一帧空带（**【需真机】**）。

**创建设备矩阵建议（上架前必做，本会话无法执行）**：手机竖屏 / 手机横屏 / 折叠展开（≈780–840vp）/ 平板横竖（≈1100–1280vp）/ 2in1（≥1440vp，窗口可缩放）+ 深/浅两主题 + 大字号（1.3×）= 共 ≥ 12 组，每组记录 5 个页面。

---

## 八、任务 8 项评估点对照

| # | 评估点 | 结论 | 对应条目 |
|---|---|---|---|
| 1 | 架构合规（`HdsNavigation`/`HdsTabs`/标题栏/Tab/`bindSheet`） | 骨架合规；宽断点 Tab 形态不合规；页面栈手搓；8 处官方等价组件未用 | U-01, U-02, §四 |
| 2 | 设计令牌（色/字号/圆角/间距/dark 成对/浅色验证） | `base`↔`dark` 完整配对（38/38）；无违规字面量；**高度 token 未统一**；**浅色态无验证记录**；HDS 与自绘卡片令牌不一致 | U-10, U-11, U-18, U-09 |
| 3 | 响应式与形态（断点是否真被用、三种 deviceTypes、写死 vp） | `Breakpoint.ets` **三个页面真实使用**（`Index:331`/`RemoteSessionPage:556`/`FileTransferPage:167`），`pagePadding/maxContentWidth` 落地；但分栏缺失、侧栏尺寸写死、锁方向 | §七, U-01, U-08, U-17 |
| 4 | 沉浸式与安全区（全屏窗口 + 两个 inset 覆盖所有页面） | **外壳覆盖 ✅**；文件页 ❌、会话页默认态 ❌、sheet/对话框靠组件自身（可接受）；inset 不随形态更新 ❌ | U-04, U-05, U-07 |
| 5 | 交互与可用性（手势可发现性/工具栏淡出/返回/空态文案） | 手势实现正确（`PinchGesture`/`PanGesture`/`GestureGroup` 官方识别器，见 `VideoSurface.ets:716` 区段、`RemoteSessionPage.ets:1674`）；**可发现性弱**（工具栏自动隐藏 + 悬浮钮不可见图标语义靠 aria text）；返回键已处理（`Index.ets:390-400`）；空态偏薄 | U-06, U-25, U-28, §四#9 |
| 6 | 无障碍（分组/装饰 no/图标按钮命名/热区/对比度） | 图标按钮命名 **做得好**（`SessionToolbar.ets:192,231,257`、`FileTransferPage.ets:681,702,719`）；装饰节点 `accessibilityLevel('no')` 用得对（`PeerCard.ets:113,165`、`SectionCard.ets:37`）；**热区与对比度不达标**；地址簿页零属性 | U-09, U-12, U-13 |
| 7 | 一致性（中英混排/文案语气/单位/图标语义/动效） | 图标语义统一（全 `sys.symbol.*`，无字符图标 ✅）；无硬编码中文 UI 串 ✅（全仓中文仅出现在注释）；**动效曲线与 DESIGN 冲突**、**文案/单位细节**待修 | U-21, U-23, U-26 |
| 8 | 上架观感（启动页/首屏密度/地址簿空态/首连等待） | 启动页合规（图标 1024 + 背景深浅成对）；首屏密度偏高（连接卡 + 本机 ID 卡 + 两个列表 + QR，`RemoteTab.ets:264-440`）；空态薄；**首连等待是最大扣分** | U-06, U-25, U-27 |

---

## 九、已在规范内、不要改的部分（避免下轮误伤）

1. **大标题/沉浸光感的接法**：`HdsNavigation` + `titleMode(FULL)` + `bindToScrollable([shellScroller, bookScroller])`（`Index.ets:669-675`）——
   双 scroller 绑定是对的（地址簿自带 `List`，`AddressBookTab.ets:488`）。
2. **`HdsTabs` 替换内置 `Tabs`**（`Index.ets:1006,1015`）：方向正确，`BottomTabBarStyle` + `barOverlap` 是官方悬浮页签的正规写法（`:1022-1044`）。
3. **半模态/菜单/确认框**：`bindSheet`（`Index:740`、`RemoteSessionPage:1921`、`FileTransferPage:658`、`RemoteTab:405`、`SettingsTab:185`）、
   `bindMenu`/`Menu`（`SessionToolbar.ets:258`、`PeerCard.ets:197`、`FileTransferPage.ets:796`）、`AlertDialog.show`（`SettingsTab.ets:380`、
   `RemoteSessionPage.ets:1844,2732,2771`、`FileTransferPage.ets:559`）都用了官方件。
4. **分组列表**：`List` + `ListItemGroup({style: CARD})` + `ListItem`（`SettingsTab.ets:106-153`）、`swipeAction`（`AddressBookTab.ets:530`）——官方写法。
5. **图标**：全 `SymbolGlyph` + `sys.symbol.*`；Tab 图标是自备 SVG（`tab_remote/devices/settings.svg`，属设计资源，非手绘图标）。
6. **令牌纪律**：颜色字面量仅 3 处且都是 `DESIGN.md` 允许的例外（`RemoteCursor.ets:331,334`、`RemoteTab.ets:436-437`、`ThemeService.ets:67`）；
   无硬编码 UI 文字（中文仅存在于注释）。
7. **手势识别器**：`PinchGesture`/`PanGesture`/`GestureGroup` 均为 ArkUI 官方识别器，没有自己数手指（符合 `DESIGN.md:142-143`）。
8. **`animateTo` 调用式**（`Index.ets:516`、`RemoteSessionPage.ets:1043`）而非 `.animation()` 属性式（符合 `DESIGN.md:139`）。
9. **`accessibilityText/Group/Level`** 在工具条、远程首页、文件页、会话 surface 上用得对（`RemoteSessionPage.ets:1762-1763`）。

---

## 十、上真机前无法闭环的项（验收清单，按优先级）

> 本会话无设备（`hdc` 不可执行），下列结论**必须**在真机上确认后才能写进交付说明。

1. **会话悬浮钮能否点击**（`RemoteSessionPage.ets:1674-1694` 的 `GestureGroup(Exclusive, Tap+Pan)`）——若不生效，工具条无入口。
2. **大标题是否压住首屏内容**（字体 1.0× / 1.3× 各一次；设置页、地址簿、远程页三处；`Index.ets:63`）。
3. **平板/折叠展开态页签栏形态**（`lg`/`md` 边界：780 / 840 / 1100vp）——侧栏宽度、文字是否截断、材质是否消失。
4. **旋转/折叠后的安全区**（横竖屏切换后顶栏与状态栏、底栏与手势条；3 键导航模式另测）。
5. **深浅两主题 × 上述形态**：卡片色（自绘 `#1A1A1A` vs HDS 实测 `#262626`）、`text_hint` 可读性。
6. **首连黑屏时长**：从进入会话到首帧出现的真实耗时（决定 U-06 是 S 还是 P1 加急）。
7. **`bindSheet` 在平板宽度下的观感**（是否需 `width` 约束）。
8. **键盘面板与远程软键盘冲突**（`RemoteSessionPage.ets:2888-2942` 与系统输入法的避让，静态无法判定）。

---

## 附录 A：本次核对用的关键命令与文件

```powershell
# 1) 无设备确认
hdc list targets          # → 命令不存在 / 无输出
# 2) HDS 组件官方声明（SDK）
Get-ChildItem 'D:\Program Files\Huawei\DevEco Studio\sdk\default\hms\ets\api' -Filter '@hms.hds.*'
#   → HdsActionBar / HdsSideBar / HdsSideMenu / HdsSnackBar / HdsStyle / HdsVisualComponent …
Select-String -Path '…\ets\kits\@kit.UIDesignKit.d.ts' -Pattern 'export'   # → 全量导出清单（判定"官方有没有这个组件"）
# 3) 离线文档（组件行为/限制）
Get-ChildItem 'C:\Users\USER220350\.dsh\skills\magpie-skills\.skills\harmony-next\references\JsEtsAPIReference\topics\components' -Filter 'Hds*'
#   → HdsActionBar.md / HdsTabs.md / HdsNavigation.md / HdsListItem*.md / HdsSideBar.md / HdsSideMenu.md / HdsSnackBar.md
# 4) 令牌/字符串配对
#   base color 38 项 ↔ dark color 38 项（name 集合一致）
#   string: base 244 ↔ en_US 243（差 session_resolution）
```

**参考文件清单**：`entry/src/main/module.json5`、`AppScope/app.json5`、`entry/src/main/ets/**`、
`entry/src/main/resources/{base,dark}/element/*`、`DESIGN.md`、`GESTURES.md`、`HANDOFF.md`、
SDK `sdk/default/hms/ets/{api,kits}`、harmony-next 离线 `references/JsEtsAPIReference/topics/components/*`。

## 附录 B：本次会话的局限

- **无真机**：所有视觉/动效/字体缩放结论未验证；`HANDOFF.md` 的历史实测只作"线索"，不能当作本轮证据。
- **HDS 运行时行为**：`ADAPTIVE` 材质在低端机的降级路径、`HdsTabs` 纵向时对 `barFloatingStyle` 的忽略方式，均为**读文档+读 SDK 声明**得出，
  官方文档只写"依赖横向 + End"，未写"纵向会怎样"——结论按"不支持即不生效"的最坏假设给出，**需真机确认**。
- **未跑** `ux_audit_pipeline.py` / `lighthouse` / 任何自动化 UX 检测；**不宣称已通过官方 UX 检测**。
- 本报告只写 `.findings/ux.md`，未改任何源文件。
