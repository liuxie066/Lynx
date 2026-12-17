<p align="center">
  <img src="macOS/Assets.xcassets/AppIcon.appiconset/icon_512x512.png" width="96" height="96" alt="Lynx App Icon" />
</p>

<h1 align="center">Lynx</h1>

<p align="center">
  <strong>港美股期权卖方监控工作台，为 Apple Silicon 原生打造。</strong><br />
  直连本机官方富途 OpenD，纯本地筛选 CSP / CC 最佳合约，不上传数据、不触碰交易密码。
</p>

<p align="center">
  <a href="https://github.com/liuxie066/Lynx/releases/latest"><img src="https://img.shields.io/github/v/release/liuxie066/Lynx?label=release&color=blue" alt="Latest Release" /></a>
  <a href="https://github.com/liuxie066/Lynx/actions/workflows/ci.yml"><img src="https://github.com/liuxie066/Lynx/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green.svg" alt="MIT License" /></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20(Apple%20Silicon)-black" alt="macOS 14+ Apple Silicon" />
</p>

<p align="center">
  <strong><a href="https://github.com/liuxie066/Lynx/releases/latest">下载最新版 DMG</a></strong> &nbsp;·&nbsp;
  <a href="#快速开始">快速开始</a> &nbsp;·&nbsp;
  <a href="docs/STRATEGY.md">计算规则</a> &nbsp;·&nbsp;
  <a href="docs/PRD.md">产品文档</a> &nbsp;·&nbsp;
  <a href="https://github.com/liuxie066/Lynx/issues">反馈问题</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/hero-options-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/hero-options-light.png" />
    <img src="docs/screenshots/hero-options-light.png" width="100%" alt="Lynx 期权雷达主界面：港美股 CSP 与 CC 推荐合约一览" />
  </picture>
</p>

Lynx 是一款**免费、开源（MIT）、纯 Swift 6 原生编写的 macOS 期权卖方监控 App**。

- **只看值得卖的合约，并且知道为什么。** 自动扫描美股与港股期权链，按你的接货上限、卖出下限与 DTE 门槛排出每只标的的最佳 CSP / CC 合约，并完整解释入选与淘汰原因。
- **纯本地运行，绝不碰你的交易权限。** 直连本机官方 OpenD，默认只读行情模拟；即便手动开启实盘资金与持仓覆盖校验，也绝不请求交易密码、不解锁交易、不下单。
- **把工作台接进你的 AI Agent。** 一键为 Codex 和 Claude Code 安装本地技能，用自然语言查推荐、问原因、改参数、触发刷新。

---

## 一眼看懂 Lynx

| | Lynx 能做什么 |
| --- | --- |
| **期权雷达** | 切换美股 / 港股，CSP 与 CC 双表并列展示每只标的最佳合约，每组最多突出前三；行尾展开全部合格候选，点击任意合约行呼出右侧合约详情抽屉（盘口、估算手续费、IV/RV 溢价、排序依据与实盘覆盖校验），并支持按淘汰原因分类归因。 |
| **精细门槛配置** | 按市场分别设定通用筛选门槛（支持参数说明气泡），并为每只标的独立配置 CSP / CC 开关、行权价区间、DTE 与按需覆盖；提供状态分栏筛选、即时检索与覆盖项胶囊提示。 |
| **CSP 合约风险** | 详情与 AI 推荐/解释显示每股盈亏平衡价和每张理论最大亏损，注明币种、实际股数、估算卖出费用及标的归零假设；不改变筛选与排名。 |
| **实盘覆盖校验** | 默认关闭，纯行情模拟。手动开启后仅做本机只读查询，按 OM 口径扣除已有空头期权占用，过滤掉现金或正股不足以覆盖 1 手的合约，并叠加 CC 持仓成本底线。 |
| **OpenD 一键管理** | 数据源页自动检测本机富途 OpenD 版本与路径，支持直连富途官方下载 / 更新并查看安装日志，故障时才提示异常。 |
| **可选财报插件** | 在「插件」页按需安装 Dayu 财报，供 Codex 和 Claude Code 查询本地财报或补下载缺失的报告。默认不下载、不启用。 |
| **AI 集成** | 为 **Codex** 和 **Claude Code** 安装、更新与卸载 Lynx 本地技能；通过本机 Unix socket 直接与运行中的 App 对话，不直接改写存储文件。 |
| **菜单栏与静默刷新** | 默认关闭主窗口后留在菜单栏，可在「设置 → 启动与窗口」关闭驻留。支持关闭 / 10 分钟 / 30 分钟 / 1 小时定时刷新；自动判别港美股开休市，系统睡眠暂停、唤醒按需补刷，支持推荐变化与连接异常系统通知。 |
| **原生体验与更新** | 纯 Swift 6 + SwiftUI 原生六页界面，冰川蓝浅色 / 深色 / 跟随系统外观；从官方 GitHub Release 检查更新。API 限流时自动改查官方发布页，网络中断后自动重试。更新包通过 SHA-256 与代码签名校验后，可选择在电脑空闲时安装。 |
| **本地运行** | 期权监控无需 Python。可选的 Dayu 财报插件使用独立的 Python 运行包，运行包和模型均不随 Lynx.dmg 分发。 |

---

## 看清每一笔卖方机会，不只看年化。

很多期权工具只按年化收益排序，容易把高风险、高摩擦或即将发财报的合约顶到最前面。Lynx 按固定基线移植 OM 筛选口径：

- 持有期收益率以 `0.002` 为档宽、档首为锚，避免高年化误导排序。
- 真实读取每只合约的股数（不假定都是 100 股），CSP 核算真实担保现金，CC 按「现价 × 真实一手股数」计算收益。
- 费用、IV/RV、财报日历或关键行情缺失时**显式标注未知**，绝不把缺失值当成 0 放行。
- 点击任意合约行即可在右侧滑出**合约详情抽屉**，直接核对盘口买一/卖一与限价、估算手续费、IV vs RV 溢价、实盘覆盖校验与排序依据，并一键复制合约代码或直达该标的调参。

<p align="center">
  <img src="docs/screenshots/options-inspector.png" width="100%" alt="Lynx 合约详情抽屉：盘口与费用拆解、IV/RV 波动率溢价与排序依据" />
</p>

<details>
<summary>查看计算口径与数据边界</summary>

- **费用模型**：当前按 Futu HK 的港美期权费率估算，随 App 维护更新，暂不支持手工修改。CNY 费用门槛直接读取腾讯公开汇率。
- **实盘覆盖校验（可选，默认关闭）**：仅调用本机 OpenD 只读接口（`Trd_GetAccList` / `Trd_GetFunds` / `Trd_GetPositionList`），识别实盘账户并脱敏展示。CSP 扣除已有空头 Put 占用现金；CC 核算可卖正股并施加 `持仓平均成本 × 1.02` 底线。关键字段缺失时按 fail-closed 过滤。
- **完整规则**：见 [计算规则与数据口径](docs/STRATEGY.md)。

</details>

---

## 按你的交易纪律配置每只标的。

先为美股和港股各自设定通用筛选门槛，再针对每只关注标的微调接货上限（CSP 最高行权价）、卖出下限（CC 最低行权价）与 DTE；支持按全部 / 已启用 / 待补行权价 / 已自定义快速筛选、按代码或名称即时检索并直接在行尾查看已覆盖参数胶囊；必填项为空时自动锁定开关，防止带着不完整参数误扫。

<p align="center">
  <img src="docs/screenshots/configuration.png" width="100%" alt="Lynx 监控配置页：通用筛选门槛与分标的 CSP / CC 行权价配置" />
</p>

---

## 本机 OpenD 集中管理，随时按需开启实盘校验。

不必手动翻官网找安装包或记端口号。在「数据源」页直接检测本机富途 OpenD、官方直连安装或升级、测试 `11111` 端口连接；如果你希望筛选结果结合真实账户资金与正股持仓，也可以在这里一键开启只读覆盖校验。

<p align="center">
  <img src="docs/screenshots/data-sources.png" width="100%" alt="Lynx 数据源页：富途 OpenD 安装管理与只读资金持仓覆盖校验" />
</p>

---

## 直接让 Codex 或 Claude Code 帮你查合约、调参数。

在「AI 集成」页一键安装技能后，无需配置 MCP 或额外后台服务，就能在 Codex / Claude Code 中直接向正在运行的 Lynx 提问或修改配置。

<p align="center">
  <img src="docs/screenshots/ai-integration.png" width="100%" alt="Lynx AI 集成页：为 Codex 与 Claude Code 一键安装本地技能" />
</p>

| 已支持能力 | 你可以这样问 |
| --- | --- |
| **推荐与解释** | “看看美股现在有哪些值得卖的 CSP？” / “为什么 AAPL 这张合约没有进前三？” |
| **关注与策略** | “把 NVDA 加入美股关注，开启 CSP，最高行权价设 120。” |
| **设置与刷新** | “把自动刷新改成 30 分钟，现在立刻刷新一次行情。” |

### 可选的 Dayu 财报

在「插件」（⌘4）选择 Dayu 财报。默认的轻量包支持下载美股 SEC 财报和读取已有的港股、A 股财报。需要下载并解析港股、A 股 PDF 时，选择完整包，安装时会一并下载解析模型。首次下载美股财报前，需在 Lynx 中填写 SEC 联系信息。

插件安装成功后自动启用。你可以在「AI 集成」（⌘5）安装技能，然后让 Codex 或 Claude Code 查询财报。分析使用你自己的 AI 额度，无需另配大模型 API 密钥。可指定已有工作区，切换路径不会搬迁文件。运行包需单独发布后才能从应用内下载，构建与验证方法见 [dayu-fins 文档](dayu-fins/README.md)。

---

## 常驻菜单栏，安静守在后台。

- **按开休市规律静默刷新**：开启菜单栏驻留时，关闭主窗口后仍可刷新。支持关闭 / 10 分钟 / 30 分钟 / 1 小时定时刷新；睡眠暂停，唤醒按到期状态补刷，不重入、不排队。
- **只在重要变化时打扰**：可选开启推荐前三变化通知与连接异常通知（均默认关闭），系统权限仅在开启时申请。
- **可验证的空闲自动升级**：从官方 GitHub Release 检查稳定版，逐项校验 SHA-256、Bundle ID、版本号与代码签名后，可在电脑空闲且无任务时自动重启完成更新。

---

## 快速开始

**系统要求**：macOS 14+ · Apple Silicon（M 系列芯片，arm64）· 本机富途 OpenD

1. **下载安装**：前往 [Releases](https://github.com/liuxie066/Lynx/releases/latest) 下载 `Lynx-<version>-arm64.dmg`，将 `Lynx.app` 拖入「应用程序」。
2. **连接 OpenD**：打开 Lynx 跟随两步引导，检测或直接下载安装本机富途 OpenD，并在官方 OpenD 客户端完成登录（默认端口 `11111`）。
3. **选择首批标的**：勾选预设的港美股标的或添加你关注的股票，设定接货上限 / 卖出下限，按 `⌘R` 立即扫描。

<details>
<summary>首次打开提示“无法验证开发者”怎么办？</summary>

当前分发包采用本地 ad-hoc 签名，尚未完成 Apple 公证。首次打开前可在终端移除隔离属性：

```sh
xattr -dr com.apple.quarantine /Applications/Lynx.app
```

也可下载同版本的 `.dmg.sha256` 文件，运行 `shasum -a 256 -c Lynx-*-arm64.dmg.sha256` 校验安装包完整性。

</details>

---

## 给开发者

### 仓库结构

| 路径 | 职责 |
| --- | --- |
| `Sources/LynxApp` | 原生 SwiftUI 六页界面（期权雷达、监控配置、数据源、插件、AI 集成、设置）、`AppStore`、菜单栏、系统通知与技能管理 |
| `Sources/LynxCore` | 配置校验、OM 策略与费用引擎、OpenD 只读协议适配、汇率、自动更新器、Unix socket 通信 |
| `Sources/OpenDProbe` | 只读 OpenD 握手与单标的扫描验证 CLI（`lynx-opend-probe`） |
| `Tests/LynxCoreTests` | 策略计算向量、异常与坏文件保护、刷新调度、更新校验及 Agent 隔离测试 |
| `macOS/` | `Info.plist`、资产目录（AppIcon 与品牌几何徽标）及 DMG 打包资源 |

### 前置要求

- macOS 14+（Apple Silicon / arm64）
- 完整 Xcode 工具链（构建 Lynx 主应用无需 Python）

### 本地测试与构建

```sh
# 运行全部离线自动化测试
bash scripts/test.sh

# 构建原生 Lynx.app 并启动
bash scripts/build-app.sh
open build/Xcode/Build/Products/Debug/Lynx.app
```

无需连接真实 OpenD，也可以使用**离线预览模式**查看完整六页界面（不读写本地真实配置，不发起行情请求）：

```sh
open -n build/Xcode/Build/Products/Debug/Lynx.app --args --preview
```

### 更多文档

- [`docs/PRD.md`](docs/PRD.md) —— 产品需求、六页交互主线与验收基线
- [`docs/STRATEGY.md`](docs/STRATEGY.md) —— OM 移植计算规则、排序分档与数据口径
- [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md) —— 工程架构、CLI 调试、OpenD 协议与实机验收记录
- [`docs/DESIGN_SYSTEM.md`](docs/DESIGN_SYSTEM.md) & [`docs/designs/theme-colors.md`](docs/designs/theme-colors.md) —— 冰川蓝视觉与原生设计规范
- [`docs/BACKLOG.md`](docs/BACKLOG.md) —— 暂缓实现的需求池

---

## 隐私与数据边界

Lynx 不设账号、无云同步、**不包含任何第三方分析 SDK 或使用统计遥测**。

App 的全部网络活动仅限于以下 4 项透明且可审计的直连：

1. **本机 OpenD（`127.0.0.1:11111`）**：仅在本机回环获取只读行情，及用户手动开启后的只读资金/持仓覆盖信息。
2. **腾讯公开汇率接口**：用于换算 CNY 费用门槛。
3. **GitHub Releases API（`api.github.com` / `github.com`）**：检查稳定版更新并下载经 SHA-256 校验的官方安装包。
4. **富途官方下载地址**：仅在用户于「数据源」页点击检查或安装 OpenD 时触发。

配置、扫描结果与通知基线全部保存在当前用户本地 `Application Support/Lynx` 目录。

---

## 许可证 / License

本项目源代码以 [MIT License](LICENSE) 开源（Copyright © 2026 liuxie066）。

OM 策略规则移植来源与原许可声明见 [`ThirdPartyNotices.md`](ThirdPartyNotices.md)。MIT 许可不覆盖第三方行情数据及其提供方使用条款。
