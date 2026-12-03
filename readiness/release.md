# 发布工程化 / 构建可复现性 / 供应链审计（task-5）

- 审计对象：`rustdesk-ohos` @ `1784938`（唯一提交）；工作区有 1 处未提交改动：`M build-profile.json5`
- 审计时间：2026-12-02；审计机器：Windows 10 19041（PowerShell **5.1**，无 `pwsh`），路径 `D:\Users\USER220350\DevecostudioProjects\rustdesk-ohos`
- 方法：git 历史检索 + HAP 双包解包 + 全仓 grep + 实测工具链存在性 + 读取 hvigor 构建日志 `.hvigor/outputs/build-logs/build.log`
- 只读审计：除本文件外未修改任何源文件，未 git 提交

---

## 0. 结论：**不能**

> **在一台干净的 Windows 机器上，从当前仓库（HEAD `1784938` + 工作区）克隆 → 出「可上架包」这条链路不成立。**
> 而且不止是"上不了架"：按 README 四步走完，产出的 signed HAP **装上后核心必然 dlopen 失败**（包内没有 `.so`）。

阻断清单（按顺序，前三条单独成立即阻断）：

| # | 阻断点 | 证据 |
|---|---|---|
| 1 | signed HAP 内**没有** `libs/arm64-v8a/librustdesk_ohos.so`，而构建链路**不校验**，仍报 BUILD SUCCESSFUL | HAP 解包 18 entries 无 `libs/`；`build.log:608-613` `ProcessLibs... after 7 ms`；`intermediates/libs/default` 为空；`build.log:1247` `BUILD SUCCESSFUL` |
| 2 | 唯一签名材料是 **debug 证书 + debug profile**，profile `"type":"debug"` 且绑定单台设备 `device-ids:["19ACE…"]`，**不能分发、不能上架** | `~/.ohos/config/…p7b` 内容；`build-profile.json5:24` `keyAlias:"debugKey"`；`build.log:18` `build mode debug` |
| 3 | 构建链**单机绑定 + 版本不锁**：C:\ohos-ndk、C:\ohos-libs、D:\Program Files\Huawei\DevEco Studio、~\mingw-tools、C:\ohos-vcpkg-root 全为绝对路径；ohos-openssl 取 `refs/heads/main`；无 CI | `.cargo/config.toml:30,31,34,56`；`setup_ohos_toolchain.ps1:32,34,45,160`；本机 `Test-Path` 上述 6 个路径**全为 False**，`Get-Command pwsh` **False** |

**"有条件能"**需要同时补齐（缺一不可）：
1. 回归 P0-1（打包断言 + `.so` 入包）；2. 换 release 证书/ release profile 并以 `buildMode=release` 打包（P0-2）；3. 工具链参数化 + 版本/校验和锁定 + 自托管 CI（P0-3 / P1-1 / P1-2）；4. 版本单一来源 + 产物命名 + tag/CHANGELOG（P1-5）；5. 许可与交接文档补齐（P1-3 / P1-7）。
其中第 2 项依赖华为 AGC 组织身份审批，**不是纯代码问题**，所以现在只能给"不能"。

**本机同样不能完整重建本轮产物**：`Test-Path C:\ohos-ndk`、`C:\ohos-libs`、`~\ohos-libs`、`~\mingw-tools\mingw64\bin\gcc.exe`、`~\ohos-openssl\…\libcrypto.a`、`C:\ohos-vcpkg-root\installed\arm64-linux` **全部 False**；`~\ .cargo\bin\cargo.exe` 不存在；`pwsh` 不存在（`$PSVersionTable.PSVersion = 5.1.19041.4522`），而 `build_bridge.ps1:51,218`、`setup_ohos_toolchain.ps1:222,252` 都直接 `& pwsh -File …`。

### 统计

| 级别 | 条数 |
|---|---|
| P0 | 3 |
| P1 | 7 |
| P2 | 9 |
| P3 | 6 |
| 文档订正 | 18 条 |

---

## 1. P0 —— 阻断

### P0-1 HAP 缺 `.so`，且打包链路对原生库零校验

**现状**
- `entry/build/default/outputs/default/entry-default-signed.hap` = **1,412,930 B**（1.35 MiB）；zip 内 **18** 个 entry，最大的是 `ets/modules.abc` 881,448 B 与 `ets/sourceMaps.map` 352,940 B；**没有 `libs/` 目录，也没有任何 `.so`**。unsigned（1,364,206 B，17 entries）同样没有。
- 打包任务 `entry:default@ProcessLibs` **7 ms 完成**（`build.log:608-613`），`intermediates/libs/default`、`stripped_native_libs/default` 均为空目录；`build.log:671` `…intermediates\binxo\default … is not exists, just ignore.` → 少库只被 "just ignore"。
- `build.log:1247` `BUILD SUCCESSFUL in 17 s 319 ms`，`PackageHap` 714 ms（`:1227`）、`SignHap` 1,492 ms（`:1238`）照常执行。
- 全仓 `Get-ChildItem -Recurse -Filter *.so` → **0 个**（含 build 目录）。`.gitignore:19` 忽略 `entry/libs/`，`build_bridge.ps1:68-71` 才把 `.so` 拷进 `entry/libs/arm64-v8a/`。
- ArkTS 之所以"编译得过去"：`entry/oh-package.json5:6-9` 把 `librustdesk_ohos.so` 声明为 `file:./src/main/types/librustdesk_ohos` 的**类型桩**，`entry/src/main/types/librustdesk_ohos/index.d.ts` 提供形状 → 只做类型检查，不校验实体文件。`build.log:57,251` `Collected Dependency: …\src\main\types\librustdesk_ohos` 即此。

**影响**：`import nativeModule from 'librustdesk_ohos.so'`（`entry/src/main/ets/platform/RustDeskBridge.ets:20`）在设备上 dlopen 失败，设置页"核心版本"显示 `—`（`TESTING.md:71` 自己写了这就是"没装载"），连接流程全废。当前 signed HAP **不可用**，且这是"构建成功但产品全损"的典型——把 `BUILD SUCCESSFUL` 当验收口径必然漏掉。

**建议**：新增 `verify_hap.ps1`（S/M），作为**发布唯一门禁**：
```
解包 HAP → 断言 libs/arm64-v8a/librustdesk_ohos.so 存在且 >0
        → 断言 libs/arm64-v8a/libc++_shared.so 存在（build_bridge.ps1:82-94 的随包 libc++）
        → 断言 ets/sourceMaps.map 不存在（release）
        → 断言 pack.info versionCode/versionName == AppScope/app.json5
        → 输出 sha256
```
并把 `entry/libs` 作为流水线产物归档（而不是本地手工遗留）。同时把 `no sign / no .so` 从"警告"改成 `throw`。

**工作量**：S（脚本 ≈ 1 天；接入 CI 另计）

---

### P0-2 只有 debug 签名：产物不可分发、不可上架

**现状**
- 工作区 `build-profile.json5:18-32` 新增 signingConfigs，`type:"HarmonyOS"`，`keyAlias:"debugKey"`，cert/profile/store 全部指向 `C:\Users\USER220350\.ohos\config\default_rustdesk-ohos_LUeserEtKgaOO5v3KCoJghaicJBut8eGFCHpGJ1Z2SA=.{cer,p7b,p12}`。
- `…p7b` 明文内容（实测 dump）含：`"type":"debug"`、`"apl":"normal"`、`"app-feature":"hos_normal_app"`、`"bundle-name":"com.wenbin.rdremote"`、`"debug-info":{"device-ids":["19ACE3758A9F233F5C97FB2867C981D74419D6172BEA3BB135C0671243ED2131"],"device-id-type":"udid"}`、有效期 2026-12-02 → 2027-12-02。
- 产物确实由该材料签名（`build.log:1238` `SignHap`，输出 1.41 MB vs unsigned 1.36 MB，差值即签名块），且 `build.log:18` `Start initialize project's product build option map with build mode debug.` → **debug 模式 + debug 证书**。
- 仓库虽在 `build-profile.json5:49-56` 声明 `buildModeSet: [debug, release]`，但**没有任何 release signing material、也没有任何 release 构建记录**（`.hvigor` 全部日志都是 debug）。

**影响**：debug profile 绑定单台 UDID，换设备/给测试同事都装不上；AppGallery 不接受 debug 证书签名包。当前"能装到 LMR-AL10（`HANDOFF.md:415`）"是单机事实，不可复制。

**建议**：走 AGC 申请 release 证书 + release profile（或 release 版 p12/p7b），在 `signingConfigs` 增加第二个条目；发布命令固定 `-p buildMode=release`；`verify_hap.ps1` 增加"签名 profile 内 `type != debug`"断言（可用 `hapsigntool`/profile 解析）。

**工作量**：M（代码/脚本 S，组织审批与账号流程占大头）

---

### P0-3 构建链不可复现（单机绝对路径 + 未锁版本 + 本机环境已残缺）

**现状**
- 硬编码/单机绑定路径（全部绝对）：
  - `.cargo/config.toml:30-31` `linker/ar = C:/ohos-ndk/llvm/bin/…`；`:34` `--sysroot=C:/ohos-ndk/sysroot`；`:56` `-C link-arg=C:/ohos-libs/prefix-sodium/lib/libsodium.a`
  - `rust_ohos_build.ps1:22,26,29,30,61,103`（`~\ .cargo`、`C:\ohos-ndk`、`~\mingw-tools`、`~\ohos-openssl`、`C:\ohos-vcpkg-root`、`C:\ohos-libs`）
  - `build_bridge.ps1:35` `$NdkLink = "C:\ohos-ndk"`
  - `setup_ohos_toolchain.ps1:32` `[string]$DevEco = "D:\Program Files\Huawei\DevEco Studio"`；`:34` `C:\ohos-ndk`；`:45` `C:\ohos-vcpkg-root`
  - `hvigorw.bat:26-32` 硬编码 `D:\Program Files\Huawei\DevEco Studio\…`（SDK/JBR/node/hvigor）
- 版本不锁 / 无校验和：
  - `setup_ohos_toolchain.ps1:160` `codeload.github.com/ohos-rs/ohos-openssl/zip/refs/heads/**main**` —— 浮动分支，今天能装、明天内容不同
  - `:97-137` mingw 包从 TUNA 目录列表按正则取"最新"，无版本号、无 sha256
  - `:181` opus 1.5.2、`:216` libsodium 1.0.20 版本固定但**无校验和**
  - `.cargo/config.toml:21-25` 把 crates.io 整体替换为第三方镜像 `sparse+https://rsproxy.cn/index/`
- 本机实测缺口（见 §0）：NDK junction、`~\ohos-libs`、mingw、openssl prelude、vcpkg root、cargo/rustup、pwsh **全部缺失**。
- 工具/运行时前提未校验：`setup_ohos_toolchain.ps1:14-28` 只描述、不检查 `pwsh` 版本与 `node`（`node $unzst` 需 Node ≥22，`:117-122`），脚本自身又以 `& pwsh` 调用其他脚本（`:222,252`）；`rust_ohos_build.ps1` 用 `$env:USERPROFILE\.cargo\bin\cargo.exe` 绝对路径，多 rustup 通道/多用户场景直接落空。

**影响**：换人、换机、上云都无法保证得到与"已验证构件"相同的 `.so`；ohos-openssl 漂移可能换掉 OpenSSL 版本；镜像方被投毒即进二进制；版本回退不可复现。

**建议**：
1. 所有路径改为脚本参数 + 环境变量默认（`-NdkLink`/`-WorkDir` 已有雏形，`.cargo/config.toml` 无法参数化 → 改用 `rustc-link-arg` 由 CI 生成临时 config，或用 `CARGO_TARGET_…_LINKER`/`RUSTFLAGS` 环境变量替代文件内绝对路径）；
2. 建 `toolchain-pins.md` / `versions.json`：DevEco Studio 版本、OHOS SDK `26.0.0 (Beta2)`、NDK 版本、mingw 包精确名、ohos-openssl commit、opus/libsodium sha256，并在脚本里硬编码 sha256 校验；
3. `cargo build` 加 `--locked`（`rust_ohos_build.ps1:110-118` 目前没有）；git 依赖 `cargo vendor` 归档供离线/审计。
4. 把"环境自检"做成 `doctor.ps1`（pwsh 版本、node 版本、6 个路径、cargo target、`llvm-readelf`），CI 与本地共用。

**工作量**：L

---

## 2. P1 —— 上架前必须解决

### P1-1 没有 CI、没有自动化测试、没有产物级校验
- 证据：全仓 `Get-ChildItem -Recurse -Depth 2 -Include '.github','.gitlab-ci.yml','Jenkinsfile','azure-pipelines.yml'` 只命中 `core/libs/enigo/.github`、`core/libs/rdev/.github`（上游 vendored crate）；无 `entry/src/ohosTest`、无 `entry/src/test`、无 `*.test.ets`（均 `Test-Path False`）。
- 现有自动化仅两个手工脚本：`check_bridge_surface.ps1`（实跑输出 `Bridge surface OK: 107 exported, 107 declared, 107 called`，exit=0，与 `HANDOFF.md:399` 一致）；`build_bridge.ps1:99-211` 的 NEEDED/undefined 检查。
- 影响：两个脚本都不在"打包 → 出包"链路上，导致 P0-1 这类错误直接过关；没有回归网。
- 建议：见 §4 最小流水线；至少把 `check_bridge_surface` + `verify_hap` + 设备冒烟（`bm install` + `aa start` + hilog 无 dlopen 失败）纳入。
- 工作量：M

### P1-2 供应链：镜像替换、浮动下载、无校验和、无 vendor
- 证据：`.cargo/config.toml:21-25` rsproxy.cn；`Cargo.lock` 共 **1,033** 个 `[[package]]`，其中 **43** 个 `source = "git+…"`（如 `:194` android-wakelock `#d0292e5`、`:998` cacao `?branch=feat/set-file-urls#05e1536`、`:9773` webrtc-util `?rev=db3b07a…`；`Cargo.toml:35-43` 用 `[patch.crates-io]` 指定 webrtc fork、nix path、libxdo-sys stub）；`setup_ohos_toolchain.ps1:160` 浮动 main；`:181,216` 无 sha256。
- 影响：构建输入随时间漂移；"源码 → HAP"不可证；审计无法回答"这个 .so 用了哪些 crate 的哪个版本"（除非有 lock + vendor + 镜像快照）。
- 建议：`cargo vendor` 归档或 CI 缓存 + `--locked`；镜像 URL 固定并记录内容哈希；setup 脚本内置 sha256 常量；对 `ohos-openssl` 固定到具体 commit（而不是 main）。
- 工作量：M

### P1-3 许可合规不完整（AGPL 下游义务 + 第三方清单）
- 证据：`NOTICE.md:29-40` 第三方表只有 enigo/nix/rdev/MSI 四项，并写"其余 Rust 依赖的许可证由 `Cargo.lock` 确定，可自行核验"；但分发物静态链接了 **libsodium (ISC)**、**OpenSSL (Apache-2.0)**、**opus (BSD)**、**libc++_shared (Apache-2.0 with LLVM exception)**（`build_libsodium_ohos.ps1`、`setup_ohos_toolchain.ps1:152-197`、`build_bridge.ps1:82-94`），四项均无 NOTICE 文本；仓库无 `THIRD_PARTY_LICENSES`；`NOTICE.md:8` 只写上游 URL，**没有记录上游 commit/tag**，因此"相对上游的修改清单"（`:14-27`）无法被第三方核验；`NOTICE.md` 也未记录 `portable-pty` 被注释停用（`core/Cargo.toml:113-115`，`Cargo.lock` 中已不存在该包）。
- 影响：上架合规材料不足（应用市场通常要求第三方开源许可清单 + 修改声明）；AGPL 要求"对应源码可得"，但当前无法证明 HAP 对应哪棵树。
- 建议：用 `cargo-about`/`cargo-deny` 生成 `THIRD_PARTY_LICENSES.md`（1,033 crate + 手工补 4 个 C/C++ 库 + `libc++`）；NOTICE 增补"上游 commit = `xxxx`"、工具链下载来源与哈希、portable-pty 停用等修改项；CI 每次发布归档许可证文件与其 sha256。
- 工作量：M

### P1-4 密钥卫生：签名材料存在于**未提交**的 build-profile.json5，含绝对路径与口令
- 证据：`git status --porcelain -uall` → ` M build-profile.json5`；`git diff` 新增 `build-profile.json5:18-32`，其中 `:23,26,28` 是本机 `C:\Users\USER220350\.ohos\config\…` 绝对路径，`:25,29` 是 `keyPassword/storePassword` 的 `0000001B…` 编码串；已提交版本为 `"signingConfigs": []`（`git grep -n signingConfigs HEAD -- build-profile.json5` → `HEAD:build-profile.json5:18`）；`git log --all -S keyPassword` 与 `-S storePassword` **均无输出**；`git log --all -- '*.p12' '*.cer' '*.p7b'` 无输出。
- 结论：**历史是干净的**，风险只在工作区；但 `.gitignore:29-32` 只能忽略 p12/cer/p7b/keystore，**无法忽略 build-profile.json5**（它同时是构建配置）→ 一次 `git commit -a` / `git add .` 就把它带进历史。
- 影响：机器路径 + 可复用签名口令入库；即使口令是 DevEco 编码形式，拿到该文件和本机 p12 即可直接签名；路径还泄漏用户名。
- 建议：立刻 `git checkout -- build-profile.json5`；签名信息改由 `local.properties`（已被 `.gitignore:14` 覆盖）或 CI secret 注入；增加 pre-commit（gitleaks/git-secrets）+ CI secret scan；`TESTING.md:135` 已记录此问题，应升级为 issue 并跟踪关闭。
- 工作量：S

### P1-5 版本与发布流程缺失（无 tag、无 CHANGELOG、版本三处手抄、产物名无版本）
- 证据：`AppScope/app.json5:5-6` `versionCode 10500 / versionName 1.5.0`；`entry/oh-package.json5:3`、`entry/src/main/types/librustdesk_ohos/oh-package.json5:4` 又各写 `1.5.0`（三处手工同步，无脚本校验/无单一来源）；`git tag -l` **空**；无 CHANGELOG（全仓 `CHANGELOG*` 只有 `core/libs/nix/CHANGELOG.md` 上游文件）；产物名恒为 `entry-default-signed.hap`（无版本/日期/提交号 → 无法反查）；`PLAN.md:344` `- [ ] 签名/发布（HAP、AGC）` 仍未勾选；`pack.info` 里 version 为 `{"code":10500,"name":"1.5.0"}`。
- 影响：versionCode 手工递增易漏（AGC 要求严格单调）；发布物不可追溯；没有 release notes 无法提交商店。
- 建议：单一版本源 = `AppScope/app.json5`，脚本生成/校验另外两处；产物命名 `RDRemote-1.5.0-10500-{date}-{gitsha}.hap`；tag `v1.5.0+10500` 与构建一一对应；`CHANGELOG.md` 用 conventional commits 生成；versionCode 规则写明（当前 10500 与 1.5.0 的换算关系 = 1*10000+5*100，需文档化）。
- 工作量：S–M

### P1-6 `KEEP_BACKGROUND_RUNNING` 已声明但全仓零使用（合规 + 功能双问题）
- 证据：`entry/src/main/module.json5:54-63` 声明 `ohos.permission.KEEP_BACKGROUND_RUNNING`，`reason` 复用 `$string:entry_desc`（`:56`），`usedScene.when="inuse"`；全仓 `git grep -E 'backgroundTaskManager|ContinuousTask|startBackgroundRunning'` 只命中 `PLAN.md:365` 与 `entry/src/main/module.json5:55`，**没有任何实现**（ArkTS 与 native 均无）。
- 影响：① 上架审核对"声明未使用的高敏权限"要求说明，长时任务权限尤其敏感，可能被要求整改/驳回；② 远控会话切后台即被冻结/断流——这是真实功能缺陷（远控客户端必须有长时任务）。
- 建议：二选一必做：实现 `backgroundTaskManager.startBackgroundRunning` + 对应 `ContinuousTask` 类型（如 `dataTransfer`/`audioPlayback`，需与业务声明一致，并写专门的 `reason` 文案），或先删权限（同时删 `usedScene`）。`TESTING.md` 真机清单补一项"切后台 5 分钟后会话仍存活"。
- 工作量：M（实现）/ S（先删除）

### P1-7 交接文档严重失真（对本仓库是发布级风险）
- 证据（详见 §5）：`TESTING.md:118-127` 写"真正的远程连接 **未接通**""视频画面 **未实现**""触摸→鼠标/键盘 **未实现**""文件传输 **未实现**"，而代码中 `entry/src/main/ets/pages/RemoteSessionPage.ets` = 125,469 B（约 3,000 行）、`components/VideoSurface.ets`、`pages/FileTransferPage.ets` = 865 行并在 `pages/Index.ets:615-625` 挂载、`native/src/surface.rs`/`blit.rs` 存在；`TESTING.md:20-22` 说 hbb_common 是子模块、setup 会 `git am`，而 `setup_ohos_toolchain.ps1:57-59` 明说"no submodule / no patch"、`README.md:32-33` 也写"没有 submodule"；`TESTING.md:55` 安装路径写成 `flutter\ohos\entry\build\…`（仓库无 `flutter/` 目录）。
- 影响：交接仓库的文档可信度直接决定下一个维护者能否复现；按 TESTING.md 走会误判"功能都没做"、执行不存在的 `git am`、装一个不存在的路径。
- 建议：先按 §5 清单批量订正，再加 CI 静态检查（文档中出现的路径/命令必须真实存在）。
- 工作量：S

---

## 3. P2 —— 应解决（发布质量/合规细节）

| # | 问题 | 证据 | 影响 | 建议 | 工作量 |
|---|---|---|---|---|---|
| P2-1 | HAP 残留 `ets/sourceMaps.map`（352,940 B ≈ signed 包的 25%） | 两包解包均有；`build.log:18` 当前为 debug 模式 | 泄漏源码结构、增大包体；若 release 模式仍产出需显式关闭 | `verify_hap.ps1` 断言 release 包内无 `ets/sourceMaps.map`；若出现，在产品的 `buildOption.arkOptions` 关闭 sourceMap 或在打包后剥离 | S |
| P2-2 | SDK 是 **Beta2** | `pack.info`：`"apiVersion":{"compatible":26,"releaseType":"Beta2","target":26}` | 商店提交通常要求 release 版 SDK；Beta 包可能被拒或与设备策略冲突 | 固定到 release SDK（并在 `build-profile.json5:39-41` 记录版本），CI 断言 `releaseType` 非 Beta | S–M |
| P2-3 | 单 ABI（仅 `arm64-v8a`），无 x86_64 模拟器路径 | `entry/build-profile.json5:7-11` `abiFilters:["arm64-v8a"]`；`.cargo/config.toml:59-64` 明确 x86_64-ohos "未验证" | 云端 x86 模拟器无法冒烟 → CI 必须 arm64 真机/设备云；2in1 形态未验证 | 明确"仅 arm64"为产品决策并写入 README；CI 用 arm64 真机；如需模拟器则补 x86_64 目标与 bindgen 参数 | M |
| P2-4 | hvigor 绑定 IDE 绝对路径 + 生成物入库 | `hvigorw.bat:26-32`；`hvigorw.js` 1,212,560 B 被跟踪；`hvigor/hvigor-wrapper.js` 为 **0 字节**（且跟踪）；`node_modules` 未入库，`README.md:73-75` 要求先用 IDE 打开一次 | 纯命令行新机必报 `Cannot find module '@ohos/hvigor-ohos-plugin'`；0 字节 wrapper 可疑 | 不跟踪 IDE 生成物（`hvigorw.js`、`hvigor-wrapper.js` 交回 DevEco 生成）；README 给出可直接复制的 env 设置（见 HANDOFF:383-385）；CI runner 预装 DevEco 并固定路径 | S |
| P2-5 | 无效配置告警 | `build.log:475` `The integratedHsp does not take effect in the HAP entry.` 而 `entry/build-profile.json5:4-6` 仍设 `integratedHsp:true` | 配置噪声，易掩盖真告警 | 移除该选项或改用 HSP 工程结构 | S |
| P2-6 | i18n 未完成且自相矛盾 | base 244 key / en_US 243（缺 `session_resolution`）；无 `zh_CN`（资源目录只有 `base/dark/en_US`）；`RemoteSessionPage.ets:2391-2406` 硬编码 `'FPS'/'Speed'/'Delay'/'Codec'/'Chroma'/'Bitrate'`；`PLAN.md:210` 标 `[~]`、`HANDOFF.md:222` 明说"PLAN 的 i18n ✅ 与实际不符" | 中文机/英文机混排；缺 key 运行期回退为 key 名 | 补齐 en_US 缺失 key、把质量监视器文案资源化、决定是否需要 zh_CN；CI 加 key 集合 diff 检查 | S–M |
| P2-7 | 权限 reason 复用同一文案 | `entry/src/main/module.json5:56,66` 都指向 `$string:entry_desc` | 审核要求"权限用途与文案相符"，泛化描述易被驳回 | 为 KEEP_BACKGROUND_RUNNING / READ_PASTEBOARD 各写专用 reason | S |
| P2-8 | 与上游的差异未申报（portable-pty 停用） | `core/Cargo.toml:113-115` 注释掉 `portable-pty`；`Cargo.lock` 无该包；`NOTICE.md:14-27` 未记录 | AGPL 修改声明不完整；`TESTING.md:133` 说"正式 PR 前需恢复"，实际未恢复 | 在 NOTICE 修改表加一行；或恢复依赖并验证 | S |
| P2-9 | 生成物/上游文档大文件入库 | `git ls-files` 最大：`hvigorw.js` 1.21 MB、`core/libs/clipboard/docs/assets/*.png` 492 KB + 470 KB | 仓库 4.41 MiB pack、克隆变慢；无法判断哪些是产物 | 移出 IDE 生成物；vendored crate 的 docs 资产可裁剪（注意保留 LICENSE） | S |

---

## 4. P3 —— 建议修正（低风险/文档级）

| # | 问题 | 证据 | 建议 | 工作量 |
|---|---|---|---|---|
| P3-1 | 开发脚本硬编码 hdc 绝对路径 | `dump_ui.ps1:28` `D:\Program Files\Huawei\DevEco Studio\sdk\…\hdc.exe` | 改参数/环境变量（`HANDOFF.md:388` 同款路径） | S |
| P3-2 | setup 脚本注释路径错 | `setup_ohos_toolchain.ps1:55` 写 `core/core/libs/hbb_common`，同文件 `:61,65` 实际用 `core\libs\hbb_common` | 改正注释 | S |
| P3-3 | libsodium 脚本注释与实现矛盾 | `build_libsodium_ohos.ps1:31-32` 称"rust_ohos_build.ps1 通过 SODIUM_LIB_DIR 指向"，实际是 `.cargo/config.toml:52-56` 的 rustflags，`rust_ohos_build.ps1:93-99` 明说"不通过 SODIUM_LIB_DIR" | 统一表述（保留 config.toml 的长注释，脚本里指向它） | S |
| P3-4 | README/HANDOFF 打包命令不一致 | `README.md:52` 无 `--no-daemon`、未设 `DEVECO_SDK_HOME/PATH`；`HANDOFF.md:383-385` 有 | README 对齐 HANDOFF（新机首次命令更容易成功） | S |
| P3-5 | 历史规模数字失真 | `PLAN.md:204` "HAP 2.62 MB"，当前 signed 1.35 MB 且无 `.so` | 标注"该数字包含 .so，现产物无 .so"或更新 | S |
| P3-6 | 图标尺寸告警 | `build.log:655-660` icon 41px、startWindowIcon 144px 超限 | 换成规范尺寸资源，减少上架审核噪声 | S |

---

## 5. 最小可行发布流水线（自托管 Windows runner）

**为什么必须自托管**：DevEco Studio/OHOS SDK/NDK 需华为账号登录下载与许可（不可公开分发/不能在 GitHub 托管 runner 预装）；`hdc` 真机安装、arm64 设备云；Rust 交叉编译依赖本机 mingw + NDK junction。Linux runner 也不适用（hvigor + 真机 + Windows 风格脚本）。

```yaml
# 触发：tag push (v*.*.*) 或手动
runs-on: [self-hosted, windows, ohos-arm64]
steps:
  - checkout (fetch-depth: 0) + 断言工作区干净（git status --porcelain 为空）
  - env 自检：doctor.ps1（pwsh 版本/node>=22/DevEco 路径/cargo target/6 个工具链路径）
  - cache: ~/.cargo, target/, ~/ohos-libs, ~/ohos-openssl
  - setup_ohos_toolchain.ps1            # 幂等；下载前校验 sha256
  - build_libsodium_ohos.ps1            # 断言 sodium_base642bin 已定义（脚本已有）
  - build_bridge.ps1                    # NEEDED/undefined + check_bridge_surface
  - 归档 librustdesk_ohos.so + libc++_shared.so + sha256
  - hvigorw assembleHap --mode module -p product=default -p buildMode=release --no-daemon
  - verify_hap.ps1                      # .so 存在 / 无 sourceMaps.map / 版本一致 / 签名非 debug / ABI
  - 真机冒烟：bm install → aa start → hilog 无 dlopen/symbol not found（失败即阻断）
  - 产出：RDRemote-<ver>-<code>-<date>-<sha>.hap + sha256 + THIRD_PARTY_LICENSES.md + CHANGELOG
  - 上传 artifact，打 tag、生成 Release notes
```

**云端不可行点**（需自托管/人工）：① SDK/NDK 许可与账号登录；② `hdc` + 真机/设备云；③ Beta SDK 与上架 release SDK 差异；④ x86_64 模拟器与 arm64 目标不符（`.cargo/config.toml:59-64` 已记录未验证）；⑤ Rust 工具链与 NDK 体积大，托管 runner 无缓存会非常慢。

最小起步（不需要完整 CI 也能立刻止血）：**把 `verify_hap.ps1` 写成发布前必跑**，并在 README 第 3 步后加一步"解包断言"。

---

## 6. 文档订正清单（18 条）

| # | 文档:行 | 原文说法 | 实际情况（证据） | 订正 |
|---|---|---|---|---|
| 1 | `TESTING.md:20-22` | "core/libs/hbb_common 是子模块""setup 会自动初始化子模块并应用补丁" | 无子模块：`setup_ohos_toolchain.ps1:57-59`、`README.md:32-33`；补丁只是留档，核心树已应用 | 改为"vendored 副本，已应用改动；`patches/hbb_common/` 仅供追溯" |
| 2 | `TESTING.md:118-127` | 远程连接未接通/视频未实现/触摸未实现/文件传输未实现 | `RemoteSessionPage.ets`(125 KB)、`VideoSurface.ets`、`FileTransferPage.ets`(865 行)、`native/src/{surface,blit}.rs`；`FEATURE_PARITY.md` 已按"完成/部分"标注 | 整表替换为当前实现状态；未验证项写"未验证"，不要写"未实现" |
| 3 | `TESTING.md:31-32` | "重建交叉编译工具链 + 应用 hbb_common 补丁" | 同 #1 | 去掉"应用补丁" |
| 4 | `TESTING.md:55` | `flutter\ohos\entry\build\…\entry-default-signed.hap` | 无 `flutter/` 目录；实际 `entry/build/default/outputs/default/entry-default-signed.hap` | 改路径 |
| 5 | `TESTING.md:133` | portable-pty "临时停用…正式 PR 前需恢复" | 仍停用（`core/Cargo.toml:113-115`，lock 无此包），且 NOTICE 未记录 | 改为"当前已停用（与上游差异，见 NOTICE）" |
| 6 | `TESTING.md:135` | build-profile.json5 "明文含签名 keystore 密码（既有问题，本次未动）" | 现为 DevEco 编码串 + 本机绝对路径，未提交（历史干净） | 写清"未提交、仅工作区；禁止 `git add`；待迁移到 secret" |
| 7 | `README.md:32-33` | "**没有 submodule**，克隆下来即可构建" | 克隆后必须先跑 setup + build_bridge 才有 `.so` | 改"克隆后需 1~3 步准备，见下" |
| 8 | `README.md:39-40` | 先决条件：Windows + PS7、DevEco、Rust、mingw | 还缺 Node ≥22（`setup:117-122`）、arm64 真机/hdc、`node_modules` 或 IDE 路径、Beta SDK 说明 | 补全先决条件表并给版本 |
| 9 | `README.md:68` | "`build-profile.json5` 里**没有**签名配置" | 工作区已有（未提交），见 P1-4 | 改"默认无；本地生成后**不要提交**" |
| 10 | `README.md:52` | `hvigorw.bat assembleHap …`（无 `--no-daemon`、未设 env） | `HANDOFF.md:383-385` 有 env + `--no-daemon` | 对齐 HANDOFF |
| 11 | `FEATURE_PARITY.md:102` | Transfer file "未开始 / **签名证书 APL normal 给不了所需权限**" | 与本文件 `:143`"界面已写，未验证"自相矛盾；权限结论已被 `AUDIO_AND_FILE_TRANSFER.md:39` 自我更正；代码已有 `FileTransferPage.ets` | 改为"界面已写、未真机验证；权限不构成阻塞" |
| 12 | `AUDIO_AND_FILE_TRANSFER.md:50` | "**ArkTS 侧零调用点** —— 从来没写过文件浏览器界面" | `FileTransferPage.ets` 865 行，`Index.ets:615-625` 挂载，调用 `sendFiles/readRemoteDir/...` | 改为"界面已实现（未验证）" |
| 13 | `HANDOFF.md:217-219`、`:370-371` | "ArkTS 零调用点""文件传输 UI 未建" | 同 #12；`RemoteTab.ets:291-298` 的注释也已过时 | 同步订正（含 RemoteTab 注释） |
| 14 | `PLAN.md:210`、`:440` | i18n"资源化 [~]"；要求含 `zh_CN`、"禁止中文字面量写在代码里" | 无 `zh_CN`；en_US 缺 1 key；仍有硬编码英文（`RemoteSessionPage.ets:2391-2406`）；`HANDOFF.md:222` 已指出不符 | 把 `:440` 标为"未达成"，列剩余项 |
| 15 | `PLAN.md:204` | "`hvigorw assembleHap` → BUILD SUCCESSFUL，HAP 2.62 MB" | 当前 signed 1.35 MB 且**无 .so**；2.62 MB 应是含 .so 的历史包 | 注明数字来源与当前差异，并关联 P0-1 |
| 16 | `PLAN.md:43` | 签名材料 `C:\Users\Administrator\.ohos\config` | 本机为 `C:\Users\USER220350\.ohos\config` | 改为"路径随机器，勿写入文档" |
| 17 | `setup_ohos_toolchain.ps1:27-28` | 需要"TUNA MSYS2 镜像和 crates.io" | 还需 codeload.github.com、downloads.xiph.org、GitHub Releases；crates.io 实际被 `rsproxy.cn` 替换（`.cargo/config.toml:21-25`） | 列全域名 |
| 18 | `NOTICE.md:40` | "其余 Rust 依赖的许可证由 Cargo.lock 确定，可自行核验" | 分发义务要求**主动提供**清单；1,033 crate + 4 个 C/C++ 库未列 | 改为"见 THIRD_PARTY_LICENSES.md（随发布归档）" |

（另有 2 条属于脚本内部注释而非文档，已在 P3-2/P3-3 单列。）

---

## 7. 正面发现（可保留的既有工程投入）

- 依赖已锁定：`Cargo.lock` **已提交**（279,882 B，1,033 包，workspace 内 `rustdesk` `:7147`、`rustdesk-ohos-bridge` `:7258` 无 `source` 字段即 path 依赖，同一 lock 覆盖），符合 `.gitignore:23-24` 的说明。
- 交叉编译坑有记录且落在配置里：`.cargo/config.toml:36-56` 关 `rpath=no`（避免泄漏构建机路径）、用绝对 archive 绕开 libsodium-sys 的 host cfg 问题。
- 卫生基线存在：`.gitignore` 覆盖 `*.hap/*.hsp/*.har`（`:11-13`）、`local.properties`（`:14`）、`entry/libs/`（`:19`）、`*.p12/*.cer/*.p7b/*.keystore/*.jks`（`:29-32`）；`git log -S` 证明历史无签名口令。
- 桥接面一致性检查真实可用：实跑 `check_bridge_surface.ps1` → `Bridge surface OK: 107 exported, 107 declared, 107 called`（与 `HANDOFF.md:399` 一致）。
- `build_bridge.ps1:99-211` 的 NEEDED + undefined symbol 双向检查思路正确，是"防 dlopen 失败"现有唯一防线——但它只检查 `.so` 本身，**不检查 HAP**。
- 许可框架已搭（`LICENCE` AGPL 全文、`NOTICE.md` 修改说明、`patches/hbb_common/` 4 个 patch 留档）。

---

## 8. 证据附录（关键命令与输出节选）

```text
$ git rev-list --all --count
1
$ git log --all --oneline
1784938 RD远控：兼容 RustDesk 协议的鸿蒙远程桌面客户端
$ git status --porcelain -uall
 M build-profile.json5
?? .findings/native.md

$ git log --all --oneline -S 'keyPassword'      # 无输出
$ git log --all --oneline -S 'storePassword'    # 无输出
$ git log --all --oneline -S 'signingConfigs'
1784938 RD远控：兼容 RustDesk 协议的鸿蒙远程桌面客户端
$ git grep -n 'signingConfigs' HEAD -- 'build-profile.json5'
HEAD:build-profile.json5:18:    "signingConfigs": [],
$ git log --all --oneline -- '*.p12' '*.cer' '*.p7b'   # 无输出

$ HAP 解包（signed, 1,412,930 B, 18 entries）
  881448 ets/modules.abc
  352940 ets/sourceMaps.map
   29002 resources.index
    1833 module.json
     ...（无 libs/，无 *.so）
  unsigned（1,364,206 B, 17 entries）同样无 libs/

$ .hvigor/outputs/build-logs/build.log:608  Executing task :entry:default@ProcessLibs
$ ...:613  Finished :entry:default@ProcessLibs... after 7 ms
$ ...:671  ...\intermediates\binxo\default ... is not exists, just ignore.
$ ...:1227 Finished :entry:default@PackageHap... after 714 ms
$ ...:1238 Finished :entry:default@SignHap... after 1 s 492 ms
$ ...:1247 BUILD SUCCESSFUL in 17 s 319 ms
$ ...:18   Start initialize project's product build option map with build mode debug.
$ ...:475  [WARN] The integratedHsp does not take effect in the HAP entry.
$ entry/build/default/intermediates/libs/default   (空目录)

$ Test-Path 结果（本机）
False  C:\Users\USER220350\.cargo\bin\cargo.exe
False  C:\Users\USER220350\.cargo\bin\rustup.exe
False  C:\Users\USER220350\mingw-tools\mingw64\bin\gcc.exe
False  C:\Users\USER220350\ohos-openssl\ohos-openssl-main\prelude\arm64-v8a\lib\libcrypto.a
False  C:\Users\USER220350\ohos-libs\prefix-sodium\lib\libsodium.a
False  C:\ohos-vcpkg-root\installed\arm64-linux
False  C:\ohos-ndk\llvm\bin\clang.exe
False  C:\ohos-libs\prefix-sodium\lib\libsodium.a
True   C:\Users\USER220350\.ohos\config   (含 .cer/.p12/.p7b，p7b 内 "type":"debug")

$ Get-Command pwsh -> False ; $PSVersionTable.PSVersion = 5.1.19041.4522
$ node --version -> v24.19.0

$ pack.info
{"summary":{"app":{"bundleName":"com.wenbin.rdremote",...,"version":{"code":10500,"name":"1.5.0"}},
 "modules":[{...,"apiVersion":{"compatible":26,"releaseType":"Beta2","target":26}}],...}}

$ .findings 内文件（本次仅新增 release.md）
native.md (其他 agent 产出，未改动)
```

---

## 9. 一页速览（给发布负责人的行动顺序）

1. **今天**：`git checkout -- build-profile.json5`（P1-4，防口令入库）；`verify_hap.ps1` 落地并把"无 .so = 失败"写死（P0-1）。
2. **本周**：申请 release 证书/profile；把发布命令固定为 `buildMode=release`；补 `--locked`、sha256 校验、工具链版本清单（P0-2/P0-3/P1-2）。
3. **上架前**：THIRD_PARTY_LICENSES + NOTICE 补上游 commit；实现或移除 `KEEP_BACKGROUND_RUNNING`；版本单一来源 + tag + CHANGELOG；按 §6 订正文档（P1-3/P1-6/P1-5/P1-7）。
4. **持续**：自托管 arm64 Windows runner 跑 §5 流水线，产物带 sha256 归档。
