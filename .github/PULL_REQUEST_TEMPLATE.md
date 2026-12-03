## 📋 Pull Request 描述

<!-- 简述本次改动做了什么、为什么。关联的 issue 请写在下面。 -->

### 关联 Issue

- Refs / Fixes：<!-- 例：Fixes #10 -->

### 变更类型

- [ ] 🐛 Bug 修复（非破坏性）
- [ ] ✨ 新功能
- [ ] ⚡ 性能 / 重构
- [ ] 📝 文档
- [ ] 🔧 构建 / CI / 依赖
- [ ] 💥 破坏性变更（Breaking Change）

### 影响面

- [ ] `entry/src/main/ets`（ArkTS UI / 平台层）
- [ ] `native/src`（N-API 桥接 / 渲染）
- [ ] `core/**`（Rust 核心，含上游 vendored 树）
- [ ] `entry/src/main/module.json5`（权限 / Ability）
- [ ] 构建脚本（`*.ps1` / `hvigor`）
- [ ] 仅文档 / 配置

### 质量自查（本地跑过再勾）

- [ ] `pwsh -File check_bridge_surface.ps1` 通过（三层导出数量一致）
- [ ] `pwsh -File check_ui_consistency.ps1` 通过（样式字面量归零）
- [ ] `pwsh -File check_pure_helpers.ps1` 通过
- [ ] 动过 `native/` 或 `core/` 时：`build_bridge.ps1` + `check_hap_native.ps1` 通过
- [ ] 动过 `ets` 时：`assembleHap` 通过
- [ ] 新增/修改桥接导出时：三层（`native/src/lib.rs`、`index.d.ts`、`RustDeskBridge.ets`）已同步
- [ ] 新增用户可见文案：`base` 与 `en_US` 的 `string.json` 已同时加键
- [ ] 新增尺寸/颜色/字号：走资源令牌，没有新的裸字面量
- [ ] 没有提交 `build-profile.json5` / `entry/libs/` / `*.hap` / 签名材料
- [ ] 日志没有新增 `JSON.stringify(e)`（用 `messageOf`）

### 真机验证（`VERIFY.md`）

<!-- 只勾真机实测过的条目；没验的保持未勾，并在下方说明。 -->

- [ ] V__（现象：）
- [ ] V__（现象：）

### 风险与回滚

<!-- 这个改动最坏会怎样坏？怎么回滚？涉及数据/签名的必须写。 -->
