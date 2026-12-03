# 发版流程

## 1. 版本号只有一个来源

`AppScope/app.json5` 的 `versionCode` / `versionName` 是唯一事实来源。
`entry/oh-package.json5` 与 `entry/src/main/types/librustdesk_ohos/oh-package.json5` 里的
`version` 是它的副本，发版前必须一致（未来由脚本校验）。

- `versionCode`：整数，每次发版递增。约定 `10000 + 发版序号`（当前 `10500` / `1.5.0`）。
- `versionName`：用户可见版本，与 tag 一致（`v1.5.0`）。

## 2. 发版前检查（一条都不能跳）

```powershell
pwsh -File build_bridge.ps1
.\hvigorw.bat assembleHap --mode module -p product=default -p module=entry@default
pwsh -File check_hap_native.ps1            # 包内必须有 .so 与 libc++_shared.so
pwsh -File check_bridge_surface.ps1        # 三层导出数量一致（当前 107）
pwsh -File check_ui_consistency.ps1        # 样式字面量归零
pwsh -File check_pure_helpers.ps1          # 纯函数断言
```

然后按 `VERIFY.md` 在真机上过一遍；**只有真机验过的项才能写进发行说明**。

## 3. 签名

- 上架/分发必须用**发布证书 + 发布 profile**（debug 证书只能装单台设备，商店不收）。
- 签名材料只放本机 `~/.ohos/config` 或 CI 的 `release` Environment secret；
  **不要**写进 `build-profile.json5`（已发生一次，见 issue #8）。
- 发布包内 `module.json` 的 `debug` 必须是 `false`。

## 4. 产物命名与归档

```
RDRemote-<versionName>-<versionCode>-<yyyyMMdd>-<git短sha>.hap
RDRemote-…-<…>.hap.sha256
```

归档内容：HAP、sha256、`CHANGELOG.md` 对应条目、`licenses/INVENTORY.md`。
签名包与未签名包不要混放。

## 5. tag 与 Release

1. 更新 `CHANGELOG.md`（`[Unreleased]` 改成本次版本号并补日期）；
2. 提交 `chore(release): vX.Y.Z`；
3. `git tag vX.Y.Z && git push origin vX.Y.Z`；
4. 在 GitHub Release 里贴 CHANGELOG 段落（分类由 `.github/release.yml` 生成）；
5. 附上 HAP + sha256（大文件不进 git）。

## 6. 上架前

见 `RELEASE_READINESS.md` 与 issue #1 的验收清单：隐私政策、权限文案、自有图标、
应用内开源许可页、商店素材、release 证书/profile。**任何一条没勾都不能提交审核。**

## 7. 回滚

- 应用市场侧：用上一版 HAP 重新提交，`versionCode` 仍要递增。
- 代码侧：`git revert` 对应提交，不要强推 `main`。
