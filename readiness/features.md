# 功能完成度与真机缺口审计（对标 RustDesk 移动端）

- 仓库：`D:\Users\USER220350\DevecostudioProjects\rustdesk-ohos`
- 审计时间：2026-12-02（采样时区 Asia/Singapore）
- 审计方式：**只读源码**。`hdc list targets` 返回 `[Empty]`（无设备），因此**本轮没有任何真机结论**；凡未在代码里闭合的链路，一律标「需真机」而不是「通过」。
- 逐条判定口径：**以代码为准，不以文档为准**；文档与代码冲突时以代码为事实，并在第六节列出冲突。
- 证据格式：`文件路径:行号`（行号为抽样时该文件实际行数下的行号；`FileTransferPage.ets` = 865 行，`RemoteSessionPage.ets` = 2997 行，`native/src/lib.rs` = 1147 行）。

---

## 0. 功能完成度结论

| 层 | 功能项（按 `FEATURE_PARITY.md` 自己的清单） | 代码已闭合 | 完成度 | 一句话 |
|---|---|---|---|---|
| 会话内（桌面控制） | 46 项（画面/画质 7、缩放 6、输入 9、选项 14、动作 9+2 不适用 = 44+2） | 44/46 | **≈95%** | 功能面基本齐，但「本轮改动」几乎全未真机回归；平移（缩放后拖动）确定没有 |
| 文件传输 | 双栏（实际单栏）浏览器 + 9 个桥接 API | 界面骨架在，链路**断 3 处** | **界面 ~85%，可用 0%** | **会话从不 `sessionStart`，页面必然停在「正在读取远端目录…」**；冲突/上传/目录删除/本地选文件全缺 |
| 音频 | Mute（播放） | 0 | **0%** | ohos 上两个 `start_audio` cfg 分支互斥，都不存在；帧仍在解码后被丢弃 |
| 另开会话（Terminal / TCP 隧道 / 相机） | 3 类 | 0 | **0%** | 桥接的 `sessionAddSync` 已经支持这些连接类型标志，只差包装 + UI |
| 非会话能力（地址簿/主题/i18n/局域网/折叠屏适配） | — | 大部分 | **≈85%** | i18n 已资源化（仅中/英两种）、局域网发现在；缺语言切换、更新检查、地址簿共享 |

**总体（按原版移动端功能面加权）≈60%。如果只算「远程桌面会话内」，≈95%；如果按「能不能用文件传输 / 有没有声音」这两条最常被用户先碰的功能算，≈25%。**

一句话结论：**会话内那一层基本做完了，但「另开会话」这一层里唯一写了 UI 的文件传输，因为一处接线遗漏（没有调用 `sessionStart`）整体不可用；音频是硬缺；平移画面是硬缺。文档（HANDOFF / AUDIO_AND_FILE_TRANSFER）关于文件传输的结论已经整体过期，必须按本文档更正。**

---

## 1. 最关键的 5 条

| # | 缺口 | 级 | 关键证据 | 后果 |
|---|---|---|---|---|
| 1 | **文件传输会话从未 `sessionStart`**：页面只 `addFileTransferSession`，不启动连接，`io_loop` 从不被 spawn | **P0** | `entry/src/main/ets/pages/FileTransferPage.ets:194`（只 add）；`native/src/lib.rs:913-934`（只 `session_add_sync`）；`core/src/flutter.rs:1339-1418`（add 不启动）、`:1588-1605`（只有 `session_start_ohos` 才 spawn `io_loop`）；对照 `RemoteSessionPage.ets:629,637` 是 add+start 两步 | 文件传输页面打开后**永远停在「正在读取远端目录…」**，9 个桥接 API 一个都走不到；这正是 `DEVICE_TESTS.md:75` 预告的症状，但被归因成「对端没发 home」 |
| 2 | **同名文件冲突确认零处理**：核心推 `override_file_confirm` 等人回话，页面不认这条事件，且 `confirmOverrideFile` 全仓库零调用 | **P1** | `core/src/flutter.rs:840-859`（推事件）；`core/src/client/io_loop.rs:1801-1808`（没有默认策略就等前端）；`FileTransferPage.ets:262-287`（只认 4 种事件名）；`platform/RustDeskBridge.ets:970`（包装存在、无人调用） | 只要目标同名，传输**永久挂起**，且没有取消入口（`sessionCancelJob` 根本没导出，`core/src/flutter_ffi.rs:805-809`） |
| 3 | **上传/本地操作把「对端分隔符」当成自己的分隔符**：Windows 对端时本地源路径被拼成 `/sdcard/x\y` | **P1** | `FileTransferPage.ets:498`（上传源路径用 `peerIsWindows()`）、`:570`（本地删除）、`:593`、`:596`（本地重命名/新建目录）；对照 `:449` 进入目录用的是路径自己的分隔符（正确） | 唯一连过的对端就是 Windows（`HANDOFF.md:80`）⇒ **上传必失败、本地重命名/删除/新建目录必失败** |
| 4 | **音频在 ohos 上结构性缺失，且白耗 CPU**：`linux&&!ohos` 与 `!linux` 两个 cfg 分支在 ohos 上同时被排除；`handle_format` 里启动调用又被 `not(ohos)` 关掉，帧照样解码后丢弃 | **P1** | `core/src/client.rs:2189-2190`、`:2219-2220`（两个互斥分支）、`:2284-2285`（启动调用被 cfg 关掉）、`:2294-2341`（`2296`/`2300`/`2309`/`2330`/`2333` 全被排除）；`core/src/client/io_loop.rs:2125-2131`（除非开 disable-audio，音频帧仍被送进解码线程） | 用户听不到声音；且没开「禁用音频」时，对端码流 + opus 解码开销白花（与 `HANDOFF.md:41` 的「空闲耗电应更低」目标相反） |
| 5 | **平移画面（缩放后拖动）确定没有**：核心只有 `set_display_mode` / `set_display_scale`，画面位置由 `ViewRect::new` 居中计算，没有任何偏移量接口 | **P1** | `native/src/blit.rs:57-86`（`ViewRect::new` 只接受 `scale`，`70-71` 硬编码居中）；`native/src/surface.rs:590-611`、`:618-635`；`native/src/lib.rs:714`、`:723-725`（导出只有 2 个 video 设置函数）；`core/src/flutter_ffi.rs` 全文无 `offset/pan`（`grep` 结果仅命中无关行） | 捏合/自定义放大后**只能看中心一块**，放大的实际价值接近于 0；`FEATURE_PARITY.md:146-161` 的判断是对的，但用户会当成 bug 报 |

> 补充：还有一条与 #1 同源、会让人误判「文件传输被修好了」的坑 —— **从文件传输入口弹密码框，输完密码进的是桌面会话**：`Index.ets:534-548`（`beginFileTransfer` 走 `openPasswordDialog`）vs `Index.ets:583`、`:587`（`handlePasswordVerified` 无条件 `setSessionOpen(true)`）。这是 P1，见 `P1-3`。

---

## 2. P0（功能整体不可用，必须修）

### P0-1 文件传输开会话少了 `sessionStart`，功能 100% 打不开

- **现状（已核实，静态）**
  - 页面 `aboutToAppear → openSession()` 只做两件事：生成 v4 session id、`addFileTransferSession(...)`；`FileTransferPage.ets:161-170`（`aboutToAppear`）、`:187-214`（`openSession`），`sessionId` 与 add 在 `:194`。
  - 桥接层 `addFileTransferSession` 只透传 `sessionAddFileTransfer`（`platform/RustDeskBridge.ets:874-881`），Rust 侧只调 `session_add_sync(..., is_file_transfer=true, ...)`（`native/src/lib.rs:914-934`）。
  - 核心里 `session_add` **只登记会话、不启动**（`core/src/flutter.rs:1339-1418`，末尾只有 `sessions::insert_session`）；真正 spawn `io_loop` 的是 `session_start_ohos`（`core/src/flutter.rs:1588-1605`，`OHOS_STARTED_SESSIONS.insert` → `io_loop(session, round)`）。
  - 全仓库只有桌面会话页调用了 `sessionStart`：`RemoteSessionPage.ets:18`（import）、`:637`（调用，`:629` 是 `sessionAdd`）；`FileTransferPage.ets` 的 import 列表（`:8-12`）里没有它，`grep sessionStart` 在 `entry/src/main/ets` 只命中 `RustDeskBridge.ets:98/553-554` 与 `RemoteSessionPage.ets:18/637`。
  - 事件侧对应：没有 `io_loop`，就不会有 `peer_info`（`core/src/flutter.rs:930-945`）和 `file_dir`（`:793-818`），页面的 `peerPlatform` 与首屏列表都无从获得。
- **影响**：文件传输**整体不可用**（不是「部分功能弱」，是一条都走不通）。因为 `addFileTransferSession` 返回空串（成功），页面只显示「正在读取远端目录…」，用户得不到任何错误，误判为「对端慢」。
- **建议**：在 `openSession()` 里 add 成功后立刻 `sessionStart(this.sessionId, this.targetId)`（照 `RemoteSessionPage.ets:637` 的写法，检查返回值并 `fail()` 出真实错误）。同时补一条 `DEVICE_TESTS` 断言：「add 返回空串后必须再 start，且开始收到 `peer_info`」。
- **工作量**：**S**（1 行 + 错误分支 + 1 条测试）。

---

## 3. P1（关键路径必坏 / 用户必然会碰到的功能残缺）

### P1-1 冲突（覆盖/跳过）确认没有消费方：同名文件传输永久挂起

- **现状（已核实，静态）**
  - 核心在「目标已存在且没有默认覆盖策略」时，**不自己决定**，而是推事件等前端回答：`core/src/client/io_loop.rs:1773-1808`（`NeedConfirm` 且 `overwrite_strategy == None` → `handler.override_file_confirm(id, file_num, path, is_upload, is_identical)`），事件名与字段：`core/src/flutter.rs:840-859`（`"override_file_confirm"`，含 `read_path` / `is_upload` / `is_identical`）。
  - 回答通道存在但**无人调用**：`platform/RustDeskBridge.ets` 里 `confirmOverrideFile(...)` → `native.sessionSetConfirmOverrideFile`（`RustDeskBridge.ets:970`），而 `FileTransferPage.ets:8-12` 的 import 列表里没有它，`grep confirmOverrideFile` 在 ArkTS 侧零调用。
  - 页面的事件分派只认 4 个名字：`peer_info` / `file_dir` / `job_progress` / `job_done` / `job_error`（`FileTransferPage.ets:274-286`），`override_file_confirm` 落到 `else` 被静默丢弃。
  - 连带：**没有取消**。`sessionCancelJob` 只存在于核心（`core/src/flutter_ffi.rs:805-809`），未导出到 `native/src/lib.rs`（107 个导出里无 `sessionCancelJob`，见 `native/src/lib.rs` 的 `#[napi(js_name=...)]` 全集）。因此挂起后除了关页面没有别的路。
- **影响**：最常见的场景（传一个已存在的同名文件、或往已有目录里传）**卡死且不可取消**；用户只能退页面，而退页面 `aboutToDisappear → sessionClose`（`FileTransferPage.ets:172-179`）会把整个会话关掉，无任何说明。
- **建议**：`handleEvent` 增加 `override_file_confirm` 分支 → `$r` 文案对话框（覆盖 / 跳过 / 全部覆盖（`remember=true`）），调用 `confirmOverrideFile(...)`；同时导出 `sessionCancelJob` 并在进度区加「取消」。
- **工作量**：**M**（对话框 + 3 个分支 + 桥接补 1 个导出 + 真机验证）。

### P1-2 上传与本地侧操作使用了「对端分隔符」，Windows 对端必坏

- **现状（已核实，静态）**：`joinPath(dir, name, windows)` 的第三个参数决定分隔符（`FileTransferPage.ets:83-92`）；而 `peerIsWindows()` 读对端平台（`:522-524`，数据来自 `peer_info.platform`，`core/src/flutter.rs:930-945`）。
  - 上传（`side === LOCAL`）时，**源路径**也用对端分隔符：`:498`（`joinPath(this.path, entry.name, this.peerIsWindows())`），紧接 `:499` 才是目标路径（那一处用对端分隔符是对的）。
  - 本地删除：`:570`；本地重命名：`:593`；本地新建目录：`:596` —— 全部用 `windows = this.peerIsWindows()`。
  - 对照：只有「进入子目录」用的是路径自己的分隔符（`:449`，`this.separatorOf(this.path) === '\\'`），是正确的写法。
- **影响**：对端是 Windows 时（本仓库唯一验证过的对端类型，`HANDOFF.md:80`），本机路径被拼成 `/data/app/.../dir\file.txt`：`sessionSendFiles` 的本地读分支直接 `FilePath(PathBuf::from(&path))`（`core/src/client/io_loop.rs:690-699`）打不开 → `job_error`；本地 `remove_file/create_dir/rename_file` 同理（`:954-998`）→ 失败。**上传、本地改名、本地删除、本地新建目录全部失效**。
- **建议**：本侧路径一律用本机分隔符（`'/'`），只有「发给对端的目标路径」才用 `peerIsWindows()`；把 `joinPath` 拆成 `joinLocalPath()` / `joinPeerPath()` 两个函数，避免再次混淆。
- **工作量**：**S**（4 处调用点 + 顺手把命名体现「谁的路径」）。

### P1-3 从文件传输入口过密码，落进的是桌面会话

- **现状（已核实，静态）**：`beginFileTransfer(targetId)` 在没有已存密码时打开同一个密码框（`Index.ets:534-548`，`:544`）；而密码框回调 `handlePasswordVerified(password, remember)` **无条件** `setSessionOpen(true)`（`Index.ets:573-589`，`583`/`587` 两处）。`Index` 里没有「这次密码是为文件传输」的标记（`isInFileTransfer` 只在 `setFileTransferOpen` 里被写，`:522-526`）。
- **影响**：对端需要密码时，用户点「文件传输」→ 输密码 → **进入远程桌面**而不是文件传输；用户会认为「文件传输点了没反应/进了别的地方」。会话会先关（`Index.ets:633-638` 里 `setSessionOpen(false)` 再 `beginFileTransfer`），所以看起来像跳错页面。
- **建议**：加 `pendingFileTransfer` 标志（或把「密码框回调」改成回放一个 `() => void` 的续体），`handlePasswordVerified` 里按标志走 `setFileTransferOpen(true)`。
- **工作量**：**S**。

### P1-4 本地栏只能看 App 私有目录；`FilePickerBridge` 零调用 ⇒ 传不了手机里的文件，下载也拿不出来

- **现状（已核实，静态）**
  - 本地侧起点写死为 `getHomeDir()`（`FileTransferPage.ets:203`），即核心的 `fs::get_home_as_string()`（`core/src/flutter_ffi.rs:1772-1773` → `native/src/lib.rs:546`）；在 ohos 上这就是 App 自己的数据目录（`HANDOFF.md:1052-1053` 说明地址簿也落在那里）——**不是用户的「文件/下载/相册」**。
  - 页面没有路径输入框、也没有文件选择器：`DocumentViewPicker` 的封装写好了但**全仓库零调用**（`platform/FilePickerBridge.ets:16-25`（`pickFiles`）、`:28-38`（`saveFile`）；只在 `EntryAbility.ets:10,30,43` 被构造，`grep FilePickerBridge` 无其它命中）。
  - 而文档把「走 FilePicker 所以不需要高等级权限」当成结论（`AUDIO_AND_FILE_TRANSFER.md:53-58`）——**权限结论对，但代码没走这条路**。
- **影响**：用户既**不能上传手机里的一张照片/一个文档**（页面里根本选不到），也**不能让下载的文件出现在「下载/文件」里**（只能落在 App 私有目录，用系统文件管理器看不到）。这两条是「文件传输」在手机上的核心用途，属于**缺失会被吐槽**。
- **建议**：本地栏首屏用 `DocumentViewPicker` 选一个目录/多选文件作为「上传源」；下载完成提供「另存到」`DocumentSaveOptions`；私有目录保留为默认暂存区。权限仍不需要 APL 升级（`@ohos.file.picker` 返回用户授权 URI）。
- **工作量**：**M**（picker 接线 + URI→路径映射 + 真机验证沙箱/URI 行为）。

### P1-5 目录删除只做了第一步：扫描完没人逐文件删除

- **现状（已核实，静态）**
  - 页面删除目录只调 `removeDirAll(...)`（`FileTransferPage.ets:571-575`），然后什么都不做。
  - 核心：`RemoveDirAll` 对远端只发 `ReadAllFiles` 请求并插入 `RemoveJob`（`core/src/client/io_loop.rs:905-919`），**不自己开始删**；列表回来后 `handle_job_status` 只有在 `job.no_confirm == true` 时才推进到下一个 `RemoveFile`（`:499-518`）。
  - 置位 `no_confirm` 的入口 `Data::SetNoConfirm` 只能由 `file_trait` 的 `set_no_confirm/confirm_delete_files` 发（`core/src/client/file_trait.rs:97-109`），而这两个方法在 `feature = "flutter"` 与 `target_env = "ohos"` 下**被 cfg 编译掉**（`:91-96`、`:101-106`）。Flutter 侧的 `confirm_delete_files` 实现也是空函数（`core/src/flutter.rs:838`）。
  - 桥接也没有导出任何「确认删除」入口（107 个导出里只有 `sessionRemoveDirAll`，`native/src/lib.rs:1008-1015`）。
- **影响**：**删除目录在远端/本地都不会真正发生**（只拿到一份扫描列表，甚至会把这份列表当成新目录内容显示，因为扫描结果走 `update_folder_files` → `file_dir`，`core/src/flutter.rs:793-818`，而页面 `applyRemoteListing` 会把它当成当前目录刷新，`FileTransferPage.ets:296-308`）。
- **建议**：二选一：(a) 桥接补一个 `sessionRemoveFilesBatch`/直接复用 `sessionRemoveFile` 循环（页面拿到 `file_dir` 后逐个 index 发 `removeFile`）；(b) 在 ohos 构建里放开 `set_no_confirm` 的 cfg 并导出。优先 (a)，不动核心。
- **工作量**：**S–M**（页面侧循环 + 真机验证目录递归）。核实状态：**逻辑已核实，实际行为需真机**。

### P1-6 音频：ohos 上没有输出分支（真阻塞），且帧仍在解码后丢弃

- **现状（已核实，静态）**
  - 分支互斥，逐行证据：
    - `core/src/client.rs:2189-2190` `#[cfg(all(target_os = "linux", not(target_env = "ohos")))] fn start_audio(...)` —— PulseAudio 路径；ohos 上 `target_env = "ohos"` ⇒ 被排除。
    - `core/src/client.rs:2219-2220` `#[cfg(not(target_os = "linux"))] fn start_audio(...)` —— cpal 默认设备路径；ohos 上 `target_os = "linux"` ⇒ 被排除。
    - 结论：**ohos 上 `start_audio` 一个都不存在**（不是「有但没用」，是类型里也没有）。
  - 结构体字段同样被 cfg 分成两套：`core/src/client.rs:2050-2064`（`simple` 只在 `linux&&!ohos`；`audio_buffer/audio_stream/device_channel/ready` 只在 `!linux`）。
  - 启动调用被单独关掉：`core/src/client.rs:2284-2285`（`#[cfg(not(target_env = "ohos"))] allow_err!(self.start_audio(f))`，注释 `2280-2283` 自己写明「解码后丢弃」）。
  - 消费侧：`handle_frame` 的早退与写入块也都在被排除的分支里（`2296`、`2300`、`2309-2332`、`2333-2338`），所以 on ohos 是**解码 → 无事可做**。
  - 但音频帧仍会被送进解码线程：`core/src/client/io_loop.rs:2125-2131`（只在 `disable_audio.v` 为真时丢弃）；解码线程无条件起：`core/src/client.rs:3936-3961`。而「请求音频」是默认行为（登录请求只在 `get_toggle_option("disable-audio")` 为真时才声明禁用，`core/src/client.rs:3216-3218`）。
  - 选项侧只有开关、没有真静音：`core/src/client.rs:3022-3024`（`disable-audio` 切换），ArkTS 侧只有选项名与标签：`RemoteSessionPage.ets:121`、`:2065`；`RemoteSessionPage.ets` 里没有独立的「Mute/音量」按钮（原版工具条有）。
- **影响**：**听不到远端声音**（`FEATURE_PARITY.md:101` 判断正确）。另外：没开「禁用音频」时，每会话都在白吃 opus 解码与网络带宽，与 `HANDOFF.md:41` 的「降低空闲耗电」目标相反。
- **是否阻塞上架**：**若上架宣传不含「音频播放」则不阻塞**；但用户期望值高（RustDesk 桌面/移动端默认有声），首次体验会被当成 bug。建议至少在无输出路径期间**在 ohos 上默认 `disable_audio = Yes`**（1 行 cfg），把白耗与「以为坏了」同时消掉。
- **建议**：见第 8 节两条实现路径与工作量。
- **工作量**：**L**（含真机验证），其中先把「ohos 默认不请求音频」是 **S**。

### P1-7 双指滚动在触摸模式下被吞掉（代码与 3 份文档相反）

- **现状（已核实，静态）**
  - 触摸（默认）模式：`fingersDown >= 2 || twoHeld` 分支对 `Move` **只标记 `twoMoved` 就 return**，不滚轮、不点击（`components/VideoSurface.ets:817-842`，`824-827` 是 Move 分支）。
  - 只有 **trackpad（鼠标）模式**才在 `Move` 里滚：`VideoSurface.ets:498-506`（`handleTrackpad` 内，`fingersDown > 1` → `accumulateScroll`）。
  - 双指 `PanGesture` 已被明确删除（`GESTURES.md:67-71`），手势集里只剩 `PinchGesture(fingers:2)`：`VideoSurface.ets:328-341`；单指 pan 在 `RemoteSessionPage.ets:1680`。
  - 三份文档都说「双指移动 = 滚动」：`GESTURES.md:17,19`、`HANDOFF.md:59`（「双指仍可滚动」）、`VideoSurface.ets:321`（注释「two fingers move → scroll」）、`DEVICE_TESTS.md:41-45`（#1 专门要测这条）。
- **影响**：两指上下滑**什么都没发生**（`DEVICE_TESTS.md` #1 必失败）；用户会以为「双指手势坏了」，而单指滚动又要先超过 8vp 才转滚。属**缺失会被吐槽**类。
- **建议**：在 `fingersDown >= 2` 分支的 `Move` 里补一次 `accumulateScroll`（与三指分支 `:777-779` 同样的写法），但要保证捏合期间不重复计（用 `pinchInProgress` 门控，页面已有该状态）。仅此一处的改动。
- **工作量**：**S**，必须真机（多指）。

### P1-8 平移画面：核心没有偏移量接口（已核实），放大的价值基本为 0

- **现状（已核实，静态）**：见第 1 节 #5 的证据。补充两点：
  - 绘制位置完全由 `ViewRect::new(src_w, src_h, dst_w, dst_h, scale)` 决定，内部 `off_x = (dst_w - view_w)/2`、`off_y = (dst_h - view_h)/2`（`native/src/blit.rs:70-71`），**没有第三个位置参数**。
  - 导出面只有 `videoSetDisplayMode`（`native/src/lib.rs:714`）与 `videoSetDisplayScale`（`:723-725`）；`core/src/flutter_ffi.rs` 里没有 display 的 offset/pan 函数（`grep offset|pan|scale` 在该文件只命中无关行 `:2576-2577`）。
  - ArkTS 侧也没有任何「拖动改变画面偏移」的尝试：`RemoteSessionPage.ets:1764-1767`（捏合只用 `.scale()` 预览）、`:1810`（光标层同一变换）；页面文档本身写明「缩放后两指拖动没有任何效果」（`FEATURE_PARITY.md:161`）。
- **影响**：放大后只能看中心；1:1 或 fill 模式下用户看不到其余部分（fill 会裁掉溢出，`:627-629`）。**「缩放」做了一半**。
- **建议**：两条路，按性价比选 1：
  1. **给渲染器加偏移**（推荐）：`ViewRect` 增加 `pan_x/pan_y`（`native/src/blit.rs:57-86`），`surface.rs` 增加 `set_display_pan(x,y)`（`native/src/surface.rs:191-197` 旁边），`native/src/lib.rs` 增 `videoSetDisplayPan`，ArkTS 侧 `RemoteInput.desktopRect`（`platform/RemoteInput.ets:76-78` 的映射）与光标层同步；捏合后单指/双指拖动只更新 pan，不改 scale。**M**（核心改动小，映射与手势要小心）。
  2. 自己写渲染器（放弃核心渲染）——**L** 且降低低延迟/硬解收益，不建议。
- **工作量**：**M**（路径 1），必须真机。
- **上架判定**：**可以没有，但会很显眼**（用户第一件事就是放大）；建议路径 1 补齐。

---

## 4. P2（明显缺口 / 文档误导导致误判）

### P2-1 三项「核心没有 FFI」的结论是错的（Elevation / OS Password / Block input）

- **现状（已核实，静态）**
  - Elevation：核心有两条 FFI —— `core/src/flutter_ffi.rs:908-917`（`session_elevate_direct`、`session_elevate_with_logon`）。
  - OS 密码：`core/src/flutter_ffi.rs:721-725`（`session_input_os_password`）。
  - Block user input：核心把它做成了**选项通道**，不是独立 FFI —— 客户端置位 `core/src/client.rs:3070-3073`（`block-input` / `unblock-input`），随登录/杂项选项发给对端（`:3135-3139`），回执事件 `core/src/flutter.rs:1059-1063`（`update_block_input_state`），对端权限侧 `core/src/client/io_loop.rs:1966-1969`。
  - 三者**都没有导出到 napi**：`native/src/lib.rs` 的 107 个 `js_name` 里没有任何 `Elevate` / `OsPassword` / `block` 名字（实测集合里只有 `sessionGetDisplaySize/sessionGetIsRecording/sessionIsMultiUiSession/videoSetDisplayScale` 命中这几个关键词）。
  - 文档结论：`FEATURE_PARITY.md:138-139`、`DEVICE_TESTS.md:100` 都写「核心没有对应 FFI / 只对 Windows 对端有意义」。**前半句错，后半句对。**
- **影响**：三项被误判成「要改核心」，于是没做；实际是 **`native/src/lib.rs` 补 3 个 `#[napi]` 包装 + ArkTS 补 2 菜单项**的事。Elevation 对 Windows 对端的 UAC 场景是刚需；Block input 是「远端在开会/演示时我别乱动」的常见诉求。
- **建议**：补 `sessionElevateDirect` / `sessionElevateWithLogon` / `sessionInputOsPassword` 三个导出；Block input 不需要新导出，用已有的 `sessionToggleOption('block-input')`（`RustDeskBridge.ets` 已有 `sessionToggleOption` 包装），再监听 `update_block_input_state` 显示状态即可。
- **工作量**：**S**（Elevation+OS 密码：3 个包装 + 1 个对话框；Block input：1 个选项 + 1 个状态）。核实状态：**FFI 存在已核实；对端行为需真机（且需要 Windows 对端 + 有 UAC 的场景）**。
- **上架判定**：**可以没有**（仅 Windows 对端有效，且属进阶功能），但成本低、建议补。

### P2-2 文件传输的错误信息被丢弃（用户只看到通用文案）

- **现状（已核实，静态）**：`addFileTransferSession` 失败只显示 `app.string.files_error_open`（`FileTransferPage.ets:195-198`、`:210-213`）；而核心对「文件传输不允许 / 对端没有控制台用户」等场景是走 `on_error` → `msgbox` 事件（`core/src/ui_session_interface.rs:1807-1811` 的原文：`"No active console user logged on, please connect and logon first."`；`msgbox` 推送见 `core/src/ui_session_interface.rs:1729`、`:1782`）。页面的事件分派不认 `msgbox`（`FileTransferPage.ets:274-286`），所以**核心的真实原因被静默丢掉**。
- **影响**：用户看到「无法打开文件传输」，不知道是「对端没登录桌面」还是「对端不允许文件传输」还是「密码错」。这也是 #P0-1 长期没被发现的原因之一。
- **建议**：`handleEvent` 加 `msgbox` 分支（`type === 'error'` 时显示 `text`），或至少在 `openSession` 失败后读 `getLastError()`（`RustDeskBridge.ets` 已有 `getLastError()` → `mainGetError`）。
- **工作量**：**S**。

### P2-3 会话断开 / 无响应时文件传输页无感（busy 永不复位、无超时、无重连）

- **现状（已核实，静态）**：`askRemote` 置 `busy = true` 后**只能**靠 `file_dir` 事件复位（`:354-360` 置位；`:306` 唯一复位点），`fail()` 也会复位（`:245-248`），但会话死掉时两条都不会发生。全页只有 `POLL_MS = 200` 的事件轮询（`:18`、`:163-165`），没有心跳检查、没有 `sessionClose` 之外的任何状态判断；页面也没有「重连」按钮。
- **影响**：对端关闭/网络断 → 页面永远显示「正在读取远端目录…」，传输按钮因 `!busy` 条件永久禁用（`:847`），只能退回列表页。`DEVICE_TESTS.md:82`（#20「断线（关掉对端）→ 界面不卡死」）预期会失败。
- **建议**：加「N 秒无 `file_dir`/`job_*` 事件则显示『连接可能已断开』+ 重试按钮」；`onExit` 时若有进行中 job，提示「传输中，确定离开？」。
- **工作量**：**S–M**。

### P2-4 进度只有「第几份 + 已传字节」，没有总量 ⇒ 没有进度条（且文档说这是刻意的）

- **现状（已核实，静态）**：`job_progress` 事件字段为 `id/file_num/speed/finished_size`（`core/src/flutter.rs:861-872`），**不含总量**；页面据此拼 `"N  <size>"`（`FileTransferPage.ets:326-338`），并在注释里说明「宁可不画也不画一条会撒谎的条」（`:819-822`）。
- **影响**：用户无法判断「还剩多久/还剩多少」，传大文件时体验差；这是原版有、这里没有的可视化。
- **建议**：不动核心的话，可在 `job_progress` 里补 `total_size`（核心 `TransferJob` 有 `total_size()`，`core/src/client/io_loop.rs:727-733` 发送 `new_receive` 时就在用），**这是 S 的核心改动**，比在 UI 里编分母安全。
- **工作量**：**S（核心）+ S（UI）**；需真机。

### P2-5 地址簿/设备卡片上没有「文件传输」入口，只能先进桌面会话再从菜单进

- **现状（已核实，静态）**：唯一入口是会话页操作菜单的 `files` 项（`RemoteSessionPage.ets:2800-2807` → `onFileTransfer`），由 `Index.ets:633-638` 关掉会话再开传输页。地址簿的设备菜单只有「重命名/备注/连接」三项（`AddressBookTab.ets:881-901`）；首页设备卡片明确传空菜单（`components/PeerCard.ets:100`，注释 `:14-16`「home page's trailing menu is empty」）；`RemoteTab.ets:291-298` 的注释还写着「传输文件按钮已移除，因为没有 UI」——**这段注释已过期**（UI 已在 `FileTransferPage.ets`，正是本任务要纠正的矛盾）。
- **影响**：用户想传文件必须先看一遍远端桌面（多一次连接、多一次密码、多一次关闭），这是原版没有的绕路。原版在移动端 peer 卡片/长按菜单里就有「Transfer file」。
- **建议**：`AddressBookTab.peerMenu` 与首页卡片菜单加「传输文件」→ `Index.beginFileTransfer(id)`（`Index.ets:534` 已经是通用入口，只需暴露给两个 tab）。
- **工作量**：**S**。

### P2-6 文档 ↔ 代码矛盾清单（详见第 6 节）

- **现状**：至少 10 处（文件传输状态 3 处、ffi 结论 2 处、i18n 1 处、双指滚动 3 处、桥接数量与行数 3 处）。
- **影响**：直接导致本任务的疑问「文件传输到底做了没」；也导致 `DEVICE_TESTS` 里对 #13 的症状给出了错误归因。
- **建议**：以本文档为准批量更正（第六节已给出「改成什么」）。
- **工作量**：**S**（纯文档）。

### P2-7 语言：只有中文(base)+英文，其它系统语言显示中文；且没有语言设置项

- **现状（已核实，静态）**：资源只有 `entry/src/main/resources/base/element/string.json`（**base 是中文**，实测 `"tab_remote": "远程"`）与 `en_US/element/string.json`（英文），键数 244 vs 243；没有 zh_CN/其它 locale 限定词目录。设置页没有语言项（`SettingsTab.ets` 里的字符串全集只有账户/服务器/主题/版本 22 个键）。核心自带 ~50 个语言表（`core/src/lang/*.rs`），但无 Flutter 前端消费。
- **影响**：日语/德语/俄语系统的用户看到中文界面（base 回退）。原版移动端有语言设置。
- **建议**：短期把 base 改成英文、中文放 `zh_CN`（1 次资源目录调整，S）；中期加语言设置 + 用核心的 `translate`（`RustDeskBridge.ets:587` 已有包装）。
- **工作量**：**S**（切换 base/zh_CN）；**M**（语言设置项 + 全量回归）。

### P2-8 设置页缺原版移动端的大量条目

- **现状（已核实，静态）**：设置页只有 4 组（账户、服务器、主题、版本信息）——`SettingsTab.ets` 的 `app.string.settings_*` 键：`settings_account/account_hint/account_none/account_signed_in/arch/arch_value/bridge_version/build/core_version/display/logout/server/system/theme/theme_dark/theme_light/theme_system`。缺：画质默认值/编解码器偏好、局域网发现开关、音频、无密码远程/允许 IP 直连、自动更新、隐私模式默认、我们自己的「性能监视」持久化项等。
- **影响**：进阶用户无法配置；但「默认值基本合理」所以不算阻塞。
- **建议**：按原版 `setting_widgets.dart` 的 `otherDefaultSettings()` 逐条补（对照 `FEATURE_PARITY.md:4` 声明的基准）。
- **工作量**：**M**。
- **核实状态**：**原版基准文档提到的 `flutter/lib/common/widgets/setting_widgets.dart` 在仓库中不存在**（全仓库 `.dart` 文件数 = 0，无 `flutter/` 目录），所以本节「原版有哪些设置项」依据是**文档声明**（`FEATURE_PARITY.md:4`）而不是上游代码，无法逐项比对。

---

## 5. P3（可接受缺失 / 低优先）

| # | 项 | 现状与证据 | 建议 | 工作量 | 判定 |
|---|---|---|---|---|---|
| P3-1 | 更新检查 | 核心有 `main_get_software_update_url`（`core/src/flutter_ffi.rs:1768`），未导出；ArkTS 无任何 update 入口（`SettingsTab` 无相关键） | 上架后走应用市场更新即可 | S | **可接受缺失** |
| P3-2 | 会话记录 / 录屏 / 审计 | `sessionGetIsRecording` 导出了（107 名单内）但没有 UI 消费；`session_record_screen`（`core/src/flutter_ffi.rs:310-322`）未导出；审计三件套（`:2041-2077`）未导出 | 保持缺失 | M | 可接受 |
| P3-3 | 首次启动引导 / 权限说明 | 无 onboarding 页（`Index.ets` 首屏即列表） | 上架前建议 1 页（设备 ID/服务器/权限三句话） | S | 可接受但建议 |
| P3-4 | 地址簿共享 / 只读 | `AccountService.ets` 无共享地址簿逻辑 | 保持缺失 | L | 可接受 |
| P3-5 | 快捷键映射编辑 | 无（`keyboard.rs` 有映射，UI 无编辑） | 保持缺失（移动端少用） | M | 可接受 |
| P3-6 | 原版「对端是安卓」的 Back/Home/Apps/音量/电源 | ArkTS 无发送路径；核心只有 `ControlKey::VolumeMute/VolumeUp/VolumeDown` 的映射（`core/src/ui_session_interface.rs:1016-1018`），Back/Apps/Power 无对应 | 等有 Android 对端再说 | M | 可接受（本项目只连过 Windows） |
| P3-7 | 死代码 / 陈旧代码注释 | `RemoteTab.ets:291-298` 注释（说没 UI）、`STRUCTURE.md:21,26,55`（`109=109=109`、行数）、`FEATURE_PARITY.md:102`（证书限制） | 随文档修订一起清 | S | 可接受 |

---

## 6. 文档声明 ↔ 代码证据 ↔ 真实状态（双向对照）

### 6.1 文档说「没有/未做」，代码其实有

| 文档声明 | 代码证据 | 真实状态 | 应改成 |
|---|---|---|---|
| `HANDOFF.md:12`「文件传输（**桥接已就绪，缺界面**）」 | `pages/FileTransferPage.ets`（865 行，完整单栏浏览器：路径栏、侧切换、列表、重命名/删除/新建、进度、错误文案）；`Index.ets:34,118,615-625`（导入/状态/挂载）；`RemoteSessionPage.ets:296,2800-2807`（菜单入口） | **界面已建**，缺的是「启动会话 + 冲突 + 上传路径 + 目录删除 + 本地选文件」 | 「界面已建（865 行）、链路未闭合，见 features.md」 |
| `HANDOFF.md:212-219`「**ArkTS 侧零调用点** —— 从来没写过文件浏览器界面…`onTransferFile` 是个空函数…Progress 进度条同理」 | 同上；页面 `transfer()` 真的在调 `sendFiles`（`FileTransferPage.ets:495-504`）、`removeFile`（`:574`）、`renameFile`（`:592`）、`createDir`（`:596`）、`readRemoteDir`（`:359`）、`readLocalDir`（`:389`）；`Index.ets:619-621` 有 `onExit` | **已过期**（此段是历史记录，但被 `HANDOFF.md:12`、`:371` 当现状引用） | 标注「已过期（历史）」 |
| `HANDOFF.md:371`「未做：…文件传输（桥接已就绪、UI 未建）」 | 同上 | 已过期 | 同上 |
| `AUDIO_AND_FILE_TRANSFER.md:41-51`「**ArkTS 侧零调用点**…所以按钮被移除了」 | `FileTransferPage.ets:8-12` 的 import 就是 8 个桥接 API；按钮移除是首页 `RemoteTab.ets:291-298` 的事，会话菜单里的入口是**存在的** | 部分过期 | 「首页无入口、会话菜单有入口」 |
| `FEATURE_PARITY.md:102`「Transfer file 未开始｜**签名证书 APL normal 给不了所需权限**」 | 同文档 `:39` 已自我更正（「先前那个判断是错的」）；`AUDIO_AND_FILE_TRANSFER.md:53-58` 也说明走 FilePicker 不需要高等级权限 | **自相矛盾且结论错** | 删掉阻塞点，改「界面已建、链路未闭合」 |
| `FEATURE_PARITY.md:138-139` / `DEVICE_TESTS.md:100`「**核心没有对应 FFI**（elevation / OS password / block input）」 | 核心有：`core/src/flutter_ffi.rs:908-917`、`:721-725`；block input 走选项 `core/src/client.rs:3070-3073` + 事件 `core/src/flutter.rs:1059-1063` | **结论错**（缺的是 napi 导出，不是 FFI） | 「核心有 FFI，桥接未导出；block input 用选项通道即可」 |
| `HANDOFF.md:220-222`「`AddressBookTab` 仍有多处**硬编码中文字面量**…PLAN 的 i18n ✅ 与实际不符」 | 全 `ets` 扫描：中文只出现在**版权头与注释**里（`AddressBookTab.ets:2,584`、`RemoteTab.ets:2,234,291`、`Index.ets:2,754`、`SettingsTab.ets:2,335` 等），**无一处在 UI 字面量里** | **已过期（i18n 已资源化）** | 「i18n 已资源化，仅 base(中)+en_US」 |
| `GESTURES.md:17`「双指移动 → 上下滚动（原始触摸流）」 | 触摸模式下双指 Move 被吞（`VideoSurface.ets:817-842`）；只有 trackpad 模式滚（`:498-506`） | **与代码不符** | 见 P1-7 |
| `HANDOFF.md:59`「双指仍可滚动」 | 同上 | 不符 | 同上 |

### 6.2 文档说「有/完成」，代码其实没有或没闭合

| 文档声明 | 代码证据 | 真实状态 | 应改成 |
|---|---|---|---|
| `FEATURE_PARITY.md:143`「文件传输｜**界面已写，未验证**」 | 界面在（`FileTransferPage.ets`），但**没有 `sessionStart`**（`:194` 之后无启动）、冲突无消费方、上传路径错、目录删除不闭环 | 方向对、但**「只差验证」不成立**：还有 3 处硬缺口 | 「界面已写；链路缺 3 处接线，见 features.md P0-1/P1-1/P1-2」 |
| `FEATURE_PARITY.md:101`「Mute（音频播放）｜未开始｜核心缺 ohos 分支」 | 见 P1-6，`core/src/client.rs:2189-2190` vs `:2219-2220` | **正确**（判断、成因都对） | 保持，补一句「帧仍被解码丢弃」 |
| `FEATURE_PARITY.md:72`「选项表：Mute｜完成」 | 只有 `disable-audio` 开关（`RemoteSessionPage.ets:121`；核心 `core/src/client.rs:3022-3024`）；没有播放，谈不上静音 | **措辞不当**（同一文档 `:101` 又说音频未开始） | 改成「Mute 选项（禁用音频请求）｜完成；播放：未实现」 |
| `FEATURE_PARITY.md:144,146-161`「缩放后拖动（平移）｜未做｜核心渲染器没有偏移量」 | `native/src/blit.rs:57-86`（居中硬编码）、`native/src/surface.rs:590-635`、`native/src/lib.rs:714/723-725` | **正确**（已核实） | 保持 |
| `HANDOFF.md:103`「⚠️ **未验证**：`.scale()` 是否作用于 XComponent 的 surface」 | 变换作用在 `VideoSurface` 组件本体（`RemoteSessionPage.ets:1764-1767`），光标层同变换（`:1810`） | **仍无法核实**（需真机） | 保持「未验证」 |
| `DEVICE_TESTS.md:26`「文件浏览器导航｜**未跑**」 | 页面存在，但如 P0-1 所述根本连不上 | 「未跑」→「跑不了（未 `sessionStart`）」 | 改 |
| `HANDOFF.md:399` / `STRUCTURE.md:55`「**107 = 107 = 107**」「109 = 109 = 109」 | 实测脚本复现：`exported: 107  declared: 107  called: 107`（按 `check_bridge_surface.ps1` 的 4 条正则，含 `=> "X"` 宏展开）；`STRUCTURE.md:55` 的 109 是旧值 | `HANDOFF` 对；`STRUCTURE.md` 过时 | 更新 STRUCTURE |
| `STRUCTURE.md:21,26` 行数（`2397`/`859`） | 实测 `RemoteSessionPage.ets` = **2997**、`FileTransferPage.ets` = **865**（`AddressBookTab` = 1172、`RustDeskBridge` = 1159、`Index` = 1158、`VideoSurface` = 1007） | 过时 | 更新 |
| `AUDIO_AND_FILE_TRANSFER.md:53-58`「鸿蒙访问用户文件的标准做法是 FilePicker…凭这个 URI 就能读写」 | 结论对，但 `FilePickerBridge.ets` **零调用**（见 P1-4），页面走的是私有目录 + 全路径 | **没走这条路径** | 「已写封装、未接线」 |

### 6.3 原版对照基准：仓库里没有上游 Flutter 代码

`FEATURE_PARITY.md:3-5` 声明的基准是 `flutter/lib/common/widgets/toolbar.dart`、`setting_widgets.dart`、`mobile/pages/remote_page.dart` 的 `_getMobileActionMenus()`；`GESTURES.md:4` 声明基准是 `gesture_help.dart`。实测：**全仓库 `.dart` 文件数 = 0，无 `flutter/`/`dart` 目录，`toolbar.dart`/`remote_page.dart`/`gesture_help.dart` 均不存在**（只有 `core/` 的 Rust 树 + `core/src/ui/*.tis` 的 Sciter 前端）。

**结论：所有「原版有 X」的断言，依据只能是文档（`FEATURE_PARITY.md`/`GESTURES.md`）与审核者记忆，不能在此仓库内被代码核实。** 本文第 4/P2-8、第 12 节涉及「原版有哪些设置项/菜单项」的建议，都是这个证据等级；只有 RustDesk 协议/核心行为（`core/src/**`）是可代码核实的。

---

## 7. 文件传输：可执行真机测试清单

前置：`hdc list targets` 目前 `[Empty]`，以下全部**待跑**。每项写「跑/结果/日期」。

```powershell
$hdc = "D:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe"
& $hdc list targets
& $hdc install -r "entry\build\default\outputs\default\entry-default-signed.hap"
& $hdc shell aa start -b com.wenbin.rdremote -m entry -a EntryAbility
& $hdc shell "uitest dumpLayout -p /data/local/tmp/d.json -b com.wenbin.rdremote"
& $hdc file recv /data/local/tmp/d.json out.json
# 核心日志（ArkTS 的 hilog 读不到，全靠这个）
& $hdc shell "tail -n 200 /data/app/el2/100/base/com.wenbin.rdremote/haps/entry/files/.local/share/logs/RustDesk/flutter_ffi/rs_rCURRENT.log"
```

| ID | 用例 | 步骤 | 预期 | 失败时先查 |
|---|---|---|---|---|
| FT-01 | **会话真的启动了**（对应 P0-1） | 会话内 → 操作 → 文件传输 | 核心日志出现 `Session <id> start (ohos soft render)`（`core/src/flutter.rs:1612` 的 `log::info`）与 `recved peer_info` | `FileTransferPage.ets:194` 是否 add 后 start；核心日志有无 `No session handler` |
| FT-02 | 远端首屏 | 打开后等 3s | 显示对端 home 目录，状态从「正在读取远端目录…」变「就绪」（`files_status_ready`） | `peer_info.platform` 是否到（`:274-279`）、`file_dir` 是否到（`:280-283`） |
| FT-03 | 对端未登录桌面（Windows） | 对端注销/锁屏后再开传输 | 显示核心原文 `No active console user logged on…`（需先补 P2-2） | `core/src/ui_session_interface.rs:1807-1811` |
| FT-04 | 切本地 | 点「本地」 | 列出私有目录；`localPath` 非空 | `getHomeDir()` 返回空？`:203` |
| FT-05 | 进子目录（Windows 反斜杠） | 远端进 `C:\Users` → `Desktop` | 路径拼成 `C:\Users\Desktop`，能进去 | `joinPath`/`separatorOf`（`:83-92`、`:416-418`） |
| FT-06 | 上一级 | `arrow_up` | 回到父级；到 `C:\` 为止 | `goUp()`（`:421-435`） |
| FT-07 | **下载单文件** | 远端选一个 ≤10MB 文件 → 下载 | 私有目录出现该文件；进度数字增长；`job_done` 后列表刷新 | `sendFiles(..., 0, true, **true**, isDirectory)` 参数（`:495-504`） |
| FT-08 | **上传单文件（Windows 对端）** | 本地选文件 → 上传 | 对端出现文件 | **P1-2**：源路径分隔符（`:498`） |
| FT-09 | **同名冲突** | 传一个目标已存在的同名文件 | 弹出「覆盖/跳过」；选覆盖后继续 | **P1-1**：`override_file_confirm` 无处理 |
| FT-10 | **取消传输** | 传大文件（≥100MB）中途离开/取消 | 有取消入口且对端停止 | 未导出 `sessionCancelJob` |
| FT-11 | 目录上传（递归） | 本地有个含子目录的目录 → 上传 | 对端出现完整树（核心负责递归：`core/src/client/io_loop.rs:690-729` 的 `new_read` + `fs::TransferJob`） | 桥接 `is_dir` 参数被忽略（`core/src/flutter_ffi.rs:742` 的 `_is_dir`）——核心按路径自身属性判断，理论上仍可递归，需实测 |
| FT-12 | 目录下载（递归） | 远端选目录 → 下载 | 本机出现完整树 | 同上（对端 `fs::new_send` 按路径属性走，`core/libs/base/src/fs.rs:1275-1296`） |
| FT-13 | 重命名 | 远端/本地各改一个 | 生效并刷新 | 本地侧 P1-2（`:593`） |
| FT-14 | 删除文件 | 远端/本地各删一个 | 生效；本地走 `remove_file`（`core/src/client/io_loop.rs:966-975`） | 本地侧 P1-2（`:570`） |
| FT-15 | **删除目录** | 远端删一个含 3 个文件的目录 | 真正删掉（不要只显示一份扁平列表） | **P1-5**：`RemoveJob` 卡在 `no_confirm` |
| FT-16 | 新建目录 | 远端/本地各建一个 | 生效 | 本地侧 P1-2（`:596`） |
| FT-17 | 大文件（>1GB / 低空间） | 传 1.5GB | 不 OOM、不崩；有失败提示 | 无总量、无取消 |
| FT-18 | **断线** | 中途关掉对端 | 界面给出「已断开」而不是永久 busy | **P2-3** |
| FT-19 | 返回键 | 传输中按返回 | 回列表（`Index.ets:390-400`）；会话已关闭无残留 | `onBackPress` 有分支 |
| FT-20 | 再次进入 | 退出后立刻再进 | 能连上（session id 是新 UUID，`FileTransferPage.ets:229-243`） | `sessionClose` 是否释放 |
| FT-21 | 平板/折叠屏 | 大屏 | 内容有最大宽度（`:656` `maxContentWidth`） | `DEVICE_TESTS.md:92` #25 |
| FT-22 | 从地址簿直接进（补 P2-5 后） | 设备菜单 → 传输文件 | 不进桌面会话，直接进传输页 | `Index.ets:534` |

---

## 8. 音频：实现路径与工作量评估

**核心现状**（逐行已核实，见 P1-6）：解码器在 ohos 上是好的（`AudioDecoder` + `handle_format` 建解码器，`core/src/client.rs:2270-2291`），**缺的只有「PCM 去哪」**。

两条路径：

### 路径 A（推荐）：NDK `OH_AudioRenderer`，PCM 留在原生侧

1. **核心侧**：新增 `#[cfg(target_env = "ohos")] fn start_audio()`（与 `core/src/client.rs:2189-2220` 并列第三个分支），把 `handle_format`（`:2284`）的 `not(ohos)` 门去掉；在 `handle_frame`（`:2294-2341`）里加 ohos 分支，把解码后的 `f32` PCM 写进一个环形缓冲（可复用 `AudioBuffer` 的形状，`core/src/client.rs:2066-2085`，但去掉 `!linux` cfg）。
2. **原生侧**：新建 `native/src/audio.rs`：`OH_AudioStreamBuilder_Create` → `OH_AudioRenderer`，采样率/声道/格式（S16LE 或 F32LE）按协商值设，回调里从环形缓冲取数据；导出 3 个 napi：`audioStart(sampleRate, channels)`、`audioStop()`、`audioIsActive()`。
3. **格式协商**：核心 `AudioFormat` 的 `sample_rate/channels` 直连渲染器即可（`handle_format` 时立刻 `audioStart`）；渲染器不支持时退回 `crate::audio_resample`（核心已有，`:2314-2321`）。
4. **风险**：`native/src/lib.rs` 依赖检查（`build_bridge.ps1`）要能解析 `libnative_media_audiostream.so`；`OH_AudioRenderer` 回调线程与 Rust 缓冲的锁竞争（用无锁环或 `Mutex` + 小 buf）。

### 路径 B：PCM 过 N-API 到 ArkTS，用 `@ohos.multimedia.audio`

- 核心导出 `audioTakePcm(maxBytes)`（每 ~20ms 一包），ArkTS `AudioRenderer` 用 `writeData` 写回调。**问题**：每包一次 napi 跨线程调用 + JS 线程抖动，手机上很容易「声卡饿了」出现断续；且要自己处理 underrun。**不推荐作为首选**，可作为路径 A 卡在链接/回调时的备选。

**工作量**

| 部分 | 量级 | 说明 |
|---|---|---|
| core 新 cfg 分支 + 环形缓冲 | **M**（~150 行） | 三个分支要并存，改动 `client.rs` 的 `AudioHandler` 结构体与 `handle_frame` |
| `native/src/audio.rs` + OH_AudioRenderer | **M**（~250 行） | NDK 头文件契约注释照 `surface.rs` 的写法留证 |
| 桥接三层（lib.rs / index.d.ts / RustDeskBridge.ets） | **S** | 3 个导出 × 3 层，`check_bridge_surface.ps1` 会自动兜 |
| 真机验证（采样率、声道、延迟、切会话/息屏/来电打断） | **M** | 手机音频焦点必须实测 |
| **合计** | **L**（相当于「解码那条链路」的一轮，与 `AUDIO_AND_FILE_TRANSFER.md:33` 的判断一致） | |

**上架判定**：不阻塞（宣传不含音频即可），但**建议先做 1 行版缓解**：ohos 上默认 `disable_audio = Yes`（`core/src/client.rs:3216-3218` 之前或 `get_toggle_option` 默认值处），避免「解码后丢弃」的白耗与「以为坏了」。

---

## 9. 会话内缺口：上架「必须有 / 可以没有」

| 缺口 | 核心是否有能力 | 上架判定 | 工作量 | 备注 |
|---|---|---|---|---|
| **平移画面（缩放后拖动）** | **无**（要加偏移接口，`native/src/blit.rs:57-86`） | **做好是加分，缺了很显眼**（用户会当 bug 报）；技术上「可以没有」不阻塞 | **M** | 唯一需要改渲染路径的一项；`FEATURE_PARITY.md:146-161` 的分析正确 |
| Request Elevation / OS Password | **有**（`core/src/flutter_ffi.rs:908-917`、`:721-725`），只差 napi 导出 | **可以没有**（仅 Windows 对端 UAC 场景） | **S** | 文档判「核心没有」是错的 |
| Block user input | **有**（选项通道，`core/src/client.rs:3070-3073` + 事件 `core/src/flutter.rs:1059-1063`） | **可以没有**，但补起来最便宜 | **S** | 同上 |
| 对端是安卓的 Back/Home/Apps/音量/电源 | **部分**（只有 `ControlKey::VolumeMute/Up/Down`，`core/src/ui_session_interface.rs:1016-1018`；Back/Apps/Power 无） | **可以没有**（本项目从未连过 Android 对端） | M | 需先有 Android 对端才能验证，属「无法核实」 |

---

## 10. 另开会话类型：Terminal / TCP 隧道 / View camera

- **现状（已核实）**：三者的**协议与核心实现都在**（Terminal：`core/src/flutter_ffi.rs:679-706`、`core/src/server/terminal_service.rs`；Port forward：`core/src/flutter_ffi.rs:1690-1705`、`core/src/port_forward_mux.rs`；Camera：`ConnType::VIEW_CAMERA`，`core/src/flutter.rs:1355-1356`），**客户端 UI 与桥接都没有**（107 个导出里没有 `sessionOpenTerminal/sessionSendTerminalInput/sessionAddPortForward`；ArkTS 只在桥接签名里出现过参数名，`RustDeskBridge.ets:93-94`）。
- **一个被低估的事实**：桥接的通用入口 `sessionAddSync(sessionId, id, isFileTransfer, isViewCamera, isPortForward, isRdp, isTerminal, ...)`（`RustDeskBridge.ets:91-96` → `native/src/lib.rs` → `core/src/flutter_ffi.rs:146-185` → `core/src/flutter.rs:1339-1367` 已按 5 个布尔选择 `ConnType`），**连接类型这层不用重写**，只差：
  - 包装函数（`sessionAddTerminal` / `sessionAddPortForward` 之类，S）；
  - 各自的 UI（Terminal 要字符网格 + `rows/cols` 变化 + 键盘；Port forward 要端口表单；Camera 要视频，**可直接复用现有 surface 链**）。
- **取舍建议**：
  - **Terminal**：移动端价值中（运维）；核心 2191 行服务端 + `terminal_helper.rs`，客户端 UI 约 1 个页（**M–L**，需真机）。
  - **TCP 隧道**：移动端价值低（要常驻），**建议不做**（原版移动端也只是简单表单）。
  - **View camera**：价值低，且本机解码器已确认只支持 H.264/H.265（`HANDOFF.md:157`），**建议不做**。
- **文档评估复核**：`AUDIO_AND_FILE_TRANSFER.md:73` 说「各有自己的 UI 和协议」——协议在核心里，这句话高估了工作量的一半；但 UI 工作量确实存在。

---

## 11. 「只过编译、未上真机」清单（按风险排序）

来源：`DEVICE_TESTS.md` 第六/七/八/九节、`HANDOFF.md:19`、`:103`、`:346-360`、`:139-140`。**2026-12-01 已有部分真机通过**（`HANDOFF.md:80-92`：光标形状/位置、画面不丢帧、工具栏不被唤出、悬浮钮可点、单指滑动方向、长按=右键；`DEVICE_TESTS.md:174-177` 同）。下表只列**仍待验**的，按「影响面 × 不可预测性」排序。

| 风险 | 项 | 为什么高风险 | 证据/怎么验 |
|---|---|---|---|
| **1** | 文件传输全链路（FT-01…FT-22） | 新页面 + 从未跑 + **已知缺 `sessionStart`** | `DEVICE_TESTS.md:68-82`；先跑 FT-01 |
| **2** | 捏合 `.scale()` 是否作用于 XComponent surface | 若无效：捏合时画面不动、松手才跳（结果仍对但体验反差极大）；ArkUI 对独立 surface 的变换行为**必须真机** | `HANDOFF.md:103`；`DEVICE_TESTS.md:156,166-168,208`；代码 `RemoteSessionPage.ets:1764-1767` |
| **3** | 捏合后点击是否准（映射 vs 渲染一致） | 两套坐标（`RemoteInput.desktopRect` vs `surface.rs` 的 `display_scale`）靠人工对齐；`DEVICE_TESTS.md:157` 标「重点回归」 | `components/VideoSurface.ets:716`、`native/src/surface.rs:565-566` 注释自认「必须一致」 |
| **4** | 密码框（之前「永远不弹」已修，未验） | 不弹 = 整场会话静默卡死；`openPasswordPrompt` 曾只置 `passwordPromptOpen` 而 sheet 由 `activeSheet` 驱动 | `DEVICE_TESTS.md:133-135`（#38-39）；`HANDOFF.md:45` |
| **5** | 标题栏滚动收起 / 放大镜回顶 / 深色模式三选一 / 地址簿首屏 192vp inset | 全是「按算术推的，没有实测」（原文）；标题栏压内容是这个项目踩过的坑 | `HANDOFF.md:346-360` |
| **6** | 双指滚动（代码与文档相反，见 P1-7） | 预期就会被判失败 | `DEVICE_TESTS.md:41-45`（#1-4）、`GESTURES.md:17` |
| **7** | 光标 PixelMap 在 `Canvas.drawImage` 上 | 上一轮 `Image(PixelMap)` 真机画不出来；本轮换路径，**已真机通过（42/43/44 ✅）** ⇒ 已降级为「已验」 | `HANDOFF.md:58,84`；`DEVICE_TESTS.md:161-164` |
| **8** | 消息不再被画质事件挤掉 / 事件队列 | 有界队列 + 每显示只播报一次已改；消息丢失是「静默」型故障 | `DEVICE_TESTS.md:190`（#63）；`HANDOFF.md:76` |
| **9** | 空闲耗电 / 轮询拆分（20ms 事件 + 200ms 设置） | `DEVICE_TESTS.md:139-140` 明说「这是拆分后唯一可能出问题的链路」 | `DEVICE_TESTS.md:136-137,139-140`（#40-41） |
| **10** | 会话中屏幕不熄灭 / 退出恢复息屏 | `setWindowKeepScreenOn` 只在会话页；离开还原（若漏还原，用户会被「莫名常亮」坑） | `DEVICE_TESTS.md:191`（#64） |
| **11** | 粘贴键 / 剪贴板双向 | `HANDOFF.md:139-140` 自己标「代码完成、未真机试用」 | `HANDOFF.md:139-140` |
| **12** | 旋转/切分辨率后画面重建、黑边残影 | 渲染路径大改（区域平均 + 不清整块）后没验 | `DEVICE_TESTS.md:110-117`（#26-31） |
| **13** | 输入（触摸→鼠标）通路 | 同上（`HANDOFF.md:139`） | — |
| **14** | 平板/折叠屏三处最大宽度 | 纯布局，风险低 | `DEVICE_TESTS.md:84-93`（#21-25） |

---

## 12. 原版有、这里没有的用户可见功能（以原版移动端为准）

> 证据等级说明：原版基准 `toolbar.dart`/`setting_widgets.dart`/`remote_page.dart` **不在本仓库**（见 6.3），以下「原版有」来自 `FEATURE_PARITY.md`/`GESTURES.md` 的声明与常识，**无法在代码内核实**。

| 项 | 实际状态 | 判定 |
|---|---|---|
| 音频播放（Mute） | 0（P1-6） | **缺失会被吐槽**（首次连上静音，用户以为没声） |
| 文件传输（可用） | 界面在、链路断（P0-1） | **缺失会被吐槽**（比没有更糟：页面能进、永远转圈） |
| 缩放后平移 | 无（P1-8） | **缺失会被吐槽**（放大功能半残） |
| 双指滚动 | 触摸模式无（P1-7） | **缺失会被吐槽**（原版有、文档也写了） |
| 从设备卡片直接传文件 | 无（P2-5） | 会被吐槽（多绕一圈） |
| 语言设置 / 更多语言 | 无（P2-7） | 非中英系统用户会被吐槽 |
| 更新检查 | 无（P3-1） | **上架可接受缺失**（走市场更新） |
| 首次启动引导 | 无（P3-3） | 上架可接受，但建议加 1 页 |
| 地址簿共享/只读 | 无（P3-4） | 上架可接受 |
| 快捷键/键位编辑 | 无（P3-5） | 上架可接受（移动端少用） |
| 会话记录 / 录屏 / 审计 | 无（P3-2） | 上架可接受 |
| 性能监视持久化 | 有「画质监视」展示（`RemoteSessionPage.ets:1769-1777`），但其开关的持久化程度未核（核心 `show_quality_monitor` 走 peer 配置，`core/src/client.rs:3074-3075`） | 可接受 |
| 局域网发现 | **已有**（`getLanPeerList` 在 `RemoteTab.ets:19` 使用；核心 `core/src/flutter_ffi.rs:1123,1151`） | 无缺口 |
| 多语言资源化 | 部分（中/英两种） | 见 P2-7 |
| 显示器切换 / 分辨率 / 画质 / 缩放四模式 / 触控板 / 多屏编号 | **已有**（`RemoteSessionPage` + `surface.rs`） | 无缺口 |
| 终端 / TCP 隧道 / 相机 | 无（第 10 节） | 上架可接受（移动端主流用法不需要） |

---

## 13. 无法核实（需真机 / 需上游）

1. **一切「跑起来对不对」的行为**：`hdc list targets` = `[Empty]`，本审计**没有任何真机运行证据**。
2. **捏合时 `.scale()` 是否跟随手指**（第 11 节 #2）。
3. **文件传输全链路**（第 7 节 FT-01…FT-22，尤其 FT-01/FT-09/FT-15 三条已知缺口的实际表现）。
4. **目录递归传输**（FT-11/FT-12）：桥接的 `is_dir` 参数被核心忽略（`core/src/flutter_ffi.rs:742` 形参名 `_is_dir`），实际是靠对端按路径属性判断（`core/libs/base/src/fs.rs:1275-1296`）；行为需实测。
5. **音频**：无实现，谈不上验证；实现后需验采样率/声道/延迟/音频焦点。
6. **Elevation / OS 密码 / Block input**：需 Windows 对端 + UAC/权限场景。
7. **对端为 Android 的专用键**：本项目从未连过 Android 对端（`HANDOFF.md` 全部真机记录都是 Windows 2560×1440），无法核实。
8. **「原版有 X」的逐项比对**：仓库没有 Flutter 源码（6.3）。

---

## 14. 审计方法与局限

- 方法：文档通读（`HANDOFF.md`/`FEATURE_PARITY.md`/`AUDIO_AND_FILE_TRANSFER.md`/`DEVICE_TESTS.md`/`GESTURES.md`/`STRUCTURE.md`）→ 逐条回到代码（`entry/src/main/ets/**`、`native/src/**`、`core/src/**`、`core/libs/base/src/fs.rs`）→ 每个结论标注「静态已核实 / 需真机」。
- 桥接三层一致性用仓库自带检查逻辑（`check_bridge_surface.ps1` 的 4 条正则）在本机复现，得 `exported 107 / declared 107 / called 107`，继承其局限：正则口径下的「一致」不等于「运行时都可用」（`#[napi]` 成员存在但从不被调用的情况不在此检查范围）。
- 未做的事：没有编译、没有跑 HAP、没有 `git` 操作、没有改任何源文件（只写本文件）。
- 已知局限：
  1. 无法区分「代码写了但真机不生效」（ArkUI 组件行为、XComponent surface、picker URI 权限、文件系统沙箱），这类必须真机；
  2. `core/` 是 Rust 树，`core/src/ui/*.tis` 是 Sciter 前端，**Flutter 前端不在仓库**，故「原版对照」只到文档级；
  3. 行号基于 2026-12-02 采样时的文件内容。

---

## 15. 收口前追加的两条（P2 / P3）

### P2-9 本地目录是**同步** N-API 读的，点一次路径就把 UI 线程卡住

- **现状（已核实，静态）**：本地栏读取走 `readLocalDir → sessionReadLocalDirSync`（`FileTransferPage.ets:389`；桥接 `platform/RustDeskBridge.ets` 的 `readLocalDir` → `native.sessionReadLocalDirSync`；原生直通 `native/src/lib.rs:980-986` → `core/src/flutter_ffi.rs:817-826`，内部 `fs::read_dir` 遍历后序列化成 JSON —— **同步**，而且**忽略了 `session_id`**（形参 `_session_id`，`:818`））。
- **影响**：点「本地」/进目录/上级，都在 ArkTS 主线程上做一次完整目录遍历 + JSON 序列化；目录条目多（几百项）或外部存储访问慢时，表现为**点击后界面卡一下**，且没有「加载中」反馈（`loadLocal` 失败才 `fail`，`:385-398`）。对端列表反而是异步事件（`:280-283`、`:296-308`），两侧不对称。
- **建议**：桥接加一个异步版本（`sessionReadLocalDir` → 事件或 `Promise` 包装 napi `AsyncTask`），页面改走异步 + `busy` 状态；短期至少在 `loadLocal` 前后置 `busy` 并显示加载文案。
- **工作量**：**S–M**（原生化 `AsyncTask` 或页面侧 Promise 化），需真机感受卡顿阈值。

### P3-8 没有「扫一扫」连接（只能手输设备 ID）

- **现状（已核实，静态）**：仓库里只有**显示**自身 ID 的二维码（`components/RemoteTab.ets:433` `QRCode(this.myId...)`，注释 `:420`），**没有任何扫码能力** —— 全 `ets` 中 `@kit.CameraKit` / `scanBarcode` / `ScanKit` / `barcode` 命中数 = **0**（实测 grep 结果 0）。
- **影响**：从对方桌面客户端「分享设备 ID」扫码直达是最省事的连接方式，原版移动端有；这里只能手抄 9 位数字（`RemoteTab.ets:276-289` 的 `InputType.Number` 输入框）。属**缺失会被吐槽**但非阻塞。
- **建议**：用 `@kit.ScanKit` 的 `scanBarcode`（免自建相机页）加到首页连接区，扫出 `rustdesk://`/纯数字两种载荷；权限走 Scan Kit 自身的相机授权。
- **工作量**：**S**（Scan Kit 单 API + 1 个按钮 + 真机），需真机（相机权限与扫码识别率）。

