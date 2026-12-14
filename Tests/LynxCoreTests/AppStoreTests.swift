import Darwin
import Foundation
import Testing
@testable import LynxCore
@testable import LynxApp

@Test @MainActor func appEditsSurviveReopeningAndPreviewNeverSaves() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("configuration.json")
    let store = AppStore(preview: false, configurationURL: url)
    try store.addStock(code: "AAPL")
    try store.addStock(code: "aapl")
    #expect(store.stocks.count == 1)
    var cc = StrategySettings(); cc.enabled = true; cc.minStrike = "200"
    store.settings(stockID: "us.AAPL", strategy: .cc).wrappedValue = cc
    store.portText = "22222"; store.savePort()
    let reopened = AppStore(preview: false, configurationURL: url)
    #expect(reopened.stocks[0].cc == cc)
    #expect(reopened.stocks[0].csp == StrategySettings())
    #expect(reopened.configuration.port == 22222)
    store.portText = "0"; store.savePort()
    #expect(!store.validPort)
    #expect(store.configuration.port == 22222)
    let before = try Data(contentsOf: url)
    let preview = AppStore(preview: true, configurationURL: url)
    try preview.addStock(code: "MSFT")
    preview.portText = "33333"; preview.savePort()
    #expect(try Data(contentsOf: url) == before)
}

@Test @MainActor func unreadableConfigurationBlocksAppWrites() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("configuration.json")
    let original = Data("broken config".utf8)
    try original.write(to: url)
    let store = AppStore(preview: false, configurationURL: url)
    #expect(store.storageError != nil)
    try store.addStock(code: "AAPL")
    store.portText = "22222"; store.savePort()
    #expect(try Data(contentsOf: url) == original)
}

@Test @MainActor func unreadableResultsArePreservedWhileConfigurationRemainsWritable() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let results = folder.appendingPathComponent("results.json")
    let original = Data("bad result".utf8); try original.write(to: results)
    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    #expect(store.historyError != nil)
    try store.addStock(code: "AAPL")
    #expect(try Data(contentsOf: results) == original)
    #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("configuration.json").path))
}

@Test @MainActor func portEditStateMachineLifecycle() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("configuration.json")
    let store = AppStore(preview: false, configurationURL: url)

    #expect(!store.isEditingPort)
    #expect(store.portText == "11111")

    store.beginPortEditing()
    #expect(store.isEditingPort)
    store.portText = "22222"
    #expect(store.configuration.port == 11111)

    store.cancelPortEditing()
    #expect(!store.isEditingPort)
    #expect(store.portText == "11111")
    #expect(store.configuration.port == 11111)

    store.beginPortEditing()
    store.portText = "0"
    #expect(!store.validPort)
    store.commitPortEditing()
    #expect(store.isEditingPort)
    #expect(store.configuration.port == 11111)

    store.portText = " 22222 "
    #expect(store.validPort)
    store.commitPortEditing()
    #expect(!store.isEditingPort)
    #expect(store.portText == "22222")
    #expect(store.configuration.port == 22222)

    store.beginPortEditing()
    store.portText = "33333"
    store.setFutuPluginEnabled(false)
    #expect(!store.isEditingPort)
    #expect(store.portText == "22222")
    store.beginPortEditing()
    #expect(!store.isEditingPort)
}

@Test @MainActor func openDConnectionStatusDoesNotTreatLoadedHistoryAsConnected() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let configURL = folder.appendingPathComponent("configuration.json")
    let resultsURL = folder.appendingPathComponent("results.json")

    let config = AppConfiguration()
    try ConfigurationFile(url: configURL).save(config)
    var historic = MarketRecord()
    historic.lastSuccess = Date(timeIntervalSinceNow: -3600)
    historic.message = "刷新成功"
    let saved = SavedResults(configuration: config, markets: [Market.us.rawValue: historic])
    try JSONEncoder().encode(saved).write(to: resultsURL, options: .atomic)

    let reopened = AppStore(preview: false, configurationURL: configURL)
    #expect(reopened.record(.us).lastSuccess != nil)
    #expect(!reopened.isOpenDConnected)
    #expect(reopened.connectionMessage == "尚未检查 OpenD")

    reopened.lastHandshake = Date()
    #expect(reopened.isOpenDConnected)

    reopened.connectionFailed("连接超时", market: .us)
    #expect(!reopened.isOpenDConnected)
    #expect(reopened.connectionFault == "连接超时")
}

private actor HeartbeatProbeStub {
    var calls = 0
    var failMessage: String?
    var currentDate: Date
    init(date: Date) { self.currentDate = date }
    func setState(date: Date, failure: String?) {
        currentDate = date
        failMessage = failure
    }
    func run() throws -> ProbeReport {
        calls += 1
        if let failMessage { throw AnalysisError.message(failMessage) }
        return ProbeReport(checkedAt: currentDate, serverVersion: 1012)
    }
}

@Test @MainActor func openDVersionFormattingPrefersMatchingFullInstalledVersion() {
    #expect(AppStore.formatOpenDVersion(installedVersion: "10.12.7208", serverVersion: 1012) == "v10.12.7208")
    #expect(AppStore.formatOpenDVersion(installedVersion: "v10.12.7208", serverVersion: 1012) == "v10.12.7208")
    #expect(AppStore.formatOpenDVersion(installedVersion: nil, serverVersion: 1012) == "v10.12")
    #expect(AppStore.formatOpenDVersion(installedVersion: "10.10.5000", serverVersion: 1012) == "v10.12")
    #expect(AppStore.formatOpenDVersion(installedVersion: nil, serverVersion: nil) == nil)
}

@Test @MainActor func marketRefreshKeepsOpenDConnectionStatusUnchanged() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    store.completeOnboarding(selectedIDs: ["hk.00700"])
    store.lastHandshake = Date()
    store.connectionFault = nil
    store.connectionMessage = "已连接 · OpenD v10.12.7208"
    store.scan = { _, _, _ in .closed("休市 · 保留历史结果") }

    store.refresh()
    while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }

    #expect(store.connectionMessage == "已连接 · OpenD v10.12.7208")
    #expect(store.record(.hk).message == "休市 · 保留历史结果")
}

@Test @MainActor func backgroundHeartbeatConnectsThrottlesDetectsDropAndRecovers() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    let mockOpenD = folder.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
    let mockContents = mockOpenD.appendingPathComponent("Contents", isDirectory: true)
    let mockMacOS = mockContents.appendingPathComponent("MacOS", isDirectory: true)
    try FileManager.default.createDirectory(at: mockMacOS, withIntermediateDirectories: true)
    let mockExec = mockMacOS.appendingPathComponent("Futu_OpenD")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: mockExec)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockExec.path)
    let mockPlist: [String: Any] = [
        "CFBundleIdentifier": "cn.futu.FutuOpenDGUI",
        "CFBundleExecutable": "Futu_OpenD",
        "CFBundleShortVersionString": "10.12"
    ]
    let mockPlistData = try PropertyListSerialization.data(fromPropertyList: mockPlist, format: .xml, options: 0)
    try mockPlistData.write(to: mockContents.appendingPathComponent("Info.plist"))
    store.setCustomOpenDAppPath(mockOpenD.path)
    #expect(store.openDInstallation != nil)

    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let stub = HeartbeatProbeStub(date: t0)
    store.probeOpenD = { _ in try await stub.run() }

    // 1. 启动立即探测成功 -> 已连接
    store.probeConnectionInBackground(minInterval: 0, now: t0)
    while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
    #expect(await stub.calls == 1)
    #expect(store.isOpenDConnected)
    #expect(store.connectionMessage.hasPrefix("已连接 · OpenD v10.12"))

    // 2. 30 秒后 60 秒心跳节流跳过
    let t30 = t0.addingTimeInterval(30)
    await stub.setState(date: t30, failure: nil)
    store.probeConnectionInBackground(minInterval: AppStore.heartbeatInterval, now: t30)
    #expect(!store.isProbingInBackground)
    #expect(await stub.calls == 1)

    // 3. 61 秒后 OpenD 断线 -> 心跳捕获掉线变红
    let t61 = t0.addingTimeInterval(61)
    await stub.setState(date: t61, failure: "无法连接本机 OpenD")
    store.probeConnectionInBackground(minInterval: AppStore.heartbeatInterval, now: t61)
    while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
    #expect(await stub.calls == 2)
    #expect(!store.isOpenDConnected)
    #expect(store.connectionFault == "无法连接本机 OpenD")

    // 4. 10 秒后回前台且 OpenD 恢复 -> 自动重连变绿
    let t71 = t61.addingTimeInterval(10)
    await stub.setState(date: t71, failure: nil)
    store.probeConnectionInBackground(minInterval: AppStore.foregroundProbeMinInterval, now: t71)
    while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
    #expect(await stub.calls == 3)
    #expect(store.isOpenDConnected)
    #expect(store.connectionFault == nil)
    #expect(store.connectionMessage.hasPrefix("已连接 · OpenD v10.12"))

    // 5. 编辑端口或睡眠时不发心跳
    let t140 = t71.addingTimeInterval(69)
    store.beginPortEditing()
    store.probeConnectionInBackground(minInterval: 0, now: t140)
    #expect(!store.isProbingInBackground)
    store.cancelPortEditing()
    store.systemWillSleep()
    store.probeConnectionInBackground(minInterval: 0, now: t140)
    #expect(!store.isProbingInBackground)
    #expect(await stub.calls == 3)
}

private func beijingDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

@Test func defaultMarketSelectorRespectsOpenSessionsAndEightToTwentySchedule() throws {
    let tz = TimeZone(identifier: "Asia/Shanghai")!
    let bothStocks = [try WatchStock(market: .us, code: "AAPL"), try WatchStock(market: .hk, code: "00700")]

    // 2026-12-08 is a Tuesday (US winter time: 22:30-05:00 Beijing; HK: 09:30-12:00, 13:00-16:00)
    #expect(DefaultMarketSelector.preferredMarket(at: beijingDate(2026, 12, 8, 7, 59), stocks: bothStocks, timeZone: tz) == .us)
    #expect(DefaultMarketSelector.preferredMarket(at: beijingDate(2026, 12, 8, 8, 0), stocks: bothStocks, timeZone: tz) == .hk)
    #expect(DefaultMarketSelector.preferredMarket(at: beijingDate(2026, 12, 8, 10, 30), stocks: bothStocks, timeZone: tz) == .hk)
    #expect(DefaultMarketSelector.preferredMarket(at: beijingDate(2026, 12, 8, 19, 59), stocks: bothStocks, timeZone: tz) == .hk)
    #expect(DefaultMarketSelector.preferredMarket(at: beijingDate(2026, 12, 8, 20, 0), stocks: bothStocks, timeZone: tz) == .us)
    #expect(DefaultMarketSelector.preferredMarket(at: beijingDate(2026, 12, 8, 23, 30), stocks: bothStocks, timeZone: tz) == .us)
    #expect(DefaultMarketSelector.preferredMarket(at: beijingDate(2026, 12, 9, 2, 0), stocks: bothStocks, timeZone: tz) == .us)

    // Midnight stays inside the previous evening slot so 00:00 never triggers an unwanted switch.
    #expect(DefaultMarketSelector.scheduleSlot(at: beijingDate(2026, 12, 8, 23, 55), timeZone: tz) == "2026-12-08-evening")
    #expect(DefaultMarketSelector.scheduleSlot(at: beijingDate(2026, 12, 9, 0, 5), timeZone: tz) == "2026-12-08-evening")
    #expect(DefaultMarketSelector.scheduleSlot(at: beijingDate(2026, 12, 9, 8, 0), timeZone: tz) == "2026-12-09-morning")

    // Empty-market protection: never switch away from the only configured market.
    let usOnly = [try WatchStock(market: .us, code: "NVDA")]
    let hkOnly = [try WatchStock(market: .hk, code: "00700")]
    #expect(DefaultMarketSelector.preferredMarket(at: beijingDate(2026, 12, 8, 10, 30), stocks: usOnly, timeZone: tz) == .us)
    #expect(DefaultMarketSelector.preferredMarket(at: beijingDate(2026, 12, 8, 21, 0), stocks: hkOnly, timeZone: tz) == .hk)

    // Explicit live open market takes precedence over schedule window.
    #expect(DefaultMarketSelector.preferredMarket(at: beijingDate(2026, 12, 8, 19, 0), openMarkets: [.us], stocks: bothStocks, timeZone: tz) == .us)
}

@Test @MainActor func scheduledMarketSwitchRespectsManualOverrideAndDefersOnConfigurationPage() throws {
    let tz = TimeZone(identifier: "Asia/Shanghai")!
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("configuration.json")
    var config = AppConfiguration()
    config.stocks = [try WatchStock(market: .us, code: "AAPL"), try WatchStock(market: .hk, code: "00700")]
    try ConfigurationFile(url: url).save(config)

    // Morning launch defaults to HK.
    let store = AppStore(preview: false, configurationURL: url, autoSelectMarket: true, now: beijingDate(2026, 12, 8, 9, 0))
    #expect(store.market == .hk)

    // User manually switches to US during the morning window; timer ticks in the same slot must not override.
    store.market = .us
    store.applyScheduledMarketSwitchIfNeeded(now: beijingDate(2026, 12, 8, 11, 0), timeZone: tz)
    #expect(store.market == .us)

    // Crossing 20:00 while editing Configuration defers the auto-switch.
    store.market = .hk
    store.page = .configuration
    store.applyScheduledMarketSwitchIfNeeded(now: beijingDate(2026, 12, 8, 20, 0), timeZone: tz)
    #expect(store.market == .hk)

    // Returning to Options applies the deferred evening switch to US.
    store.page = .options
    store.applyScheduledMarketSwitchIfNeeded(now: beijingDate(2026, 12, 8, 20, 5), timeZone: tz)
    #expect(store.market == .us)

    // User switches to HK at 23:30; crossing midnight stays in the same evening slot and does not switch back.
    store.market = .hk
    store.applyScheduledMarketSwitchIfNeeded(now: beijingDate(2026, 12, 9, 0, 5), timeZone: tz)
    #expect(store.market == .hk)

    // Next morning at 08:00 switches to HK if user was on US.
    store.market = .us
    store.applyScheduledMarketSwitchIfNeeded(now: beijingDate(2026, 12, 9, 8, 0), timeZone: tz)
    #expect(store.market == .hk)
}

@Test @MainActor func previewRefreshNeverCreatesQFQCacheOrCallsCustomScanner() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = AppStore(preview: true, configurationURL: folder.appendingPathComponent("configuration.json"))
    store.scan = { _, _, _ in
        Issue.record("Preview refresh must not call a scanner")
        return .closed("unexpected")
    }
    store.refresh()
    #expect(!store.refreshing)
    #expect(!FileManager.default.fileExists(atPath: folder.path))
}

@Test @MainActor func customScannerBypassesQFQCacheAndCorruptionDoesNotBlockConfigurationSaves() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let cacheURL = folder.appendingPathComponent("qfq-history-cache.json")
    let corrupt = Data("not a qfq history cache".utf8)
    try corrupt.write(to: cacheURL)
    let configURL = folder.appendingPathComponent("configuration.json")
    let store = AppStore(preview: false, configurationURL: configURL)
    #expect(store.storageError == nil && store.historyError == nil)
    try store.addStock(code: "AAPL")
    var settings = StrategySettings(); settings.enabled = true; settings.minStrike = "200"
    store.settings(stockID: "us.AAPL", strategy: .cc).wrappedValue = settings
    let counter = ScanCounter()
    store.scan = { _, _, _ in
        await counter.step()
        return .closed("fixture closed without cache access")
    }
    store.refresh()
    while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
    #expect(await counter.count == 1)
    #expect(try Data(contentsOf: cacheURL) == corrupt)
    #expect(store.storageError == nil && store.historyError == nil)
    let reloaded = AppStore(preview: false, configurationURL: configURL)
    #expect(reloaded.stocks.first?.cc == settings)
    #expect(reloaded.storageError == nil && reloaded.historyError == nil)
}

private final class ClosedCacheAppOpenD: @unchecked Sendable {
    let listener: Int32
    let port: UInt16
    init() throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        self.listener = listener
        guard listener >= 0 else { throw OpenDError.transport(errno) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(listener, 1) == 0 else { close(listener); throw OpenDError.transport(errno) }
        var noSignal: Int32 = 1
        _ = setsockopt(listener, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &size) }
        }
        guard named == 0 else { close(listener); throw OpenDError.transport(errno) }
        port = UInt16(bigEndian: address.sin_port)
    }
    deinit { close(listener) }
    // Socket responders run on GCD, independently of cooperative Swift executor capacity.
    func serveClosedMarket(state: Int = 1) -> Task<Void, Error> {
        let finished = AsyncThrowingStream<Void, Error> { continuation in
            DispatchQueue.global().async { [self] in
                do {
                    var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                    guard poll(&ready, 1, 4000) == 1 else { throw OpenDError.timeout }
                    let client = accept(listener, nil, nil)
                    guard client >= 0 else { throw OpenDError.transport(errno) }
                    defer { close(client) }
                    var timeout = timeval(tv_sec: 4, tv_usec: 0)
                    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                    var noSignal: Int32 = 1
                    setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
                    for (proto, json) in [
                        (UInt32(1001), #"{"retType":0,"s2c":{"serverVer":1011}}"#),
                        (UInt32(3223), "{\"retType\":0,\"s2c\":{\"marketInfoList\":[{\"security\":{\"market\":11,\"code\":\"AAPL\"},\"marketState\":\(state)}]}}" )
                    ] {
                        let header = try Self.read(client, count: OpenDFrame.headerSize)
                        let body = try Self.read(client, count: OpenDFrame.bodyLength(header: header))
                        let request = try OpenDFrame.decode(header: header, body: body)
                        #expect(request.protocolID == proto)
                        let response = try OpenDFrame(protocolID: proto, sequenceNumber: request.sequenceNumber, body: Data(json.utf8)).encoded()
                        var offset = 0
                        while offset < response.count {
                            let count = response.withUnsafeBytes { send(client, $0.baseAddress!.advanced(by: offset), response.count - offset, 0) }
                            guard count > 0 else { throw OpenDError.closed }
                            offset += count
                        }
                    }
                    var byte: UInt8 = 0
                    #expect(recv(client, &byte, 1, 0) == 0)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
        return Task { for try await _ in finished { } }
    }
    private static func read(_ client: Int32, count: Int) throws -> Data {
        var output = Data()
        while output.count < count {
            var bytes = [UInt8](repeating: 0, count: count - output.count)
            let size = recv(client, &bytes, bytes.count, 0)
            guard size > 0 else { throw OpenDError.closed }
            output.append(contentsOf: bytes.prefix(size))
        }
        return output
    }
}

@Test(.loopbackGate) @MainActor func realClosedMarketRefreshDoesNotCreateQFQCache() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = try ClosedCacheAppOpenD()
    let serving = server.serveClosedMarket()
    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    try store.addStock(code: "AAPL")
    var settings = StrategySettings(); settings.enabled = true; settings.minStrike = "200"
    store.settings(stockID: "us.AAPL", strategy: .cc).wrappedValue = settings
    store.portText = String(server.port); store.savePort()
    store.refresh()
    while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
    try await serving.value
    #expect(store.record(.us).message.contains("休市"))
    #expect(store.connectionFault == nil)
    #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("qfq-history-cache.json").path))
    #expect(store.storageError == nil && store.historyError == nil)
}

@Test(.loopbackGate) @MainActor func marketStateNoneZeroTreatedAsClosedNotConnectionError() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = try ClosedCacheAppOpenD()
    let serving = server.serveClosedMarket(state: 0)
    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    try store.addStock(code: "AAPL")
    var settings = StrategySettings(); settings.enabled = true; settings.minStrike = "200"
    store.settings(stockID: "us.AAPL", strategy: .cc).wrappedValue = settings
    store.portText = String(server.port); store.savePort()
    store.refresh()
    while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
    try await serving.value
    #expect(store.record(.us).message.contains("休市"))
    #expect(store.connectionFault == nil)
}

@Test @MainActor func midScanConnectionFailurePreservesPreviousHealthyResults() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    try store.addStock(code: "AAPL")
    var settings = StrategySettings(); settings.enabled = true; settings.maxStrike = "200"
    store.settings(stockID: "us.AAPL", strategy: .csp).wrappedValue = settings

    let stock = try WatchStock(market: .us, code: "AAPL")
    let healthyAt = Date()
    let policy = try EffectivePolicy(settings: settings, strategy: .csp, market: .us, spot: 190)
    var healthyRow = StockResult(stock: stock, strategy: .csp)
    healthyRow.candidates = [Candidate(
        evidence: OptionEvidence(
            id: "us.AAPL261218P00180000", stockID: "us.AAPL", strategy: .csp, expiry: "2026-12-18",
            dte: 14, spot: 190, strike: 180, multiplier: 100, bid: 2.1, ask: 2.2, tick: 0.05,
            openInterest: 500, delta: -0.2, iv: 0.35, rv: 0.2, cnyRate: 7.2, earningsBlocked: false,
            receivedAt: healthyAt, spotObservedAt: healthyAt
        ),
        policy: policy,
        sellLimit: 2.15, fee: 3, netPremium: 212, holdingYield: 0.012, annualYield: 0.31, distance: 0.06, collateral: 18000, spread: 0.046
    )]
    let healthyResult = MarketResult(market: .us, startedAt: healthyAt, completedAt: healthyAt, stocks: [healthyRow])

    let failedAt = healthyAt.addingTimeInterval(600)
    var emptyFailedRow = StockResult(stock: stock, strategy: .csp)
    emptyFailedRow.incomplete = true
    var failedResult = MarketResult(market: .us, startedAt: failedAt, completedAt: failedAt, stocks: [emptyFailedRow])
    failedResult.connectionFailure = "与本机 OpenD 的连接中断"
    let failedSnapshot = failedResult

    actor Counter { var count = 0; func next() -> Int { count += 1; return count } }
    let counter = Counter()
    store.scan = { _, _, _ in
        let call = await counter.next()
        return .result(call == 1 ? healthyResult : failedSnapshot)
    }

    store.refresh()
    while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.record(.us).result?.stocks.first?.candidates.count == 1)
    #expect(store.record(.us).lastSuccess == healthyAt)
    #expect(store.record(.us).stale == false)

    store.refresh()
    while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.connectionFault == "与本机 OpenD 的连接中断")
    #expect(store.record(.us).stale == true)
    #expect(store.record(.us).result?.stocks.first?.candidates.count == 1)
    #expect(store.record(.us).lastSuccess == healthyAt)
}

@Test @MainActor func batch2ContractFixesDuplicateStockCorruptLockAgentBridgeAndRefreshProgress() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lynx-b2-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    // 1. Duplicate stock in addConfiguredStock throws explicit error instead of silently succeeding.
    let store = AppStore(preview: true, configurationURL: folder.appendingPathComponent("configuration.json"))
    var csp = StrategySettings(); csp.enabled = true; csp.maxStrike = "200"
    let cc = StrategySettings()
    do {
        _ = try await store.addConfiguredStock(query: "AAPL", market: .us, csp: csp, cc: cc)
        Issue.record("Expected duplicate stock error for AAPL")
    } catch {
        #expect(error.localizedDescription.contains("已在关注列表中"))
    }

    // 2. Corrupt config blocks insertStock and AgentBridge writes without mutating in-memory state.
    let corruptURL = folder.appendingPathComponent("corrupt.json")
    try Data("{bad json".utf8).write(to: corruptURL)
    let corruptStore = AppStore(preview: false, configurationURL: corruptURL)
    #expect(!corruptStore.canSave)
    let beforeCount = corruptStore.configuration.stocks.count
    try corruptStore.insertStock(WatchStock(market: .us, code: "NVDA"))
    #expect(corruptStore.configuration.stocks.count == beforeCount)
    let badWrite = await corruptStore.agentHandle(try JSONEncoder().encode(
        AgentRequest(command: "settings.set", arguments: ["appearance": "dark"])
    ))
    let badWriteObj = try #require(JSONSerialization.jsonObject(with: badWrite) as? [String: Any])
    #expect(badWriteObj["ok"] as? Bool == false)
    #expect(corruptStore.preferences.appearance == .system)

    // 3. AgentBridge recommendations/explain validates strategy even with nil result, reflects coverage simulation flag, and pads HK symbols.
    let liveStore = AppStore(preview: false, configurationURL: folder.appendingPathComponent("live.json"))
    let invalidStrategyData = await liveStore.agentHandle(try JSONEncoder().encode(
        AgentRequest(command: "recommendations", arguments: ["market": "hk", "strategy": "INVALID"])
    ))
    let invalidStrategyObj = try #require(JSONSerialization.jsonObject(with: invalidStrategyData) as? [String: Any])
    #expect(invalidStrategyObj["ok"] as? Bool == false)

    liveStore.setCheckAccountCoverage(true)
    let hkStock = try WatchStock(market: .hk, code: "00700")
    var hkRow = StockResult(stock: hkStock, strategy: .csp)
    let hkPolicy = try EffectivePolicy(settings: csp, strategy: .csp, market: .hk, spot: 350)
    let now = Date()
    hkRow.candidates = [Candidate(
        evidence: OptionEvidence(
            id: "hk.TCH261218P340000", stockID: "hk.00700", strategy: .csp, expiry: "2026-12-18",
            dte: 14, spot: 350, strike: 340, multiplier: 100, bid: 4.0, ask: 4.2, tick: 0.1,
            openInterest: 200, delta: -0.2, iv: 0.35, rv: 0.2, cnyRate: 0.92, earningsBlocked: false,
            receivedAt: now, spotObservedAt: now
        ),
        policy: hkPolicy, sellLimit: 4.1, fee: 21, netPremium: 389,
        holdingYield: 0.011, annualYield: 0.28, distance: 0.03, collateral: 34000, spread: 0.048
    )]
    _ = liveStore.records["hk", default: MarketRecord()].accept(MarketResult(market: .hk, startedAt: now, completedAt: now, stocks: [hkRow]))
    let hkQueryData = await liveStore.agentHandle(try JSONEncoder().encode(
        AgentRequest(command: "recommendations", arguments: ["market": "hk", "symbol": "700"])
    ))
    let hkQueryObj = try #require(JSONSerialization.jsonObject(with: hkQueryData) as? [String: Any])
    let hkData = try #require(hkQueryObj["data"] as? [String: Any])
    #expect(hkData["simulation"] as? Bool == false)
    let hkRows = try #require(hkData["result"] as? [[String: Any]])
    #expect(hkRows.count == 1)

    // 4. Port change clears coverage accounts; non-due auto-refresh does not overwrite progress.
    liveStore.coverageAccounts = [OpenDAccountSummary(accID: 1, accType: 1, markets: [.us], maskedLabel: "美股 (***0001)", hasAssets: true)]
    liveStore.portText = "11112"
    liveStore.savePort()
    #expect(liveStore.coverageAccounts.isEmpty)

    liveStore.progress = ""
    liveStore.refresh(manual: false)
    #expect(liveStore.progress.isEmpty)

    // 5. invalidate() immediately clears refreshing so an immediate re-refresh is not swallowed.
    liveStore.setCheckAccountCoverage(false)
    try liveStore.insertStock(hkStock)
    liveStore.settings(stockID: hkStock.id, strategy: .csp).wrappedValue = csp
    let calls = ScanCounter()
    liveStore.scan = { _, _, _ in
        await calls.step()
        try await Task.sleep(for: .milliseconds(200))
        return .closed("休市")
    }
    liveStore.refresh(manual: true)
    #expect(liveStore.refreshing == true)
    while await calls.count == 0 { try await Task.sleep(for: .milliseconds(5)) }
    liveStore.invalidate(.hk)
    #expect(liveStore.refreshing == false)
    liveStore.refresh(manual: true)
    #expect(liveStore.refreshing == true)
    while liveStore.refreshing { try await Task.sleep(for: .milliseconds(10)) }
    #expect(await calls.count == 2)
}

@Test @MainActor func batch3P2Regressions() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))

    // 1. P2-2 + P2-15: checkCoverageAccounts does NOT auto-select if any account has unknown funds,
    //    and recovers connectionMessage when previously faulted.
    store.connectionFault = "连接超时"
    store.connectionMessage = "连接超时"
    store.listRealAccounts = { _ in
        [
            OpenDAccountSummary(accID: 1001, accType: 1, markets: [.us], maskedLabel: "美股 A (***1001)", hasAssets: true),
            OpenDAccountSummary(accID: 1002, accType: 1, markets: [.us], maskedLabel: "美股 B (***1002)", hasAssets: nil)
        ]
    }
    store.setCheckAccountCoverage(true)
    while store.checkingCoverageAccounts { try await Task.sleep(for: .milliseconds(10)) }
    #expect(store.coverageAccountID == nil)
    #expect(store.connectionFault == nil)
    #expect(store.connectionMessage.contains("已连接"))
    store.setCheckAccountCoverage(false)

    // 2. P2-14: addConfiguredStock ignores stale invalid input on disabled CC direction.
    var csp = StrategySettings()
    csp.enabled = true
    csp.maxStrike = "130"
    var badDisabledCC = StrategySettings()
    badDisabledCC.enabled = false
    badDisabledCC.minStrike = "not-a-number"
    store.resolve = { _, _, _ in
        var stock = try WatchStock(market: .us, code: "NVDA")
        stock.name = "英伟达"
        return stock
    }
    let added = try await store.addConfiguredStock(query: "NVDA", market: .us, csp: csp, cc: badDisabledCC)
    #expect(added.id == "us.NVDA")
    #expect(added.csp.maxStrike == "130")
    #expect(added.cc.enabled == false)
    #expect(added.cc.minStrike.isEmpty)

    // 3. P2-15: AgentBridge watch.add on already-watched stock returns existing configured WatchStock.
    let dupResp = await store.agentHandle(try JSONEncoder().encode(
        AgentRequest(command: "watch.add", arguments: ["market": "us", "symbol": "NVDA"])
    ))
    let dupObj = try #require(JSONSerialization.jsonObject(with: dupResp) as? [String: Any])
    #expect(dupObj["ok"] as? Bool == true)
    let dupStock = try #require(dupObj["data"] as? [String: Any])
    let dupCSP = try #require(dupStock["csp"] as? [String: Any])
    #expect(dupCSP["maxStrike"] as? String == "130")

    // 4. P2-12: AgentServer.stop() unlinks agent.sock.
    let sockDir = "/tmp/lynx-p2-\(UUID().uuidString.prefix(8))"
    defer { try? FileManager.default.removeItem(atPath: sockDir) }
    let server = try AgentServer(directory: sockDir) { _ in Data("{}".utf8) }
    let sockPath = sockDir + "/agent.sock"
    #expect(FileManager.default.fileExists(atPath: sockPath))
    server.stop()
    #expect(!FileManager.default.fileExists(atPath: sockPath))

    // 5. P2-15: AgentSkill.installationStatus recognizes executable paths containing single quotes.
    let quotedExec = URL(fileURLWithPath: "/Users/O'Brien/Applications/Lynx.app/Contents/MacOS/Lynx")
    let skillDir = folder.appendingPathComponent("skills/lynx")
    try AgentSkill.codex.install(executable: quotedExec, targetFolder: skillDir)
    let state = AgentSkill.codex.installationState(targetFolder: skillDir, executablePath: quotedExec.path)
    #expect(state == .upToDate)
    let status = AgentSkill.codex.installationStatus(targetFolder: skillDir, executablePath: quotedExec.path)
    #expect(status == "已安装 · 已是最新")
}
