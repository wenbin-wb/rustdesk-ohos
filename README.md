# RD远控（HarmonyOS NEXT）

RD远控 是一款鸿蒙远程桌面客户端：**兼容 RustDesk 协议**，可与 RustDesk 的服务端、桌面端互通，
连上之后操作对方的桌面。

UI 是**原生 ArkTS**（不是 Flutter），核心是 Rust 实现，经 N-API 桥接成 `librustdesk_ohos.so`
由 ArkTS 调用。

> **非官方项目。** 本项目基于 [RustDesk](https://github.com/rustdesk/rustdesk)（AGPL-3.0）二次
> 开发，遵循 AGPL-3.0 发布；上游版权归其作者所有。具体的来源、修改说明与第三方许可见
> [`NOTICE.md`](NOTICE.md) 与 [`LICENCE`](LICENCE)。

---

## 开发约定：官方优先

**能用系统组件和系统 API 的，就不要自己写。** 这是本项目的中心原则，不是风格偏好。

动手写 UI 之前先问：官方有没有对应的组件？

- **有 → 用它**，不要为了迁就现有布局而自绘。现有布局是早期版本的，可以随意改；
  布局服从组件，不是组件服从布局。
- **能力不完全够 → 重构布局**。例如 `HdsActionBar` 只有图标按钮、没有文字槽，会话操作栏
  就把动作交给它、把对端 ID 和连接状态移到旁边，而不是退回自绘。
- **确实没有 → 才自建**，并在代码注释里写明原因。目前只有三处：
  `VideoSurface`（视频面，XComponent + 多点手势）、`RemoteCursor`（Canvas 绘制指针）、
  `EmptyState`（空态，官方无对应组件）。

完成标准是**功能对得上、用上了官方组件**，不要求和任何一版旧 UI 长得一样。

找答案的顺序：已装的 skill（`.claude/skills/`，随仓库携带）→ `devecocli docs`（本地官方
文档）→ `devecocli skills`（61 个可装）→ 自己写。检索顺序见 [DEV_STANDARD.md](DEV_STANDARD.md)。

---

## 目录结构

| 路径 | 内容 |
|---|---|
| `entry/` | ArkTS 应用：页面、组件、平台封装、资源 |
| `AppScope/` | 应用级配置与图标 |
| `native/` | N-API 桥接 crate（`rustdesk-ohos-bridge`），导出 `librustdesk_ohos.so` |
| `core/` | Rust 核心（`core/src`）+ 各子 crate（`core/libs/*`） |
| `patches/hbb_common/` | 上游 `hbb_common` 的四个鸿蒙改动，以 patch 形式留档（核心树里已应用） |
| `tools/` | 开发辅助：系统符号名清单、UI 探针（见「调试」一节） |
| `*.ps1` | 构建脚本，见下 |
| `DEV_STANDARD.md` | **动手前必读**：查证来源、ArkTS/ArkUI 约束、提交门禁 |
| `VERIFY.md` | 真机验收表（V1–V46），每条写明"不符合时说明什么" |
| `CONTRIBUTING.md` | 提交前必须跑哪些检查、分支/提交/样式约定 |
| `RELEASING.md` | 版本号、签名、产物命名、tag 与 Release 流程 |
| `SECURITY.md` | 漏洞上报渠道与"不要贴什么"（对端密码/设备 ID） |
| `CHANGELOG.md` | 用户可见的变更记录 |
| `DEVICE_TESTS.md` | 真机验证清单与实测结论 |
| `GESTURES.md` | 手势设计（触摸/鼠标两种模式） |
| `DESIGN.md` / `STRUCTURE.md` / `FEATURE_PARITY.md` | 视觉与交互设计、代码结构、与原客户端的差距表 |
| `OHOS_DECODER_DESIGN.md` | 视频解码与渲染路径 |
| `TESTING.md` / `BACKLOG.md` | 测试口径、尚未做的项 |

`core/` 取自 RustDesk 的 Rust 树，其中 `core/libs/hbb_common`、`core/libs/scrap`、
`core/src/flutter.rs` 等带有 `target_env = "ohos"` 的条件编译分支。**没有 submodule**，
克隆下来即可构建。

---

## 验证

改完代码、装到真机之后，按 [VERIFY.md](VERIFY.md) 逐条验收；清单里每条都写了"不符合说明什么"，可以直接回报成 issue。

---

## 调试（真机）

### 先用 UI 探针，别用截图

截图看**外观**（颜色、间距、有没有画出来），确认**功能状态**用布局树 —— 它给的是每个节点的
文字和坐标，比截图快得多也准得多，还不受截图分辨率与布局坐标换算的影响。

```powershell
node tools/ui-probe.js tree                    # 当前屏幕所有可见文字的坐标
node tools/ui-probe.js find "南京"              # 按文字筛
node tools/ui-probe.js tap "最近"               # 按文字点（找中心点再 click）
node tools/ui-probe.js tree --device <serial>  # 多设备时指定
```

它包装的是 `devecocli ui layout --format json`。设备序列号从 `--device` / `DEVICE_SERIAL` 走，
不写死 —— 换机器时不用改代码。

坐标即布局坐标，可以直接交给 `devecocli ui click <x> <y>`。**菜单项（Menu）不会出现在布局树里**，
那类还得靠截图判断位置。

### 常用命令

```powershell
devecocli device list                                   # 设备是否连着
devecocli ui screenshot --device <serial> --path x.png  # 截图
devecocli ui click <x> <y> --device <serial>            # 点击
devecocli ui swipe <x1> <y1> <x2> <y2> --device <serial>  # 滑动（左滑看划动操作）
devecocli ui fling <x1> <y1> <x2> <y2> --device <serial>  # 快速滑动（滚动列表）
devecocli log --bundle-name com.wenbin.rdremote --level E --tail 50   # 应用错误日志
devecocli log --bundle-name com.wenbin.rdremote --follow              # 实时日志
```

`hdc` 在 `%DEVECO_SDK_HOME%\openharmony\toolchains\hdc.exe`，装包与启动：

```powershell
hdc install -r entry\build\default\outputs\default\entry-default-signed.hap
hdc shell aa start -a EntryAbility -b com.wenbin.rdremote
```

**设备锁屏时 `aa start` 会失败**，报 `developer mode 下无法自动解锁` —— 解锁后再试，不是代码问题。

### 查系统符号名

`$r('sys.symbol.xxx')` 的名字只在编译期校验，写错报 `Unknown resource name`。SDK 不提供可读清单，
所以有一份从编译器自己的注册表导出的表：

```powershell
Get-Content tools\system-symbols.txt | Select-String '^(device|pc|laptop|computer)'
```

见 [tools/README.md](tools/README.md)，含重新生成的方法（SDK 升级后用）。

**注意**：名字存在只说明编译器接受，**不代表字形好看或语义合适** —— 那必须上机看。
`display` 这个名字看着像显示器，实际画出来是一支铅笔。

### 官方文档与 skill

```powershell
devecocli docs search "Chip 组件"        # 本地官方文档库
devecocli docs read "<documentId>"       # 读全文（search 输出里第一列）
devecocli docs catalog                   # 有哪些目录
devecocli skills list                    # 官方 skill 清单（61 个）
devecocli skills add --skill hmos-arkui-develop-skill --project .
devecocli check lint <path>              # 代码检查
devecocli check compat                   # API 兼容性扫描
```

已装的三个 skill：`hmos-arkui-develop-skill`（ArkTS/ArkUI 陷阱与 API 速查）、
`hmos-design-visual-mobile`（视觉规范）、`hmos-arkts-deprecated-interface-checker`（废弃接口）。
装完在 `.claude/skills/` 下，已在 `.gitignore` 里。

### 签名

`build-profile.json5` 里的签名配置含**明文密码**，属于本机私有。本项目对它设了
`git update-index --skip-worktree build-profile.json5`：本地生效、git 看不到改动。

**换机器要重做**：`devecocli auth login` → `devecocli signature generate`（需要华为账号登录）。
新机器上先 `git update-index --no-skip-worktree build-profile.json5` 再生成，否则生成的内容不会
被 git 看到 —— 其实也不需要它看到，生成完直接构建即可。

---

## 构建

先决条件：Windows + PowerShell 7、DevEco Studio（含 OHOS NDK）、Rust（`stable-x86_64-pc-windows-gnu`
工具链 + `aarch64-unknown-linux-ohos` target）、mingw-w64 binutils。

```powershell
# 1. 一次性环境准备：C:\ohos-ndk / C:\ohos-libs 两个无空格 junction、交叉编译工具链、
#    以及给目标平台交叉编译的 libsodium
pwsh -File setup_ohos_toolchain.ps1
pwsh -File build_libsodium_ohos.ps1

# 2. 编译 Rust 核心 + 桥接，并把 .so 部署到 entry/libs/<abi>/
#    真机是 arm64-v8a，DevEco 模拟器是 x86_64；entry/build-profile.json5 的 abiFilters
#    同时列了这两种，所以"装到真机上用"的包必须带 arm64 的那份。
#    缺了对应架构的 .so，HAP 仍然能装、能启动，但原生模块是 undefined：
#    登录、保存服务器配置都会失败，logcat 里是 "Cannot read property mainLoadAb of undefined"。
pwsh -File build_bridge.ps1            # arm64-v8a（真机必需）
pwsh -File build_bridge_x86_64.ps1     # x86_64（模拟器用；只上真机可跳过）

# 3. 打包 HAP（DevEco 的 hvigor）
.\hvigorw.bat assembleHap --mode module -p product=default -p module=entry@default

# 3.5 打包后自检：会拿 abiFilters 和包里实际带的 ABI 对照，缺哪个 ABI 直接失败
pwsh -File check_hap_native.ps1 -Hap entry\build\default\outputs\default\entry-default-signed.hap

# 4. 装机
hdc install -r entry\build\default\outputs\default\entry-default-signed.hap
```

第 2 步也可以只做类型检查，几百毫秒级，改 Rust 时常用来快速验证：

```powershell
$env:OHOS_NDK_HOME = "C:\ohos-ndk"
pwsh -File rust_ohos_build.ps1 -Check -Package rustdesk-ohos-bridge -Features ""
```

`check_bridge_surface.ps1` 校验三层导出面一致（Rust 的 `#[napi]` 导出、`index.d.ts` 声明、
`RustDeskBridge.ets` 里的转发），数量对不上会直接失败——加删桥接函数必须同步改这三处。
`check_hap_native.ps1` 校验打出来的 HAP 里真的有 `.so`（`entry/libs/` 不在 git 里，只跑打包会得到
一个"能装能启动、却找不到核心"的包）。`check_ui_consistency.ps1` 与 `check_pure_helpers.ps1`
校验样式字面量与 `common/` 纯函数，提交前也要跑——完整清单见 [`CONTRIBUTING.md`](CONTRIBUTING.md)。

**签名**：`build-profile.json5` 里**没有**签名配置。用 DevEco Studio 打开工程，
`File > Project Structure > Signing Configs` 让它按本机证书生成一次即可（它会写回该文件，
但那个文件里的密码只应留在本机，不要提交）。不签名也能 `assembleHap`，产物是
`entry-default-unsigned.hap`，只是装不到设备。

**hvigor 插件**：命令行直接 `hvigorw` 需要 `@ohos/hvigor-ohos-plugin` 可解析。用 DevEco Studio
打开一次工程它就会建好 `node_modules`（指向 IDE 自带工具链的 junction）；纯命令行环境需要先让它
能解析到该插件，否则会报 `Cannot find module '@ohos/hvigor-ohos-plugin'`。

---

## 兼容性

- 协议与 RustDesk 一致：可以连 RustDesk 的公共/自建服务器，也可以被 RustDesk 客户端连。
- 交互按移动端重做：单指滑动滚动、长按右键、长按后拖动拖拽、双指捏合缩放、三指调键盘。
- 与原版客户端的差异、未实现的功能记录在 `FEATURE_PARITY.md`；真机验证情况记录在
  `DEVICE_TESTS.md`（**已验项标 ✅ 并附证据，未验项明确标注，不做推测性声明**）。

## 许可与来源

本项目是 RustDesk 的衍生作品，以 **AGPL-3.0** 发布（全文见 [`LICENCE`](LICENCE)）。
分发二进制时需一并提供对应源码。上游版权归 RustDesk 作者所有；本仓库的 ArkTS 层与对核心的修改
版权归本项目作者所有。来源、修改清单与第三方库许可见 [`NOTICE.md`](NOTICE.md)。
