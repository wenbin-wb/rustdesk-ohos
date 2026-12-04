# 交接文档（新会话从这里读起）

> 本文件为跨会话交接用。`PLAN.md` 是完整计划与历史，本文件只讲**当前状态**和**下一步**。

## 一句话现状

RustDesk 鸿蒙端（HarmonyOS API 26，ArkTS + Rust 核心）**视频已上屏，会话内功能与原版对齐**。

- **画面**：真机确认能看到远端 Windows 桌面（用户本人确认），等比缩放、跟随显示器切换
- **会话内功能**：操作栏（原生 Menu + SymbolGlyph）、画质、缩放四模式、光标、触控板模式、
  多显示器、键盘、刷新/截图/锁屏/留言/重启等 —— 逐条对照见 `FEATURE_PARITY.md`
- **剩下的**：音频（核心缺 ohos 分支，真阻塞）、以及三条不阻塞的小项 —— 见
  `AUDIO_AND_FILE_TRANSFER.md`
- **文件传输界面已存在**：`entry/src/main/ets/pages/FileTransferPage.ets`，双栏浏览器、上传/下载、
  重命名/删除/新建目录都在，从会话动作面板进入。此前这份文档写的是"缺界面"，那是它还没有的时候
  留下的结论，会误导后来者从头再做一遍。

**开发规范见 `DEV_STANDARD.md`，动手前先读。**

---

## 🔧 本轮：远程会话体验优化（只过了编译与单元测试，**未上真机**）

用户反馈「远程功能体验起来非常差劲」。查下来是两类互不相干的问题，都改了：

### 1. 视频链路：每帧的 CPU 从「几千万次运算 + 30MB 拷贝」降到「只算屏幕上的像素」

| 环节 | 之前 | 现在 |
|---|---|---|
| NV12→RGBA | 解码线程按**画面全分辨率**标量转换 | 移到渲染线程，**只转屏幕上真正显示的像素**，并按覆盖块做**区域平均**（不是最近邻，避免字被抽行抽列） |
| 帧交接 | `ohos_get_rgba` 每帧 `clone()` 14.7MB（1440p），**且持读锁** | `mem::take` 借出 + `ohos_recycle_rgba` 还回，**零拷贝** |
| 上屏 | 先改 buffer geometry 成画面尺寸→合成器缩放；或用 CPU 最近邻重采样 + 每帧清零 10MB 黑边 | **不再改 geometry**（buffer 保持组件尺寸），转换与缩放合成一遍写进 surface；只清黑边 |

实测（本机 x86，`blit.rs` 自带基准，2560×1440 → 手机竖屏 1276×2848）：
旧路径转换单项 **33–46 ms/帧**；新路径整体 **12–13 ms（单线程）/ 7 ms（多线程）**。
`blit.rs` 有 10 个宿主单元测试（含 1/2/3/4 线程与参考实现逐字节比对）。

顺带：解码热路径每帧两条落盘日志（info+debug，release 日志过滤器默认 debug、写模式 Direct）
改成每 120 帧一条；每帧的 `set_size` 改成只在尺寸变化时写。

### 2. 交互：缩放之后「点哪都不准」，以及几处状态链路

| 问题 | 真因 | 修法 |
|---|---|---|
| 捏合/填充/1:1 之后触摸全偏 | ArkTS 的坐标映射**永远按 FIT 算**，渲染器却按当前模式缩放 | 映射、光标叠加层、捏合基准统一走 `RemoteInput.desktopRect/desktopScale`，与 `surface.rs` 的 `display_scale` 一一对应 |
| 第一次捏合直接跳到 100%（手机上=6 倍） | 捏合基准用的是 `customScale`（默认 100%）而不是**当前屏幕上的比例** | 基准改为 `currentScalePercent()` |
| 拖「自定义缩放」滑块没反应 | 滑块只改比例、没切模式；从显示面板进这个 sheet 时模式还是 FIT | 滑块拖动即切 `DISPLAY_CUSTOM` |
| 对端要密码时**整场会话静默卡死** | `openPasswordPrompt` 只置 `passwordPromptOpen`，而 sheet 由 `activeSheet` 驱动，`'password'` 分支不可达 | 置 `activeSheet = 'password'` |
| 鼠标模式远端光标一秒只动 5 次 | 指针位置和「读设置」挤在同一个 200ms 轮询里 | 拆成两个定时器：事件 20ms（一次 napi）、设置 200ms（十次 napi） |
| 拖动时每个触摸事件都查一次对端尺寸 | `input.displaySize()` 每事件一次同步 napi | 一次手势只查一次，Down 时刷新 |

**接口变化**：删掉了 `sessionTakeRgba` / `sessionReleaseRgba`（全仓库无调用者，且帧已不再是
RGBA，留着就是骗人的 API）。三层导出数 109 → **107**（本轮再降到 **97**：删掉 19 个无调用者的导出，又新增了 9 个
UserDefault/忘记密码等实际需要的），`build_bridge.ps1` 的一致性检查仍然通过。

**真机待验见 `DEVICE_TESTS.md` 的「六、本轮远程体验优化」。**

### 第二轮（用户实测反馈后的四项）

| 反馈 | 真因 | 改法 |
|---|---|---|
| **光标"割裂"，不像原生光标** | 画的是**手搓的白底黑边箭头**——`Image(PixelMap)` 在真机上画不出来，上一轮就改用路径硬画；且只在鼠标模式画、位置/大小不跟画面缩放 | 改 `Canvas.drawImage(PixelMap)`（参考客户端也是画在 canvas 上），创建 PixelMap 时显式给 `srcPixelFormat`/`alphaType`；位置不再走 `@State`（每 move 重建整页），改由 `CursorFeed` 直接推给画布重绘；两种模式都画；大小严格跟画面比例 |
| **触控模式滑动 = 按住左键拖** | 单指移动超过 8vp 就 `down(left)`——这是照搬原版的行为，但手机上想滑动滚页面时全都在拖东西 | 单指滑动 = **滚动**（40vp/格）；**长按 ≥500ms 后拖动** = 左键拖拽（从落点开始）；双指仍可滚动 |
| **捏合太卡，逻辑有问题** | 每个 `onActionUpdate` 写 2 个 `@State` + 2 次 napi + 一次 `setDisplayMode`，**每次手势事件都重建整页**（2700 行），渲染器也被要求按新比例重画 | 手势中**不碰 state**：比例只进普通字段，按 **16ms** 节流推给渲染器；`setDisplayMode` 只在模式真正变化时发；松手时 `commitZoom` 写一次 state（映射/光标/面板用） |
| **整体还有哪些能优化** | — | 单指/双指移动都不再重建页面（`CursorFeed`）；工具条 4s 淡出后**点画面即可唤回**（文档一直这么写，代码里丢了）；删掉重复计一次的双指 `PanGesture`；删掉没人读的 `peerGetSessionsCount` 每轮调用；编解码器列表只问一次（空答案不再每 200ms 重问） |

**回归重点**：43（光标形状是否随上下文变）、47/48（滑动与拖动的分界）、50/51（捏合顺不顺、点得准不准）。

### 第三轮（"工具栏一碰就显示，妨碍操作" + 继续收尾）

| 反馈 / 项目 | 改法 |
|---|---|
| **工具栏一碰就弹，妨碍操作** | **取消"触摸画面唤出工具栏"**（上一轮加的，方向错了）。唤回只保留右上角悬浮钮：现在**固定不动**（不再随工具栏显隐上下跳）、**44vp 可点区**、默认位置从"右下角"移到**右上角**（避开拇指拖动区和系统手势条） |
| 工具栏"啪"一下出现 | 恢复 `animateTo` 过渡（180ms 进 / 260ms 出）；当时撤掉是因为它被挂在触摸路径上，现在不在那条路径上了 |
| 满屏时被系统栏压住 | 工具栏与悬浮钮读 `statusBarInsetPx` / `navIndicatorInsetPx`（Ability 已发布），**仅在满屏窗口**下自己避让 |
| 断线没有确认 | 工具栏电源键改成 `AlertDialog` 二次确认（新增 `session_disconnect_confirm` 中英文字符串） |
| 返回手势直接退出 App | `Index` 增加 `onBackPress`：会话/文件中 → 先退会话，不再连 App 一起关掉 |
| 三指手势污染下一次点击 | 三指分支补 `TouchType.Cancel` 复位（原来取消后 `threeFingersHeld` 残留，下一次单指点击被当成三指轻按，点击被吞还弹键盘） |
| 光标每移动一次就整屏重绘 | `RemoteCursor` 改成**脏矩形重绘**：只清上一次指针所占的框（原来是 `clearRect` 整个覆盖层，手机上百万像素 × 每秒上百次） |
| 事件队列被每帧的 `rgba:` 塞满 | 核心侧**每个显示只播报一次**"画面到了"（原来每帧一条，30 条/秒的重复消息还会把真正的消息挤出有界队列） |
| 会话中屏幕会自己熄灭 | 会话页 `setWindowKeepScreenOn(true)`，离开时还原（`window.Window`，API 9+） |
| 渲染线程每 4ms 一次无谓的锁 | `ohos_current_display` 从"每轮轮询"改成**每 200ms 一次**；线程数只读一次（`OnceLock`） |

### 真机验证（2026-12-01，LMR-AL10 / 4YN0225529016147，对端 Windows 2560×1440）

| 项 | 结论 | 证据 |
|---|---|---|
| **光标是原生样式** | ✅ **通过** | 截图放大后是对端 Windows 的原生箭头（带阴影）；移到窗口边缘时**变成双向缩放箭头**——形状随上下文变化，说明用的是对端位图而不是回退箭头 |
| **光标位置准确** | ✅ 通过 | 点击屏幕 (1400,700) 后，箭头**尖**落在 (1403,697) |
| **CursorFeed 时序 bug（本轮真因）** | ✅ 已修 | 核心日志显示位图一直在到达：`cursor <id> 32x32 opaque 285/144/117/88`；但覆盖层组件挂载晚于 `cursor_data`，`CursorFeed` 在没有接收方时**丢弃**了位图，而位图整个会话只发一次 → 之前一直画回退箭头。现改为 `CursorFeed` 缓存最近一次形状/位置，`attach()` 时**重放**；并用 token 防止"新组件先注册、旧组件后销毁"把新注册清掉 |
| **画面不丢帧** | ✅ 通过 | 解码计数与绘制计数一致：`picture 9960` / `video draw: frame 9960`；核心在 24↔30fps 之间自适应（`Set fps to 24/29/30`） |
| **工具栏不被触摸唤出** | ✅ 通过 | 隐藏后连续点击/滑动画面多次，工具栏保持隐藏 |
| **悬浮钮（右上角）可点** | ✅ 通过 | 点击后图标在 ⌃/⌄ 之间切换，工具栏随之显隐；响应在一次截图间隔（约 100ms）内 |
| **单指滑动 = 滚动** | ✅ 通过（并修了一个方向反了的问题） | 看门狗式验证：向上滑（手指上移）→ 页面内容往下走（露出后半段/页脚）；向下滑 → 回到顶部。**滑动方向原本是反的**：`accumulateScroll` 把"手指位移"直接当滚轮量，而核心的滚轮正值是"内容下移"，两者方向相反，真机上表现为"手指上滑反而看到更前面的内容"。已在 `accumulateScroll` 里翻转符号并注释原因；灵敏度同时从 40vp/格调到 20vp/格（原来一次全屏滑动只滚 4 格，几乎没感觉） |
| **长按 = 右键** | ✅ 通过 | `uitest longClick` 后对端浏览器弹出右键菜单（返回/刷新/另存为/打印…），光标为原生箭头 |
| 捏合手势 | ⏳ 未验证 | `uitest` 无法注入双指；需要人工试 |

### 第二轮真机反馈（2026-12-01 下午，用户报告四条）

| 反馈 | 根因（代码层面） | 改法 |
|---|---|---|
| **缩放后触摸和鼠标都失灵** | 捏合会"抢走"触摸流，最后一根手指抬起时 `onTouch` 收不到 `Up`：于是 `scrolled` / `suppressGesture` / `dragging` 等半截状态**永久留在 true**。`scrolled` 留着 → 之后每次单指滑动都变成滚动、点击一律被吞；`suppressGesture` 留着 → 之后每个手势都被静默丢弃 | 新增 `resetGestureState()`：**新的一根手指落下（fingersDown ≤ 1 的 Down）就把手势状态清零**，并补发左键释放（否则对端一直按着左键）。新手指落下是"上一个手势确实结束了"的唯一证据 |
| **鼠标模式两个光标** | 光标位置有**两个来源在打架**：手势自己推的（跟手）+ 对端回报的（慢一个来回）。两者都写同一个叠加层，于是箭头在两个位置之间跳——看起来就是两个光标 | 手势期间以手势为准：`onPointerMoved` 记录 `lastLocalPointerAtMs`，对端回报在 **350ms 内不移动叠加层**（仍记录为下次起点）。同时把 `cursorX/Y/cursorKnown` 从 `@State` 改成普通字段（对端每次移动都重建整页的元凶） |
| **鼠标模式每次滑动触发一次点击** | `handleTrackpad` 的 Up 分支只看"有没有按住/长按"，**没看手指是否移动过**；滑动既不是拖也不长按，于是落进 else 分支 → 每次滑动结束都补一次左键点击 | Up 分支加 `else if (this.movedFar)`：手指移动过就是"推指针"，不点击 |
| **触摸模式不应该显示光标** | 上一轮为了"两种模式都能看到光标"去掉了模式判断 | `RemoteCursor` 新增 `visible` 属性，页面传 `this.trackpad`；触摸模式下叠加层只擦不画 |
| 会话刚开始时没有光标 | 对端只在指针**移动**时回报位置；桌面静止时 `placed` 一直是 false，位图到了也没东西可画 | `applyCursor` 里补种子位置（桌面中心），对端第一个真实位置覆盖它 |
| **捏合仍然卡** | 每次 scale 变化都要 CPU 全帧重算（2560×1440 → 整屏），一秒几十次根本跟不上 | 手势期间**完全不碰渲染器**：用 `.scale()` 让合成器拉伸画面（GPU，免费），松手时一次性按最终比例重绘。⚠️ **未验证**：`.scale()` 是否作用于 XComponent 的 surface 需真机确认；若不生效，表现为"捏合时画面不动、松手后跳到最终比例"（结果仍正确） |

---

## ✅ 视频：从黑屏到上屏，走过的路（全部真机实测）

解码器**不是**"没有后端"——ohos 上 `OMX.hisi.video.decoder.avc/hevc` 硬件解码可用。
早先的黑屏是一串各自独立的问题，逐个真机定位：

| 现象 | 真因 |
|---|---|
| `QueryInputBuffer failed (rc=2)` | 同步 buffer 模式**默认关闭**，必须 `OH_MD_KEY_ENABLE_SYNC_MODE=1` |
| `AV_ERR_STREAM_CHANGED` 后解码器被销毁 | 它是**成功**（解码器读懂了流），要读新尺寸后**继续** |
| 开头若干帧"失败" | 预热窗口，`STARTUP_FRAMES` 内无图不算失败 |
| `display_rgbas is empty` | `is_sent` 为假时把 `valid` 重置了，ohos 要跳过这次重置 |
| `buffer has no mapped address` | `RequestBuffer` 不建立映射，要用 `LockBuffer`（+ `mmap` 兜底） |
| 画面冻结在第一帧 | 读用了新索引、**释放**还用 0 —— 统一成 `ohos_display_key` |
| 发出去空帧后全部丢弃 | `STARTUP_FRAMES` 让空帧入队并置 `valid=true` —— 加了空帧守卫 |
| **约 3 fps** | 拿到图后**继续空等完 300ms 预算**，每帧浪费 ~280ms |
| 画面被压成竖屏 | 用了"填满"而不是"等比适应" |
| 触摸"没反应" | 输入一直是好的；是**画面拉伸导致瞄不准 + 看不到远端光标** |

---

## ✅ 已验证可用（真机实测）

| 能力 | 证据 |
|---|---|
| 交叉编译 + N-API 桥接 | `.so` 16.2MB，4 个 NEEDED，1820 符号可解析 |
| **设备 ID 稳定** | `193 043 126 0` 冷启动不变 |
| **直连对端** | 真实会话建立，收到对端质量状态 `delay:40 / bitrate:2010` |
| **视频 surface 挂载** | `render_service: RSSurfaceRenderNodeDrawable::OnDraw name=rustdesk_surfaceSurface` |
| **账号登录 → 核心** | 地址簿 `3 books, 22 peers`，冷启动自动刷新 |
| **地址簿 UI** | 真实别名/平台图标/在线状态点（服务器数据，有在线有离线）|
| **标签** | 7 个标签全部可见，色点与账号色值逐一比对一致（`三墩 #0500FF` 对 `#0400FF` 等）|
| **筛选** | `bindSheet` 半模态；选「项目现场」→ 角标 0→1、列表 22→13 |
| **输入（触摸→鼠标）** | 代码完成、编译通过，**未真机试用** |
| **剪贴板双向** | 代码完成、编译通过，**未真机试用** |
| **会话页工具条** | `HdsActionBar` 真机截图取色：品牌色圆钮 + 电源图标（纯填充路径）|
| **子页签** | `ChipGroup` 真机截图取色：选中 `#317AF7` / 未选中 `#303030` |
| **设备 ID 二维码** | 真机截图：`QRCode` 有明暗模块、白边完整（`bindSheet` 半模态）|
| **无障碍分组** | `dumpLayout` 实测：`Column '本机设备 ID, 193 043 126 0'`（分组后合成为一条）|
| **标题栏** | `ComposeTitleBar` 真机 `dumpLayout`：48.5vp 行高，左侧应用图标钮 + 主/副标题 + 右侧 symbol 动作 |
| **会话转场** | 连拍实测：2400ms 探针下 10 帧均值单调爬升 0.5→4.6，退出后 shell 完整复原 |

---

## 视频解码器：**已上屏**（真机确认）

`core/libs/scrap/src/common/ohos.rs` 驱动 NDK 的 `OH_VideoDecoder_*`。
设计与全部 API 证据见 `OHOS_DECODER_DESIGN.md`。

**真机实测**：解码出 2560x1440 NV12（5529600 字节/帧），H.264 与 H.265 都可；
能力查询 H264 → `OMX.hisi.video.decoder.avc`、H265 → `OMX.hisi.video.decoder.hevc`
（硬件 + 软件）；**AV1 / VP9 / VP8 本设备不支持**，协商不再声明它们。

渲染走 `native/src/surface.rs`：解码帧直接写进 XComponent 的 surface buffer
（CPU 直写，官方 NativeWindow 指南的示例路径就是 XComponent 表面）。

**该模块的设计原则：每个非显然的决定都要在注释里留下依据**——头文件契约、真机日志、
或同仓库其它实现。这个模块的注释密度是刻意为之，**改动前先读注释**。

---

## 🔴 历史记录：无视频画面（已解决，保留供追溯）

**根因已精确定位**（核心日志，非推测）：

```
ERROR [src/client.rs:3887] handle video frame error, unsupported video frame type!
```

`core/libs/scrap/src/common/codec.rs` 的 `Decoder::new` 在 ohos 上**没有可用后端**：

| 后端 | ohos 可用性 |
|---|---|
| VP8/VP9/AV1 软解 | ❌ 被 `not(target_env="ohos")` 排除（未链接 vpx/aom）|
| `hwcodec` | ❌ **源码只有 `android.rs`/`ffmpeg.rs`，零处 ohos** |
| `mediacodec` | ❌ Android 专属（依赖 ndk crate）|
| `vram` | ❌ 依赖 hwcodec |

**可行路径（NDK 中已确认存在）**：
```
<sysroot>/usr/include/multimedia/player_framework/native_avcodec_videodecoder.h  (OH_VideoDecoder_*)
libnative_media_vdec.so
native_avcodec_base.h  (MIME/格式)
```
参照 `hwcodec/android.rs` 新增 ohos 后端，解码输出**接到已就绪且已验证的 surface 链路**
（`native/src/surface.rs` 的 `OH_NativeWindow_*` 写入已确认工作）。

⚠️ 这是**一整个子系统**，不是小修补。完成后黑屏即解除。

---

## 下一步建议顺序

1. ~~**文件传输界面**~~ —— 已完成，见上一节。留在列表里是因为下面几项当年排在它后面，编号不再改。
2. **音频** —— 核心缺 ohos 分支，需要 `OH_AudioRenderer` 输出路径，必须真机验证
3. **真机复测** —— 本轮所有改动只过了编译（设备在大部分时间不可用），按 `FEATURE_PARITY.md` 逐条试
3. **UI 收尾（P3b 剩余）** —— 已完成与剩余：
   - ✅ 会话页工具条 → `HdsActionBar`（坑 22 / 23）
   - ✅ `RemoteTab` 子页签 → `ChipGroup`
   - ✅ `QRCode` 分享设备 ID（`bindSheet` 半模态）
   - ✅ 硬编码字号/颜色令牌化（`RemoteTab` / `RemoteSessionPage`；新增
     `font_body_small` / `font_body_large` / `font_display` / `bg_video`）
   - ✅ 无障碍第一批：内容分组、装饰节点 `accessibilityLevel('no')`、图标按钮命名
   - ⬜ **对话框** → `CustomContentDialog` / `TipsDialog`。三个对话框仍是 `@CustomDialog`
     手搓；`CustomContentDialog` 自身也是 `@CustomDialog`，可复用现有
     `CustomDialogController`，但 `Index.ets` 里的 `customStyle: true` 必须去掉。
   - ⬜ **文件传输 —— 是「没建 UI」，不是「没接口」**（此前写错了，已更正）：
     桥接**已完整暴露**这套 API，且三个层次都通（`native/src/lib.rs` → `index.d.ts` →
     `RustDeskBridge.ets`）：`sessionAddFileTransfer` / `sessionSendFiles` /
     `sessionReadRemoteDir` / `sessionReadLocalDirSync` / `sessionCreateDir` /
     `sessionRemoveFile` / `sessionRemoveDirAll` / `sessionRenameFile` /
     `sessionSetConfirmOverrideFile`。**但 ArkTS 侧零调用点** —— 从来没写过文件浏览器界面。
     `Index.ets` 的 `onTransferFile` 只是个空函数，按钮点了没反应，所以按钮已移除，
     等界面一起回来。`Progress` 进度条同理，随该功能一起做。
   - ⬜ `AddressBookTab` 仍有多处**硬编码中文字面量**（`'筛选'` / `'地址簿'` / `'标签'` /
     `'重置'` / `'查看 N 个设备'` / `'重命名'` / `'备注'`…），`AccountService` 的
     `message` 文案同理。**PLAN.md 的「i18n 资源化 ✅」与实际不符**：英文限定词下仍是中文。
   - ⬜ `AlphabetIndexer`（大地址簿索引）、`Select`（画质下拉）等尚未接。

---

## 动效现状

参考 [transitions-collection](https://gitcode.com/HarmonyOS_Samples/transitions-collection)（官方转场动效合集）。

- ✅ **会话进出转场**：`TransitionEffect.asymmetric` —— 进入是 opacitiy 0→1 + scale 0.92→1、
  `curves.springMotion(0.38, 0.86)`；退出更快更浅（200ms，`Curve.FastOutSlowIn`）。
  状态切换必须包在 `animateTo` 里，否则 `.transition()` 根本不触发。
- ✅ **会话状态行入场**：opacity + translateY 8 → 0，**只在首次出现时**（200ms 轮询，
  每次都动画会一秒重启五次）。
- ✅ 半模态（`bindSheet`）、`ChipGroup` 选中态、对话框出入 —— **组件自带**，无需手写。
- ⬜ **一镜到底 / 共享元素（`geometryTransition`）没做，是刻意的**：列表卡片 → 会话页这条
  最符合示例的路径，**目的地里装着 XComponent surface**，共享元素缩放会把 surface 一起缩放，
  而 surface 恰恰是视频链路（下一项任务）的落点。**在解码器之前动它，风险大于收益**。
  解码器落地、画面能出来之后再做，并且要先确认 surface 在缩放中不重排。
- ⬜ 列表项入场、点击回弹（press feedback）未做：`AddressBookTab` 列表会随 `peersRevision`
  反复重载，带动画会**每次刷新都重播一遍**，需要先区分「首次载入」与「刷新」。

## 🧨 必须知道的坑（都是踩过的）

### 编译/链接
1. **`#[cfg(target_os=...)]` 在 `build.rs` 里测的是 HOST**，不是目标。用 `CARGO_CFG_TARGET_ENV`。此坑已**四次**到达设备（libsodium 架构错、libssl 未打包、`OH_NativeWindow_*` 未链接）。
2. **ohos 的 `target_os` 是 `linux`**，只有 `target_env = "ohos"` 能区分。移动端 cfg 一律写 `any(target_os="android", target_os="ios", target_env="ohos")`。
3. `cdylib` **允许未定义符号** ⇒ 构建成功、安装成功，只在 `dlopen` 失败。`build_bridge.ps1` 的依赖检查会抓它（已实测抓到过）。

### 核心契约
4. **核心用 `skip_serializing_if = "String::is_empty"` 序列化地址簿** ⇒ 空字段是**"不存在"而非空串**。接口声明必须全 optional 并 `?? ''` 取默认，否则读 `.length` 抛异常。
5. **`/api/ab/peers` 是扁平结构**（`alias`/`hostname`/`platform`/`password` 都在顶层）。`info` 嵌套属于**另一个端点**（rendezvous sysinfo）—— 混用会得到"有 ID 但全空白"的列表。
6. **地址簿列表接口用 query string**（`ab=<guid>&current=&pageSize=`）返回 `{total, data}` 并**分页**；不是 JSON body。
7. **个人地址簿必须叫 `"My address book"`**（核心与 UI 用此确切字符串识别）。
8. **`push_ui_event` 对 `Rgba` 必须返回 `true`** —— 答 false 会让核心**清掉刚解码的帧**。
9. 核心的 `mainLoadFavPeers`/`mainLoadRecentPeers` **返回值为空**，结果推到 Flutter 全局事件流（鸿蒙无此通道）。改读 `mainGetFav` / `mainLoadRecentPeersForAb`。

### 诊断
10. **核心日志不进 hilog**（那是 Android 分支），写文件：
    `<filesDir>/.local/share/logs/RustDesk/flutter_ffi/rs_rCURRENT.log`
    **`hdc file recv` 可直接读** —— Rust 侧一切问题都靠它。
11. `JSON.stringify(Error)` 是 `{}`（message 不可枚举）—— 日志要用 `e.message`，否则真 bug 被记成"什么都没有"。

### ArkTS
12. **禁止**：静态方法内 `this`、索引类型、按下标访问属性、嵌套未声明对象字面量、`any`/`unknown`。
13. **`List({ space })` 只作用于直接子项** —— 元素包在 `ListItemGroup` 里则**完全失效**。间距要设在 `ListItemGroup` 的 `space` 上。（这就是"列表全挤在一起"的真因）
14. **`ChipGroup` 不能上色**：其 `LabelOptions` 只有 `text`，图标只有 `src`/`size`。带色标签需用 `Circle`+`Text`+`Checkbox` 组合。
15. **`bindSheet` 自带右上角关闭按钮** —— 那里不能再放东西（会重叠）。
16. **悬浮栏要求内容穿透**：底部留白要用 `List.contentEndOffset`，**不是**外层 padding，否则玻璃材质背后是空的、看起来是实心灰块。
17. `@Builder` **只能有一个根节点**。

### 测试手法
18. **`uitest inputText` 是追加而非替换**，且对话框会随键盘上移 —— **每次点击前重新 dump 取坐标**，否则会点空、或把文本拼成一串。
19. `uitest uiInput keyEvent 2050` = 退格，可用于清空输入框。
20. `dumpLayout` 会把**遮挡层下方的节点也导出** —— 判断可见性要靠**截图取色**，不能只信 dump。
21. **`dumpLayout` 无 `-b <bundle>` 时会把系统浮层也混进来**。
22. **坐标要按节点全量子树来取，别按你以为的范围**：本轮会话页那颗按钮实际在
    `x 1173..1276`，取色只扫到 1180 就漏掉，一度误判成「按钮没渲染」——节点在树里、
    布局也对，只是没扫到。先 dump 出该区域**所有**节点（含无文字节点），再定扫描范围。

### HDS 组件与核心数据（本轮新增，均真机实测）

23. **`HdsActionBar` 的 `primaryButtonBuilder` 会把面板撑坏**：这个槽要求同时给
    `primaryButtonBuilderWidth`（不给则背板宽度算错），给了之后实测**面板 182vp、主区 +
    按钮合计 331vp** —— 按钮被画到面板之外、贴到屏幕最右（`x 1173..1276`）且完全不可见。
    改用 `primaryButton`（官方本来就是给按钮的槽）后，bar 收缩到 67vp、55vp 圆钮居中，正常。
    状态文字因此从 bar 里移出，放在 bar 上方的卡片里。
24. **`HdsActionBar` 的 primary 按钮默认是品牌色圆钮**（实测 `#317AF7`）；`iconFillColor`
    对 **`fill` 生效、对 `stroke="currentColor"` 不可靠** —— 图标必须写成**纯填充路径**
    （本轮用 `fill-rule="evenodd"` 画圆环 + 一个 `rect` 当竖条），描边图标会渲染成
    不可预期的形状。
25. **`DevicesTab.ets` 是死代码**：全仓库只有它自己声明，没有任何引用；「设备」页实际由
    `AddressBookTab` 承担。要么删掉，要么补齐它的用途。
26. **核心的事件队列不是「给用户看的话」，而是全部事件**：同一条 `pollUiEvents` 里既有
    `{"name":"msgbox","type":"error","text":"ID does not exist"}`，也有
    `{"name":"update_quality_status","fps":"{}","delay":"98","codec_format":""}`。
    原样显示就会把大括号和字段名印在界面上；**而且「没有 `text` 字段就当错误」会把一条
    常规的画质上报渲染成红色故障**。判据是 `name === 'msgbox'`，其余一律不进状态行。
    `UiStatus`（`{"status_num":N}`）是另一条链路。
27. **`ComposeTitleBarMenuItem` 不是运行时导出**：SDK 里有类声明，但 `import` 后 `new` 它
    编译通过、**首次渲染即抛 SyntaxError**（`does not provide an export name`）。标题栏是页面
    第一个组件 ⇒ **启动即崩**，且构建期完全看不出来，只在 faultlog 里。写法：用**带类型标注的
    对象字面量**，不要 `new`。
28. **HDS 组件的 `@Param` 传 `LengthMetrics`/`ColorMetrics` 要显式构造**：
    `new SymbolGlyphModifier($r('sys.symbol.gearshape'))`、`LengthMetrics.vp(n)`。
    `sys.symbol.gearshape` 已实测可用；`$r('sys.symbol.key')` 项目里也在用。

### 测试手法（补充）

29. **设备当前是深色模式** —— 实测页面底 `#000000`、卡片 `#262626`、品牌色 `#317AF7`
    （浅色品牌色是 `#0A59F7`）。**所有靠取色做的验证都是深色态**，浅色态一次都没看过。
    报告颜色时必须说明是哪一套令牌。
30. **验证动效要看「一帧一帧的中间态」，不能只看首尾**：`snapshot_display` 走一次 hdc
    往返就要 ~240ms，比动效本身还慢。正确做法是**把连拍放进同一条 `hdc shell`**：
    `hdc shell "uitest uiInput click X Y; snapshot_display -f a.jpeg; snapshot_display -f b.jpeg; ..."`
    实测 2400ms 的转场能拍到 10 帧、均值单调爬升（0.5→4.6）。要确认「动效真的在跑」，
    可临时把时长调到 2s 以上再拍，确认机制后改回真实值。

### 标题栏与沉浸光感（本轮新增，均真机实测）

31. **大标题必须用 `HdsNavigation`，`ComposeTitleBar` 是静态的**：`ComposeTitleBar` 只是
    「标题 + 副标题 + 菜单」的静态栏，**没有大标题、不会随滚动收缩**。会收缩的是
    `HdsNavigation` 自带的 `TitleBar`（`titleMode(HdsNavigationTitleMode.FULL)`
    + `bindToScrollable([scroller])`）。实测大标题字形高 **123px（约 31vp）**，
    而 `ComposeTitleBar` 整行只有 48.5vp。
32. **⚠️ `HdsNavigation` 的标题栏默认浮在内容之上，会压住第一屏内容**：
    实测标题栏与内容 **y 起点同为 133**，大标题直接盖在第一张卡片上（用户已确认肉眼可见）。
    解法是 `titleBar({ enableComponentSafeArea: true })` —— 加上之后内容起点变为
    **616**，正好是标题栏的底边。这个坑构建期完全看不出来，只能靠 dumpLayout 比对 y 值。
33. **沉浸光感 ≠ `systemBarStyle`，也 ≠ `setWindowSystemBarProperties`**。它是 API 26 的
    **沉浸式系统材质**：全局开关写在 `module.json5` 的 entry 模块
    `metadata: [{ "name": "ohos.arkui.UIMaterial.state", "value": "enable" }]`，
    组件侧用 `TitleBarStyleOptions.systemMaterialEffect`（HDS）或
    `.systemMaterial(new uiMaterial.ImmersiveMaterial(...))`（ArkUI）。
    **渲染范围很窄**：只有 Navigation/NavDestination 标题栏、横向且
    `barPosition(End)` 的悬浮页签、以及弹窗类组件 —— **手搓的 Column 标题栏拿不到材质**。
    `SystemMaterialParams` 建议用 `{ materialType: ADAPTIVE, materialLevel: ADAPTIVE }`，
    让系统按硬件挑，低端机降级而不是掉帧。
34. **两个同名不同物的 `ScrollEffectType`**：HDS 的有 4 个成员
    （`COMMON_BLUR/GRADUAL_BLUR/GRADIENT_BLUR/IMMERSIVE_GRADIENT_BLUR`），
    ArkUI 基础的只有 2 个（`navigation.d.ts`）。**从错的 kit import 会直接编译不过**。
    同理 `FloatingTabBarStyle.systemMaterial`（ArkUI）对应
    `HdsTabsFloatingStyle.systemMaterialEffect`（HDS）。

### ⚠️ 待真机验证（设备在改完之后才接回来）

以下改动**只过了编译，一台设备都没跑过**，按顺序验：

1. **标题栏滚动收起**：搜索框已移进标题栏的 `bottomBuilder`，并开了
   `dynamicHideTitleBar({ mode: SCROLL_UP_TO_BLEND_SCROLL_UP })`。
   要确认：上滑时**先收搜索框、再收大标题**，下滑时都回来。
   若收得太快/太慢，调 `hideRatio`（范围 [1.0, 3.0]，默认 2.0）。
2. **右上角放大镜**：应当把列表滚回顶部，从而把标题栏带回来。
   用的是 `Scroller.scrollEdge(Edge.Top)`。
3. **深色模式切换**（设置 → 显示）：三选一应立刻生效并重启后保持。
   走的是 `ApplicationContext.setColorMode`。
4. **地址簿首屏间距**：地址簿页的 inset 现在是 `CONTENT_TOP_INSET + SEARCH_BAR_HEIGHT`（192vp），
   因为标题栏多了一行搜索框。**这个值是按算术推的，没有实测**——重点看标签行有没有被大标题压住。
5. **另外两页**：确认搜索框那一行高度为 0 时没有留下空白带。

### 当前 UI 架构（供下一个会话接手）

- 外壳：`Index.ets` 的 `buildShell()` = `HdsNavigation` 包住 `HdsTabs`。
  `@State currentTab` 由 `onChange` 驱动，`pageTitle()` 按页返回标题
  （远程 / **当前地址簿名** / 设置）。
- 地址簿的 `bookNames` / `bookFilter` **已上提到 `Index`**（`@Link` 传入 `AddressBookTab`），
  因为标题栏是同一份状态的第二个视图。标题栏尾部菜单里的「切换地址簿」打开
  `bindSheet` 选择器（实测选中「项目现场」后标题变为「项目现场」）。
- **未做**：`AddressBookTab` 的硬编码中文、三个对话框换 `CustomContentDialog`、
  文件传输（**桥接已就绪、UI 未建**）、一镜到底（等解码器）。

---

## 构建与测试

```powershell
# Rust 核心 + 桥接（会做依赖/符号检查，失败即中止）
pwsh -File build_bridge.ps1

# HAP
# 在仓库根目录
$env:DEVECO_SDK_HOME = "D:\Program Files\Huawei\DevEco Studio\sdk"
$env:PATH = "D:\Program Files\Huawei\DevEco Studio\tools\node;$env:PATH"
.\hvigorw.bat assembleHap --mode module -p product=default -p module=entry@default --no-daemon

# 设备
$hdc = "D:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe"
& $hdc list targets
& $hdc install -r "entry\build\default\outputs\default\entry-default-signed.hap"
& $hdc shell aa start -b com.wenbin.rdremote -m entry -a EntryAbility
& $hdc shell "uitest dumpLayout -p /data/local/tmp/d.json -b com.wenbin.rdremote"
& $hdc file recv /data/local/tmp/d.json out.json
& $hdc shell "snapshot_display -f /data/local/tmp/s.jpeg"
& $hdc file recv /data/local/tmp/s.jpeg shot.jpeg
```

**导出三层一致性检查**：`native/src/lib.rs` 的 `#[napi(js_name)]` == `index.d.ts` 的 `export const`
== `RustDeskBridge.ets` 的 `interface RustDeskNative` 成员。当前 **97 = 97 = 97**
（109 → 107 删掉 `sessionTakeRgba` / `sessionReleaseRgba`；107 → 97 是删除 19 个无调用者的导出、
新增 UserDefault/忘记密码等真实需要的。`build_bridge.ps1` 末尾的检查会打印实测值）。

---

## 环境（不在仓库内）

| 项 | 路径 |
|---|---|
| NDK junction | `C:\ohos-ndk` |
| libs junction | `C:\ohos-libs`（`prefix`=opus, `prefix-sodium`）|
| mingw | `~\mingw-tools\mingw64` |
| OpenSSL | `~\ohos-openssl\...\prelude\arm64-v8a` |
| vcpkg root | `C:\ohos-vcpkg-root\installed\arm64-linux` |
| 一键新机配置 | `pwsh -File setup_ohos_toolchain.ps1` |

**设备**：LMR-AL10，arm64-v8a，API 26，serial `4YN0225529016147`。
**注意**：本机是云 VM，**模拟器不可用**（无嵌套虚拟化，且鸿蒙模拟器镜像是 x86_64）。

---

## 用户明确的验收口径

1. **所有功能与 API 全部复刻**（对标 iOS / mobile 端）
2. **UI 贴合鸿蒙官方推荐布局与规范**（以官方 design-guides 与
   [HarmonyOSComponentUXExamples](https://gitcode.com/HarmonyOS_Samples/HarmonyOSComponentUXExamples) 为准）
3. **不希望看到手搓** —— 若官方组件确实无法满足，**先说明原因**，不要默默手搓
   （已知例外：带色标签筛选，`ChipGroup` 类型上不支持）
4. **UI 需适配折叠屏/平板**等形态

## 用户已知问题（截至交接时）

- **中继服务器配置曾被我用 `uitest inputText` 改乱**，用户已自行重填并说"不用管了"
- 用户提到"你一直在输入空格"——**已澄清是输入中继信息时的行为，不必再处理**



