# 代码结构

**这份文档记的是结构上的判断，不是视觉约定（那个在 DESIGN.md）。**

## 现状：36 个 ArkTS 文件，约 19600 行

```
pages/          页面：会话、文件传输、外壳
components/     组件：工具条、视频面、指针、设置页、地址簿、设备卡片、空状态…
platform/       与核心的边界：桥接、输入、配置、账号、剪贴板、文件选择、诊断报告…
common/         纯工具：断点、书名、状态存储（WindowInsets / Presence / AppLog / Diagnostics）…
entryability/   应用入口
```

**分层是清楚的**：页面不直接碰 N-API，全部经 `platform/`；组件不持有核心状态。

## 文件规模

| 行数 | 文件 | 判断 |
|---|---|---|
| **4746** | `pages/RemoteSessionPage.ets` | **偏大，见下** |
| 2118 | `pages/Index.ets` | 偏大（外壳 + 三个页签的装配 + 各种弹窗） |
| 1566 | `components/AddressBookTab.ets` | 偏大 |
| 1467 | `components/SettingsTab.ets` | 偏大 |
| 1286 | `components/RemoteTab.ets` | 可接受 |
| 1238 | `platform/RustDeskBridge.ets` | **正常**——它就是边界，按设计就该长 |

## 唯一值得重构的：`RemoteSessionPage.ets`

**4700 余行。** 面板（操作/键鼠/互动/屏幕/画质/分辨率/选项/密码/备注/缩放）、
手势、指针、编解码状态、键盘、事件轮询都在这一个文件里。

**建议**：把面板按"纯展示 + 回调"抽成组件，共享状态用 `@Param` / `@Event`。

**为什么没直接做**：

1. **属性面很大**——每个面板都要读页面状态（画质、显示模式、缩放、选项、编解码器…），
   并且要回调回来。抽出来会是一个几十个参数的组件，那是另一种味道。
2. **这是全项目最依赖真机的页面。** 盲改它的历史代价很高：把 `mousedown` 当成核心认的名字
   就花了三轮才查出来。

**真要做的顺序**：

1. **先抽指针那部分**（位置、位图解码、缓存，边界干净，不碰状态）
2. **再把面板分组抽成两三个组件**，参数不要逐个透传
3. **每步都要在真机上过一遍**

## 已经做过的结构处理

- **桥接三层纪律**：`check_bridge_surface.ps1` 双向校验（导出的都声明了、声明的都调用了）。
  当前 **99 = 99 = 99**，以脚本输出为准。
- **日志**：全部走 `common/AppLog.ets`——同一行同时进 hilog 和 `<filesDir>/logs/app.log`
  （512KB 轮转）；核心自己的日志在 `<home>/.local/share/logs/<app>/`，由诊断报告一并导出。
- **状态共享**：窗口安全区、在线状态、应用日志各自一个 `AppStorageV2` 单例
  （`WindowInsets` / `Presence` / `AppLog`），不再用 V1 的 `AppStorage` 键。
- **死路径清理**：`onUserActivity` 整条链、`reportInputStateOnce`、写死数字的 `SectionCard`。

## 检查项

改动结构时：

- [ ] 新的核心调用走 `platform/`，页面不直接调 N-API
- [ ] 新的桥接函数三层都要有，并跑 `check_bridge_surface.ps1`
- [ ] 组件不持有会话状态
- [ ] 抽出来的组件，参数超过十个就要重新想边界
