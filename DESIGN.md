# 设计语言

**这份文档是本项目的视觉约定。改样式前先看这里；要改的如果这里没写，先补进来。**

**总原则：能用系统的就用系统的。** HDS 组件、系统语义色、系统排版、系统动效曲线——
凡是官方提供的，都不自己造一份近似的。

这份文档里的每一条都对应一个已经踩过的坑，括号里写的就是那个坑。

---

## 一、颜色：本项目自己定义两套

**不要用 `$sys.color.*` 给 token 起别名。**

**真机实测（重要）**：`$sys.color.*` 跟随的是**设备的**深浅色，**不是**应用的
`setColorMode`。

后果非常具体：把主题设成「浅色」、重启应用，**颜色不会变**——因为系统色仍然是设备那一套。
别名让"深色自动生效"看起来很诱人，**代价是应用自己的主题选择器失效**。

**本项目的做法**：`resources/base/element/color.json`（浅）+
`resources/dark/element/color.json`（深），**两边 name 集合必须完全一致**。
`setColorMode` 会切换资源限定符，所以应用的选择器说了算。

（另一个踩过的坑：`dark` 目录曾经**整个不存在**，主题选择器改了模式却什么都不变。）

| token | 用途 |
|---|---|
| `brand` / `brand_pressed` / `brand_disabled` | 品牌色，唯一的主色 |
| `on_brand` / `text_on_brand` | **画在品牌色上的文字和图标** |
| `bg_page` / `bg_card` / `bg_card_pressed` / `bg_subtle` | 背景层级 |
| `text_title` / `text_body` / `text_secondary` / `text_hint` | 文字层级 |
| `divider` / `border_subtle` | 分隔 |
| `input_bg` / `input_text` / `input_placeholder` | 输入框 |
| `dialog_bg` / `mask` / `overlay_scrim` | 弹层与遮罩 |
| `status_online` / `status_offline` (+`_bg`) | 在线状态 |
| `danger` / `warning` | 语义色 |
| `avatar_1` … `avatar_8` | **给没有指定颜色的标签用的调色板** |

**允许写字面量的只有三处**：

- **鼠标指针**（`RemoteCursor`）—— 必须在**任何壁纸**上都看得见，所以是固定白底黑边
- **二维码**（`RemoteTab`）—— **必须黑白**才扫得出来
- **系统栏图标**（`ThemeService`）—— 这个 API 收的是**颜色字面量而不是资源**，
  只能在那里把主题翻译成字面量。**它是唯一必须这样做的 API。**

`Color.Transparent` 当然可以随便用，它的意思就是「没有背景」。

### 深浅色

**两套都要写全。** 少写一个 name，那个颜色在该模式下就回落到另一个模式的值。

切换靠 `ThemeService.applyTheme` → `setColorMode`，**由应用入口统一设置**，不要每个页面自己判断。

**入口处要设两次**：`setColorMode` 在**第一帧之前**调用时实测**不生效**，
必须在 `loadContent` 之后**再设一次**。两次都写，不要去猜框架认哪一次。

**系统栏图标是唯一的例外**：它是给窗口的**字面量颜色**，不是资源。
`ThemeService.applySystemBarIcons` 从**解析后的配置**里读当前是深是浅，再设图标色——
这也是「跟随系统」唯一能回答的方式。

---

## 二、字号：一律用 `font_*`

| token | 值 | 用途 |
|---|---|---|
| `font_headline` | 24fp | 页面大标题（少用） |
| `font_display` | 22fp | 数字展示 |
| `font_title` | 20fp | 区块标题、面板标题 |
| `font_body_large` | 18fp | 强调正文 |
| `font_subtitle` | 16fp | 列表主文本 |
| `font_body` | 15fp | **正文默认** |
| `font_body_small` | 14fp | 次要正文 |
| `font_caption` | 12fp | **说明文字、标签** |

---

## 三、尺寸：一个角色一个高度

| token | 值 | 用途 |
|---|---|---|
| `field_height` | 48vp | **所有输入框**（也满足最小触控目标） |
| `control_height` | 40vp | **按钮、开关行** |
| `row_height` | 52vp | **设置页、列表行** |
| `touch_target_min` | 40vp | 任何可点区域的下限 |

**同一个角色在不同页面必须是同一个值。** 之前输入框有 42/44/48 三种，就是这条被违反。

---

## 四、圆角

| token | 值 | 用途 |
|---|---|---|
| `radius_control` | 12vp | 按钮、输入框、小色块 |
| `radius_card` | 16vp | 卡片 |
| `radius_sheet` | 20vp | 底部面板 |
| `radius_pill` | 16vp | 胶囊 |

**例外**：正方按钮要**正圆**时，半径 = 边长的一半（40vp 按钮 → radius 20）。
这是几何，不是样式选择。

---

## 五、间距：8vp 网格（4vp 半格）

| token | 值 | 用途 |
|---|---|---|
| `space_xs` | 4vp | 半格，组件内部的微调 |
| `space_sm` | 8vp | 紧邻元素 |
| `space_md` | 12vp | 面板内容间距 |
| `space_lg` | 16vp | **页面内边距的下限** |
| `space_xl` | 24vp | 区块之间 |
| `space_xxl` | 32vp | 大块留白 |

**页面留白不小于 16vp。**（这个坑踩过：`pagePadding` 在手机竖屏返回 12，
正文比系统自己的页面更贴边。）

**2 / 3 / 5 / 6vp 的微调不在此列** —— 那是组件内部图标与文字之间的缝，
不构成布局层级，硬套网格只会让它们看起来松散。

---

## 六、动效

| 场景 | 时长 | 曲线 |
|---|---|---|
| **全屏页面转场** | **进入 300ms，退出 300ms** | `Curve.Friction` |
| 控件按下 / 抬起 | 160–180 / 280–420ms | `Curve.Friction` |
| 状态变化 | 180 / 280ms | `Curve.Friction` |

**全屏页面用左右平移。**（这个坑踩过：会话页原来是缩放+淡入，
那是"浮层出现"的动效，不是"一个整页"的动效——而会话是这个应用最像整页的东西。）

**进出两半时长相同。** 退出比进入快，读起来像是界面在催用户。

**用 `animateTo` 调用形式，不要用 `.animation()` 属性形式** ——
属性形式会把它周围**所有**变化都做动画，包括不该动的。

**多指手势用 ArkUI 的识别器**（`PinchGesture` / `PanGesture`），
不要自己数手指：区分捏合和双指平移靠的是距离变化率，自己算等于重做一遍而且做不好。

---

## 七、组件：能用系统的就用系统的

**已经在用的官方组件**（不要再手搓同类）：

| 场景 | 组件 |
|---|---|
| 设置页 / 分组列表 | `List` + `ListItemGroup({ style: ListItemGroupStyle.CARD })` + `ListItem` |
| 底部面板 | `bindSheet` |
| 弹出菜单 | `bindMenu` / `Menu` |
| 确认框 | `AlertDialog.show` |
| 图标 | **`SymbolGlyph` + `sys.symbol.*`** |
| 多指手势 | `PinchGesture` / `PanGesture`（**不要自己数手指**） |
| 沉浸材质 | `hdsMaterial` / `hdsEffect` 的 `pointLight` |
| **底部导航** | **`HdsTabs`**（不是内置 `Tabs`） |
| **标题栏** | **`HdsNavigation`** + `HdsNavigationTitleBarStyle` |
| 图标 | `TextSymbolGlyphOptions` |

### 不要把字当图标

**`Text('⋮')`、`Text('✓')`、`Text('✕')` 这类写法一律不许有。**
字符是**字体**画的，大小是自己写的，和屏幕上任何东西都不像。
用 `SymbolGlyph($r('sys.symbol.xxx'))`。

符号名**必须从 SDK 的权威清单里查**，不能猜：

```powershell
$c = Get-Content -Raw 'D:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\id_defined.json'
([regex]::Matches($c, '"([a-z0-9_]+)"')) | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
```

**名字不存在编译就失败；名字存在但用错更糟。**

---

## 八、适配：按宽度断点，不按设备种类

用 `common/Breakpoint.ets`：

| 断点 | 宽度 | 典型 |
|---|---|---|
| `sm` | < 600vp | 手机竖屏 |
| `md` | 600–840 | 手机横屏、折叠屏展开 |
| `lg` | 840–1440 | 平板 |
| `xl` | ≥ 1440 | 2in1 / 桌面 |

- 低于 `md` 用底部标签栏，否则用侧边栏
- **内容必须有最大宽度**（`maxContentWidth`），否则平板上会被拉散
- 一整条固定宽度的控件（比如会话工具条）在 `sm` 下要能收起来

---

## 九、检查清单

改完 UI 之后：

- [ ] 没有硬编码颜色（除了指针、二维码、系统栏那三处）
- [ ] 新增颜色**两边都加**（`base` 和 `dark`），**不要用 `$sys.color.*` 别名**
- [ ] 没有硬编码字号
- [ ] 同类控件用了同一个高度 token
- [ ] 圆角来自 token（正圆例外）
- [ ] 间距在 8vp 网格上（组件内部 4vp 半格例外）
- [ ] **页面留白 ≥ 16vp**
- [ ] 没有字符当图标
- [ ] `base` 和 `dark` 的 **name 集合完全一致**
- [ ] 全屏页面用**左右平移**，进出时长相同
- [ ] 多指手势用 ArkUI 识别器
- [ ] 窄屏下没有被挤出屏幕的控件
