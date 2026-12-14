import SwiftUI
import AppKit
#if canImport(LynxCore)
import LynxCore
#endif

struct PluginsPage: View {
    var onboarding = false
    @EnvironmentObject private var store: AppStore
    @ViewState<Bool> private var futuExpanded = true
    @ViewState<Bool> private var showingInstallDetails = false
    @ViewState<Bool> private var installLogExpanded = false
    @ViewState<Int> private var portFocusTrigger = 0

    enum OpenDVisualState: Equatable {
        case installing, disabled, notInstalled, misinstalledCLI, ready, waitingLogin, fault
    }

    static func visualState(for store: AppStore) -> OpenDVisualState {
        if store.installingOpenD { return .installing }
        if !store.futuPluginEnabled { return .disabled }
        guard let installed = store.openDInstallation else { return .notInstalled }
        if installed.isCLI { return .misinstalledCLI }
        if store.connectionFault != nil { return .fault }
        if store.isOpenDConnected { return .ready }
        return .waitingLogin
    }

    static func onboardingHint(for store: AppStore) -> String {
        switch visualState(for: store) {
        case .ready:
            return "已连接本机行情服务，可以继续选择监控标的。"
        case .misinstalledCLI:
            if store.openDInstallation?.needsFutuGUIReinstall == true {
                return "检测到已安装的 OpenD 为命令行版，缺少图形界面和本地配置，请重新安装图形版。"
            }
            return "检测到当前选择的 OpenD 为 moomoo 命令行版，请改选 moomoo 图形版或前往官网下载。"
        case .fault:
            return "本机 OpenD 尚未就绪，请根据下方诊断检查运行状态或监听端口。"
        default:
            if store.openDWaitPhase == .starting {
                return "OpenD 正在启动，端口就绪后将自动连接。"
            }
            return "打开 OpenD 并登录富途账号，确认已开启本机端口。"
        }
    }

    static func portStatus(for store: AppStore, onboarding: Bool) -> (text: String, color: Color) {
        if !store.futuPluginEnabled { return ("插件已停用", .secondary) }
        if store.isOpenDConnected {
            return (onboarding ? "行情已连接" : "已连接", Theme.success)
        }
        let state = visualState(for: store)
        if state == .misinstalledCLI {
            let label = store.openDInstallation?.needsFutuGUIReinstall == true ? "需重装图形版" : "需改选图形版"
            return (label, Theme.error)
        }
        if store.openDWaitPhase == .starting {
            return ("启动中", Theme.accent)
        }
        if onboarding {
            if store.connectionFault != nil { return ("连接失败", Theme.error) }
            return ("尚未连接", .secondary)
        }
        switch state {
        case .disabled: return ("插件已停用", .secondary)
        case .notInstalled: return ("待安装", .secondary)
        case .installing: return ("等待安装完成", Theme.accent)
        case .ready: return ("已连接", Theme.success)
        case .fault: return ("连接异常", Theme.error)
        case .waitingLogin: return ("未连接", Theme.warning)
        case .misinstalledCLI: return ("需重装图形版", Theme.error)
        }
    }

    private var openDState: OpenDVisualState {
        Self.visualState(for: store)
    }

    var body: some View {
        Group {
        if onboarding { onboardingContent } else {
        VStack(alignment: .leading, spacing: Theme.sectionTitleGap) {
            SectionTitle(text: "券商数据源")

            Card {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("富途 / moomoo")
                            .font(Theme.Typography.cardHeroTitle)
                            .foregroundStyle(Theme.ink)
                        Text("美股、港股行情与期权链")
                            .font(Theme.Typography.secondary())
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 16)

                    if openDState == .misinstalledCLI, !futuExpanded {
                        let label = store.openDInstallation?.needsFutuGUIReinstall == true ? "需重装图形版" : "需改选图形版"
                        LynxStatusBadge(text: label, color: Theme.error)
                            .help(store.openDStatusDisplay.text)
                    } else if let fault = store.connectionFault, !futuExpanded {
                        LynxStatusBadge(text: "连接异常", color: Theme.error)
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
                    .tint(Theme.accentProminent)

                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            futuExpanded.toggle()
                            if !futuExpanded, store.isEditingPort { store.cancelPortEditing() }
                        }
                    } label: {
                        Image(systemName: futuExpanded ? "chevron.down" : "chevron.right")
                            .font(Theme.Typography.micro(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 28, alignment: .center)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(HoverTextButtonStyle(horizontalPadding: 0, verticalPadding: 0))
                    .help("\(futuExpanded ? "收起" : "展开")富途 / moomoo 配置")
                    .accessibilityLabel("\(futuExpanded ? "收起" : "展开")富途 / moomoo 配置")
                    .accessibilityValue(futuExpanded ? "已展开" : "已收起")
                }
                .padding(.horizontal, Theme.inset)
                .padding(.vertical, 16)

                if futuExpanded {
                    RowDivider()
                    VStack(alignment: .leading, spacing: 0) {
                        openDInstallSection
                            .padding(.horizontal, Theme.inset)
                            .padding(.vertical, Theme.inset)
                        RowDivider().padding(.horizontal, Theme.inset)
                        openDPortSection
                            .padding(.horizontal, Theme.inset)
                            .padding(.vertical, Theme.inset)
                        RowDivider().padding(.horizontal, Theme.inset)
                        openDCoverageSection
                            .padding(.horizontal, Theme.inset)
                            .padding(.vertical, Theme.inset)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        Rectangle().fill(Theme.subtle)
                    }
                }
            }
        }
        }
        }
        .onAppear {
            guard !onboarding else { return }
            store.refreshOpenDInstallation()
            if store.openDLatestRelease == nil && (store.openDInstallation == nil || store.openDInstallation?.product == .futu) {
                store.checkLatestOpenDRelease()
            }
            if store.checkAccountCoverage && store.coverageAccounts.isEmpty { store.checkCoverageAccounts() }
        }
        .onDisappear {
            if store.isEditingPort { store.cancelPortEditing() }
        }
    }

    private var onboardingContent: some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                connectionDiagram.padding(.top, 30).padding(.bottom, 26)
                if store.preview {
                    Label("离线预览 · 不连接或修改本机 OpenD", systemImage: "eye")
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 28)
                } else {
                    openDInstallSection.padding(.bottom, 24)
                    if store.futuPluginEnabled {
                        RowDivider()
                        openDPortSection.padding(.vertical, 18)
                    }
                }
            }.padding(.horizontal, 28)
        }
    }

    private var connectionDiagram: some View {
        let ready = !store.preview && store.isOpenDConnected && store.futuPluginEnabled
        let tile = RoundedRectangle(cornerRadius: 17, style: .continuous)
        return HStack(spacing: 12) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(Theme.accent)
                .frame(width: 60, height: 60).background(Theme.selection, in: tile)
            HStack(spacing: 8) {
                connectionLine(ready: ready)
                Image(systemName: ready ? "checkmark" : "lock")
                    .font(Theme.Typography.title(.medium))
                    .foregroundStyle(ready ? Theme.success : .secondary)
                connectionLine(ready: ready)
            }.frame(width: 160)
            LynxMark().frame(width: 32, height: 32)
                .frame(width: 60, height: 60).background(Theme.canvas, in: tile)
                .overlay(tile.strokeBorder(Theme.border))
        }
        .frame(maxWidth: .infinity).accessibilityHidden(true)
    }

    private func connectionLine(ready: Bool) -> some View {
        Path { line in
            line.move(to: .zero)
            line.addLine(to: CGPoint(x: 64, y: 0))
        }
        .stroke(ready ? Theme.success.opacity(0.65) : Theme.ink.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: ready ? [] : [3, 2]))
        .frame(width: 64, height: 1)
    }

    private var openDInstallSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(onboarding && openDState == .disabled ? "富途 / moomoo 插件已停用" : "富途 OpenD")
                    .font(onboarding ? Theme.Typography.cardHeroTitle : Theme.Typography.title())
                Spacer()
                if onboarding, let installed = store.openDInstallation, !installed.isCLI, store.futuPluginEnabled, !store.installingOpenD {
                    Button { showingInstallDetails.toggle() } label: {
                        HStack(spacing: 5) {
                            statusBadge(installed.version.map { "已安装 · v\($0)" } ?? "已安装", color: Theme.onboardingSecondary)
                            Image(systemName: "chevron.down").font(Theme.Typography.disclosureChevron)
                        }
                    }
                    .buttonStyle(HoverTextButtonStyle())
                    .help("查看 OpenD 版本与位置")
                    .popover(isPresented: $showingInstallDetails) {
                        VStack(alignment: .leading, spacing: 12) {
                            installedOpenDVersion(installed)
                            Text(installed.path).font(Theme.Typography.mono()).textSelection(.enabled)
                        }.frame(width: 360, alignment: .leading).padding(16)
                    }
                } else if !onboarding || openDState != .disabled {
                    openDStatusPill
                }
            }

            switch openDState {
            case .notInstalled:
                Text(onboarding ? "从富途官方下载安装，或选择本机已有的应用。" : "未在「应用程序」中检测到官方 Futu OpenD。可直接从富途官方下载安装，或指定本机已有位置。")
                    .font(onboarding ? Theme.Typography.body() : Theme.Typography.secondary())
                    .foregroundStyle(onboarding ? Theme.onboardingSecondary : .secondary)
                HStack(spacing: 10) {
                    let versionSuffix = onboarding ? "" : store.openDLatestRelease.map { " (\($0.version))" } ?? ""
                    Button("下载并安装 OpenD\(versionSuffix)") { store.startOpenDInstall() }
                        .buttonStyle(.lynxPrimary)
                        .controlSize(.regular)
                        .disabled(store.preview || !store.futuPluginEnabled)
                    Button("选择已有位置…") { pickExistingOpenDApp() }
                        .buttonStyle(.lynxSecondary)
                        .controlSize(.regular)
                        .disabled(store.preview)
                    Button("moomoo 官方下载页 ↗") {
                        NSWorkspace.shared.open(OpenDReleaseInfo.moomooDownloadPageURL)
                    }
                    .buttonStyle(HoverTextButtonStyle())
                    .font(Theme.Typography.secondary())
                    .foregroundStyle(Theme.accent)
                    .padding(.leading, 2)
                    .disabled(store.preview)
                }
                .padding(.top, onboarding ? 6 : 0)
                if let err = store.openDInstallError {
                    Text(err).font(Theme.Typography.secondary()).foregroundStyle(Theme.error).textSelection(.enabled)
                }
                if !store.openDInstallLogs.isEmpty {
                    installLogDisclosure
                }

            case .disabled:
                if onboarding {
                    Text("启用插件后即可连接本机 OpenD，也可以稍后在「数据源」中设置。")
                        .font(Theme.Typography.body()).foregroundStyle(.secondary)
                    Button("启用插件") { store.setFutuPluginEnabled(true) }
                        .buttonStyle(.lynxPrimary)
                } else {
                    Text("富途 / moomoo 插件已停用。开启上方开关后可检测本机 OpenD、连接行情与刷新期权链。")
                        .font(Theme.Typography.secondary()).foregroundStyle(.secondary)
                }
                if !store.openDInstallLogs.isEmpty {
                    installLogDisclosure
                }

            case .installing:
                if onboarding {
                    Text("离开这一步后，安装仍会继续。").font(Theme.Typography.body()).foregroundStyle(.secondary)
                }
                installingProgressView

            case .misinstalledCLI:
                if let installed = store.openDInstallation {
                    let execLabel = installed.executableName ?? "CLI"
                    let versionLabel = installed.version.map { "v\($0)" } ?? "未知版本"
                    let summary = installed.needsFutuGUIReinstall
                        ? "检测到当前 OpenD 为命令行版（\(execLabel)，\(versionLabel)），缺少图形界面和本地配置，无法直接打开登录。"
                        : "检测到当前选择的 OpenD 为 moomoo 命令行版（\(execLabel)，\(versionLabel)），不支持直接打开登录。请改选 moomoo 图形版或前往官网下载。"
                    Text(summary)
                        .font(onboarding ? Theme.Typography.body() : Theme.Typography.secondary())
                        .foregroundStyle(Theme.error)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(installed.path)
                        .font(Theme.Typography.mono(12))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    HStack(spacing: 10) {
                        if installed.needsFutuGUIReinstall {
                            let versionSuffix = store.openDLatestRelease.map { " (\($0.version))" } ?? ""
                            Button("重新安装图形版 OpenD\(versionSuffix)") { store.startOpenDInstall() }
                                .buttonStyle(.lynxPrimary)
                                .controlSize(.regular)
                                .disabled(!store.canStartFutuOpenDInstall)
                            Button("选择已有位置…") { pickExistingOpenDApp() }
                                .buttonStyle(.lynxSecondary)
                                .controlSize(.regular)
                                .disabled(store.preview)
                        } else {
                            Button("更改位置…") { pickExistingOpenDApp() }
                                .buttonStyle(.lynxPrimary)
                                .controlSize(.regular)
                                .disabled(store.preview)
                            Button("moomoo 官方下载页 ↗") {
                                NSWorkspace.shared.open(OpenDReleaseInfo.moomooDownloadPageURL)
                            }
                            .buttonStyle(HoverTextButtonStyle())
                            .font(Theme.Typography.secondary())
                            .foregroundStyle(Theme.accent)
                            .disabled(store.preview)
                        }
                    }
                    .padding(.top, onboarding ? 6 : 2)
                    if let err = store.openDInstallError {
                        Text(err).font(Theme.Typography.secondary()).foregroundStyle(Theme.error).textSelection(.enabled)
                    }
                    if !store.openDInstallLogs.isEmpty {
                        installLogDisclosure
                    }
                }

            case .waitingLogin, .ready, .fault:
                if let installed = store.openDInstallation {
                    if onboarding {
                        Text(onboardingConnectionHint)
                            .font(Theme.Typography.body()).foregroundStyle(Theme.onboardingSecondary)
                        HStack(spacing: 10) {
                            Button("打开 OpenD") { store.launchOpenDApp() }
                                .buttonStyle(openDState == .ready ? .lynxSecondary : .lynxPrimary)
                            Button("更改位置…") { pickExistingOpenDApp() }
                                .buttonStyle(HoverTextButtonStyle()).foregroundStyle(Theme.accent)
                                .help(installed.path)
                        }.padding(.top, 6)
                    } else {
                        installedOpenDVersion(installed)
                        installedOpenDLocation(installed)
                    }
                    if let err = store.openDInstallError {
                        Text(err).font(Theme.Typography.secondary()).foregroundStyle(Theme.error).textSelection(.enabled)
                    }
                    if !store.openDInstallLogs.isEmpty {
                        installLogDisclosure
                    }
                }
            }
        }
    }

    private var onboardingConnectionHint: String {
        Self.onboardingHint(for: store)
    }

    private func installedOpenDVersion(_ installed: OpenDInstallation) -> some View {
        HStack(spacing: 12) {
            Text("版本").font(Theme.Typography.body()).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
            Text(installed.version ?? "未知")
                .font(Theme.Typography.body())
                .monospacedDigit()
            if installed.isCLI {
                Text(installed.needsFutuGUIReinstall ? "命令行版（需重装图形版）" : "命令行版（需改选图形版）")
                    .font(Theme.Typography.secondary())
                    .foregroundStyle(Theme.error)
            } else if installed.supportsFutuOfficialUpdate {
                if store.checkingOpenDRelease {
                    ProgressView().controlSize(.small)
                } else {
                    Button { store.checkLatestOpenDRelease() } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(Theme.Typography.secondary())
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(HoverTextButtonStyle(horizontalPadding: 0, verticalPadding: 0))
                    .disabled(store.preview || !store.futuPluginEnabled)
                    .help("重新检测本地安装并检查官方最新版本")
                    .accessibilityLabel("检查 OpenD 最新版本")
                }
                if store.openDUpdateAvailable, let latest = store.openDLatestRelease {
                    Button("更新到 \(latest.version)") {
                        store.startOpenDInstall()
                    }
                    .buttonStyle(.lynxSecondary)
                    .controlSize(.regular)
                    .disabled(!store.canStartFutuOpenDInstall)
                } else if store.openDLatestRelease != nil {
                    Text("已是最新").font(Theme.Typography.secondary()).foregroundStyle(.secondary)
                } else if let releaseErr = store.openDReleaseError {
                    Text(releaseErr)
                        .font(Theme.Typography.micro())
                        .foregroundStyle(Theme.warning)
                        .lineLimit(1)
                        .help(releaseErr)
                }
            } else {
                Button { store.refreshOpenDInstallation() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(Theme.Typography.secondary())
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HoverTextButtonStyle(horizontalPadding: 0, verticalPadding: 0))
                .disabled(store.preview)
                .help("重新检测本地 OpenD 版本")
                .accessibilityLabel("重新检测本地 OpenD 版本")
                if installed.product == .moomoo {
                    Button("moomoo 官方下载页 ↗") {
                        NSWorkspace.shared.open(OpenDReleaseInfo.moomooDownloadPageURL)
                    }
                    .buttonStyle(HoverTextButtonStyle())
                    .font(Theme.Typography.secondary())
                    .foregroundStyle(Theme.accent)
                    .disabled(store.preview)
                }
            }
            Spacer()
        }
    }

    @ViewBuilder private func installedOpenDLocation(_ installed: OpenDInstallation) -> some View {
        HStack(spacing: 12) {
            Text("位置").font(Theme.Typography.body()).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
            Text(installed.path)
                .font(Theme.Typography.mono(12))
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
            if openDState != .waitingLogin {
                Button("打开 OpenD") { store.launchOpenDApp() }
                    .buttonStyle(HoverTextButtonStyle())
                    .font(Theme.Typography.secondary(.medium))
                    .foregroundStyle(Theme.accent)
                    .disabled(store.preview || !store.futuPluginEnabled)
            }
            Button("更改位置…") { pickExistingOpenDApp() }
                .buttonStyle(HoverTextButtonStyle())
                .font(Theme.Typography.secondary())
                .foregroundStyle(.secondary)
                .disabled(store.preview)
            Spacer()
        }
        if openDState == .waitingLogin {
            RowDivider().padding(.top, 2)
            HStack(spacing: 12) {
                Text("安装已完成，请打开官方 OpenD 登录富途账号并开启 \(String(store.configuration.port)) 端口。")
                    .font(Theme.Typography.secondary())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Button("打开 Futu OpenD") { store.launchOpenDApp() }
                    .buttonStyle(.lynxPrimary)
                    .controlSize(.regular)
                    .disabled(store.preview || !store.futuPluginEnabled)
            }
            .padding(.top, 4)
        }
    }

    private var installingProgressView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                let p = store.openDInstallProgress
                Text("第 \(p?.step ?? 1)/\(p?.totalSteps ?? 4) 步 · \(p?.title ?? "准备安装…")")
                    .font(Theme.Typography.body(.medium))
                Spacer()
                Button("取消") { store.cancelOpenDInstall() }
                    .buttonStyle(HoverTextButtonStyle())
                    .font(Theme.Typography.secondary())
                    .foregroundStyle(Theme.accent)
            }
            HStack {
                Text(store.openDInstallProgress?.detail ?? "")
                    .font(Theme.Typography.mono(11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 12)
                if let started = store.openDInstallStartedAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let secs = max(0, Int(context.date.timeIntervalSince(started)))
                        Text(String(format: "已用 %d:%02d", secs / 60, secs % 60))
                            .font(Theme.Typography.mono(11))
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
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) { installLogExpanded.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: installLogExpanded ? "chevron.down" : "chevron.right")
                            .font(Theme.Typography.disclosureChevron)
                        Text("安装日志（\(store.openDInstallLogs.count) 行）")
                            .font(Theme.Typography.secondary())
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(HoverTextButtonStyle())
                if !installLogExpanded, let lastLine = store.openDInstallLogs.last {
                    Text(lastLine)
                        .font(Theme.Typography.mono(11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(lastLine)
                }
            }
            if installLogExpanded {
                ScrollView {
                    Text(store.openDInstallLogs.joined(separator: "\n"))
                        .font(Theme.Typography.mono(11))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(.vertical, 8)
                }
                .frame(maxHeight: 150)
                .overlay(alignment: .top) { Divider() }
            }
        }
    }

    @ViewBuilder
    private var openDStatusPill: some View {
        switch openDState {
        case .ready:
            statusBadge("可以使用", color: Theme.success)
        case .installing:
            statusBadge("正在安装", color: Theme.accent)
        case .disabled:
            statusBadge("已停用", color: .secondary)
        case .misinstalledCLI:
            let label = store.openDInstallation?.needsFutuGUIReinstall == true ? "需重装图形版" : "需改选图形版"
            statusBadge(label, color: Theme.error)
        case .waitingLogin:
            statusBadge("待启动登录", color: Theme.warning)
        case .fault:
            statusBadge("连接异常", color: Theme.error)
        case .notInstalled:
            statusBadge("未安装", color: .secondary)
        }
    }

    @ViewBuilder private func statusBadge(_ label: String, color: Color) -> some View {
        if onboarding {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(label).font(Theme.Typography.secondary(.medium)).foregroundStyle(color)
            }
        } else {
            LynxStatusBadge(text: label, color: color)
        }
    }

    private var openDPortSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if onboarding {
                HStack(spacing: 12) {
                    if !store.isEditingPort { Text("本机端口").font(Theme.Typography.title(.medium)) }
                    portEditor
                    Spacer()
                    connectionStatus
                }.frame(minHeight: 32)
            } else {
                HStack(spacing: 8) {
                    Text("本机 OpenD 端口").font(Theme.Typography.title())
                    Spacer()
                    connectionStatus
                }
                HStack(spacing: 12) {
                    portEditor
                    Spacer()
                }
            }
            if store.isEditingPort && !store.validPort {
                Text("端口必须为 1–65535。").font(Theme.Typography.secondary()).foregroundStyle(Theme.warning)
            }
            if let fault = store.connectionFault {
                Text(fault).font(Theme.Typography.secondary()).foregroundStyle(Theme.error).textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private var connectionStatus: some View {
        if store.checking {
            ProgressView().controlSize(.small)
            Text("检查中…")
                .font(Theme.Typography.secondary(.medium))
                .foregroundStyle(.secondary)
            Button("取消") { store.cancelCheck() }
                .buttonStyle(HoverTextButtonStyle())
                .font(Theme.Typography.secondary())
                .foregroundStyle(Theme.accent)
        } else {
            statusBadge(portSectionStatusText, color: portSectionStatusColor)
            let canCheck = store.canCheckOpenDConnection
            Button { store.checkConnection() } label: {
                Image(systemName: "arrow.clockwise")
                    .font(Theme.Typography.secondary())
                    .foregroundStyle(canCheck ? .secondary : .tertiary)
            }
            .buttonStyle(HoverTextButtonStyle(horizontalPadding: 4, verticalPadding: 4))
            .disabled(!canCheck)
            .help("刷新连接状态")
            .accessibilityLabel("刷新 OpenD 连接状态")
        }
    }

    @ViewBuilder private var portEditor: some View {
        let portEditable = store.isEditingPort && store.futuPluginEnabled && !store.checking && !store.refreshing
        if store.isEditingPort {
            TahoeInputContainer(
                highlighted: portEditable && store.validPort,
                disabled: !portEditable,
                borderColor: portEditable && !store.validPort ? Theme.warning : nil,
                height: 32
            ) {
                Text("127.0.0.1 :")
                    .font(Theme.Typography.mono(12))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                RoundedInput(
                    placeholder: "11111",
                    text: $store.portText,
                    label: "OpenD 端口",
                    enabled: portEditable,
                    alignment: .left,
                    borderless: true,
                    focusTrigger: portFocusTrigger,
                    onSubmit: {
                        if store.validPort { store.commitPortEditing() }
                    },
                    onCancel: {
                        store.cancelPortEditing()
                    }
                )
                .frame(height: 20)
            }
            .frame(width: 224)
            Button("保存") { store.commitPortEditing() }
                .buttonStyle(.lynxPrimary)
                .controlSize(.regular)
                .disabled(!store.futuPluginEnabled || !store.validPort || store.checking || store.refreshing)
            Button("取消") { store.cancelPortEditing() }
                .buttonStyle(.lynxSecondary)
                .controlSize(.regular)
        } else {
            Text(onboarding ? store.portText : "127.0.0.1 : \(store.portText)")
                .font(Theme.Typography.mono(13))
                .monospacedDigit()
                .foregroundStyle(store.futuPluginEnabled ? Theme.ink : .secondary)
                .textSelection(.enabled)
            let edit = Button("编辑") {
                store.beginPortEditing()
                if store.isEditingPort { portFocusTrigger += 1 }
            }
            .disabled(!store.futuPluginEnabled || store.checking || store.refreshing)
            if onboarding {
                edit.buttonStyle(HoverTextButtonStyle()).foregroundStyle(Theme.accent)
            } else {
                edit.buttonStyle(.lynxSecondary).controlSize(.regular)
            }
        }
    }

    private var portSectionStatusText: String {
        Self.portStatus(for: store, onboarding: onboarding).text
    }

    private var portSectionStatusColor: Color {
        Self.portStatus(for: store, onboarding: onboarding).color
    }

    private var openDCoverageSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("资金与持仓覆盖校验").font(Theme.Typography.title())
                    Text("只读查询实盘资金与持仓，筛除无法覆盖 1 手 CSP / CC 的合约，不请求交易密码或下单。")
                        .font(Theme.Typography.secondary())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 20)
                Toggle(
                    "校验资金与持仓覆盖 CSP / CC",
                    isOn: Binding(
                        get: { store.checkAccountCoverage },
                        set: { store.setCheckAccountCoverage($0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Theme.accentProminent)
                .disabled(!store.futuPluginEnabled || store.preview)
            }

            if store.checkAccountCoverage {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Text("实盘账户")
                            .font(Theme.Typography.body())
                            .foregroundStyle(.secondary)
                        if store.checkingCoverageAccounts {
                            ProgressView().controlSize(.small)
                            Text("正在读取实盘账户…").font(Theme.Typography.secondary()).foregroundStyle(.secondary)
                        } else if store.coverageAccounts.count == 1, let only = store.coverageAccounts.first {
                            Text(only.maskedLabel)
                                .font(Theme.Typography.body(.medium))
                                .monospacedDigit()
                                .foregroundStyle(Theme.ink)
                        } else if store.coverageAccounts.count > 1 {
                            LynxDropdown(
                                title: "实盘账户",
                                selection: Binding(
                                    get: { store.coverageAccountID ?? "" },
                                    set: { store.setCoverageAccountID($0.isEmpty ? nil : $0) }
                                ),
                                options: [LynxDropdownOption(value: "", label: "请选择实盘账户")]
                                    + store.coverageAccounts.map { LynxDropdownOption(value: $0.id, label: $0.maskedLabel) },
                                placeholderValue: "",
                                maxWidth: 380
                            )
                        } else {
                            Text(store.isOpenDConnected ? "未检测到支持港/美股的实盘账户" : "请先启动并登录 OpenD")
                                .font(Theme.Typography.secondary())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("检查账户") { store.checkCoverageAccounts() }
                            .buttonStyle(.lynxSecondary)
                            .controlSize(.regular)
                            .disabled(!store.futuPluginEnabled || store.checkingCoverageAccounts || store.preview)
                    }

                    if let err = store.coverageAccountError {
                        Text(err)
                            .font(Theme.Typography.secondary())
                            .foregroundStyle(Theme.error)
                            .textSelection(.enabled)
                    }
                }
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
    private let capabilities: [(String, String)] = [
        ("读取推荐", "与页面共用结果、前三和展开合约"),
        ("解释结果", "排序、筛选原因、数据时间与有效参数"),
        ("管理关注股票", "增删标的，名称在内部解析"),
        ("修改策略参数", "独立开关 CSP / CC、修改或恢复参数"),
        ("配置 App", "连接、数据源、外观、刷新、通知与登录启动"),
        ("查看状态与刷新", "共用 App 单轮任务，不重复取数")
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.sectionTitleGap) {
            if store.isProbingDayuFilings { Text("正在检测插件状态…").foregroundStyle(.secondary) }
            if !store.dayuSkillSyncErrors.isEmpty { DayuSkillSyncWarning() }
            SectionTitle(text: "智能体技能")
            Card {
                ForEach(Array(AgentSkill.allCases.reversed().enumerated()), id: \.element.rawValue) { index, agent in
                    let status = statuses[agent]
                    let installed = status?.installed == true
                    if index > 0 { RowDivider().padding(.horizontal, Theme.inset) }
                    HStack(alignment: .center, spacing: 20) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(agent.rawValue)
                                    .font(Theme.Typography.cardHeroTitle)
                                    .foregroundStyle(Theme.ink)
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(statusDotColor(for: status?.state))
                                        .frame(width: 6, height: 6)
                                    Text(status?.installation ?? "正在检查技能…")
                                        .font(Theme.Typography.secondary(.medium))
                                        .foregroundStyle(statusTextColor(for: status?.state))
                                }
                            }
                            Text(status?.client ?? "正在检查客户端…")
                                .font(Theme.Typography.secondary())
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 16)
                        HStack(spacing: 8) {
                            if installed {
                                DestructiveIconButton(
                                    symbol: "trash",
                                    help: "卸载 \(agent.rawValue) 的 Lynx 技能",
                                    accessibilityLabel: "卸载 \(agent.rawValue) 的 Lynx 技能"
                                ) {
                                    uninstallSkill(for: agent)
                                }
                                .disabled(store.preview || store.isProbingDayuFilings || status == nil)
                            }
                            skillActionButton(for: agent, status: status)
                        }
                    }
                    .padding(.horizontal, Theme.inset)
                    .padding(.vertical, 18)
                }
                if let feedback = store.skillFeedback {
                    Divider()
                    HStack(spacing: 8) {
                        Image(systemName: feedbackSymbol(for: feedback.tone))
                            .font(Theme.Typography.secondary(.medium))
                            .foregroundStyle(feedbackColor(for: feedback.tone))
                        Text(feedback.message)
                            .font(Theme.Typography.secondary())
                            .foregroundStyle(feedback.tone == .error ? Theme.error : .secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, Theme.inset)
                    .padding(.vertical, 12)
                    .background(Rectangle().fill(Theme.subtle))
                }
            }
        }
        .onAppear { reloadStatuses() }
        .onChange(of: store.effectiveDayuSkillContext) { _, _ in reloadStatuses() }
        .onChange(of: store.isProbingDayuFilings) { _, _ in reloadStatuses() }
        .onChange(of: store.dayuSkillSyncErrors) { _, _ in reloadStatuses() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reloadStatuses() }

        VStack(alignment: .leading, spacing: Theme.sectionTitleGap) {
            SectionTitle(text: "可用能力")
            Card {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 24), GridItem(.flexible(), spacing: 24), GridItem(.flexible(), spacing: 24)], alignment: .leading, spacing: 18) {
                    ForEach(capabilities + (store.effectiveDayuSkillContext == nil ? [] : [("查询财报数据（Dayu 插件）", "本地优先读取与检索美/港/A股财报")]), id: \.0) { name, detail in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(name).font(Theme.Typography.body(.semibold)).foregroundStyle(Theme.ink)
                            Text(detail).font(Theme.Typography.secondary()).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(Theme.inset)
            }
        }

        VStack(alignment: .leading, spacing: Theme.sectionTitleGap) {
            SectionTitle(text: "开始使用")
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    Text("安装 Lynx 技能后，可在 Agent 中用自然语言操作本地 App。").font(Theme.Typography.secondary()).foregroundStyle(.secondary)
                    examplePromptRow("“看看美股 CSP 的前三推荐，解释它们为什么排在前面。”")
                    RowDivider()
                    examplePromptRow("“把刷新间隔改成 30 分钟。”")
                    if store.effectiveDayuSkillContext != nil { examplePromptRow("“结合本地最新财报，解释 AAPL 期权候选的业务风险。”") }
                    RowDivider()
                    Text("Agent 通过本机入口操作正在运行的 App。默认不读取真实账户、持仓或交易，不修改费用；开启「资金与持仓覆盖校验」后仅进行只读查询。系统通知权限仍由你在 macOS 中批准。")
                        .font(Theme.Typography.secondary()).foregroundStyle(.secondary)
                }
                .lineSpacing(3)
                .padding(Theme.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func skillActionButton(for agent: AgentSkill, status: AgentSkill.Status?) -> some View {
        switch status?.state {
        case .upToDate:
            Button("检查更新") { checkSkillUpdate(for: agent) }
                .buttonStyle(.lynxSecondary)
                .controlSize(.regular)
                .disabled(store.preview || store.isProbingDayuFilings)
        case .needsUpdate:
            Button("更新技能") { installOrUpdateSkill(for: agent) }
                .buttonStyle(.lynxPrimary)
                .controlSize(.regular)
                .disabled(store.preview || store.isProbingDayuFilings)
        case .notInstalled, .unmanagedConflict, nil:
            Button("安装 Lynx 技能") { installOrUpdateSkill(for: agent) }
                .buttonStyle(.lynxSecondary)
                .controlSize(.regular)
                .disabled(store.preview || store.isProbingDayuFilings || status == nil)
        }
    }

    private func installOrUpdateSkill(for agent: AgentSkill) {
        do {
            let executable = store.dayuSkillExecutable
            let outcome = try agent.install(executable: executable, targetFolder: agent.folder(in: store.dayuSkillHome), dayuFilings: store.effectiveDayuSkillContext)
            store.dayuSkillSyncErrors.removeValue(forKey: agent)
            switch outcome {
            case .installed:
                store.skillFeedback = SkillFeedback(
                    message: "已安装 \(agent.rawValue) 技能；重开 Agent 会话后可发现，请保持 App 运行。",
                    tone: .success
                )
                store.showToast("已安装 \(agent.rawValue) 的 Lynx 技能")
            case .updated:
                store.skillFeedback = SkillFeedback(
                    message: "已更新 \(agent.rawValue) 技能；重开 Agent 会话后生效，请保持 App 运行。",
                    tone: .success
                )
                store.showToast("已更新 \(agent.rawValue) 的 Lynx 技能")
            case .alreadyUpToDate:
                let checkedAt = Date().formatted(date: .omitted, time: .shortened)
                store.skillFeedback = SkillFeedback(
                    message: "\(agent.rawValue) 技能已是最新（\(checkedAt) 检查），无需更新。",
                    tone: .success
                )
                store.showToast("\(agent.rawValue) 技能已是最新，无需更新")
            }
        } catch {
            store.skillFeedback = SkillFeedback(message: error.localizedDescription, tone: .error)
            store.showToast(error.localizedDescription, tone: .error)
        }
        reloadStatuses()
    }

    private func checkSkillUpdate(for agent: AgentSkill) {
        reloadStatuses()
        let checkedAt = Date().formatted(date: .omitted, time: .shortened)
        switch statuses[agent]?.state {
        case .upToDate:
            store.skillFeedback = SkillFeedback(
                message: "\(agent.rawValue) 技能已是最新（\(checkedAt) 检查），无需更新。",
                tone: .success
            )
            store.showToast("\(agent.rawValue) 技能已是最新，无需更新")
        case .needsUpdate(let reason):
            store.skillFeedback = SkillFeedback(
                message: "检测到 \(agent.rawValue) 技能有可用更新（\(reason.summary)），请点击「更新技能」。",
                tone: .warning
            )
            store.showToast("发现 \(agent.rawValue) 技能有可用更新", tone: .warning)
        case .notInstalled:
            store.skillFeedback = SkillFeedback(
                message: "未找到 \(agent.rawValue) 的 Lynx 技能文件，请重新安装。",
                tone: .warning
            )
            store.showToast("\(agent.rawValue) 技能已缺失，请重新安装", tone: .warning)
        case .unmanagedConflict:
            store.skillFeedback = SkillFeedback(
                message: "\(agent.rawValue) 同名技能目录已被非 Lynx 文件占用，未覆盖。",
                tone: .warning
            )
            store.showToast("\(agent.rawValue) 同名目录已被占用", tone: .warning)
        case nil:
            break
        }
    }

    private func uninstallSkill(for agent: AgentSkill) {
        do {
            try store.uninstallManagedAgentSkill(agent)
            store.skillFeedback = SkillFeedback(
                message: "已卸载 \(agent.rawValue) 的 Lynx 技能。",
                tone: .success
            )
            store.showToast("已卸载 \(agent.rawValue) 的 Lynx 技能")
        } catch {
            store.skillFeedback = SkillFeedback(message: error.localizedDescription, tone: .error)
            store.showToast(error.localizedDescription, tone: .error)
        }
        reloadStatuses()
    }

    private func statusDotColor(for state: AgentSkill.InstallationState?) -> Color {
        switch state {
        case .upToDate: return Theme.success
        case .needsUpdate, .unmanagedConflict: return Theme.warning
        case .notInstalled, nil: return Color.secondary.opacity(0.5)
        }
    }

    private func statusTextColor(for state: AgentSkill.InstallationState?) -> Color {
        switch state {
        case .upToDate: return Theme.success
        case .needsUpdate, .unmanagedConflict: return Theme.warning
        case .notInstalled, nil: return .secondary
        }
    }

    private func feedbackSymbol(for tone: FeedbackTone) -> String {
        switch tone {
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.circle.fill"
        }
    }

    private func feedbackColor(for tone: FeedbackTone) -> Color {
        switch tone {
        case .success: return Theme.success
        case .warning: return Theme.warning
        case .error: return Theme.error
        }
    }

    private func examplePromptRow(_ text: String) -> some View {
        let plainPrompt = text.trimmingCharacters(in: CharacterSet(charactersIn: "“”\""))
        return HStack(spacing: 12) {
            Text(text)
                .font(Theme.Typography.body())
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(plainPrompt, forType: .string)
                store.showToast("已复制提问示例")
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(Theme.Typography.secondary())
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(HoverTextButtonStyle(horizontalPadding: 6, verticalPadding: 4))
            .help("复制提问示例")
            .accessibilityLabel("复制提问示例：\(plainPrompt)")
        }
    }
    private func reloadStatuses() {
        statuses = Dictionary(uniqueKeysWithValues: AgentSkill.allCases.map { ($0, $0.status(targetFolder: $0.folder(in: store.dayuSkillHome), executablePath: store.dayuSkillExecutable.path, dayuFilings: store.effectiveDayuSkillContext)) })
    }
}

struct DestructiveIconButton: View {
    let symbol: String
    let help: String
    let accessibilityLabel: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @ViewState<Bool> private var hovered = false

    var body: some View {
        Button(role: .destructive, action: action) {
            Image(systemName: symbol)
                .font(Theme.Typography.body())
                .foregroundStyle(hovered && isEnabled ? Theme.error : .secondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovered && isEnabled ? Theme.errorBackground : .clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct SettingsPage: View {
    @EnvironmentObject private var store: AppStore
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.sectionTitleGap) {
            SectionTitle(text: "外观")
            Card {
                HStack(alignment: .center, spacing: 20) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("显示模式").font(Theme.Typography.title(.medium))
                        Text("选择浅色、深色或跟随 macOS 系统外观。").font(Theme.Typography.secondary()).foregroundStyle(.secondary)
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

        VStack(alignment: .leading, spacing: Theme.sectionTitleGap) {
            SectionTitle(text: "自动刷新")
            Card {
                settingRow("刷新间隔", detail: "两个市场共用间隔，分别判断开休市。") {
                    LynxDropdown(
                        title: "刷新间隔",
                        selection: store.preference(\.refreshMinutes),
                        options: [
                            LynxDropdownOption(value: 0, label: "关闭"),
                            LynxDropdownOption(value: 10, label: "10 分钟"),
                            LynxDropdownOption(value: 30, label: "30 分钟"),
                            LynxDropdownOption(value: 60, label: "1 小时")
                        ],
                        fixedWidth: 130
                    )
                }
                footer("休市自动跳过；睡眠期间不刷新，唤醒后到期仅补一次。")
            }
        }

        VStack(alignment: .leading, spacing: Theme.sectionTitleGap) {
            SectionTitle(text: "通知")
            Card {
                settingRow("推荐前三变化", detail: "合约、顺序或数量变化时通知；首次成功不通知。") {
                    Toggle("推荐变化通知", isOn: store.preference(\.recommendationNotifications)).labelsHidden().toggleStyle(.switch).tint(Theme.accentProminent)
                }
                RowDivider().padding(.horizontal, Theme.inset)
                settingRow("连接异常", detail: "同一故障只提醒一次，恢复后重新计数。") {
                    Toggle("连接异常通知", isOn: store.preference(\.connectionNotifications)).labelsHidden().toggleStyle(.switch).tint(Theme.accentProminent)
                }
                footer("\(store.notificationStatus)。开启时再申请系统通知权限。")
            }
        }

        VStack(alignment: .leading, spacing: Theme.sectionTitleGap) {
            SectionTitle(text: "启动与窗口")
            Card {
                settingRow("登录时启动 Lynx", detail: "默认关闭，使用 macOS 登录项。") {
                    Toggle("登录时启动", isOn: Binding(get: { store.launchAtLogin }, set: { store.setLogin($0) })).labelsHidden().toggleStyle(.switch).tint(Theme.accentProminent)
                }
                RowDivider().padding(.horizontal, Theme.inset)
                settingRow("新手引导", detail: "重新查看配置与默认标的；保留已有参数。") {
                    Button("重新打开") { store.reopenOnboarding() }
                        .buttonStyle(.lynxSecondary)
                        .controlSize(.regular)
                        .disabled(!store.canSave)
                }
                RowDivider().padding(.horizontal, Theme.inset)
                settingRow("关闭窗口后留在菜单栏") {
                    Toggle("关闭窗口后留在菜单栏", isOn: store.preference(\.keepInMenuBarOnClose))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(Theme.accentProminent)
                        .disabled(!store.canSave)
                }
            }
        }

        VStack(alignment: .leading, spacing: Theme.sectionTitleGap) {
            SectionTitle(text: "数据与费用")
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text("配置与最近结果只保存在本机，不做云同步。行情来自已启用的券商数据源；CNY 费用门槛使用腾讯公开汇率。")
                    Text("当前费用模型依据 Futu HK 的港美期权费率估算；其他 moomoo 地区尚未核验。费用随 App 更新，不提供手工修改。")
                    if let message = store.integrationMessage { Text(message).foregroundStyle(Theme.warning) }
                }
                .font(Theme.Typography.secondary())
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .padding(Theme.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        VStack(alignment: .leading, spacing: Theme.sectionTitleGap) {
            SectionTitle(text: "自动更新")
            Card {
                settingRow("应用版本 · v\(store.currentAppVersion)", detail: updateStatusDetail, detailColor: updateStatusColor) {
                    updateActionControl
                }
                RowDivider().padding(.horizontal, Theme.inset)
                settingRow("空闲时自动安装更新", detail: "更新下载完成后，当这台电脑 10 分钟无操作且没有任务运行时，自动重启应用完成安装。") {
                    HStack(spacing: 10) {
                        if store.preferences.isAutoUpdateCustomized {
                            Text("已自定义")
                                .font(Theme.Typography.micro(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Theme.segmentTrack))
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    store.resetAutoUpdatePreferences()
                                }
                                if store.canSave { store.showToast("已恢复默认更新设置") }
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(Theme.Typography.secondary(.medium))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(HoverTextButtonStyle(horizontalPadding: 5, verticalPadding: 4))
                            .help("恢复默认更新设置")
                            .accessibilityLabel("恢复默认更新设置")
                        }
                        Toggle("空闲时自动安装更新", isOn: Binding(
                            get: { store.preferences.autoInstallUpdatesOnIdle },
                            set: { enabled in
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    store.preference(\.autoInstallUpdatesOnIdle).wrappedValue = enabled
                                }
                                if store.canSave {
                                    store.showToast(enabled ? "已开启空闲时自动安装更新" : "已关闭空闲时自动安装更新")
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(Theme.accentProminent)
                    }
                }
                if store.preferences.autoInstallUpdatesOnIdle {
                    RowDivider().padding(.horizontal, Theme.inset)
                    settingRow("自动更新时段", detail: "按本机时间（\(TimeZone.current.identifier)）计算，仅在时段内且空闲无任务时自动重启更新。") {
                        LynxDropdown(
                            title: "自动更新时段",
                            selection: Binding(
                                get: { store.preferences.autoUpdateWindow },
                                set: { window in
                                    store.preference(\.autoUpdateWindow).wrappedValue = window
                                    if store.canSave { store.showToast("已更新自动更新时段") }
                                }
                            ),
                            options: AutoUpdateWindow.allCases.map { LynxDropdownOption(value: $0, label: $0.title) },
                            fixedWidth: 210
                        )
                    }
                }
                if case let .failed(message) = store.updateState {
                    DisclosureGroup("错误详情") {
                        VStack(alignment: .leading, spacing: 6) {
                            if let until = store.updateSchedule.apiBlockedUntil, until > Date() {
                                Text("GitHub API 限流至 \(until.formatted(.dateTime.month().day().hour().minute()))")
                            }
                            Text(message)
                        }
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                    }
                    .disclosureGroupStyle(HoverDisclosureStyle())
                    .font(Theme.Typography.secondary())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Theme.inset)
                    .padding(.vertical, 12)
                    .background(Theme.subtle)
                }
            }
        }
    }

    private var updateStatusColor: Color {
        guard case .failed = store.updateState else { return .secondary }
        switch store.updateSchedule.issue {
        case .service, .download: return Theme.warning
        case .package, nil: return Theme.error
        }
    }

    private var updateStatusDetail: String {
        if store.preview { return "离线预览模式不联网检查或安装更新。" }
        switch store.updateState {
        case .idle:
            return "从官方 GitHub Release 检查稳定版并校验 SHA-256 与签名。"
        case .checking:
            return "正在检查官方最新版本…"
        case .upToDate(let checkedAt):
            return "已是最新版本 · 上次检查 \(checkedAt.formatted(.dateTime.month().day().hour().minute()))"
        case .available(let release):
            return "发现新版本 v\(release.version)，准备后台下载…"
        case .downloading(_, _, let detail):
            return detail
        case .readyToInstall(let staged):
            let next = store.preferences.autoInstallUpdatesOnIdle ? "将在符合条件的空闲时段安装" : "点击「立即重启更新」完成安装"
            return "v\(staged.release.version) 已就绪 · \(next)"
        case .installing(let version):
            return "正在重启并安装 v\(version)…"
        case .failed:
            let schedule = store.updateSchedule
            guard let retry = schedule.retryAt, let issue = schedule.issue else {
                return "安装未完成，已保留当前版本。"
            }
            let retryTime = retry.formatted(.dateTime.hour().minute())
            let reason: String
            switch issue {
            case .service:
                if let until = schedule.apiBlockedUntil, until > Date() {
                    let channel = retry < until ? "备用通道" : "主通道"
                    return "GitHub API 暂时限流 · \(retryTime) 自动重试\(channel)"
                } else {
                    reason = "暂时无法确认最新版本"
                }
            case .download: reason = "下载中断"
            case .package: reason = "更新包未能准备就绪，已保留当前版本"
            }
            return "\(reason) · \(retryTime) 自动重试"
        }
    }

    @ViewBuilder private var updateActionControl: some View {
        switch store.updateState {
        case .downloading(_, let fraction, _):
            ProgressView(value: fraction)
                .progressViewStyle(.linear)
                .frame(width: 138)
                .accessibilityLabel("下载与校验进度")
        case .checking, .available, .installing:
            ProgressView().controlSize(.small)
        case .readyToInstall:
            Button("立即重启更新") { store.installStagedUpdateNow() }
                .buttonStyle(.lynxPrimary)
                .controlSize(.regular)
                .disabled(store.preview)
        case .idle, .upToDate, .failed:
            Button(store.updateCheckLabel) { store.checkForAppUpdates(manual: true) }
                .buttonStyle(.lynxSecondary)
                .controlSize(.regular)
                .disabled(store.preview)
        }
    }

    private func footer(_ text: String) -> some View {
        Text(text)
            .font(Theme.Typography.secondary())
            .foregroundStyle(.secondary)
            .lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.inset)
            .padding(.vertical, 12)
            .background(Theme.subtle)
    }

    private func settingRow<Control: View>(_ title: String, detail: String? = nil, detailColor: Color = .secondary, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(Theme.Typography.title(.medium))
                if let detail {
                    Text(detail)
                        .font(Theme.Typography.secondary())
                        .foregroundStyle(detailColor)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 24)
            control()
        }.padding(.horizontal, Theme.inset).padding(.vertical, 18)
    }
}

private struct AppearanceOptionTile: View {
    let mode: AppearanceMode
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            let thumbShape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            VStack(spacing: 8) {
                previewThumbnail
                    .frame(width: 84, height: 54)
                    .clipShape(thumbShape)
                    .background {
                        thumbShape
                            .fill(Theme.panel)
                            .lynxElevation(.control)
                    }
                    .lynxTopRimHighlight(.control, in: thumbShape)
                    .overlay(
                        thumbShape
                            .strokeBorder(Theme.border, lineWidth: 1)
                    )
                    .padding(3)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(selected ? Theme.accent : .clear, lineWidth: 2)
                    )
                Text(mode.title)
                    .font(Theme.Typography.secondary(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.selectionInk : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverTextButtonStyle(horizontalPadding: 0, verticalPadding: 0, cardRadius: 12))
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
                    .frame(width: 84, height: 54)
                    .frame(width: 42, alignment: .leading)
                    .clipped()
                windowSample(dark: true)
                    .frame(width: 84, height: 54)
                    .frame(width: 42, alignment: .trailing)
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
