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
                        Text("通过本机 OpenD 接入美股与港股期权行情")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 16)

                    if let fault = store.connectionFault {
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
                    VStack(spacing: 0) {
                        recessedRow("本机 OpenD", detail: "请自行安装并登录官方 OpenD。") {
                            Text(store.connectionMessage)
                                .font(.system(size: 12))
                                .foregroundStyle(store.connectionFault != nil ? Theme.error : .secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                            Button(store.checking ? "检查中…" : "检查连接") { store.checkConnection() }
                                .buttonStyle(.bordered)
                                .controlSize(.regular)
                                .disabled(!store.futuPluginEnabled || store.checking || store.refreshing || !store.validPort || store.preview)
                            if store.checking {
                                ProgressView().controlSize(.small)
                                Button("取消") { store.cancelCheck() }
                                    .buttonStyle(.bordered)
                                    .controlSize(.regular)
                            }
                        }
                        Divider().padding(.horizontal, Theme.inset)
                        recessedRow("连接端口", detail: "连接本机 127.0.0.1；与 OpenD 的监听端口保持一致。") {
                            if !store.validPort {
                                Text("端口必须为 1–65535。")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.warning)
                            }
                            RoundedInput(
                                placeholder: "端口",
                                text: $store.portText,
                                label: "OpenD 端口",
                                enabled: store.futuPluginEnabled && !store.checking && !store.refreshing
                            )
                            .frame(width: 85, height: 30)
                            .onChange(of: store.portText) { _, _ in store.savePort() }
                        }
                        Divider().padding(.horizontal, Theme.inset)
                        recessedRow("行情权限", detail: "刷新时分别检查美股与港股权限；不读取交易账户。") {
                            HStack(alignment: .top, spacing: 24) {
                                ForEach(Market.allCases) { market in
                                    VStack(alignment: .trailing, spacing: 4) {
                                        Text("\(market.title)：\(store.record(market).message)")
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(.secondary)
                                        if let date = store.record(market).lastSuccess {
                                            Text("上次成功：\(date.formatted(date: .abbreviated, time: .standard))")
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .background(Theme.subtle)
                }
            }

            Card {
                HStack(spacing: 14) {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                        .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("OM 其他插件")
                            .font(.system(size: 14, weight: .semibold))
                        Text("预留扩展位，后续可接入其他券商或行情数据源")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 16)

                    Text("即将支持")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Theme.subtle, in: Capsule())

                    Toggle("启用 OM 其他插件", isOn: .constant(false))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .disabled(true)
                }
                .padding(.horizontal, Theme.inset)
                .padding(.vertical, 16)
            }
        }
    }

    private func recessedRow<Control: View>(_ title: String, detail: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 20)
            control()
        }
        .padding(.horizontal, Theme.inset)
        .padding(.vertical, 15)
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
