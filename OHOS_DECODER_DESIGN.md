# 鸿蒙视频解码器（ohos）设计方案

> 本文件是 `HANDOFF.md` 第 1 项「最大阻塞」的实施设计。所有 API 签名均逐条读自
> `C:\ohos-ndk\sysroot\usr\include\multimedia\player_framework\*`，非推测。

---

## 0. ⚠️ 后记：解码器仍然是本节描述的那一个，**但 NV12→RGBA 的转换已经搬走**

本文档第 4 节起描述的「解码后在本模块里转成 RGBA」**已经不是当前实现**：

- 转换挪到了渲染线程，和缩放合成一遍，只算**屏幕上真正要显示的像素**：
  `native/src/blit.rs`。
- 原因（实测）：2560×1440 的标量转换在本机 CPU 上 **33–46 ms/帧**，超过 30fps 的 33 ms 预算，
  而手机只会更慢；而 2560×1440 的桌面缩进手机表面只覆盖约 0.92 M 像素，**四分之三的转换
  算在了随后被丢掉的像素上**。
- 本模块现在只做一件事：把解码得到的 NV12 **紧凑拷贝**进 `ImageRgb`（行跨度压成宽度），
  见 `core/libs/scrap/src/common/ohos.rs` 的 `nv12_pack`。
- **解码器本身（Configure/Prepare/INPUT_RETRIES/STREAM_CHANGED/`AV_ERR_*` 的判读）没有变**，
  本文档其余部分对它们依然有效。

---

## 0.0 ⚠️ 更正：鸿蒙**有** VP8/VP9/AV1 解码能力

**本节是本文档最初写错、后续查证后更正的内容。** 最初的判断是「鸿蒙只有 H.264/H.265，
所以要在 `supported_decodings` 里把 vp8/vp9/av1 置 0」——**这是错的**。

依据（官方文档《AVCodec支持的格式》，`developer.huawei.com` 文档门户 API 抓取原文）：

> 视频解码类型 … AV1 23+ `OH_AVCODEC_MIMETYPE_VIDEO_AV1`，
> VP9 23+ `OH_AVCODEC_MIMETYPE_VIDEO_VP9`，VP8 23+ `OH_AVCODEC_MIMETYPE_VIDEO_VP8` …
>
> **通过MIME类型创建解码器时，如果系统平台支持硬件解码，系统平台会优先创建硬件解码器实例；
> 如果系统平台不支持或者硬件解码器资源不足时，系统平台会创建软件解码器实例；
> 如果系统平台无对应解码能力，会创建解码器实例失败。**

OpenHarmony 源码 `multimedia_av_codec/services/engine/codeclist/codeclist_utils.h` 里
`CodecType` 枚举直接就有 `AVCODEC_VIDEO_VP8_DECODER` / `VP9` / `AV1`。

**所以「本机链接了哪个库」与「设备能解什么」是两件事**：vpx/aom 没链接只说明**本仓库自带的
软件解码器**在鸿蒙上不存在，不代表平台没有解码器。正确的做法是**运行时问设备**，
而不是在编译期按 feature 猜。

代码已按此更正：见 `core/libs/scrap/src/common/ohos_capability.rs`。

---

## 0. 为什么现在做

现状（真机实测日志）：

```
new video handler for display #1, format: AV1
  → AV1 decoder is not available on HarmonyOS
reset video handler ... format: Some(VP9)
  → VP9 decoder is not available on HarmonyOS
之后每一帧：handle video frame error, unsupported video frame type!
```

**两个独立问题，缺一不可**：

1. **没有解码后端** —— ohos 上 VP8/VP9/AV1 无 vpx/aom，h264/h265 的三个后端
   （`hwcodec`/`vram`/`mediacodec`）在鸿蒙构建里一个都没开。
2. **协商方向是反的** —— `core/libs/scrap/src/common/codec.rs:438 supported_decodings` 里
   `ability_vp8/vp9/av1` **无条件写死为 1**，而 `ability_h264/h265` 只在三个 feature
   下才置 1。鸿蒙 `-Features ""` ⇒ 对端收到的是「**VP8/VP9/AV1 我都行，H.264/H.265 我不行**」，
   于是对端只能在 vp9/av1/vp8 里挑 —— **全是本机解不了的**。

**只修 (1) 仍然黑屏**：解码器有了，对端也不会发 H.264。

---

## 1. 架构：三个决策点

### 决策 1：用 buffer 输出，不用 surface 直出（**理由已修正，结论待复核**）

> **官方原文**（《视频解码》）：Surface模式「适用于**视频播放、实时预览等需要将画面渲染到屏幕的
> 解码场景**」；Buffer模式「适用于视频编辑、YUV原始数据保存等需要获取并处理原始数据的解码场景」。
> 且 Surface 模式的对接方式官方直接写明：XComponent 取 surfaceId →
> `OH_NativeWindow_CreateNativeWindowFromSurfaceId` → `OH_VideoDecoder_SetSurface`。

**按官方口径，本项目属于 Surface 模式的适用场景**（把远端桌面渲染到屏幕），而且
`native/src/surface.rs` 里已经有那个 NativeWindow。原方案「避免绕开已验证的渲染通路」
这个理由**站不住**：Surface 模式接的正是同一条通路。

保留 Buffer 模式的实际理由只剩一条：**第一次实现时，Buffer 好调试**——能直接看到 YUV。
但代价是每帧一次 NV12→RGBA 的 CPU 转换（1080p 约 2M 像素/帧）。

**结论**：先按 Buffer 模式跑通并验证画面；**跑通后应当切到 Surface 模式**，
那是官方推荐路径，且省掉整条转换链路。这项列为后续优化。

### （原）决策 1：用 buffer 输出，不用 surface 直出

`OH_VideoDecoder_SetSurface` 可以让解码器直接往 surface 写（零拷贝），但那样会**绕开**
现有的 `display_rgbas` → `native/src/surface.rs` 通路，而那条通路**已经真机验证可用**
（`RSSurfaceRenderNodeDrawable ... name=rustdesk_surfaceSurface`）。

**采用 buffer 输出**：解码 → NV12 → 本模块自己转 RGBA → 写进 `ImageRgb` → 走既有通路。
代价是一次转换，收益是下游**一行不用改**，且出问题时能确定是解码器而不是渲染。

### 决策 2：同步模式，不注册回调

解码器提供两套 API：回调式（`OH_VideoDecoder_RegisterCallback`）和**同步 buffer 式**
（`Query/Get/Push/Free`，@since 20）。API 26 都可用。

**采用同步式**。理由：回调式需要把 Rust 闭包安全地交给 HD 线程，涉及
`Send`/`'static`/生命周期，且回调里不能阻塞；而解码本来就在视频处理线程上同步跑，
阻塞是可接受的。少一层跨线程所有权，少一类崩溃。

### 决策 3：自己写 NV12→RGBA，不用 libyuv

`core/libs/scrap/src/common/mod.rs:451` 的 `GoogleImage::to()` **带
`#[cfg(not(target_env = "ohos"))]`** —— 它在 ohos 上不存在，因为底层是 libyuv 的
`I420ToARGB` 等符号，**鸿蒙没链 libyuv**。所以转换必须自己写（约 30 行整数运算，无依赖）。

---

## 2. 输出格式契约（**最容易搞错的一环**）

必须产出 **R,G,B,A 字节序**。依据链：

1. `src/client.rs:2463` —— `rgba_format` 的条件是
   `cfg!(feature="flutter") && (cfg!(windows) || cfg!(target_os="linux"))`。
   **ohos 的 `target_os` 是 `linux`**（交接文档坑 2），所以鸿蒙取到的分支是
   `ImageFormat::ABGR`。
2. `core/src/flutter.rs:860` —— ohos 走 `on_rgba_soft_render`，它把 `rgba.raw`
   **整体 swap 进** `display_rgbas[display].data`，不做任何重排。
3. `native/src/surface.rs` —— 把该 buffer 按 `PIXEL_FMT_RGBA_8888`
   写进 XComponent surface。

⇒ **最终必须 R,G,B,A**。（libyuv 的 `ABGR` 在小端机器上正是 R,G,B,A 字节序，
与第 1 条自洽。）

⚠️ **若真机颜色红蓝互换，唯一要改的是转换函数里 r/b 的写出顺序** —— 已集中在一处。

---

## 3. NDK API（逐条核对过的签名）

头文件目录：`<ndk>/sysroot/usr/include/multimedia/player_framework/`

### 3.1 生命周期（native_avcodec_videodecoder.h）

```c
OH_AVCodec *OH_VideoDecoder_CreateByMime(const char *mime);            // :59  @since 9
OH_AVErrCode OH_VideoDecoder_Destroy(OH_AVCodec *codec);               // @since 9
OH_AVErrCode OH_VideoDecoder_Configure(OH_AVCodec *codec, OH_AVFormat *format);
OH_AVErrCode OH_VideoDecoder_Prepare(OH_AVCodec *codec);               // @since 9
OH_AVErrCode OH_VideoDecoder_Start(OH_AVCodec *codec);                 // @since 9
OH_AVErrCode OH_VideoDecoder_Stop(OH_AVCodec *codec);                  // @since 9
OH_AVErrCode OH_VideoDecoder_Flush(OH_AVCodec *codec);                 // @since 9
OH_AVFormat *OH_VideoDecoder_GetOutputDescription(OH_AVCodec *codec);
OH_AVErrCode OH_VideoDecoder_IsValid(OH_AVCodec *codec, bool *isValid); // :569
```

### 3.2 同步 buffer 式（native_avcodec_videodecoder.h，**均 @since 20**）

```c
OH_AVErrCode OH_VideoDecoder_QueryInputBuffer (OH_AVCodec*, uint32_t *index, int64_t timeoutUs); // :500
OH_AVBuffer *OH_VideoDecoder_GetInputBuffer  (OH_AVCodec*, uint32_t index);                      // :513
OH_AVErrCode OH_VideoDecoder_PushInputBuffer (OH_AVCodec*, uint32_t index);
OH_AVErrCode OH_VideoDecoder_QueryOutputBuffer(OH_AVCodec*, uint32_t *index, int64_t timeoutUs); // :544
OH_AVBuffer *OH_VideoDecoder_GetOutputBuffer (OH_AVCodec*, uint32_t index);                      // :555
OH_AVErrCode OH_VideoDecoder_FreeOutputBuffer(OH_AVCodec*, uint32_t index);                      // :476
```

查询返回码要区分「暂时没有」和「真错」：

| 码 | 值 | 含义 |
|---|---|---|
| `AV_ERR_OK` | 0 | 成功 |
| `AV_ERR_TRY_AGAIN_LATER` | **5410006** | **稍后重试**（正常流控，不是错误）|
| `AV_ERR_STREAM_CHANGED` | 5410005 | 流变了（分辨率切换）|
| `AV_ERR_INVALID_STATE` | 8 | 状态不对 |
| `AV_ERR_UNKNOWN` | 6 | 未知错误 |

### 3.3 Buffer（native_avbuffer.h / native_avbuffer_info.h）

```c
uint8_t *OH_AVBuffer_GetAddr(OH_AVBuffer *buffer);                                  // :153
int32_t  OH_AVBuffer_GetCapacity(OH_AVBuffer *buffer);                              // :166
OH_AVErrCode OH_AVBuffer_GetBufferAttr(OH_AVBuffer*, OH_AVCodecBufferAttr *attr);   // :95
OH_AVErrCode OH_AVBuffer_SetBufferAttr(OH_AVBuffer*, const OH_AVCodecBufferAttr*);  // :110

typedef struct OH_AVCodecBufferAttr {   // native_avbuffer_info.h:92
    int64_t pts; int32_t size; int32_t offset; uint32_t flags;
} OH_AVCodecBufferAttr;
```

`flags` 常量（native_avbuffer_info.h）：`EOS = 1<<0`、`CODEC_DATA = 1<<3`、
`INCOMPLETE_FRAME = 1<<2`、`SYNC_FRAME = 1<<1`。

### 3.4 Format（native_avformat.h）

```c
OH_AVFormat *OH_AVFormat_Create(void);
void OH_AVFormat_Destroy(OH_AVFormat *format);
bool OH_AVFormat_SetIntValue(OH_AVFormat*, const char *key, int32_t value);   // :177
bool OH_AVFormat_GetIntValue(OH_AVFormat*, const char *key, int32_t *out);    // :312
```

键与 MIME（native_avcodec_base.h，均为 `extern const char *`，**不是宏**）：

| 符号 | 行 | 说明 |
|---|---|---|
| `OH_AVCODEC_MIMETYPE_VIDEO_AVC` | :257 | @since 9 |
| `OH_AVCODEC_MIMETYPE_VIDEO_HEVC` | :292 | @since 10 |
| `OH_MD_KEY_WIDTH` / `OH_MD_KEY_HEIGHT` | :700 / :713 | **Configure 必填** |
| `OH_MD_KEY_PIXEL_FORMAT` | :721 | 取 `AV_PIXEL_FORMAT_NV12 = 2`（native_avformat.h:68）|
| `OH_MD_KEY_VIDEO_STRIDE` | :1416 | @since 12，**从输出描述读** |
| `OH_MD_KEY_VIDEO_SLICE_HEIGHT` | :1432 | @since 12 |

> `AV_PIXEL_FORMAT` 取值：`YUVI420=1, NV12=2, NV21=3, SURFACE_FORMAT=4, RGBA=5`。

### 3.5 链接项

`libnative_media_vdec.so`（`OH_VideoDecoder_*`）、`libnative_media_core.so`
（`OH_AVFormat_*`）、`libnative_media_codecbase.so`（`OH_MD_KEY_*` / MIME 常量）。
已在 `<ndk>/sysroot/usr/lib/aarch64-linux-ohos/` 确认存在。

---

## 4. Configure 的宽高：**不需要从流里解析**（**已修正**）

官方《视频解码》原文：

> 目前支持的所有格式都必须配置以下选项：视频帧宽度、视频帧高度。

示例里直接写 `int32_t width = 320; int32_t height = 240;` —— **值由开发者给**，不是从码流推。
解码器支持**变分辨率**并在变化时上报，配置值只是起点。

因此原方案「必须解析 SPS 才能 Configure」是**伪命题**。现在的取值顺序是：

1. 平台上次上报的真实尺寸（`STREAM_CHANGED` 后从输出描述读 `OH_MD_KEY_VIDEO_PIC_WIDTH/HEIGHT`）
2. 码流里的参数集（H.264 SPS / H.265 SPS，有则用，省一次重建）
3. 调用方给的兜底
4. `1920x1080` 默认值

猜错**可恢复**：平台会报 `AV_ERR_STREAM_CHANGED`，本模块据此重建并使用真实尺寸。

**SPS 解析因此从「必须」降级为「优化」**，约 150 行代码，可以先留着也可以删。

---

## 4.0（原）关键未决点：Configure 需要宽高，而流里才知道

`OH_VideoDecoder_Configure` **必须**给 `OH_MD_KEY_WIDTH/HEIGHT`，但
`Decoder::new(format, luid)` **拿不到分辨率** —— 现有后端（hwcodec/mediacodec）内部自己解析。

**方案：解析 SPS 取宽高，首次解码前完成 Configure。**

- H.264：从 annexb 里找 NAL type 7（SPS），走 exp-Golomb 读 `pic_width_in_mbs_minus1`
  / `pic_height_in_map_units_minus1` / `frame_mbs_only_flag` / `frame_cropping`。
- H.265：NAL type 33，字段完全不同（`pic_width_in_luma_samples` 等，且带
  `conformance_window` 裁剪）。

⇒ 实现为「**延迟配置**」：`OhosDecoder::new()` 只记录 format；第一帧到达时
解析 SPS → Configure/Prepare/Start → 再送这一帧。之后分辨率变化（`AV_ERR_STREAM_CHANGED`）
则重建。

**这是本方案最大的实现量（约 150 行）**，也是最可能出问题的地方。备选：若解析失败，
退回 `codec.rs` 能拿到的显示分辨率（`renderer.get_size(display)`）作为 Configure 值 ——
多数情况下一致，不一致时解码器会给 STREAM_CHANGED 或输出尺寸不匹配，日志可辨。

---

## 5. 改动清单

| 文件 | 改动 | 风险 |
|---|---|---|
| `core/libs/scrap/src/common/ohos.rs` | **新增**：解码器 + SPS 解析 + NV12→RGBA | 高 |
| `core/libs/scrap/src/common/mod.rs` | `#[cfg(target_env="ohos")] pub mod ohos;` | 低 |
| `core/libs/scrap/src/common/codec.rs` | ①`Decoder` 加 ohos 字段 ②`supported_decodings` 修正 ③`handle_video_frame` 加 H264s/H265s 分支 | **中：动了共享代码** |
| `core/libs/scrap/build.rs` | 三个 `-lnative_media_*`（**必须用 `CARGO_CFG_TARGET_ENV`**，坑 1） | 低 |
| `build_bridge.ps1` | `$systemLibs` 白名单加三个库，否则 NEEDED 检查会拦 | 低 |

**回归面**：全部改动 `#[cfg(target_env = "ohos")]` 门控，**非鸿蒙目标一行不变**。
`supported_decodings` 的 ohos 分支是新加的 `#[cfg]` 块，Windows/Linux/Android 走原逻辑。

---

## 6. 验证步骤（设备回来后）

1. **只看解码器**：连一台对端，在 `rs_rCURRENT.log` 里确认
   `create H264 decoder success` / `H265`，且不再出现
   `unsupported video frame type`。
2. **看协商**：日志里 `update supported encoding` 应当变成
   `h264: true, h265: true, vp8: false, vp9: false, av1: false`。
3. **看画面**：截图取色。**这一步才第一次真正验证渲染**。
   - 全黑 ⇒ 解码没出帧，看 `FreeOutputBuffer` 前的日志
   - 花屏/错位 ⇒ stride 或 slice height 用错（`OH_MD_KEY_VIDEO_STRIDE` 要用输出描述的值，
     不是 width）
   - **红蓝互换 ⇒ 第 2 节那个字节序常数**
   - 偏色 ⇒ NV12 被当成 NV21（U/V 反了），或色彩矩阵该用 BT.709
4. **控制**：画面出来后才能验触摸→鼠标（此前一直是盲操作）。

---

## 6.5 网上/官方其他实现的做法对比

| 来源 | 做法 | 与本方案的差异 |
|---|---|---|
| 官方《视频解码》示例 | **Surface 模式**为主，异步回调 + `RegisterCallback` | 本方案用 Buffer + 同步；官方口径下 Surface 更合适 |
| 官方《视频解码同步模式》 | 同步 `Query/Get/Push/Free`，本文档未抓到原文（文档门户返回空），但 API 声明与用法在头文件里明确 | 一致 |
| 官方《获取支持的编解码能力》 | `OH_AVCodec_GetCapability(mime, false)` 拿推荐解码器；`GetCapabilityByCategory(mime,false,HARDWARE/SOFTWARE)` 分别取；`IsHardware` 判断软硬 | **已采纳**，见 `ohos_capability.rs` |
| OpenHarmony av_codec 源码 | `codeclist_utils.h` 的 `CodecType` 含 VP8/VP9/AV1 解码器；codeclist 由设备配置决定 | 印证「能力是设备的属性」 |
| 常见鸿蒙播放器移植（如各 AVPlayer 封装） | 一律 `CreateByMime` + `SetSurface`，不自己转 YUV | 同上，支持后续切 Surface |

**共同点**：没有人自己解析 SPS 来定宽高，也没有人自己写 NV12→RGBA 上屏。
本方案这两件事都是为了让现有 `display_rgbas` 通路不动而付的代价；
**官方路径是把 NativeWindow 直接给解码器**。

---

## 7. 已知风险

1. **SPS 解析**（最大）：H.264 与 H.265 两套，写错就是 Configure 失败或尺寸错。
2. **输出不一定是 NV12**：部分芯片只给 `SURFACE_FORMAT`。Configure 时若被拒，日志要明确
   指出「该设备不支持 NV12 解码输出」，而不是含糊失败。
3. **色彩**：矩阵（BT.601/709）与范围（limited/full）可能不对 ⇒ 偏色但不致命。
   libyuv 默认 BT.601，本方案跟随，以与其他平台一致。
4. **stride**：必须用输出描述里的 `OH_MD_KEY_VIDEO_STRIDE`，**不能假设 = width**。
   与 `surface.rs` 里已经踩过的 stride 坑同源。

---

## 8. 解码路径上考虑过的另一种做法

同步模式跑通之前，对比过另一种同样被平台接受、生态更成熟的写法。结论是**不改**，理由逐条记在下面，
免得以后有人再问一次"为什么不用异步回调"。

| 维度 | 另一种做法 | 本方案 | 取舍理由 |
|---|---|---|---|
| 模式 | `SetCallback` 异步回调 | `OH_MD_KEY_ENABLE_SYNC_MODE=1` 同步 | 异步是 API 11 起的经典写法，同步是 API 20 新增。同步模式已在本机实证出帧（真机日志连续 2560x1440），在画面还没上屏前换掉已验证的解码路径，风险大于收益 |
| 像素格式 | I420 | NV12 | 平台两者都支持；NV12 在这台设备上已被接受并正确产出 5529600 字节。属于"换个也行"，不是"必须换" |
| Configure 宽高 | 传 0，让平台从码流推 | 从 SPS 解析，`STREAM_CHANGED` 纠正 | 传 0 是等价方案，不是修正；本方案这条路径已跑通，删 SPS 解析是优化而不是必须 |
| 关键帧标记 | `attr.flags = AVCODEC_BUFFER_FLAGS_SYNC_FRAME` | **已采纳**（本轮新增）：协议里 `EncodedVideoFrame.key` 一直带着，之前被丢弃 |
| 真实 PTS | `attr.pts = frame.pts` | **已采纳**（本轮新增）：之前用的是自增计数器 |
| 输出等待 | 有上限 | **已采纳**：300ms 预算 |
| 渲染接入 | EGL / GLES 上屏 | CPU 直写 XComponent 表面 | GPU 上屏缩放免费，但那是另一种架构。官方 NativeWindow 指南的示例本身就是 XComponent 表面（`OnSurfaceCreatedCB(OH_NativeXComponent*, void* window)`），说明 CPU 直写是文档路径 |

**一处必须记住的接入点**：把画面尺寸告诉核心（`sessionSetSize(display, width, height)`）是必须的。
本方案此前从未调用，这正是「解码器稳定出帧但屏幕全黑」的根因之一（见 6.5 节）。

**三个后续可以考虑的点**（都不是必须）：

- 用 `XComponentController.onSurfaceChanged(surfaceId, rect)` 拿表面的真实像素尺寸。本方案用
  `.onAreaChange`（单位是 vp），并靠读缓冲自身的 width/height/stride 适配——能工作，但 `rect` 是更
  权威的来源，将来可以据此把缓冲几何设成与表面一致。
- 给 XComponent 设 `.backgroundColor('#000000')`。纯观感：未出图时是纯黑，而不是透出下层。
- 用 `libraryname` + `OH_NativeXComponent` 回调拿窗口，与现在的 `getXComponentSurfaceId()` +
  `CreateNativeWindowFromSurfaceId` 是两条等价的文档路径；后者已在真机上验证能建起渲染循环。
