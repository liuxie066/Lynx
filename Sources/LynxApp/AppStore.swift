import SwiftUI
import AppKit
import UserNotifications
import ServiceManagement
#if canImport(LynxCore)
import LynxCore
#endif

enum FeedbackTone: Equatable {
    case success
    case warning
    case error
}

struct SkillFeedback: Equatable {
    let message: String
    let tone: FeedbackTone
}

// Timing is local to this data directory. A cached result never authorizes an install.
struct AppUpdateSchedule: Codable, Equatable {
    static let interval: TimeInterval = 6 * 3600
    var lastSuccess: Date?
    var apiBlockedUntil: Date?
    var retryAt: Date?
    enum Issue: String, Codable { case service, download, package }
    var issue: Issue?
    var failures = 0
    var checkedVersion: String?

    func isDue(at now: Date) -> Bool {
        if let retryAt { return now >= retryAt }
        guard let lastSuccess else { return true }
        return now.timeIntervalSince(lastSuccess) >= Self.interval
    }

    mutating func succeeded(at now: Date, currentVersion: String?) {
        lastSuccess = now
        checkedVersion = currentVersion
        retryAt = nil
        issue = nil
        failures = 0
    }

    mutating func failed(at now: Date, issue: Issue) {
        self.issue = issue
        if issue == .package {
            failures = 0
            retryAt = now.addingTimeInterval(Self.interval)
            return
        }
        let delays = [5, 15, 30, 60]
        let index = min(max(failures, 0), delays.count - 1)
        failures = index + 1
        retryAt = now.addingTimeInterval(TimeInterval(delays[index] * 60))
    }
}

enum OnboardingStep { case welcome, openD, defaultStocks }

@MainActor final class AppStore: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published var dayuInstallState: DayuFilingsInstallState = .notInstalled
    @Published var dayuOperation: DayuFilingsOperationKind?
    @Published var dayuWorkspaceStats: DayuWorkspaceStats?
    @Published var dayuSecUserAgentConfigured = false
    @Published var dayuSecError: String?
    @Published var dayuError: String?
    @Published var dayuRelease: DayuFilingsRelease?
    @Published var checkingDayuRelease = false
    @Published var dayuProgress: DayuInstallProgress?
    @Published var dayuInstallLogs: [String] = []
    @Published var dayuStartedAt: Date?
    @Published var dayuSkillSyncErrors: [AgentSkill: String] = [:]
    var dayuRecoveryTask: Task<Void, Error>?
    var dayuProbeTask: Task<Void, Never>?
    var dayuProbeRunID: UUID?
    var dayuOperationTask: Task<Void, Never>?
    var dayuReleaseTask: Task<Void, Never>?
    var dayuReleaseRunID: UUID?
    var dayuStatsTask: Task<Void, Never>?
    var dayuStatsRunID: UUID?
    var dayuRunner: DayuCommandRunner = DayuFilingsCLI.run
    var dayuInstallerFactory: @Sendable (DayuFilingsLayout) -> DayuFilingsInstaller = { DayuFilingsInstaller(layout: $0) }
    var dayuNow: () -> Date = Date.init
    var dayuDefaults: UserDefaults = .standard
    var dayuSkillHome: URL
    var dayuSkillExecutable: URL
    @Published var showingOnboarding = false
    @Published var onboardingStep: OnboardingStep = .welcome
    @Published var onboardingReopenedFromSettings = false
    @Published var onboardingError: String?
    @Published var configuration = AppConfiguration()
    @Published var market: Market = .us {
        didSet {
            if market != oldValue { inspectedOption = nil }
        }
    }
    @Published var page: Page? = .options {
        didSet {
            if page != oldValue { inspectedOption = nil }
            if page == .options && started {
                applyScheduledMarketSwitchIfNeeded()
            }
        }
    }
    @Published var inspectedOption: OptionDisplayRow? = nil
    @Published var sidebarVisible = true
    @Published var storageError: String?
    @Published var historyError: String?
    @Published var connectionMessage = "尚未检查 OpenD"
    @Published var connectionFault: String?
    @Published var checking = false
    @Published var lastHandshake: Date?
    @Published var lastHandshakeServerVersion: Int?
    var isOpenDConnected: Bool { lastHandshake != nil && connectionFault == nil }
    var isProbingInBackground: Bool { heartbeatTask != nil }
    @Published var portText = "11111"
    @Published var isEditingPort = false
    @Published var openDInstallation: OpenDInstallation?
    @Published var openDRunning = false
    @Published var openDLatestRelease: OpenDReleaseInfo?
    @Published var checkingOpenDRelease = false
    @Published var openDReleaseError: String?
    @Published var installingOpenD = false
    @Published var openDInstallProgress: OpenDInstallProgress?
    @Published var openDInstallLogs: [String] = []
    @Published var openDInstallStartedAt: Date?
    @Published var openDInstallError: String?
    @Published var coverageAccounts: [OpenDAccountSummary] = []
    @Published var checkingCoverageAccounts = false
    @Published var coverageAccountError: String?
    @Published var records: [String: MarketRecord] = [:]
    @Published var refreshing = false
    @Published var progress = ""
    @Published var notificationStatus = "默认关闭"
    @Published var launchAtLogin = false
    @Published var integrationMessage: String?
    @Published var skillFeedback: SkillFeedback?
    var skillMessage: String? { skillFeedback?.message }
    @Published var isAddingStock = false
    @Published var updateState: AppUpdateState = .idle
    @Published var stagedUpdate: StagedAppUpdate?
    @Published var toastMessage: String?
    @Published var toastTone: FeedbackTone = .success
    @Published var pendingAddStockSheet = false
    let preview: Bool
    let file: ConfigurationFile
    let resultsURL: URL
    let historyCacheURL: URL
    let scanLogger: ScanLogger
    let relaunchArguments: [String]
    private(set) var canSave = true
    private var canSaveResults = true
    private var checkTask: Task<Void, Never>?
    private var checkRunID: UUID?
    private var refreshTask: Task<Void, Never>?
    private var refreshRunID: UUID?
    private var heartbeatTask: Task<Void, Never>?
    private var heartbeatRunID: UUID?
    private var timerTask: Task<Void, Never>?
    private var openDReleaseTask: Task<Void, Never>?
    private var openDInstallTask: Task<Void, Never>?
    private var coverageAccountsTask: Task<Void, Never>?
    private var coverageAccountsCheckID: UUID?
    private var coverageAccountsWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var awaitingCoverageAccountsForRefresh = false
    private var appUpdateTask: Task<Void, Never>?
    private var appUpdateRunID: UUID?
    private var toastTask: Task<Void, Never>?
    private(set) var updateSchedule = AppUpdateSchedule()
    private var lastHeartbeatAt: Date?
    private var connectionFaultNotified = false
    private var lastAutoMarketSlot: String?
    private var liveMarketOpen: [Market: (isOpen: Bool, at: Date)] = [:]
    private var observers: [NSObjectProtocol] = []
    private var sleeping = false
    private var started = false
    var openMainWindow: (() -> Void)?
    var agentBridge: AgentBridge?
    var scan: (@Sendable (UInt16, Market, [WatchStock]) async throws -> ScanOutcome)?
    var probeOpenD: (@Sendable (UInt16) async throws -> ProbeReport)?
    var listRealAccounts: (@Sendable (UInt16) async throws -> [OpenDAccountSummary])?
    var discoverAppUpdate: @Sendable (String, Date?, Date) async throws -> AppUpdateDiscovery = {
        try await AppUpdater.discoverLatestRelease(currentVersion: $0, apiBlockedUntil: $1, now: $2)
    }
    var downloadAppUpdate: (@Sendable (AppReleaseInfo, URL, @escaping @Sendable (Double?, String) -> Void) async throws -> StagedAppUpdate)?
    var installAppUpdate: ((URL, URL) throws -> Void)?
    var idleSecondsProvider: () -> TimeInterval = {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max) ?? .null)
    }
    var terminateApp: () -> Void = { NSApp.terminate(nil) }
    var appBundleURL: URL = Bundle.main.bundleURL
    var currentAppVersion: String = AppUpdater.normalizedVersion(
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.10"
    )

    static let heartbeatInterval: TimeInterval = 60
    static let foregroundProbeMinInterval: TimeInterval = 10
    static let projectHomeURL = URL(string: "https://github.com/liuxie066/Lynx")!

    var dataDirectoryURL: URL { file.url.deletingLastPathComponent() }
    var logsDirectoryURL: URL { dataDirectoryURL.appendingPathComponent("logs", isDirectory: true) }
    var canCheckOpenDConnection: Bool {
        futuPluginEnabled && !isEditingPort && !refreshing && validPort && !preview && !installingOpenD && !checking
    }

    func openMainWindowAndActivate() {
        openMainWindow?()
        NSApp.activate(ignoringOtherApps: true)
    }

    func requestAddStock() {
        guard !showingOnboarding else { return }
        page = .configuration
        pendingAddStockSheet = true
        openMainWindowAndActivate()
    }

    func openDataDirectory() {
        let dir = dataDirectoryURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    func openLogsDirectory() {
        let dir = logsDirectoryURL
        if FileManager.default.fileExists(atPath: dir.path) {
            NSWorkspace.shared.open(dir)
        } else {
            openDataDirectory()
        }
    }

    var resolve: @Sendable (UInt16, Market, String) async throws -> WatchStock = { port, market, query in
        try await BrokerScanner(port: port).resolve(market: market, query: query)
    }

    init(
        preview: Bool = CommandLine.arguments.contains("--preview"),
        configurationURL: URL? = nil,
        autoSelectMarket: Bool = false,
        now: Date = Date(),
        resetOnboarding: Bool = CommandLine.arguments.contains("--reset-onboarding"),
        logPolicy: ScanLogPolicy = ScanLogPolicy(),
        commandLineArguments: [String] = CommandLine.arguments,
        dayuSkillHome: URL? = nil,
        dayuSkillExecutable: URL? = nil,
        dayuDefaults: UserDefaults = .standard,
        userHomeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.preview = preview
        self.dayuSkillExecutable = dayuSkillExecutable ?? Bundle.main.executableURL ?? URL(fileURLWithPath: "/Lynx.app/Contents/MacOS/Lynx")
        self.dayuDefaults = dayuDefaults
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let overridePath = AppUpdater.dataDirectoryOverride(from: commandLineArguments)
        let override = overridePath.map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent("configuration.json") }
        relaunchArguments = AppUpdater.relaunchArguments(from: commandLineArguments)
        file = ConfigurationFile(url: configurationURL ?? override ?? support.appendingPathComponent("Lynx/configuration.json"))
        let dataDir = file.url.deletingLastPathComponent()
        self.dayuSkillHome = dayuSkillHome ?? ((configurationURL != nil || override != nil) ? dataDir.appendingPathComponent("isolated-agents") : userHomeDirectory)
        resultsURL = dataDir.appendingPathComponent("results.json")
        historyCacheURL = dataDir.appendingPathComponent("qfq-history-cache.json")
        scanLogger = ScanLogger(directory: preview ? nil : dataDir.appendingPathComponent("logs", isDirectory: true), policy: logPolicy)
        let configurationExisted = FileManager.default.fileExists(atPath: file.url.path)
        super.init()
        if !preview {
            loadUpdateSchedule(now: now)
            scanLogger.prune(now: now)
        }
        if preview {
            let previewPresets: [(Market, String, String, String)] = [
                (.us, "AAPL", "300", "370"),
                (.us, "NVDA", "120", "160"),
                (.us, "TSLA", "350", "440"),
                (.hk, "00700", "320", "380"),
                (.hk, "09988", "75", "95"),
                (.hk, "00981", "22", "30")
            ]
            for (market, code, cspMax, ccMin) in previewPresets {
                if var stock = try? WatchStock(market: market, code: code) {
                    stock.csp.enabled = true; stock.csp.maxStrike = cspMax
                    stock.cc.enabled = true; stock.cc.minStrike = ccMin
                    configuration.stocks.append(stock)
                }
            }
        } else {
            do { configuration = try file.load() }
            catch { canSave = false; storageError = "配置无法读取，已保留原文件并暂停保存：\(error.localizedDescription)" }
            if FileManager.default.fileExists(atPath: resultsURL.path) {
                do {
                    let saved = try JSONDecoder().decode(SavedResults.self, from: Data(contentsOf: resultsURL))
                    guard saved.schemaVersion == 1 else { throw ConfigurationError.unsupportedVersion }
                    records = saved.markets
                    for key in records.keys {
                        records[key]?.stale = true
                        records[key]?.message = "历史结果 · 等待刷新"
                        if saved.configuration.port != configuration.port ||
                           saved.configuration.effectivePlugins.futuOpenD != configuration.effectivePlugins.futuOpenD ||
                           saved.configuration.marketDefaults != configuration.marketDefaults ||
                           saved.configuration.stocks != configuration.stocks {
                            records[key]?.invalidate()
                        }
                    }
                } catch { canSaveResults = false; historyError = "历史结果无法读取：\(error.localizedDescription)；已保留原文件" }
            }
        }
        if !preview && !configurationExisted && canSave {
            var pref = preferences
            pref.onboardingCompleted = false
            configuration.preferences = pref
        }
        showingOnboarding = canSave && (resetOnboarding || (!preview && preferences.onboardingCompleted == false))
        if let configuredPort = configuration.plugins?.futuOpenD.port, configuredPort > 0 {
            configuration.port = configuredPort
        }
        if !preview {
            let layout = DayuFilingsLayout(dataDirectory: dataDir)
            dayuSecUserAgentConfigured = DayuSecContactStore(url: layout.contact).configured
            if FileManager.default.fileExists(atPath: layout.current.path) || FileManager.default.fileExists(atPath: layout.transaction.path) {
                dayuInstallState = .probing(try? DayuFilingsManifest.load(at: layout.current))
            }
        }
        if !preview, let raw = configuration.plugins?.dayuFilings?.workspacePath {
            do { try DayuFilingsPath.validateWorkspace(URL(fileURLWithPath: try DayuFilingsPath.canonicalize(raw)), layout: DayuFilingsLayout(dataDirectory: dataDir)) }
            catch { dayuInstallState = .broken(error.localizedDescription); dayuError = error.localizedDescription }
        }
        portText = String(configuration.effectivePlugins.futuOpenD.port)
        if !futuPluginEnabled {
            connectionMessage = "富途 / moomoo 插件已停用"
        }
        refreshOpenDInstallation()
        if autoSelectMarket {
            market = DefaultMarketSelector.preferredMarket(at: now, stocks: configuration.stocks)
            lastAutoMarketSlot = DefaultMarketSelector.scheduleSlot(at: now)
        }
    }
    func reopenOnboarding() {
        guard canSave else { return }
        onboardingReopenedFromSettings = true
        onboardingError = nil
        onboardingStep = .welcome
        showingOnboarding = true
    }
    func enterOnboardingOpenD() {
        onboardingStep = .openD
        guard !preview else { return }
        refreshOpenDInstallation()
        guard futuPluginEnabled else { return }
        if openDLatestRelease == nil { checkLatestOpenDRelease() }
        probeConnectionInBackground(minInterval: 0)
    }
    func skipOnboarding() { finishOnboarding(selectedIDs: [], skipped: true) }
    func completeOnboarding(selectedIDs: Set<String>, now: Date = Date()) { finishOnboarding(selectedIDs: selectedIDs, skipped: false, now: now) }
    private func finishOnboarding(selectedIDs: Set<String>, skipped: Bool, now: Date = Date()) {
        guard canSave else { return }
        let original = configuration
        let existingIDs = Set(configuration.stocks.map(\.id))
        let additions = skipped ? [] : DefaultWatchlist.presets.filter { selectedIDs.contains($0.id) && !existingIDs.contains($0.id) }.map { $0.makeStock() }
        configuration.stocks.append(contentsOf: additions)
        var pref = preferences
        pref.onboardingCompleted = true
        configuration.preferences = pref
        guard save(persistResults: false) else {
            configuration = original
            onboardingError = storageError ?? "配置保存失败，请重试。"
            return
        }
        for market in Set(additions.map(\.market)) { invalidate(market) }
        saveResults()
        onboardingError = nil
        showingOnboarding = false
        if onboardingReopenedFromSettings {
            onboardingReopenedFromSettings = false
            return
        }
        if !skipped {
            market = DefaultMarketSelector.preferredMarket(at: now, openMarkets: currentLiveOpenMarkets(at: now), stocks: configuration.stocks)
        }
        let enabled = configuration.stocks.contains { $0.csp.enabled || $0.cc.enabled }
        if !skipped && isOpenDConnected && enabled {
            page = .options
            if !checking && !refreshing { refresh() }
        } else if !skipped && (checking || refreshing) {
            page = .options
        } else {
            page = !skipped && !additions.isEmpty ? .configuration : .options
        }
    }
    var preferences: Preferences { configuration.preferences ?? Preferences() }
    var futuPlugin: FutuOpenDPluginConfig { configuration.effectivePlugins.futuOpenD }
    var futuPluginEnabled: Bool { futuPlugin.enabled }
    var checkAccountCoverage: Bool { futuPlugin.checkAccountCoverage }
    var coverageAccountID: String? { futuPlugin.coverageAccountID }
    var stocks: [WatchStock] { configuration.stocks.filter { $0.market == market } }
    func marketDefaults(_ market: Market) -> MarketFilterDefaults {
        configuration.effectiveMarketDefaults(for: market)
    }
    func setMarketDefaults(_ value: MarketFilterDefaults, for market: Market) {
        guard value.validationMessage == nil else { return }
        guard configuration.effectiveMarketDefaults(for: market) != value else { return }
        configuration.setMarketDefaults(value, for: market)
        invalidate(market)
        save()
    }
    func resetMarketDefaults(for market: Market) {
        setMarketDefaults(MarketFilterDefaults(), for: market)
    }
    var openDUpdateAvailable: Bool {
        guard let latest = openDLatestRelease else { return false }
        return OpenDInstaller.isNewer(remote: latest.version, than: openDInstallation?.version)
    }
    func record(_ market: Market) -> MarketRecord {
        var value = records[market.rawValue] ?? MarketRecord()
        if let date = value.result?.completedAt, Date().timeIntervalSince(date) > 300 { value.stale = true }
        return value
    }

    func applyAppearance(_ mode: AppearanceMode? = nil) {
        let target = mode ?? preferences.appearance
        guard let app = NSApp else { return }
        switch target {
        case .light: app.appearance = NSAppearance(named: .aqua)
        case .dark: app.appearance = NSAppearance(named: .darkAqua)
        case .system: app.appearance = nil
        }
    }

    func start() {
        guard !started, !preview else { return }; started = true
        beginDayuProbe()
        applyAppearance()
        launchAtLogin = SMAppService.mainApp.status == .enabled
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = self
            if preferences.recommendationNotifications || preferences.connectionNotifications {
                Task {
                    let status = await Self.fetchNotificationAuthorizationStatus()
                    notificationStatus = status == .authorized ? "已允许" : "系统尚未授权通知"
                }
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.systemWillSleep() }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.systemDidWake() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshOpenDInstallation()
                self?.refreshSystemIntegrationStatus()
                self?.applyScheduledMarketSwitchIfNeeded()
                self?.probeConnectionInBackground(minInterval: self?.showingOnboarding == true && self?.onboardingStep == .openD ? 2 : Self.foregroundProbeMinInterval)
            }
        })
        do { agentBridge = try AgentBridge(store: self, directory: file.url.deletingLastPathComponent()) }
        catch { integrationMessage = "本地 Agent 入口无法启动：\(error.localizedDescription)" }
        refreshOpenDInstallation()
        applyScheduledMarketSwitchIfNeeded()
        timerTask = Task { [weak self] in
            var firstTick = true
            while !Task.isCancelled {
                self?.objectWillChange.send()
                self?.applyScheduledMarketSwitchIfNeeded()
                if self?.showingOnboarding != true {
                    self?.refresh(manual: false)
                }
                self?.probeConnectionInBackground(minInterval: firstTick ? 0 : Self.heartbeatInterval)
                if !firstTick {
                    self?.checkForAppUpdatesInBackgroundIfDue()
                    _ = self?.evaluateIdleAutoUpdate()
                }
                firstTick = false
                do { try await Task.sleep(for: .seconds(30)) } catch { break }
            }
        }
    }
    func refreshSystemIntegrationStatus() {
        guard !preview else { return }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        guard Bundle.main.bundleIdentifier != nil else { return }
        Task {
            let status = await Self.fetchNotificationAuthorizationStatus()
            switch status {
            case .authorized, .provisional, .ephemeral:
                notificationStatus = "已允许"
            case .denied:
                notificationStatus = "系统未授权；可在系统设置中更改"
            case .notDetermined:
                notificationStatus = (preferences.recommendationNotifications || preferences.connectionNotifications)
                    ? "系统尚未授权通知"
                    : "默认关闭"
            @unknown default:
                break
            }
        }
    }

    nonisolated private static func fetchNotificationAuthorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
    var openDStatusDisplay: (text: String, tone: MenuBarPresentation.Tone) {
        if preview { return ("界面预览 · 离线数据", .neutral) }
        if installingOpenD { return ("正在安装 OpenD…", .accent) }
        if !futuPluginEnabled { return ("OpenD 插件已停用", .neutral) }
        if openDInstallation == nil { return ("OpenD 未安装", .neutral) }
        if checking { return ("正在检查本机 OpenD…", .accent) }
        if connectionFault != nil { return (connectionMessage, .error) }
        if isOpenDConnected {
            if Self.isUncheckedConnectionMessage(connectionMessage) {
                return ("OpenD 已连接", .success)
            }
            return (connectionMessage, .success)
        }
        return (connectionMessage, .warning)
    }
    private func resetConnectionFaultNotification() {
        connectionFaultNotified = false
        for market in Market.allCases {
            records[market.rawValue]?.faultNotified = false
        }
    }
    private func cancelInFlightRefresh() {
        refreshRunID = nil
        refreshTask?.cancel()
        refreshTask = nil
        awaitingCoverageAccountsForRefresh = false
        refreshing = false
        progress = ""
    }
    func systemWillSleep() { sleeping = true; cancelInFlightRefresh(); cancelCheck(); cancelHeartbeat(); appUpdateTask?.cancel(); cancelDayuForSleep() }
    func systemDidWake() {
        sleeping = false
        resumeDayuAfterWake()
        if started { checkForAppUpdatesInBackgroundIfDue() }
        refreshOpenDInstallation()
        if started { applyScheduledMarketSwitchIfNeeded() }
        refresh(manual: false)
        if started { probeConnectionInBackground(minInterval: Self.foregroundProbeMinInterval) }
    }
    private func currentLiveOpenMarkets(at now: Date) -> Set<Market>? {
        let fresh = liveMarketOpen.filter { abs(now.timeIntervalSince($0.value.at)) <= 900 }
        let open = Set(fresh.compactMap { $0.value.isOpen ? $0.key : nil })
        if !open.isEmpty { return open }
        if fresh.count == Market.allCases.count { return [] }
        return nil
    }
    func applyScheduledMarketSwitchIfNeeded(now: Date = Date(), timeZone: TimeZone = DefaultMarketSelector.defaultTimeZone) {
        guard !preview, !(showingOnboarding && onboardingReopenedFromSettings) else { return }
        let slot = DefaultMarketSelector.scheduleSlot(at: now, timeZone: timeZone)
        guard slot != lastAutoMarketSlot else { return }
        if page == .configuration { return }
        lastAutoMarketSlot = slot
        market = DefaultMarketSelector.preferredMarket(
            at: now,
            openMarkets: currentLiveOpenMarkets(at: now),
            stocks: configuration.stocks,
            timeZone: timeZone
        )
    }
    func stop() {
        cancelInFlightRefresh(); cancelCheck(); cancelHeartbeat(); timerTask?.cancel()
        openDReleaseTask?.cancel(); openDInstallTask?.cancel(); appUpdateTask?.cancel(); toastTask?.cancel(); cancelCoverageAccounts()
        cancelDayuForSleep()
        agentBridge?.stop()
    }
    private func cancelHeartbeat() {
        heartbeatRunID = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
    }
    static func formatOpenDVersion(installedVersion: String?, serverVersion: Int?) -> String? {
        let serverPrefix: String? = serverVersion.flatMap { ver in
            guard ver > 0 else { return nil }
            return ver >= 100 ? "\(ver / 100).\(ver % 100)" : "\(ver)"
        }
        if let raw = installedVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let normalized = (raw.hasPrefix("v") || raw.hasPrefix("V")) ? String(raw.dropFirst()) : raw
            if let serverPrefix {
                if normalized == serverPrefix || normalized.hasPrefix("\(serverPrefix).") {
                    return "v\(normalized)"
                }
                return "v\(serverPrefix)"
            }
            return "v\(normalized)"
        }
        return serverPrefix.map { "v\($0)" }
    }

    private func connectedOpenDMessage(serverVersion: Int?) -> String {
        if let version = Self.formatOpenDVersion(installedVersion: openDInstallation?.version, serverVersion: serverVersion) {
            return "已连接 · OpenD \(version)"
        }
        return "已连接 · OpenD"
    }

    static func isUncheckedConnectionMessage(_ text: String) -> Bool {
        text == "尚未检查 OpenD"
            || text == "插件已启用，尚未检查 OpenD"
            || text == "端口已更改，尚未检查"
            || text == "安装完成 · 请打开官方 OpenD 登录"
            || text == "检查已取消"
            || text == "OpenD 未运行 · 请打开并登录"
    }
    func probeConnectionInBackground(minInterval: TimeInterval, now: Date = Date()) {
        guard !preview, !sleeping, futuPluginEnabled, openDInstallation != nil,
              !installingOpenD, !isEditingPort, !checking, !refreshing,
              validPort, heartbeatTask == nil else { return }
        if minInterval > 0, let last = [lastHeartbeatAt, lastHandshake].compactMap({ $0 }).max(),
           now.timeIntervalSince(last) < minInterval {
            return
        }
        let port = configuration.port
        let probeClosure = probeOpenD
        let runID = UUID()
        heartbeatRunID = runID
        heartbeatTask = Task { [weak self] in
            defer {
                if self?.heartbeatRunID == runID {
                    self?.heartbeatTask = nil
                    self?.heartbeatRunID = nil
                }
            }
            do {
                let report: ProbeReport
                if let probeClosure {
                    report = try await probeClosure(port)
                } else {
                    report = try await OpenDClient(port: port).probe(timeout: .seconds(4))
                }
                try Task.checkCancellation()
                guard let self, self.heartbeatRunID == runID, self.futuPluginEnabled, !self.sleeping, self.configuration.port == port else { return }
                let wasFaulted = self.connectionFault != nil
                self.lastHandshake = report.checkedAt
                self.lastHandshakeServerVersion = report.serverVersion
                self.lastHeartbeatAt = now
                self.connectionFault = nil
                self.resetConnectionFaultNotification()
                self.refreshOpenDInstallation()
                if wasFaulted || Self.isUncheckedConnectionMessage(self.connectionMessage) {
                    self.connectionMessage = self.connectedOpenDMessage(serverVersion: report.serverVersion)
                }
                if wasFaulted {
                    self.scanLogger.log(
                        level: .info,
                        event: "connection.heartbeat",
                        message: "OpenD 心跳恢复连接",
                        details: ["port": String(port), "serverVersion": String(report.serverVersion)],
                        now: now
                    )
                }
            } catch is CancellationError {
            } catch {
                guard let self, self.heartbeatRunID == runID, self.futuPluginEnabled, !self.sleeping, self.configuration.port == port else { return }
                let wasConnected = self.lastHandshake != nil
                self.lastHeartbeatAt = now
                self.refreshOpenDInstallation()
                if wasConnected || self.openDRunning {
                    self.lastHandshake = nil
                    self.connectionFault = error.localizedDescription
                    self.connectionMessage = error.localizedDescription
                    self.scanLogger.log(
                        level: .error,
                        event: "connection.heartbeat",
                        message: error.localizedDescription,
                        details: ["port": String(port)],
                        now: now
                    )
                    if self.preferences.connectionNotifications && !self.connectionFaultNotified {
                        self.notify("OpenD 连接异常", market: self.market, page: .plugins)
                        self.connectionFaultNotified = true
                    }
                } else {
                    self.lastHandshake = nil
                    self.connectionFault = nil
                    self.connectionMessage = "OpenD 未运行 · 请打开并登录"
                }
            }
        }
    }
    func setCheckAccountCoverage(_ enabled: Bool) {
        var plugins = configuration.effectivePlugins
        guard plugins.futuOpenD.checkAccountCoverage != enabled else { return }
        plugins.futuOpenD.checkAccountCoverage = enabled
        plugins.futuOpenD.port = configuration.port
        configuration.plugins = plugins
        if !enabled {
            cancelCoverageAccounts()
            coverageAccounts = []
            coverageAccountError = nil
        } else {
            checkCoverageAccounts()
        }
        Market.allCases.forEach(invalidate)
        save()
    }
    func setCoverageAccountID(_ id: String?, cancelInFlightRefresh: Bool = true) {
        var plugins = configuration.effectivePlugins
        let normalized = id?.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = (normalized?.isEmpty == false) ? normalized : nil
        guard plugins.futuOpenD.coverageAccountID != target else { return }
        plugins.futuOpenD.coverageAccountID = target
        configuration.plugins = plugins
        if cancelInFlightRefresh {
            Market.allCases.forEach(invalidate)
        } else {
            Market.allCases.forEach { records[$0.rawValue, default: MarketRecord()].invalidate() }
        }
        save()
    }
    private func cancelCoverageAccounts() {
        coverageAccountsCheckID = nil
        coverageAccountsTask?.cancel()
        coverageAccountsTask = nil
        checkingCoverageAccounts = false
        resumeCoverageAccountsWaiters()
    }
    private func resumeCoverageAccountsWaiters() {
        guard !coverageAccountsWaiters.isEmpty else { return }
        let waiters = coverageAccountsWaiters
        coverageAccountsWaiters.removeAll()
        waiters.values.forEach { $0.resume() }
    }
    private func waitForCoverageAccounts() async {
        guard coverageAccountsTask != nil, !Task.isCancelled else { return }
        let waiterID = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if coverageAccountsTask == nil || Task.isCancelled {
                    continuation.resume()
                } else {
                    coverageAccountsWaiters[waiterID] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.coverageAccountsWaiters.removeValue(forKey: waiterID)?.resume()
            }
        }
    }
    func checkCoverageAccounts() {
        guard !preview, futuPluginEnabled, checkAccountCoverage, validPort else { return }
        coverageAccountsTask?.cancel()
        let checkID = UUID()
        coverageAccountsCheckID = checkID
        checkingCoverageAccounts = true
        coverageAccountError = nil
        let port = configuration.port
        let fetchAccounts = listRealAccounts ?? { try await OpenDClient(port: $0).listRealAccounts(timeout: .seconds(8)) }
        coverageAccountsTask = Task { [weak self] in
            defer {
                if self?.coverageAccountsCheckID == checkID {
                    self?.checkingCoverageAccounts = false
                    self?.coverageAccountsTask = nil
                    self?.coverageAccountsCheckID = nil
                    self?.resumeCoverageAccountsWaiters()
                }
            }
            do {
                let accounts = try await fetchAccounts(port)
                try Task.checkCancellation()
                guard let self, self.coverageAccountsCheckID == checkID else { return }
                self.coverageAccounts = accounts
                self.coverageAccountError = nil
                let wasFaulted = self.connectionFault != nil
                self.lastHandshake = Date()
                self.lastHeartbeatAt = Date()
                self.connectionFault = nil
                self.resetConnectionFaultNotification()
                if wasFaulted || Self.isUncheckedConnectionMessage(self.connectionMessage) {
                    self.connectionMessage = self.connectedOpenDMessage(serverVersion: self.lastHandshakeServerVersion)
                }
                let currentValid = self.coverageAccountID.map { id in accounts.contains(where: { $0.id == id }) } ?? false
                if !currentValid {
                    let cancelInFlight = !self.awaitingCoverageAccountsForRefresh
                    let allFundsKnown = accounts.allSatisfy { $0.hasAssets != nil }
                    let funded = accounts.filter { $0.hasAssets == true }
                    if accounts.count == 1, let only = accounts.first {
                        self.setCoverageAccountID(only.id, cancelInFlightRefresh: cancelInFlight)
                    } else if allFundsKnown, funded.count == 1, let onlyFunded = funded.first {
                        self.setCoverageAccountID(onlyFunded.id, cancelInFlightRefresh: cancelInFlight)
                    } else if self.coverageAccountID != nil {
                        self.setCoverageAccountID(nil, cancelInFlightRefresh: cancelInFlight)
                    }
                }
            } catch is CancellationError {
            } catch {
                if self?.coverageAccountsCheckID == checkID {
                    self?.coverageAccountError = error.localizedDescription
                }
            }
        }
    }
    func refreshOpenDInstallation() {
        openDInstallation = OpenDInstallation.detect(customPath: futuPlugin.customAppPath)
        openDRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "cn.futu.FutuOpenDGUI").isEmpty
    }
    func setCustomOpenDAppPath(_ path: String) {
        guard !preview else { return }
        guard OpenDInstallation.inspect(appPath: path) != nil else {
            openDInstallError = "所选应用不是有效的 Futu / moomoo OpenD 应用包"
            return
        }
        openDInstallError = nil
        var plugins = configuration.effectivePlugins
        plugins.futuOpenD.customAppPath = path
        configuration.plugins = plugins
        save()
        refreshOpenDInstallation()
    }
    func checkLatestOpenDRelease() {
        guard !checkingOpenDRelease, !preview else { return }
        checkingOpenDRelease = true
        openDReleaseError = nil
        openDReleaseTask = Task {
            defer { checkingOpenDRelease = false; openDReleaseTask = nil }
            do {
                let info = try await OpenDInstaller.checkLatestRelease()
                try Task.checkCancellation()
                openDLatestRelease = info
            } catch is CancellationError {
            } catch {
                openDReleaseError = error.localizedDescription
            }
        }
    }
    func startOpenDInstall() {
        guard !installingOpenD, !preview else { return }
        installingOpenD = true
        openDInstallError = nil
        openDInstallLogs = []
        openDInstallStartedAt = Date()
        openDInstallProgress = OpenDInstallProgress(step: 1, title: "解析富途官方最新版本…", detail: OpenDReleaseInfo.officialRedirectURL.absoluteString, fraction: 0.02)
        openDInstallTask = Task { [weak self] in
            defer {
                self?.installingOpenD = false
                self?.openDInstallTask = nil
            }
            guard let self else { return }
            do {
                let release: OpenDReleaseInfo
                if let cached = self.openDLatestRelease {
                    release = cached
                } else {
                    release = try await OpenDInstaller.checkLatestRelease()
                    self.openDLatestRelease = release
                }
                let installed = try await OpenDInstaller.install(
                    release: release,
                    onProgress: { [weak self] progress in
                        Task { @MainActor in self?.openDInstallProgress = progress }
                    },
                    onLog: { [weak self] line in
                        Task { @MainActor in self?.openDInstallLogs.append(line) }
                    }
                )
                try Task.checkCancellation()
                var plugins = self.configuration.effectivePlugins
                plugins.futuOpenD.customAppPath = installed.path
                self.configuration.plugins = plugins
                self.save()
                self.refreshOpenDInstallation()
                self.connectionFault = nil
                self.connectionMessage = "安装完成 · 请打开官方 OpenD 登录"
            } catch {
                if Self.isOpenDInstallCancellation(error, taskCancelled: Task.isCancelled) {
                    self.openDInstallLogs.append("安装已取消")
                } else {
                    self.openDInstallError = error.localizedDescription
                    self.openDInstallLogs.append("失败：\(error.localizedDescription)")
                }
            }
        }
    }
    static func isOpenDInstallCancellation(_ error: Error, taskCancelled: Bool) -> Bool {
        if taskCancelled || error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }
    func cancelOpenDInstall() { openDInstallTask?.cancel() }
    func launchOpenDApp() {
        guard !preview else { return }
        guard let path = openDInstallation?.path else { return }
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, _ in
            Task { @MainActor in self?.refreshOpenDInstallation() }
        }
    }
    func mainWindowDidClose() {
        guard !preview else { return }
        guard preferences.keepInMenuBarOnClose else {
            terminateApp()
            return
        }
        guard !preferences.closeReminderShown else { return }
        var pref = preferences; pref.closeReminderShown = true; setPreferences(pref)
        let alert = NSAlert(); alert.messageText = "Lynx 会留在菜单栏"
        alert.informativeText = "点击菜单栏中的 Lynx 图标可以重新打开窗口。你可以在「设置」的「启动与窗口」中关闭此功能。"
        alert.addButton(withTitle: "知道了"); alert.runModal()
    }
    func addStock(code: String) throws { try insertStock(WatchStock(market: market, code: code)) }
    func insertStock(_ stock: WatchStock) throws {
        guard canSave else { return }
        guard !configuration.stocks.contains(where: { $0.id == stock.id }) else { return }
        configuration.stocks.append(stock); invalidate(stock.market); save()
    }
    func resolveAndAdd(_ query: String, market: Market) async throws -> WatchStock {
        guard canSave else { throw AnalysisError.message(storageError ?? "配置文件已损坏，暂不修改") }
        guard futuPluginEnabled else { throw AnalysisError.message("富途 / moomoo 插件未启用，请先在数据源页启用") }
        let stock = try await resolve(configuration.port, market, query)
        try Task.checkCancellation()
        try insertStock(stock)
        if let storageError { throw AnalysisError.message(storageError) }
        return stock
    }
    func addConfiguredStock(query: String, market: Market, csp: StrategySettings, cc: StrategySettings) async throws -> WatchStock {
        guard canSave else { throw AnalysisError.message(storageError ?? "配置文件已损坏，暂不修改") }
        var preparedCSP = csp.enabled ? csp : StrategySettings()
        var preparedCC = cc.enabled ? cc : StrategySettings()
        if preparedCSP.minDTE.isEmpty { preparedCSP.minDTE = String(market.defaultMinDTE) }
        if preparedCSP.maxDTE.isEmpty { preparedCSP.maxDTE = String(market.defaultMaxDTE) }
        if preparedCC.minDTE.isEmpty { preparedCC.minDTE = String(market.defaultMinDTE) }
        if preparedCC.maxDTE.isEmpty { preparedCC.maxDTE = String(market.defaultMaxDTE) }
        if preparedCSP.enabled, let err = preparedCSP.validationMessage(for: .csp) { throw AnalysisError.message("CSP：\(err)") }
        if preparedCC.enabled && preparedCC.minStrike.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw AnalysisError.message("CC：请填写最低行权价")
        }
        if preparedCC.enabled, let err = preparedCC.validationMessage(for: .cc) { throw AnalysisError.message("CC：\(err)") }

        var stock: WatchStock
        if preview {
            stock = try WatchStock(market: market, code: query)
        } else {
            guard futuPluginEnabled else { throw AnalysisError.message("富途 / moomoo 插件未启用，请先在数据源页启用") }
            stock = try await resolve(configuration.port, market, query)
            try Task.checkCancellation()
        }
        stock.csp = preparedCSP
        stock.cc = preparedCC
        guard !configuration.stocks.contains(where: { $0.id == stock.id }) else {
            throw AnalysisError.message("\(stock.code) 已在关注列表中")
        }
        try insertStock(stock)
        if let storageError { throw AnalysisError.message(storageError) }
        return stock
    }
    func removeStock(_ id: String) {
        if let stock = configuration.stocks.first(where: { $0.id == id }) {
            configuration.stocks.removeAll { $0.id == id }; invalidate(stock.market); save()
            if !preview && canSave {
                BrokerScanner.pruneHistoryCache(at: historyCacheURL, keeping: Set(configuration.stocks.map(\.id)))
            }
        }
    }
    func settings(stockID: String, strategy: Strategy) -> Binding<StrategySettings> {
        Binding { self.configuration.stocks.first(where: { $0.id == stockID })?[strategy] ?? StrategySettings() }
        set: { value in
            guard let index = self.configuration.stocks.firstIndex(where: { $0.id == stockID }) else { return }
            self.configuration.stocks[index][strategy] = value
            self.invalidate(self.configuration.stocks[index].market); self.save()
        }
    }
    func invalidate(_ market: Market) {
        records[market.rawValue, default: MarketRecord()].invalidate()
        cancelInFlightRefresh()
    }
    func setFutuPluginEnabled(_ enabled: Bool) {
        var plugins = configuration.effectivePlugins
        guard plugins.futuOpenD.enabled != enabled else { return }
        plugins.futuOpenD.enabled = enabled
        plugins.futuOpenD.port = configuration.port
        configuration.plugins = plugins
        connectionFault = nil
        if !enabled {
            cancelPortEditing()
            cancelHeartbeat()
            resetConnectionFaultNotification()
            cancelInFlightRefresh()
            cancelCheck()
            cancelCoverageAccounts()
            lastHandshake = nil
            connectionMessage = "富途 / moomoo 插件已停用"
        } else {
            connectionMessage = "插件已启用，尚未检查 OpenD"
        }
        Market.allCases.forEach(invalidate)
        save()
        if enabled && started {
            probeConnectionInBackground(minInterval: 0)
        }
    }
    func beginPortEditing() {
        guard futuPluginEnabled, !checking, !refreshing else { return }
        portText = String(configuration.port)
        isEditingPort = true
    }
    func cancelPortEditing() {
        portText = String(configuration.port)
        isEditingPort = false
    }
    func commitPortEditing() {
        let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = UInt16(trimmed), port > 0 else { return }
        let changed = configuration.port != port
        portText = String(port)
        savePort()
        isEditingPort = false
        if changed && started {
            probeConnectionInBackground(minInterval: 0)
        }
    }
    func savePort() {
        let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = UInt16(trimmed), port > 0, configuration.port != port else { return }
        portText = String(port)
        configuration.port = port
        var plugins = configuration.effectivePlugins
        plugins.futuOpenD.port = port
        configuration.plugins = plugins
        lastHandshake = nil
        lastHeartbeatAt = nil
        resetConnectionFaultNotification()
        connectionFault = nil
        connectionMessage = "端口已更改，尚未检查"
        cancelCoverageAccounts()
        coverageAccounts = []
        coverageAccountError = nil
        cancelHeartbeat(); cancelCheck(); Market.allCases.forEach(invalidate); save()
    }
    var validPort: Bool {
        let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        return UInt16(trimmed).map { $0 > 0 } ?? false
    }
    /// Reports configuration persistence only; result-history failures are separate.
    @discardableResult func save(persistResults: Bool = true) -> Bool {
        guard !preview else { return true }
        guard canSave else { return false }
        do { try file.save(configuration); storageError = nil }
        catch { storageError = "配置尚未保存：\(error.localizedDescription)"; return false }
        if persistResults { saveResults() }
        return true
    }
    func saveResults() {
        guard !preview, canSave, canSaveResults else { return }
        do {
            try FileManager.default.createDirectory(at: resultsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(SavedResults(configuration: configuration, markets: records)).write(to: resultsURL, options: .atomic)
            historyError = nil
        } catch { historyError = "结果尚未保存：\(error.localizedDescription)" }
    }
    func setPreferences(_ value: Preferences) {
        guard (try? value.validate()) != nil else { return }
        let old = preferences
        configuration.preferences = value
        if old.appearance != value.appearance { applyAppearance(value.appearance) }
        save()
        if (!old.recommendationNotifications && value.recommendationNotifications) || (!old.connectionNotifications && value.connectionNotifications) {
            requestNotifications()
        }
    }
    func preference<T>(_ key: WritableKeyPath<Preferences, T>) -> Binding<T> {
        Binding { self.preferences[keyPath: key] } set: { value in var pref = self.preferences; pref[keyPath: key] = value; self.setPreferences(pref) }
    }
    func showToast(_ message: String, tone: FeedbackTone = .success) {
        toastTask?.cancel()
        toastTone = tone
        toastMessage = message
        toastTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2.2)) } catch { return }
            guard let self, self.toastMessage == message else { return }
            self.toastMessage = nil
            self.toastTask = nil
        }
    }
    func resetAutoUpdatePreferences() {
        var pref = preferences
        pref.resetAutoUpdatePreferences()
        setPreferences(pref)
    }
    var updateCheckLabel: String {
        if case .failed = updateState { return "重新检查" }
        return "检查更新"
    }
    var isUpdatingApp: Bool {
        switch updateState {
        case .checking, .available, .downloading, .installing: return true
        default: return false
        }
    }
    private var updateStagingRoot: URL {
        file.url.deletingLastPathComponent().appendingPathComponent("updates", isDirectory: true)
    }
    private var updateScheduleURL: URL { updateStagingRoot.appendingPathComponent("check.json") }

    private func loadUpdateSchedule(now: Date) {
        guard let data = try? Data(contentsOf: updateScheduleURL),
              let saved = try? JSONDecoder().decode(AppUpdateSchedule.self, from: data) else { return }
        updateSchedule = saved
        if let retry = saved.retryAt, retry > now {
            updateState = .failed("上次更新未完成，稍后将自动重试。")
        } else if saved.checkedVersion != currentAppVersion {
            // A staged app cannot be installed from cached metadata after relaunch.
            updateSchedule.lastSuccess = nil
        } else if let checked = saved.lastSuccess, saved.retryAt == nil, !saved.isDue(at: now) {
            updateState = .upToDate(checkedAt: checked)
        }
    }

    private func saveUpdateSchedule() {
        do {
            try FileManager.default.createDirectory(at: updateStagingRoot, withIntermediateDirectories: true)
            try JSONEncoder().encode(updateSchedule).write(to: updateScheduleURL, options: .atomic)
        } catch {
            // Persistence is best effort. The in-memory schedule remains in effect.
            NSLog("Lynx 更新检查时间无法保存：%@", error.localizedDescription)
        }
    }

    func checkForAppUpdatesInBackgroundIfDue(now: Date? = nil) {
        checkForAppUpdates(manual: false, now: now)
    }
    func checkForAppUpdates(manual: Bool = true, now: Date? = nil) {
        let startedAt = now ?? Date()
        guard !preview, !sleeping, !isUpdatingApp, manual || updateSchedule.isDue(at: startedAt) else { return }
        let previousState = updateState
        updateState = .checking
        let version = currentAppVersion
        let stagingRoot = updateStagingRoot
        let runID = UUID()
        appUpdateRunID = runID
        let checkFn = discoverAppUpdate
        let downloadFn = downloadAppUpdate ?? { release, root, progress in
            try await AppUpdater.downloadAndStage(release: release, stagingRoot: root, onProgress: progress)
        }
        appUpdateTask = Task { [weak self] in
            defer {
                if self?.appUpdateRunID == runID {
                    self?.appUpdateTask = nil
                    self?.appUpdateRunID = nil
                }
            }
            guard let self else { return }
            let previousSchedule = self.updateSchedule
            defer {
                if self.updateSchedule != previousSchedule { self.saveUpdateSchedule() }
            }
            do {
                let discovery = try await checkFn(version, previousSchedule.apiBlockedUntil, startedAt)
                try Task.checkCancellation()
                self.updateSchedule.apiBlockedUntil = discovery.apiBlockedUntil
                guard let release = discovery.release else {
                    self.stagedUpdate = nil
                    let checkedAt = now ?? Date()
                    self.updateSchedule.succeeded(at: checkedAt, currentVersion: version)
                    self.updateState = .upToDate(checkedAt: checkedAt)
                    return
                }
                if let existing = self.stagedUpdate,
                   existing.release.version == release.version,
                   FileManager.default.fileExists(atPath: existing.stagedAppURL.path) {
                    self.updateSchedule.succeeded(at: now ?? Date(), currentVersion: nil)
                    self.updateState = .readyToInstall(existing)
                    return
                }
                self.updateState = .available(release)
                let staged = try await downloadFn(release, stagingRoot) { [weak self] fraction, detail in
                    Task { @MainActor in
                        guard let self, self.appUpdateRunID == runID else { return }
                        switch self.updateState {
                        case .available, .downloading:
                            self.updateState = .downloading(release: release, fraction: fraction, detail: detail)
                        default:
                            break
                        }
                    }
                }
                try Task.checkCancellation()
                self.stagedUpdate = staged
                self.updateSchedule.succeeded(at: now ?? Date(), currentVersion: nil)
                self.updateState = .readyToInstall(staged)
            } catch {
                if Self.isOpenDInstallCancellation(error, taskCancelled: Task.isCancelled) {
                    self.updateState = previousState
                    return
                }
                if let failure = error as? AppUpdateDiscoveryError {
                    self.updateSchedule.apiBlockedUntil = failure.apiBlockedUntil
                }
                let issue: AppUpdateSchedule.Issue
                if case .checking = self.updateState {
                    issue = .service
                } else {
                    issue = error is URLError ? .download : .package
                }
                self.updateSchedule.failed(at: now ?? Date(), issue: issue)
                self.updateState = .failed(error.localizedDescription)
            }
        }
    }
    @discardableResult
    func installStagedUpdateNow() -> Bool {
        guard !preview, case let .readyToInstall(staged) = updateState else { return false }
        let target = appBundleURL
        let relaunchArgs = relaunchArguments
        let installer = installAppUpdate ?? { stagedURL, targetURL in
            try AppUpdater.scheduleReplaceAndRelaunch(
                stagedAppURL: stagedURL,
                targetAppURL: targetURL,
                relaunchArguments: relaunchArgs
            )
        }
        do {
            try installer(staged.stagedAppURL, target)
            updateState = .installing(version: staged.release.version)
            terminateApp()
            return true
        } catch {
            updateState = .failed(error.localizedDescription)
            return false
        }
    }
    @discardableResult
    func evaluateIdleAutoUpdate(now: Date = Date(), timeZone: TimeZone = .current) -> Bool {
        guard case .readyToInstall = updateState else { return false }
        let hasActiveTasks = refreshing || installingDayuFilings || installingOpenD || checking || checkingCoverageAccounts || isEditingPort || isAddingStock || showingOnboarding || sleeping || isUpdatingApp
        let eligible = installAppUpdate != nil || ((try? AppUpdater.validateInstallTarget(bundleURL: appBundleURL)) != nil)
        guard AutoUpdatePolicy.shouldAutoInstall(
            enabled: preferences.autoInstallUpdatesOnIdle,
            preview: preview,
            canSave: canSave,
            hasStagedUpdate: stagedUpdate != nil,
            idleSeconds: idleSecondsProvider(),
            hasActiveTasks: hasActiveTasks,
            window: preferences.autoUpdateWindow,
            installTargetEligible: eligible,
            now: now,
            timeZone: timeZone
        ) else {
            return false
        }
        return installStagedUpdateNow()
    }
    func setLogin(_ enabled: Bool) {
        guard !preview else { return }
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLogin = SMAppService.mainApp.status == .enabled
            if enabled && !launchAtLogin { integrationMessage = "登录启动等待系统设置批准" }
        } catch { integrationMessage = "登录启动未生效：\(error.localizedDescription)" }
    }
    func requestNotifications() {
        guard !preview, Bundle.main.bundleIdentifier != nil else { return }
        Task {
            do { notificationStatus = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) ? "已允许" : "系统未授权；可在系统设置中更改" }
            catch { notificationStatus = "权限申请失败：\(error.localizedDescription)" }
        }
    }
    func notify(_ title: String, market: Market, page: Page) {
        guard !preview, Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent(); content.title = title; content.body = "打开 Lynx 查看详情"
        content.userInfo = ["market": market.rawValue, "page": page.rawValue]
        Task {
            do { try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) }
            catch { notificationStatus = "通知未发送：\(error.localizedDescription)" }
        }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let market = response.notification.request.content.userInfo["market"] as? String
        let page = response.notification.request.content.userInfo["page"] as? String
        await MainActor.run {
            self.page = page.flatMap(Page.init(rawValue:)) ?? .options
            self.market = market.flatMap(Market.init(rawValue:)) ?? .us
            self.openMainWindow?()
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first(where: { $0.title == "Lynx" })?.makeKeyAndOrderFront(nil)
        }
    }
    func refresh(manual: Bool = true, now: Date = Date()) {
        guard !preview, !sleeping, !refreshing, !checking, canSave else { return }
        guard futuPluginEnabled else {
            if manual { progress = "富途 / moomoo 插件未启用，请在数据源页启用" }
            return
        }
        let interval = preferences.refreshMinutes
        guard manual || interval > 0 else { return }
        let markets = Market.allCases.filter { market in
            guard configuration.stocks.contains(where: { $0.market == market && ($0.csp.enabled || $0.cc.enabled) }) else { return false }
            return manual || record(market).lastAttempt.map { now.timeIntervalSince($0) >= Double(interval * 60) } ?? true
        }
        guard !markets.isEmpty else {
            if manual { progress = "在监控配置页启用 CSP 或 CC 后刷新" }
            return
        }
        if isEditingPort { cancelPortEditing() }
        cancelHeartbeat()
        let runID = UUID()
        refreshRunID = runID
        refreshing = true
        refreshTask = Task {
            defer {
                if self.refreshRunID == runID {
                    self.awaitingCoverageAccountsForRefresh = false
                    self.refreshing = false
                    self.refreshTask = nil
                    self.refreshRunID = nil
                    self.progress = ""
                    self.saveResults()
                }
            }
            if configuration.effectivePlugins.futuOpenD.checkAccountCoverage, coverageAccountsTask != nil {
                awaitingCoverageAccountsForRefresh = true
                progress = "正在识别实盘账户…"
                await waitForCoverageAccounts()
                awaitingCoverageAccountsForRefresh = false
                if Task.isCancelled { return }
            }
            let config = configuration
            guard config.effectivePlugins.futuOpenD.enabled else { return }
            let retainedStockIDs = Set(config.stocks.map(\.id))
            scanLogger.log(
                level: .info,
                event: "scan.start",
                message: "开始刷新行情",
                details: [
                    "trigger": manual ? "manual" : "scheduled",
                    "markets": markets.map(\.rawValue).joined(separator: ","),
                    "stockCount": String(config.stocks.count),
                    "port": String(config.port),
                    "checkAccountCoverage": String(config.effectivePlugins.futuOpenD.checkAccountCoverage)
                ]
            )
            for market in markets {
                if Task.isCancelled { break }
                records[market.rawValue, default: MarketRecord()].lastAttempt = now
                progress = "正在刷新\(market.title)…"
                let marketStartedAt = Date()
                do {
                    let marketStocks = config.stocks.filter { $0.market == market }
                    let outcome: ScanOutcome
                    if let customScan = scan {
                        outcome = try await customScan(config.port, market, marketStocks)
                    } else {
                        let pluginCfg = config.effectivePlugins.futuOpenD
                        outcome = try await BrokerScanner(
                            port: config.port,
                            historyCacheURL: preview ? nil : historyCacheURL
                        ).scan(
                            market: market,
                            stocks: marketStocks,
                            defaults: config.effectiveMarketDefaults(for: market),
                            checkAccountCoverage: pluginCfg.checkAccountCoverage,
                            preferredAccID: pluginCfg.coverageAccountID.flatMap(UInt64.init),
                            retainedStockIDs: retainedStockIDs
                        )
                    }
                    try Task.checkCancellation()
                    guard config.port == configuration.port,
                          config.effectivePlugins.futuOpenD == configuration.effectivePlugins.futuOpenD,
                          config.marketDefaults == configuration.marketDefaults,
                          config.stocks == configuration.stocks else { break }
                    let durationMs = max(0, Int(Date().timeIntervalSince(marketStartedAt) * 1000))
                    switch outcome {
                    case .closed(let message):
                        let wasFaulted = connectionFault != nil
                        records[market.rawValue, default: MarketRecord()].message = message
                        records[market.rawValue]?.stale = true
                        liveMarketOpen[market] = (false, Date())
                        lastHandshake = Date()
                        lastHeartbeatAt = Date()
                        resetConnectionFaultNotification()
                        connectionFault = nil
                        if wasFaulted || Self.isUncheckedConnectionMessage(connectionMessage) {
                            connectionMessage = connectedOpenDMessage(serverVersion: lastHandshakeServerVersion)
                        }
                        scanLogger.log(
                            level: .info,
                            event: "scan.finish",
                            market: market,
                            message: message,
                            details: [
                                "outcome": "closed",
                                "durationMs": String(durationMs),
                                "stockCount": String(marketStocks.count)
                            ]
                        )
                    case .result(let result):
                        if let failure = result.connectionFailure {
                            connectionFailed(failure, market: market)
                            scanLogger.log(
                                level: .error,
                                event: "scan.finish",
                                market: market,
                                message: failure,
                                details: [
                                    "outcome": "connection_failure",
                                    "durationMs": String(durationMs),
                                    "stockCount": String(marketStocks.count)
                                ]
                            )
                        } else {
                            let changed = records[market.rawValue, default: MarketRecord()].accept(result)
                            let candidateCount = result.stocks.reduce(0) { $0 + $1.candidates.count }
                            let incompleteRows = result.stocks.filter(\.incomplete)
                            let wasFaulted = connectionFault != nil
                            liveMarketOpen[market] = (true, Date())
                            lastHandshake = Date()
                            lastHeartbeatAt = Date()
                            resetConnectionFaultNotification()
                            connectionFault = nil
                            if wasFaulted || Self.isUncheckedConnectionMessage(connectionMessage) {
                                connectionMessage = connectedOpenDMessage(serverVersion: lastHandshakeServerVersion)
                            }
                            var details: [String: String] = [
                                "outcome": result.complete ? "success" : "incomplete",
                                "durationMs": String(durationMs),
                                "stockCount": String(marketStocks.count),
                                "candidateCount": String(candidateCount),
                                "incompleteCount": String(incompleteRows.count)
                            ]
                            if !changed.isEmpty {
                                details["changedStrategies"] = changed.map(\.rawValue).joined(separator: ",")
                            }
                            if !incompleteRows.isEmpty {
                                let summary = incompleteRows.prefix(6).map { row in
                                    let reason = row.reasons.prefix(2).joined(separator: "; ")
                                    return "\(row.stock.id)(\(row.strategy.rawValue)): \(reason.isEmpty ? "数据不完整" : reason)"
                                }.joined(separator: " | ")
                                details["incompleteReasons"] = String(summary.prefix(600))
                            }
                            scanLogger.log(
                                level: result.complete ? .info : .warn,
                                event: "scan.finish",
                                market: market,
                                message: result.complete ? "刷新成功" : "数据不完整",
                                details: details
                            )
                            if preferences.recommendationNotifications {
                                for strategy in changed { notify("\(market.title) \(strategy.rawValue) 前三推荐已变化", market: market, page: .options) }
                            }
                        }
                    }
                } catch is CancellationError {
                    let durationMs = max(0, Int(Date().timeIntervalSince(marketStartedAt) * 1000))
                    records[market.rawValue, default: MarketRecord()].stale = true
                    records[market.rawValue]?.message = "刷新已取消 · 保留历史结果"
                    scanLogger.log(
                        level: .warn,
                        event: "scan.finish",
                        market: market,
                        message: "刷新已取消",
                        details: ["outcome": "cancelled", "durationMs": String(durationMs)]
                    )
                    break
                } catch {
                    let durationMs = max(0, Int(Date().timeIntervalSince(marketStartedAt) * 1000))
                    connectionFailed(error.localizedDescription, market: market)
                    scanLogger.log(
                        level: .error,
                        event: "scan.finish",
                        market: market,
                        message: error.localizedDescription,
                        details: ["outcome": "error", "durationMs": String(durationMs)]
                    )
                }
            }
        }
    }
    func connectionFailed(_ message: String, market: Market) {
        var value = record(market); value.stale = true; value.message = message
        if preferences.connectionNotifications && !connectionFaultNotified && !value.faultNotified {
            notify("\(market.title)行情连接异常", market: market, page: .plugins)
            value.faultNotified = true
            connectionFaultNotified = true
        }
        records[market.rawValue] = value
        lastHandshake = nil
        connectionFault = message
        connectionMessage = message
    }
    func checkConnection() {
        guard !isEditingPort, !checking, !refreshing, validPort, !preview else { return }
        guard futuPluginEnabled else {
            connectionFault = nil
            connectionMessage = "富途 / moomoo 插件已停用"
            return
        }
        cancelHeartbeat(); savePort(); let port = configuration.port; let runID = UUID(); checkRunID = runID; checking = true; connectionFault = nil; connectionMessage = "正在检查本机 OpenD…"
        checkTask = Task {
            defer {
                if self.checkRunID == runID {
                    self.checking = false
                    self.checkTask = nil
                    self.checkRunID = nil
                }
            }
            do {
                let report = try await OpenDClient(port: port).probe(timeout: .seconds(8)); try Task.checkCancellation()
                guard self.checkRunID == runID, self.futuPluginEnabled, self.configuration.port == port else { return }
                lastHandshake = report.checkedAt
                lastHandshakeServerVersion = report.serverVersion
                lastHeartbeatAt = Date()
                resetConnectionFaultNotification()
                connectionFault = nil
                refreshOpenDInstallation()
                connectionMessage = connectedOpenDMessage(serverVersion: report.serverVersion)
                scanLogger.log(
                    level: .info,
                    event: "connection.check",
                    message: "OpenD 握手成功",
                    details: ["port": String(port), "serverVersion": String(report.serverVersion)]
                )
            } catch is CancellationError {
                if self.checkRunID == runID, self.futuPluginEnabled { connectionMessage = "检查已取消" }
            }
            catch {
                guard self.checkRunID == runID, self.futuPluginEnabled, self.configuration.port == port else { return }
                lastHandshake = nil
                lastHeartbeatAt = Date()
                connectionFault = error.localizedDescription
                connectionMessage = error.localizedDescription
                scanLogger.log(
                    level: .error,
                    event: "connection.check",
                    message: error.localizedDescription,
                    details: ["port": String(port)]
                )
            }
        }
    }
    func cancelCheck() {
        checkRunID = nil
        checkTask?.cancel()
        checkTask = nil
        checking = false
    }
}
