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

struct RunningOpenDApp: Equatable, Sendable {
    let bundleIdentifier: String?
    let bundleURL: URL?
    let executableURL: URL?
    let isTerminated: Bool
}

struct OpenDLaunchGrace: Equatable {
    let token: UUID
    let targetPath: String
    let startedAt: Date
}

enum OpenDConnectionWaitPhase: Equatable {
    case none
    case starting
}

enum OpenDConnectionDiagnosis: Equatable {
    case cliMisinstalled(message: String)
    case refused(OpenDConnectionRefusedContext, message: String)
    case other(message: String)

    var message: String {
        switch self {
        case .cliMisinstalled(let msg), .refused(_, let msg), .other(let msg):
            return msg
        }
    }

    var refusedContext: OpenDConnectionRefusedContext? {
        if case .refused(let ctx, _) = self { return ctx }
        return nil
    }
}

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
    private(set) var refreshTask: Task<Void, Never>?
    private var refreshRunID: UUID?
    private var heartbeatTask: Task<Void, Never>?
    private var heartbeatRunID: UUID?
    private var timerTask: Task<Void, Never>?
    private var openDReleaseTask: Task<Void, Never>?
    private var openDInstallTask: Task<Void, Never>?
    private var openDInstallRunID: UUID?
    private var openDLaunchGrace: OpenDLaunchGrace?
    private var activeLaunchToken: UUID?
    private var lastDetectedOpenDNormalizedPath: String?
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
    var runningApplicationsProvider: () -> [RunningOpenDApp] = {
        NSWorkspace.shared.runningApplications.map {
            RunningOpenDApp(
                bundleIdentifier: $0.bundleIdentifier,
                bundleURL: $0.bundleURL,
                executableURL: $0.executableURL,
                isTerminated: $0.isTerminated
            )
        }
    }
    var openDInstallSearchPaths: [String]?
    private var customNowProvider: (() -> Date)?
    var nowProvider: () -> Date {
        get { customNowProvider ?? Date.init }
        set { customNowProvider = newValue }
    }
    private func evaluationTime(explicitNow: Date?) -> Date {
        if let customNowProvider { return customNowProvider() }
        return explicitNow ?? Date()
    }
    var openApplication: ((URL, @escaping @Sendable (Error?) -> Void) -> Void)?
    var checkLatestOpenDReleaseRunner: (@Sendable () async throws -> OpenDReleaseInfo)?
    var installOpenDRunner: (@Sendable (
        OpenDReleaseInfo,
        (@Sendable (URL) async -> Bool)?,
        @escaping @Sendable (OpenDInstallProgress) -> Void,
        @escaping @Sendable (String) -> Void
    ) async throws -> OpenDInstallation)?
    var installOpenDOutcomeRunner: (@Sendable (
        OpenDReleaseInfo,
        (@Sendable (URL) async -> Bool)?,
        @escaping @Sendable (OpenDInstallProgress) -> Void,
        @escaping @Sendable (String) -> Void
    ) async throws -> OpenDInstallOutcome)?
    var notificationSink: ((String, Market, Page) -> Void)?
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
    static let openDLaunchGraceWindow: TimeInterval = 15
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
        if openDLatestRelease == nil && (openDInstallation == nil || openDInstallation?.product == .futu) {
            checkLatestOpenDRelease()
        }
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
    var canCompareFutuRelease: Bool {
        openDInstallation?.supportsFutuOfficialUpdate == true
    }
    var openDUpdateAvailable: Bool {
        guard let installed = openDInstallation, installed.supportsFutuOfficialUpdate,
              let latest = openDLatestRelease else { return false }
        return OpenDInstaller.isNewer(remote: latest.version, than: installed.version)
    }
    var canStartFutuOpenDInstall: Bool {
        guard !preview, futuPluginEnabled, !installingOpenD else { return false }
        guard let installed = openDInstallation else { return true }
        if installed.needsFutuGUIReinstall { return true }
        guard installed.supportsFutuOfficialUpdate else { return false }
        if let latest = openDLatestRelease {
            return OpenDInstaller.isNewer(remote: latest.version, than: installed.version)
        }
        return true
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
    var effectiveOpenDConnectionMessage: String {
        if preview { return "界面预览 · 离线数据" }
        if !futuPluginEnabled { return "富途 / moomoo 插件已停用" }
        if connectionFault != nil { return connectionMessage }
        if isOpenDConnected {
            return Self.isUncheckedConnectionMessage(connectionMessage)
                ? "OpenD 已连接"
                : connectionMessage
        }
        if openDWaitPhase == .starting {
            return "OpenD 启动中 · 正在等待端口就绪"
        }
        if connectionMessage == "OpenD 启动中 · 正在等待端口就绪" {
            return "尚未检查 OpenD"
        }
        return connectionMessage
    }

    var openDStatusDisplay: (text: String, tone: MenuBarPresentation.Tone) {
        if preview { return ("界面预览 · 离线数据", .neutral) }
        if installingOpenD { return ("正在安装 OpenD…", .accent) }
        if !futuPluginEnabled { return ("OpenD 插件已停用", .neutral) }
        if openDInstallation == nil { return ("OpenD 未安装", .neutral) }
        if let installed = openDInstallation, installed.isCLI {
            return installed.needsFutuGUIReinstall
                ? ("OpenD 为命令行版，需重装图形版", .error)
                : ("检测到 moomoo 命令行版，请改选图形版", .error)
        }
        if checking { return ("正在检查本机 OpenD…", .accent) }
        if connectionFault != nil { return (effectiveOpenDConnectionMessage, .error) }
        if isOpenDConnected { return (effectiveOpenDConnectionMessage, .success) }
        return (effectiveOpenDConnectionMessage, .warning)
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
    func systemWillSleep() {
        sleeping = true
        invalidateLaunchGraceAndToken()
        cancelInFlightRefresh(); cancelCheck(); cancelHeartbeat(); appUpdateTask?.cancel(); cancelDayuForSleep()
    }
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
            || text == "OpenD 启动中 · 正在等待端口就绪"
    }

    static func normalizedAppPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private var normalizedCurrentOpenDPath: String? {
        openDInstallation.map { Self.normalizedAppPath($0.path) }
    }

    private static func installationSnapshotChanged(_ lhs: OpenDInstallation?, _ rhs: OpenDInstallation?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return false
        case let (.some(a), .some(b)):
            return normalizedAppPath(a.path) != normalizedAppPath(b.path)
                || a.version != b.version
                || a.bundleIdentifier != b.bundleIdentifier
                || a.executableName != b.executableName
                || a.product != b.product
                || a.variant != b.variant
        default:
            return true
        }
    }

    private func clearLaunchGrace() {
        invalidateLaunchGraceAndToken()
    }

    private func invalidateLaunchGraceAndToken() {
        openDLaunchGrace = nil
        activeLaunchToken = nil
        if connectionMessage == "OpenD 启动中 · 正在等待端口就绪" {
            connectionMessage = "尚未检查 OpenD"
        }
    }

    var openDWaitPhase: OpenDConnectionWaitPhase {
        guard futuPluginEnabled, !preview, connectionFault == nil, !isOpenDConnected else { return .none }
        guard openDInstallation?.isCLI != true else { return .none }
        return isWithinLaunchGrace(now: nowProvider()) ? .starting : .none
    }

    func isWithinLaunchGrace(now: Date = Date()) -> Bool {
        guard let grace = openDLaunchGrace,
              let currentPath = normalizedCurrentOpenDPath,
              grace.targetPath == currentPath else { return false }
        let elapsed = now.timeIntervalSince(grace.startedAt)
        return elapsed >= 0 && elapsed <= Self.openDLaunchGraceWindow
    }

    func isBundlePathRunning(_ path: String) -> Bool {
        let targetNorm = Self.normalizedAppPath(path)
        let targetURL = URL(fileURLWithPath: targetNorm, isDirectory: true)
        let macOSDir = targetURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        for app in runningApplicationsProvider() where !app.isTerminated {
            if let bundleURL = app.bundleURL,
               Self.normalizedAppPath(bundleURL.path) == targetNorm {
                return true
            }
            if let execURL = app.executableURL {
                let resolvedExec = execURL.resolvingSymlinksInPath().standardizedFileURL
                let execParts = resolvedExec.pathComponents
                let macParts = macOSDir.pathComponents
                if execParts.count > macParts.count && Array(execParts.prefix(macParts.count)) == macParts {
                    return true
                }
            }
        }
        return false
    }

    func classifyConnectionFailure(
        error: Error?,
        fallbackMessage: String,
        port: UInt16,
        now: Date = Date(),
        ignoreLaunchGrace: Bool = false
    ) -> OpenDConnectionDiagnosis {
        refreshOpenDInstallation()
        let isRefused = (error as? OpenDError)?.isConnectionRefused == true
        if isRefused, let installed = openDInstallation, installed.isCLI {
            if installed.needsFutuGUIReinstall {
                let versionSuffix = installed.version.map { "（v\($0)）" } ?? ""
                return .cliMisinstalled(message: "当前安装的 OpenD 为富途命令行版\(versionSuffix)，无法直接启动登录，请点击「重新安装图形版 OpenD」。")
            }
            return .cliMisinstalled(message: "当前选择的 OpenD 为 moomoo 命令行版，不支持直接打开登录，请通过「更改位置…」选择 moomoo 图形版或前往官网下载。")
        }
        if isRefused {
            let context: OpenDConnectionRefusedContext
            if !ignoreLaunchGrace && isWithinLaunchGrace(now: now) {
                context = .starting
            } else if !openDRunning {
                context = .notRunning
            } else {
                context = .portNotReady
            }
            return .refused(context, message: OpenDError.connectionRefusedMessage(port: port, context: context))
        }
        return .other(message: error?.localizedDescription ?? fallbackMessage)
    }

    func probeConnectionInBackground(minInterval: TimeInterval, now: Date? = nil) {
        guard !preview, !sleeping, futuPluginEnabled, openDInstallation != nil,
              !installingOpenD, !isEditingPort, !checking, !refreshing,
              validPort, heartbeatTask == nil else { return }
        let scheduleNow = now ?? nowProvider()
        if minInterval > 0, let last = [lastHeartbeatAt, lastHandshake].compactMap({ $0 }).max(),
           scheduleNow.timeIntervalSince(last) < minInterval {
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
                let evalNow = self.evaluationTime(explicitNow: now)
                let wasFaulted = self.connectionFault != nil
                self.clearLaunchGrace()
                self.lastHandshake = report.checkedAt
                self.lastHandshakeServerVersion = report.serverVersion
                self.lastHeartbeatAt = evalNow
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
                        now: evalNow
                    )
                }
            } catch is CancellationError {
            } catch {
                guard let self, self.heartbeatRunID == runID, self.futuPluginEnabled, !self.sleeping, self.configuration.port == port else { return }
                let evalNow = self.evaluationTime(explicitNow: now)
                let wasConnected = self.lastHandshake != nil
                let preserveDisconnectFault = wasConnected || self.connectionFault != nil
                self.lastHeartbeatAt = evalNow
                let diagnosis = self.classifyConnectionFailure(
                    error: error,
                    fallbackMessage: error.localizedDescription,
                    port: port,
                    now: evalNow,
                    ignoreLaunchGrace: preserveDisconnectFault
                )
                if preserveDisconnectFault {
                    self.lastHandshake = nil
                    self.connectionFault = diagnosis.message
                    self.connectionMessage = diagnosis.message
                    self.scanLogger.log(
                        level: .error,
                        event: "connection.heartbeat",
                        message: diagnosis.message,
                        details: ["port": String(port)],
                        now: evalNow
                    )
                    if self.preferences.connectionNotifications && !self.connectionFaultNotified {
                        self.notify("OpenD 连接异常", market: self.market, page: .plugins)
                        self.connectionFaultNotified = true
                    }
                } else if diagnosis.refusedContext == .starting {
                    self.lastHandshake = nil
                    self.connectionFault = nil
                    self.connectionMessage = "OpenD 启动中 · 正在等待端口就绪"
                } else if diagnosis.refusedContext == .notRunning {
                    self.lastHandshake = nil
                    self.connectionFault = nil
                    self.connectionMessage = "OpenD 未运行 · 请打开并登录"
                } else {
                    self.lastHandshake = nil
                    self.connectionFault = diagnosis.message
                    self.connectionMessage = diagnosis.message
                    self.scanLogger.log(
                        level: .error,
                        event: "connection.heartbeat",
                        message: diagnosis.message,
                        details: ["port": String(port)],
                        now: evalNow
                    )
                    if self.preferences.connectionNotifications && !self.connectionFaultNotified {
                        self.notify("OpenD 连接异常", market: self.market, page: .plugins)
                        self.connectionFaultNotified = true
                    }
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
                self.clearLaunchGrace()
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
        let detected: OpenDInstallation?
        if let customSearch = openDInstallSearchPaths {
            var paths: [String] = []
            if let custom = futuPlugin.customAppPath?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                paths.append(custom)
            }
            paths.append(contentsOf: customSearch)
            detected = OpenDInstallation.detect(searchPaths: paths)
        } else {
            detected = OpenDInstallation.detect(customPath: futuPlugin.customAppPath)
        }
        let newNorm = detected.map { Self.normalizedAppPath($0.path) }
        if lastDetectedOpenDNormalizedPath != newNorm {
            lastDetectedOpenDNormalizedPath = newNorm
            invalidateLaunchGraceAndToken()
        }
        openDInstallation = detected
        if let detected {
            openDRunning = isBundlePathRunning(detected.path)
        } else {
            openDRunning = false
        }
    }
    func setCustomOpenDAppPath(_ path: String) {
        guard !preview else { return }
        guard let inspected = OpenDInstallation.inspect(appPath: path) else {
            openDInstallError = "所选应用不是有效的 Futu / moomoo OpenD 应用包"
            return
        }
        if inspected.isCLI {
            let exec = inspected.executableName ?? "CLI"
            openDInstallError = "所选应用为命令行版 OpenD（\(exec)），不支持直接打开登录，请选择图形版 OpenD 或前往官方渠道重新安装图形版"
            return
        }
        openDInstallError = nil
        let previousNorm = normalizedCurrentOpenDPath
        let newNorm = Self.normalizedAppPath(path)
        if previousNorm != newNorm {
            invalidateLaunchGraceAndToken()
        }
        var plugins = configuration.effectivePlugins
        plugins.futuOpenD.customAppPath = path
        configuration.plugins = plugins
        save()
        refreshOpenDInstallation()
    }
    func checkLatestOpenDRelease() {
        guard !checkingOpenDRelease, !preview else { return }
        refreshOpenDInstallation()
        if let installed = openDInstallation, installed.product != .futu {
            return
        }
        checkingOpenDRelease = true
        openDReleaseError = nil
        let fetchLatest = checkLatestOpenDReleaseRunner ?? { try await OpenDInstaller.checkLatestRelease() }
        openDReleaseTask = Task {
            defer { checkingOpenDRelease = false; openDReleaseTask = nil }
            do {
                let info = try await fetchLatest()
                try Task.checkCancellation()
                openDLatestRelease = info
            } catch is CancellationError {
            } catch {
                openDReleaseError = error.localizedDescription
            }
        }
    }
    private enum InstallStreamEvent: Sendable {
        case progress(OpenDInstallProgress)
        case log(String)
    }
    private func appendInstallLog(_ line: String, runID: UUID) {
        guard openDInstallRunID == runID else { return }
        openDInstallLogs.append(line)
    }
    func startOpenDInstall() {
        guard !preview, futuPluginEnabled, !installingOpenD else { return }
        let previous = openDInstallation
        refreshOpenDInstallation()
        let current = openDInstallation
        if Self.installationSnapshotChanged(previous, current) {
            if let current, current.product != .futu {
                openDInstallError = "检测到当前路径已变更为非富途 OpenD（\(current.path)），已刷新状态并中止富途安装。"
            } else {
                openDInstallError = "检测到本机 OpenD 安装状态已变更，已刷新状态，请确认后再执行安装或更新。"
            }
            return
        }
        guard canStartFutuOpenDInstall else {
            if let current, current.product != .futu {
                openDInstallError = "当前 OpenD 并非富途官方版本（\(current.path)），不支持富途自动安装或更新。"
            } else if let current, current.supportsFutuOfficialUpdate, let latest = openDLatestRelease {
                openDInstallError = "当前已安装的富途图形版 OpenD（\(current.version ?? "未知")）已是最新或高于目标版本（\(latest.version)），无需安装。"
            }
            return
        }
        invalidateLaunchGraceAndToken()
        let runID = UUID()
        openDInstallRunID = runID
        installingOpenD = true
        openDInstallError = nil
        openDInstallLogs = []
        openDInstallStartedAt = Date()
        openDInstallProgress = OpenDInstallProgress(step: 1, title: "解析富途官方最新版本…", detail: OpenDReleaseInfo.officialRedirectURL.absoluteString, fraction: 0.02)
        let fetchLatest = checkLatestOpenDReleaseRunner ?? { try await OpenDInstaller.checkLatestRelease() }
        let runInstallOutcome: @Sendable (
            OpenDReleaseInfo,
            (@Sendable (URL) async -> Bool)?,
            @escaping @Sendable (OpenDInstallProgress) -> Void,
            @escaping @Sendable (String) -> Void
        ) async throws -> OpenDInstallOutcome = installOpenDOutcomeRunner ?? { [installOpenDRunner] release, isRunning, onProgress, onLog in
            if let legacyRunner = installOpenDRunner {
                let installed = try await legacyRunner(release, isRunning, onProgress, onLog)
                return OpenDInstallOutcome(installation: installed, remainingMountedPaths: [])
            }
            return try await OpenDInstaller.installOutcome(
                release: release,
                isTargetRunning: isRunning,
                onProgress: onProgress,
                onLog: onLog
            )
        }
        openDInstallTask = Task { [weak self] in
            defer {
                if self?.openDInstallRunID == runID {
                    self?.installingOpenD = false
                    self?.openDInstallTask = nil
                }
            }
            guard let self else { return }
            let (stream, continuation) = AsyncStream<InstallStreamEvent>.makeStream()
            let consumer = Task { @MainActor [weak self] in
                for await event in stream {
                    guard let self, self.openDInstallRunID == runID else { continue }
                    switch event {
                    case .progress(let progress):
                        self.openDInstallProgress = progress
                    case .log(let line):
                        self.openDInstallLogs.append(line)
                    }
                }
            }
            do {
                let release: OpenDReleaseInfo
                if let cached = self.openDLatestRelease {
                    release = cached
                } else {
                    release = try await fetchLatest()
                    self.openDLatestRelease = release
                }
                // F03: After release fetch, re-probe & compare full installation snapshot against entry snapshot AND block downgrading Futu GUI.
                self.refreshOpenDInstallation()
                let postFetchInstallation = self.openDInstallation
                if Self.installationSnapshotChanged(previous, postFetchInstallation) {
                    continuation.finish()
                    await consumer.value
                    guard self.openDInstallRunID == runID else { return }
                    let msg: String
                    if let postFetchInstallation, postFetchInstallation.product != .futu {
                        msg = "查询最新版本期间检测到非富途 OpenD（\(postFetchInstallation.path)），已刷新状态并中止富途安装。"
                    } else {
                        msg = "查询最新版本期间检测到本机 OpenD 安装状态已变更，已刷新状态，请确认后再执行安装或更新。"
                    }
                    self.openDInstallError = msg
                    self.appendInstallLog(msg, runID: runID)
                    return
                }
                if let installedGUI = postFetchInstallation,
                   installedGUI.supportsFutuOfficialUpdate,
                   !OpenDInstaller.isNewer(remote: release.version, than: installedGUI.version) {
                    continuation.finish()
                    await consumer.value
                    guard self.openDInstallRunID == runID else { return }
                    let msg = "当前已安装的富途图形版 OpenD（\(installedGUI.version ?? "未知")）已是最新或高于官方版本（\(release.version)），已中止降级安装。"
                    self.openDInstallError = msg
                    self.appendInstallLog(msg, runID: runID)
                    return
                }
                let isTargetRunning: @Sendable (URL) async -> Bool = { [weak self] targetURL in
                    await MainActor.run {
                        self?.isBundlePathRunning(targetURL.path) ?? false
                    }
                }
                let outcome = try await runInstallOutcome(
                    release,
                    isTargetRunning,
                    { progress in continuation.yield(.progress(progress)) },
                    { line in continuation.yield(.log(line)) }
                )
                continuation.finish()
                await consumer.value
                guard self.openDInstallRunID == runID else { return }

                // Real disk replacement succeeded: commit configuration & refresh even if a late cancel arrived.
                let installed = outcome.installation
                let wasCancelledLate = Task.isCancelled
                let hasUnmountWarning = outcome.hasRemainingMounts
                var plugins = self.configuration.effectivePlugins
                plugins.futuOpenD.customAppPath = installed.path
                self.configuration.plugins = plugins
                let saved = self.save()
                self.refreshOpenDInstallation()
                self.connectionFault = nil
                self.resetConnectionFaultNotification()
                self.connectionMessage = "安装完成 · 请打开官方 OpenD 登录"

                var caveats: [String] = []
                if hasUnmountWarning {
                    caveats.append("部分镜像卸载失败，已保留挂载目录")
                }
                if !saved {
                    if !self.canSave {
                        caveats.append("配置受损坏保护未写入路径（\(self.storageError ?? "配置文件已损坏")）")
                    } else {
                        caveats.append("配置写入失败（\(self.storageError ?? "磁盘写入异常")）")
                    }
                }
                if wasCancelledLate {
                    caveats.append("已忽略替换后的晚取消")
                }
                let observedVersion: String = {
                    if let raw = installed.version?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                        return raw
                    }
                    return "未知"
                }()
                let caveatSuffix = caveats.isEmpty ? "" : "（注意：\(caveats.joined(separator: "；"))）"
                self.appendInstallLog("[4/4] 安装结果：Futu_OpenD \(observedVersion)（\(installed.path)） ✓\(caveatSuffix)", runID: runID)
            } catch {
                continuation.finish()
                await consumer.value
                guard self.openDInstallRunID == runID else { return }
                if !(error is OpenDInstallError), Self.isOpenDInstallCancellation(error, taskCancelled: Task.isCancelled) {
                    self.appendInstallLog("安装已取消", runID: runID)
                } else {
                    self.openDInstallError = error.localizedDescription
                    self.appendInstallLog("失败：\(error.localizedDescription)", runID: runID)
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
    func launchOpenDApp(now: Date? = nil) {
        guard !preview else { return }
        let launchTime = now ?? nowProvider()
        let previous = openDInstallation
        refreshOpenDInstallation()
        guard let installed = openDInstallation else {
            if previous != nil {
                openDInstallError = "未找到 OpenD 应用，请重新安装或更改位置。"
            }
            return
        }
        if installed.isCLI {
            if installed.needsFutuGUIReinstall {
                openDInstallError = "当前 OpenD 为富途命令行版，无法直接打开登录，请点击「重新安装图形版 OpenD」。"
            } else {
                openDInstallError = "当前 OpenD 为 moomoo 命令行版，无法直接打开登录，请通过「更改位置…」选择 moomoo 图形版或前往 moomoo 官网下载。"
            }
            return
        }
        if Self.installationSnapshotChanged(previous, installed) {
            openDInstallError = "检测到本机 OpenD 安装已变更，已刷新状态，请确认后再打开。"
            return
        }
        let path = installed.path
        let normPath = Self.normalizedAppPath(path)
        let token = UUID()
        activeLaunchToken = token
        openDLaunchGrace = OpenDLaunchGrace(token: token, targetPath: normPath, startedAt: launchTime)
        let url = URL(fileURLWithPath: path)
        let launchHandler: @Sendable (Error?) -> Void = { [weak self] error in
            Task { @MainActor in
                guard let self,
                      self.activeLaunchToken == token,
                      self.normalizedCurrentOpenDPath == normPath else { return }
                let callbackNow = self.evaluationTime(explicitNow: now)
                guard self.openDLaunchGrace?.token == token,
                      self.isWithinLaunchGrace(now: callbackNow) else {
                    self.invalidateLaunchGraceAndToken()
                    return
                }
                if let error {
                    self.invalidateLaunchGraceAndToken()
                    let message = "无法打开 OpenD（\(path)）：\(error.localizedDescription)"
                    self.openDInstallError = message
                    self.scanLogger.log(
                        level: .error,
                        event: "opend.launch",
                        message: message,
                        details: ["path": path]
                    )
                } else {
                    self.openDInstallError = nil
                }
                self.refreshOpenDInstallation()
            }
        }
        if let customOpen = openApplication {
            customOpen(url, launchHandler)
        } else {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                launchHandler(error)
            }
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
        invalidateLaunchGraceAndToken()
        if !enabled {
            cancelCheck()
            cancelPortEditing()
            cancelHeartbeat()
            cancelInFlightRefresh()
            cancelCoverageAccounts()
            resetConnectionFaultNotification()
            connectionFault = nil
            lastHandshake = nil
            connectionMessage = "富途 / moomoo 插件已停用"
        } else {
            connectionFault = nil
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
        cancelHeartbeat()
        cancelCheck()
        cancelCoverageAccounts()
        lastHandshake = nil
        lastHeartbeatAt = nil
        invalidateLaunchGraceAndToken()
        resetConnectionFaultNotification()
        connectionFault = nil
        connectionMessage = "端口已更改，尚未检查"
        coverageAccounts = []
        coverageAccountError = nil
        Market.allCases.forEach(invalidate); save()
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
        guard !preview else { return }
        notificationSink?(title, market, page)
        guard Bundle.main.bundleIdentifier != nil else { return }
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
    func refresh(manual: Bool = true, now: Date? = nil) {
        guard !preview, !sleeping, !refreshing, !checking, canSave else { return }
        guard futuPluginEnabled else {
            if manual { progress = "富途 / moomoo 插件未启用，请在数据源页启用" }
            return
        }
        let scheduleNow = now ?? nowProvider()
        let interval = preferences.refreshMinutes
        guard manual || interval > 0 else { return }
        let markets = Market.allCases.filter { market in
            guard configuration.stocks.contains(where: { $0.market == market && ($0.csp.enabled || $0.cc.enabled) }) else { return false }
            return manual || record(market).lastAttempt.map { scheduleNow.timeIntervalSince($0) >= Double(interval * 60) } ?? true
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
            let hadEstablishedConnectionAtStart = lastHandshake != nil
            for market in markets {
                if Task.isCancelled { break }
                records[market.rawValue, default: MarketRecord()].lastAttempt = scheduleNow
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
                    guard refreshRunID == runID,
                          futuPluginEnabled,
                          !sleeping,
                          config.port == configuration.port,
                          config.effectivePlugins.futuOpenD == configuration.effectivePlugins.futuOpenD,
                          config.marketDefaults == configuration.marketDefaults,
                          config.stocks == configuration.stocks else { break }
                    let durationMs = max(0, Int(Date().timeIntervalSince(marketStartedAt) * 1000))
                    switch outcome {
                    case .closed(let message):
                        let wasFaulted = connectionFault != nil
                        clearLaunchGrace()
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
                            let failureNow = evaluationTime(explicitNow: now)
                            handleScanConnectionFailure(
                                error: result.connectionFailureError,
                                fallbackMessage: failure,
                                port: config.port,
                                market: market,
                                manual: manual,
                                hadEstablishedConnectionAtStart: hadEstablishedConnectionAtStart,
                                now: failureNow
                            )
                            scanLogger.log(
                                level: .error,
                                event: "scan.finish",
                                market: market,
                                message: records[market.rawValue]?.message ?? failure,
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
                            clearLaunchGrace()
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
                    guard refreshRunID == runID else { break }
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
                    // F07: Ignore stale scan failures after cancel, plugin disable, port change, or newer refresh round.
                    guard !Task.isCancelled,
                          refreshRunID == runID,
                          futuPluginEnabled,
                          !sleeping,
                          config.port == configuration.port,
                          config.effectivePlugins.futuOpenD == configuration.effectivePlugins.futuOpenD,
                          config.marketDefaults == configuration.marketDefaults,
                          config.stocks == configuration.stocks else { break }
                    let durationMs = max(0, Int(Date().timeIntervalSince(marketStartedAt) * 1000))
                    let failureNow = evaluationTime(explicitNow: now)
                    handleScanConnectionFailure(
                        error: error,
                        fallbackMessage: error.localizedDescription,
                        port: config.port,
                        market: market,
                        manual: manual,
                        hadEstablishedConnectionAtStart: hadEstablishedConnectionAtStart,
                        now: failureNow
                    )
                    scanLogger.log(
                        level: .error,
                        event: "scan.finish",
                        market: market,
                        message: records[market.rawValue]?.message ?? error.localizedDescription,
                        details: ["outcome": "error", "durationMs": String(durationMs)]
                    )
                }
            }
        }
    }
    private func handleScanConnectionFailure(
        error: Error?,
        fallbackMessage: String,
        port: UInt16,
        market: Market,
        manual: Bool,
        hadEstablishedConnectionAtStart: Bool,
        now: Date
    ) {
        let preserveDisconnectFault = hadEstablishedConnectionAtStart || lastHandshake != nil || connectionFault != nil
        let diagnosis = classifyConnectionFailure(
            error: error,
            fallbackMessage: fallbackMessage,
            port: port,
            now: now,
            ignoreLaunchGrace: preserveDisconnectFault
        )

        var value = record(market)
        value.stale = true
        value.message = diagnosis.message

        if preserveDisconnectFault {
            if preferences.connectionNotifications && !connectionFaultNotified && !value.faultNotified {
                notify("\(market.title)行情连接异常", market: market, page: .plugins)
                value.faultNotified = true
                connectionFaultNotified = true
            }
            records[market.rawValue] = value
            lastHandshake = nil
            connectionFault = diagnosis.message
            connectionMessage = diagnosis.message
        } else if diagnosis.refusedContext == .starting {
            records[market.rawValue] = value
            lastHandshake = nil
            connectionFault = nil
            connectionMessage = "OpenD 启动中 · 正在等待端口就绪"
        } else if !manual && diagnosis.refusedContext == .notRunning {
            records[market.rawValue] = value
            lastHandshake = nil
            connectionFault = nil
            connectionMessage = "OpenD 未运行 · 请打开并登录"
        } else {
            if preferences.connectionNotifications && !connectionFaultNotified && !value.faultNotified {
                notify("\(market.title)行情连接异常", market: market, page: .plugins)
                value.faultNotified = true
                connectionFaultNotified = true
            }
            records[market.rawValue] = value
            lastHandshake = nil
            connectionFault = diagnosis.message
            connectionMessage = diagnosis.message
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
    func checkConnection(now: Date? = nil) {
        guard !isEditingPort, !checking, !refreshing, validPort, !preview else { return }
        guard futuPluginEnabled else {
            connectionFault = nil
            connectionMessage = "富途 / moomoo 插件已停用"
            return
        }
        cancelHeartbeat()
        savePort()
        refreshOpenDInstallation()
        let port = configuration.port
        let probeClosure = probeOpenD
        let hadEstablishedConnectionAtStart = lastHandshake != nil
        let runID = UUID()
        checkRunID = runID
        // F06: Represent in-flight progress purely via `checking` without mutating or snapshotting connectionFault/connectionMessage.
        checking = true
        checkTask = Task {
            defer {
                if self.checkRunID == runID {
                    self.checking = false
                    self.checkTask = nil
                    self.checkRunID = nil
                }
            }
            do {
                let report: ProbeReport
                if let probeClosure {
                    report = try await probeClosure(port)
                } else {
                    report = try await OpenDClient(port: port).probe(timeout: .seconds(8))
                }
                try Task.checkCancellation()
                guard self.checkRunID == runID, self.futuPluginEnabled, self.configuration.port == port else { return }
                let evalNow = self.evaluationTime(explicitNow: now)
                clearLaunchGrace()
                lastHandshake = report.checkedAt
                lastHandshakeServerVersion = report.serverVersion
                lastHeartbeatAt = evalNow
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
                // F06: Keep whatever authoritative state exists (prior fault, port reset, disable, or concurrent recovery).
            } catch {
                guard !Task.isCancelled, self.checkRunID == runID, self.futuPluginEnabled, self.configuration.port == port else { return }
                let evalNow = self.evaluationTime(explicitNow: now)
                // F08: Compute disconnect history BEFORE clearing lastHandshake (matches heartbeat and scan).
                let preserveDisconnectFault = hadEstablishedConnectionAtStart || lastHandshake != nil || connectionFault != nil
                lastHandshake = nil
                lastHeartbeatAt = evalNow
                let diagnosis = classifyConnectionFailure(
                    error: error,
                    fallbackMessage: error.localizedDescription,
                    port: port,
                    now: evalNow,
                    ignoreLaunchGrace: preserveDisconnectFault
                )
                if preserveDisconnectFault {
                    connectionFault = diagnosis.message
                    connectionMessage = diagnosis.message
                } else if diagnosis.refusedContext == .starting {
                    connectionFault = nil
                    connectionMessage = "OpenD 启动中 · 正在等待端口就绪"
                } else {
                    connectionFault = diagnosis.message
                    connectionMessage = diagnosis.message
                }
                scanLogger.log(
                    level: .error,
                    event: "connection.check",
                    message: diagnosis.message,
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
