import SwiftUI
import AppKit
#if canImport(LynxCore)
import LynxCore
#endif

struct ExtensionsPage: View {
    @EnvironmentObject private var store: AppStore
    @ViewState<DayuFilingsTier> private var selectedTier = .light
    @ViewState<Bool> private var showingTiers = false
    @ViewState<Bool> private var showingUninstall = false
    @ViewState<Bool> private var removeModels = true
    @ViewState<String> private var secText = ""
    @ViewState<Bool> private var editingContact = false
    @ViewState<Bool> private var showingAdvanced = false
    private var locked: Bool { store.preview || !store.canSave || store.installingDayuFilings }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Card {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Dayu 财报").font(Theme.Typography.body(.semibold))
                            Text("为 Codex / Claude Code 提供美股、港股与 A 股财报下载与结构化检索（零独立 API Key）")
                                .font(Theme.Typography.secondary()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 8) {
                            HStack(spacing: 5) {
                                Circle().fill(Theme.accent).frame(width: 5, height: 5)
                                Text(store.dayuStatusLabel)
                            }.font(Theme.Typography.secondary()).foregroundStyle(Theme.accent)
                                .padding(.horizontal, 9).padding(.vertical, 5).background(Theme.subtle, in: Capsule())
                            if store.dayuInstallState.installation != nil {
                                Toggle("启用", isOn: Binding(get: { store.dayuFilings.enabled }, set: { store.setDayuEnabled($0) }))
                                    .toggleStyle(.switch).disabled(locked)
                            }
                        }
                    }
                    runtimeSection
                    RowDivider()
                    workspaceSection
                    RowDivider()
                    DisclosureGroup(isExpanded: $showingAdvanced) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("SEC 联系信息（SEC_USER_AGENT）").font(Theme.Typography.body())
                            contactControls
                            Text("SEC EDGAR 要求有效联系标识；仅保存在本机 0600 私有文件，不写入通用配置、结果、AI 技能或日志。港股/A 股下载与全部本地财报读取不受影响。")
                                .font(Theme.Typography.secondary()).foregroundStyle(.secondary)
                            if let error = store.dayuSecError { Text(error).foregroundStyle(Theme.error) }
                        }.padding(.top, 10)
                    } label: {
                        HStack {
                            Text("高级设置")
                            Text(store.dayuSecUserAgentConfigured ? "SEC 联系信息已配置" : "下载美股前需填写").foregroundStyle(.secondary)
                        }.font(Theme.Typography.secondary())
                    }
                    .disclosureGroupStyle(HoverDisclosureStyle())
                    if let error = store.dayuError { Text(error).font(Theme.Typography.secondary()).foregroundStyle(Theme.warning).textSelection(.enabled) }
                    if !store.dayuSkillSyncErrors.isEmpty { DayuSkillSyncWarning() }
                }.padding(Theme.inset)
            }
        }
        .onAppear { store.dayuPageOpened() }
        .sheet(isPresented: $showingUninstall) { uninstallSheet }
    }

    private var contactControls: some View {
        HStack(spacing: 8) {
            if store.dayuSecUserAgentConfigured && !editingContact {
                Text(secText)
                    .font(Theme.Typography.body())
                    .textSelection(.enabled)
                Button("编辑") { editingContact = true }
                    .buttonStyle(.lynxSecondary)
                Button("清除") {
                    store.clearDayuSecContact()
                    if !store.dayuSecUserAgentConfigured { secText = "" }
                }
                .buttonStyle(HoverTextButtonStyle())
                .foregroundStyle(Theme.error)
            } else {
                TahoeInputContainer(highlighted: !locked, disabled: locked, height: 32) {
                    TextField("YourName your@email.com", text: $secText)
                        .textFieldStyle(.plain)
                        .accessibilityLabel("SEC 联系信息")
                }
                Button("保存") {
                    store.saveDayuSecContact(secText)
                    if store.dayuSecError == nil { reloadContact() }
                }
                .buttonStyle(.lynxPrimary)
                .disabled(secText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if editingContact {
                    Button("取消") {
                        store.dayuSecError = nil
                        reloadContact()
                    }
                    .buttonStyle(.lynxSecondary)
                }
            }
        }
        .disabled(locked)
        .onAppear {
            if !editingContact && store.dayuSecUserAgentConfigured { reloadContact() }
        }
    }

    private func reloadContact() {
        guard !store.preview else { return }
        secText = DayuSecContactStore(url: store.dayuLayout.contact).load() ?? ""
        editingContact = false
    }

    @ViewBuilder private var runtimeSection: some View {
        if store.installingDayuFilings {
            VStack(alignment: .leading, spacing: 10) {
                if let value = store.dayuProgress {
                    Text("第 \(value.step)/\(value.total) 步 · \(value.detail)")
                    ProgressView(value: value.fraction)
                } else { ProgressView("正在准备…") }
                HStack {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("已用时 \(Int(context.date.timeIntervalSince(store.dayuStartedAt ?? context.date))) 秒")
                            .font(Theme.Typography.secondary()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("取消") { store.cancelDayuInstall() }.disabled(store.dayuProgress?.committing == true)
                }
                DisclosureGroup("安装日志（\(store.dayuInstallLogs.count) 行）") {
                    Text(store.dayuInstallLogs.joined(separator: "\n")).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Button("复制日志") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(store.dayuInstallLogs.joined(separator: "\n"), forType: .string)
                    }
                }
                .disclosureGroupStyle(HoverDisclosureStyle())
            }
        } else {
            switch store.dayuInstallState {
            case .probing:
                ProgressView("正在检测本机 Dayu 运行包…")
            case .ready(let installed):
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(installed.tier.title) · v\(installed.manifest.version) · dayu-agent \(installed.manifest.dayuVersion)")
                    Text("运行包 \(bytes(installed.runtimeBytes)) · PDF 模型 \(bytes(installed.status.models.diskUsageBytes))")
                        .font(Theme.Typography.secondary()).foregroundStyle(.secondary)
                    HStack {
                        Button(store.checkingDayuRelease ? "正在检查…" : "检查更新") { store.checkLatestDayuRelease() }.disabled(store.checkingDayuRelease || locked)
                        if let release = store.dayuRelease, AppUpdater.isNewerVersion(release.version, than: installed.manifest.version) {
                            Button("更新到 \(release.version)") { store.requestDayuInstall(tier: installed.tier, operation: .update) }.buttonStyle(.lynxPrimary).disabled(locked)
                        }
                        Button("切换档位") { selectedTier = installed.tier == .light ? .full : .light; showingTiers.toggle() }.disabled(locked)
                        Spacer()
                        Button("卸载") { removeModels = true; showingUninstall = true }.disabled(locked)
                    }
                    if showingTiers {
                        tierCards
                        Button("下载并切换到 \(selectedTier.title)") { store.requestDayuInstall(tier: selectedTier, operation: .switchTier); showingTiers = false }
                            .buttonStyle(.lynxPrimary).disabled(locked || selectedTier == installed.tier || store.checkingDayuRelease)
                    }
                }
            case .notInstalled:
                tierCards
                Button("下载并安装\(store.dayuRelease.map { " v" + $0.version } ?? "")") { store.requestDayuInstall(tier: selectedTier) }
                    .buttonStyle(.lynxPrimary).disabled(locked || store.checkingDayuRelease)
                if store.checkingDayuRelease { ProgressView("正在查找兼容运行包…") }
            case .broken(let reason):
                VStack(alignment: .leading, spacing: 12) {
                    Text(reason).foregroundStyle(Theme.error).textSelection(.enabled)
                    tierCards
                    HStack {
                        Button("重新安装") { store.requestDayuInstall(tier: selectedTier) }.buttonStyle(.lynxPrimary).disabled(locked || store.checkingDayuRelease)
                        Button("卸载清理") { removeModels = true; showingUninstall = true }.disabled(locked)
                    }
                }
            }
        }
    }
    private var tierCards: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(DayuFilingsTier.allCases) { tier in
                Button { selectedTier = tier } label: {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(tier.title + (tier == .light ? " · 推荐" : "")).font(Theme.Typography.body(.semibold))
                        Text(tier == .light ? "运行包约 90–145 MB · 需 ≥ 1.2 GB 可用空间" : "运行包与 PDF 模型合计约 0.8–1.5 GB · 需 ≥ 4.5 GB 可用空间")
                        Text(tier == .light ? "美股 SEC 下载与解析；读取存量港/A股财报。不含 PyTorch / PDF 模型。" : "包含轻量包全部能力，另可新下载并解析港/A股 PDF；安装时下载并离线验证独立模型。")
                    }
                    .font(Theme.Typography.secondary()).foregroundStyle(Theme.ink)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(selectedTier == tier ? Theme.accent : Color.secondary.opacity(0.2), lineWidth: selectedTier == tier ? 2 : 1))
                }
                .buttonStyle(HoverTextButtonStyle(horizontalPadding: 0, verticalPadding: 0, cardRadius: 10))
                .disabled(locked)
            }
        }
    }
    private var workspaceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("财报工作区").font(Theme.Typography.body(.semibold))
            HStack {
                Text(store.dayuWorkspaceURL.path).font(Theme.Typography.secondary()).textSelection(.enabled)
                HStack(spacing: 4) {
                    Button(action: pickWorkspace) {
                        Image(systemName: "pencil").frame(width: 26, height: 26)
                    }
                    .help("更改财报工作区")
                    .accessibilityLabel("更改财报工作区")
                    .disabled(locked)
                    Button { NSWorkspace.shared.open(store.dayuWorkspaceURL) } label: {
                        Image(systemName: "folder").frame(width: 26, height: 26)
                    }
                    .help("在访达中打开")
                    .accessibilityLabel("在访达中打开财报工作区")
                    .disabled(store.preview || store.dayuWorkspaceStats?.validDirectory != true)
                }
                .font(Theme.Typography.body(.medium))
                .buttonStyle(HoverTextButtonStyle.icon)
                if store.dayuFilings.workspacePath != nil { Button("恢复默认") { store.setDayuWorkspace(nil) }.disabled(locked) }
            }
            if let stats = store.dayuWorkspaceStats {
                if stats.validDirectory {
                    Text("已存储 \(stats.companyCount) 家公司 · \(stats.filingCount) 份财报 · 占用 \(bytes(stats.diskUsageBytes))").foregroundStyle(.secondary)
                } else if store.dayuFilings.workspacePath != nil {
                    Text("目录不存在或无法访问（原路径已保留，请重新选择或恢复默认）").foregroundStyle(Theme.warning)
                } else { Text("尚未初始化 · 首次下载财报时自动创建").foregroundStyle(.secondary) }
            }
            Text("更改工作区仅切换读写路径，不会搬迁或删除原有财报文件。").foregroundStyle(.secondary)
        }.font(Theme.Typography.secondary())
    }
    private var uninstallSheet: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("卸载 Dayu 财报？").font(.headline)
            Toggle("同时删除插件 PDF 解析模型（\(store.dayuLayout.modelsRoot.path)）", isOn: $removeModels)
            Text("始终保留财报工作区（\(store.dayuWorkspaceURL.path)）全部数据和已填写的 SEC 联系信息。联系信息可在高级设置手动清除。")
                .font(Theme.Typography.secondary()).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { showingUninstall = false }
                Button("卸载") { store.uninstallDayu(removeModels: removeModels); showingUninstall = false }.buttonStyle(.lynxPrimary)
            }
        }.padding(24).frame(width: 520)
    }
    private func pickWorkspace() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.allowsMultipleSelection = false; panel.title = "选择财报工作区（仅切换路径）"
        if panel.runModal() == .OK, let url = panel.url { store.setDayuWorkspace(url.path) }
    }
    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
}

struct DayuSkillSyncWarning: View {
    @EnvironmentObject private var store: AppStore
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("AI 技能同步未完成：" + store.dayuSkillSyncErrors.keys.map(\.rawValue).sorted().joined(separator: " / ")).foregroundStyle(Theme.warning)
            HStack {
                Button("重试同步") { store.syncManagedAgentSkillsIfInstalled() }
                Button("前往 AI 集成") { store.page = .ai }
            }
        }.font(Theme.Typography.secondary())
    }
}
