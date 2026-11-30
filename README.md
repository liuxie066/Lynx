<p align="center">
  <img src="macOS/Assets.xcassets/AppIcon.appiconset/icon_512x512.png" width="128" height="128" alt="Lynx App Icon" />
</p>

<h1 align="center">Lynx</h1>

<p align="center">
  <strong>options monitor for mac</strong><br />
  面向 Apple Silicon 的全 Swift 原生 macOS 期权监控 App，使用本机富途 / moomoo OpenD 分析港股与美股的 CSP / CC 机会
</p>

<p align="center">
  macOS 14+ (Apple Silicon) · Swift 6 / SwiftUI · <a href="https://github.com/liuxie066/Lynx/releases/tag/v0.0.1">v0.0.1</a> · <a href="LICENSE">MIT</a>
</p>

**当前版本：[v0.0.1](https://github.com/liuxie066/Lynx/releases/tag/v0.0.1)（一期开发版，build 1）。** 已接通原生五页界面、行情扫描、策略计算、后台刷新、本地保存、富途 OpenD 安装管理、可选只读实盘覆盖校验和 AI 操作入口。已完成 OpenD 10.11 实机握手、美/港股样本快照及 44 项离线自动化测试；详细验收情况和已知限制见 [开发与验证](docs/DEVELOPMENT.md)。当前以 macOS 14 / arm64 编译，本地 ad-hoc 签名，尚未完成 Apple 公证；Release 目前提供源码，未附预编译安装包。

## 功能

- 期权页切换美股 / 港股，CSP、CC 两张表展示每股票最佳合约；各列表最多取前三，行尾展开其余合格合约，查看筛选原因。
- 展示每手净权利金、持有期 / 年化收益、行权价、到期日、接货折价 / 上行空间、担保现金 / 股数，以及推荐排名变化。
- 独立配置每个市场的通用筛选门槛（支持展开/收起与参数说明气泡）以及每只标的的 CSP / CC 开关、行权价、DTE 和按需覆盖；添加股票时可直接设定 CSP / CC 行权价（开启 CC 时最低行权价必填），DTE 自动按市场默认填入。
- 手动刷新，或关闭 / 10 分钟 / 30 分钟 / 1 小时定时刷新。两市场分别判开休市，共用一轮任务，不重入、不排队；失败保留历史结果。
- 关闭窗口留在菜单栏（顶部状态栏展示 Lynx 几何 Logo）；睡眠停止请求，唤醒按到期状态处理。可选登录启动、推荐变化通知与连接异常通知，默认均关闭。
- 配置、最近结果和通知基线本地保存，无开发者服务器或云同步。
- 五页原生界面（期权、配置、插件、AI 集成、设置），支持原生通顶毛玻璃侧栏、边栏收起/展开与键盘快捷键（⌘R 刷新、⌘, 设置）。设置页提供浅色 / 深色 / 跟随系统三种显示模式。
- 插件页集中管理本机「富途 / moomoo」OpenD：自动检测已安装版本与路径、支持从富途官方直连下载/更新并查看实时安装日志，仅在连接异常时提示故障；提供默认关闭的「资金与持仓覆盖校验」开关，手动开启后可选择已识别的脱敏实盘账户，按 OM 口径只读核对 1 手 CSP / CC 所需资金与正股持仓。
- 为 Codex、Claude Code 安装、更新和卸载 Lynx 技能，通过正在运行的 App 读取结果和修改设置；不直接编辑存储文件。

## 边界与计算

默认仅做行情与一手期权分析，不读取账户、现金、持仓或账本；若用户在插件页手动开启「资金与持仓覆盖校验」，则仅调用本机 OpenD 只读查询（`Trd_GetAccList` / `Trd_GetFunds` / `Trd_GetPositionList`）按 OM 口径扣除已有空头期权占用并筛除无法覆盖 1 手的合约，绝不请求交易密码、不解锁交易、不下单。合约股数来自期权链与快照并核对一致，不能默认 100。CSP 展示担保现金；CC 按“当前股价 × 真实一手股数”计算收益率。

适用 OM 规则按固定基线移植：持有期收益率以 0.002 为档宽、档首为锚，年化不主导排序；去掉账户容量、集中度及 CC 成本门槛。费用、IV/RV、财报日历或必要行情不完整时明确标注，不以未知值代替零。详见 [规则与数据口径](docs/STRATEGY.md)。

费用按 Futu HK 的港美期权模型估算，不支持用户修改；不同 moomoo 地区未逐一核验。CNY 门槛使用腾讯公开汇率，直接从数据源读取。行情数据仍受其提供方使用条款约束。

## AI 能力

| 已纳入一期 | 行为 |
| --- | --- |
| 推荐与解释 | 共用页面结果、其他合格合约、排名、筛选原因、参数和时间 |
| 关注与策略 | 添加 / 移除股票，开关 CSP / CC，修改或恢复参数 |
| App 设置 | 端口、富途插件开关、资金与持仓覆盖校验、外观模式、刷新、通知、登录启动；系统权限仍走 macOS 流程 |
| 状态与刷新 | 读取实际状态；主动刷新共用任务，启动不代表成功 |

名称识别在添加关注时内部完成，不单列 Agent 工具；匹配不唯一时返回候选代码。临时查询、临时条件筛选、MCP、自有聊天 Bot 和历史运行中心未纳入一期。技能安装不等于客户端安装或登录，客户端发现技能可能需要重开会话。

## 开发与构建

环境要求：macOS 14+、Apple Silicon（arm64）、Xcode 及本机官方 OpenD。打开 [Lynx.xcodeproj](Lynx.xcodeproj)，或在完整 Xcode 工具链下运行：

~~~sh
bash scripts/test.sh
bash scripts/build-app.sh
open build/Xcode/Build/Products/Debug/Lynx.app
~~~

纯 Swift 6（SwiftUI、Foundation、AppKit、UserNotifications、ServiceManagement），无第三方运行时或 Python 子进程。OpenD 账号登录由用户在官方客户端完成（富途 OpenD 支持在插件页检测、下载与更新），默认只连本机 `11111` 端口。

- [PRD](docs/PRD.md)
- [开发、验证及 CLI](docs/DEVELOPMENT.md)
- [计算规则](docs/STRATEGY.md)
- [冰川蓝主题](docs/designs/theme-colors.md)

## 许可证

[MIT](LICENSE)，Copyright © 2026 liuxie066。OM 规则移植的来源与原许可见 [ThirdPartyNotices](ThirdPartyNotices.md)；MIT 不覆盖第三方行情数据及其条款。
