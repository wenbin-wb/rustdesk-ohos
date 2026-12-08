# V1 → V2 状态管理迁移

用户要求：项目里还在用 V1 状态管理的地方**全部升级到 V2**，新项目不考虑旧版本兼容。
本文件记录规则、清单、顺序与进度，迁移按"一次一页、每页上机验证后再提交"推进。

## 为什么要整

V1（旧）与 V2（新）两套状态管理**不能在同一组件内混用**。当前项目除了新写的
`SessionBar`（`ToolBarV2` 封装，V2）之外，其余 10 个组件/页面全是 V1；混用的直接后果是
同一屏里两套状态机制并存，行为边界难判断（例如工具栏 `activatedIndex` 高亮不亮，
一开始怀疑是 V1→V2 传值不同步）。

**更正**：查过官方文档（V1/V2 混用指导、@Param 迁移说明），**原始类型跨 V1 父 → V2 子
是正常同步的**（只有复杂对象才需要 `UIUtils.enableV2Compatibility`）。所以"高亮不亮"
**不是**混用导致的，需要另查（候选：ToolBarV2 的 `activatedIndex` 取值/时序，或 items 的
观察范围）。迁移本身的目标仍是：统一到一套状态机制，新代码只写 V2。

## 装饰器映射

| V1 | V2 | 备注 |
|---|---|---|
| `@Component` | `@ComponentV2` | `@Entry` 可与 `@ComponentV2` 组合 |
| `@State` | `@Local` | 只能组件内部初始化 |
| `@Prop` | `@Param` | 允许本地默认值；父组件仍可为 V1 |
| `@Link` | `@Param` + `@Event` | V2 没有双向绑定，子改父要回调；这是**语义改动**，必须逐处看调用方 |
| `@Provide`/`@Consume` | `@Provider`/`@Consumer` | 本仓未用 |
| `@Watch('x')` | `@Monitor('x')` + `IMonitor` | 多个字段可合并进一个 `@Monitor` |
| `@Observed` + `@ObjectLink` | `@ObservedV2` + `@Trace` | 本仓未用 |
| `@StorageProp`/`@StorageLink` | `AppStorageV2.connect()` / `PersistenceV2` | 语义改动，需按存取方式重写 |
| `@BuilderParam` | `@BuilderParam` | 不变 |
| 普通函数成员（父传回调） | `@Event` | V2 里普通成员不允许由调用方初始化 |

## 清单（`entry/src/main/ets`，共 10 个文件 / 226 处 V1 装饰器）

| 文件 | V1 用量 | 要点 | 状态 |
|---|---|---|---|
| `components/ui/EmptyState.ets` | 5 | 纯 @Prop + @BuilderParam | ✅ 已迁移 |
| `components/PeerCard.ets` | 8 | @Prop → @Param，`onConnect` → @Event | ✅ 已迁移 |
| `components/RemoteCursor.ets` | 16 | 8 个 `@Prop @Watch('repaint')` 合并成一个 `@Monitor`；`feed` 普通成员改 `@Param`（V2 禁止父组件初始化普通成员） | ✅ 已迁移 |
| `components/VideoSurface.ets` | 16 | 11 个父传回调 → @Event（`SurfaceLifecycle` 是普通类，其回调不加 @Event） | ✅ 已迁移 |
| `components/RemoteTab.ets` | 19 | @State 12 / @Prop 4 / @Watch 2；`scroller` 普通成员→@Param | ✅ 已迁移 |
| `components/AddressBookTab.ets` | 21 | 含 **4 个 @Link** → `@Param` + 4 个 `@Event`（父 Index 记录值）；`bookScroller`→@Param | ✅ 已迁移 |
| `components/SettingsTab.ets` | 13 | @State 9 / @Prop 3 / @Watch 1；两个 @Prop 无初值 → `@Require @Param` | ✅ 已迁移 |
| `pages/FileTransferPage.ets` | 20 | 2 个 `@StorageProp` → `@Local insets = windowInsets()`（见 `common/WindowInsets.ets`） | ✅ 已迁移 |
| `pages/RemoteSessionPage.ets` | 66 | 61 个 @State→@Local、4 个 @Prop→@Param、2 个 @StorageProp→共享 insets、两个回调→@Event | ✅ 已迁移 |
| `pages/Index.ets` | 42 | `@Entry @ComponentV2`，41 个 @State→@Local、2 个 @StorageProp→共享 insets | ✅ 已迁移 |

## 推进顺序

1. 叶子组件（EmptyState、PeerCard、RemoteCursor、VideoSurface）—— 改动局部，风险最低。
2. `RemoteTab` → `AddressBookTab`（后者有 4 个 @Link，是唯一需要重新设计数据流的地方）。
3. `SettingsTab` → `FileTransferPage`（@StorageProp）。
4. `RemoteSessionPage`（61 个 @State，先迁状态，再回归会话链路：操作栏/面板/键盘/密码）。
5. `Index`（@Entry + 三个弹窗 + 账户/服务器状态）。

每步：`hvigorw assembleHap` 通过 → 装机 → 对应页面/功能走一遍（ui-probe + 截图）→ 提交。

## 迁移中确认的两条语法事实

1. **`IMonitor` 是全局声明**（`ets/component/common.d.ts` 的 `declare interface IMonitor`），
   **不要**从 `@kit.ArkUI` 导入 —— Kit 没有导出它，导入会直接编译报
   `'X' is not exported from Kit 'ArkUI'`。
2. **V2 里普通成员（无装饰器）不能由父组件初始化**，会报 10905324；父传的非回调对象要写成
   `@Param`（例如 RemoteCursor 的 `feed`）。回调成员一律 `@Event`。
3. `@Local private` 可用（保留 private 与默认值）；`@Param` 允许本地默认值且只读。
4. **V2 父组件同样不能初始化 V2 子组件的普通成员**（V1 父可以，是兼容路径）：PeerCard 的
   `tagColors` / `menuItems` 在 RemoteTab 迁到 V2 后立刻报 10905324，已改 `@Param`。
5. `@Monitor` 是异步合批触发，`@Watch` 是同步；回调里不要写依赖"同帧内已更新完成"的逻辑
   （本仓两个用法都是"重新读一遍状态"，无差异）。

## 已知风险

- **@Link 改 @Param + @Event** 不是改名：AddressBookTab 的面板草稿（`draftBook`/`draftTags`）
  是子改父的典型，迁移时要保证父组件的状态写回路径与原来一致，否则"取消/确定"语义会变。
- **@StorageProp → AppStorageV2** 要确认写入方（EntryAbility 里写 `statusBarInsetPx` 等）也一并
  改成 V2 的存储或保留 AppStorage 单向读取的兼容写法。
- V2 的 `@Param` 是只读的；任何在子组件里直接改 `@Prop` 的地方，迁移后都会变成编译错误——
  这些地方正是需要用 `@Event` 回调父组件的点，逐处确认。
- 迁移期间父组件仍是 V1 是允许的（V1 父 + V2 子），所以可以分批上线，不必一次迁完。

## 上机验证记录（2026-12-08 晚，模拟器 x86_64）

| 验证项 | 结果 | 说明 |
|---|---|---|
| 首页三 tab 渲染（RemoteTab/AddressBookTab/SettingsTab） | ✅ | ui-probe 节点齐全，卡片（PeerCard）正常 |
| 会话画面 + 远端光标（VideoSurface/RemoteCursor） | ✅ | 连 `251654325` 出图，无崩溃 |
| **V1 父 → V2 子 @Monitor 链路**（`attemptRevision`） | ✅ | 连上再断开后，首页状态行从「正在打开会话…」回到「就绪」——若 @Monitor 不触发会卡在前者 |
| `peersRevision`（地址簿刷新 → 最近列表） | ✅（启动路径） | 启动后最近列表有数据；该路径同时依赖 aboutToAppear 的初次加载，不能单独归因 |
| `serverRevision`（保存服务器 → 设置页 API 行刷新） | ⚠️ **不可观测** | 设置页的「API 服务器」行只在 `getApiServer()` 非空时渲染；本次在对话框里填入 `http://39.108.142.143:21114` 并保存，重启后该行仍不出现 → 保存/读取 API 配置这条链路本身有问题（**迁移前就存在**，与 V1/V2 无关），需要单独查。@Monitor 机制本身已由 `attemptRevision` 那条证明可用。 |
| RemoteTab 的重命名/备注弹窗（V2 组件 + V1 `CustomDialogController`） | ⏳ 待验 | 复核意见第 3 条要求上机点一次；若异常改用 `promptAction.openCustomDialog` |

## 复杂对象跨 V1/V2 的处理

官方要求 V1→V2 传**复杂对象**时用 `UIUtils.enableV2Compatibility(...)` 标记，否则属性级变更不联动。
迁移中途曾在 `Index.ets` → `SettingsTab.userProfile`、`AddressBookTab.ets` → `PeerCard.tagColors`
两处包过；**现在两端都已是 V2，包装已删**——该接口对 V2 对象是恒等返回，留着会让"全部 V2"
这个结论自相矛盾。若将来出现新的 V1→V2 边界，按官方《状态管理V1和V2混用指导》在调用处补包。

不论哪一端，`tags` / `menuItems` 这类每帧新建的数组都没有包（逐帧包代理得不偿失），它们的约束
是**父组件整体替换、子组件只读**；改成就地改字段时要重新评估。
## 窗口安全区改成 V2（2026-12-08 晚）

新增 `common/WindowInsets.ets`：`@ObservedV2 class WindowInsets { @Trace statusBarPx; @Trace navIndicatorPx }`，
通过 `AppStorageV2.connect(WindowInsets, 'windowInsets', …)` 共享。`EntryAbility.publishAvoidArea`
现在同时写两处——V2 的共享对象 + 旧的 `AppStorage` 键（未迁移完的页面还在用 `@StorageProp` 读）。
最后一个页面迁移完时，`writeInset` 里那行 `AppStorage.setOrCreate` 和两个键常量一起删。

这是 `@StorageProp` 的官方迁移路径（《应用内状态变量迁移》：AppStorage → AppStorageV2、
PersistenceStorage → PersistenceV2）。
## 迁完了（2026-12-08 晚）

全部 `entry/src/main/ets` 下的组件/页面都在 V2：
- 10 个文件（EmptyState、PeerCard、RemoteCursor、VideoSurface、RemoteTab、AddressBookTab、
  SettingsTab、FileTransferPage、RemoteSessionPage、Index）+ 本来就 V2 的 SessionBar；
- 全仓 `@State/@Prop/@Link/@Watch/@StorageProp/@Component` 只剩注释里的历史说明，代码 0 处；
- `EntryAbility` 不再写旧的 `AppStorage` 键，窗口安全区只有 `AppStorageV2` 一个来源；
- `Index` 是 `@Entry @ComponentV2`，三个弹窗（服务器/登录/密码）都在 `CustomDialogController`
  的 `builder: CustomContentDialog(...)` 里，实测服务器设置、重命名、密码提示都能正常打开且
  带出当前值。

## ToolBarV2 的「当前项高亮」：根因与修法

迁移前 `activatedIndex` 传了却不亮。迁完仍是如此，说明**与 V1/V2 混用无关**。查 SDK：
`ToolBarV2ItemState` 有 `ENABLE=1 / DISABLE=2 / ACTIVATE=3` 三个值——**高亮是由子项的
`state === ACTIVATE` 决定的**，只传 `activatedIndex` 不会切换配色。修法在
`SessionBar.applyActivation()`：按 `activatedIndex` 逐项设置 `state`（`ToolBarV2Item` 是
`@ObservedV2`、`state` 是 `@Trace`，赋值即刷新），并在 `@Monitor('activatedIndex')` 里重算。
实测：打开键盘后「键盘」入口变品牌蓝（`out/probe/crop_activated_now.png`），关闭后恢复。

## 最终上机验证（模拟器 x86_64，2026-12-08 19:00–20:00）

| 验证项 | 结果 |
|---|---|
| 首页三 tab 渲染 / 书籍切换（未分类 29→14 台）/ 搜索 "desktop" 筛到 1 行 | ✅ |
| 设置页 + 服务器设置弹窗（字段、保存按钮） | ✅ |
| 设备行菜单（重命名/备注/连接/忘记密码）与重命名弹窗（带出当前名称） | ✅ |
| 密码提示弹窗（忘记密码后连接：标题/说明/记住密码/取消/连接） | ✅ |
| 会话：出图、底部五个入口、「操作」「互动」面板、键盘单行、结束确认 | ✅ |
| 文件传输页：路径栏、远程/本地切换、目录列表、底部栏 | ✅ |
| 窗口安全区（共享 insets）：文件页顶栏、首页 tab 栏不入状态栏/手势条 | ✅ |
| ToolBarV2 当前项高亮（键盘打开时「键盘」变蓝） | ✅ |

## 复核意见的处理（2026-12-08 20:20，提交 9293611）

独立复核（reviewer）对收尾三个提交的结论是「有问题」，其中唯一的功能回归与若干清理项已处理：

| 编号 | 内容 | 处理 |
|---|---|---|
| F1 | `Index.serverCfg` 就地赋值在 V2 `@Local` 下不再触发刷新 → 服务器弹窗的「明文 HTTP」警告不实时 | `setServerField` 改为逐字段复制后整体替换；实测把 API 清空后警告**立即消失**（修复前会停住） |
| N1 | WindowInsets 注释写了"任意线程"，与 AppStorageV2 的 UI 线程限制冲突 | 改成官方口径 + `writeInset` 同步约束 |
| N2 | EntryAbility 用裸字符串给 `writeInset` 选字段，改一处就会静默失效 | 调用点改传导出常量 |
| N3 | 两端都已是 V2 后仍留着 `UIUtils.enableV2Compatibility`（对 V2 对象是恒等返回） | 删掉两处包装、import 与过时注释 |
| N4 | `onSubTabChange` 是死 API（subTab 只读） | 删除声明与 Index 接线 |
| N5 | FileTransferPage 的 `if (this.onExit)` 恒真 | 去掉 |
| N7 | `as WindowInsets` 断言在注释里说明清楚 | 改 `!` 并写清为什么安全 |
| R3 | applyActivation 会覆盖 DISABLE | 跳过 DISABLE 项 |
| R1 | 地址簿搜索框（子报父再回灌）在中文 IME 下可能抖动 | **未验证**：模拟器无法模拟中文 IME 组合输入，需真机上中文连打确认；若抖动，把编辑值改放子组件 `@Local`、`@Event` 只上报 |
| R5 | 会话内按返回键 | **已验证**：会话中点返回键回到首页，状态行回到「就绪」 |

## 两条静态规则上的例外，写在这里以免下次被当成问题

1. `WindowInsets` 的 `store!` 是本仓**唯一**的非空断言：仓库的 ArkTS 规则写"不用 `!`"，而官方
   `AppStorageV2` 示例正是 `connect(...)!`，且该 key 私有、类型固定，断言不可能错。改动它之前请
   先确认官方示例是否变了。
2. `Index.setServerField` 用逐字段复制而不是对象展开：ArkTS 不支持对象展开（`arkts-no-spread`）。
