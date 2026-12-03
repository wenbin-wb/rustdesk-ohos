# 变更记录

格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)。
版本号与 `AppScope/app.json5` 保持一致。

## [Unreleased]

### 新增
- `VERIFY.md`：本轮真机验收表（V1–V46），每条写明"不符合时说明什么"。
- `check_pure_helpers.ps1`：`common/` 下纯函数的断言脚本（无需 ArkTS 测试框架）。
- `licenses/`：第三方依赖许可全文与 `INVENTORY.md`。

### 修复
- 尺寸、间距、圆角逐行令牌化（`#61`/`#63`）：`42/38` 统一到 `control_height`，`40/48/44` 走令牌。
- 首页移除"本机共享与受控"卡片与不准确的受控表述（`#50`）。
- 设置页移除未实现的"本机 ID"行。

### 工程
- 新增 `check_ui_consistency.ps1`：样式字面量/`JSON.stringify(e)`/`Text('英文')` 归零断言。

## [1.5.0] - 2026-12-01

首个可运行版本（HarmonyOS NEXT，API 26）：

### 新增
- 兼容 RustDesk 协议：直连/中继会话、设备 ID、一次性密码、地址簿与账号登录。
- 硬件解码（`OH_VideoDecoder`，H.264/H.265）→ XComponent surface 直写渲染。
- 会话内：画质四档、编解码器选择、缩放四模式、多显示器、分辨率切换、质量监视。
- 输入：触摸/滚轮/长按右键/长按拖动、触控板模式、软键盘与修饰键。
- 剪贴板双向、View Only、隐私模式、锁定后锁定、跟随光标/窗口。
- 动作：刷新、截图、锁屏、留言、重启、切换方向、复制指纹。
- 文件传输界面（**未验证、且缺 `sessionStart`，见 issue #10**）。
- 设置页：主题、服务器/中继配置、关于。

### 已知问题
- 音频未实现（核心无 ohos 输出分支，见 issue #17）。
- 缩放后无法平移画面（核心渲染器无偏移接口，见 issue #18）。
- 包内若未跑 `build_bridge.ps1` 则不含 `.so`，需用 `check_hap_native.ps1` 自检。
