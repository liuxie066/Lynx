import SwiftUI
import AppKit
#if canImport(LynxCore)
import LynxCore
#endif

private func pageSectionTitle(_ title: String) -> some View {
    Text(title)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.leading, 10)
        .padding(.top, 4)
}

struct PluginsPage: View {
    @EnvironmentObject private var store: AppStore
    @ViewState<Bool> private var futuExpanded = true
    @ViewState<Bool> private var installLogExpanded = false

    private enum OpenDVisualState {
        case installing, notInstalled, ready, waitingLogin, fault
    }

    private var openDState: OpenDVisualState {
        if store.installingOpenD { return .installing }
        if store.openDInstallation == nil { return .notInstalled }
        if store.connectionFault != nil { return .fault }
        if store.lastHandshake != nil || Market.allCases.contains(where: { store.record($0).lastSuccess != nil }) {
            return .ready
        }
        return .waitingLogin
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            pageSectionTitle("券商插件")

            Card {
                HStack(spacing: 14) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 36, height: 36)
                        .background(Theme.selection, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("富途 / moomoo")
                            .font(.system(size: 14, weight: .semibold))
                        Text("美股、港股行情与期权链")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 16)

                    if let fault = store.connectionFault, !futuExpanded {
                        Label("连接异常", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.error)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Theme.errorBackground, in: Capsule())
                            .help(fault)
                    }

                    Toggle(
                        "启用富途 / moomoo 插件",
                        isOn: Binding(
                            get: { store.futuPluginEnabled },
                            set: { store.setFutuPluginEnabled($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)

                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) { futuExpanded.toggle() }
                    } label: {
                        Image(systemName: futuExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("\(futuExpanded ? "收起" : "展开")富途 / moomoo 配置")
                    .accessibilityValue(futuExpanded ? "已展开" : "已收起")
                }
                .padding(.horizontal, Theme.inset)
                .padding(.vertical, 16)

                if futuExpanded {
                    Divider()
                    VStack(alignment: .leading, spacing: 0) {
                        openDInstallSection
                        Divider().padding(.vertical, 18)
                        openDPortSection
                        Divider().padding(.vertical, 18)
                        openDMarketSection
                    }
                    .padding(.horizontal, Theme.inset)
                    .padding(.vertical, 20)
                }
            }
        }
        .onAppear {
            store.refreshOpenDInstallation()
            if store.openDLatestRelease == nil { store.checkLatestOpenDRelease() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.refreshOpenDInstallation()
        }
    }

    private var openDInstallSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("富途 OpenD").font(.system(size: 14.5, weight: .semibold))
                Spacer()
                openDStatusPill
            }

            switch openDState {
            case .notInstalled:
                Text("未在「应用程序」中检测到官方 Futu OpenD。可直接从富途官方下载安装，或指定本机已有位置。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    let versionSuffix = store.openDLatestRelease.map { " (\($0.version))" } ?? ""
                    Button("下载并安装 OpenD\(versionSuffix)") { store.startOpenDInstall() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(store.preview || !store.futuPluginEnabled)
                    Button("选择已有位置…") { pickExistingOpenDApp() }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .disabled(store.preview)
                    Button("moomoo 官方下载页 ↗") {
                        NSWorkspace.shared.open(OpenDReleaseInfo.moomooDownloadPageURL)
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.accent)
                    .padding(.leading, 4)
                }
                if let err = store.openDInstallError {
                    Text(err).font(.system(size: 12)).foregroundStyle(Theme.error).textSelection(.enabled)
                }

            case .installing:
                installingProgressView

            case .waitingLogin, .ready, .fault:
                if let installed = store.openDInstallation {
                    HStack(spacing: 12) {
                        Text("版本").font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
                        Text(installed.version ?? "未知")
                            .font(.system(size: 13))
                            .monospacedDigit()
                        if store.checkingOpenDRelease {
                            ProgressView().controlSize(.small)
                        } else {
                            Button { store.checkLatestOpenDRelease() } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("检查官方最新版本")
                            .accessibilityLabel("检查 OpenD 最新版本")
                        }
                        if store.openDUpdateAvailable, let latest = store.openDLatestRelease {
                            Button("更新到 \(latest.version)") { store.startOpenDInstall() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(Theme.accent)
                                .disabled(store.preview || !store.futuPluginEnabled)
                        } else if store.openDLatestRelease != nil {
                            Text("已是最新").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    HStack(spacing: 12) {
                        Text("位置").font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
                        Text(installed.path)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(Theme.ink)
                            .textSelection(.enabled)
                        Button("打开 OpenD") { store.launchOpenDApp() }
                            .buttonStyle(.borderless)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.accent)
                        Button("更改位置…") { pickExistingOpenDApp() }
                            .buttonStyle(.borderless)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    if openDState == .waitingLogin {
                        HStack(spacing: 14) {
                            Text("安装已完成。请打开官方 OpenD 登录富途账号并开启 \(store.configuration.port) 端口，再点击检查连接。")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.ink)
                            Spacer(minLength: 12)
                            Button("打开 Futu OpenD") { store.launchOpenDApp() }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.regular)
                            Button("检查连接") { store.checkConnection() }
                                .buttonStyle(.bordered)
                                .controlSize(.regular)
                                .disabled(!store.futuPluginEnabled || store.checking || store.refreshing || !store.validPort || store.preview)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
                    }
                    if let err = store.openDInstallError {
                        Text(err).font(.system(size: 12)).foregroundStyle(Theme.error).textSelection(.enabled)
                    }
                    if !store.openDInstallLogs.isEmpty {
                        installLogDisclosure
                    }
                }
            }
        }
    }

    private var installingProgressView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                let p = store.openDInstallProgress
                Text("第 \(p?.step ?? 1)/\(p?.totalSteps ?? 4) 步 · \(p?.title ?? "准备安装…")")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Button("取消") { store.cancelOpenDInstall() }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.accent)
            }
            HStack {
                Text(store.openDInstallProgress?.detail ?? "")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 12)
                if let started = store.openDInstallStartedAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let secs = max(0, Int(context.date.timeIntervalSince(started)))
                        Text(String(format: "已用 %d:%02d", secs / 60, secs % 60))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if let fraction = store.openDInstallProgress?.fraction {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .tint(Theme.accent)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }
            installLogDisclosure
        }
    }

    private var installLogDisclosure: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.14)) { installLogExpanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: installLogExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                    Text("安装日志（\(store.openDInstallLogs.count) 行）")
                        .font(.system(size: 12))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            if installLogExpanded {
                ScrollView {
                    Text(store.openDInstallLogs.joined(separator: "\n"))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(maxHeight: 150)
                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
            }
        }
    }

    @ViewBuilder
    private var openDStatusPill: some View {
        switch openDState {
        case .ready:
            statusBadge("可以使用", color: Theme.success, bg: Theme.successBackground)
        case .installing:
            statusBadge("正在安装", color: Theme.selectionInk, bg: Theme.selection)
        case .waitingLogin:
            statusBadge("待启动登录", color: Theme.warning, bg: Theme.warningBackground)
        case .fault:
            statusBadge("连接异常", color: Theme.error, bg: Theme.errorBackground)
        case .notInstalled:
            statusBadge("未安装", color: .secondary, bg: Theme.subtle)
        }
    }

    private func statusBadge(_ label: String, color: Color, bg: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(color)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(bg, in: Capsule())
    }

    private var openDPortSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("本机 OpenD 端口").font(.system(size: 14.5, weight: .semibold))
                Spacer()
                Text(portSectionStatusText)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(portSectionStatusColor)
            }
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Text("127.0.0.1 :")
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    RoundedInput(
                        placeholder: "11111",
                        text: $store.portText,
                        label: "OpenD 端口",
                        enabled: store.futuPluginEnabled && !store.checking && !store.refreshing
                    )
                    .frame(width: 82, height: 30)
                    .onChange(of: store.portText) { _, _ in store.savePort() }
                }
                Button("保存") { store.savePort() }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(!store.futuPluginEnabled || !store.validPort || store.checking || store.refreshing)
                Button(store.checking ? "检查中…" : "检查连接") { store.checkConnection() }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(!store.futuPluginEnabled || store.checking || store.refreshing || !store.validPort || store.preview || store.installingOpenD)
                if store.checking {
                    ProgressView().controlSize(.small)
                    Button("取消") { store.cancelCheck() }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                }
                if !store.validPort {
                    Text("端口必须为 1–65535。").font(.system(size: 12)).foregroundStyle(Theme.warning)
                }
                Spacer()
            }
            if let fault = store.connectionFault {
                Text(fault).font(.system(size: 12)).foregroundStyle(Theme.error).textSelection(.enabled)
            }
            Text("账号登录与安全验证只在官方 OpenD 客户端（~/.com.futunn.FutuOpenD）中完成。Lynx 仅读取本机只读行情，不保存任何富途账号或密码。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if openDState != .notInstalled {
                HStack(spacing: 4) {
                    Text("使用 moomoo 国际版？前往").font(.system(size: 12)).foregroundStyle(.secondary)
                    Button("moomoo OpenAPI 官方下载页 ↗") {
                        NSWorkspace.shared.open(OpenDReleaseInfo.moomooDownloadPageURL)
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.accent)
                    Text("安装后，在此填入相同监听端口即可。").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var portSectionStatusText: String {
        if !store.futuPluginEnabled { return "插件已停用" }
        switch openDState {
        case .notInstalled: return "待安装"
        case .installing: return "等待安装完成"
        case .ready: return "已连接"
        case .fault: return "连接异常"
        case .waitingLogin: return "未连接"
        }
    }

    private var portSectionStatusColor: Color {
        if !store.futuPluginEnabled { return .secondary }
        switch openDState {
        case .ready: return Theme.success
        case .fault: return Theme.error
        case .waitingLogin: return Theme.warning
        case .notInstalled, .installing: return .secondary
        }
    }

    private var openDMarketSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("行情权限").font(.system(size: 14.5, weight: .semibold)).padding(.bottom, 2)
            ForEach(Market.allCases) { market in
                HStack {
                    Text("\(market.title)期权行情").font(.system(size: 13)).foregroundStyle(.secondary)
                    Spacer()
                    Text(openDState == .notInstalled ? "安装并登录 OpenD 后自动验证" : store.record(market).message)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(openDState == .notInstalled ? .secondary : Theme.ink)
                }
            }
            if let checked = store.lastHandshake {
                let ver = store.lastHandshakeServerVersion.map { " · OpenD \($0)" } ?? ""
                Text("更新于 \(checked.formatted(date: .numeric, time: .standard))\(ver)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        }
    }

    private func pickExistingOpenDApp() {
        let panel = NSOpenPanel()
        panel.title = "选择已安装的 Futu OpenD 应用"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if panel.runModal() == .OK, let url = panel.url {
            store.setCustomOpenDAppPath(url.path)
        }
    }
}

struct AIPage: View {
    @EnvironmentObject private var store: AppStore
    @ViewState<[AgentSkill: AgentSkill.Status]> private var statuses = [:]
    private let capabilities: [(String, String, String)] = [
        ("list.bullet.rectangle", "读取推荐", "与页面共用结果、前三和展开合约"),
        ("text.bubble", "解释结果", "排序、筛选原因、数据时间与有效参数"),
        ("star", "管理关注股票", "增删标的，名称在内部解析"),
        ("slider.horizontal.3", "修改策略参数", "独立开关 CSP / CC、修改或恢复参数"),
        ("gearshape", "配置 App", "连接、插件、外观、刷新、通知与登录启动"),
        ("arrow.clockwise", "查看状态与刷新", "共用 App 单轮任务，不重复取数")
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            pageSectionTitle("可用能力")
            Card {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 20) {
                    ForEach(capabilities, id: \.0) { icon, name, detail in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: icon)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                                .frame(width: 34, height: 34)
                                .background(Theme.selection, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(name).font(.system(size: 13.5, weight: .semibold))
                                Text(detail).font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(Theme.inset)
            }
        }

        VStack(alignment: .leading, spacing: 10) {
            pageSectionTitle("智能体技能")
            HStack(alignment: .top, spacing: Theme.gap) {
                ForEach(Array(AgentSkill.allCases.reversed()), id: \.rawValue) { agent in
                    let status = statuses[agent]
                    Card {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(agent.rawValue).font(.system(size: 16, weight: .semibold))
                            Text("安装 Lynx 技能后，在 \(agent.rawValue) 中用自然语言操作本地 App。")
                                .font(.system(size: 13)).foregroundStyle(.secondary)
                            Text(status?.client ?? "正在检查客户端…").font(.caption).foregroundStyle(.secondary)
                            Divider().padding(.top, 6)
                            HStack(spacing: 10) {
                                Label(status?.installation ?? "正在检查技能…", systemImage: status?.installed == true ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 12))
                                    .foregroundStyle(status?.installed == true ? Theme.success : .secondary)
                                Spacer()
                                if status?.installed == true {
                                    Button("卸载", role: .destructive) {
                                        do { try agent.uninstall(); store.integrationMessage = "已卸载 Lynx 技能" }
                                        catch { store.integrationMessage = error.localizedDescription }; reloadStatuses()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.regular)
                                    .disabled(store.preview || status == nil)
                                }
                                Button(status?.installed == true ? "更新技能" : "安装 Lynx 技能") {
                                    do {
                                        guard let executable = Bundle.main.executableURL else { return }
                                        try agent.install(executable: executable)
                                        store.integrationMessage = "技能已写入；重开 Agent 会话后可发现。请保持 App 运行。"
                                    } catch { store.integrationMessage = error.localizedDescription }; reloadStatuses()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.regular)
                                .disabled(store.preview || status == nil)
                            }
                        }.padding(Theme.inset).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .onAppear { reloadStatuses() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reloadStatuses() }

        VStack(alignment: .leading, spacing: 10) {
            pageSectionTitle("开始使用")
            Card {
                VStack(alignment: .leading, spacing: 14) {
                    Text("安装后可在 Agent 中这样提问：").foregroundStyle(.secondary)
                    Divider()
                    Label("看看美股 CSP 的前三推荐，解释它们为什么排在前面。", systemImage: "arrow.up.right")
                    Divider()
                    Label("把刷新间隔改成 30 分钟。", systemImage: "arrow.up.right")
                    Divider()
                    Text("Agent 通过本机入口操作正在运行的 App。不读取真实账户、持仓或交易，不修改费用。系统通知权限仍由你在 macOS 中批准。")
                        .font(.callout).foregroundStyle(.secondary)
                    if let message = store.integrationMessage {
                        Text(message).font(.callout).textSelection(.enabled)
                    }
                }.padding(Theme.inset).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    private func reloadStatuses() {
        statuses = Dictionary(uniqueKeysWithValues: AgentSkill.allCases.map { ($0, $0.status()) })
    }
}

struct SettingsPage: View {
    @EnvironmentObject private var store: AppStore
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            pageSectionTitle("外观")
            Card {
                HStack(alignment: .center, spacing: 20) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("显示模式").font(.system(size: 14, weight: .medium))
                        Text("选择浅色、深色或跟随 macOS 系统外观。").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 20)
                    HStack(spacing: 14) {
                        ForEach(AppearanceMode.allCases) { mode in
                            AppearanceOptionTile(
                                mode: mode,
                                selected: store.preferences.appearance == mode
                            ) {
                                store.preference(\.appearance).wrappedValue = mode
                            }
                        }
                    }
                }
                .padding(.horizontal, Theme.inset)
                .padding(.vertical, 18)
            }
        }

        VStack(alignment: .leading, spacing: 10) {
            pageSectionTitle("自动刷新")
            Card {
                settingRow("刷新间隔", detail: "两个市场共用间隔，分别判断开休市。") {
                    Picker("刷新间隔", selection: store.preference(\.refreshMinutes)) {
                        Text("关闭").tag(0); Text("10 分钟").tag(10); Text("30 分钟").tag(30); Text("1 小时").tag(60)
                    }.frame(width: 130).labelsHidden().controlSize(.large)
                }
                footer("休市自动跳过；睡眠期间不刷新，唤醒后到期仅补一次。")
            }
        }

        VStack(alignment: .leading, spacing: 10) {
            pageSectionTitle("通知")
            Card {
                settingRow("推荐前三变化", detail: "合约、顺序或数量变化时通知；首次成功不通知。") {
                    Toggle("推荐变化通知", isOn: store.preference(\.recommendationNotifications)).labelsHidden().toggleStyle(.switch)
                }
                Divider()
                settingRow("连接异常", detail: "同一故障只提醒一次，恢复后重新计数。") {
                    Toggle("连接异常通知", isOn: store.preference(\.connectionNotifications)).labelsHidden().toggleStyle(.switch)
                }
                footer("\(store.notificationStatus)。开启时再申请系统通知权限。")
            }
        }

        VStack(alignment: .leading, spacing: 10) {
            pageSectionTitle("启动与窗口")
            Card {
                settingRow("登录时启动 Lynx", detail: "默认关闭，使用 macOS 登录项。") {
                    Toggle("登录时启动", isOn: Binding(get: { store.launchAtLogin }, set: store.setLogin)).labelsHidden().toggleStyle(.switch)
                }
                Divider()
                settingRow("关闭窗口后留在菜单栏", detail: "继续按设置刷新；退出 Lynx 不停止 OpenD。") {
                    Image(systemName: "checkmark").foregroundStyle(.secondary)
                }
            }
        }

        VStack(alignment: .leading, spacing: 10) {
            pageSectionTitle("数据与费用")
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text("配置与最近结果只保存在本机，不做云同步。行情来自已启用的券商插件；CNY 费用门槛使用腾讯公开汇率。")
                    Text("当前费用模型依据 Futu HK 的港美期权费率估算；其他 moomoo 地区尚未核验。费用随 App 更新，不提供手工修改。")
                    if let message = store.integrationMessage { Text(message).foregroundStyle(Theme.warning) }
                }.font(.callout).padding(Theme.inset)
            }
        }
    }

    private func footer(_ text: String) -> some View {
        VStack(spacing: 0) {
            Divider()
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Theme.inset).padding(.vertical, 14)
                .background(Theme.subtle)
        }
    }

    private func settingRow<Control: View>(_ title: String, detail: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 14, weight: .medium))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 24); control()
        }.padding(.horizontal, Theme.inset).padding(.vertical, 18)
    }
}

private struct AppearanceOptionTile: View {
    let mode: AppearanceMode
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                previewThumbnail
                    .frame(width: 78, height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(selected ? Theme.accent : Theme.border, lineWidth: selected ? 2 : 1)
                    )
                Text(mode.title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.selectionInk : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("显示模式：\(mode.title)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var previewThumbnail: some View {
        switch mode {
        case .light:
            windowSample(dark: false)
        case .dark:
            windowSample(dark: true)
        case .system:
            HStack(spacing: 0) {
                windowSample(dark: false)
                    .frame(width: 78, height: 50)
                    .frame(width: 39, alignment: .leading)
                    .clipped()
                windowSample(dark: true)
                    .frame(width: 78, height: 50)
                    .frame(width: 39, alignment: .trailing)
                    .clipped()
            }
        }
    }

    private func windowSample(dark: Bool) -> some View {
        let bg = dark ? Color(red: 0.11, green: 0.12, blue: 0.15) : Color(red: 0.94, green: 0.96, blue: 0.98)
        let sidebar = dark ? Color(red: 0.16, green: 0.18, blue: 0.22) : Color(red: 0.90, green: 0.92, blue: 0.96)
        let card = dark ? Color(red: 0.21, green: 0.23, blue: 0.28) : Color.white
        let accent = dark ? Color(red: 0.42, green: 0.66, blue: 1.0) : Color(red: 0.0, green: 0.40, blue: 0.85)
        let line = dark ? Color.white.opacity(0.24) : Color.black.opacity(0.16)

        return HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 2.5) {
                    Circle().fill(Color.red.opacity(0.75)).frame(width: 4, height: 4)
                    Circle().fill(Color.yellow.opacity(0.75)).frame(width: 4, height: 4)
                    Circle().fill(Color.green.opacity(0.75)).frame(width: 4, height: 4)
                }
                RoundedRectangle(cornerRadius: 2).fill(accent.opacity(0.32)).frame(height: 5)
                RoundedRectangle(cornerRadius: 2).fill(line).frame(width: 14, height: 3)
                RoundedRectangle(cornerRadius: 2).fill(line).frame(width: 12, height: 3)
                Spacer(minLength: 0)
            }
            .padding(5)
            .frame(width: 24)
            .background(sidebar, in: RoundedRectangle(cornerRadius: 5, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle(cornerRadius: 2).fill(line).frame(width: 22, height: 4)
                RoundedRectangle(cornerRadius: 4)
                    .fill(card)
                    .overlay(alignment: .leading) {
                        VStack(alignment: .leading, spacing: 3) {
                            RoundedRectangle(cornerRadius: 1.5).fill(accent.opacity(0.75)).frame(width: 14, height: 3)
                            RoundedRectangle(cornerRadius: 1.5).fill(line).frame(width: 30, height: 2.5)
                            RoundedRectangle(cornerRadius: 1.5).fill(line).frame(width: 24, height: 2.5)
                        }.padding(4)
                    }
                    .frame(maxHeight: .infinity)
            }
            .padding(.vertical, 2)
        }
        .padding(4)
        .background(bg)
    }
}
