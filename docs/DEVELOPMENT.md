# 开发与验证

## 工程

Lynx.xcodeproj 是原生 macOS App，共享 Lynx scheme；Package.swift 用于核心、App 和只读 probe 的编译与测试。Swift 6，无第三方运行时，无 Python 子进程。

| 位置 | 职责 |
| --- | --- |
| Sources/LynxApp | 五页 SwiftUI（期权、配置、插件、AI 集成、设置）、AppStore、菜单栏、系统通知 / 登录项、Agent 业务入口和技能安装 |
| Sources/LynxCore | 配置、数据证据、策略 / 费用 / 排序、OpenD 只读适配、汇率、Unix socket 传输 |
| Sources/OpenDProbe | 显式运行的只读连接 / 样本 / 扫描验证 |
| macOS/Assets.xcassets | AppIcon 与透明品牌标记 |
| Tests/LynxCoreTests | 固定向量、假服务、异常、保存、刷新状态、Agent 和技能文件隔离测试 |

## 构建

当前目标 macOS 14、Apple Silicon arm64；最低系统的跨版本兼容性仍需验证。

~~~sh
bash scripts/test.sh
bash scripts/build-app.sh
open build/Xcode/Build/Products/Debug/Lynx.app
~~~

Xcode 在其他磁盘时，通过当前终端的 DEVELOPER_DIR 指向该 Xcode 的 Contents/Developer，无须改全局 xcode-select。AppIcon 由资产目录配置，采用本地 ad-hoc 签名，不是公证分发包。无需创建 Release 才能本地运行。

只有命令行工具时可用备用构建，但它不替代 actool 验收：

~~~sh
bash scripts/build-app.sh --swiftpm
open build/Lynx.app
~~~

离线界面预览显式使用 --preview；不读写真实配置、不连接 OpenD、不开放 Agent 入口。展示数据不是行情或计算证据。

~~~sh
open -n build/Xcode/Build/Products/Debug/Lynx.app --args --preview
~~~

功能验收可用 --data-directory 指定独立目录。一次只运行一个提供 Agent 入口的 App，避免将命令发给另一实例；正常新安装先进入引导，只有确认导入后才添加所选默认股票。

## 保存、刷新和系统功能

配置和最近结果以 Codable JSON 原子保存于当前用户 Application Support 的 Lynx 目录。坏配置、未知版本、重复或非标准股票代码会阻止覆盖原配置；坏结果文件也保留并提示，配置本身仍可编辑。手工修复文件后重新启动恢复保存。

保存每股票的两个方向、输入草稿、高级参数、端口、刷新与通知偏好，以及每市场结果 / 参数 / 时间 / 基线。启动先显示历史结果；只有自动刷新开启且到期才检查市场，休市不取新期权快照。设置变化取消旧扫描并使对应市场基线失效。单个失败不清除其他市场结果，价格变化不触发推荐通知。

单轮任务串行处理两市场，不重入、不排队。OpenD 请求分协议限频、每请求 15 秒超时并定期保活；取消会关闭自有连接。睡眠取消请求，唤醒按到期状态处理。退出不停止 OpenD。关闭窗口留菜单栏，首次关窗提醒。登录项使用 SMAppService；通知使用 UNUserNotificationCenter，只有开启开关时申请权限。

费用与数据边界见 [STRATEGY](STRATEGY.md)。日历未知年份、未核实地区费用、权限不足均不能冒充已支持；2026 汇率会话日历需要在下一年度随 App 维护更新。

## AI 本地入口

App 可执行文件同时提供 --agent JSON 命令模式，不另装 Python、后台服务或 MCP。示例中的路径应换成正在运行 App 的实际位置：

~~~sh
Lynx.app/Contents/MacOS/Lynx --agent '{"command":"list","arguments":{}}'
Lynx.app/Contents/MacOS/Lynx --agent '{"command":"recommendations","arguments":{"market":"us","strategy":"CC"}}'
Lynx.app/Contents/MacOS/Lynx --agent '{"command":"strategy.set","arguments":{"market":"us","symbol":"AAPL","strategy":"CC","enabled":"true"}}'
~~~

传输使用当前用户私有目录中的 Unix socket，校验对端用户，带独占入口锁；没有 TCP / HTTP 监听。CLI 与界面共享 AppStore，不直接改 JSON。结果含 ok、实际数据或错误；失败返回非零，写入错误同时返回实际配置。写入超时是结果未知，应先读状态，不盲目重复写。

能力：list、status、recommendations、explain、watch.add、watch.remove、strategy.set、strategy.reset、settings.set、refresh。参数均为字符串，布尔值 true / false；市场 us / hk，方向 CSP / CC；settings.set 支持 port、refreshMinutes、recommendationNotifications、connectionNotifications、launchAtLogin、appearance（light / dark / system）、futuPluginEnabled 与 checkAccountCoverage。具体参数由随 App 管理的 SKILL.md 说明。主动刷新返回任务启动 / 共用状态，不能当作扫描成功。

Codex 技能放在用户 .agents/skills/lynx，Claude Code 放在 .claude/skills/lynx。仅用户点击安装 / 更新后写入。卸载只删除带 Lynx 管理标记的技能文件，不覆盖其他技能或客户端配置；存在非托管同名目录时拒绝。技能记录 App 可执行路径，移动 App 后应更新。客户端检测只检查标准 CLI 路径，不检查账户或登录。

## OpenD 验证

用户自行登录官方 OpenD，默认本机 11111。仅支持本机未加密 JSON 接入，不修改 OpenD 配置。协议使用 44-byte FT little-endian 帧、format 1、SHA-1 校验；packetEncAlgo -1 为 None，0 是旧式加密。

~~~sh
swift run lynx-opend-probe
swift run lynx-opend-probe --market us --symbol AAPL
swift run lynx-opend-probe --market us --symbol AAPL --scan true
~~~

默认只握手；market + symbol 请求最多一个期限、两个合约样本。--scan true 显式做一个股票 CC 7–14 DTE 扫描，包括公开汇率、交易日历、历史日线和财报数据；不修改 App 配置。扫描返回 2 表示数据不完整，0 仍需结合休市 / 候选结果判断。不开账户、不订阅交易、不下单。

只读协议：InitConnect 1001、KeepAlive 1004、历史日线 3103、静态证券 3202、快照 3203、期权链 3209、交易日历 3219、市场状态 3223、到期日 3224、财报日历 3401。交易日历 US 编号为 2，与报价 US 编号 11 不同。参照 [官方文档](https://openapi.futunn.com/futu-api-doc/)。只保留需要的行情字段与版本，不存登录身份或握手密钥。

## 验收记录与限制

2026-11-25，本地 Xcode 27.2 / Swift 6 / arm64：

- 原生 Debug 构建成功，资产目录与图标纳入 App。最终检查次数、签名和文件哈希见本轮 review 记录。
- 自动化测试覆盖 OM 四组固定计算输入、收益分档、CC 跨股票排序、未知数据 / OI、RV / 日历、配置与结果坏文件保护、刷新单任务 / 到期 / 睡眠、两市场失败隔离、通知基线、Agent 错误及技能安装 / 更新 / 卸载。
- OpenD 10.11 真实握手成功；美股 AAPL CC 完整扫描成功，当前无合格候选，原因含 IV/RV 和 Delta 门槛。没有为了展示推荐放宽默认门槛。
- 原生 App 实际通过 Unix socket 完成美股 AAPL / 港股 00700 识别、写配置、触发刷新和回读；第二次刷新明确复用任务。美股成功，港股当时休市，未声称港股开市扫描已验收。
- 桌面工具看到原生窗口，但再次检查时系统报告锁屏；完整视觉和点击验收暂未完成。
- 未为测试而开启用户通知、登录项或写入实际客户端技能目录；通知送达 / 点击、系统登录启动及 Codex / Claude 新会话发现技能仍待人工验收。技能文件生命周期已在独立目录测试。
- 无 Release、公证分发、生产部署、账户读取或交易。原工作区未提交内容保留，工作树交付状态以最终回执为准。

## 原生界面打磨验证

本轮保持四页、市场切换和 CSP / CC 卡片的信息结构，统一控件密度、卡片边界、数字对齐和空状态。大表格仅准备轻量行数据，金额在单元格显示时格式化；同一标的的候选通过索引查找，表格可见高度封顶但不截断数据。AI 安装状态在进入页面、App 激活及安装操作后更新。

PresentationTests 覆盖 100 只股票 / 6,000 条候选的完整性、前三、子行缩进数据关系、非 100 股合约及空表格；计时只测行数据准备，不代表渲染帧率或真实行情扫描耗时。取消股票识别的测试验证：即使提供方在取消后返回成功，也不能继续写入关注列表。

2026-11-25 后续解锁验收：此前提交完成原生浅色期权页、深色四页与添加窗口检查；市场切换、行尾展开/收起、键盘切页、Tab / Shift-Tab、⌘, 和 Esc 均有实机证据。实际 VoiceOver 字幕确认了配置字段、表格数据和行尾按钮，并能通过旁白操作键展开与收起。未开启通知或登录项，未读取账户或请求新行情。小窗口滚动、高对比度与最低支持系统不在已通过范围内。

随后按用户指定的高清设计图恢复左对齐页标题、侧栏品牌、文字策略标题、表格层级及四页尺寸。原生表格及数据准备方式保留，视口随 70 pt 行高调整为最多 526 pt。进一步修复子行连续底色、固定宽度圆角市场切换、表头对齐及按钮轮廓；配置和端口输入使用原生 NSTextField。最新构建、签名、差异检查及 32 项测试通过。

本次原生预览已截图复核四页及浅深色展开子行；验证了市场切换、展开、实际键盘编辑后校验提示更新、Tab / Shift-Tab。新增测试覆盖输入绑定切换到其他标的后不写错股票。未请求新行情或保存预览设置。系统外观恢复为自动。本次没有重新执行完整 VoiceOver 审计；行底色和表头适配依赖 SwiftUI 当前采用 NSTableView 的层级，最低支持系统及长表格滚动复用仍需扩展实机验收。

## 五页 Liquid Glass、插件管理与外观模式验证（2026-11-29）

- 新增外观模式持久化与实时切换（`AppearanceMode`：`light` / `dark` / `system`，兼容无该字段的旧配置）以及券商插件配置（`BrokerPluginsConfiguration` / `FutuOpenDPluginConfig` 与 `port` 双向同步，停用插件时拦截刷新与解析并取消在途任务）。
- 原生 SwiftUI 升级为五页（期权、配置、插件、AI 集成、设置）：悬浮毛玻璃侧栏、顶部边栏折叠按钮、无分割线标题区、16 pt 连续圆角卡片、期权 / 配置 / 插件三页统一方案 A 左对齐下沉展开层；插件页集中管理富途 / moomoo OpenD 连接且仅在异常时显示故障提示；设置页首项提供浅色 / 深色 / 跟随系统缩略图切换。
- 自动化测试：35/35 项通过（含外观与插件向后兼容/校验、插件停用拦截、Agent `appearance` / `futuPluginEnabled` 读写及五页导航顺序测试）。
- 原生构建：完整 Xcode Debug 构建成功，`codesign --verify --deep --strict` 通过，包内含 `Assets.car` 与 `AppIcon.icns`。
- OpenD 10.11 只读验证：本机 11111 端口握手通过，美股 `AAPL` 与港股 `00700` 只读样本快照均正常返回；当日为周日休市，两市场 `--scan true` 均如实返回“休市 · 保留历史结果”（非交易时段完整开市港股扫描仍需在工作日开市时段验证）。
- Agent 本地 Unix socket 独立目录实测：`list`、`status`、`settings.set`（切换 `appearance` 与 `futuPluginEnabled`）及状态回读全部通过，未触碰用户真实配置、通知权限、登录项或客户端技能目录。

## 新用户引导与隔离复测（2026-12-08）

正常新安装不预置股票，先显示三步引导：欢迎、OpenD（可跳过）、默认标的选择（可跳过）。完成导入才添加所选股票。新安装在内存置 `preferences.onboardingCompleted = false`，不立即写盘；中途关窗提醒、改端口或安装相关保存也保留 false，重启继续引导。旧合法 JSON 缺该键为 nil，升级静默跳过；完成/跳过为 true。手写解码必须显式 `decodeIfPresent`，schema 仍为 1。

```sh
# 请换成实际构建路径；为每轮使用独立测试目录
build/Lynx.app/Contents/MacOS/Lynx --data-directory "$HOME/Lynx-QA-fresh"
build/Lynx.app/Contents/MacOS/Lynx --data-directory "$HOME/Lynx-QA-fresh" --reset-onboarding
build/Lynx.app/Contents/MacOS/Lynx --preview --reset-onboarding
```

损坏配置禁止保存时，保护优先于 reset 和设置页重开：不展示引导，保留原文件与顶栏警告。Preview 引导不读写真实数据、不连接 OpenD、不开放 Agent 入口；禁止下载/安装、外部打开和路径变更。普通 `--preview` 直接进入期权页。

引导仅在 UI 禁用刷新/边栏命令；AgentBridge 仍走既有共同校验与单任务刷新。不要为引导在 `AppStore.refresh()` 全局加拦截。激活探测复用 `AppStore.start()` 唯一观察者：引导 OpenD 步骤最短 2 秒，其余 10 秒；后台心跳 60 秒。ChromeProbe 每个窗口首次配置一次，不因状态更新重置输入焦点。

默认导入为美股 AAPL/NVDA/TSLA/MSFT、港股 00700/09988/03690/09992：CC 开、行权价空，CSP 关、不编造接货上限，两方向 DTE 美股 7–60 / 港股 7–90。自动扫描现价至 1.2×现价（含端点），按实时市场状态展示结果、休市、空结果或数据缺口。手工添加 CC 仍要求最低行权价。导入须对最新 stocks 幂等合并，与完成位一次原子配置写入；保存返回值区分配置与 results 写入，配置失败保留引导并提示。

设置页重开后完成/跳过均留原页面、原市场，不首刷；首次引导显式跳过落期权页、不首刷；正常完成仅已连、有启用标的且无 checking/refreshing 时首刷，未连且本次新增标的落配置页，其余落期权页。检查在途不等待或排队刷新。

新增 `.swift` 必须同步 SwiftPM 目录与 Xcode 单 target 的 file reference / group / build file / sources phase。App 文件使用条件 `canImport(LynxCore)` 导入；测试不得加入生产 target。欢迎 Canvas/TimelineView 纯绘制，状态修改只在 `.task` 中进行，1.50 秒停止帧调度，Reduce Motion 为 0.2 秒纯淡入；与菜单栏共用 V3 四面几何。

## Release DMG 构建与验证

```sh
bash scripts/build-dmg.sh
bash scripts/build-dmg.sh --swiftpm --no-finder-layout
bash scripts/build-dmg.sh --app-path /实际路径/Lynx.app --output-dir build/packages --no-finder-layout
# 可在单次调用前设置，不修改全局 xcode-select
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bash scripts/build-dmg.sh
CODESIGN_IDENTITY='-' bash scripts/build-dmg.sh --swiftpm --no-finder-layout
```

脚本验证 `xcodebuild -version` 实际成功才选完整 Xcode；选中后的编译/签名失败直接非零，不回退掩盖错误。仅无完整 Xcode 或显式 `--swiftpm` 使用 release arm64 备用构建。SwiftPM 不运行 actool，不代替完整 Xcode 的资产目录验收。

默认输出 `build/Lynx-<CFBundleShortVersionString>-arm64.dmg`（当前 `0.0.1`）与 `.dmg.sha256`；哈希文件只含相对文件名，便于跨机 `shasum -a 256 -c`。先 ditto 拷贝 bundle、创建 Applications 软链、生成 UDRW，GUI 下有界尝试 Finder 600×380 对称布局；无头或自动化授权拒绝仅警告降级。转换 UDZO 后强制 verify、只读回挂签名深度严格校验、arm64、软链与哈希自检；退出 trap 卸载清理。所有门禁成功才返回 0。

默认 ad-hoc，不含 Apple 公证。远端测试机先确认来源及哈希，再按 [TEST_CASES.md](TEST_CASES.md) 处理 Gatekeeper；不要为未知包移除隔离属性。构建仅产生本地产物，不上传、发布、升级或替换运行版本。正式 Developer ID 与公证是后续独立阶段。

## 正式验收入口

[TEST_CASES.md](TEST_CASES.md) 统一维护 P0 DMG 远端 MacBook Pro 下载/校验/安装/真正冷启动、引导三态/原子失败/路由/预览隔离、PR #8/#9 与五页核心回归。自动化与 GUI/真实系统验收分别记录；不要把历史验收记录或离线测试视作本次新包远端通过。最新通过数、构建日志、SHA-256 与未验收范围以当前执行回执为准。上文历史记录保留其原日期和范围；当前界面为五页、10pt 卡片圆角、#1/#2/#3 排名、实测最多5行自适应表格，不再采用早期16pt/7行草稿。
