# RD远控 · Rust/N-API 桥接可靠性审计（task-3）

- 审计对象：`native/src/lib.rs`（1147 行 / 47914 B）、`native/src/surface.rs`（650 行 / 28528 B）、`native/src/blit.rs`（593 行 / 24716 B）、`core/libs/scrap/src/common/ohos.rs`（1065 行 / 46388 B）、`core/src/flutter_ffi.rs` 鸿蒙分支、`core/src/flutter.rs` 鸿蒙分支、`core/src/client.rs` 音频分支、构建脚本、`OHOS_DECODER_DESIGN.md`。
- 标准：长期运行不崩、不泄漏、不烧机（上架级）。
- 方式：只读源码 + 实际执行可运行脚本。**未做任何真机验证**（本机 `hdc` 不在 PATH、`hdc list targets` 无输出），凡涉及设备行为一律标注「静态推断」。
- 环境事实（实测）：`C:\ohos-ndk` 不存在；`%USERPROFILE%\.cargo\bin\cargo.exe` 不存在；`rustc`/`rustup`/`cargo` 均不在 PATH；`entry/libs/` 不存在，仓库内无任何 `.so`。因此**类型检查未能执行成功，二进制级检查无法进行**（见 §2.2、§2.3）。

---

## 一、上架阻塞级风险清单（P0 / P1）

| 级别 | 风险 | 证据（文件:行） | 确认度 |
|---|---|---|---|
| **P0-1** | `panic = 'abort'` + FFI 边界零 `catch_unwind` + 鸿蒙热路径 18 处 `.lock().unwrap()` ⇒ 任意一处 panic 直接 **abort 整个进程**（不是抛异常、不可捕获、ArkTS 侧无栈可读） | `Cargo.toml` `[profile.release] panic='abort'`；`native/src/lib.rs` 全文 0 处 `catch_unwind`（grep 实测 0 命中）；`core/src/flutter.rs:1214,1248,1262,1528,1535,1559,1569,1596,1608,1613,1623,1625,1682,1715,1739,1764,1770` | 配置与代码**已核实**；崩溃后果为静态推断 |
| **P0-2** | 渲染线程**持 `TARGET` 互斥锁**调用无超时的图形栈调用（`LockBuffer`/`RequestBuffer`），而 `detach()`（XComponent 销毁路径，UI 线程）要抢同一把锁 ⇒ 缓冲申请卡住时 UI 永久阻塞（ANR / 白屏无法退出） | `native/src/surface.rs:480-557`（整个 `acquire` 在 `draw` 的锁内，`:394-427`）；`:317-389` 循环体；`:249-255` `detach` 先 `stop()` 再等锁；调用方 `entry/src/main/ets/components/VideoSurface.ets:96` → `entry/src/main/ets/platform/RustDeskBridge.ets:683` | 静态推断（无真机；锁持有关系已核实） |
| **P1-1** | 解码输出 buffer 用 `attr.size` 直接构造切片，**未与 `OH_AVBuffer_GetCapacity` 校验** ⇒ `offset+size > capacity` 时越界读（UB / 崩溃）。输入侧同一个 API 是有容量校验的，输出侧没有 | `core/libs/scrap/src/common/ohos.rs:539-546`（`GetAddr` → `offset.max(0)` → `from_raw_parts(addr.add(start), attr.size)`）；对照 `:355` 输入侧 `GetCapacity` 校验 | **已核实**（代码事实） |
| **P1-2** | 输入 buffer 在三条 `bail!` 路径上**不 `PushInputBuffer` 就返回** ⇒ 每次错误永久吞掉一个 codec 输入 buffer；连续几次后码流永久停止（表现为"画面定格、编码器还在发"） | `core/libs/scrap/src/common/ohos.rs:351-388`，三条 bail：`:357-361`（超容量）、`:364-365`（addr 为 null）、`:383-384`（`SetBufferAttr` 失败）。平台无 `FreeInputBuffer`，只有 push 才归还 | **已核实**（代码事实） |
| **P1-3** | 构建/类型检查在本机**完全不可复现**，且 `-Check` 不做链接 ⇒ 会给出"检查通过"的假绿灯（`libsodium` 缺失只 WARN，`.cargo/config.toml` 里 `C:/ohos-libs/prefix-sodium/lib/libsodium.a` 是硬编码绝对路径） | 实测错误原文见 §2.2；`rust_ohos_build.ps1:108-113`（sodium 缺失仅警告）、`:114-121`（`cargo check`，无链接）；`.cargo/config.toml` 的 `-C link-arg=C:/ohos-libs/...` | **已核实**（本机实测失败） |
| **P1-4** | `initCore` 在 `onCreate` 里**同步**执行（先 `mainSetHomeDir`/`mainDeviceName`/`mainInit` 再进首帧），失败被 catch 后仅记 hilog ⇒ 启动耗时可挂死首帧，且脚本化的"快速自检"路径掩盖了它 | `entry/src/main/ets/entryability/EntryAbility.ets:37`（`this.startCore()` 在 `onCreate`）、`:56-68`（`initCore(dir, name)`）；`entry/src/main/ets/platform/RustDeskBridge.ets:501-509`；`core/src/flutter_ffi.rs:41-93`（`initialize`） | 调用链**已核实**；耗时未测（静态推断） |

> 说明：P0-2 与 P1-3 是本轮**唯一两个无法靠源码阅读收口**的项，都需要真机（`hdc`）或完整交叉编译环境。

---

## 二、实测数字（可复核）

### 2.1 桥接三层导出一致性 —— 成立：107 = 107 = 107

```
PS> .\check_bridge_surface.ps1
Bridge surface OK: 107 exported, 107 declared, 107 called
```

- 脚本：`check_bridge_surface.ps1`（比对 `native/src/lib.rs` 的 `#[napi]`/`js_name`/宏内 `=> "..."`、`entry/src/main/types/librustdesk_ohos/index.d.ts` 的 `export const`、`entry/src/main/ets/platform/RustDeskBridge.ets` 的 `interface RustDeskNative` 成员）。
- 与 `HANDOFF.md:399-400` 的「当前 107 = 107 = 107」**一致**。
- 但该脚本只做三个方向中的三个子集（`called ⊆ exported`、`exported ⊆ declared`、`called ⊆ declared`），**缺 `declared ⊆ exported`**：`index.d.ts` 多出的条目不会让脚本失败，只会让打印的三个数字不相等而无人断言。见 P3-1。

### 2.2 类型检查（`rust_ohos_build.ps1 -Check -Package rustdesk-ohos-bridge -Features ""`）—— **失败**

执行结果（原文，未截断）：

```
WARNING: cross-built libsodium not found at C:\ohos-libs\prefix-sodium\lib\libsodium.a
         Run build_libsodium_ohos.ps1 (and setup_ohos_toolchain.ps1
         creates the C:\ohos-libs junction it is reached through).
cargo check --target aarch64-unknown-linux-ohos --lib -p rustdesk-ohos-bridge
& : 无法将“C:\Users\USER220350\.cargo\bin\cargo.exe”项识别为 cmdlet、函数、脚本文件或可运行程序的名称。
请检查名称的拼写，如果包括路径，请确保路径正确，然后再试一次。
所在位置 D:\...\rust_ohos_build.ps1:118 字符: 3
+ & $cargo @cargoArgs
+   ~~~~~~
    + CategoryInfo          : ObjectNotFound: (...cargo.exe:String) [], CommandNotFoundException
    + FullyQualifiedErrorId : CommandNotFoundException
[exit code: 1]
```

结论（针对 README 的承诺）：**`README.md:58` 的「几百毫秒级」类型检查在本机不成立**。原因有两层，都是文档问题而非代码问题：
1. 前置条件共 6 项（`~/.cargo/bin/cargo.exe`、`C:\ohos-ndk` junction、mingw-w64 `dlltool`、`~/.ohos-openssl`、`C:\ohos-libs` 的 opus/sodium、`C:\ohos-vcpkg-root`），本机**一项都不满足**，脚本在第一个外部命令处就 `CommandNotFoundException`；
2. 即使环境齐备，该命令是 `cargo check --target aarch64-unknown-linux-ohos --lib -p rustdesk-ohos-bridge`，它要 check 的是整棵依赖树（`rustdesk` core + scrap + sodiumoxide + openssl-sys + kcp-sys(bindgen) + magnum-opus）**针对 ohos 目标**，冷启动与改动上游后都不是"几百毫秒"量级；只有全热的增量状态才可能接近。建议文档改为「热增量下秒级，冷启动分钟级」并给出实测。

### 2.3 二进制级检查 —— **不可做**

- `entry/libs/` **不存在**；全仓库 `*.so` 扫描 **0 命中**（`build_bridge.ps1:26-32` 说明 `.so` 是 gitignore 的本地构建产物，`.gitignore` 亦忽略 `entry/libs/`）。
- `entry/oh_modules/librustdesk_ohos.so` 是一个 **Junction（目录重解析点）**，指向 `entry/src/main/types/librustdesk_ohos`（类型声明目录），不是产物；`oh_modules/` 已被 `.gitignore` 忽略，属机器本地残留。**它不是 `entry/libs/arm64-v8a/librustdesk_ohos.so`**。
- 因此 `HANDOFF.md:131` 的「`.so` 16.2MB / 4 个 NEEDED / 1820 符号可解析」本轮**无法复核**，报告内不作数字引用。
- `hdc` 不在 PATH，`hdc list targets` 无输出 ⇒ 无真机，所有设备侧结论均为静态推断。

### 2.4 unsafe / panic 分布（`native/src`，逐文件实测）

| 文件 | 行数 | `unsafe` 关键字 | `unsafe {}` 块 | `unsafe fn` | `unsafe impl` | 裸指针 | `.unwrap()` | `.expect()` | `panic!` |
|---|---|---|---|---|---|---|---|---|---|
| `lib.rs` | 1147 | **0** | 0 | 0 | 0 | 0 | **0** | **0** | **0** |
| `surface.rs` | 650 | 9 | **8** | 0 | 1 | 34 | **0** | **0** | **0** |
| `blit.rs` | 593 | **0** | 0 | 0 | 0 | 0 | **0** | 5（全在 `#[cfg(test)]`） | **0** |
| 合计 | 2390 | 9 | 8 | 0 | 1 | 34 | 0 | 5 | 0 |

`surface.rs` 的 8 个 `unsafe` 块行号：`:232`、`:235`、`:253`、`:412`、`:454`、`:461`、`:481`、`:599`；`unsafe impl Send` 在 `:155`。

对照核心侧（鸿蒙热路径）：`core/src/flutter.rs` `.unwrap()=`**93**（其中鸿蒙相关 `1203-1295` / `1498-1780` 段内 **18** 处），`core/src/flutter_ffi.rs`=**15**，`core/libs/scrap/src/common/ohos.rs`=**0**，`core/src/native` 侧 0。

**正面结论（已核实）**：`native/src` 的 panic 面是干净的 —— 0 个 `unwrap`/`expect`/`panic!` 在运行代码里，只有 `blit.rs` 的 5 个 `expect` 全在单测中。这远好于同类移植的常见水平。真正的 panic 风险来自**被调用的核心侧**（93 + 15 处 `lock().unwrap()`）。

### 2.5 测试覆盖（实测）

- `native/src` 共 **10** 个 `#[test]`，**全部**在 `blit.rs`（`:519,524,529,534,539,544,549,555,563,571`）。
- `lib.rs`：0；`surface.rs`（8 个 unsafe 块、34 处裸指针）：**0**。
- 与任务描述的「blit.rs 10 个」一致。

---

## 三、逐项审计发现

### 项 1 · unsafe 代码与 FFI 生命周期

**总体判断（已核实）**：`native/src` 只有 8 个 `unsafe` 块，集中在 `surface.rs`，且**每一块的指针合法性都有前置校验**：

- `:235` `CreateNativeWindowFromSurfaceId` → `rc != 0 || window.is_null()` 双检（`:236`）；失败时**不写入** `*guard`（`:239` 才写），无悬挂指针。
- `:481-557` `acquire`：`LockBuffer` 后检 `buffer.is_null()`（`:484`）、`handle.is_null() && vir_addr`（`:486`）；`RequestBuffer` 后检 `buffer.is_null()`（`:506`）、`fd < 0`（`:510`）；`mmap` 后比对 `MAP_FAILED`（`:542`）。
- **buffer 归还契约做得很对**：所有失败路径都先把已经"借到"的 buffer 刷回去再返回 —— `:500`（LockBuffer 成功但不可用）、`:513`（无 fd）、`:529`（无 size）、`:543`（mmap 失败）。`:421-426` 明确注释"从这行起 buffer 已借出，所有路径必须归还"，且实现里有单一 `copied?` 直通点（`:423-426`）。这是全文件最容易被写坏的一处，实现是对的。
- `:599` `from_raw_parts_mut(acq.addr, need)`：`need = stride*height` 用 `checked_mul`（`:576-579`），且 `:583` 校验 `stride >= width*4` 且 `need <= len`。

**发现**

- **P2-a（可能越界写，静态推断）**：`:583` 的容量校验是 `if acq.stride < acq.width * 4 || (acq.len > 0 && need > acq.len)`。当 `handle.size == 0`（`acq.len == 0`）时**整条上界检查被跳过**，随后 `:599` 仍以 `need` 构造可写切片。注释（`:580-582`）说明了理由（有些设备不填 size），但 `LockBuffer` 路径的 `vir_addr` 映射长度未知，一旦实际映射小于 `stride*height` 就是越界写。建议：`len == 0` 时改用 `OH_AVBuffer/GetCapacity` 或拒绝绘制（黑屏可解释，越界写不可）。工作量 **S**。
- **P3-a（无对齐/别名处理，信息级）**：`from_raw_parts_mut` 不校验 `acq.addr` 对齐；surfacebook 的 `vir_addr` 按定义页对齐，实际无风险，仅记录。
- **P3-b**：`:231-233` `attach` 在第二个 surface 到来时**不先 `stop()` 就 Destroy 旧窗口**。当前 `draw` 每帧重新读取 `target.window`（`:394-396`）故不会 UAF，但语义上"旧窗口可能刚被画过"依赖互斥锁的时序。建议 `attach` 内先 `RENDERING.store(false)` + `stop`，或至少在注释里把依赖写明。工作量 **S**。

**正面**：`unsafe impl Send for RenderTarget`（`:155`）与 `unsafe impl Send for OhosDecoder`（`ohos.rs:184`）都配了"仅渲染线程/仅持有者线程访问"的理由，且渲染线程**从不调用任何 N-API**（grep 实测：`native/src` 无 `ThreadsafeFunction`/`tsfn`/`create_function` 命中），所以 N-API 的线程亲和性约束（jsi 只能在创建线程用）没有被破坏。**这是本桥接最关键的架构正确性，已核实成立。**

### 项 2 · panic 与 FFI 边界

- **P0-1（上架阻塞，见 §一）**：`[profile.release] panic='abort'`（`Cargo.toml`）+ `native/src` 0 处 `catch_unwind`。二者组合下：
  - `panic=abort` 使 `catch_unwind` 本身失效，所以"补 catch_unwind"是**无效修复**；正确顺序是先把 panic 源去掉（或给 bridge 单独 `panic='unwind'` profile，但那会让跨 `extern "C"` 的 unwind 变成 abort，仍不可接受）。
  - 实际 panic 源不在 `native/src`，而在**被调用的核心**：`core/src/flutter.rs` 93 处 `lock().unwrap()`（鸿蒙路径 18 处，含 `ohos_take_rgba:1682`、`ohos_recycle_rgba:1715` 这两处**每帧执行两次**的写锁），`core/src/flutter_ffi.rs` 15 处。任何一处中毒即 abort。
  - 建议：鸿蒙路径的 `lock().unwrap()` 换成 `unwrap_or_else(|e| e.into_inner())`（锁中毒时继续用数据，渲染路径可接受），或 `if let Ok(..)`。工作量 **M**（散点 30+ 处，但机械）。
- **P2-b（9 秒无输出才报错，已核实数字）**：`ohos.rs:132 OUTPUT_BUDGET_US = 300_000` 与 `:138 STARTUP_FRAMES = 30` 相乘 ⇒ 一个"接受帧但不出图"的 codec 最坏要让视频线程**连续阻塞约 9 秒**才被判为故障（每帧 `drain` 内 `:413` 起 deadline、`:426-433` 的 `this_wait`、`:437-439` 的 `continue`）。用户侧表现就是"点了连接很久才有反应/黑屏很久"。建议把 startup 期的单帧预算降到 `OUTPUT_POLL_US`（10ms）级，或把 `OUTPUT_BUDGET_US` 做成"整个 startup 窗口共享的预算"而不是"每帧一份"。工作量 **M**。
- **P3-c**：`blit.rs:219-220` `chroma_row_at = ((row_span.start+row_span.end)/2)/2` 后 `chroma[chroma_row_at*src_w .. +src_w]` 是**无 `get()` 的切片索引**；`blit::render`（`:334`）只校验 `src.len() >= luma_len + luma_len/2`，不要求 `src_h` 为偶数。若传入**奇数高**且 chroma 平面按 floor 长度的 NV12，则越界 panic。**当前不可达**——上游 `ohos.rs:716` 已有 `width%2!=0 || height%2!=0` 的 bail，`nv12_pack` 只会产出偶数尺寸。属**潜伏**缺陷（`blit::render` 是 `pub fn`，未来换调用方即触发）。建议在 `render` 里补一条 `src_h % 2 == 0 && src_w % 2 == 0` 断言。工作量 **S**。
- **P3-d**：`ohos.rs:725-726` `chroma_start = stride*slice_height`、`needed = chroma_start + (height/2)*stride`，而 `:755` 的拷贝需要 `src+width <= data.len()`，隐含 `width <= stride` 这一未声明的假设；若 codec 报 `stride < width` 则在 `:755` 切片 panic。建议 `:716` 的校验里加上 `width <= stride`。工作量 **S**。

**正面（已核实）**：畸形码流的解析器是安全的 —— `nal_units`（`ohos.rs:823-853`）对 `body[0]` 有 `body_start >= body_end` 的 continue 保护（`:846`）；`BitReader`（`:765-819`）全部用 `Option` + `?`，`skip()` 越界只会让后续 `get()` 返回 `None`；h264/h265 的尺寸计算用 `checked_mul`/`checked_sub`（`:957-962`、`:1024-1025`）。截断码流不会 panic，只会 `None`。

### 项 3 · 线程与同步

**已核实结论**：
- **锁序无环**。鸿蒙路径实际出现的嵌套只有一处：`flutter.rs:1262` 持 `session_handlers.read()` 时调用 `push_ui_event`（`:1273` → `:1528` `OHOS_FRAME_ANNOUNCED` → `:1535` `OHOS_UI_EVENTS`），即 `session_handlers(read) → FRAME_ANNOUNCED → UI_EVENTS`；反向路径 `ohos_forget_session:1623,1625` 是 `STARTED_SESSIONS → FRAME_ANNOUNCED`，不涉 `session_handlers`，`ohos_take_ui_events:1569` 只取 `UI_EVENTS`。**未发现环**。
- 渲染线程的两把锁**不嵌套**：`ohos_current_display`（`session_handlers.read`，`:1559`）先返回，`ohos_take_rgba`（`display_rgbas.write`，`:1682`）后取，之后才进 `draw` 取 `TARGET`（`surface.rs:395`）。
- **有界队列策略正确（已核实）**：`OHOS_UI_EVENT_QUEUE_LIMIT = 256`（`flutter.rs:1523`），满了 `pop_front()` 丢最旧（`:1536-1538`），且 `EventToUI::Rgba` 做了去重（`OHOS_FRAME_ANNOUNCED`，`:1527-1533`），不会 30Hz 刷屏。丢事件不影响画面（画面走 `display_rgbas` 直取）。这一段设计是干净的。
- `OnceLock` 竞态：`surface.rs:642-649` `render_threads` 用 `get_or_init`，安全。
- 原子序：全部 `Ordering::SeqCst`（`surface.rs:188,195,200,266,273,288,298,305,317,632`）—— 过度保守但正确，无重排问题。
- **P2-c（持锁跨 FFI / 跨重活）**：`draw`（`surface.rs:394-427`）在 `TARGET` 锁内完成「SET_FORMAT 调用 + 借 buffer + 多线程 NV12→RGBA 转换 + 刷 buffer」。`blit::render` 在 4 线程上做逐像素运算（`blit.rs:362-370`），一帧可达数十毫秒。期间：`attach`（`:226`）、`detach`（`:251`）、`is_attached`（`:210`，被 `videoIsAttached` 每帧轮询）全部阻塞。与 **P0-2** 同源，修复应合并：① `detach` 改 `try_lock` + 失败则标记待销毁由渲染线程退出时处理；② 把 `TARGET` 的"取窗口指针"与"帧转换"分成两段（拿到 `*mut c_void` 后立即放锁，仅用 `RENDERING` 标志保证窗口不被提前 Destroy 需要额外引用计数）。工作量 **M**。
- **P2-d（`display_rgbas` 交换导致的分配抖动，静态推断）**：`on_rgba_soft_render:1222` 把解码器的 `rgba.raw` 与槽位 `rgba_data.data` 交换。若此刻渲染线程已 `take`（槽位为空），解码器拿到的是空 `Vec`，下一帧 `nv12_pack:743 resize` 就要重新分配 `w*h*3/2`（1440p ≈ 14MB）。因为 `take` 后要画完才 `recycle`（`:1707`），画得越慢这个概率越高。建议槽位为空时保留解码器自己的 buffer（即只换非空）。工作量 **S**。

### 项 4 · 资源生命周期

- **`OH_VideoDecoder` 生命周期整体正确（已核实）**：`configure`（`ohos.rs:235-297`）每条失败路径都 `Destroy`（`:247,267,275,288`），成功后才 `self.codec = codec`（`:293`，注释 :242-244 明确说明这个顺序的意义）；`reset`（`:663-673`）Stop+Destroy+置空；`Drop`（`:691-695`）调用 `reset`。**未发现双重释放或泄漏**。
- **P1-1 / P1-2** 见 §一：输出 buffer 容量未校验、输入 buffer 在 bail 路径被吞。
- **P2-e（STREAM_CHANGED 未 Flush）**：`ohos.rs:449-470` 收到分辨率变化后只更新 `configured`、清 `picture`、继续 loop，**没有 `OH_VideoDecoder_Flush`**。队列里按旧布局产出的 buffer 会被按新 `picture` 解析，`nv12_pack:727` 的长度校验会 bail → 该帧被丢并打 warn（不崩，但会连续丢若干帧）。平台对同步模式在 stream change 后是否必须 Flush，`OHOS_DECODER_DESIGN.md` 未给出结论；本轮**无法验证**。建议：真机上抓一次"切换分辨率"的 hilog，确认是否需要 Flush/Reset。工作量 **M**（需真机）。
- **P2-f（会话关闭不清帧槽）**：`ohos_forget_session`（`flutter.rs:1621-1626`）只清 `STARTED_SESSIONS` 与 `FRAME_ANNOUNCED`，不动 `display_rgbas`；`session_close`（`flutter_ffi.rs`）移除 session 后由 `Drop` 兜底。若同一 `SessionID` 被复用，旧槽位里的整幅 NV12（14MB 级）会随新会话一起留在 `display_rgbas` 中直到被覆盖。建议在 forget 里 `display_rgbas.clear()`。工作量 **S**。
- **PixelMap**：`native/src` 与 `ohos.rs` 均**不使用** PixelMap（grep 0 命中），创建/释放问题不适用于原生层。已核实。
- **`OHOS_DECODER_DESIGN.md` 与代码对照**：设计文档 §0（NV12→RGBA 已搬到 blit.rs）、§0.0（VP8/VP9/AV1 平台有）、§3.2（同步 buffer 模式）与 `ohos.rs` 实现一致；文档 §7「已知风险」需补入本轮 P1-1/P1-2。

### 项 5 · 解码健壮性

- 畸形/截断码流 → 不 panic（见项 2 正面结论）。
- 分辨率突变 → §项 4 的 P2-e。
- 长宽比极值 → `display_scale`（`surface.rs:618-635`）对 `src=0` 返回 `None`，末尾 `scale.is_finite()` 过滤；`ViewRect::new`（`blit.rs:57-86`）对 0 尺寸/非有限/负 scale 返回 `None`，`view_w/h` 用 `.max(1)` 防 0。**边界处理完整，已核实。**
- 错误隐藏：无（丢帧即无图）。对远程桌面可接受，但应确保"最后一次有效帧"保留在屏上 —— 当前 `draw` 失败只丢帧、不清屏（`surface.rs:348-353`），行为正确。
- watchdog：无进程级看门狗；单帧最坏阻塞 40ms（`INPUT_RETRIES*BUFFER_TIMEOUT_US`，`ohos.rs:120,147`）+ `drain` 的 300ms 预算（P2-b）。

### 项 6 · 日志

- **落盘方式**：`hbb_common::init_log`（`core/libs/hbb_common/src/lib.rs:427-485`），release 用 flexi_logger，`WriteMode::Direct`（**不缓冲，调用线程同步写**，`:458-462`），`rotate(Criterion::AgeOrSize(Age::Day, 16*1024*1024), Cleanup::KeepLogFiles(90))`（`:464-478`）。鸿蒙入口在 `core/src/flutter_ffi.rs:89-92`（`init_log(false, "flutter_ffi")`）。**有单文件 16MB 上限、有按天轮转、有 90 份清理 —— 这三项齐全，已核实。**
- **P2-g（每帧同步写盘）**：release 的过滤器是 `"debug,reqwest=warn,..."`（`hbb_common/src/lib.rs:455`）⇒ **DEBUG 级别在 release 下是开的**。`ohos.rs:389-394` 每条提交帧打一行 `log::debug!("pushed {} bytes into input buffer ...")`，即 **30 次/秒、在解码线程上同步写文件**。这正是任务问的"每帧日志是否降频"——**图形/尺寸类是降频的**（`PICTURE_LOG_INTERVAL=120`，`:551-562`；`surface.rs:338,358` 每 60 帧），但**入队 debug 没降频**。建议把该行降为 `trace!` 或加同样的 %120 节流。工作量 **S**。
- **P2-h（最坏磁盘占用过大）**：单文件 16MB × 90 份 = **最坏约 1.44GB**；移动端应用沙箱不宜。建议把 `KeepLogFiles` 降到 3–7，或改用 `Criterion::Size` 总量上限。工作量 **S**。
- **敏感信息**：grep 核实 `log::info/warn/error/debug!` 中**不存在密码明文**（仅 `client.rs:3480/3486/3489` 出现对端 **id**，不含密码值）；未发现公钥/剪贴板内容落盘。对端 id 属可关联标识，建议在隐私说明中申报「用于排障的日志含对端 ID」。
- **P3-e（无开关 + 任意字符串落盘通道）**：`lib.rs:898-901 debugLog` → `log::warn!("ohos arkts: {}", message)`，release 保留，无运行时开关，ArkTS 侧可写任意文本进保留 90 天的日志文件。当前调用点只写触摸/光标坐标（`VideoSurface.ets:675/729`、`RemoteSessionPage.ets:1320-1325`），风险低但不是零。建议加 `#[cfg(debug_assertions)]` 或由 `mainSetOption` 控制。工作量 **S**。

### 项 7 · 桥接契约

- **三层一致：107 = 107 = 107（实测通过）**，见 §2.1。
- **参数校验（已核实，做得好）**：所有会话函数都过 `parse_session`（`lib.rs:217-219`，`Uuid::parse_str().ok()`），非法 UUID 返回 `None` 而不是 panic（`:222-476` 每处都写成 `match`/`if let Some`）。`session_add_sync:624-626`、`session_start:648-650` 返回 `"invalid session id"` 字符串错误。`surface::attach` 对非数字 surfaceId（`:219-225`）与 0 都返回错误串而非崩溃。
- 空指针/异常输入：N-API 的参数类型由 `napi-derive` 在边界转换，传入 `null`/错误类型时抛 TypeError 在**进入 Rust 之前**，不会把野指针带进来。`native/src` 也没有裸指针入参（0 处 `*mut` 出现在 `pub fn` 签名里）。已核实。
- 线程亲和性：渲染线程不触 N-API（见项 1 正面）。`videoStart` 只 `spawn` 线程后立即返回（`surface.rs:293-300`）。已核实。
- **P2-i（导出即契约：`mainSetOptions` 是陷阱 API）**：`lib.rs:498-501` 自己注释"不要用，它会整体覆盖 option map 而不是合并"，但它被导出、被 `index.d.ts` 声明、被计入 107。任何一次误调用会**静默清空**未提及的配置（自建服务器地址、密钥等）。建议：删除导出（三层同删，107→106），或改成 merge 语义。工作量 **S**。
- **P3-f（静默降级）**：`session_switch_display`（`lib.rs:362-366`）`serde_json::from_str().unwrap_or_default()` → 解析失败得到空数组 → `is_empty` 直接 return，调用方无从得知；`main_load_fav_peer_ids`（`:1081`）同理返回 `""`。建议返回错误串或至少 `log::warn!`。工作量 **S**。
- **P3-1（校验脚本缺一个方向）**：`check_bridge_surface.ps1` 只查 `called ⊆ exported`、`exported ⊆ declared`、`called ⊆ declared`，**没有 `declared ⊆ exported`**。`index.d.ts` 里多声明一个成员不会被判失败。建议补第四项检查。工作量 **S**。
- **P2-j（无二进制级成员校验）**：`build_bridge.ps1` 的强校验是 NEEDED + UND 符号（脚本 `:150-260` 区间），但**不校验生成的 `.so` 里实际注册了几个 napi 成员**。脚本头部注释描述的 `sessionLogin` 事故（"声明了三层、native 缺了、抽出到设备才炸"）在二进制层面仍无自动防线。加 `llvm-readelf --dyn-syms` 数 `napi_register_module_v1` 不现实，更实用的是加一个"加载后自检"：`videoIsAttached` 式的 `bridgeVersion` 之外，让 ArkTS 启动时遍历 `interface RustDeskNative` 的 107 个键并断言 `typeof fn === 'function'`。工作量 **M**。

### 项 8 · 测试与 CI 可复现性

- **覆盖不足（P3-2）**：`native/src` 10 个测试全部在 `blit.rs`，覆盖了 fit/fill/original/custom、非整数缩放、图小于面、图大于面、跨 stride 不越界写、截断输入、目标过小、空视图、1–4 线程 —— **单测质量本身很高**（用独立参考实现 `reference()` 逐像素比对，容差 ±1，并额外断言 `tail` 未被写脏，`blit.rs:507-515`）。缺的是：
  1. `surface.rs` 的 8 个 unsafe 块**零测试**（可部分化：`Acquired::release` 的 `method` 分支、`write_frame` 的尺寸校验分支 `:568-588` 是纯逻辑，可抽成可测函数）；
  2. `lib.rs` 的 107 个导出**零测试**（`parse_session` 与各 `match` 分支很容易单测；`check_bridge_surface.ps1` 只覆盖名字不覆盖行为）；
  3. `blit` 边界未覆盖：`src_h` 奇数、`stride < width`、scale 极值（1/400%）、`view.dst_x*4 + span_w*4 > stride` 的组合。
  工作量 **M**。
- 测试可执行性：`blit.rs` 头部说"`rustc --test` 在 host 上跑"（`blit.rs:8-9`），但 `native` 是 `crate-type = ["cdylib"]` 且依赖 `napi-ohos`/`rustdesk(core)`，`cargo test -p rustdesk-ohos-bridge` 在 host 上会因 cdylib+napi 链接失败。**本机无 cargo，未能验证**。建议把 `blit.rs` 抽成 `native/blit` 独立 lib crate（零依赖），使其成为可无设备、无 NDK 运行的单元测试 —— 这对 CI 价值最大。工作量 **M**。
- **P1-3（CI 不可复现）**：见 §2.2。`-Check` 不链接 ⇒ 无法发现 `.cargo/config.toml` 里硬编码的 `C:/ohos-libs/prefix-sodium/lib/libsodium.a` 缺失、`native/build.rs` 的 `native_window` 链接缺失、以及 NEEDED/UND 类问题；这些问题只在 `build_bridge.ps1` 的完整 `-Release` 之后才暴露。建议 CI 至少跑 `-Release`（或至少 `cargo check` 之后跑一次 `cargo rustc --emit=link`），并把 `setup_ohos_toolchain.ps1` 的前置目录存在性做成**硬失败**而非 WARN（`rust_ohos_build.ps1:108-113` 现在是 WARN）。工作量 **M**。

### 项 9 · 体积与性能

- **已核实**：`Cargo.toml [profile.release]` 已开 `lto = true`、`codegen-units = 1`、`panic = 'abort'`、`strip = true`；ohos 目标另有 `rpath=no`（`.cargo/config.toml`，注释说明是为了不把构建机路径打进 RUNPATH）。**"能省的四项已经全开了"**，`.so` 若仍 16.2MB，剩余空间只能靠 feature 裁剪（`core` 的 `unix-file-copy-paste`/`drm`/`virtual_display` 等桌面前端 feature 对客户端是死代码）。16.2MB 本轮**无法复核**（无产物）。
- **P2-k（`initCore` 阻塞首帧）**：见 P1-4。`main_init`（`flutter_ffi.rs:41-93`）做：spawn async runner、写 `APP_DIR`、`load_custom_client()`（读内置配置）、`global_init()`（鸿蒙上是空实现）、`init_log`（建目录+建文件）。**无网络阻塞**（`test_nat_type`/`test_rendezvous_server` 只在 android/ios 分支，`:54-75`）。所以耗时应在十几~几十毫秒量级，但**无上限保护**且在主线程 ⇒ 冷启动文件系统慢时直接叠加到首帧。建议：把 `initCore` 移到 `onWindowStageCreate` 之后的任务队列，或给 `mainInit` 里最快的部分（log/config）保留同步、其余延后。工作量 **M**。
- **P2-l（渲染循环无帧率上限 + 4ms 轮询）**：`surface.rs:42 POLL_INTERVAL = 4ms` ⇒ 空闲时 **250 次/秒**唤醒（每次 `ohos_take_rgba` 取写锁 + `HashMap` 查找，`:1682-1684`），有帧时**完全不 sleep**（`:336-370` 成功分支无 sleep），以 4 线程转换速度狂转 ⇒ 无帧率上限、无 vsync 对齐。这是"烧机"的主因候选。建议：① 空闲改 8–16ms 或改用 `native_vsync` 回调；② 有帧时按 `Choreographer`/surface 刷新周期节流（丢中间帧）；③ 复用现有 `libnative_vsync.so`（已在 `build_bridge.ps1` 的 systemLibs 白名单里，说明依赖已允许）。工作量 **M**。

### 音频分支（任务额外指定 `core/src/client.rs`）

- **P2-m（鸿蒙上解码后直接丢弃，且已有文档承认）**：`AudioHandler`（`client.rs:2049-2064`）在 ohos 上因为 `target_os == "linux"` 而**没有** `audio_buffer`/`audio_stream`/`ready`/`device_channel` 字段（`:2054-2063` 全是 `not(target_os="linux")`）；`start_audio` 两个实现分别是 `all(linux, not(ohos))`（`:2189-2216` PulseAudio）与 `not(linux)`（`:2219-2267` cpal），**ohos 两个都不满足 ⇒ ohos 上不存在 `start_audio`**（靠 `:2284` 的 `#[cfg(not(target_env="ohos"))]` 恰好没有调用点，所以能编过）。结果：`handle_frame`（`:2293-2341`）在 ohos 上既没有 `not(linux)` 的早退守卫（`:2296`），也没有 `all(linux, not(ohos))` 的 `simple` 分支（`:2333`），于是**每帧 Opus 解码成 f32 后整段丢掉**。
  - 影响：远程会话无声（功能缺口，`AUDIO_AND_FILE_TRANSFER.md:81`、`FEATURE_PARITY.md:141`、`HANDOFF.md:12,200` 均已承认，**不是隐藏缺陷**）；附带每音频帧一次无用解码的 CPU 开销（很小）。
  - 建议：① 若本期不做音频，在 `handle_format`/`handle_frame` 加 `#[cfg(target_env="ohos")] return;` 直接跳过，省解码；② 做音频时按文档 `AUDIO_AND_FILE_TRANSFER.md:25-27` 走 `OH_AudioRenderer`。
  - 工作量：避坑 **S**；实现 **L**（必须真机验证）。
- **P3-g（`#[cfg]` 残留陷阱）**：`client.rs` 有 34 处 `target_env = "ohos"` 特判，其中"用 `not(target_os="linux")` 表达非桌面 linux"的写法（`client.rs:154,2054,2057,2060,2062,2309`）在鸿蒙上是**意外命中/意外排除**的危险写法。本例因为都有更精确的 `all(linux, not(ohos))` 兜底而没有炸，但 `HANDOFF.md:247` 已记录同类坑「四次到过设备」。建议加一条 CI 静态检查：`grep -n 'not(target_os = "linux")'` 命中处的文件内必须同时出现 `target_env = "ohos"` 的对应分支。工作量 **S**。

---

## 四、寻找但**未**发现的问题（正面结论，均为已核实）

1. `native/src` 运行代码里 **0 个** `unwrap`/`expect`/`panic!`/`assert!`（2390 行，实测）。
2. **0 处** `catch_unwind`，但也**0 个** panic 源在 `native/src` —— 缺口在核心侧（`flutter.rs` 93 处 `lock().unwrap()`）。
3. 渲染线程**从不调用 N-API**（无 `ThreadsafeFunction`/`tsfn`），N-API 线程亲和性未被破坏。
4. surface buffer 的失败路径**全部**归还缓冲（`surface.rs:500,513,529,543`），本项最常见的泄漏写法没有出现。
5. `OH_VideoDecoder` 的创建/销毁/失败分支**无泄漏无双重释放**（`ohos.rs:235-297,663-673,691-695`）。
6. 畸形/截断码流的解析器**不会 panic**（`Option`+`?`+`checked_*`）。
7. 日志**有** 16MB 单文件上限 + 按天轮转 + 保留份数清理（`hbb_common/src/lib.rs:464-478`）。
8. 日志中**没有密码明文**（只有对端 id）。
9. 无界队列都有上限（UI 事件 256，`flutter.rs:1523`），丢最旧且对画面无损。
10. UI 事件去重（`OHOS_FRAME_ANNOUNCED`）避免了 30Hz 重复事件把队列刷满。
11. `native/src` **不使用** PixelMap，因此不存在 PixelMap 未释放问题。
12. `blit.rs` 的 10 个测试质量高（独立参考实现逐像素比对 + 跨 stride 越界写断言）。

---

## 五、修复优先级建议（按投入产出）

| 序 | 动作 | 对应 | 工作量 |
|---|---|---|---|
| 1 | 清掉鸿蒙热路径 `lock().unwrap()`（≥18 处），因为 `panic='abort'` 下任何中毒即整机 abort | P0-1 | M |
| 2 | `detach`/`attach` 与渲染线程解耦（try_lock + 延迟销毁 + 缩短锁临界区） | P0-2, P2-c | M |
| 3 | 输出 buffer 加 `GetCapacity` 校验；输入 buffer 的 3 条 bail 路径必须先归还 | P1-1, P1-2 | S |
| 4 | `-Check` 前置条件改硬失败；CI 跑一次真链接；README 的"几百毫秒"改为实测口径 | P1-3 | M |
| 5 | `initCore` 移出 `onCreate` 主线程路径 | P1-4, P2-k | M |
| 6 | 日志：入队 debug 降 trace/节流；`KeepLogFiles` 降到 7；`debugLog` 加开关 | P2-g/h, P3-e | S |
| 7 | 渲染循环帧率上限 + 空闲轮询间隔 | P2-l | M |
| 8 | startup 预算改为窗口共享（消除 9s 阻塞） | P2-b | M |
| 9 | 删 `mainSetOptions` 导出（107→106，三层同改） | P2-i | S |
| 10 | `blit` 抽独立 crate + 补边界用例；`surface`/`lib` 补最小单测 | P3-2 | M |

---

## 六、确认度汇总

- **已核实（源码/配置/脚本层面可直接断言）**：§2 全部数字、项 1 正面结论、项 2 的 panic 计数与 `panic='abort'`、项 3 的锁序与队列上限、项 4 的解码器生命周期、项 5 的边界处理、项 6 的日志配置与敏感信息、项 7 的三层数字与参数校验、项 9 的 profile 配置、P1-1/P1-2/P2-a/b/e/g/h/i/j、P3 全部。
- **静态推断（需真机或完整交叉编译环境才能定性）**：P0-2（锁内图形调用是否真会无限阻塞）、P1-3 的实际构建耗时、P1-4 的 `initCore` 耗时、P2-b（9s）在真实 codec 上的触发率、P2-d 的分配抖动幅度、P2-l 的实际功耗、P2-e 是否需要 Flush、音频路径的实机行为。
- **明确未做**：真机验证（`hdc` 不可用）、二进制级检查（无 `.so`）、类型检查（无 cargo/NDK，错误原文见 §2.2）、`.so` 体积复核（16.2MB 未验证）。

---

*本报告只读产出，未修改任何源文件，未执行 git 提交。*
