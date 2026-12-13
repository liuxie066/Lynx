# Lynx · macOS 原生应用设计规范

> **来源**：基于 Lynx 最新主干 **`main @ a140c67`**（`v0.0.5` + PR #20，对应 `Sources/LynxApp/*.swift`、`scripts/build-dmg.sh`）现有 SwiftUI + AppKit 源码逆向抽象整理。  
> **适用对象**：本规范既用于约束 Lynx 后续版本迭代，也可作为同系列原生 macOS 工具/金融监控类 App 的通用设计系统基线。  
> **平台基线**：macOS 14+ · Apple Silicon（`arm64`）· SwiftUI + AppKit 混合原生架构（无第三方 UI 框架）。

---

## 1. 设计哲学与反模式红线

Lynx 的视觉体系定位于 **「石墨灰承载信息 + 冰川蓝强调操作」的原生 macOS 桌面工具风**（接近 Finder / Linear / Surge 的克制精密感）：

### 1.1 核心原则
1. **原生优先，必要处以 AppKit 补齐细节**：窗口外观、侧栏毛玻璃、表格虚拟化、焦点环、开关、下拉选择器与弹窗尽量沿用系统能力；仅在 SwiftUI 原生封装存在瑕疵时（如标题栏可拖拽冲突、表格表头对齐、获焦隐藏底纹词）用轻量 `NSViewRepresentable` 桥接。
2. **信息层级靠排版与字重，而非靠炫色与卡片套娃**：正文、金额、收益率一律以中性主文字色 + 等宽数字呈现；不以红/绿暗示交易买卖方向或收益好坏。
3. **单一主操作焦点**：同一视图/弹窗内最多出现一个实心主按钮（`.lynxPrimary`），其余操作降级为亮白键帽次按钮（`.lynxSecondary`）或无边框文字按钮（`HoverTextButtonStyle`）。
4. **语义先于装饰**：任何状态（开市/休市/连接异常/已安装/待设置）都必须同时包含明确文字，不得仅靠色点传达；所有自定义图标遵循统一 `1.45pt` 线性几何规范。

### 1.2 明确禁止的「AI 味」反模式
- ❌ **禁止卡片套卡片**：不在 `Card` 内部再嵌套带边框/圆角的次级卡片；次级展开区统一使用**全宽下沉底色**（`Theme.subtle`）+ `1pt` 水平分割线。
- ❌ **禁止紫蓝渐变、外发光、重阴影玻璃拟态**：严禁在界面上堆砌单层脏灰大模糊阴影或霓虹外发光；全应用统一使用 [ElevationSystem.swift](../Sources/LynxApp/ElevationSystem.swift) 生成的克制多层物理阴影层级（`ElevationProfile.lynxDefault`），浅色模式用冷墨低透明多层投影、深色模式用暗底锚定 + 极淡顶部高光棱线协同建立清晰海拔秩序。
- ❌ **禁止到处贴装饰性图标**：页面标题、策略标题、空状态标题、普通按钮默认纯文字呈现，不为每行文字硬配 SF Symbol。
- ❌ **禁止使用不透明色降透明度表达错误/禁用**：禁用交由 `.disabled(true)` 或专用次要底色，错误文字必须保持完整可读对比度。

---

## 2. 色彩系统（Design Tokens）

所有颜色由 `Theme`（[LynxApp.swift](../Sources/LynxApp/LynxApp.swift#L156-L202)）通过 `NSColor(name: nil) { appearance in ... }` 动态按 `.aqua` / `.darkAqua` 解析，严禁在 View 中散落十六进制常量。

### 2.1 表面与中性色（Surfaces & Neutrals）

| Token | 浅色模式（Light） | 深色模式（Dark） | 语义用途 |
| --- | --- | --- | --- |
| `Theme.canvas` | `#F5F5F7` | `#1B1C1E` | 主内容区画布底色、引导页底色 |
| `Theme.panel` | `#FFFFFF` | `#242528` | 卡片底色、悬浮 Toast 底色 |
| `Theme.sidebar` | `#F2F2F4` | `#1F2023` | 侧栏退化不透明底色（开启「减少透明度」时替代毛玻璃） |
| `Theme.subtle` | `#F8F8FA` | `#2B2C30` | 表头、展开子行、次级下沉分组、Popover 区块头/底栏、禁用输入框底色 |
| `Theme.inputBackground` | `#FAFAFB` | `#1B1C1F` | 自定义输入框容器底色（`TahoeInputContainer`） |
| `Theme.ink` | `#18191C` | `#F2F3F5` | 主标题、标的代码、核心数值、激活标签文字 |
| `.secondary` / `.tertiary` | 系统动态语义色 | 系统动态语义色 | 说明文案、时间、表头、次级指标、辅助提示 |

### 2.2 边框、分割线与控件轨道（Borders & Controls）

| Token | 浅色模式（Light） | 深色模式（Dark） | 语义用途 |
| --- | --- | --- | --- |
| `Theme.border` | `#000000` @ 9% | `#FFFFFF` @ 10% | 卡片外边框（`1pt`）、激活分段滑块描边（`0.5pt`） |
| `Theme.divider` | `#000000` @ 7% | `#FFFFFF` @ 8% | 顶栏底线、行间水平分割线、Popover 分区细线、禁用输入边框 |
| `Theme.sidebarDivider` | `#000000` @ 8% | `#FFFFFF` @ 8% | 侧栏右侧垂直分割线（`1pt`，与标题栏底线同色同宽形成统一网格） |
| `Theme.controlBorder` | `#000000` @ 14% | `#FFFFFF` @ 15% | 输入框常态边界 |
| `Theme.segmentTrack` | `#000000` @ 5.5% | `#FFFFFF` @ 7% | 分段切换器轨道底色、轻量胶囊标签底色 |
| `Theme.segmentActive` | `#FFFFFF` | `#323438` | 分段切换器激活项滑块底色 |

### 2.3 品牌强调色与选中态（Brand Accent & Selection）

| Token | 浅色模式（Light） | 深色模式（Dark） | 语义用途 |
| --- | --- | --- | --- |
| `Theme.accent` | `#0067D9` | `#5EA3FF` | 链接、侧栏激活图标、`#1/#2/#3` 排名标签、必填 `*` 标记、已覆盖计数、文字强调按钮 |
| `Theme.accentProminent` | `#0067D9` | `#176ED6` | 实心白字主按钮与 Switch 开关填充色（深色压暗至 `#176ED6`，白字对比度 `5.04:1` 达标 WCAG AA `≥ 4.5:1`） |
| `Theme.selectionInk` | `#0057BA` | `#8AC0FF` | 浅蓝选中底色上的高对比文字（如外观选中标签） |
| `Theme.selection` | `#0067D9` @ 9% | `#5EA3FF` @ 16% | 菜单栏候选行悬停高亮底色 |
| `Theme.selectionBorder` | `#0067D9` @ 16% | `#5EA3FF` @ 24% | 强调选中态边框 |
| `Theme.sidebarSelection` | `#000000` @ 6.5% | `#FFFFFF` @ 10% | 侧栏活跃窗口选中底色 |
| `Theme.hoverFill` | `#000000` @ 4% | `#FFFFFF` @ 5.5% | 侧栏未选中项、表格数据行与无边框文字按钮（`HoverTextButtonStyle`）的悬停高亮底色 |
| `Theme.inactiveSelection` | `#000000` @ 4.5% | `#FFFFFF` @ 6.5% | 窗口失焦时侧栏选中底色（图标同步退回 `.secondary`） |

### 2.4 语义状态色（Semantic Status）

| 语义 | 前景色（Light / Dark） | 浅底色（Light / Dark） | 适用场景 |
| --- | --- | --- | --- |
| `Theme.success` | `#1E7A4C` / `#62D496` | 9% / 13% | 开市、已连接、OpenD 可用、技能已安装、Toast 成功图标 |
| `Theme.warning` | `#925800` / `#E8BA63` | `#C47D00` 10% / 13% | 休市、历史参考、数据不完整、参数校验提示、存储警告横幅 |
| `Theme.error` | `#B42332` / `#F78C96` | 9% / 13% | 连接异常、刷新/安装/更新失败、破坏性文字按钮 |

#### 只读状态标签（`LynxStatusBadge`）

期权雷达、菜单栏、数据源和 Dayu 安装状态用标签回答「现在是什么状态」。标签可通过 `.help()` 补充说明，保持无投影、无悬停底色。刷新、重检等操作使用独立按钮。侧栏连接圆点和行情表格内的标记保留各自样式。

| 状态 | 标签色 | 示例 |
| --- | --- | --- |
| 中性 | `Color.secondary` | 未安装、已停用 |
| 进行中 | `Theme.accent` | 检测中、正在安装、正在切换、正在卸载 |
| 正常 | `Theme.success`，文字用 `Color.secondary` | 开市、已连接、已就绪 · 轻量包 |
| 提示 | `Theme.warning` | 休市、历史参考、数据不完整 |
| 异常 | `Theme.error` | 连接异常、运行包异常 |

- **形态与尺寸**。圆头胶囊内放置 `6pt` 状态点，间隔 `5pt` 后显示单行中等字重文字，数字等宽。常规版用 `12pt` 字、左右各 `9pt` 留白、最小高度 `24pt`。菜单栏紧凑版对应为 `11pt`、`7pt`、`21pt`。
- **明暗与对比度**。标签单独使用标签色的浅底和内描边。浅色 / 深色下，底色不透明度为 `7.5% / 13%`，`0.5pt` 内描边为 `16% / 24%`。增强对比度时保留底色，文字统一用 `Theme.ink`，边框改用 `Color.primary` 的 `55%`、宽 `1pt`。
- **信息顺序**。雷达与菜单栏刷新时用微型进度指示器替换圆点。雷达将上次成功或尝试时间放在标签外，标签已显示「历史参考」时，时间后省略同一提示。菜单栏可将时间放进紧凑标签。Dayu 优先显示进行中的操作，安装就绪但未启用时显示「已停用」。

### 2.5 阴影与海拔层级系统（`ElevationProfile.lynxDefault`）

全应用默认启用定义于 [ElevationSystem.swift](../Sources/LynxApp/ElevationSystem.swift) 的多层光学阴影算法（通过 `Theme.elevation` 与 SwiftUI 环境键 `\.lynxElevationProfile` 统一注入，禁止在业务视图中散落裸 `.shadow(...)`）：

- **物理合成算法**：
  1. **统一顶光源**：全局固定 `(lightX = 0, lightY = 1.0)` 正上方微前向光源。
  2. **双相幂律分层（Contact + Exponential Penumbra）**：第 $i$ 层按 $t_i = i / (N-1)$ 幂律递推位移 $y_i = y_{\text{contact}} + (y_{\max} - y_{\text{contact}}) \cdot t_i^{p_y}$ 与模糊半径 $r_i = r_{\text{contact}} + (r_{\max} - r_{\text{contact}}) \cdot t_i^{p_r}$，首层锚定边缘（Contact Shadow），后续层逐级柔化扩散。
  3. **Porter-Duff 能量守恒预算**：给定层级总不透明度预算 $A$ 与归一化权重 $\sum u_i = 1$，单层透明度按 $\alpha_i = 1 - (1 - A)^{u_i}$ 精确求解，保证 $1 - \prod(1 - \alpha_i) \equiv A$，绝不因叠层产生发黑发脏。
  4. **色相继承与明暗协同**：浅色模式使用继承自冷灰画布 `#F5F5F7` 的冷石墨墨色 `#141923`；深色模式使用 `#000000` 暗底锚定并叠加 `1pt` 顶部微高光棱线（`lynxTopRimHighlight`）；开启系统「增强对比度」时自动将阴影收敛至 `35%` 并由高对比边框主导边界。
  5. **渲染性能约束**：`.lynxElevation(_:)` 仅施加于轻量背景 `Shape`（位于内容 `.clipShape` 之外），绝不对包含原生表格/滚动列表的子树直接施加多层 `.shadow()`。

| 层级 Token | 层数 | `y` 区间 | `radius` 区间 | Light / Dark 总预算 | Dark 顶部高光 | 适用组件（全页覆盖） |
| --- | --- | --- | --- | --- | --- | --- |
| **L0 · `.flat`** | `0` | — | — | `0% / 0%` | `0%` | 主画布 `Theme.canvas`、侧栏、展开子行 `Theme.subtle`、分段轨道、输入框 `TahoeInputContainer`、告警横幅 |
| **L1 · `.control`** | `2` | `0.5 → 1.5pt` | `0.75 → 3.0pt` | `8.5% / 30%` | `9%` | `MarketPicker` 与 `MenuBarMarketPicker` 激活滑块、实体按钮、紧凑筛选、Dayu 安装包选项、`AppearanceOptionTile` 微缩卡片 |
| **L2 · `.card`** | `3` | `0.5 → 4.5pt` | `1.0 → 12.0pt` | `6.8% / 28%` | `7%` | 全局 `Card`（期权雷达 / 监控配置 / 插件 / AI 集成 / 设置 / 新手引导） |
| **L3 · `.stickyChrome`** | `3` | `1.0 → 8.0pt` | `1.5 → 18.0pt` | `9.5% / 36%`（× 滚动进度） | `0%` | `52pt` 一体化浮层顶栏（随 `scrollEdgeProgress` `0→1` 仅向下投射，静止零阴影） |
| **L4 · `.floating`** | `4` | `1.0 → 14.0pt` | `1.5 → 28.0pt` | `15% / 48%` | `10%` | 顶部悬浮胶囊 Toast 及独立悬浮气泡 |

---

## 3. 排版与数字规范（Typography & Numerals）

全应用统一使用 macOS 系统字体，由 `Theme.Typography`（[LynxApp.swift](../Sources/LynxApp/LynxApp.swift#L195-L211)）集中定义 **9 档整点字号阶梯**（消灭半点与隐式 `.headline` 混用），并严格遵守**等宽数字**与**币种显式化**规则：

### 3.1 字号层级表（`Theme.Typography`）

| Token / 层级 | 字号 / 字重 | 颜色 | 使用场景 |
| --- | --- | --- | --- |
| `brandDisplay`（欢迎页品牌主标题） | `46pt` / `.semibold` / `tracking(-2)` | `Theme.ink` | 新手引导欢迎页「Lynx」 |
| `stepTitle`（引导步骤标题） | `26pt`（紧凑高度 `24pt`） / `.semibold` | `Theme.ink` | 引导步骤 1/2、2/2 主标题 |
| `sheetTitle`（弹窗主标题） | `17pt` / `.semibold` | `Theme.ink` | 「添加股票」Sheet 标题 |
| `cardHeroTitle`（策略卡/模块主标题） | `16pt` / `.semibold` | `Theme.ink` | `CSP` / `CC` 卡片头、插件名（富途 / moomoo）、Agent 名（Claude Code / Codex） |
| `metricHero`（核心收益数值） | `15pt` / `.semibold` / `.monospacedDigit()` | `Theme.ink` | 主表与 Popover Top 3 持有期收益率 |
| `title`（顶栏/子标题/标的代码） | `14pt` / `.semibold` / `.medium` | `Theme.ink` | 顶栏页面标题、设置行标题、插件子区块标题、通用筛选卡片标题、主表 Top 3 标的代码与净权利金、空状态标题 |
| `body`（默认正文与主表格常规列） | `13pt` / `.regular` / `.semibold` | `Theme.ink` / `.secondary` | 侧栏导航、表单正文、输入框文字、分段切换器 `MarketPicker`、主表常规数值列、页面分区小标题（`.semibold .secondary`）、Popover 标的代码 |
| `secondary`（次级数据/说明/表头） | `12pt` / `.medium`(表头/状态) / `.regular`(说明) | `.secondary` / 语义色 | 表格表头、副标题、说明文案、次级按钮、错误与校验提示、展开子行数值、Popover 空状态 |
| `micro`（微标/排名/单位/脚注） | `11pt` / `.semibold`(排名) / `.regular`(其他) | `Theme.accent`(排名) / `.secondary` / `.tertiary` | `#1/#2/#3`、输入框尾标（`USD`/`HKD`/`天`/`%`）、侧栏底部状态、标的中文副名、Popover 辅助提示与重检图标 |
| `mono`（等宽代码/路径/日志） | `11–12pt` / `.monospaced` | `Theme.ink` / `.secondary` | 合约代码、OpenD 路径、端口前缀 `127.0.0.1 :`（`12pt`）、安装日志与计时器（`11pt`） |

### 3.2 金融数字格式化规范
- **全量等宽数字**：所有金额、收益率、百分比、行权价、DTE、日期、时间、排名均强制加 `.monospacedDigit()`，表格数字列统一**右对齐**（表头同步右对齐）。
- **币种强绑定市场**：港股（`hk.*`）金额一律带 **`HK$`**，美股（`us.*`）一律带 **`$`**，人民币门槛明确标注 **`CNY`**（[OptionsPage.swift](../Sources/LynxApp/OptionsPage.swift#L121-L135)）。
- **精度与简写**：
  - 金额保留 `0...2` 位小数（去无意义尾零）；收益率与折价固定 `2` 位小数（如 `4.21%`）。
  - 表格到期日展示紧凑中文月日（如 `2月25日`），完整 ISO 日期（`2027-02-25`）保留在 `.help()` 悬停提示与 `.accessibilityLabel()` 中。
  - 缺失值永不显示为 `0`，统一展示 `不可用` 或 `—`。

---

## 4. 品牌视觉与图标规范（Brand & Iconography）

### 4.1 几何猞猁 V3 品牌徽标（`LynxBrandGeometry`）
- 定义于 [LynxBrandGeometry.swift](../Sources/LynxApp/LynxBrandGeometry.swift#L7-L59)，采用原始 `1024` 坐标空间内的 4 个圆角二次贝塞尔几何分面（`upperLeft`、`upperRight`、`lowerLeft`、`lowerRight`），按 `min(w, h) / 586` 等比缩放。
- **三处复用且坐标同源**：
  1. **欢迎页大徽标**：`92×92 pt`（窗口高度 ≤ 760pt 时为 `82×82 pt`）`Canvas` 绘制，上分面 `100%` `Theme.ink`、下分面 `86%` `Theme.ink`。
  2. **顶部菜单栏图标（`MenuBarBrandIcon`）**：`18×18 pt` 模板图（内部绘区 `15.6×15.6 pt`，`image.isTemplate = true`），自动适配 macOS 浅/深色菜单栏。
  3. **应用图标与 DMG 卷标**：`macOS/Lynx.icns` + `Assets.xcassets/AppIcon.appiconset`。

### 4.2 侧边栏自定义线性矢量图标（`SidebarPageIcon`）
- 定义于 [LynxApp.swift](../Sources/LynxApp/LynxApp.swift#L58-L144)，摒弃视觉密度不统一的混杂系统图标，改用 **`16×16 pt` 网格、统一 `1.45 pt` 线宽、`round` 端点与圆角连接**的 SwiftUI `Canvas` 精绘矢量：
  - **期权雷达（`.options`）**：`r=6.0` 外环 + `r=3.1` 半透明内环（`1.2pt`, `52%`）+ `45°` 扫描指针 + `r=1.25` 实心探测点。
  - **监控配置（`.configuration`）**：双轨分段水平滑杆 + 双空心圆钮（**不以假底色遮盖轨道，而是左右断轨绘制**，保证在任意毛玻璃/选中底色下真正透明）。
  - **插件（`.plugins`）**：极简二脚连接插头（双插脚 + 圆弧机身 + 底部引线）。
  - **AI 集成（`.ai`）**：圆角终端框（`cornerRadius: 2.4`）+ `>_` 提示符。
  - **设置（`.settings`）**：圆角六边形螺母 + `r=2.1` 中心圆环。
- **着色彩规则**：选中且窗口活跃时为 `Theme.accent`；未选中或窗口失焦时为 `Color.secondary`。

### 4.3 系统符号（SF Symbols）使用边界
- 仅用于标准控件与微交互：`sidebar.left`（边栏开关 `13.5pt`）、`chevron.right / chevron.down`（折叠展开 `10–11pt .semibold`）、`arrow.clockwise`（轻量刷新图标 `10.5–12pt`）、`arrow.counterclockwise`（恢复默认）、`info.circle`（参数说明 Popover `12pt`）、`exclamationmark.triangle / exclamationmark.circle`（告警提示）、`checkmark / checkmark.circle`（状态确认/Toast）。

---

## 5. 窗口壳层、导航与空间网格（Window Chrome & Layout）

### 5.1 主窗口壳层与尺寸
- **默认尺寸**：`1440 × 920 pt`；**最小外框尺寸**：`1180 × 720 pt`（`MainWindowMetrics.minOuterSize = 1180×720`、`toolbarHeight = 52`，`RootView` 按 `minSafeAreaHeight = 668` 约束安全区高度，加上 `52pt` `.unified` 标题栏精确等于 `720pt` 窗口外框）。
- **一体化浮层顶栏（`WindowChromeConfigurator` + Unified Toolbar）**：
  - `.windowStyle(.hiddenTitleBar)` + `WindowChromeConfigurator.apply(to:)` 在窗口挂载与更新周期持续维持 `NSToolbar(identifier: "LynxChromeToolbar")`（强制 `displayMode = .iconOnly`、`allowsUserCustomization = false`、`autosavesConfiguration = false`、`showsBaselineSeparator = false`，防止 macOS 默认 `.iconAndLabel` 撑高至 `66pt`）、`toolbarStyle = .unified`、`titleVisibility = .hidden`、`titlebarAppearsTransparent = true`、`titlebarSeparatorStyle = .none`、`isMovableByWindowBackground = true`，使交通灯中心精准落于 `y = 26pt`（`52pt` 顶栏垂直正中）。
  - 仅在首次挂窗时异步执行 `window?.makeFirstResponder(nil)`，避免冷启动时输入框意外出现蓝色焦点环。
  - **独立固定标题栏 + 下方独立滚动区（五页统一）**：右侧主区采用严格的 `VStack(spacing: 0)` 两段结构——上方为固定不参与滚动的 `52pt` 纯净页标题栏 + 与侧边栏竖线同色同宽的常驻 `1pt` 极细通透分隔线（附 `1pt` 极轻微收边）；下方为独立 `ScrollView`（系统滚动条严格止步于分隔线下方，标题栏上划滚轮不穿透内容区）：
    - `期权雷达`：内容区首行左锚 `[美股 | 港股]` 胶囊切换器，右锚 `OptionsToolbarControls`（行情状态簇 + 刷新间隔 + `立即刷新`）；
    - `监控配置`：内容区首行左锚 `[美股 | 港股]` 胶囊切换器，右锚 `#176ED6` 主按钮 `添加股票`（`⌘N`）；
    - `插件 / AI 集成 / 设置`：独立固定标题栏 + 统一分隔线，下方直接呈现页面分区卡片。
  - **渐进滚动边缘阴影（Scroll Edge Shadow）**：通过 `ScrollOffsetPreferenceKey` 追踪下方 `ScrollView` 的滚动偏移（`0 → 14pt` 映射 `scrollEdgeProgress: 0 → 1`），静止时仅展示干净的 `1pt` 细分隔线；内容向上滚入分隔线下方时，在分隔线正下方平滑浮现仅向下投射的 **L3 `.stickyChrome`** 3 层阴影（严格裁剪于分隔线以下，不向标题栏上溢或向侧栏横溢）。
- **自适应位置侧栏开关（`SidebarToggleNSButton`）**：
  - 尺寸 `26×26 pt`，居中于 `52pt` 顶栏内（与交通灯对齐于 `y = 26pt`）：**侧栏展开态**右对齐于 `216pt` 侧栏顶栏右侧（`.padding(.leading, 180)`，右缘 `206pt` 与下方导航选中胶囊右缘严格垂直齐平，距侧栏竖线 `10pt`）；**侧栏收起态**随侧栏以 `0.16s easeInOut` 平滑左移至绿灯右侧并留出充裕呼吸间距（`.padding(.leading, 94)`，标题区 `.padding(.leading, 130)`），右侧保留 `1pt` 细竖线衔接页面标题（尊重 `accessibilityReduceMotion`）。通过 AppKit `NonDraggableButton` 覆写 `mouseDownCanMoveWindow = false` 防止点击被窗口拖拽吞掉；悬停底色为 `labelColor` @ 8%（圆角 `6pt`）。

### 5.2 侧边栏与主内容区布局网格

```
┌──────────────────┬─────────────────────────────────────────────────────────┐
│ ● ● ●        [◧] │  52pt 固定页标题栏（全五页统一，不参与滚动）              │
│                  ├─────────────────────────────────────────────────────────┤ ← 1pt 细分隔线（与侧栏竖线同色同宽）
│  216pt 毛玻璃    │  ┌───────────────────────────────────────────────────┐  │
│  Sidebar         │  │  独立 ScrollView (horizontal: 30, top: 16, bot: 32)│  │
│  [期权雷达] 31pt │  │  maxWidth: 1600pt (全五页统一宽度，切页零跳变)   │  │
│  [监控配置] 31pt │  │  期权/配置首行：[美股|港股] + 右侧状态/主操作    │  │
│  [插件]     31pt │  │  卡片间距 Theme.gap = 20pt，内边距 20pt，圆角 10pt│  │
│  [AI 集成]  31pt │  └───────────────────────────────────────────────────┘  │
│  ──────────────  │                                                         │
│  [设置]     31pt │                                                         │
│  ● OpenD 状态    │                                                         │
└──────────────────┴─────────────────────────────────────────────────────────┘
```

- **侧栏材质**：默认使用 `NSVisualEffectView(material: .sidebar, blendingMode: .behindWindow, state: .followsWindowActiveState)`；检测到「减少透明度」时自动退回不透明 `Theme.sidebar`。
- **统一内容最大宽度（`Theme.contentMaxWidth = 1600pt`）**：全部 5 个主页面统一保持 `1600pt` 最大宽度（常规屏铺满内容区、超宽屏居中左对齐），避免从「期权雷达 / 监控配置」切到「插件 / AI 集成 / 设置」时出现卡片突然收窄与右侧大面积空洞的视觉断层。
- **侧栏底部状态栏**：固定反映 **OpenD 券商插件连接状态**（不因行情刷新改写文案），`6pt` 状态圆点（居中对齐于 `16pt` 图标列）+ `11pt` 次要色文字（最多 2 行 + `.help()` 完整提示）。
- **导航顺序与原生菜单栏快捷键**：主区 4 页（`期权雷达`、`监控配置`、`插件`、`AI 集成`）+ 分割线 + 底部 `设置`；支持侧栏悬停高亮（`Theme.hoverFill`）、键盘上下方向键切换，以及完整原生 5 组顶部菜单栏与快捷键：`⌘N`（添加股票）、`⌘1–⌘4`（主页面切换）、`⌥⌘1 / ⌥⌘2`（美股/港股切换）、`⌘R`（立即刷新）、`⌥⌘S`（隐藏/显示边栏）、`⌘0`（显示主窗口）、`⌘,`（设置）、`⌘Q`（退出），并在 `Lynx` 菜单提供「检查更新…」、在 `文件` 菜单提供「打开本地数据目录」、在 `显示` 菜单提供「检查 OpenD 连接」与「外观」子菜单、在 `帮助` 菜单提供「重新打开新手引导 / 打开 Futu OpenD / 打开日志目录 / GitHub 主页」。

### 5.3 间距与圆角标尺（Spacing & Radius Scale）

| 类别 | 规范值 | 应用位置 |
| --- | --- | --- |
| 页面外边距 | 水平 `30pt`，上 `16pt`（位于 `52pt` 固定标题栏与 `1pt` 分隔线之下），下 `32pt` | 主内容 `ScrollView` |
| 区块 / 卡片间距 | `Theme.gap = 20pt`；分区标题与卡片间距 `8–10pt` | 卡片间、分组间 |
| 卡片内边距 | `Theme.inset = 20pt`（水平）；垂直 `15–18pt` | `Card`、`settingRow`、`StrategyHeader` |
| Popover 内边距 | 水平 `16pt`，垂直 `7–13pt` | `LynxMenu` |
| 卡片圆角 | `Theme.cardRadius = 10pt`（`.continuous`） | `Card`、告警横幅 |
| 分段器外/内形态 | `Capsule(style: .circular)`（主界面 `28pt` 高与右侧胶囊按钮齐平，Popover `26pt` 高） | `MarketPicker` / `MenuBarMarketPicker` |
| 侧栏选中项 & 输入框圆角 | `7pt`（`.continuous`） | 导航项、`TahoeInputContainer` |
| 外观缩略图圆角 | 内图 `9pt`，外选中环 `12pt`（`2pt` 线宽） | `AppearanceOptionTile` |
| 实体按钮 | `Capsule(style: .circular)` | `.lynxPrimary` / `.lynxSecondary` |
| 其他胶囊 | `Capsule(style: .continuous)` | 顶部 Toast、「已自定义」微标 |

---

## 6. 核心组件库与交互模式（Components & Patterns）

### 6.1 基础容器与标题
- **`Card`**：`Theme.panel` 底色 + `10pt` 连续圆角 + **L2 `.card`** 3 层克制阴影（施加于内容 `.clipShape` 之外的背景形）+ 深色模式顶部 `1pt` 微高光棱线 + `1pt` `Theme.border` 描边（开启「增强对比度」时加深为 `Color.primary.opacity(0.6)` 并收敛阴影），内部使用 `Divider()` 分隔区块。
- **`StrategyHeader`** 最小高度 `56pt`。左侧显示策略缩写（`16pt .semibold`）和「策略名称 · 币种」（`12pt .secondary`），美股用 USD，港股用 HKD。右侧在监控配置页显示筛选下拉框（无标的时隐藏），在期权雷达页显示推荐数和已启用标的数（`12pt .secondary`，数字等宽）。
- **`pageSectionTitle`**：`13pt .semibold .secondary`，`padding(.top, 4)`，置于卡片外左上角。
- **`EmptyState`**：无冗余大图标，仅居中展示标题（`14pt .medium`）+ 说明（`12pt .secondary`），垂直内边距 `20pt`；无合格候选时附带 `前往监控配置调整参数 →` 快捷链接。
- **`LynxButtonStyle`（全应用三档胶囊按钮规范）**：替代系统浅色模式下易与禁用态混淆的灰底 `.bordered`，所有实体按钮统一采用 **`Capsule(style: .circular)` 胶囊形态**（与 `7pt` 矩形输入框和 `10pt` 卡片自然拉开形态区分）+ **`0.5pt` 极细边框** + **轻微上下光泽渐变** + **L1 `.control` 2 层阴影**，自动响应 `@Environment(\.controlSize)`（`.regular` `28pt / 14pt` 水平留白、`.large` `36pt / 20pt`、`.small` `24pt / 11pt`）：
  - **Primary（`.lynxPrimary`）**：冰川蓝微渐变（Light `#0E75E8 → #0061CE` / Dark `#247EE8 → #1567CC`）+ 顶部 `0.75pt` 柔和内高光 + `0.5pt` 收边 + L1 阴影，用于主操作（如「添加股票」「开始配置」「保存」「下载并安装 OpenD」）；
  - **Secondary（`.lynxSecondary`）** 使用顶部高光和 `0.5pt` 细框。浅色渐变为 `#FFFFFF → #F5F6F9`，边框为 `#141923 @ 16%`。悬停时渐变改为 `#FFFFFF → #EEF0F5`，边框增至 `24%`，按下时渐变反转为 `#EAECEF → #F2F3F6`。深色渐变为 `#36383F → #2A2C31`，边框为 `#FFFFFF @ 14%`。L1 阴影强度随常态、悬停、按下、禁用依次为 `78%`、`100%`、`25%`、`0%`。禁用时改为平底（浅色 `#ECEEF1` / 深色 `#222326`）、弱框和 `38%` 不透明度的文字。
  - **Tertiary（`HoverTextButtonStyle`）**：所有轻量文字按钮与独立图标按钮统一采用透明常态 + `6pt` 圆角 `Theme.hoverFill` 悬停底色，零阴影（与 `DestructiveIconButton` 保持一致的 `6pt` 圆角）；全站实体按钮统一显式声明 `.controlSize(.regular)`（欢迎页主入口和引导底部导航使用 `.large`）。

#### 筛选与安装包选择

紧凑筛选与 Dayu 安装包选项共用 `RaisedControlSurface`。背景从 `Theme.buttonSecondaryTop` 渐变至 `Theme.buttonSecondaryBottom`，配合顶部高光、`0.5pt` 内描边和 `60%` 强度的 L1 阴影。选中时叠加 `Theme.selection` 浅底，禁用时去掉阴影。增强对比度时未选中边框用 `Color.primary` 的 `55%`，选中边框用 `Theme.accent`，线宽至少 `1pt`。

| 控件 | 布局 | 悬停与选中反馈 |
| --- | --- | --- |
| 监控配置的 CSP / CC 紧凑筛选 | `LynxDropdown(compact: true)`，圆角 `6pt`，最小高度 `26pt` | 悬停时提亮渐变与边框，阴影增至 `95%`。筛选非「全部」时文字和箭头使用强调色，边框用 `Theme.selectionBorder`。禁用时回到平底，整体不透明度降至 `45%`。 |
| Dayu 轻量包 / 完整包 | 等高并排，内容左上对齐，间距 `12pt`，内边距 `14pt`，圆角 `10pt` | 悬停时叠加 `Theme.hoverFill`，阴影保持 `60%`。选中时使用 `1.5pt` 强调色内描边，并向辅助功能标记 `.isSelected`。 |

- **`LynxDropdown`（常规尺寸下拉选择器）**：替代系统浅色模式下灰底偏深的原生 `NSPopUpButton`（统一应用于数据源页「实盘账户」、设置页「刷新间隔」与「自动更新时段」）。基于 SwiftUI `Menu` + `.pickerStyle(.inline)` 保留原生 macOS 弹出菜单与左侧对勾选中态，触发器采用 `7pt` 连续圆角 + 极轻幽灵底色（`Theme.ghostDropdownFill`：Light `#000000 @ 3.5%` / Dark `#FFFFFF @ 5.5%`）+ `0.75pt` 极淡收边（`Theme.ghostDropdownBorder`）+ 零阴影 + `10pt` `chevron.up.chevron.down`；悬停时平滑提亮至 `Theme.ghostDropdownHoverFill` / `Theme.ghostDropdownHoverBorder`；未选择占位文案使用 `.secondary`，开启「增强对比度」时自动强化为 `1pt` 主色边框。

### 6.2 市场切换器（`MarketPicker` & `MenuBarMarketPicker`）
- 主窗口与菜单栏共用 `MarketSegmentedControl`。胶囊轨道使用 `Theme.segmentTrack` 和 `0.5pt` 细框（L0）。选中滑块由 `Theme.segmentActive` 向下渐变至 `Theme.buttonSecondaryBottom`，搭配顶部内高光、`0.5pt` 的 `Theme.buttonSecondaryBorder` 和 `85%` 强度的 L1 阴影。仅主窗口失焦时，滑块改用 `Theme.inactiveSelection` 平底，阴影降至 `35%`。
- 使用 `matchedGeometryEffect` 实现滑块物理平移动效（`.spring(response: 0.24, dampingFraction: 0.86)`，自动尊重 `accessibilityReduceMotion`），支持未选中项 `Theme.hoverFill` 悬停反馈与增强对比度适配。
- 主界面总高 `28pt`（单段最小 `62×24 pt`、`13pt`、带 `⌥⌘1` / `⌥⌘2` 悬浮提示）；置于「期权雷达」与「监控配置」内容区首行操作条左侧，与右侧页面状态/操作按钮（「开市状态 + 立即刷新」或「添加股票」）同行对齐，顶部 `52pt` 标题栏保持独立单行页面标题，底边采用与侧栏竖线同色同宽的 `1pt` 极细通透分隔线（附 `1pt` 极轻微收边，滚动时渐显 `stickyChrome` 阴影）；状态栏 Popover 紧凑总高 `26pt`（单段最小 `48×22 pt`、`12pt`，外层保留自动时段切换提示）。

### 6.3 表单输入与「获焦隐藏底纹词」规范
- **`TahoeInputContainer`**：统一圆角 `7pt`、`padding(.horizontal, 9)`、高度 `32pt`（表格/网格）或 `34–36pt`（端口/弹窗）；常态边框 `1pt Theme.controlBorder`，高亮/已覆盖或警告态边框加粗为 `1.25pt`（`Theme.accent` / `Theme.warning`），禁用态切至 `Theme.subtle` + `Theme.divider`。
- **获焦隐藏底纹词**：
  - AppKit 桥接组件 `RoundedInput` 内部使用 `FocusAwareTextField`（覆写 `becomeFirstResponder` 与 `textDidEndEditing`）；
  - 纯 SwiftUI 组件使用 `FocusHidingTextField` / `FocusHidingNumberField`（通过 `@FocusState` 切换 `isFocused ? "" : placeholder`）。
  - 统一体验：**点击获焦立即隐藏底纹词，失焦且为空时恢复显示**，避免底纹词与光标叠字。
- **行内单位与说明**：单位（`USD`/`HKD`/`天`/`%`/`CNY`）以 `11pt .secondary` 内嵌于输入框右侧；复杂专业参数（Delta、价差、IV/RV 等）在标签旁配 `InfoPopoverButton`（`12pt info.circle` 弹出 `270pt` 说明气泡）。
- **弹窗关闭快捷键**：模态 Sheet（如「添加股票」`width: 440pt`, `padding: 24pt`）必须支持 `Esc`（`.cancelAction`）、`Enter`（`.defaultAction`）以及隐藏按钮绑定 `⌘W` 立即取消异步识别并关闭弹窗。

### 6.4 高密度数据表格（`OptionsPage` + `NativeOptionRowAppearance`）
- 使用原生 SwiftUI `Table` 搭配 `NativeOptionRowAppearance`（AppKit `NSTableView` 探针）实现专业金融表格体验：
  - **表头**：固定高度 `36pt`，`Theme.subtle` 背景，自定义 `ReferenceHeaderCell` 实现首列左对齐、所有数字列右对齐。
  - **行高、分割线与悬停**：默认行高 `76pt`（单元格 `minHeight: 68pt`），关闭斑马纹（`.alternatingRowBackgrounds(.disabled)`）、清空 `gridStyleMask` 并隐藏 `NSTableRowView` 内置缩进分隔线视图（`_NSTableRowSeparatorDrawingView`），改为仅在非首行顶部绘制一条通栏 `1pt Theme.divider`（行间单线不重叠，末行下方绝不出现重复双线）；鼠标悬停整行通过 `NSTableRowView.backgroundColor` 统一提亮为 `Theme.hoverFill`，含其他候选的父行支持整行点击展开/收起；最多 **5 行**内自适应撑开且禁用弹性滚动，超过 5 行后在表格内平滑滚动并附底部提示。
  - **单行汇总筛选原因**：同一策略下多条标的筛选/排除原因默认收拢为单行 `查看 N 个标的的筛选与排除原因` 折叠条，保证 `CSP` 与 `CC` 两张主卡同屏完整呈现。
  - **展开子行（左对齐下沉层）**：展开同一标的其他候选合约时，整行（含列间缝隙）由 `NSTableRowView.backgroundColor` 涂为 `Theme.subtle`，左缩进由 `16pt` 增至 `24pt`，字号降一档并降为次要色，不使用竖线或嵌套框。
  - **推荐排名与变化语义**：Top 3 展示 `#1/#2/#3`（`11pt .semibold Theme.accent`）；「新增 / 上升 n 位」用 `Theme.accent` 强调，其余保持 `.secondary`。

### 6.5 状态栏快捷监控面板（`LynxMenu`）
- 采用 `.menuBarExtraStyle(.window)`，固定宽度 **`392pt`**，使用 `Theme.canvas` 底色。
  1. **单行聚焦顶栏**：顶部 `14pt`、底部 `12pt`、水平 `16pt`；左侧 `[美股 | 港股]` 紧凑胶囊切换（总高 `26pt`、滑块物理平移 + 未选中项 `Theme.hoverFill` 悬停，自动/手动时段说明收进 `.help()` 悬浮提示），右侧状态徽章（含时间或刷新进度）+ 紧凑 `26×26pt` `arrow.clockwise` 刷新图标按钮；移除低频「刷新间隔」与常驻 OpenD 版本号噪音，仅在 OpenD 断连或异常时在顶栏下方条件浮现紧凑告警条与「重检」按钮。
  2. **策略卡片**：CSP、CC 各用一张 `Card`，左右外边距与卡片间距均为 `12pt`。每组按期权雷达的排序展示最多三条推荐，标题右侧显示 Top 3 或实际推荐数及币种。表格按标的、到期、行权价、收益率、年化排列，标的左对齐，其余列右对齐，持有期收益率用 `metricHero` 强调。行高 `34pt`，悬停显示名称、完整到期日、行权价和净权利金，点击进入对应市场的期权雷达。空卡片只显示组头和「暂无推荐标的」。
  3. **单行底栏**：左侧「打开 Lynx」（⌘0），右侧「退出」（⌘Q），分别提供悬停反馈。
- **打开自动选市场**：`.onAppear` 时按 `DefaultMarketSelector`（北京时间 `08:00–20:00` 港股、`20:00–08:00` 美股，单市场关注列表自动跟随）自动定位，允许在面板内手动临时切换。

### 6.6 轻反馈（Toast）与状态切换模式
- **顶部胶囊 Toast**（[LynxApp.swift](../Sources/LynxApp/LynxApp.swift#L842-L868)）：悬浮于 `52pt` 一体化顶栏下方 `10pt`（`MainWindowMetrics.toolbarHeight + 10`）处，不遮挡顶栏控件，`Capsule` + `Theme.panel` + `1pt Theme.border` + **L4 `.floating`** 4 层悬浮阴影与深色顶部高光，`.allowsHitTesting(false)` 不拦截下方点击，以 `0.18s easeInOut` 顶部滑入/淡出。
- **设置项条件显隐**：如「空闲时自动安装更新」关闭时自动折叠隐藏「自动更新时段」子行，减少无效控件噪音；修改偏离默认值时展示「已自定义」胶囊 + `arrow.counterclockwise` 一键恢复图标。
- **端口/关键字段显式编辑态**：默认以清晰等宽文本（`127.0.0.1 : 11111`）+「编辑」按钮只读展示（不套暗灰假禁用框），点击「编辑」后切入高亮边框输入框（自动获焦全选）并切换为「保存 / 取消」，回车提交、`Esc` 取消，避免误改触发断连。
- **监控配置表格与设置控件精修**：未启用标的整行文字与输入框降为浅色 `55%` / 深色 `68%` 不透明度（获焦或警告高亮的输入框自动恢复 `100%`）；4 个参数输入列宽度 `116pt`；必填行权价为空或非正数时开关不可开启（原生禁用态，深色模式辅助 `60%` 不透明度区分未锁定态，点击自动聚焦必填输入框并在行底单出口线性图标提示），填完有效正数后即刻解锁由用户手动开启，已开启标的在失焦/提交时若必填为空自动关闭；每行右侧采用「定宽删除图标（`DestructiveIconButton`）+ `8pt` + 右对齐 `自定义 >` / `已覆盖 n 项 >`（`Theme.selection` 淡冰川蓝胶囊）」对齐上方通用配置卡右缘，点击删除弹 macOS 原生 `.alert` 二次确认并明确提示同时移除 CSP 与 CC 配置；移除策略卡底部冗余解释文案；设置页所有右侧 `Picker` / `Button` 统一 `.controlSize(.regular)`；「关闭窗口后留在菜单栏」仅显示单行标题与右侧原生开关，垂直居中，开关与登录项开关右对齐；AI 集成页示例提问附一键复制按钮并弹顶部 Toast。

---

## 7. 动效规范（Motion & Timing）

所有动效坚持**短促、克制、功能导向**，并尊重系统 `accessibilityReduceMotion`：

| 场景 | 时长 / 曲线 | 实现细节 |
| --- | --- | --- |
| 市场分段切换 | `.spring(response: 0.24, dampingFraction: 0.86)` | `MarketPicker` / `MenuBarMarketPicker` 滑块物理平移（`matchedGeometryEffect`），减弱动态效果时关闭动画 |
| 安装日志展开 | `0.14s easeInOut` | 安装日志折叠 |
| 边栏收起展开 / 卡片折叠 / 开关显隐 | `0.16s easeInOut` | `sidebarVisible`、`UniversalFilterCard`、`ConfigurationRow`、自动更新时段行 |
| 数值刷新滚轮过渡 | 系统默认弹簧 | 期权雷达核心收益/权利金/行权价/时间戳及菜单栏收益率采用 `.contentTransition(.numericText())`，自动尊重 `accessibilityReduceMotion` |
| 顶部 Toast 进出 | `0.18s easeInOut` | `.move(edge: .top).combined(with: .opacity)` |
| 引导页退出切换 | `0.24s easeOut` | 普通模式 `.opacity + .scale(0.985)`；减弱动态效果时仅 `.opacity` |
| 冷启动品牌开场动效 | 总长 `1.50s` 单次结束 | 4 分面错峰 `0.045s` 收束（`quartic ease-out`，偏移 `16pt`，微旋 `±3.5°`，缩放 `0.94→1.0`）+ `0.50–1.05s` 内部窄带扫光 + 文字分批上浮渐显；`1.50s` 后暂停 `TimelineView` 零耗电；减弱动态效果退化为 `0.20s` 纯淡入 |

---

## 8. 引导页与分发安装包视觉规范（Onboarding & DMG Installer）

### 8.1 首次冷启动引导（`OnboardingView`）
- 欢迎页隐藏侧栏，以浅深色自适应的冰川山景衬托 V3 徽标与品牌字。五层山脊在底部 62% 区域绘制，中间淡出，增强对比度时降低山景不透明度。居中排列「开始配置」与「跳过，直接进入」，底部显示「本地运行 · 默认只读行情 · 不下单」。
- 两步引导共用最大宽度 `724pt` 的内容列，左上品牌字、右上步骤指示，底部左侧返回，右侧继续。山景仅保留在底部两侧。最小窗口 `1180×720pt` 下，默认列表与操作一屏可见，日志、错误等额外内容可滚动。
- 连接行情复用 `PluginsPage(onboarding: true)`。安装状态和连接状态分别展示，点击已安装版本可查看位置和版本详情。未连接可「稍后连接」，已连接显示「下一步」。
- 选择标的按市场分组，组内计数包含已关注项，底部新增数排除已关注项。行权价与币种靠右对齐，点击 CSP / CC 列标题查看说明，已有标的只读并保留原参数。

### 8.2 独立拖拽式 DMG 安装窗口（`scripts/build-dmg.sh`）
- **背景图**：`macOS/dmg-background.tiff`（通过 `tiffutil -cathidpicheck` 打包 `640×390 @1x` + `1280×780 @2x` 多分辨率 HiDPI TIFF），柔白渐变底色（`#FCFCFD → #F5F7FA`）+ 顶部居中中英文指引 + 中央渐变虚线弧形箭头。
- **Finder 窗口规格**：
  - 窗口尺寸 `640 × 418 pt`（`bounds: {200, 140, 840, 558}`，精准贴合 `390pt` 内容区 + `28pt` 标题栏，**零滚动条**）。
  - 隐藏工具栏、状态栏与侧边栏（`toolbar visible = false`、`statusbar visible = false`、`sidebar width = 0`）。
  - 图标大小 `112pt`、文字 `13pt`；`Lynx.app` 坐标 `{180, 212}`，`Applications` 替身坐标 `{460, 212}`。
  - 根目录隐藏 `.background` 与 `.VolumeIcon.icns`（`chflags hidden` + `SetFile -a C / -a V`）。
  - **App Bundle 卫生门禁（`verify_app`）**：发布校验强制检查 `Lynx.app/Contents` 内不得混入研发文档或工程文件（除 `ThirdPartyNotices.md` 外禁止 `*.md`、`docs/`、`.git`、`*.xcodeproj`）。

---

## 9. 可访问性与外观适配（Accessibility & Appearance）

1. **三态外观实时切换**：支持 `浅色 / 深色 / 跟随系统`（`AppearanceOptionTile` 提供 `84×54pt` 实时微缩窗口示意图），同时同步应用至 `NSApp.appearance`、主窗口与菜单栏 Popover（`.preferredColorScheme(...)`）。
2. **增强对比度（`colorSchemeContrast == .increased`）**：自动加深 `Card` 边框至 `Color.primary.opacity(0.6)`、侧栏分割线至 `Color.primary.opacity(0.45)`，并将多层阴影自动收敛至 `35%`、关闭暗色顶部高光棱线以保持清晰边界。
3. **减少透明度（`accessibilityReduceTransparency`）**：侧栏毛玻璃与滚动时的一体化顶栏毛玻璃分别自动退回不透明 `Theme.sidebar` 与 `Theme.canvas`。
4. **减弱动态效果（`accessibilityReduceMotion`）**：引导页开场动画退化为 `0.2s` 淡入，去除缩放与位移动效。
5. **点击热区、悬停提示与无障碍语义完整**：桌面所有纯图标按钮点击热区均保证 `≥ 22×22pt`（关键图标 `24×24pt`–`28×28pt`，符合 Apple HIG `≥ 20pt` 底线），且**所有不带可见文案的图标按钮均必须提供 `.help(...)` 悬停提示**（包括删除标的、参数说明 `info.circle`、折叠展开 `chevron`、边栏开关、刷新与恢复默认图标）；所有装饰性圆点/图标/单位后缀标记 `.accessibilityHidden(true)`；所有可折叠控件声明 `.accessibilityLabel` 与 `.accessibilityValue("已展开"/"已收起")`；表格日期、排名、筛选原因均提供完整朗读文本；错误与关键路径均开启 `.textSelection(.enabled)` 便于复制排错。

---

## 10. 外部基准对照：Apple HIG 与标杆 Mac App

本节汇总 **Apple 官方 macOS Human Interface Guidelines（HIG）** 与主流标杆 Mac App 的排版、字重与对齐基准，作为 Lynx 迭代校准及跨项目复用的外部参照系。

### 10.1 Apple HIG 官方 macOS 内置文本样式基准

macOS 桌面基准比 iOS 小 **25%–50%**（iOS `Body` 为 `17pt`，macOS `Body` 为 `13pt`）；并且 **macOS 正文加粗（Emphasized）默认是 `Semibold` 而非 `Bold`**，中文（苹方 PingFang SC）在小字号下更应避免直接使用 `Bold (700)` 以防笔画粘连。

| 文本样式（Text Style） | 默认字号 / 字重 | 行高 | **加粗/强调态（Emphasized）** | 典型用途 |
| --- | --- | --- | --- | --- |
| **Large Title** | `26pt` Regular | `32pt` | **Bold** | 欢迎页、大屏首屏标题（桌面日常页少用） |
| **Title 1** | `22pt` Regular | `26pt` | **Bold** | 页面大标题、主分区标题 |
| **Title 2** | `17pt` Regular | `22pt` | **Bold** | 弹窗/卡片主标题、次级分区标题 |
| **Title 3** | `15pt` Regular | `20pt` | **Semibold** | 模块主标题、高密度列表标题 |
| **Headline** | `13pt` **Bold** | `16pt` | **Heavy** | 强强调标题（Alert 标题、表单强分组头） |
| **Body（正文）** | `13pt` Regular | `16pt` | **Semibold** | 默认正文、侧栏项、按钮、输入框文字 |
| **Callout** | `12pt` Regular | `15pt` | **Semibold** | 表格次级数据、说明文案、副正文 |
| **Subheadline** | `11pt` Regular | `14pt` | **Semibold** | 表头、侧栏分区标签、次级元数据 |
| **Footnote** | `10pt` Regular | `13pt` | **Semibold** | 脚注、底部状态、辅助提示（macOS 下限） |
| **Caption 1 / 2** | `10pt` Regular / Medium | `13pt` | **Medium / Semibold** | 微标、计数角标、时间胶囊 |

> **光学尺寸与中英混排法则**：
> - `≤ 19pt` 系统自动使用 `SF Pro Text`，`≥ 20pt` 切换 `SF Pro Display`；
> - 中文正文固定 `Regular (400)`，正文加粗优先 `Medium (500)` 或 `Semibold (600)`，仅 `≥ 17pt` 大标题使用 `Bold (700)`；
> - 深色模式下部分工具（如 Raycast）会将暗底主正文微调至 `Medium (500)` 防止细笔画发虚。

### 10.2 主流标杆 Mac App 字号区间对照

| App 流派 | 代表产品 | 页面/区块标题 | 正文 | 正文加粗 | 辅助/表头/标签 |
| --- | --- | --- | --- | --- | --- |
| **苹果原生系统系** | Finder、系统设置、Mail、Xcode | 顶栏 `13–15pt Semibold/Bold`；分区 `13pt Bold` 或 `17–22pt` | `13pt Regular` | `13pt Semibold` | `11–12pt` |
| **现代高密度效率系** | Linear、Raycast、Surge、TablePlus | 页标题 `15–20pt Semibold`；卡片头 `14–16pt Semibold` | `13–14pt`（Linear 列表 `13px` / 详情 `14px`） | `Medium (500–510)` / `Semibold (600)` | `11–12pt` |
| **精致原生任务系** | Things 3 | 项目标题 `22–24pt Bold`；分组头 `13–14pt Semibold` | `13–14pt`（提供内置字号滑块） | `Semibold` | `11–12pt` |
| **文档/阅读写作系** | Notes、Bear、Craft、Notion | H1 `24–28pt Bold`；H2 `18–20pt Semibold`；H3 `15–16pt` | **壳层 `12–13pt`，正文区 `14–16pt`** | `Semibold / Bold` | `11–12pt` |

### 10.3 各类 Mac App 的五大对齐规范

| 界面场景 | 行业标准对齐模式 | 关键约束与反模式 |
| --- | --- | --- |
| **设置页 / 表单** | **① 现代分组卡片「两端对齐」**（系统设置 `.formStyle(.grouped)`、Linear、Surge）：左对齐标题与副说明 + 右对齐 Switch/Picker。<br>**② 经典「中轴线对齐」**（传统 Preferences、Xcode Inspector）：左标签右对齐（带冒号）+ 右控件左对齐。<br>**③ 顶置标签「全左对齐」**（Sheet 弹窗、多输入表单）：标签在上 + 输入框全宽在下。 | 采用「两端对齐」时**必须限制表单最大宽度（约 `560–860pt`）**，否则宽屏下文字与右侧控件跨度过大导致扫读断层。 |
| **表格与数据列表** | 文字列（名称、代码、状态、路径）**左对齐**；数值列（金额、收益率、大小、固定日期）**右对齐 + 等宽数字**，且**表头同步右对齐**；纯图标/复选框列定宽居中。 | 禁止表头左对齐而数值右对齐，禁止变宽数字导致小数点参差不齐。 |
| **顶栏与窗口标题** | **现代 Unified / UnifiedCompact**（Finder、系统设置、Notes、Things 3、Linear）：页标题**左对齐**紧跟交通灯或侧栏分割线，主操作放**最右侧**，中间仅放搜索或分段切换器。<br>**文档型窗口**（Preview、Keynote、Pages）：文档名**居中**。 | 避免在左侧导航已清晰表明位置时再叠加过大的页面 Banner 标题挤压有效视口。 |
| **侧边栏与检查器** | **左侧栏（160–240pt）**：三轨对齐（定宽图标居中 + 文字左对齐 + 计数角标右对齐）。<br>**右侧检查器（260–300pt）**：紧凑「左文右控」或「中轴线对齐」。 | 图标列宽度必须固定，禁止因图标宽窄不一导致导航文字锯齿错位。 |
| **弹窗与警告框** | **系统 Alert**（Big Sur 起）：整体**居中对齐**（图标、加粗标题、说明、底部等宽/堆叠按钮）。<br>**业务 Sheet 表单**：内容**左对齐**；底部操作栏主确认按钮在**最右下角**（`Return`），取消按钮在其左（`Esc`），破坏性/重置按钮推至**最左下角**。 | 禁止把主确认按钮放在取消按钮左侧（违背 macOS 肌肉记忆）。 |

---

## 11. Lynx 字号与对齐调整清单（基于 `main @ a140c67` / `v0.0.5+` 源码审计）

对照第 10 节外部基准对 `Sources/LynxApp/*.swift` 全量扫描后，Lynx 整体已高度贴合原生 macOS 规范（`13pt` 基准、`Semibold` 强调、数值列右对齐 + 等宽数字、UnifiedCompact 顶栏、Sheet 按钮顺序均已达标），但存在 **半点字号碎片化（6 档共 55+ 处）、语义字体混用、表单页超宽拉伸** 等可收敛项，按优先级列出具体调整清单：

### 11.1 优先级 P0：布局对齐与信息架构（✅ 已落地）

| 编号 | 状态 | 调整项 | 落地实现 |
| --- | --- | --- | --- |
| **A1** | ↩️ 保持统一宽 | **表单/设置类页面宽度策略** | 实机预览验证：在 `1440pt` 宽工作台内单独将「插件 / AI 集成 / 设置」收窄至 `860pt` 会在右侧留下大片空洞、切页割裂感明显；已决定**全五页统一保持 `Theme.contentMaxWidth = 1600`**（含顶部告警横幅同步对齐），保证切页视觉连贯 |
| **A2** | ✅ 已完成 | **抽离集中式排版 Token** | 新增 `Theme.Typography`（9 档整点阶梯 + `mono` + `disclosureChevron`），全量替换 5 个 UI 文件中的所有裸 `.system(size:)` 与零散 `.callout / .caption / .headline` |

### 11.2 优先级 P1：字号收敛与字重统一（✅ 已落地）

| 编号 | 状态 | 调整项 | 落地实现 |
| --- | --- | --- | --- |
| **T1** | ✅ 已完成 | **消除 `15.5pt` / `14.5pt` 卡片标题碎片** | 插件/AI 模块主标题收敛至 `16pt .semibold`（`cardHeroTitle`）；通用筛选与插件子区块标题收敛至 `14pt .semibold`（`title`）；Popover 持有期收益率对齐主表收敛至 `15pt .semibold`（`metricHero`） |
| **T2** | ✅ 已完成 | **消除 `13.5pt` 半点层级** | 顶栏页标题与空状态标题收敛至 `14pt`（`title`）；主表 Top 3 净权利金与非前三收益率收敛至 `14pt`；添加弹窗 CSP/CC 组头与 Popover 标的代码收敛至 `13pt .semibold`（`body(.semibold)`） |
| **T3** | ✅ 已完成 | **消除 `12.5pt` 半点层级** | `MarketPicker` 与主表常规数据列收敛至 `13pt`（`body`）；策略副标题、表单说明、次级按钮、等宽路径/端口前缀、Popover 空状态等收敛至 `12pt`（`secondary` / `mono(12)`） |
| **T4** | ✅ 已完成 | **消除 `11.5pt` 与 `10.5pt` 微字碎片** | 单位尾标、标的副名、侧栏底栏、引导表头、Popover 辅助信息与重检图标统一收敛至 `11pt`（`micro` / `mono(11)`）；校验错误提示统一升至 `12pt`（`secondary`） |
| **T5** | ✅ 已完成 | **替换隐式 `.headline`（唯一 `Bold` 泄漏）** | [OtherPages.swift](../Sources/LynxApp/OtherPages.swift#L134) 已改为 `Theme.Typography.title()`（`14pt .semibold`），全应用中文统一保护 `Semibold` 体系 |

### 11.3 优先级 P2：微对齐与控件尺寸细节（待选后续）

| 编号 | 调整项 | 当前实现（源码位置） | 状态 / 备注 | 目标规范 |
| --- | --- | --- | --- | --- |
| **A3** | **「设置」页右侧控件尺寸统一** | [OtherPages.swift](../Sources/LynxApp/OtherPages.swift) 刷新间隔与自动更新时段 `Picker` | ✅ 已完成（统一 `.controlSize(.regular)`） | 保持「设置」页右侧所有控件高度与基线一致 |
| **A4** | **「监控配置」输入列与「启用」列节奏** | [ConfigurationPage.swift](../Sources/LynxApp/ConfigurationPage.swift) `ConfigTableLayout` | ✅ 已完成（`inputWidth = 116`、`enabledWidth = 60`） | 保持各列视觉密度均衡、开关与输入列节奏自然 |
| **T6** | **欢迎页品牌字与引导标题** | [OnboardingView.swift](../Sources/LynxApp/OnboardingView.swift) | 已区分品牌字和步骤标题 | 欢迎页品牌字使用 46pt，步骤标题使用 24–26pt |
| **A5** | **已达标项（锁定为回归基线）** | 表格数值列右对齐 + 表头右对齐（[OptionsPage.swift](../Sources/LynxApp/OptionsPage.swift#L480-L496)）；引导页双列行权价右对齐（[OnboardingView.swift](../Sources/LynxApp/OnboardingView.swift)）；添加弹窗底部取消左/确认右（[ConfigurationPage.swift](../Sources/LynxApp/ConfigurationPage.swift#L288-L295)）；侧栏三轨对齐（[LynxApp.swift](../Sources/LynxApp/LynxApp.swift#L618-L633)） | — | 后续改版不得回退 |

### 11.4 收敛后的 Lynx 推荐 9 档整点字号表（Target Scale）

| Token | 字号 / 字重 | 对应 HIG | 覆盖场景 |
| --- | --- | --- | --- |
| `brandDisplay` | `46pt` `.semibold` | 品牌字 | 欢迎页品牌主标题「Lynx」 |
| `stepTitle` | `26pt` `.semibold`（紧凑高度 `24pt`） | Large Title | 引导步骤 1/2、2/2 主标题 |
| `sheetTitle` | `17pt` `.semibold` | Title 2 | 模态 Sheet 弹窗主标题（添加股票） |
| `cardHeroTitle` | `16pt` `.semibold` | Title 2–3 | CSP / CC 策略大卡标题、插件/AI 模块主标题 |
| `metricHero` | `15pt` `.semibold` `.monospacedDigit()` | Title 3 | 主表与 Popover 核心持有期收益率 |
| `pageAndRowTitle` | `14pt` `.semibold` / `.medium` | Body+ | 顶栏页标题、卡片子标题、设置行标题、主表标的代码、空状态标题 |
| `body` | `13pt` `.regular` / `.semibold` | **Body（基准）** | 侧栏导航、正文、表单输入框、分段切换器、页面分区标签（`.secondary`） |
| `secondary` | `12pt` `.regular` / `.medium` | Callout | 表格表头、副标题、说明文案、次级按钮、错误提示、等宽代码/路径 |
| `micro` | `11pt` `.regular` / `.semibold` | Subheadline | `#1/#2/#3` 排名、输入框单位、微标胶囊、侧栏底部状态、Popover 辅助提示 |

---

## 12. 源码索引（Quick Reference）

| 设计模块 | 源码位置 |
| --- | --- |
| 颜色 Token、窗口壳层、侧栏、矢量图标、Popover、输入容器 | [Sources/LynxApp/LynxApp.swift](../Sources/LynxApp/LynxApp.swift) |
| 多层阴影合成算法与 5 级海拔层级系统（默认配置） | [Sources/LynxApp/ElevationSystem.swift](../Sources/LynxApp/ElevationSystem.swift) |
| 几何猞猁 V3 品牌路径坐标 | [Sources/LynxApp/LynxBrandGeometry.swift](../Sources/LynxApp/LynxBrandGeometry.swift) |
| 期权雷达表格、原生行样式探针与自定义表头 | [Sources/LynxApp/OptionsPage.swift](../Sources/LynxApp/OptionsPage.swift) |
| 监控配置表、通用筛选折叠卡、添加股票弹窗、说明气泡 | [Sources/LynxApp/ConfigurationPage.swift](../Sources/LynxApp/ConfigurationPage.swift) |
| 插件页、AI 集成页、设置页与外观微缩图控件 | [Sources/LynxApp/OtherPages.swift](../Sources/LynxApp/OtherPages.swift) |
| 新手引导动效与三步渐进布局 | [Sources/LynxApp/OnboardingView.swift](../Sources/LynxApp/OnboardingView.swift) |
| DMG 独立安装窗口打包配置与 HiDPI 背景图 | [scripts/build-dmg.sh](../scripts/build-dmg.sh)、[macOS/dmg-background.tiff](../macOS/dmg-background.tiff) |
