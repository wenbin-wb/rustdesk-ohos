# 交接：到另一台机器继续（真机验证）

写于 2026-12-08。上一台机器的设备连接断了，此后所有改动**只有编译和静态门禁的保证，没有一条上过真机**。

> **2026-12-08 续：已在本机（DevEco 模拟器 x86_64）把下面 8 项跑完一遍。**
> 结论、证据与修复清单在 [DEVICE_TESTS.md](DEVICE_TESTS.md) 第十二节，汇总在 [VERIFY.md](VERIFY.md)
> 的「真机已验（2026-12-08…）」一节。8 项里 1/3/4/5 发现并修掉了问题，2/6/7/8 原样通过；
> 剩余待办也在那一节末尾。模拟器不是手机：先补了 x86_64 的原生核心，见
> `build_bridge_x86_64.ps1` 与 `rust_ohos_build.ps1 -Target`。

---

## 一、先做什么（按顺序）

### 1. 环境起来

```powershell
pwsh -File setup_ohos_toolchain.ps1      # 一次性
pwsh -File build_libsodium_ohos.ps1      # 一次性
pwsh -File build_bridge.ps1              # Rust 核心 + 桥接（约 13 分钟，改了 Rust 才需要）
.\hvigorw.bat assembleHap --mode module -p product=default -p module=entry@default
```

Rust 工具链可能在 `CARGO_HOME` / `RUSTUP_HOME` 而非默认位置 —— `rust_ohos_build.ps1` 已经读
`CARGO_HOME`，设好环境变量即可。单独跑它时还需要 `$env:OHOS_NDK_HOME = "C:\ohos-ndk"`。

签名：`devecocli auth login` → `devecocli signature generate`。详见 README「签名」。

### 2. 装包

```powershell
hdc install -r entry\build\default\outputs\default\entry-default-signed.hap
hdc shell aa start -a EntryAbility -b com.wenbin.rdremote
```

设备锁屏时 `aa start` 会失败，先解锁。

### 3. 按这个顺序验（从风险高到低）

**这一批全部未经真机验证**，按改动对用户的影响排序：

| # | 验什么 | 怎么验 | 不符合说明什么 |
|---|---|---|---|
| 1 | **会话操作栏** | 连一台机器，唤出工具栏 | 新布局是「左身份信息 + 右 HdsActionBar」横向两段。窄屏可能挤；身份信息可能被圆按钮压扁；HdsActionBar 自带阴影可能与我保留的外层浮层叠成两层 |
| 2 | **断开连接** | 点电源图标 | 应为 danger 色按钮，点击弹二次确认。它上一轮被误移进菜单，已放回栏上 |
| 3 | **文件页两栏** | 会话 → 更多 → 操作 → 文件 | 路径栏（返回/新建/关闭）与底部操作条都换成了 HdsActionBar，都是图标无文字。上传/下载的箭头随当前面板翻转 |
| 4 | **四个对话框** | 首页连设备（密码框）、设置登录（登录框）、地址簿行菜单重命名/备注、更多 → 服务器配置 | 全部改成 CustomContentDialog。看标题、按钮、关闭方式、最大高度是否正常 |
| 5 | **测试连接按钮** | 服务器配置填一个地址 → 点「测试连接」 | 应显示绿色对勾「服务器可达」或红色感叹号「无法连接」。**注意**：它只测可达性，不验凭据，401 也算可达 |
| 6 | **设备卡片** | 地址簿 / 最近 / 局域网三个列表 | 已换成 HdsListItemCard，**真机验过一次**（图标、名称、ID、在线点、行尾菜单、密码钥匙都对）。这次又动过周边，复查 |
| 7 | **tab 图标** | 底部三个 tab | 从手绘 SVG 换成系统符号：`remote_control_component` / `pc_and_phone_fill` / `gearshape`。**字形没看过**，很可能要换 |
| 8 | **标签 chip 选中态** | 地址簿顶部标签 | 已验过一次（蓝底白字白点）。复查 |

验完更新 [VERIFY.md](VERIFY.md) 和 [DEVICE_TESTS.md](DEVICE_TESTS.md)，已经约定「已验标 ✅ 附证据，未验明确标注，不做推测性声明」。

---

## 二、这批改了什么（背景）

目的是 issue #26：把自建 UI 组件换成官方组件。已完成：

| 原来 | 现在 |
|---|---|
| 标签筛选手搓药丸 | `Chip` |
| 远程/本地按钮对 | `CapsuleSegmentButtonV2` |
| 划动操作 Row | `HdsListItem` + `swipeActionOptions` |
| 设备卡片 Row | `HdsListItemCard` |
| `SectionCard` | `ListItemGroup(CARD)`（文件已删） |
| 4 个自绘 `@CustomDialog` | `CustomContentDialog` |
| 会话操作条 Row | `HdsActionBar` |
| 文件页路径栏/操作条 | `HdsActionBar` |
| 3 个 tab SVG | 系统符号 |
| 首页连接状态、本机 ID | 功能改动，见下 |

同时修的一批功能缺陷（都不需要真机判断对错，但**同样没验过**）：

- 横向拖动会竖向滚（`wheel` 只发了 y 轴，核心其实支持水平滚动）
- 会话状态点连接前就变绿；「中继」在 `connection_ready` 之前是编的；重连不清旧值
- 一次传多个文件时，第一个 `job_done` 就宣告全部结束
- 文件页完全不处理 `close`，对端断开后一直显示加载中
- 文件页远端目录读失败时 `busy` 永远为真
- 一次失败的红字永久盖住之后所有正常状态
- 从地址簿/最近列表可以连到自己
- 取消密码框后首页卡在「正在打开会话…」
- token 失效（401）全仓无人处理
- EL2 密码存储打不开时整体失效，且回退逻辑会删掉刚存的密码
- 设备 ID 只校验非空，字母串会被当成 ID 去连

完整的提交历史 `git log` 可见，每条提交信息都写了「为什么」和「怎么验」。

---

## 三、还没做

1. **会话操作栏的展开/收起动效** —— issue #26 标注「风险最高，必须真机复验」。`HdsActionBar` 的 `isExpand` 我接的是菜单开关，实际行为未验证。
2. **`VideoSurface` / `RemoteCursor` / `EmptyState`** —— 官方无对应组件，保留自绘。`EmptyState` 补了图标但没补主操作按钮。
3. **V1 → V2 状态管理迁移** —— 用户提过「能用 V2 就用 V2，可以把整个项目的都替换新的」。这不是换组件，是重写状态管理（33 个 `.ets`、约 200 个状态变量，V1/V2 装饰器不能同组件混用）。**建议一次一页、每页上机验证后再提交**，不要一次性改完。
4. **`LoginDialog` / `ServerSettingsDialog` 的按钮无法禁用** —— `CustomContentDialog` 的 `ButtonOptions` 没有 `enabled` 字段，重复点击靠回调里的标志挡。

---

## 四、给下一个会话的提示词

```
请先读 HANDOFF-VERIFY.md（这个文件）和 README.md 的「调试（真机）」一节。

背景：这是一个 HarmonyOS NEXT 的 ArkTS 远程桌面客户端（兼容 RustDesk 协议），
核心是 Rust 经 N-API 桥接。上一台机器做完了一大批 UI 组件替换和功能修复，
但设备断开后再没上过真机——所有改动都只有编译和静态门禁的保证。

现在的任务：真机验证上一批改动，发现问题就修。

## 动手之前，先查官方工具（这是硬性要求）

任何要写或改 ArkTS/ArkUI 代码的地方，都按这个顺序先找答案，找不到再自己写：

1. **先查已装的 skill**。仓库 .claude/skills 下已经有两个，随仓库携带，不用再装：
   - hmos-arkui-develop-skill —— ArkTS 语法陷阱与 API 速查。**写第一个 .ets 之前读它**，
     尤其是 references/quick-rules/ 下的语法限制，我这一路上撞进去的
     arkts-no-untyped-obj-literals、ResourceStr 没有 .length、@Builder 里不能声明
     局部变量，那里都有。
   - hmos-arkts-deprecated-interface-checker —— 改完代码用它扫废弃接口。

2. **再查官方文档库**：`devecocli docs search "<关键词>"` 然后 `docs read <id>`。
   组件参数、类名、默认值都要以它为准，不要凭记忆。

3. **缺什么就装**：`devecocli skills list` 看全量（61 个），
   `devecocli skills add --skill <名字> --project .` 安装。
   注意它会**给每个 agent 各装一份**（.claude/.codebuddy/.codex/.deveco/.opencode/.trae-cn），
   每份体积相同；装完只保留你用的那个，其余可删（.gitignore 已忽略）。

4. **官方组件优先，布局可以重构。**

   这是本项目的一条原则，不是建议。要加或改任何 UI 之前先问：官方有没有对应组件？

   - 有 → 用它。**不要为了保持现有布局而自绘**。现有布局是早期版本的，可以随意改；
     布局服从组件，不是组件服从布局。
   - 组件能力不完全够（比如 HdsActionBar 只有图标没有文字）→ **重新设计布局**把信息
     放到别处，而不是退回自绘。会话操作栏就是这样处理的：动作进 HdsActionBar，身份与
     状态文字移到它旁边。
   - 官方确实没有 → 才自建，并在代码注释里写清为什么（VideoSurface 的视频面、
     RemoteCursor 的指针、EmptyState 的空态，目前就这三个）。

   完成标准是功能对得上、用上了官方组件，**不要求和新旧任何一版 UI 长得一样**。

## 环境

- DevEco Studio 在 <路径>，hdc 在 %DEVECO_SDK_HOME%\openharmony\toolchains\
- 设备序列号：<填>
- 签名用 devecocli auth login + devecocli signature generate 生成
  （build-profile.json5 已设 skip-worktree，密码不会进仓库）

验证顺序见 HANDOFF-VERIFY.md 的表格，从会话操作栏开始（风险最高）。

## 工作方式

- 确认功能状态用 `node tools/ui-probe.js find "文字"` 拿坐标，不要靠截图目测
- 截图只用来看外观（颜色、间距、有没有画出来）
- 每验一项，更新 VERIFY.md / DEVICE_TESTS.md，已验标 ✅ 并附证据
- 发现问题先修，修完重新验，再提交
- 提交信息写清「为什么」和「怎么验」
- 查系统符号名用 tools/system-symbols.txt，别凭猜；但记住名字存在不等于字形合适
```

---

## 五、几个容易踩的坑

- **菜单项不在布局树里** —— `ui-probe.js` 找不到 Menu 里的文字，那类只能截图看位置。
- **`sys.symbol.xxx` 名字存在 ≠ 字形合适** —— `tools/system-symbols.txt` 只保证编译器接受。`display` 画出来是铅笔。
- **`textItem.customBuilder` 会覆盖该槽位的其它所有字段** —— `HdsListItemCard` 里设了 customBuilder，`primaryText`/`secondaryText` 就不再生效，整个 B 区要自己画。
- **同一组件只能有一个 `bindSheet`** —— 链多个时只有第二个生效。会话页和设置页都用「一个值 + kind」绕开。
- **`ListItem`/`ListItemGroup` 只能放在 `List` 里** —— 而 `List` 不能套在外层 `Scroll` 里，否则高度不受限。首页和地址簿为此各自带 List，`Index.ets` 给它们单独的 branch，并把 scroller 注册进 `bindToScrollable`。
- **`List({ space })` 只接受数字**，不接受 `$r()` 资源。
- **改了 UI 布局后大标题不收起** —— 大标题依赖 `bindToScrollable` 知道是哪个滚动容器在动，新加的 List 没注册就会失效。
- **`devecocli skills add` 装的目录各 20MB 左右**，已在 `.gitignore`。
