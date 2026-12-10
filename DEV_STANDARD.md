# 鸿蒙端开发规范

**这份文件是硬性要求，不是建议。每次做功能前先读它。**

建立于 2026-09-12，起因：多次在没有查证的情况下动手实现，反复返工。

---

## 1. 动手之前必须查三个来源

**任何功能、任何 API 用法，先查证，再写代码。不允许"先试试看"。**

### ① 原项目（Flutter 端）

`flutter/lib/` 是同一个产品的成熟实现，**同一个功能的正确行为和边界条件都在那里**。

| 要做什么 | 先看哪里 |
|---|---|
| 会话工具栏/操作栏 | `flutter/lib/common/widgets/toolbar.dart` |
| 会话选项完整清单 | `flutter/lib/common/widgets/setting_widgets.dart` 的 `otherDefaultSettings()` |
| 输入（鼠标/键盘/触摸） | `flutter/lib/models/input_model.dart` |
| 光标 | `flutter/lib/models/model.dart` 的 `updateCursorData` + `native/custom_cursor.dart` |
| 事件处理 | `flutter/lib/models/model.dart` 的 `startEventListener` |
| 显示/画质 | `flutter/lib/models/model.dart`、`consts.dart` |

**原项目有的功能，鸿蒙端就要有。默认对齐原项目，不自行发明。**

### ② 鸿蒙官方文档与 SDK 头文件

- NDK 头文件：`C:\ohos-ndk\sysroot\usr\include\`（**权威**，注释里写了每个 API 的契约）
- 官方文档门户：`https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/...`
  - 文档正文可用 `POST https://svc-drcn.developer.huawei.com/community/servlet/consumer/cn/documentPortal/getDocumentById`
    取，body `{"objectId":"<slug>","language":"cn"}`
- OpenHarmony 源码/文档：`https://raw.gitcode.com/openharmony/docs/raw/<ref>/zh-cn/...`

**头文件注释里的"契约"必须逐条满足**，例如：
- `OH_MD_KEY_ENABLE_SYNC_MODE` 默认 0（异步），不设就用不了 buffer 查询 API
- `OH_NativeWindow_NativeObjectReference/_Unreference` 管的是 **window**，不是 buffer
- `AV_ERR_STREAM_CHANGED` 是**成功**（解码器读懂了流），不是失败

---

## 2. 查完了要留下证据

代码注释里写**为什么**，并引用依据：

```rust
// 平台默认异步，而 buffer 查询 API 只在同步模式下合法 —— 每次调用都返回
// AV_ERR_OPERATE_NOT_PERMIT，日志里是 "QueryInputBuffer failed (rc=2)"。
// 见 native_avcodec_base.h 中 OH_MD_KEY_ENABLE_SYNC_MODE 的说明。
```

**不允许**只写"这样能工作"。要让下一个人能复核。

---

## 3. 分层验证，不要跳步

**每一层单独验证，不要一次改多层然后一起测。**

1. **编译通过** —— 交叉编译 + HAP 构建
2. **符号可解析** —— `build_bridge.ps1` 的 NEEDED 检查
3. **桥接三层一致** —— `check_bridge_surface.ps1`（`lib.rs` / `index.d.ts` / `RustDeskBridge` 必须相等）
4. **真机日志** —— 只看日志，先确认代码路径被执行
5. **真机画面/交互** —— 最后才看效果

**第 4 步是关键**：日志能区分"没执行"和"执行了但没效果"。没有日志就是在猜。

---

## 4. 诊断优先于修改

**遇到问题时先加日志，不要直接改代码。**

本项目已经因为跳过这步浪费了大量时间：
- "屏幕变白了" 被当成成功，实际是地址簿页面（`XComponent=False`）
- "解码器没出图" 实际是**登录都没成功**（一次性密码失效）
- "触摸不了" 实际是**画面被拉伸导致瞄不准 + 看不到远端光标**，输入一直是好的

**方法**：
- 在关键分支加 `log::warn!`（ArkTS 侧 hilog 看不到，**优先在 Rust 侧打日志**）
- 用真机日志验证路径，再改
- **不要连续猜两次**：第一次猜错，第二次必须先测量

---

## 5. 改完要通读整条链路

**改完一个改动后，通读受影响的整条链路，不只读改动本身。**

本项目有 **4 个 bug 是自己前面的修复引入的**：
- 预览窗口改动 → 引入空帧发布 → `valid` 永久为真 → 所有帧被丢弃
- 修 display 索引 → 只修了读，没修**释放** → 画面冻结在第一帧
- 移 `NativeObjectUnreference` → 从死路径挪到**每帧主路径** → 未定义行为

**每次改完问自己：这个改动的前提在链路的另一端也成立吗？**

---

## 6. 最小改动 + 报告回归面

- 只改必要的地方，不做无关重构
- 共享文件（`core/src/flutter.rs`、`src/client.rs`）只放**薄钩子**
- 结束时**列出行为和路径的变化清单**，说明为什么每处都不可避免

---

## 7. 真机时间宝贵

- **不需要真机就能做的验证先做完**：编译、符号、三层一致、依赖解析、API 级别、权限 APL
- 真机测试**一次跑完所有待验证项**，不要一条一条测
- **锁屏会打断**：测试脚本要能无人值守跑完；锁屏时转去做不需要真机的工作
- **装机会清配置**：`install-swap.ps1` 已实现自动备份/恢复，用它

---

## 7.5 状态管理：只有 V2

全项目（10 个页面/组件，2026-12 起）都是 V2，没有 V1 兼容层，也不要再引入。迁移已经做完，
这条留在规范里是为了**后来的人不要写回 V1**，以及少走迁移时踩过的坑。

| 你要做的事 | 写法 |
|---|---|
| 组件内部可变状态 | `@Local`（可加 `private`，可有默认值） |
| 父传子、子只读 | `@Param`（可有默认值，但**子组件不能改**） |
| 子回调父 | `@Event` |
| 监听自身状态变化 | `@Monitor('字段')` |
| 父传对象 | `@Param`；**不要**用普通成员接收 |

四条必须记住的语法事实（都是编译错误，不是风格问题）：

1. **`IMonitor` 是全局声明**（`ets/component/common.d.ts` 的 `declare interface`），
   **不要**从 `@kit.ArkUI` 导入——Kit 没有导出它。
2. **普通成员（无装饰器）不能由父组件初始化**，报 10905324。父传的非回调对象写 `@Param`，
   回调写 `@Event`。V1 父传 V2 子也一样。
3. `@Param` 只读。子组件里需要"改父状态"的地方，一律改成 `@Event` 回调父组件。
   `@Link` 没有 V2 对应物，用 `@Param` + `@Event` 重做数据流。
4. `@Monitor` 异步合批、`@Watch` 同步。回调里不要写"同帧内已更新完成"的逻辑。

两条踩过的坑：

- **`ForEach` 的 key 要包含会改变行渲染的状态**。key 不变时 ArkUI 不会重建条目，也不重跑
  item builder——最近列表的在线角标就因此一直不更新（把 `online` 和 presence 的 revision 拼进 key
  之后才正确）。
- **`@Builder` 的参数是按值传递的**，参数变了不会重建它已经建好的节点。会随状态变化的值要在
  无参 `@Builder` 内部读，或把所在分组用 `ForEach([revision])` 强制重建（设置页的行就吃过这个亏）。

复杂对象跨 V1/V2 才需要 `UIUtils.enableV2Compatibility`；本项目两端都是 V2，**不需要**，也不该加。

---

## 8. 不确定就说不确定

- 没验证过的**不要声称能用**
- 静态审查的结论要**标明是静态审查**，不能和真机验证混为一谈
- 发现自己之前说错了，**主动纠正并说明依据**（本规范本身就是这么来的）

