import SwiftUI
import AppKit
#if canImport(LynxCore)
import LynxCore
#endif

extension AppStore {
    var dayuLayout: DayuFilingsLayout { DayuFilingsLayout(dataDirectory: dataDirectoryURL) }
    var dayuFilings: DayuFilingsPluginConfig { configuration.effectivePlugins.effectiveDayuFilings }
    var installingDayuFilings: Bool { dayuOperation != nil }
    var isProbingDayuFilings: Bool { dayuInstallState.isProbing && dayuFilings.enabled }
    var dayuWorkspaceURL: URL {
        if let raw = dayuFilings.workspacePath, let path = try? DayuFilingsPath.canonicalize(raw) { return URL(fileURLWithPath: path) }
        return dayuLayout.defaultWorkspace
    }
    var effectiveDayuSkillContext: DayuFilingsSkillContext? {
        guard dayuFilings.enabled, let installation = dayuInstallState.installation, (try? DayuFilingsPath.validateWorkspace(dayuWorkspaceURL, layout: dayuLayout)) != nil else { return nil }
        return .init(binaryPath: dayuLayout.binary.path, modelsDir: dayuLayout.models.path, secUserAgentFile: dayuLayout.contact.path,
                     workspacePath: dayuWorkspaceURL.path, tier: installation.tier)
    }
    var dayuStatusBadge: MenuBarPresentation.StatusBadge {
        if let operation = dayuOperation {
            let label = operation == .switchTier ? "正在切换" : (operation == .uninstall ? "正在卸载" : "正在安装")
            return .init(text: label, tone: .accent)
        }
        switch dayuInstallState {
        case .notInstalled: return .init(text: "未安装", tone: .neutral)
        case .probing: return .init(text: "检测中", tone: .accent)
        case .broken: return .init(text: "运行包异常", tone: .error)
        case .ready(let value):
            guard dayuFilings.enabled else { return .init(text: "已停用", tone: .neutral) }
            return .init(text: "已就绪 · \(value.tier == .light ? "轻量包" : "完整包")", tone: .success)
        }
    }
    func updateDayuConfig(_ mutate: (inout DayuFilingsPluginConfig) -> Void) {
        guard !preview, canSave, !installingDayuFilings else { return }
        var plugins = configuration.effectivePlugins
        var value = plugins.effectiveDayuFilings
        mutate(&value); plugins.dayuFilings = value; configuration.plugins = plugins
        _ = save(persistResults: false)
        syncManagedAgentSkillsIfInstalled()
    }
    func setDayuEnabled(_ enabled: Bool) {
        guard !preview, canSave, !installingDayuFilings, dayuInstallState.installation != nil else { return }
        if !enabled {
            do { try DayuFilingsTransactionStore(layout: dayuLayout).acknowledgeFirstEnable() }
            catch { dayuError = "无法保存停用意图，请重试"; return }
        }
        updateDayuConfig { $0.enabled = enabled }
    }
    func setDayuWorkspace(_ path: String?) {
        guard !preview, canSave, !installingDayuFilings else { return }
        do {
            // Do not drop a legacy conflicting pointer and silently unlock deletion of its old data.
            try DayuFilingsPath.validateWorkspace(dayuWorkspaceURL, layout: dayuLayout)
            let normalized = try path.map(DayuFilingsPath.canonicalize)
            try DayuFilingsPath.validateWorkspace(normalized.map { URL(fileURLWithPath: $0) } ?? dayuLayout.defaultWorkspace, layout: dayuLayout)
            updateDayuConfig { $0.workspacePath = normalized }
            refreshDayuWorkspaceStats()
        } catch { dayuError = error.localizedDescription }
    }
    func saveDayuSecContact(_ value: String) {
        guard !preview, canSave, !installingDayuFilings else { return }
        do { try DayuSecContactStore(url: dayuLayout.contact).save(value); dayuSecError = nil }
        catch { dayuSecError = "SEC 联系信息未保存，请检查格式和文件权限，原值已保留" }
        dayuSecUserAgentConfigured = DayuSecContactStore(url: dayuLayout.contact).configured
    }
    func clearDayuSecContact() {
        guard !preview, canSave, !installingDayuFilings else { return }
        do { try DayuSecContactStore(url: dayuLayout.contact).clear(); dayuSecError = nil }
        catch { dayuSecError = "SEC 联系信息未清除，请检查文件权限" }
        dayuSecUserAgentConfigured = DayuSecContactStore(url: dayuLayout.contact).configured
    }
    func beginDayuProbe() {
        guard !preview, !installingDayuFilings, dayuProbeTask == nil else { return }
        do { try DayuFilingsPath.validateWorkspace(dayuWorkspaceURL, layout: dayuLayout) }
        catch {
            dayuInstallState = .broken(error.localizedDescription); dayuError = error.localizedDescription
            syncManagedAgentSkillsIfInstalled()
            return
        }
        dayuInstallState = .probing(try? DayuFilingsManifest.load(at: dayuLayout.current))
        let layout = dayuLayout, runner = dayuRunner, id = UUID(), workspace = dayuWorkspaceURL
        dayuProbeRunID = id
        if dayuRecoveryTask == nil {
            let allowRecoveryWrites = canSave
            dayuRecoveryTask = Task.detached {
                let store = DayuFilingsTransactionStore(layout: layout, workspace: workspace)
                if allowRecoveryWrites { try store.recover() }
                else if try store.requiresRecovery() {
                    throw AnalysisError.message("配置无法读取，待恢复的 Dayu 事务已保留；修复配置后重试")
                }
            }
        }
        let recovery = dayuRecoveryTask!
        dayuProbeTask = Task { [weak self] in
            guard let self else { return }
            defer { if dayuProbeRunID == id { dayuProbeTask = nil; dayuProbeRunID = nil } }
            do {
                try await recovery.value
                if dayuProbeRunID == id { dayuRecoveryTask = nil }
                try Task.checkCancellation()
                guard FileManager.default.fileExists(atPath: layout.current.path) else {
                    guard dayuProbeRunID == id else { return }
                    dayuInstallState = .notInstalled; syncManagedAgentSkillsIfInstalled(); return
                }
                let manifest = try DayuFilingsManifest.load(at: layout.current)
                let status = try await DayuFilingsCLI.probe(binary: layout.binary, models: layout.models, contact: layout.contact, manifest: manifest, runner: runner)
                let size = await Task.detached { DayuWorkspaceStats.diskUsage(layout.current) }.value
                guard dayuProbeRunID == id, !Task.isCancelled else { return }
                acceptDayuInstallation(.init(manifest: manifest, status: status, runtimeBytes: size), firstInstall: false)
            } catch is CancellationError { /* Sleeping probe remains probing. */ }
            catch {
                guard dayuProbeRunID == id, !Task.isCancelled else { return }
                dayuRecoveryTask = nil
                dayuInstallState = .broken(error.localizedDescription)
                syncManagedAgentSkillsIfInstalled()
            }
        }
    }
    func acceptDayuInstallation(_ installation: DayuFilingsInstallation, firstInstall: Bool) {
        dayuInstallState = .ready(installation)
        if canSave {
            var plugins = configuration.effectivePlugins
            var value = plugins.effectiveDayuFilings
            value.tier = installation.tier
            if firstInstall || FileManager.default.fileExists(atPath: dayuLayout.pendingEnable.path) { value.enabled = true }
            plugins.dayuFilings = value
            let changed = configuration.plugins != plugins
            configuration.plugins = plugins
            let pending = FileManager.default.fileExists(atPath: dayuLayout.pendingEnable.path)
            if (!(changed || pending) || save(persistResults: false)) && value.enabled { try? DayuFilingsTransactionStore(layout: dayuLayout).acknowledgeFirstEnable() }
        }
        dayuError = nil
        syncManagedAgentSkillsIfInstalled()
    }
    func cancelDayuForSleep() {
        dayuReleaseRunID = nil; dayuReleaseTask?.cancel(); dayuReleaseTask = nil; checkingDayuRelease = false
        dayuProbeRunID = nil; dayuProbeTask?.cancel(); dayuProbeTask = nil
        dayuOperationTask?.cancel()
        dayuStatsRunID = nil; dayuStatsTask?.cancel(); dayuStatsTask = nil
    }
    func resumeDayuAfterWake() {
        if !preview, !installingDayuFilings, dayuInstallState.isProbing, dayuProbeTask == nil { beginDayuProbe() }
    }
    func refreshDayuWorkspaceStats() {
        guard !preview else { return }
        dayuStatsTask?.cancel()
        let path = dayuWorkspaceURL, id = UUID(); dayuStatsRunID = id
        dayuStatsTask = Task { [weak self] in
            let stats = await Task.detached { DayuWorkspaceStats.scan(path) }.value
            guard let self, dayuStatsRunID == id, !Task.isCancelled else { return }
            dayuWorkspaceStats = stats; dayuStatsTask = nil
        }
    }
    func dayuPageOpened() {
        guard !preview else { return }
        refreshDayuWorkspaceStats()
        guard !installingDayuFilings else { return }
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: dayuNow())
        let key = "lastDayuUpdateCheckDay-" + dataDirectoryURL.path
        if dayuDefaults.string(forKey: key) != day {
            dayuDefaults.set(day, forKey: key)
            checkLatestDayuRelease()
        }
    }
    func requestDayuInstall(tier: DayuFilingsTier, operation: DayuFilingsOperationKind = .install) {
        guard !preview, canSave, !installingDayuFilings else { return }
        if dayuRelease != nil { startDayuInstall(tier: tier, operation: operation) }
        else { checkLatestDayuRelease(installTier: tier, operation: operation) }
    }
    func checkLatestDayuRelease(installTier: DayuFilingsTier? = nil, operation: DayuFilingsOperationKind = .install) {
        guard !preview, !installingDayuFilings, dayuReleaseTask == nil else { return }
        let installer = dayuInstallerFactory(dayuLayout), id = UUID(); dayuReleaseRunID = id
        checkingDayuRelease = true; dayuError = nil
        dayuReleaseTask = Task { [weak self] in
            guard let self else { return }
            defer { if dayuReleaseRunID == id { dayuReleaseTask = nil; checkingDayuRelease = false; dayuReleaseRunID = nil } }
            do {
                let release = try await installer.checkLatestRelease()
                guard dayuReleaseRunID == id, !Task.isCancelled else { return }
                dayuRelease = release
                if let installTier, release != nil { startDayuInstall(tier: installTier, operation: operation) }
                if release == nil { dayuError = "尚无兼容的 Dayu 运行包发布；本地安装不会被修改" }
            } catch is CancellationError {} catch {
                guard dayuReleaseRunID == id else { return }
                dayuError = error.localizedDescription // Retain prior release for API rate limits.
            }
        }
    }
    func startDayuInstall(tier: DayuFilingsTier, operation: DayuFilingsOperationKind = .install) {
        guard !preview, canSave, !installingDayuFilings, !dayuInstallState.isProbing, let release = dayuRelease else { return }
        let first = !FileManager.default.fileExists(atPath: dayuLayout.current.path)
        do { try DayuFilingsPath.validateWorkspace(dayuWorkspaceURL, layout: dayuLayout) }
        catch { dayuError = error.localizedDescription; return }
        var installer = dayuInstallerFactory(dayuLayout)
        installer.workspace = dayuWorkspaceURL
        dayuOperation = operation; dayuError = nil; dayuProgress = nil; dayuInstallLogs = []; dayuStartedAt = dayuNow()
        dayuOperationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                dayuOperation = nil; dayuOperationTask = nil
                if FileManager.default.fileExists(atPath: dayuLayout.transaction.path) { beginDayuProbe() }
            }
            do {
                let installation = try await installer.install(release, tier: tier, firstInstall: first) { [weak self] value in
                    Task { @MainActor in
                        guard let self, self.dayuOperation != nil else { return }
                        self.dayuProgress = value
                        if self.dayuInstallLogs.last != value.detail { self.dayuInstallLogs.append(value.detail) }
                    }
                }
                // Do not check cancellation after commit: disk is authoritative (F2).
                acceptDayuInstallation(installation, firstInstall: first)
            } catch is CancellationError { dayuError = "操作已取消，原有运行包与模型保留" }
            catch { dayuError = error.localizedDescription }
        }
    }
    func cancelDayuInstall() { if dayuProgress?.committing != true { dayuOperationTask?.cancel() } }
    func uninstallDayu(removeModels: Bool) {
        guard !preview, canSave, !installingDayuFilings, !dayuInstallState.isProbing else { return }
        do { try DayuFilingsPath.validateWorkspace(dayuWorkspaceURL, layout: dayuLayout) }
        catch { dayuError = error.localizedDescription; return }
        dayuReleaseRunID = nil; dayuReleaseTask?.cancel(); dayuReleaseTask = nil; checkingDayuRelease = false
        let layout = dayuLayout, workspace = dayuWorkspaceURL
        dayuOperation = .uninstall; dayuError = nil
        dayuOperationTask = Task { [weak self] in
            guard let self else { return }
            defer { dayuOperation = nil; dayuOperationTask = nil }
            do {
                try Task.checkCancellation()
                try await Task.detached { try DayuFilingsTransactionStore(layout: layout, workspace: workspace).uninstall(removeModels: removeModels) }.value
                dayuInstallState = .notInstalled
                var plugins = configuration.effectivePlugins
                var value = plugins.effectiveDayuFilings; value.enabled = false
                plugins.dayuFilings = value; configuration.plugins = plugins
                _ = save(persistResults: false)
                syncManagedAgentSkillsIfInstalled()
            } catch is CancellationError {} catch { dayuError = error.localizedDescription; dayuInstallState = .broken("卸载未完成，请重试：" + error.localizedDescription); syncManagedAgentSkillsIfInstalled() }
        }
    }
    func syncManagedAgentSkillsIfInstalled() {
        guard !preview, canSave, !isProbingDayuFilings else { return }
        for agent in AgentSkill.allCases {
            let folder = agent.folder(in: dayuSkillHome)
            let state = agent.installationState(targetFolder: folder, executablePath: dayuSkillExecutable.path, dayuFilings: effectiveDayuSkillContext)
            if case .needsUpdate = state {
                do {
                    _ = try agent.install(executable: dayuSkillExecutable, targetFolder: folder, dayuFilings: effectiveDayuSkillContext)
                    dayuSkillSyncErrors.removeValue(forKey: agent)
                } catch { dayuSkillSyncErrors[agent] = "技能写入失败，请检查权限后重试" }
            } else { dayuSkillSyncErrors.removeValue(forKey: agent) }
        }
    }
    func uninstallManagedAgentSkill(_ agent: AgentSkill) throws {
        guard !preview else { throw AnalysisError.message("预览模式不能卸载技能") }
        try agent.uninstall(targetFolder: agent.folder(in: dayuSkillHome))
        dayuSkillSyncErrors.removeValue(forKey: agent)
    }
    var dayuAgentStatus: [String: Any] {
        let value = dayuInstallState.installation
        let status: String
        switch dayuInstallState {
        case .notInstalled: status = "not_installed"
        case .probing: status = "probing"
        case .broken: status = "broken"
        case .ready: status = dayuFilings.enabled ? "ready" : "disabled"
        }
        var isDirectory: ObjCBool = false
        let workspaceExists = !preview && FileManager.default.fileExists(atPath: dayuWorkspaceURL.path, isDirectory: &isDirectory) && isDirectory.boolValue
        var result: [String: Any] = ["enabled": dayuFilings.enabled, "installed": !preview && FileManager.default.fileExists(atPath: dayuLayout.current.path),
            "status": status, "operationInProgress": installingDayuFilings, "operationKind": dayuOperation?.rawValue as Any? ?? NSNull(),
            "tier": value?.tier.rawValue as Any? ?? NSNull(), "version": value?.manifest.version as Any? ?? NSNull(),
            "dayuVersion": value?.manifest.dayuVersion as Any? ?? NSNull(), "protocolVersion": value?.manifest.protocolVersion as Any? ?? NSNull(),
            "doclingAvailable": value?.status.doclingAvailable ?? false, "doclingCoreAvailable": value?.status.doclingCoreAvailable ?? false,
            "modelsReady": value?.status.models.ready ?? false, "binaryPath": dayuLayout.binary.path, "modelsDir": dayuLayout.models.path,
            "workspacePath": dayuWorkspaceURL.path, "workspaceExists": workspaceExists,
            "secUserAgentConfigured": dayuSecUserAgentConfigured, "fault": NSNull()]
        if case .broken(let error) = dayuInstallState { result["fault"] = error }
        return result
    }
}
