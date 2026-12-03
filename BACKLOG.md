# 待办与未决问题（防止遗忘）

> 这份文件是**本地兜底清单**。正常情况下这些内容应该在 GitHub issue 里；写在这里是因为
> 2026-12-03 收尾时 GitHub MCP 连接不通（`couldn't be reached: EOF`），无法建 issue / 留言。
> MCP 恢复后应当把本文件内容搬进对应 issue，然后删除本文件。

最后更新：2026-12-03，对应提交 `10a59c8`

---

## 一、已确认要做、但本期没做

### B1. 硬件直出（性能，唯一根治办法）

**现状实测**（2026-12-03 真机，对端 1920×1080 → surface 2848×1276，8 线程）：

```
lock 1.1~1.8 ms  +  convert 26.5~38.1 ms  +  flush 6.4~9.2 ms  =  33~49 ms
```

- 两个平台图形调用合计只占 7~11ms，**转换本身占 26~38ms**；
- 单位成本 ≈ **7.2 ns / 输出像素**；早先记录的"多线程 6.2ms"对应约 0.9M 输出像素，换算下来同一水平
  —— 不是变慢了，是要画的像素多了 4 倍。

**方案**：`OH_VideoDecoder_SetSurface(codec, window)`，解码器直接渲染进 surface，CPU 不参与转换。

**代价**：核心不再拿得到 RGBA 帧，`ohos_take_rgba` / `native/src/blit.rs` 要改成分支；
捏合"就地重画缓存帧"（`redraw_cached`）要换成调整 buffer 几何或投递 transform。

**落地前必须确认（均未核实，不得当已确认）**：
1. 直出模式下解码器输出尺寸与 surface 不匹配时，系统自动缩放还是直接失败？
2. `set_display_mode` / `set_display_scale` 在直出下还有意义吗？缩放是否只能靠 buffer 几何？
3. 对端分辨率变化（`OH_ERR_STREAM_CHANGED`）时 surface 是否要重建？
4. 直出与当前同步模式如何共存？必须保留可回退的 CPU 路径。

**验收**：整帧 < 10ms；捏合连续无回弹无闪；切分辨率/旋转/退出再进不黑屏；保留回退路径。

### B2. `pages/` 下的字面量（UI 一致性，剩余部分）

`components/` 已令牌化（`10a59c8`），但 `pages/` 没动——它是"同一角色五种高度"的主要来源：

| 文件 | `.height(<数字>)` | `space: <数字>` |
|---|---|---|
| `RemoteSessionPage.ets` | 16 | 15 |
| `FileTransferPage.ets` | 7 | 8 |
| 其它页面 | 5+ | 9+ |
| **合计** | **28** | **32** |

复现（`**` 在 `Select-String -Path` 里只匹配一层，必须递归枚举）：

```powershell
$ets = Get-ChildItem entry\src\main\ets -Recurse -Filter *.ets
($ets | Select-String -Pattern '\.height\(\d+\)' -AllMatches | ForEach-Object { $_.Matches.Count } | Measure-Object -Sum).Sum
```

另有两处已知的具体问题：
- `RemoteSessionPage.ets:2131` 的 `borderRadius(16)` 应改 `radius_card`；
- `AddressBookTab` 搜索框用 `control_height(40)`，但 `DESIGN.md §3` 要求输入框用 `field_height(48)`
  —— **这是文档与代码的矛盾，需要设计决策**：改文档还是改代码。

### B3. `FileTransferPage` 空态 + 文件传输真机验证

- 空态仍是"一行 Text"（无图标、无操作）。`EmptyState` 组件已存在，补丁思路：套 `EmptyState({ compact: true })`
  + 一个「刷新」按钮调 `this.reload()`（`home_refresh` 文案已存在，此前全仓未使用）。
- 该页缺"目录为空"以外的提示文案，加 hint 需要动 `string.json`（新增 `files_empty_hint`）。
- **#10（只 add 不 start）的修复从未在真机验证过**：`sessionStart` 已补（`2768217`），但文件传输页
  能否真正连上对端、能否列出对端目录，**没有设备证据**。

### B4. `licenses/` 半成品

`10a59c8` 新增了 `licenses/` 共 334 个文件：

- 332 个 `<crate>-<version>-<SPDX>.txt`，其中 **7 个是"未能取到原文"的说明文件**：
  `crc-catalog`、`dart-sys`、`enum-map`、`fon`、`repng`、`scrap`、`stunclient`；
- 7 个非 Rust 原生组件（libsodium、opus、openssl、zstd、libwebm、kcp、libc++_shared）；
- `licenses/INVENTORY.md`（机器生成的清单）。

**缺口**：
1. `licenses/README.md` **不存在**，但 `INVENTORY.md` 引用了它 —— **死链**；
2. 这些文本**没有打进 HAP**（没进 `rawfile`），所以分发义务仍未满足——应用内「关于与许可」
   （`SettingsTab.buildLicenceSheet`）只给了清单和仓库链接；
3. 7 个"未取到原文"的组件需要人工补。

**决定**：用户已明确合规优先级下调，本期不做。保留目录不影响任何代码，也可整目录删除。

### B5. `PRIVACY.md` 未创建

隐私政策草案没写（#5）。上架硬门槛，但需要先定口径：哪些数据算"收集"、日志是否算、是否提供关闭入口。

---

## 二、需要用户拍板的未决问题

| # | 问题 | 我的建议 | 影响 |
|---|---|---|---|
| Q1 | **V16：对端 Windows 无视 `show-remote-cursor`，仍把光标画进画面** | 接受画面里那一个光标，把判定从"不能有"改成"任何时候只有一个" | 不改代码，只改验收口径；若坚持要隐藏，只能在对端配置里关，我们保证不了 |
| Q2 | #12 锁中毒：`panic="abort"` 下前提不成立，热路径也没找到会 panic 的代码 | 转成 `DEV_STANDARD.md` 的一条守则后关闭 | 不转就一直挂着一个"不成立"的 issue |
| Q3 | #18 平移画面（缩放后拖动视野） | 先不做；若要做得给核心加 offset 接口，是**新功能**不是修 bug | 现在放大后看不到画面边缘，实际使用受限 |
| Q4 | #44 范围：音频 / 远程终端 / TCP 隧道 | 确认不做，然后从设置页与 `FEATURE_PARITY.md` 彻底移除 | 不确认就会一直出现"开关什么都没做" |
| Q5 | #34 剩余：F1–F12、Win 键、多行粘贴 | 建议补 F 键与多行粘贴，Win 键价值低 | 键盘面板目前只有字母/数字/常用组合 |
| Q6 | 本轮 UI 改动**未经真机目视确认**：`font_body` 15→16（38 处）、主连接按钮 44→40、两处空态新增图标、`sys.symbol.clock` 是否渲染 | 下次装包时看一眼 | 可能出现折行/图标空白 |

---

## 三、本轮已知的真机验证缺口

`VERIFY.md` 共 V1–V46，**已验**：V3、V5、V8、V8a、V11、V14、V14a、V41、#45 扫描按钮；
**明确未通过**：V16。
其余全部**未执行**——设备已释放，且有相当一部分需要另一台设备配合（扫码、文件传输）。

最该优先补验的三条：
1. **V33–V36 文件传输**（#10 的修复至今无设备证据）
2. **V27–V27e 键盘**（本轮重写了发送路径，风险最高）
3. **V16 光标**（已定性，只差口径确认）

---

## 四、GitHub MCP 故障记录

2026-12-03 收尾时 `github` MCP 全部工具返回 `couldn't be reached: EOF`（含只读的 `list_issues`），
因此本轮**未能**向 issue 追加留言，本文件即为替代。恢复后需要：

1. 把 B1 建成新 issue（性能/待办）；
2. 把 B2、B3、B5 的内容并入 #61 / #35 / #5；
3. 把 B4 并入 #9（并注明"用户已决定本期不做"）；
4. 把 Q1–Q6 作为一条评论追加到 #1（跟踪 issue）。
