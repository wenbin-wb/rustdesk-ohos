# RD远控（HarmonyOS NEXT）

RD远控 是一款鸿蒙远程桌面客户端：**兼容 RustDesk 协议**，可与 RustDesk 的服务端、桌面端互通，
连上之后操作对方的桌面。

UI 是**原生 ArkTS**（不是 Flutter），核心是 Rust 实现，经 N-API 桥接成 `librustdesk_ohos.so`
由 ArkTS 调用。

> **非官方项目。** 本项目基于 [RustDesk](https://github.com/rustdesk/rustdesk)（AGPL-3.0）二次
> 开发，遵循 AGPL-3.0 发布；上游版权归其作者所有。具体的来源、修改说明与第三方许可见
> [`NOTICE.md`](NOTICE.md) 与 [`LICENCE`](LICENCE)。

---

## 目录结构

| 路径 | 内容 |
|---|---|
| `entry/` | ArkTS 应用：页面、组件、平台封装、资源 |
| `AppScope/` | 应用级配置与图标 |
| `native/` | N-API 桥接 crate（`rustdesk-ohos-bridge`），导出 `librustdesk_ohos.so` |
| `core/` | Rust 核心（`core/src`）+ 各子 crate（`core/libs/*`） |
| `patches/hbb_common/` | 上游 `hbb_common` 的四个鸿蒙改动，以 patch 形式留档（核心树里已应用） |
| `*.ps1` | 构建脚本，见下 |
| `HANDOFF.md` | 交接文档：做过什么、为什么、踩过哪些坑（**第一次读这个**） |
| `VERIFY.md` | 真机验收表（V1–V46），每条写明"不符合时说明什么" |
| `CONTRIBUTING.md` | 提交前必须跑哪些检查、分支/提交/样式约定 |
| `RELEASING.md` | 版本号、签名、产物命名、tag 与 Release 流程 |
| `SECURITY.md` | 漏洞上报渠道与"不要贴什么"（对端密码/设备 ID） |
| `CHANGELOG.md` | 用户可见的变更记录 |
| `DEVICE_TESTS.md` | 真机验证清单与实测结论 |
| `GESTURES.md` | 手势设计（触摸/鼠标两种模式） |
| `DESIGN.md` / `PLAN.md` / `FEATURE_PARITY.md` | 架构、计划、与 RustDesk 客户端的差距表 |
| `OHOS_DECODER_DESIGN.md` | 视频解码与渲染路径 |

`core/` 取自 RustDesk 的 Rust 树，其中 `core/libs/hbb_common`、`core/libs/scrap`、
`core/src/flutter.rs` 等带有 `target_env = "ohos"` 的条件编译分支。**没有 submodule**，
克隆下来即可构建。

---

## 验证

改完代码、装到真机之后，按 [VERIFY.md](VERIFY.md) 逐条验收；清单里每条都写了"不符合说明什么"，可以直接回报成 issue。

## 构建

先决条件：Windows + PowerShell 7、DevEco Studio（含 OHOS NDK）、Rust（`stable-x86_64-pc-windows-gnu`
工具链 + `aarch64-unknown-linux-ohos` target）、mingw-w64 binutils。

```powershell
# 1. 一次性环境准备：C:\ohos-ndk / C:\ohos-libs 两个无空格 junction、交叉编译工具链、
#    以及给目标平台交叉编译的 libsodium
pwsh -File setup_ohos_toolchain.ps1
pwsh -File build_libsodium_ohos.ps1

# 2. 编译 Rust 核心 + 桥接，并把 .so 部署到 entry/libs/arm64-v8a/
pwsh -File build_bridge.ps1

# 3. 打包 HAP（DevEco 的 hvigor）
.\hvigorw.bat assembleHap --mode module -p product=default -p module=entry@default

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
