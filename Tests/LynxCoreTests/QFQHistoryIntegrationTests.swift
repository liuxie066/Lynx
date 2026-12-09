import Darwin
import Foundation
import Testing
@testable import LynxCore

private final class QFQServer: @unchecked Sendable {
    let listener: Int32
    let port: UInt16
    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        listener = fd
        guard fd >= 0 else { throw OpenDError.transport(errno) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0, listen(fd, 4) == 0 else { close(fd); throw OpenDError.transport(errno) }
        var noSignal: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) } }
        guard named == 0 else { close(fd); throw OpenDError.transport(errno) }
        port = UInt16(bigEndian: address.sin_port)
    }
    deinit { close(listener) }
    func acceptClient() throws -> Int32 {
        var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        guard poll(&ready, 1, 6000) == 1 else { throw OpenDError.timeout }
        let client = accept(listener, nil, nil)
        guard client >= 0 else { throw OpenDError.transport(errno) }
        var timeout = timeval(tv_sec: 6, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var noSignal: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        return client
    }
    // Socket responders run on GCD, independently of cooperative Swift executor capacity.
    func serve(_ operation: @escaping @Sendable (QFQServer) throws -> Void) -> Task<Void, Error> {
        let finished = AsyncThrowingStream<Void, Error> { continuation in
            DispatchQueue.global().async {
                do { try operation(self); continuation.finish() }
                catch { continuation.finish(throwing: error) }
            }
        }
        return Task { for try await _ in finished { } }
    }
}
private func qfqRead(_ client: Int32, count: Int) throws -> Data {
    var data = Data()
    while data.count < count {
        var bytes = [UInt8](repeating: 0, count: count - data.count)
        let n = recv(client, &bytes, bytes.count, 0)
        guard n > 0 else { throw OpenDError.closed }
        data.append(contentsOf: bytes.prefix(n))
    }
    return data
}
private func qfqRequest(_ client: Int32, proto: UInt32? = 3103) throws -> OpenDFrame {
    while true {
        let header = try qfqRead(client, count: 44)
        let frame = try OpenDFrame.decode(header: header, body: qfqRead(client, count: OpenDFrame.bodyLength(header: header)))
        if frame.protocolID == 1004 {
            try qfqReply(client, to: frame, value: [:])
            continue
        }
        if let proto { #expect(frame.protocolID == proto) }
        return frame
    }
}
private func qfqReply(_ client: Int32, to req: OpenDFrame, value: [String: Any]) throws {
    let json = try JSONSerialization.data(withJSONObject: ["retType": 0, "s2c": value])
    let data = try OpenDFrame(protocolID: req.protocolID, sequenceNumber: req.sequenceNumber, body: json).encoded()
    var offset = 0
    while offset < data.count {
        let n = data.withUnsafeBytes { send(client, $0.baseAddress!.advanced(by: offset), data.count - offset, 0) }
        guard n > 0 else { throw OpenDError.closed }
        offset += n
    }
}
private func qfqHandshake(_ client: Int32) throws {
    try qfqReply(client, to: qfqRequest(client, proto: 1001), value: ["serverVer": 1011, "loginUserID": "42"])
}
private func qfqInput(_ request: OpenDFrame) throws -> [String: Any] {
    let envelope = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
    return try #require(envelope["c2s"] as? [String: Any])
}
private func qfqBar(_ day: String, _ close: Double, blank: Bool = false) -> [String: Any] {
    ["time": day + " 00:00:00", "isBlank": blank, "closePrice": close]
}
private func qfqHistory(_ bars: [[String: Any]], owner: String = "AAPL", next: String? = nil) -> [String: Any] {
    var value: [String: Any] = ["security": ["market": 11, "code": owner], "klList": bars]
    if let next { value["nextReqKey"] = next }
    return value
}
private let qfqToday = "2026-12-08"
private let qfqExpiry = "2026-12-18"
private var qfqSessions: [String] {
    (-50...10).map { MarketDate.adding($0, to: qfqToday, market: .us)! }
}
private var qfqCompletedBars: [[String: Any]] {
    qfqSessions.filter { $0 < qfqToday }.enumerated().map { qfqBar($0.element, 100 + Double($0.offset) * ($0.offset.isMultiple(of: 2) ? 0.4 : 0.1)) }
}
private func qfqTemporaryCache() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LynxQFQTests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("history.json")
}
private func qfqLoad(_ session: BrokerSession) throws -> [String: Double] {
    try session.historyCloses(stock: WatchStock(market: .us, code: "AAPL"), today: qfqToday,
                              sessions: qfqSessions, expiries: [qfqExpiry], calendarEnd: qfqExpiry)
}

@Suite(.serialized, .loopbackGate)
struct QFQHistoryIntegrationTests {
    @Test func coldHistoryFiltersRawBarsAndPreservesRV() async throws {
        let server = try QFQServer()
        let cache = try qfqTemporaryCache()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let serving = server.serve { server in
            let client = try server.acceptClient(); defer { close(client) }
            try qfqHandshake(client)
            let first = try qfqRequest(client)
            let input = try qfqInput(first)
            #expect(input["rehabType"] as? Int == 1)
            #expect(input["klType"] as? Int == 2)
            #expect(input["beginTime"] as? String == MarketDate.adding(-400, to: qfqToday, market: .us))
            let bars = qfqCompletedBars
            try qfqReply(client, to: first, value: qfqHistory(Array(bars.prefix(25)), next: "page2"))
            let second = try qfqRequest(client)
            #expect(try qfqInput(second)["nextReqKey"] as? String == "page2")
            var tail = Array(bars.dropFirst(25))
            tail += [qfqBar(qfqToday, 99999), qfqBar("2020-01-01", 50), qfqBar("2026-12-11", 50),
                     qfqBar("2026-10-01", 50), qfqBar("2026-11-20", -1), qfqBar("2026-11-21", 0),
                     qfqBar("2026-11-22", 300, blank: true)]
            try qfqReply(client, to: second, value: qfqHistory(tail))
            let uncached = try server.acceptClient(); defer { close(uncached) }
            try qfqHandshake(uncached)
            let req = try qfqRequest(uncached)
            #expect(try qfqInput(req)["beginTime"] as? String == MarketDate.adding(-400, to: qfqToday, market: .us))
            try qfqReply(uncached, to: req, value: qfqHistory(qfqCompletedBars))
        }
        let session = BrokerSession(port: server.port, historyCacheURL: cache)
        let closes = try qfqLoad(session)
        let expected = Dictionary(uniqueKeysWithValues: qfqCompletedBars.map { (String(($0["time"] as! String).prefix(10)), $0["closePrice"] as! Double) })
        #expect(closes == expected)
        #expect(StrategyEngine.realizedVolatility(closes: closes, sessions: qfqSessions, today: qfqToday, expiry: qfqExpiry)
                == StrategyEngine.realizedVolatility(closes: expected, sessions: qfqSessions, today: qfqToday, expiry: qfqExpiry))
        session.flushHistoryCache()
        let uncached = BrokerSession(port: server.port) // Default nil URL remains a full cold fetch.
        #expect(try qfqLoad(uncached) == closes)
        try await serving.value
    }

    @Test func warmHistoryUsesShortOverlapAndOnePageInsteadOfFullPagination() async throws {
        let server = try QFQServer()
        let cache = try qfqTemporaryCache()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let serving = server.serve { server in
            let cold = try server.acceptClient(); defer { close(cold) }
            try qfqHandshake(cold)
            try qfqReply(cold, to: qfqRequest(cold), value: qfqHistory(Array(qfqCompletedBars.prefix(25)), next: "second"))
            try qfqReply(cold, to: qfqRequest(cold), value: qfqHistory(Array(qfqCompletedBars.dropFirst(25))))
            let hot = try server.acceptClient(); defer { close(hot) }
            try qfqHandshake(hot)
            let req = try qfqRequest(hot)
            let begin = try #require(qfqInput(req)["beginTime"] as? String)
            #expect(begin > MarketDate.adding(-400, to: qfqToday, market: .us)!)
            let overlap = qfqCompletedBars.filter { String(($0["time"] as! String).prefix(10)) >= begin }
            #expect(overlap.count == 5)
            try qfqReply(hot, to: req, value: qfqHistory(overlap))
        }
        let cold = BrokerSession(port: server.port, historyCacheURL: cache)
        let baseline = try qfqLoad(cold)
        cold.flushHistoryCache()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: cache.path)
        let before = try FileManager.default.attributesOfItem(atPath: cache.path)
        let hot = BrokerSession(port: server.port, historyCacheURL: cache)
        #expect(try qfqLoad(hot) == baseline)
        hot.flushHistoryCache()
        let after = try FileManager.default.attributesOfItem(atPath: cache.path)
        #expect(after[.modificationDate] as? Date == before[.modificationDate] as? Date)
        #expect(after[.systemFileNumber] as? NSNumber == before[.systemFileNumber] as? NSNumber)
        try await serving.value
    }

    @Test(arguments: ["owner", "conflictingDay", "repeatedKey", "interrupted"])
    func incompletePaginationCannotBecomeWarmCache(fault: String) async throws {
        let server = try QFQServer()
        let cache = try qfqTemporaryCache()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let serving = server.serve { server in
            let client = try server.acceptClient(); defer { close(client) }
            try qfqHandshake(client)
            try qfqReply(client, to: qfqRequest(client), value: qfqHistory(Array(qfqCompletedBars.prefix(25)), next: "page2"))
            let next = try qfqRequest(client)
            switch fault {
            case "owner": try qfqReply(client, to: next, value: qfqHistory(Array(qfqCompletedBars.dropFirst(25)), owner: "MSFT"))
            case "conflictingDay":
                let day = String((qfqCompletedBars[0]["time"] as! String).prefix(10))
                try qfqReply(client, to: next, value: qfqHistory([qfqBar(day, 999)]))
            case "repeatedKey": try qfqReply(client, to: next, value: qfqHistory([], next: "page2"))
            default:
                // A valid rejected page ends pagination without exercising transport recovery.
                let frame = try OpenDFrame(protocolID: next.protocolID, sequenceNumber: next.sequenceNumber,
                                          body: Data("{\"retType\":-1,\"errCode\":123}".utf8)).encoded()
                _ = frame.withUnsafeBytes { send(client, $0.baseAddress, $0.count, 0) }
            }
            let fresh = try server.acceptClient(); defer { close(fresh) }
            try qfqHandshake(fresh)
            let req = try qfqRequest(fresh)
            #expect(try qfqInput(req)["beginTime"] as? String == MarketDate.adding(-400, to: qfqToday, market: .us))
            try qfqReply(fresh, to: req, value: qfqHistory(qfqCompletedBars))
        }
        let session = BrokerSession(port: server.port, historyCacheURL: cache)
        do { _ = try qfqLoad(session); Issue.record("Partial history must not return usable closes") } catch { }
        session.flushHistoryCache()
        let fresh = BrokerSession(port: server.port, historyCacheURL: cache)
        #expect(try qfqLoad(fresh).count == qfqCompletedBars.count)
        try await serving.value
    }

    @Test(arguments: ["missing", "revised"])
    func inconsistentWarmOverlapPerformsOneFullRebuild(fault: String) async throws {
        let server = try QFQServer()
        let cache = try qfqTemporaryCache()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let serving = server.serve { server in
            let cold = try server.acceptClient(); defer { close(cold) }
            try qfqHandshake(cold)
            try qfqReply(cold, to: qfqRequest(cold), value: qfqHistory(qfqCompletedBars))
            let hot = try server.acceptClient(); defer { close(hot) }
            try qfqHandshake(hot)
            let warm = try qfqRequest(hot)
            let begin = try #require(qfqInput(warm)["beginTime"] as? String)
            #expect(begin > MarketDate.adding(-400, to: qfqToday, market: .us)!)
            var overlap = qfqCompletedBars.filter { String(($0["time"] as! String).prefix(10)) >= begin }
            if fault == "missing" { overlap = [] }
            else { overlap[0]["closePrice"] = 999 }
            try qfqReply(hot, to: warm, value: qfqHistory(overlap))
            let rebuild = try qfqRequest(hot)
            #expect(try qfqInput(rebuild)["beginTime"] as? String == MarketDate.adding(-400, to: qfqToday, market: .us))
            try qfqReply(hot, to: rebuild, value: qfqHistory(qfqCompletedBars))
            var ready = pollfd(fd: hot, events: Int16(POLLIN), revents: 0)
            #expect(poll(&ready, 1, 150) == 0) // No second rebuild.
        }
        let cold = BrokerSession(port: server.port, historyCacheURL: cache)
        let expected = try qfqLoad(cold)
        cold.flushHistoryCache()
        let hot = BrokerSession(port: server.port, historyCacheURL: cache)
        #expect(try qfqLoad(hot) == expected)
        hot.flushHistoryCache()
        try await serving.value
    }

    @Test func invalidatedWarmBucketRemovalPersistsWhenFullRebuildFails() async throws {
        let server = try QFQServer()
        let cache = try qfqTemporaryCache()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let serving = server.serve { server in
            let cold = try server.acceptClient(); defer { close(cold) }
            try qfqHandshake(cold)
            try qfqReply(cold, to: qfqRequest(cold), value: qfqHistory(qfqCompletedBars))
            let hot = try server.acceptClient(); defer { close(hot) }
            try qfqHandshake(hot)
            try qfqReply(hot, to: qfqRequest(hot), value: qfqHistory([])) // Missing all overlap evidence.
            let rebuild = try qfqRequest(hot)
            #expect(try qfqInput(rebuild)["beginTime"] as? String == MarketDate.adding(-400, to: qfqToday, market: .us))
            let frame = try OpenDFrame(protocolID: rebuild.protocolID, sequenceNumber: rebuild.sequenceNumber,
                                      body: Data("{\"retType\":-1,\"errCode\":123}".utf8)).encoded()
            _ = frame.withUnsafeBytes { send(hot, $0.baseAddress, $0.count, 0) }
            let fresh = try server.acceptClient(); defer { close(fresh) }
            try qfqHandshake(fresh)
            let req = try qfqRequest(fresh)
            #expect(try qfqInput(req)["beginTime"] as? String == MarketDate.adding(-400, to: qfqToday, market: .us))
            try qfqReply(fresh, to: req, value: qfqHistory(qfqCompletedBars))
        }
        let cold = BrokerSession(port: server.port, historyCacheURL: cache)
        _ = try qfqLoad(cold)
        cold.flushHistoryCache()
        let hot = BrokerSession(port: server.port, historyCacheURL: cache)
        do { _ = try qfqLoad(hot); Issue.record("Failed rebuild cannot return stale cached history") } catch { }
        hot.flushHistoryCache()
        let fresh = BrokerSession(port: server.port, historyCacheURL: cache)
        #expect(try qfqLoad(fresh).count == qfqCompletedBars.count)
        try await serving.value
    }

    @Test func twentiethContinuingPageFailsWithoutPublishingPartialHistory() async throws {
        let server = try QFQServer()
        let cache = try qfqTemporaryCache()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let serving = server.serve { server in
            let client = try server.acceptClient(); defer { close(client) }
            try qfqHandshake(client)
            for page in 1...20 {
                let req = try qfqRequest(client)
                try qfqReply(client, to: req, value: qfqHistory([qfqCompletedBars[page - 1]], next: "page-\(page + 1)"))
            }
            var ready = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
            #expect(poll(&ready, 1, 150) == 0) // Hard cap: never request page 21.
            let fresh = try server.acceptClient(); defer { close(fresh) }
            try qfqHandshake(fresh)
            let req = try qfqRequest(fresh)
            #expect(try qfqInput(req)["beginTime"] as? String == MarketDate.adding(-400, to: qfqToday, market: .us))
            try qfqReply(fresh, to: req, value: qfqHistory(qfqCompletedBars))
        }
        let session = BrokerSession(port: server.port, historyCacheURL: cache)
        do { _ = try qfqLoad(session); Issue.record("Page cap must fail without partial history") } catch { }
        session.flushHistoryCache()
        let fresh = BrokerSession(port: server.port, historyCacheURL: cache)
        #expect(try qfqLoad(fresh).count == qfqCompletedBars.count)
        try await serving.value
    }

    @Test func cancellationBetweenPagesDoesNotPersistPartialHistory() async throws {
        let server = try QFQServer()
        let cache = try qfqTemporaryCache()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let (pageSent, continuation) = AsyncStream<Void>.makeStream()
        let serving = server.serve { server in
            let client = try server.acceptClient(); defer { close(client) }
            try qfqHandshake(client)
            try qfqReply(client, to: qfqRequest(client), value: qfqHistory(Array(qfqCompletedBars.prefix(25)), next: "second"))
            continuation.yield(())
            var byte: UInt8 = 0
            let received = recv(client, &byte, 1, 0)
            let code = errno
            #expect(received == 0 || (received < 0 && code == ECONNRESET))
            let fresh = try server.acceptClient(); defer { close(fresh) }
            try qfqHandshake(fresh)
            let req = try qfqRequest(fresh)
            #expect(try qfqInput(req)["beginTime"] as? String == MarketDate.adding(-400, to: qfqToday, market: .us))
            try qfqReply(fresh, to: req, value: qfqHistory(qfqCompletedBars))
        }
        let task = Task.detached {
            let session = BrokerSession(port: server.port, historyCacheURL: cache)
            defer { session.flushHistoryCache() }
            return try qfqLoad(session)
        }
        var iterator = pageSent.makeAsyncIterator()
        _ = await iterator.next()
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do { _ = try await task.value; Issue.record("Expected pagination cancellation") }
        catch is CancellationError { }
        let fresh = BrokerSession(port: server.port, historyCacheURL: cache)
        #expect(try qfqLoad(fresh).count == qfqCompletedBars.count)
        try await serving.value
    }


    @Test(arguments: ["2026-12-08", "2026-12-28"])
    func scanDeferPersistsEarlierCompleteHistoryAfterLaterFatalStock(today: String) async throws {
        let server = try QFQServer()
        let cache = try qfqTemporaryCache()
        defer { try? FileManager.default.removeItem(at: cache.deletingLastPathComponent()) }
        let fixedNow = try #require(MarketDate.formatter(.us, format: "yyyy-MM-dd HH:mm:ss").date(from: today + " 12:00:00"))
        let expiry = MarketDate.adding(10, to: today, market: .us)!
        let baseEnd = min(expiry, "2026-12-31")
        let baseSessions = (-50...10).map { MarketDate.adding($0, to: today, market: .us)! }.filter { $0 <= baseEnd }
        let official = USCalendar.schedule2027()
        let crossesYear = expiry > "2026-12-31"
        let futureSessions = crossesYear ? official.keys.filter { $0 <= expiry }.sorted() : []
        let sessions = (baseSessions + futureSessions).sorted()
        let completed = sessions.filter { $0 < today }
        // Only the scan's trading-date selection is fixed; spot freshness uses real receipt time.
        let observed = MarketDate.formatter(.us, format: "yyyy-MM-dd HH:mm:ss").string(from: Date())
        let serving = server.serve { server in
            let client = try server.acceptClient(); defer { close(client) }
            try qfqHandshake(client)
            try qfqReply(client, to: qfqRequest(client, proto: 3223), value: ["marketInfoList": [
                ["security": ["market": 11, "code": "AAPL"], "marketState": 3]
            ]])
            try qfqReply(client, to: qfqRequest(client, proto: 3203), value: ["snapshotList": [
                ["basic": ["security": ["market": 11, "code": "AAPL"], "curPrice": 200,
                           "secStatus": 1, "isSuspend": false, "updateTime": observed]]
            ]])
            try qfqReply(client, to: qfqRequest(client, proto: 3224), value: ["dateList": [["strikeTime": expiry]]])
            var calendarRequests = 0
            var historyRequest: OpenDFrame?
            while historyRequest == nil {
                let req = try qfqRequest(client, proto: nil)
                if req.protocolID == 3219 {
                    calendarRequests += 1
                    let input = try qfqInput(req)
                    let begin = try #require(input["beginTime"] as? String)
                    let end = try #require(input["endTime"] as? String)
                    #expect(input["market"] as? Int == 2)
                    let days: [[String: Any]]
                    if begin == "2027-01-01" {
                        #expect(crossesYear)
                        #expect(end == expiry)
                        days = official.keys.filter { $0 >= begin && $0 <= end }.sorted().map {
                            ["time": $0, "tradeDateType": official[$0]!] as [String: Any]
                        }
                    } else {
                        #expect(begin == MarketDate.adding(-400, to: today, market: .us))
                        #expect(end == baseEnd)
                        days = baseSessions.filter { $0 >= begin && $0 <= end }.map {
                            ["time": $0, "tradeDateType": 0] as [String: Any]
                        }
                    }
                    try qfqReply(client, to: req, value: ["tradeDateList": days])
                } else {
                    #expect(req.protocolID == 3103)
                    historyRequest = req
                }
            }
            #expect(calendarRequests == (crossesYear ? 2 : 1))
            try qfqReply(client, to: #require(historyRequest), value: qfqHistory(completed.map { qfqBar($0, 200) }))
            try qfqReply(client, to: qfqRequest(client, proto: 3401), value: ["itemList": []])
            try qfqReply(client, to: qfqRequest(client, proto: 3209), value: ["optionChain": []])
            let fatal = try qfqRequest(client, proto: 3203)
            var bytes = try OpenDFrame(protocolID: fatal.protocolID, sequenceNumber: fatal.sequenceNumber, body: Data("{}".utf8)).encoded()
            bytes[16] ^= 1
            _ = bytes.withUnsafeBytes { send(client, $0.baseAddress, $0.count, 0) }
            let warm = try server.acceptClient(); defer { close(warm) }
            try qfqHandshake(warm)
            let request = try qfqRequest(warm)
            let begin = try #require(qfqInput(request)["beginTime"] as? String)
            #expect(begin == completed[completed.count - 5])
            try qfqReply(warm, to: request, value: qfqHistory(completed.filter { $0 >= begin }.map { qfqBar($0, 200) }))
        }
        var first = try WatchStock(market: .us, code: "AAPL")
        first.csp.enabled = true; first.csp.maxStrike = "210"
        var later = try WatchStock(market: .us, code: "MSFT")
        later.csp.enabled = true; later.csp.maxStrike = "210"
        let session = BrokerSession(port: server.port, historyCacheURL: cache)
        let outcome = try session.scan(market: .us, stocks: [first, later], fxToCNY: [.us: 7],
                                       defaults: MarketFilterDefaults(), checkAccountCoverage: false, preferredAccID: nil, now: fixedNow)
        guard case .result(let result) = outcome else { Issue.record("Expected scan result"); return }
        #expect(result.connectionFailure != nil)
        #expect(result.stocks.count == 2)
        #expect(result.stocks[0].incomplete == false)
        #expect(result.stocks[1].incomplete)
        // No explicit flush here: the scan's defer owns persistence even after fatal later I/O.
        let document = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as? [String: Any])
        let stored = try #require(document["stocks"] as? [String: Any])
        #expect(stored["us.AAPL"] != nil)
        #expect(stored["us.MSFT"] == nil)
        let warm = BrokerSession(port: server.port, historyCacheURL: cache)
        #expect(try warm.historyCloses(stock: first, today: today, sessions: sessions, expiries: [expiry], calendarEnd: expiry).count == completed.count)
        try await serving.value
    }

}
