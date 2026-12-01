# 音频与文件传输：范围评估

这两项在原版的会话工具栏里都有（Mute、Transfer file），鸿蒙端**未实现**。这里说明为什么它们不是"接线"而是"功能"，以及各自需要什么。

---

## 音频

### 现状：核心在鸿蒙上**没有播放实现**

src/client.rs 的 AudioHandler::start_audio 有两个分支：

    #[cfg(all(target_os = "linux", not(target_env = "ohos")))]   // PulseAudio
    fn start_audio(...)

    #[cfg(not(target_os = "linux"))]                              // 默认输出设备
    fn start_audio(...)

**鸿蒙两个都进不去**：target_os = "linux" 所以第二个被排除，target_env = "ohos" 所以第一个被排除。

这是**上游的设计**，不是这个移植引入的——鸿蒙对核心来说既是 linux 又要排除桌面 linux 的路径，音频恰好没有第三分支。

### 需要的改动（三部分，都不小）

1. **核心侧**：加 cfg(target_env = "ohos") 的 start_audio，把解码后的 PCM 交给一个缓冲区，而不是直接写设备
2. **NDK 侧**：用 OH_AudioRenderer（native_audiostream.h）建输出流，回调里取 PCM 写入；或者退一步，PCM 过 N-API 到 ArkTS，用 @ohos.multimedia.audio 的 AudioRenderer
3. **格式协商**：AudioFormat 的采样率/声道要和渲染器匹配，不匹配要么重采样要么无声

### 为什么没有硬做

Mute 选项（disable-audio）**已经有了**，所以用户现在能确保**不请求**音频。真正缺的是"能听见"。而音频链路每一环（核心解码 → NDK 输出 → 采样率）都**必须真机验证**——现在没有真机，做完了也不能说它能用。

**结论**：需要在有真机的时候做，且应该单独作为一轮（约等于解码那条链路的工作量）。

---

## 文件传输

> **更正**：本文档早先写的是"受签名证书限制"。**那个判断是错的**，据此更正。

### 现状：桥接已就绪，缺的是界面

桥接**已经完整暴露**这套 API，且三层都通：

    native/src/lib.rs  →  index.d.ts  →  RustDeskBridge.ets
    sessionAddFileTransfer / sessionSendFiles / sessionReadRemoteDir /
    sessionReadLocalDirSync / sessionCreateDir / sessionRemoveFile /
    sessionRemoveDirAll / sessionRenameFile / sessionSetConfirmOverrideFile

**ArkTS 侧零调用点** —— 从来没写过文件浏览器界面。Index.ets 的 onTransferFile 是个空函数，
按钮点了没反应，所以按钮被移除了，等界面一起回来。

### 权限：不构成阻塞

先前担心的 `ohos.permission.READ_WRITE_DOWNLOAD_DIRECTORY` 是 **system_basic 级**，APL normal
确实给不了。**但文件传输不需要它** —— 鸿蒙访问用户文件的标准做法是
`@ohos.file.picker` 的 `DocumentViewPicker`，它返回一个**由用户选择授权的 URI**，
应用凭这个 URI 就能读写，**不需要任何高等级权限**。这也是所有文件管理器类应用的通行路径。

### 真正的工作量：一个完整的双栏文件浏览器

- 本地栏 + 远端栏，各自可导航
- 上传 / 下载 / 新建目录 / 重命名 / 删除
- 进度与冲突处理（覆盖 / 跳过 / 重命名）
- 这是**一个界面功能的规模**，不是接线

**结论**：**可以做，不是被阻塞**。需要的是写这个界面，且需要真机验证（文件系统的行为必须实测）。

---

## 终端 / TCP 隧道 / 查看摄像头

同样属于独立会话类型（ConnType::TERMINAL / PORT_FORWARD / VIEW_CAMERA），各有自己的 UI 和协议。原版有，鸿蒙端没有。**同样是需要真机和独立一轮的规模。**

---

## 结论

| 项 | 能否现在做 | 原因 |
|---|---|---|
| 音频 | 否 | **核心缺 ohos 分支**——这是真的阻塞，上游没有第三分支 |
| 文件传输 | **是** | **桥接已就绪，只缺界面**；权限走 FilePicker，不需要高等级权限。**先前"受证书限制"的判断是错的** |
| 终端 / 隧道 / 摄像头 | 部分 | 独立会话类型 + 独立 UI，规模同上；没有已知阻塞 |
| 其余会话内功能 | 是 | 见 FEATURE_PARITY.md |

**已经全部做完的**是"会话内"那一层——画面、画质、缩放、输入、光标、选项、动作。
**剩下的是"另开会话"那一层**——它们不是会话的功能，而是并列的产品能力。
