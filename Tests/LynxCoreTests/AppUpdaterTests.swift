import CoreGraphics
import Foundation
import Testing
@testable import LynxCore
@testable import LynxApp

@Test func autoUpdatePreferencesBackwardCompatibilityAndReset() throws {
    let legacyJSON = Data(#"{"refreshMinutes":10,"appearance":"dark"}"#.utf8)
    let decoded = try JSONDecoder().decode(Preferences.self, from: legacyJSON)
    #expect(decoded.autoInstallUpdatesOnIdle == false)
    #expect(decoded.autoUpdateWindow == .anytime)
    #expect(decoded.isAutoUpdateCustomized == false)

    var customized = decoded
    customized.autoInstallUpdatesOnIdle = true
    customized.autoUpdateWindow = .h02_04
    #expect(customized.isAutoUpdateCustomized == true)

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = ConfigurationFile(url: folder.appendingPathComponent("configuration.json"))
    var config = AppConfiguration()
    config.preferences = customized
    try file.save(config)
    let reloaded = try file.load()
    #expect(reloaded.preferences?.autoInstallUpdatesOnIdle == true)
    #expect(reloaded.preferences?.autoUpdateWindow == .h02_04)

    var reset = customized
    reset.resetAutoUpdatePreferences()
    #expect(reset.autoInstallUpdatesOnIdle == false)
    #expect(reset.autoUpdateWindow == .anytime)
    #expect(reset.isAutoUpdateCustomized == false)
}

@Test func autoUpdateWindowLabelsAndTimezoneBoundaries() throws {
    #expect(AutoUpdateWindow.allCases.count == 24)
    #expect(AutoUpdateWindow.anytime.title == "不限时段（空闲时更新）")
    #expect(AutoUpdateWindow.h00_02.title == "每天 00:00-02:00")
    #expect(AutoUpdateWindow.h06_08.title == "每天 06:00-08:00")
    #expect(AutoUpdateWindow.h22_24.title == "每天 22:00-24:00")

    let shanghai = try #require(TimeZone(identifier: "Asia/Shanghai"))
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = shanghai
    func at(_ hour: Int, _ minute: Int) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: hour, minute: minute))!
    }
    #expect(AutoUpdateWindow.anytime.contains(date: at(14, 30), timeZone: shanghai))
    #expect(!AutoUpdateWindow.h02_04.contains(date: at(1, 59), timeZone: shanghai))
    #expect(AutoUpdateWindow.h02_04.contains(date: at(2, 0), timeZone: shanghai))
    #expect(AutoUpdateWindow.h02_04.contains(date: at(3, 59), timeZone: shanghai))
    #expect(!AutoUpdateWindow.h02_04.contains(date: at(4, 0), timeZone: shanghai))

    // 02:30 Asia/Shanghai is 18:30 UTC (outside 02:00-04:00 UTC).
    let utc = try #require(TimeZone(identifier: "UTC"))
    #expect(!AutoUpdateWindow.h02_04.contains(date: at(2, 30), timeZone: utc))
    #expect(AutoUpdateWindow.h18_20.contains(date: at(2, 30), timeZone: utc))
}

@Test func appUpdaterVersionComparisonReleaseParsingAndSHA256Validation() throws {
    #expect(AppUpdater.isNewerVersion("0.1.0", than: "0.0.1"))
    #expect(AppUpdater.isNewerVersion("v0.10.0", than: "0.2.9"))
    #expect(AppUpdater.isNewerVersion("0.1.0", than: "0.1.0-rc.2"))
    #expect(!AppUpdater.isNewerVersion("0.1.0", than: "0.1.0"))
    #expect(!AppUpdater.isNewerVersion("0.0.1", than: "0.1.0"))
    #expect(!AppUpdater.isNewerVersion("0.2.0-rc.1", than: "0.1.0"))

    #expect(AppUpdater.isAllowedOfficialDownloadURL(URL(string: "https://github.com/liuxie066/Lynx/releases/download/v0.1.0/Lynx-0.1.0-arm64.dmg")!))
    #expect(AppUpdater.isAllowedOfficialDownloadURL(URL(string: "https://objects.githubusercontent.com/some-asset")!))
    #expect(!AppUpdater.isAllowedOfficialDownloadURL(URL(string: "http://github.com/liuxie066/Lynx/releases/download/v0.1.0/Lynx-0.1.0-arm64.dmg")!))
    #expect(!AppUpdater.isAllowedOfficialDownloadURL(URL(string: "https://evil.example.com/Lynx-0.1.0-arm64.dmg")!))

    let validReleaseJSON = Data(#"""
    {
      "tag_name": "v0.1.0",
      "draft": false,
      "prerelease": false,
      "html_url": "https://github.com/liuxie066/Lynx/releases/tag/v0.1.0",
      "body": "Release notes",
      "assets": [
        {
          "name": "Lynx-0.1.0-arm64.dmg",
          "browser_download_url": "https://github.com/liuxie066/Lynx/releases/download/v0.1.0/Lynx-0.1.0-arm64.dmg",
          "size": 2048000
        },
        {
          "name": "Lynx-0.1.0-arm64.dmg.sha256",
          "browser_download_url": "https://github.com/liuxie066/Lynx/releases/download/v0.1.0/Lynx-0.1.0-arm64.dmg.sha256",
          "size": 88
        }
      ]
    }
    """#.utf8)
    let parsed = try AppUpdater.parseLatestReleaseJSON(validReleaseJSON)
    #expect(parsed.version == "0.1.0")
    #expect(parsed.dmgFileName == "Lynx-0.1.0-arm64.dmg")
    let mismatched = String(decoding: validReleaseJSON, as: UTF8.self)
        .replacingOccurrences(of: "Lynx-0.1.0-arm64", with: "Lynx-0.0.9-arm64")
    #expect(throws: (any Error).self) { _ = try AppUpdater.parseLatestReleaseJSON(Data(mismatched.utf8)) }

    let missingSHAJSON = Data(#"""
    {
      "tag_name": "v0.1.0",
      "draft": false,
      "prerelease": false,
      "assets": [
        { "name": "Lynx-0.1.0-arm64.dmg", "browser_download_url": "https://github.com/liuxie066/Lynx/releases/download/v0.1.0/Lynx-0.1.0-arm64.dmg" }
      ]
    }
    """#.utf8)
    #expect(throws: (any Error).self) { _ = try AppUpdater.parseLatestReleaseJSON(missingSHAJSON) }

    let prereleaseJSON = Data(#"""
    {
      "tag_name": "v0.1.0-rc.1",
      "draft": false,
      "prerelease": true,
      "assets": []
    }
    """#.utf8)
    #expect(throws: (any Error).self) { _ = try AppUpdater.parseLatestReleaseJSON(prereleaseJSON) }

    let tmpFile = FileManager.default.temporaryDirectory.appendingPathComponent("lynx-sha-test-\(UUID().uuidString).dmg")
    defer { try? FileManager.default.removeItem(at: tmpFile) }
    try Data("lynx-release-payload".utf8).write(to: tmpFile)
    let digest = try AppUpdater.sha256Hex(of: tmpFile)
    #expect(digest.count == 64)
    let parsedDigest = try AppUpdater.parseSHA256Sidecar("\(digest)  Lynx-0.1.0-arm64.dmg\n", expectedFileName: "Lynx-0.1.0-arm64.dmg")
    #expect(parsedDigest == digest)
    #expect(throws: (any Error).self) {
        _ = try AppUpdater.parseSHA256Sidecar("\(digest)  Other.dmg\n", expectedFileName: "Lynx-0.1.0-arm64.dmg")
    }
}

@Test func appUpdaterInstallTargetSafetyChecks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("lynx-target-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    let writableApp = root.appendingPathComponent("Lynx.app", isDirectory: true)
    try FileManager.default.createDirectory(at: writableApp, withIntermediateDirectories: true)
    try AppUpdater.validateInstallTarget(bundleURL: writableApp)

    #expect(throws: (any Error).self) {
        try AppUpdater.validateInstallTarget(bundleURL: root.appendingPathComponent("Lynx"))
    }
    #expect(throws: (any Error).self) {
        try AppUpdater.validateInstallTarget(bundleURL: URL(fileURLWithPath: "/tmp/repo/.build/debug/Lynx.app"))
    }
    let readOnlyDir = root.appendingPathComponent("ro", isDirectory: true)
    try FileManager.default.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDir.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDir.path) }
    #expect(throws: (any Error).self) {
        try AppUpdater.validateInstallTarget(bundleURL: readOnlyDir.appendingPathComponent("Lynx.app"))
    }
}

@Test @MainActor func autoUpdateIdleGatesPreviewIsolationAndFailurePreservation() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let configURL = folder.appendingPathComponent("configuration.json")
    let stagedApp = folder.appendingPathComponent("updates/staged-0.1.0/Lynx.app", isDirectory: true)
    try FileManager.default.createDirectory(at: stagedApp, withIntermediateDirectories: true)

    let release = AppReleaseInfo(
        version: "0.1.0",
        tagName: "v0.1.0",
        dmgURL: URL(string: "https://github.com/liuxie066/Lynx/releases/download/v0.1.0/Lynx-0.1.0-arm64.dmg")!,
        sha256URL: URL(string: "https://github.com/liuxie066/Lynx/releases/download/v0.1.0/Lynx-0.1.0-arm64.dmg.sha256")!,
        dmgFileName: "Lynx-0.1.0-arm64.dmg",
        htmlURL: URL(string: "https://github.com/liuxie066/Lynx/releases/tag/v0.1.0")!
    )
    let staged = StagedAppUpdate(release: release, stagedAppURL: stagedApp, verifiedSHA256: String(repeating: "a", count: 64))

    // Preview mode must never check or install updates.
    let previewStore = AppStore(preview: true, configurationURL: configURL)
    let previewChecks = ScanCounter()
    previewStore.discoverAppUpdate = { _, _, _ in await previewChecks.step(); return AppUpdateDiscovery(release: release, apiBlockedUntil: nil) }
    previewStore.checkForAppUpdates(manual: true)
    try await Task.sleep(for: .milliseconds(30))
    #expect(await previewChecks.count == 0)
    #expect(previewStore.updateState == .idle)

    // Real store end-to-end check -> download -> staged -> gate enforcement.
    let store = AppStore(preview: false, configurationURL: configURL)
    store.currentAppVersion = "0.0.1"
    store.showingOnboarding = false
    store.discoverAppUpdate = { _, _, _ in AppUpdateDiscovery(release: release, apiBlockedUntil: nil) }
    store.downloadAppUpdate = { rel, _, progress in
        progress(0.5, "正在下载 v\(rel.version)")
        return staged
    }
    var installAttempts = 0
    var terminateCalls = 0
    var shouldFailInstall = false
    store.installAppUpdate = { _, _ in
        installAttempts += 1
        if shouldFailInstall { throw AnalysisError.message("模拟替换失败") }
    }
    store.terminateApp = { terminateCalls += 1 }

    store.checkForAppUpdates(manual: true)
    while store.isUpdatingApp { try await Task.sleep(for: .milliseconds(10)) }
    #expect(store.updateState == .readyToInstall(staged))
    #expect(store.stagedUpdate == staged)

    let shanghai = try #require(TimeZone(identifier: "Asia/Shanghai"))
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = shanghai
    let at0300 = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 3, minute: 0))!
    let at1400 = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14, minute: 0))!

    // Gate 1: disabled switch blocks auto-install.
    store.idleSecondsProvider = { 900 }
    #expect(store.evaluateIdleAutoUpdate(now: at0300, timeZone: shanghai) == false)

    // Enable auto-install with 02:00-04:00 window via AgentBridge too!
    let setRespData = await store.agentHandle(try JSONEncoder().encode(AgentRequest(
        command: "settings.set",
        arguments: ["autoInstallUpdatesOnIdle": "true", "autoUpdateWindow": "02-04"]
    )))
    let setResp = try #require(JSONSerialization.jsonObject(with: setRespData) as? [String: Any])
    #expect(setResp["ok"] as? Bool == true)
    #expect(store.preferences.autoInstallUpdatesOnIdle == true)
    #expect(store.preferences.autoUpdateWindow == .h02_04)

    let badWindowData = await store.agentHandle(try JSONEncoder().encode(AgentRequest(
        command: "settings.set",
        arguments: ["autoUpdateWindow": "99-00"]
    )))
    let badWindow = try #require(JSONSerialization.jsonObject(with: badWindowData) as? [String: Any])
    #expect(badWindow["ok"] as? Bool == false)

    // Gate 2: outside selected window (14:00 not in 02-04).
    #expect(store.evaluateIdleAutoUpdate(now: at1400, timeZone: shanghai) == false)

    // Gate 3: idle < 10 minutes (599s).
    store.idleSecondsProvider = { 599 }
    #expect(store.evaluateIdleAutoUpdate(now: at0300, timeZone: shanghai) == false)

    // Gate 4: active task (including Add Stock sheet) blocks auto-install.
    store.idleSecondsProvider = { 600 }
    store.refreshing = true
    #expect(store.evaluateIdleAutoUpdate(now: at0300, timeZone: shanghai) == false)
    store.refreshing = false
    store.isAddingStock = true
    #expect(store.evaluateIdleAutoUpdate(now: at0300, timeZone: shanghai) == false)
    store.isAddingStock = false
    store.dayuOperation = .install
    #expect(store.evaluateIdleAutoUpdate(now: at0300, timeZone: shanghai) == false)
    store.dayuOperation = nil

    // Gate 5: install failure preserves running app without terminating.
    shouldFailInstall = true
    #expect(store.evaluateIdleAutoUpdate(now: at0300, timeZone: shanghai) == false)
    #expect(installAttempts == 1)
    #expect(terminateCalls == 0)
    #expect(store.updateState == .failed("模拟替换失败"))

    // Gate 6: all gates satisfied -> installs & terminates cleanly.
    shouldFailInstall = false
    store.updateState = .readyToInstall(staged)
    #expect(store.evaluateIdleAutoUpdate(now: at0300, timeZone: shanghai) == true)
    #expect(installAttempts == 2)
    #expect(terminateCalls == 1)
    #expect(store.updateState == .installing(version: "0.1.0"))
}

@Test @MainActor func relaunchArgumentsPreserveDataDirectoryWithoutOneShotFlags() {
    #expect(AppUpdater.relaunchArguments(from: ["/Applications/Lynx.app/Contents/MacOS/Lynx"]) == [])
    #expect(AppUpdater.relaunchArguments(from: ["/Applications/Lynx.app/Contents/MacOS/Lynx", "--data-directory"]) == [])

    let isolatedDir = "/tmp/Lynx QA 隔离目录/run"
    let parsed = AppUpdater.relaunchArguments(from: [
        "/Applications/Lynx.app/Contents/MacOS/Lynx",
        "--reset-onboarding",
        "--data-directory",
        isolatedDir
    ])
    #expect(parsed == ["--data-directory", URL(fileURLWithPath: isolatedDir, isDirectory: true).standardizedFileURL.path])

    let stagedURL = URL(fileURLWithPath: "/tmp/staged/Lynx.app")
    let targetURL = URL(fileURLWithPath: "/Applications/Lynx.app")
    let argsWithDir = AppUpdater.relaunchShellInvocation(
        stagedAppURL: stagedURL,
        targetAppURL: targetURL,
        currentPID: 12345,
        relaunchArguments: parsed
    )
    #expect(argsWithDir.count == 8)
    #expect(argsWithDir[0] == "-c")
    #expect(argsWithDir[1].contains("shift 3"))
    #expect(argsWithDir[1].contains("/usr/bin/open -n \"$target\" --args \"$@\""))
    #expect(argsWithDir[2] == "lynx-updater")
    #expect(argsWithDir[3] == "12345")
    #expect(argsWithDir[4] == stagedURL.path)
    #expect(argsWithDir[5] == targetURL.path)
    #expect(Array(argsWithDir.dropFirst(6)) == parsed)

    let argsDefault = AppUpdater.relaunchShellInvocation(
        stagedAppURL: stagedURL,
        targetAppURL: targetURL,
        currentPID: 12345,
        relaunchArguments: []
    )
    #expect(argsDefault.count == 6)

    let store = AppStore(
        preview: true,
        commandLineArguments: ["/Applications/Lynx.app/Contents/MacOS/Lynx", "--data-directory", isolatedDir]
    )
    #expect(store.relaunchArguments == parsed)
}

@Test @MainActor func updaterAvailabilityBlocksReentrancyAndIgnoresLateProgress() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lynx-updater-race-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let release = AppReleaseInfo(
        version: "0.2.0",
        tagName: "v0.2.0",
        dmgURL: URL(string: "https://github.com/liuxie066/Lynx/releases/download/v0.2.0/Lynx-0.2.0-arm64.dmg")!,
        sha256URL: URL(string: "https://github.com/liuxie066/Lynx/releases/download/v0.2.0/Lynx-0.2.0-arm64.dmg.sha256")!,
        dmgFileName: "Lynx-0.2.0-arm64.dmg",
        htmlURL: URL(string: "https://github.com/liuxie066/Lynx/releases/tag/v0.2.0")!
    )
    let stagedApp = dir.appendingPathComponent("Lynx.app", isDirectory: true)
    try FileManager.default.createDirectory(at: stagedApp, withIntermediateDirectories: true)
    let staged = StagedAppUpdate(release: release, stagedAppURL: stagedApp, verifiedSHA256: String(repeating: "c", count: 64))

    let store = AppStore(preview: false, configurationURL: dir.appendingPathComponent("configuration.json"))
    store.updateState = .available(release)
    #expect(store.isUpdatingApp == true)
    store.updateState = .idle

    let checkCalls = ScanCounter()
    store.discoverAppUpdate = { _, _, _ in
        await checkCalls.step()
        return AppUpdateDiscovery(release: release, apiBlockedUntil: nil)
    }
    store.downloadAppUpdate = { _, _, progress in
        // Fire a progress callback right before returning so its MainActor hop races with readyToInstall.
        progress(0.95, "正在校验安装包…")
        return staged
    }

    store.checkForAppUpdates(manual: true)
    // Re-entrant call while checking/available/downloading must be ignored.
    store.checkForAppUpdates(manual: true)
    while store.isUpdatingApp { try await Task.sleep(for: .milliseconds(10)) }
    try await Task.sleep(for: .milliseconds(50))

    #expect(await checkCalls.count == 1)
    #expect(store.updateState == .readyToInstall(staged))
    #expect(store.stagedUpdate == staged)
}

@Test @MainActor func defaultIdleSecondsProviderUsesAnyInputEventType() {
    let store = AppStore(preview: true)
    let providerValue = store.idleSecondsProvider()
    let expectedAnyInput = CGEventSource.secondsSinceLastEventType(
        .combinedSessionState,
        eventType: CGEventType(rawValue: UInt32.max)!
    )
    #expect(providerValue >= 0)
    #expect(abs(providerValue - expectedAnyInput) < 5.0)
}

@Test func updaterRejectsLocalBuildBundleAndGuardsPostTimeoutOverwrite() {
    #expect(throws: Error.self) {
        try AppUpdater.validateInstallTarget(bundleURL: URL(fileURLWithPath: "/Users/test/Lynx/build/Lynx.app"))
    }
    let args = AppUpdater.relaunchShellInvocation(
        stagedAppURL: URL(fileURLWithPath: "/tmp/staged/Lynx.app"),
        targetAppURL: URL(fileURLWithPath: "/Applications/Lynx.app"),
        currentPID: 4242,
        relaunchArguments: ["--data-directory", "/tmp/isolated"]
    )
    let script = args[1]
    #expect(script.contains("if kill -0 \"$pid\" 2>/dev/null; then\n  exit 1\nfi"))
}

private let discoveryNow = Date(timeIntervalSince1970: 1_800_000_000)
private let discoveryFallbackURL = "https://github.com/liuxie066/Lynx/releases/latest"
private let discoveryTagURL = "https://github.com/liuxie066/Lynx/releases/tag/v1.2.3"

private actor ReleaseDiscoveryStub {
    enum Reply: Sendable {
        case http(Int, [String: String] = [:], String = "")
        case transport(URLError.Code)
        case cancelled
    }

    var replies: [Reply]
    private(set) var requests: [URLRequest] = []

    init(_ replies: [Reply]) {
        self.replies = replies
    }

    func respond(to request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        guard !replies.isEmpty else {
            Issue.record("Unexpected discovery request: \(request)")
            throw URLError(.badURL)
        }
        switch replies.removeFirst() {
        case let .http(status, headers, body):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            return (Data(body.utf8), response)
        case let .transport(code):
            throw URLError(code)
        case .cancelled:
            throw CancellationError()
        }
    }

    nonisolated func discover(
        current: String = "1.2.2", blockedUntil: Date? = nil, receivedAt: Date = discoveryNow
    ) async throws -> AppUpdateDiscovery {
        try await AppUpdater.discoverLatestRelease(
            currentVersion: current, apiBlockedUntil: blockedUntil, now: discoveryNow, responseTime: { receivedAt }
        ) {
            try await self.respond(to: $0)
        }
    }
}

@Test(arguments: [
    ReleaseDiscoveryStub.Reply.http(503),
    .http(403, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1800000180"]),
    .http(429, ["Retry-After": "120", "X-RateLimit-Reset": "1800000100"]),
    .http(429, ["Retry-After": "Fri, 15 Jan 2027 08:04:00 GMT"]),
    .http(429),
    .http(403, [:], #"{"message":"You have exceeded a secondary rate limit."}"#),
    .transport(.timedOut),
    .transport(.networkConnectionLost)
].enumerated().map { ($0.offset, $0.element) })
private func appUpdaterDiscoveryFallback(index: Int, reply: ReleaseDiscoveryStub.Reply) async throws {
    let stub = ReleaseDiscoveryStub([reply, .http(302, ["Location": discoveryTagURL])])
    let result = try await stub.discover()
    let requests = await stub.requests
    #expect(requests.map { $0.url?.absoluteString } == [AppUpdater.latestReleaseAPIURL.absoluteString, discoveryFallbackURL])
    #expect(requests.map(\.httpMethod) == ["GET", "HEAD"])
    let delay: [TimeInterval?] = [nil, 180, 120, 240, 60, 60, nil, nil]
    #expect(result.apiBlockedUntil == delay[index].map { discoveryNow.addingTimeInterval($0) })
    let release = try #require(result.release)
    #expect(release.version == "1.2.3")
    #expect(release.tagName == "v1.2.3")
    #expect(release.htmlURL.absoluteString == discoveryTagURL)
    #expect(release.dmgURL.absoluteString == "https://github.com/liuxie066/Lynx/releases/download/v1.2.3/Lynx-1.2.3-arm64.dmg")
    #expect(release.sha256URL.absoluteString == release.dmgURL.absoluteString + ".sha256")
}

@Test private func appUpdaterDiscoveryCooldownAndDualFailure() async throws {
    let deadline = discoveryNow.addingTimeInterval(120)
    let sameVersion = ReleaseDiscoveryStub([.http(302, ["Location": discoveryTagURL])])
    let result = try await sameVersion.discover(current: "1.2.3", blockedUntil: deadline)
    #expect(result.release == nil)
    #expect(result.apiBlockedUntil == deadline)
    #expect(await sameVersion.requests.map { $0.url?.absoluteString } == [discoveryFallbackURL])

    let failed = ReleaseDiscoveryStub([.http(429, ["Retry-After": "120"]), .http(503)])
    let error = await #expect(throws: AppUpdateDiscoveryError.self) {
        try await failed.discover(blockedUntil: discoveryNow)
    }
    #expect(error?.apiBlockedUntil == deadline)
    #expect(error?.message.contains("429") == true)
    #expect(await failed.requests.count == 2)

    let blockedFailure = ReleaseDiscoveryStub([.transport(.timedOut)])
    let blockedError = await #expect(throws: AppUpdateDiscoveryError.self) {
        try await blockedFailure.discover(blockedUntil: deadline)
    }
    #expect(blockedError?.apiBlockedUntil == deadline)
    #expect(await blockedFailure.requests.count == 1)
}

@Test(arguments: [
    "http://github.com/liuxie066/Lynx/releases/tag/v1.2.3",
    "https://github.com.evil.example/liuxie066/Lynx/releases/tag/v1.2.3",
    "https://github.com/elsewhere/Lynx/releases/tag/v1.2.3",
    "https://user@github.com/liuxie066/Lynx/releases/tag/v1.2.3",
    "https://github.com:8443/liuxie066/Lynx/releases/tag/v1.2.3",
    discoveryTagURL + "-rc.1", discoveryTagURL + "?x=1", discoveryTagURL + "#x",
    discoveryTagURL + "/extra", discoveryTagURL + "%0A",
    "https://github.com/liuxie066/Lynx/releases/tag/%761.2.3"
])
private func appUpdaterDiscoveryRejectsUntrustedLocation(location: String) async {
    let stub = ReleaseDiscoveryStub([.http(503), .http(302, ["Location": location])])
    await #expect(throws: AppUpdateDiscoveryError.self) { try await stub.discover() }
    #expect(await stub.requests.count == 2)
}

@Test(arguments: [
    ReleaseDiscoveryStub.Reply.http(403, ["X-RateLimit-Reset": "1800000120"]),
    .http(403, ["Retry-After": "invalid"]),
    .http(404),
    .http(200, [:], "invalid JSON"),
    .http(200, [:], #"{"tag_name":"v1..2.3"}"#),
    .http(200, [:], #"{"tag_name":"v1.2.3","draft":true}"#),
    .http(200, [:], #"{"tag_name":"v1.2.3","prerelease":true}"#),
    .http(200, [:], #"{"tag_name":"v1.2.3","assets":[]}"#),
    .transport(.serverCertificateUntrusted)
])
private func appUpdaterDiscoveryDoesNotFallbackAfterRejectedPrimary(reply: ReleaseDiscoveryStub.Reply) async {
    let stub = ReleaseDiscoveryStub([reply])
    await #expect(throws: AppUpdateDiscoveryError.self) { try await stub.discover() }
    #expect(await stub.requests.count == 1)
}

@Test private func appUpdaterDiscoveryPropagatesCancellation() async {
    let primary = ReleaseDiscoveryStub([.transport(.cancelled)])
    let error = await #expect(throws: URLError.self) { try await primary.discover() }
    #expect(error?.code == .cancelled)
    #expect(await primary.requests.count == 1)

    let fallback = ReleaseDiscoveryStub([.http(503), .cancelled])
    await #expect(throws: CancellationError.self) { try await fallback.discover() }
    #expect(await fallback.requests.count == 2)

    let inFlight = ReleaseDiscoveryStub([.http(503)])
    let task = Task {
        try await AppUpdater.discoverLatestRelease(
            currentVersion: "1.2.2", apiBlockedUntil: nil, now: discoveryNow, responseTime: { discoveryNow }
        ) { request in
            let response = try await inFlight.respond(to: request)
            withUnsafeCurrentTask { $0?.cancel() }
            return response
        }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(await inFlight.requests.count == 1)
}

@Test private func appUpdaterDiscoveryPrefersPrimaryReleaseMetadata() async throws {
    let body = #"""
    {
      "tag_name": "v1.2.3",
      "html_url": "https://github.com/liuxie066/Lynx/releases/tag/v1.2.3",
      "body": "Release notes from the API",
      "assets": [
        {"name":"Lynx-1.2.3-arm64.dmg","browser_download_url":"https://github.com/liuxie066/Lynx/releases/download/v1.2.3/Lynx-1.2.3-arm64.dmg","size":2048},
        {"name":"Lynx-1.2.3-arm64.dmg.sha256","browser_download_url":"https://github.com/liuxie066/Lynx/releases/download/v1.2.3/Lynx-1.2.3-arm64.dmg.sha256"}
      ]
    }
    """#
    let stub = ReleaseDiscoveryStub([.http(200, [:], body), .http(200, [:], body)])
    let newer = try await stub.discover(blockedUntil: discoveryNow.addingTimeInterval(-1))
    #expect(newer.release?.releaseNotes == "Release notes from the API")
    #expect(newer.release?.expectedBytes == 2048)
    #expect(newer.apiBlockedUntil == nil)

    let older = try await stub.discover(current: "1.2.4")
    #expect(older.release == nil)
    #expect(await stub.requests.map(\.url) == [AppUpdater.latestReleaseAPIURL, AppUpdater.latestReleaseAPIURL])
}

@Test(arguments: [200, 302, 404])
private func appUpdaterDiscoveryRequiresRedirectLocation(status: Int) async {
    let stub = ReleaseDiscoveryStub([.http(503), .http(status)])
    await #expect(throws: AppUpdateDiscoveryError.self) { try await stub.discover() }
    #expect(await stub.requests.count == 2)
}

@Test private func appUpdaterDiscoveryMeasuresSecondaryCooldownFromResponse() async throws {
    let stub = ReleaseDiscoveryStub([
        .http(403, ["Retry-After": "5", "X-RateLimit-Remaining": "42", "X-RateLimit-Reset": "1800002700"]),
        .http(302, ["Location": discoveryTagURL])
    ])
    let result = try await stub.discover(receivedAt: discoveryNow.addingTimeInterval(10))
    #expect(result.apiBlockedUntil == discoveryNow.addingTimeInterval(15))
    #expect(await stub.requests.count == 2)
}

@Test func appUpdaterRetryBackoffAndRecovery() {
    var schedule = AppUpdateSchedule()
    var now = discoveryNow
    for minutes in [5, 15, 30, 60, 60] {
        schedule.failed(at: now, issue: .service)
        now = now.addingTimeInterval(TimeInterval(minutes * 60))
        #expect(!schedule.isDue(at: now.addingTimeInterval(-1)))
        #expect(schedule.isDue(at: now))
    }
    schedule.succeeded(at: now, currentVersion: "1.2.3")
    #expect(schedule.failures == 0)
    #expect(schedule.issue == nil)
    #expect(schedule.retryAt == nil)
    #expect(!schedule.isDue(at: now.addingTimeInterval(21599)))
    #expect(schedule.isDue(at: now.addingTimeInterval(21600)))
}

@Test @MainActor func appUpdaterPersistsCooldownAndHonorsManualChecks() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let config = folder.appendingPathComponent("configuration.json")
    let store = AppStore(preview: false, configurationURL: config, now: discoveryNow)
    let deadline = discoveryNow.addingTimeInterval(3600)
    let stub = ReleaseDiscoveryStub([
        .http(429, ["Retry-After": "3600"]), .http(503),
        .http(302, ["Location": "https://github.com/liuxie066/Lynx/releases/tag/v\(store.currentAppVersion)"])
    ])
    store.discoverAppUpdate = { version, blockedUntil, _ in
        try await stub.discover(current: version, blockedUntil: blockedUntil)
    }
    store.checkForAppUpdatesInBackgroundIfDue(now: discoveryNow)
    while store.isUpdatingApp { try await Task.sleep(for: .milliseconds(5)) }
    guard case .failed(let message) = store.updateState else { Issue.record("Expected failed check"); return }
    #expect(message.contains("429"))
    #expect(store.updateSchedule.lastSuccess == nil)
    #expect(store.updateSchedule.retryAt == discoveryNow.addingTimeInterval(300))
    #expect(store.updateCheckLabel == "重新检查")

    let retry = discoveryNow.addingTimeInterval(60)
    let preview = AppStore(preview: true, configurationURL: config, now: retry)
    preview.checkForAppUpdates(now: retry)
    #expect(preview.updateSchedule == AppUpdateSchedule())
    #expect(preview.updateState == .idle)
    let relaunched = AppStore(preview: false, configurationURL: config, now: retry)
    #expect(relaunched.updateSchedule == store.updateSchedule)
    relaunched.discoverAppUpdate = store.discoverAppUpdate
    relaunched.checkForAppUpdatesInBackgroundIfDue(now: retry)
    #expect(!relaunched.isUpdatingApp)
    relaunched.checkForAppUpdates(now: retry)
    while relaunched.isUpdatingApp { try await Task.sleep(for: .milliseconds(5)) }
    #expect(await stub.requests.map(\.httpMethod) == ["GET", "HEAD", "HEAD"])
    #expect(relaunched.updateState == .upToDate(checkedAt: retry))
    #expect(relaunched.updateSchedule.apiBlockedUntil == deadline)
    let restored = AppStore(preview: false, configurationURL: config, now: retry)
    #expect(restored.updateState == relaunched.updateState)
    #expect(restored.updateSchedule == relaunched.updateSchedule)
    #expect(!restored.updateSchedule.isDue(at: retry.addingTimeInterval(21599)))
}

@Test @MainActor func appUpdaterDownloadFailureAndCancellation() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    let stub = ReleaseDiscoveryStub([.http(503), .http(302, ["Location": discoveryTagURL])])
    let discovery = try await stub.discover()
    let release = try #require(discovery.release)
    store.discoverAppUpdate = { _, _, _ in discovery }
    store.downloadAppUpdate = { release, _, _ in
        let response = HTTPURLResponse(url: release.dmgURL, statusCode: 503, httpVersion: nil, headerFields: nil)!
        try AppUpdater.validateDownloadResponse(response, fileName: release.dmgFileName)
        throw AnalysisError.message("Expected a download error")
    }
    store.checkForAppUpdates(now: discoveryNow)
    while store.isUpdatingApp { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.updateSchedule.issue == .download)
    #expect(store.updateSchedule.retryAt == discoveryNow.addingTimeInterval(300))
    let retry = discoveryNow.addingTimeInterval(300)
    store.downloadAppUpdate = { _, _, _ in throw AnalysisError.message("安装包 SHA-256 校验失败") }
    store.checkForAppUpdatesInBackgroundIfDue(now: retry)
    while store.isUpdatingApp { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.updateSchedule.issue == .package)
    #expect(store.updateSchedule.retryAt == retry.addingTimeInterval(21600))
    #expect(store.stagedUpdate == nil)
    store.stagedUpdate = StagedAppUpdate(release: release, stagedAppURL: folder, verifiedSHA256: "stale")
    store.installAppUpdate = { _, _ in Issue.record("Unexpected install") }
    store.terminateApp = { Issue.record("Unexpected termination") }
    #expect(!store.installStagedUpdateNow())
    let beforeSleep = store.updateSchedule
    store.checkForAppUpdates(now: retry)
    store.systemWillSleep()
    while store.isUpdatingApp { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.updateState == .failed("安装包 SHA-256 校验失败"))
    #expect(store.updateSchedule == beforeSleep)
}
