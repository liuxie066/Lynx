import Darwin
import Foundation
import Testing
@testable import LynxCore

// Real loopback framing deliberately exercises socket ownership across reconnections.
private final class RecoveryServer: @unchecked Sendable {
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
        guard bound == 0, listen(listener, 4) == 0 else { close(listener); throw OpenDError.transport(errno) }
        var noSignal: Int32 = 1
        _ = setsockopt(listener, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) }
        }
        guard named == 0 else { close(listener); throw OpenDError.transport(errno) }
        port = UInt16(bigEndian: address.sin_port)
    }
    deinit { close(listener) }
    func acceptClient() throws -> Int32 {
        var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        guard poll(&ready, 1, 5000) == 1 else { throw OpenDError.timeout }
        let client = accept(listener, nil, nil)
        guard client >= 0 else { throw OpenDError.transport(errno) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var noSignal: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        return client
    }
    func noReconnect() {
        var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        #expect(poll(&ready, 1, 150) == 0)
    }
    // Socket responders run on GCD, independently of cooperative Swift executor capacity.
    func serve(_ operation: @escaping @Sendable (RecoveryServer) throws -> Void) -> Task<Void, Error> {
        let finished = AsyncThrowingStream<Void, Error> { continuation in
            DispatchQueue.global().async {
                do { try operation(self); continuation.finish() }
                catch { continuation.finish(throwing: error) }
            }
        }
        return Task { for try await _ in finished { } }
    }
}
private func recoveryRead(_ client: Int32, count: Int) throws -> Data {
    var data = Data()
    while data.count < count {
        var bytes = [UInt8](repeating: 0, count: count - data.count)
        let n = recv(client, &bytes, bytes.count, 0)
        guard n > 0 else { throw OpenDError.closed }
        data.append(contentsOf: bytes.prefix(n))
    }
    return data
}
private func recoveryRequest(_ client: Int32, protocolID: UInt32) throws -> OpenDFrame {
    let header = try recoveryRead(client, count: OpenDFrame.headerSize)
    let frame = try OpenDFrame.decode(header: header, body: recoveryRead(client, count: OpenDFrame.bodyLength(header: header)))
    #expect(frame.protocolID == protocolID)
    return frame
}
private func recoverySend(_ client: Int32, _ data: Data) throws {
    var offset = 0
    while offset < data.count {
        let n = data.withUnsafeBytes { send(client, $0.baseAddress!.advanced(by: offset), data.count - offset, 0) }
        guard n > 0 else { throw OpenDError.closed }
        offset += n
    }
}
private func recoveryReply(_ client: Int32, to request: OpenDFrame, s2c: String, sequenceOffset: UInt32 = 0) throws {
    try recoverySend(client, OpenDFrame(protocolID: request.protocolID, sequenceNumber: request.sequenceNumber + sequenceOffset,
                                      body: Data("{\"retType\":0,\"s2c\":\(s2c)}".utf8)).encoded())
}
private func recoveryHandshake(_ client: Int32, user: UInt64 = 42) throws {
    try recoveryReply(client, to: recoveryRequest(client, protocolID: 1001), s2c: "{\"serverVer\":1011,\"loginUserID\":\"\(user)\"}")
}
private struct RecoveryInput: Encodable { let fixture = true }
private struct RecoveryValue: Decodable { let value: Int }

private func recoveryMarketState(_ client: Int32, state: Int) throws {
    try recoveryReply(client, to: recoveryRequest(client, protocolID: 3223),
                      s2c: "{\"marketInfoList\":[{\"security\":{\"market\":11,\"code\":\"AAPL\"},\"marketState\":\(state)}]}")
}
private func recoveryInput(_ frame: OpenDFrame) throws -> [String: Any] {
    let envelope = try #require(JSONSerialization.jsonObject(with: frame.body) as? [String: Any])
    return try #require(envelope["c2s"] as? [String: Any])
}
@discardableResult
private func recoveryRVCalendar(_ client: Int32, market: Market = .us, today: String, expiry: String) throws -> Int {
    let marketCode = market == .us ? 2 : 1
    let firstBegin = try #require(MarketDate.adding(-400, to: today, market: market))
    let firstEnd = min(expiry, String(today.prefix(4)) + "-12-31")
    let first = try recoveryRequest(client, protocolID: 3219)
    let firstInput = try recoveryInput(first)
    #expect(firstInput["market"] as? Int == marketCode)
    #expect(firstInput["beginTime"] as? String == firstBegin)
    #expect(firstInput["endTime"] as? String == firstEnd)
    try recoveryReply(client, to: first, s2c: "{\"tradeDateList\":[{\"time\":\"\(today)\",\"tradeDateType\":0}]}")
    guard today.hasPrefix("2026-"), expiry > "2026-12-31" else { return 1 }
    let secondEnd = min(expiry, "2027-12-31")
    let second = try recoveryRequest(client, protocolID: 3219)
    let secondInput = try recoveryInput(second)
    #expect(secondInput["market"] as? Int == marketCode)
    #expect(secondInput["beginTime"] as? String == "2027-01-01")
    #expect(secondInput["endTime"] as? String == secondEnd)
    let schedule = market == .us ? USCalendar.schedule2027() : HKCalendar.schedule2027()
    let futureDays: [[String: Any]] = schedule.keys
        .filter { $0 >= "2027-01-01" && $0 <= secondEnd }
        .sorted()
        .map { ["time": $0, "tradeDateType": schedule[$0]!] }
    let payload = try JSONSerialization.data(withJSONObject: ["tradeDateList": futureDays])
    try recoveryReply(client, to: second, s2c: String(decoding: payload, as: UTF8.self))
    return 2
}

@Suite(.serialized, .loopbackGate)
struct ScannerPerfStabilityTests {
@Test(arguments: [QuoteProtocol.marketState, .staticInfo, .snapshot, .expiration, .chain, .calendar, .history, .earnings])
func readOnlyProtocolsRecoverOnFreshConnection(proto: QuoteProtocol) async throws {
    let server = try RecoveryServer()
    let serving = server.serve { server in
        let first = try server.acceptClient()
        try recoveryHandshake(first)
        let request = try recoveryRequest(first, protocolID: proto.rawValue)
        // A partial frame must never be resumed on the replacement stream.
        let frame = try OpenDFrame(protocolID: request.protocolID, sequenceNumber: request.sequenceNumber, body: Data("{\"retType\":0,\"s2c\":{\"value\":999}}".utf8)).encoded()
        try recoverySend(first, Data(frame.prefix(49)))
        close(first)
        let second = try server.acceptClient()
        defer { close(second) }
        try recoveryHandshake(second)
        try recoveryReply(second, to: recoveryRequest(second, protocolID: proto.rawValue), s2c: "{\"value\":7}")
    }
    let session = BrokerSession(port: server.port)
    let value: RecoveryValue = try session.request(proto, RecoveryInput())
    #expect(value.value == 7)
    #expect(session.connectionFailure == nil)
    try await serving.value
}

@Test(arguments: [QuoteProtocol.trdGetAccList, .trdGetFunds, .trdGetPositionList])
func accountProtocolsNeverReplay(proto: QuoteProtocol) async throws {
    let server = try RecoveryServer()
    let serving = server.serve { server in
        let client = try server.acceptClient()
        try recoveryHandshake(client)
        _ = try recoveryRequest(client, protocolID: proto.rawValue)
        close(client)
        server.noReconnect()
    }
    let session = BrokerSession(port: server.port)
    do { let _: RecoveryValue = try session.request(proto, RecoveryInput()); Issue.record("Expected closed stream") }
    catch let error as OpenDError { #expect(error == .closed) }
    try await serving.value
}

@Test(arguments: ["checksum", "sequence", "json", "rejected", "malformed", "oversized"])
func invalidFramesAndRejectionsDoNotReconnect(fault: String) async throws {
    let server = try RecoveryServer()
    let serving = server.serve { server in
        let client = try server.acceptClient()
        defer { close(client) }
        try recoveryHandshake(client)
        let req = try recoveryRequest(client, protocolID: 3203)
        var frame = try OpenDFrame(protocolID: req.protocolID, sequenceNumber: req.sequenceNumber + (fault == "sequence" ? 1 : 0),
                                  body: Data((fault == "rejected" ? "{\"retType\":-1,\"errCode\":123}" : fault == "json" ? "not json" : "{\"retType\":0,\"s2c\":{\"value\":7}}").utf8)).encoded()
        if fault == "checksum" { frame[16] ^= 1 }
        if fault == "malformed" { frame[0] = 0 }
        if fault == "oversized" { frame[12] = 0xff; frame[13] = 0xff; frame[14] = 0xff; frame[15] = 0x7f }
        try recoverySend(client, frame)
        // The failed stream must be discarded immediately, before the caller ends its session.
        if fault != "rejected" {
            var byte: UInt8 = 0
            let received = recv(client, &byte, 1, 0)
            // Closing a socket with unread malformed payload may send TCP reset rather than EOF.
            #expect(received == 0 || (received < 0 && errno == ECONNRESET))
        }
        server.noReconnect()
    }
    let session = BrokerSession(port: server.port)
    do { let _: RecoveryValue = try session.request(.snapshot, RecoveryInput()); Issue.record("Expected invalid response") }
    catch let error as OpenDError {
        let expected: OpenDError = switch fault {
        case "checksum": .checksum
        case "sequence": .mismatchedResponse
        case "json": .invalidResponse
        case "malformed": .malformedFrame
        case "oversized": .oversizedFrame
        default: .rejected(protocolID: 3203, code: 123)
        }
        #expect(error == expected)
    }
    try await serving.value
}

@Test func reconnectCannotCombineDifferentLoginIdentities() async throws {
    let server = try RecoveryServer()
    let serving = server.serve { server in
        let first = try server.acceptClient()
        try recoveryHandshake(first, user: 42)
        _ = try recoveryRequest(first, protocolID: 3203)
        close(first)
        let second = try server.acceptClient()
        defer { close(second) }
        try recoveryHandshake(second, user: 43)
        var byte: UInt8 = 0
        #expect(recv(second, &byte, 1, 0) == 0)
        server.noReconnect()
    }
    let session = BrokerSession(port: server.port)
    do { let _: RecoveryValue = try session.request(.snapshot, RecoveryInput()); Issue.record("Expected changed identity to fail") }
    catch { #expect(session.connectionFailure != nil) }
    try await serving.value
}

@Test func recoveryExhaustionStopsAfterOneAdditionalAttempt() async throws {
    let server = try RecoveryServer()
    let serving = server.serve { server in
        for _ in 0..<2 {
            let client = try server.acceptClient()
            try recoveryHandshake(client)
            _ = try recoveryRequest(client, protocolID: 3203)
            close(client)
        }
        server.noReconnect()
    }
    let session = BrokerSession(port: server.port)
    do { let _: RecoveryValue = try session.request(.snapshot, RecoveryInput()); Issue.record("Expected exhausted recovery") }
    catch { #expect(session.connectionFailure != nil) }
    try await serving.value
}

@Test func connectionRefusalIsNotRetried() throws {
    let port: UInt16
    do { let reserved = try RecoveryServer(); port = reserved.port }
    let session = BrokerSession(port: port)
    let start = ContinuousClock.now
    do { let _: RecoveryValue = try session.request(.snapshot, RecoveryInput()); Issue.record("Expected refused connection") }
    catch let error as OpenDError { #expect(error == .transport(ECONNREFUSED)) }
    #expect(start.duration(to: .now) < .seconds(1))
}

@Test func probeDoesNotRecoverEvenWhenHandshakeStreamCloses() async throws {
    let server = try RecoveryServer()
    let serving = server.serve { server in
        let client = try server.acceptClient()
        _ = try recoveryRequest(client, protocolID: 1001)
        close(client)
        server.noReconnect()
    }
    do { _ = try await OpenDClient(port: server.port).probe(); Issue.record("Expected closed probe") }
    catch let error as OpenDError { #expect(error == .closed) }
    try await serving.value
}


@Test func closedMarketSkipsRatesAndAllFurtherIO() async throws {
    let server = try RecoveryServer()
    let serving = server.serve { server in
        let client = try server.acceptClient()
        defer { close(client) }
        try recoveryHandshake(client)
        try recoveryMarketState(client, state: 1)
        var byte: UInt8 = 0
        #expect(recv(client, &byte, 1, 0) == 0)
        server.noReconnect()
    }
    let outcome = try await BrokerScanner(port: server.port).scan(market: .us, stocks: [], fetchRates: {
        Issue.record("Closed market must not fetch FX")
        return [:]
    })
    guard case .closed = outcome else { Issue.record("Expected closed market"); return }
    try await serving.value
}

@Test(arguments: [1, 3])
func scanRetainsOneConnectionAcrossBothMarketChecks(secondState: Int) async throws {
    let server = try RecoveryServer()
    let serving = server.serve { server in
        let client = try server.acceptClient()
        defer { close(client) }
        try recoveryHandshake(client)
        try recoveryMarketState(client, state: 3)
        try recoveryMarketState(client, state: secondState)
        // A close during FX must prevent account lookup, despite its explicit opt-in.
        var byte: UInt8 = 0
        #expect(recv(client, &byte, 1, 0) == 0)
        server.noReconnect()
    }
    let outcome = try await BrokerScanner(port: server.port).scan(market: .us, stocks: [],
                        checkAccountCoverage: secondState == 1, fetchRates: { [.us: 7] })
    if secondState == 1 {
        guard case .closed = outcome else { Issue.record("Expected second check to detect market close"); return }
    } else {
        guard case .result(let result) = outcome else { Issue.record("Expected market result"); return }
        #expect(result.complete)
    }
    try await serving.value
}

@Test func cancellationAfterRatesPreventsSecondMarketCheck() async throws {
    let server = try RecoveryServer()
    let serving = server.serve { server in
        let client = try server.acceptClient()
        defer { close(client) }
        try recoveryHandshake(client)
        try recoveryMarketState(client, state: 3)
        var byte: UInt8 = 0
        #expect(recv(client, &byte, 1, 0) == 0)
        server.noReconnect()
    }
    do {
        _ = try await BrokerScanner(port: server.port).scan(market: .us, stocks: [], fetchRates: {
            withUnsafeCurrentTask { $0?.cancel() }
            throw CancellationError()
        })
        Issue.record("Expected cancellation")
    } catch is CancellationError { }
    try await serving.value
}

@Test(arguments: ["spot", "history", "earnings", "chain", "snapshot"])
func fatalFrameStopsScanAndFillsAllRemainingEnabledStocks(stage: String) async throws {
    let server = try RecoveryServer()
    let today = MarketDate.day(Date(), market: .us)
    let expiry = try #require(MarketDate.adding(10, to: today, market: .us))
    let observed = MarketDate.formatter(.us, format: "yyyy-MM-dd HH:mm:ss").string(from: Date())
    let serving = server.serve { server in
        let client = try server.acceptClient()
        defer { close(client) }
        try recoveryHandshake(client)
        try recoveryMarketState(client, state: 3)
        try recoveryMarketState(client, state: 3)
        let spot = try recoveryRequest(client, protocolID: 3203)
        var failing = spot
        if stage != "spot" {
            try recoveryReply(client, to: spot, s2c: "{\"snapshotList\":[{\"basic\":{\"security\":{\"market\":11,\"code\":\"AAPL\"},\"curPrice\":200,\"secStatus\":1,\"isSuspend\":false,\"updateTime\":\"\(observed)\"}}]}")
            try recoveryReply(client, to: recoveryRequest(client, protocolID: 3224), s2c: "{\"dateList\":[{\"strikeTime\":\"\(expiry)\"}]}")
            try recoveryRVCalendar(client, today: today, expiry: expiry)
            failing = try recoveryRequest(client, protocolID: 3103)
            if stage != "history" {
                try recoveryReply(client, to: failing, s2c: "{\"security\":{\"market\":11,\"code\":\"AAPL\"},\"klList\":[]}")
                failing = try recoveryRequest(client, protocolID: 3401)
                if stage != "earnings" {
                    try recoveryReply(client, to: failing, s2c: "{\"itemList\":[]}")
                    failing = try recoveryRequest(client, protocolID: 3209)
                    if stage != "chain" {
                        try recoveryReply(client, to: failing, s2c: "{\"optionChain\":[{\"option\":[{\"put\":{\"basic\":{\"security\":{\"market\":11,\"code\":\"PUT\"}},\"optionExData\":{\"owner\":{\"market\":11,\"code\":\"AAPL\"},\"strikeTime\":\"\(expiry)\",\"strikePrice\":190,\"type\":2,\"suspend\":false}}}]}]}")
                        failing = try recoveryRequest(client, protocolID: 3203)
                    }
                }
            }
        }
        var bad = try OpenDFrame(protocolID: failing.protocolID, sequenceNumber: failing.sequenceNumber, body: Data("{}".utf8)).encoded()
        bad[16] ^= 1
        try recoverySend(client, bad)
        var byte: UInt8 = 0
        #expect(recv(client, &byte, 1, 0) == 0)
        server.noReconnect()
    }
    var first = try WatchStock(market: .us, code: "AAPL")
    first.csp.enabled = true; first.csp.maxStrike = "210"; first.cc.enabled = true; first.cc.minStrike = "210"
    var second = try WatchStock(market: .us, code: "MSFT")
    second.csp.enabled = true; second.csp.maxStrike = "210"
    let disabled = try WatchStock(market: .us, code: "GOOG")
    var otherMarket = try WatchStock(market: .hk, code: "700")
    otherMarket.cc.enabled = true; otherMarket.cc.minStrike = "400"
    let outcome = try await BrokerScanner(port: server.port).scan(market: .us, stocks: [first, disabled, second, otherMarket], fetchRates: { [.us: 7] })
    guard case .result(let result) = outcome else { Issue.record("Expected incomplete result"); return }
    #expect(result.connectionFailure != nil)
    #expect(!result.complete)
    #expect(result.stocks.count == 3)
    #expect(result.stocks.allSatisfy { $0.incomplete && $0.candidates.isEmpty && $0.reasons == [OpenDError.checksum.localizedDescription] })
    #expect(result.stocks.map(\.stock.id) == [first.id, first.id, second.id])
    try await serving.value
}

@Test func heartbeatFailureUsesSameRecoveryPathAndResetsHeartbeatAge() async throws {
    let server = try RecoveryServer()
    let serving = server.serve { server in
        let first = try server.acceptClient()
        try recoveryHandshake(first)
        try recoveryReply(first, to: recoveryRequest(first, protocolID: 3203), s2c: "{\"value\":1}")
        _ = try recoveryRequest(first, protocolID: 1004)
        close(first)
        let second = try server.acceptClient()
        defer { close(second) }
        try recoveryHandshake(second)
        // Fresh handshake must reset heartbeat age; the next frame is business I/O.
        try recoveryReply(second, to: recoveryRequest(second, protocolID: 3202), s2c: "{\"value\":2}")
    }
    let session = BrokerSession(port: server.port)
    let _: RecoveryValue = try session.request(.snapshot, RecoveryInput())
    session.lastKeepAlive = .now.advanced(by: .seconds(-9))
    let recovered: RecoveryValue = try session.request(.staticInfo, RecoveryInput())
    #expect(recovered.value == 2)
    #expect(session.connectionFailure == nil)
    try await serving.value
}

@Test func cancellationDuringPacingDoesNotConnectOrPublishFailure() async throws {
    let server = try RecoveryServer()
    let task = Task.detached {
        let session = BrokerSession(port: server.port)
        session.calls[QuoteProtocol.chain.rawValue] = .now
        do {
            let _: RecoveryValue = try session.request(.chain, RecoveryInput())
            Issue.record("Expected cancellation during pacing")
        } catch is CancellationError {
            #expect(session.connectionFailure == nil)
            throw CancellationError()
        }
    }
    try await Task.sleep(for: .milliseconds(100))
    task.cancel()
    do { try await task.value; Issue.record("Expected cancelled task") }
    catch is CancellationError { }
    server.noReconnect()
}

@Test func requestAttemptsShareOneMonotonicTwentySecondBudget() async throws {
    let server = try RecoveryServer()
    let serving = server.serve { server in
        for _ in 0..<2 {
            let client = try server.acceptClient()
            defer { close(client) }
            var timeout = timeval(tv_sec: 24, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            try recoveryHandshake(client)
            _ = try recoveryRequest(client, protocolID: 3203)
            // Remain silent until the corresponding attempt deadline closes the stream.
            var byte: UInt8 = 0
            #expect(recv(client, &byte, 1, 0) == 0)
        }
        server.noReconnect()
    }
    let session = BrokerSession(port: server.port)
    let started = ContinuousClock.now
    do { let _: RecoveryValue = try session.request(.snapshot, RecoveryInput()); Issue.record("Expected timeout budget exhaustion") }
    catch let error as OpenDError { #expect(error == .timeout) }
    let elapsed = started.duration(to: .now)
    #expect(elapsed >= .seconds(19))
    #expect(elapsed < .seconds(23))
    #expect(session.connectionFailure != nil)
    try await serving.value
}

@Test func snapshotIndexPreservesContractOrderAndExactSecurityMultiplicity() async throws {
    let server = try RecoveryServer()
    let today = MarketDate.day(Date(), market: .us)
    let expiry = try #require(MarketDate.adding(10, to: today, market: .us))
    let observed = MarketDate.formatter(.us, format: "yyyy-MM-dd HH:mm:ss").string(from: Date())
    let serving = server.serve { server in
        let client = try server.acceptClient()
        defer { close(client) }
        try recoveryHandshake(client)
        try recoveryMarketState(client, state: 3)
        try recoveryMarketState(client, state: 3)
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3203), s2c: "{\"snapshotList\":[{\"basic\":{\"security\":{\"market\":11,\"code\":\"AAPL\"},\"curPrice\":200,\"secStatus\":1,\"isSuspend\":false,\"updateTime\":\"\(observed)\"}}]}")
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3224), s2c: "{\"dateList\":[{\"strikeTime\":\"\(expiry)\"}]}")
        try recoveryRVCalendar(client, today: today, expiry: expiry)
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3103), s2c: #"{"security":{"market":11,"code":"AAPL"},"klList":[]}"#)
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3401), s2c: #"{"itemList":[]}"#)
        let options: [[String: Any]] = ["A", "B", "C", "D"].map { code in
            ["put": ["basic": ["security": ["market": 11, "code": code]],
                     "optionExData": ["owner": ["market": 11, "code": "AAPL"], "strikeTime": expiry,
                                      "strikePrice": 190, "type": 2, "suspend": false]]]
        }
        let chain = try JSONSerialization.data(withJSONObject: ["optionChain": [["option": options]]])
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3209), s2c: String(decoding: chain, as: UTF8.self))
        // C is out of order, A duplicated, B only exists in another market, D is absent.
        let quotes: [[String: Any]] = [(11, "C"), (11, "A"), (1, "B"), (11, "EXTRA"), (11, "A")].map {
            ["basic": ["security": ["market": $0.0, "code": $0.1]]]
        }
        let snapshots = try JSONSerialization.data(withJSONObject: ["snapshotList": quotes])
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3203), s2c: String(decoding: snapshots, as: UTF8.self))
    }
    var stock = try WatchStock(market: .us, code: "AAPL")
    stock.csp.enabled = true; stock.csp.maxStrike = "210"
    let outcome = try await BrokerScanner(port: server.port).scan(market: .us, stocks: [stock], fetchRates: { [.us: 7] })
    guard case .result(let result) = outcome else { Issue.record("Expected result"); return }
    let reasons = try #require(result.stocks.first).reasons.joined(separator: "\n")
    for code in ["A", "B", "D"] { #expect(reasons.contains("\(code)：快照缺失或重复")) }
    #expect(!reasons.contains("C：快照缺失或重复"))
    #expect(result.stocks.first?.incomplete == true)
    #expect(result.connectionFailure == nil)
    try await serving.value
}

@Test func recoveryErrorAllowlistIsExplicit() {
    for error in [OpenDError.closed, .timeout, .transport(EPIPE), .transport(ECONNRESET), .transport(ECONNABORTED)] {
        #expect(BrokerSession.recoverable(error))
    }
    for error in [OpenDError.transport(ECONNREFUSED), .transport(EACCES), .checksum, .invalidResponse,
                  .mismatchedResponse, .malformedFrame, .oversizedFrame,
                  .rejected(protocolID: 3203, code: 1)] {
        #expect(!BrokerSession.recoverable(error))
    }
}

@Test func insufficientRemainingBudgetDoesNotReconnect() async throws {
    let server = try RecoveryServer()
    let serving = server.serve { server in
        let client = try server.acceptClient()
        defer { close(client) }
        var timeout = timeval(tv_sec: 24, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        try recoveryHandshake(client)
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3203), s2c: "{\"value\":1}")
        _ = try recoveryRequest(client, protocolID: 3209)
        var byte: UInt8 = 0
        #expect(recv(client, &byte, 1, 0) == 0)
        server.noReconnect()
    }
    let session = BrokerSession(port: server.port)
    let _: RecoveryValue = try session.request(.snapshot, RecoveryInput())
    // Simulate an existing endpoint reservation that consumes seven seconds of this budget.
    session.calls[QuoteProtocol.chain.rawValue] = .now.advanced(by: .seconds(4))
    do { let _: RecoveryValue = try session.request(.chain, RecoveryInput()); Issue.record("Expected exhausted remaining budget") }
    catch let error as OpenDError { #expect(error == .timeout) }
    #expect(session.connectionFailure != nil)
    try await serving.value
}

@Test func accountCoverageShortOptionMetadataGapFailsClosedEvenWithZeroCandidates() async throws {
    let server = try RecoveryServer()
    let serving = server.serve { server in
        let client = try server.acceptClient()
        defer { close(client) }
        try recoveryHandshake(client)
        try recoveryMarketState(client, state: 3)
        try recoveryMarketState(client, state: 3)
        // Trd_GetAccList (2001): 1 US real account
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 2001),
                          s2c: #"{"accList":[{"trdEnv":1,"accID":99001,"trdMarketAuthList":[2],"accStatus":0,"simAccType":0}]}"#)
        // Trd_GetFunds (2101)
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 2101),
                          s2c: #"{"funds":{"currency":2,"cash":50000}}"#)
        // Trd_GetPositionList (2102): short position with missing snapshot & staticInfo metadata
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 2102),
                          s2c: #"{"positionList":[{"code":"AAPL261218C00200000","secMarket":2,"positionSide":1,"qty":1,"currency":2}]}"#)
        // Qot_GetSecuritySnapshot (3203) -> empty for short option
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3203), s2c: #"{"snapshotList":[]}"#)
        // Qot_GetStaticInfo (3202) -> empty for short option
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3202), s2c: #"{"staticInfoList":[]}"#)
        // Underlying AAPL spot snapshot (fresh, valid) -> 0 expiries -> 0 strategy candidates
        let nowText = MarketDate.formatter(.us, format: "yyyy-MM-dd HH:mm:ss").string(from: Date())
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3203),
                          s2c: "{\"snapshotList\":[{\"basic\":{\"security\":{\"market\":11,\"code\":\"AAPL\"},\"curPrice\":190.0,\"updateTime\":\"\(nowText)\",\"isSuspend\":false,\"secStatus\":1}}]}")
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3224), s2c: #"{"dateList":[]}"#)
        var byte: UInt8 = 0
        #expect(recv(client, &byte, 1, 0) == 0)
        server.noReconnect()
    }
    var stock = try WatchStock(market: .us, code: "AAPL")
    stock.csp.enabled = true
    stock.csp.maxStrike = "200"
    let outcome = try await BrokerScanner(port: server.port).scan(
        market: .us,
        stocks: [stock],
        checkAccountCoverage: true,
        fetchRates: { [.us: 7.2, .hk: 0.92] }
    )
    guard case .result(let result) = outcome else {
        Issue.record("Expected scan result")
        return
    }
    #expect(!result.complete)
    #expect(result.stocks.count == 1)
    #expect(result.stocks[0].candidates.isEmpty)
    #expect(result.stocks[0].incomplete)
    #expect(result.stocks[0].reasons.contains(where: { $0.contains("期权元数据缺失") }))
    try await serving.value
}

@Test func earningsWindowValidatesDateFormatAndNormalizesTimestamps() throws {
    let owner = QuoteSecurity(market: 11, code: "AAPL")
    let decodeItems: (String) throws -> [EarningsReply.Item] = { json in
        try JSONDecoder().decode(EarningsReply.self, from: Data(json.utf8)).itemList ?? []
    }
    // Timestamped date inside window blocks.
    let inside = try decodeItems(#"{"itemList":[{"security":{"market":11,"code":"AAPL"},"earningsDate":"2026-12-15 16:00:00"}]}"#)
    #expect(try BrokerSession.checkEarningsWindow(items: inside, owner: owner, market: .us, begin: "2026-12-12", expiry: "2026-12-18") == true)

    // Valid date outside window does not block.
    let outside = try decodeItems(#"{"itemList":[{"security":{"market":11,"code":"AAPL"},"earningsDate":"2026-12-25"}]}"#)
    #expect(try BrokerSession.checkEarningsWindow(items: outside, owner: owner, market: .us, begin: "2026-12-12", expiry: "2026-12-18") == false)

    // Empty/missing date fails closed (throws).
    let missing = try decodeItems(#"{"itemList":[{"security":{"market":11,"code":"AAPL"},"earningsDate":""}]}"#)
    #expect(throws: Error.self) {
        _ = try BrokerSession.checkEarningsWindow(items: missing, owner: owner, market: .us, begin: "2026-12-12", expiry: "2026-12-18")
    }

    // Malformed date fails closed (throws).
    let malformed = try decodeItems(#"{"itemList":[{"security":{"market":11,"code":"AAPL"},"earningsDate":"2026-13-45"}]}"#)
    #expect(throws: Error.self) {
        _ = try BrokerSession.checkEarningsWindow(items: malformed, owner: owner, market: .us, begin: "2026-12-12", expiry: "2026-12-18")
    }
}

@Test func resolveQueriesETFsInAdditionToEquities() async throws {
    let server = try RecoveryServer()
    let serving = server.serve { server in
        let client = try server.acceptClient()
        defer { close(client) }
        try recoveryHandshake(client)
        // secType 3 (equities) returns no match
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3202),
                          s2c: #"{"staticInfoList":[{"basic":{"security":{"market":11,"code":"AAPL"},"name":"苹果","secType":3}}]}"#)
        // secType 4 (ETFs) returns SPY
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3202),
                          s2c: #"{"staticInfoList":[{"basic":{"security":{"market":11,"code":"SPY"},"name":"标普500 ETF","secType":4}}]}"#)
    }
    let stock = try BrokerSession(port: server.port).resolve(market: .us, query: "标普500")
    #expect(stock.code == "SPY")
    #expect(stock.name == "标普500 ETF")
    try await serving.value
}

@Test(arguments: [
    ("2026-12-08", 1),
    ("2026-12-24", 2),
    ("2026-12-28", 2),
    ("2027-12-25", 1)
])
func rvCalendarMockMatchesSingleAndCrossYearScanWindows(today: String, expectedCalendarRequests: Int) async throws {
    let server = try RecoveryServer()
    let fixedNow = try #require(MarketDate.formatter(.us, format: "yyyy-MM-dd HH:mm:ss").date(from: today + " 12:00:00"))
    let expiry = try #require(MarketDate.adding(10, to: today, market: .us))
    let observed = MarketDate.formatter(.us, format: "yyyy-MM-dd HH:mm:ss").string(from: Date())
    let serving = server.serve { server in
        let client = try server.acceptClient()
        defer { close(client) }
        try recoveryHandshake(client)
        try recoveryMarketState(client, state: 3)
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3203), s2c: "{\"snapshotList\":[{\"basic\":{\"security\":{\"market\":11,\"code\":\"AAPL\"},\"curPrice\":200,\"secStatus\":1,\"isSuspend\":false,\"updateTime\":\"\(observed)\"}}]}")
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3224), s2c: "{\"dateList\":[{\"strikeTime\":\"\(expiry)\"}]}")
        let calendarCount = try recoveryRVCalendar(client, today: today, expiry: expiry)
        #expect(calendarCount == expectedCalendarRequests)
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3103), s2c: #"{"security":{"market":11,"code":"AAPL"},"klList":[]}"#)
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3401), s2c: #"{"itemList":[]}"#)
        try recoveryReply(client, to: recoveryRequest(client, protocolID: 3209), s2c: #"{"optionChain":[]}"#)
        var byte: UInt8 = 0
        #expect(recv(client, &byte, 1, 0) == 0)
        server.noReconnect()
    }
    var stock = try WatchStock(market: .us, code: "AAPL")
    stock.csp.enabled = true; stock.csp.maxStrike = "210"
    let port = server.port
    let outcome = try await Task.detached { [stock] in
        let session = BrokerSession(port: port)
        return try session.scan(
            market: .us,
            stocks: [stock],
            fxToCNY: [.us: 7],
            defaults: MarketFilterDefaults(),
            checkAccountCoverage: false,
            preferredAccID: nil,
            now: fixedNow
        )
    }.value
    guard case .result(let result) = outcome else { Issue.record("Expected scan result"); return }
    #expect(result.connectionFailure == nil)
    #expect(result.stocks.count == 1)
    #expect(result.stocks[0].incomplete == false)
    #expect(result.stocks[0].reasons == ["行权价与期限范围内没有合格合约"])
    try await serving.value
}

}
