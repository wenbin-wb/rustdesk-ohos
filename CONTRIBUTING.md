# 参与开发

## 环境

先读 `README.md` 的「构建」一节，按顺序准备环境：

```powershell
pwsh -File setup_ohos_toolchain.ps1        # 一次性：NDK junction、mingw、openssl、opus
pwsh -File build_libsodium_ohos.ps1        # libsodium（交叉编译）
pwsh -File build_bridge.ps1                # Rust 核心 + 桥接 -> entry/libs/arm64-v8a/
.\hvigorw.bat assembleHap --mode module -p product=default -p module=entry@default
pwsh -File check_hap_native.ps1            # 确认 .so 真的进了包
```

> `entry/libs/` 不在 git 里。只跑 `assembleHap` 也能打出一个"能装、能启动、但找不到核心"的包——
> 装到设备上表现为连不上任何设备且没有报错。**每次交付前必须跑 `check_hap_native.ps1`。**

## 提交前必须跑的检查

| 改动面 | 必须跑 |
|---|---|
| 任何改动 | `pwsh -File check_bridge_surface.ps1`、`pwsh -File check_ui_consistency.ps1`、`pwsh -File check_pure_helpers.ps1` |
| 动 `native/src` / `core/` | 上面 + `build_bridge.ps1` + `check_hap_native.ps1` |
| 动 `entry/src/main/ets` | `assembleHap` + 真机按 `VERIFY.md` 对应编号回归 |
| 动桥接导出（`#[napi]` / `index.d.ts` / `RustDeskBridge.ets`） | **三层必须同步改**，`check_bridge_surface.ps1` 会校验数量 |

CI（`.github/workflows/static.yml`）会在 PR 上跑前三个脚本 + secret 扫描 + JSON5 语法检查。

## 约定

- **分支**：`main` 受保护，改动走 PR；分支名 `feat/…`、`fix/…`、`docs/…`、`chore/…`。
- **提交信息**：一句话说清"改了什么、为什么"，可中文；关联 issue 写 `Refs #N` / `Fixes #N`。
- **不改格式化无关行**：一个 PR 只做一件事，避免 `git blame` 失效。
- **样式值**：新增尺寸/间距/颜色/字号必须走资源令牌（`entry/src/main/resources/base/element/*`）；确实需要字面量时，先加令牌再写白名单，并说明原因。
- **文案**：用户可见文案一律走 `$r('app.string.*')`，中英文两份 `string.json` 同步加键（注意 `en_US` 与 `base` 的键集合必须一致）。
- **不许提交**：`build-profile.json5`（含本机签名配置）、`entry/libs/`、`*.hap`、`*.p12/*.p7b/*.cer`、`local.properties`。`.gitignore` 已覆盖这些，但 `build-profile.json5` 是特例——**签名配置只留在本机**。
- **日志**：不要用 `JSON.stringify(e)`（`Error` 的 message 不可枚举，会记成 `{}`），用 `messageOf(e)`。
- **真机结论**：只有真机实测才能写"通过"；只过编译的写"未验证"。

## 真机验证

`VERIFY.md` 是这一轮的真机验收表（V1–V46）。PR 里请勾选你实际验过的编号，并附一句现象描述；
没验的保持未勾选，不要推测。

## 报告问题

用 issue 模板（Bug / 功能请求）。日志请贴 `rs_rCURRENT.log` 的关键行（`hdc file recv` 可取），
并注意**不要贴对端密码、他人设备 ID、剪贴板内容**（见 `SECURITY.md`）。
