# 来源、修改说明与第三方许可

RD远控（本仓库）是 RustDesk 的衍生作品。AGPL-3.0 要求分发时保留上游版权声明、标注修改，
并以同一许可证发布修改后的版本——这份文件就是那份标注。

## 上游来源

- 上游项目：RustDesk — https://github.com/rustdesk/rustdesk
- 许可证：GNU Affero General Public License v3.0（全文见 `LICENCE`）
- 本仓库 `core/` 取自 RustDesk 的 Rust 树；`core/Cargo.toml` 中的版权声明
  （`authors`、`LegalCopyright = "Copyright © 2026 Purslane Tech Pte. Ltd."`）原样保留。
- 上游版权与署名归 RustDesk 作者及其贡献者所有。本项目**不是** RustDesk 官方项目。

## 本项目的修改（相对上游）

时间：2026 年。范围：

| 部分 | 修改内容 |
|---|---|
| 新增 | HarmonyOS NEXT 客户端：`entry/`（原生 ArkTS UI）、`AppScope/`、DevEco 工程配置、构建脚本 |
| 新增 | `native/`：N-API 桥接 crate，把核心导出为 `librustdesk_ohos.so`，替代原 Flutter 层 |
| 修改 | `core/libs/hbb_common`：`target_env = "ohos"` 条件编译（服务端路径不依赖 machine-uid / mac_address，去掉 x11 依赖，APP_HOME_DIR 与配置目录在鸿蒙上可用） |
| 修改 | `core/libs/scrap`：新增 `ohos.rs` 音视频采集/解码后端（OH_VideoDecoder + 直传 NV12） |
| 修改 | `core/src/flutter.rs`、`core/src/flutter_ffi.rs`：鸿蒙专用的事件队列与帧通道（无 Dart isolate） |
| 新增 | `native/src/blit.rs`：NV12→RGBA 转换与缩放合一的渲染路径（画面从解码到上屏只走一遍）|

`patches/hbb_common/` 保留上述 hbb_common 改动的 patch 原文，便于追溯。

## 第三方组件

`core/` 内含多个独立许可的组件，各自的许可证与版权声明原样保留，未做删改。主要包括：

| 组件 | 位置 | 许可证 |
|---|---|---|
| enigo | `core/libs/enigo/LICENSE` | MIT |
| nix | `core/libs/nix/LICENSE` | MIT |
| rdev | `core/libs/rdev/LICENSE` | MIT |
| MSI 安装包文本 | `core/res/msi/Package/License.rtf` | 见文件 |

其余 Rust 依赖的许可证由 `Cargo.lock` 确定，可自行核验其 crate 元数据。

## 商标

“RustDesk” 是 RustDesk 项目的名称/商标，不在 AGPL-3.0 的授权范围内。本仓库在描述**兼容性**与
**来源**时使用该名称，不主张任何商标权利；本项目的产品名为 **RD远控**。

