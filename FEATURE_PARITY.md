# 与原版的功能对照

对照基准：flutter/lib/common/widgets/toolbar.dart 的 toolbarControls()、
setting_widgets.dart 的 otherDefaultSettings()、
mobile/pages/remote_page.dart 的 _getMobileActionMenus()。

**原版有的，鸿蒙端就要有。这份表是进度，不是愿望清单。**

图例：已完成 / 部分 / 未开始 / 不适用

---

## 会话内 —— 画面与画质

| 原版 | 鸿蒙端 | 说明 |
|---|---|---|
| Good image quality | 完成 | best |
| Balanced | 完成 | balanced |
| Optimize reaction time | 完成 | low |
| Custom（质量+帧率滑块） | 完成 | custom，两个滑块 |
| **Auto（编解码器自适应）** | **完成** | 菜单里按对端实际支持的编解码器列出 |
| Show quality monitor | 完成 | update_quality_status 事件，显示 FPS/速度/延迟/编解码器/色度/码率 |
| True color (4:4:4) | 完成 | 选项已有 |

## 会话内 —— 缩放（原版三个，名称已对齐）

| 原版 | 鸿蒙端 | 说明 |
|---|---|---|
| **Scale original**（原始尺寸） | **完成** | 1:1，超出部分居中裁掉 |
| **Scale adaptive**（自适应） | **完成** | 等比缩放适应可用空间 |
| **Scale custom**（自定义缩放） | **完成** | 滑块，10%~400%，实时生效 |
| —（鸿蒙额外加的） | 完成 | 铺满屏幕（fill）：等比放大填满并裁掉溢出 |
| 全屏 | 完成 | 隐藏系统状态栏/导航栏 |
| **Resolution（分辨率）** | **完成** | 对端报 >1 个尺寸时在显示面板出现，选一个让对端重新采集 |

### 分辨率为什么重要

**对端报的原始尺寸可能远大于手机屏幕**——**2560 宽的桌面画在 360pt 的屏上，
一个点只占六分之一个像素，字根本没法读。**

**这个功能让对端按更小的尺寸重新采集**，画面形状随之改变。
**官方客户端的条件一样**：只有对端报了不止一个尺寸、且会话已建立时才出现
（`remote_page.dart` 的 `getResolutionMenu`，`resolutions.length > 1`）。
**尺寸列表来自对端的 `peer_info` 事件里带的 `resolutions`。**

---

## 会话内 —— 输入

| 原版 | 鸿蒙端 | 说明 |
|---|---|---|
| Show remote cursor | 完成 | 核心默认关闭，已主动请求；**只在鼠标模式画**，触摸模式手指就是指针 |
| Zoom cursor | 完成 | 指针放大 2 倍 |
| View Mode（只看不控） | 完成 | 开启后不再发送任何输入 |
| 触摸/拖动/双指滚动 | 完成 | |
| 软键盘 + 修饰键 + 特殊键 | 完成 | |
| **触控板模式** | **完成** | **发绝对位置**，见下 |
| Send clipboard keystrokes | 完成 | |
| Request Elevation / OS Password | 未开始 | Windows UAC 相关，**核心没有对应 FFI** |
| Switch Sides（切换左右侧） | 完成 | 操作面板里，带原生确认框 |

## 会话内 —— 选项

| 原版 | 鸿蒙端 |
|---|---|
| View Mode | 完成 |
| Show remote cursor | 完成 |
| Zoom cursor | 完成 |
| Follow remote cursor | 完成 |
| Follow remote window focus | 完成 |
| Show quality monitor | 完成 |
| Mute | 完成 |
| Disable clipboard | 完成 |
| Enable file copy and paste | 完成 |
| Lock after session end | 完成 |
| Privacy mode | 完成 |
| True color (4:4:4) | 完成 |
| Reverse mouse wheel | 完成 |
| Swap left/right mouse | 完成 |

## 会话内 —— 动作

| 原版 | 鸿蒙端 |
|---|---|
| Refresh | 完成 |
| Reset canvas | 完成（重置视图） |
| Restart remote device | 完成（带原生确认框） |
| **显示器切换（多屏编号按钮）** | **完成** |
| Take screenshot | 完成 |
| Copy Fingerprint | 完成 |
| Note | 完成 |
| Insert Lock | 完成 |
| Switch Sides | 完成（带原生确认框） |
| Show displays as individual windows | 不适用 |
| Use all my displays | 不适用 |

## 另开会话的能力

| 原版 | 鸿蒙端 | 说明 |
|---|---|---|
| Transfer file | **已实现** | 「互动 → 文件」，双栏浏览器 + 上传下载；权限走 FilePicker，不需要高等级权限 |
| Mute（音频播放） | 未开始 | **核心缺 ohos 分支**：client.rs 的 start_audio 只有 PulseAudio 与 cpal 两支，真阻塞 |
| Terminal (beta) | 未开始 | 独立会话类型 ConnType::TERMINAL，另需一套 UI |
| TCP tunneling | 未开始 | 独立会话类型 ConnType::PORT_FORWARD |
| View camera | 不适用 | |
| 文件传输「受证书限制」的旧判断 | — | **错的**：查错位置了，APL normal 足够，已实现 |

## 只有对端是安卓时才有的

Back / Home / Apps / Volume up / Volume down / Power。未开始（对端是 Windows 时用不上）。

---

## 本移植多做的（原版没有）

- **铺满屏幕（fill）**：原版只有 original/adaptive/custom。手机竖屏看横屏桌面时它比 adaptive 更有用（没有黑边）。
- **自动淡出的工具条**：原版工具条常驻。手机屏幕小，4 秒无操作淡出，触摸即回来。
- **远端光标的可见下限**：桌面对手机缩放约 1/6，32px 的指针只剩 5px，看不到。设了 **7vp** 的下限。

---

## 触控板模式为什么发绝对位置

**原版和这个移植最初都发 `move_relative`（相对增量），那是错的。**

相对增量只有在"每一个都送达、且没有一个被截断"时才正确。
**对端在它自己的屏幕边缘会停下，而客户端的累加不会**——
从那一刻起两边就差了被丢掉的那部分，**而且是永久的**，表现为"越动越偏"。

**改发绝对位置**（不带 `type`，核心的掩码就是 0 = `MOUSE_TYPE_MOVE`），
对端被**告知**指针在哪而不是被**推**过去，没有任何东西可以累加。

---

## 还没做的（全部在这里，没有别的了）

| 项 | 状态 | 为什么没做 |
|---|---|---|
| Request Elevation / OS Password | 未做 | **核心没有对应 FFI**（`session_request_elevation` / `session_enter_os_password` 都不存在），且是 Windows UAC 专用 |
| Block user input | 未做 | **核心没有对应 FFI**，且仅 Windows 对端、还取决于对端上报的权限 |
| 对端是安卓时的 Back/Home/Apps/音量/电源 | 未做 | 对端是 Windows 时用不上 |
| **被控端（本机可被他人控制）** | **本期不做，界面已移除** | 见下方说明 |
| 音频 | 未做 | 核心缺 ohos 分支（真阻塞） |
| 终端 / TCP 隧道 / 摄像头 | 未做 | 独立会话类型 + 独立 UI |
| 文件传输 | **界面与逻辑齐备，待真机复验** | 双栏浏览、上传/下载、重命名、删除、新建目录、同名冲突确认、系统文件选择器。见 DEVICE_TESTS.md |
| **缩放后拖动画面（平移）** | 未做 | **核心渲染器没有偏移量**，见下 |

### 本轮已对齐的功能（此前未记录）

| 项 | 状态 |
|---|---|
| 两步验证 / 邮箱验证码登录 | 已实现。服务端要求二次验证时切到验证码输入态 |
| 默认画质 | 设置页可设，写 `UserDefaultConfig`，新会话生效 |
| 剪贴板同步 / 结束后锁定远端 | 设置页开关，写 `UserDefaultConfig` |
| 直连 / 中继显示 | 会话状态行显示 `connection_ready` 带来的传输方式 |
| 键盘：Win 键、Ctrl+Alt+Del | 修饰键行含 Win；快捷键栏含 Ctrl+Alt+Del（走 core 专用调用） |
| 手势说明 | 会话动作面板可随时重看 |
| 设备：在线状态、移除、忘记密码 | 最近列表与地址簿同一套 |

### 被控端为什么不做（以及界面为什么删了）

官方客户端同时是"控制端"和"被控端"：它可以把本机共享出去，别人用 ID + 密码连进来。本移植**只做控制端**。

之前界面里还留着被控端的壳子——首页一张「本机共享与受控」卡片（本机 ID、一次性密码、分享二维码）、
设置页一行"本机 ID"。这些不是"预留"，是**误导**：本机既不会启动被控服务，也不会响应别人的连接，
用户照着那张卡片把 ID 报给别人，对方一定连不上。所以这一轮把界面删掉了，而不是留着占位。

要真正做被控端，需要的东西不止 UI：屏幕采集（`libs/scrap` 的 ohos 分支已完成，但那是被控侧的编码路径）、
输入注入（`libs/enigo` 的 ohos 分支）、被控侧会话管理、权限与安全（#7、#5）。属于独立工程，不在本期范围。

### 平移画面为什么没做

**能平移，前提是"画面是自己画的"**：官方 Flutter 客户端就是这样——它在本地画布上做变换
（`Transform` 平移图像），位置**根本不走网络**。

**这个移植这条路径不存在**：视频由核心直接画进 XComponent，
核心只有 `set_display_mode` 和 `set_display_scale`，
**没有任何偏移量接口**（`native/src/lib.rs` 与 `core/src/flutter_ffi.rs` 都查过）。

**要做就得选一条**：

1. **给核心渲染器加偏移**（改核心的渲染路径）；
2. **自己写渲染器**，但那就放弃了核心渲染的低延迟与硬解。

**两条都是大改动，而且都必须在真机上验证**，所以**没做，也不假装做了**。
当前表现：缩放后两指拖动**没有任何效果**——这是已知缺口，不是 bug。

**会话内的功能到此为止。** 剩下这三条小的都**卡在核心没有 FFI**上——
要么在上游加三个桥接函数（每个都是几行），要么就不做；
它们的共同点是**只对 Windows 对端有意义**，而这个移植目前只连过 Windows。

---

## 怎么判定"做完了"

对照上表逐条点一遍即可，**入口都在会话菜单里**（工具条右侧的图标按钮）。
具体测法见 `DEVICE_TESTS.md`。

