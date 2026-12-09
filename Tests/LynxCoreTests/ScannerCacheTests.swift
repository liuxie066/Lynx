import Darwin
import Foundation
import Testing
@testable import LynxCore

private final class CacheOpenD: @unchecked Sendable {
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
        let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard result == 0, listen(listener, 1) == 0 else { close(listener); throw OpenDError.transport(errno) }
        var noSignal: Int32 = 1
        _ = setsockopt(listener, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) } }
        guard named == 0 else { close(listener); throw OpenDError.transport(errno) }
        port = UInt16(bigEndian: address.sin_port)
    }
    deinit { close(listener) }

    // Socket responders run on GCD, independently of cooperative Swift executor capacity.
    func serve(_ handler: @escaping @Sendable (Int32) throws -> Void) -> Task<Void, Error> {
        let listener = listener
        let finished = AsyncThrowingStream<Void, Error> { continuation in
            DispatchQueue.global().async {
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
                    try handler(client)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
        return Task { for try await _ in finished { } }
    }
}

private func read(_ client: Int32, count: Int) throws -> Data {
    var output = Data()
    while output.count < count {
        var bytes = [UInt8](repeating: 0, count: count - output.count)
        let size = recv(client, &bytes, bytes.count, 0)
        guard size > 0 else { throw OpenDError.closed }
        output.append(contentsOf: bytes.prefix(size))
    }
    return output
}
private func request(_ client: Int32) throws -> OpenDFrame {
    let header = try read(client, count: 44)
    return try OpenDFrame.decode(header: header, body: read(client, count: OpenDFrame.bodyLength(header: header)))
}
private func respond(_ client: Int32, request: OpenDFrame, json: String, wrongNumber: Bool = false) throws {
    let data = try OpenDFrame(protocolID: request.protocolID, sequenceNumber: request.sequenceNumber + (wrongNumber ? 1 : 0), body: Data(json.utf8)).encoded()
    // Deliberate short writes exercise the client's exact-length reads.
    for start in stride(from: 0, to: data.count, by: 7) {
        let part = data.subdata(in: start..<min(start + 7, data.count))
        let written = part.withUnsafeBytes { send(client, $0.baseAddress, $0.count, 0) }
        guard written == part.count else { throw OpenDError.closed }
    }
}

// Each helper call runs on the same serial worker, as in a market scan.
@Suite(.serialized, .loopbackGate)
struct ScannerCacheTests {
@Test func earningsCacheSharesRawOwnersAndUnknownDates() async throws {
    let server = try CacheOpenD()
    let serving = server.serve { client in
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"serverVer":1011,"loginUserID":1}}"#)
        let first = try request(client)
        #expect(first.protocolID == QuoteProtocol.earnings.rawValue)
        try respond(client, request: first, json: #"{"retType":0,"s2c":{"itemList":[{"security":{"market":11,"code":"AAPL"},"earningsDate":"2026-12-10"},{"security":{"market":11,"code":"MSFT"}}]}}"#)
    }
    try await Task.detached { () throws -> Void in
        let session = BrokerSession(port: server.port)
        let first = try #require(try session.earningsItems(market: 11, begin: "2026-12-08", end: "2026-12-11"))
        let second = try #require(try session.earningsItems(market: 11, begin: "2026-12-08", end: "2026-12-11"))
        #expect(first.count == 2 && second.count == 2)
        #expect(second.first { $0.security.code == "AAPL" }?.earningsDate == "2026-12-10")
        #expect(second.first { $0.security.code == "MSFT" }?.earningsDate == nil)
    }.value
    try await serving.value
}

@Test func missingEarningsListDoesNotPoisonSharedCache() async throws {
    let server = try CacheOpenD()
    let serving = server.serve { client in
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"serverVer":1011}}"#)
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{}}"#)
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"itemList":[]}}"#)
    }
    try await Task.detached { () throws -> Void in
        let session = BrokerSession(port: server.port)
        #expect(try session.earningsItems(market: 11, begin: "2026-12-08", end: "2026-12-11") == nil)
        let next = try session.earningsItems(market: 11, begin: "2026-12-08", end: "2026-12-11")
        #expect(next?.isEmpty == true)
        #expect(try session.earningsItems(market: 11, begin: "2026-12-08", end: "2026-12-11")?.isEmpty == true)
    }.value
    try await serving.value
}

@Test func calendarCacheUsesExactMarketAndRange() async throws {
    let server = try CacheOpenD()
    let serving = server.serve { client in
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"serverVer":1011}}"#)
        for _ in 0..<3 {
            let req = try request(client)
            #expect(req.protocolID == QuoteProtocol.calendar.rawValue)
            try respond(client, request: req, json: #"{"retType":0,"s2c":{"tradeDateList":[{"time":"2026-12-08","tradeDateType":0}]}}"#)
        }
    }
    try await Task.detached { () throws -> Void in
        let session = BrokerSession(port: server.port)
        for _ in 0..<2 {
            #expect(try session.calendarDays(market: 2, begin: "2026-12-08", end: "2026-12-08").count == 1)
        }
        #expect(try session.calendarDays(market: 1, begin: "2026-12-08", end: "2026-12-08").count == 1)
        #expect(try session.calendarDays(market: 2, begin: "2026-12-08", end: "2026-12-09").count == 1)
    }.value
    try await serving.value
}

@Test func invalidCalendarDoesNotBecomeSharedSuccess() async throws {
    let server = try CacheOpenD()
    let serving = server.serve { client in
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"serverVer":1011}}"#)
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"tradeDateList":[{"time":"2026-12-08","tradeDateType":9}]}}"#)
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"tradeDateList":[{"time":"2026-12-08","tradeDateType":0}]}}"#)
    }
    try await Task.detached { () throws -> Void in
        let session = BrokerSession(port: server.port)
        do {
            _ = try session.calendarDays(market: 2, begin: "2026-12-08", end: "2026-12-08")
            Issue.record("Expected invalid calendar")
        } catch { }
        #expect(try session.calendarDays(market: 2, begin: "2026-12-08", end: "2026-12-08").count == 1)
        #expect(try session.calendarDays(market: 2, begin: "2026-12-08", end: "2026-12-08").count == 1)
    }.value
    try await serving.value
}

@Test func hk2027SharedCalendarRequiresOfficialAgreement() async throws {
    let server = try CacheOpenD()
    let serving = server.serve { client in
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"serverVer":1011}}"#)
        // January 4 is a full day; a provider half day must not be cached.
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"tradeDateList":[{"time":"2027-01-04","tradeDateType":1}]}}"#)
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"tradeDateList":[{"time":"2027-01-04","tradeDateType":0}]}}"#)
    }
    try await Task.detached { () throws -> Void in
        let session = BrokerSession(port: server.port)
        do {
            _ = try session.calendarDays(market: 1, begin: "2027-01-01", end: "2027-01-04", verified2027: true)
            Issue.record("Expected calendar conflict")
        } catch { }
        #expect(try session.calendarDays(market: 1, begin: "2027-01-01", end: "2027-01-04", verified2027: true).count == 1)
        #expect(try session.calendarDays(market: 1, begin: "2027-01-01", end: "2027-01-04", verified2027: true).count == 1)
    }.value
    try await serving.value
}

@Test func hk2027StaticScheduleReturnsIndependentValueCopies() {
    var copy = HKCalendar.schedule2027()
    #expect(copy["2027-01-01"] == nil)
    #expect(copy["2027-02-05"] == 1)
    copy["2027-02-05"] = 0
    #expect(HKCalendar.schedule2027()["2027-02-05"] == 1)
}

@Test func earningsCacheSeparatesMarketAndExactWindow() async throws {
    let server = try CacheOpenD()
    let serving = server.serve { client in
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"serverVer":1011}}"#)
        for _ in 0..<3 {
            let req = try request(client)
            #expect(req.protocolID == QuoteProtocol.earnings.rawValue)
            try respond(client, request: req, json: #"{"retType":0,"s2c":{"itemList":[]}}"#)
        }
    }
    try await Task.detached { () throws -> Void in
        let session = BrokerSession(port: server.port)
        #expect(try session.earningsItems(market: 11, begin: "2026-12-08", end: "2026-12-11")?.isEmpty == true)
        #expect(try session.earningsItems(market: 11, begin: "2026-12-08", end: "2026-12-11")?.isEmpty == true)
        #expect(try session.earningsItems(market: 1, begin: "2026-12-08", end: "2026-12-11")?.isEmpty == true)
        #expect(try session.earningsItems(market: 11, begin: "2026-12-09", end: "2026-12-11")?.isEmpty == true)
    }.value
    try await serving.value
}

@Test func emptyHKCalendarDoesNotBecomeSharedEvidence() async throws {
    let server = try CacheOpenD()
    let serving = server.serve { client in
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"serverVer":1011}}"#)
        // Non-2027 base calendar queries must still fail closed on missing/empty lists.
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{}}"#)
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"tradeDateList":[]}}"#)
        // 2027 cross-year probes treat empty OpenD replies as no conflict without caching empty.
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{}}"#)
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"tradeDateList":[]}}"#)
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"tradeDateList":[{"time":"2027-01-04","tradeDateType":0}]}}"#)
    }
    try await Task.detached { () throws -> Void in
        let session = BrokerSession(port: server.port)
        for _ in 0..<2 {
            do {
                _ = try session.calendarDays(market: 1, begin: "2026-12-08", end: "2026-12-31")
                Issue.record("Missing and empty base HK calendar must fail closed")
            } catch { }
        }
        #expect(try session.calendarDays(market: 1, begin: "2027-01-01", end: "2027-01-04", verified2027: true).isEmpty)
        #expect(try session.calendarDays(market: 1, begin: "2027-01-01", end: "2027-01-04", verified2027: true).isEmpty)
        // Because empty 2027 replies are not cached, a subsequent call still queries OpenD and caches agreeing rows.
        #expect(try session.calendarDays(market: 1, begin: "2027-01-01", end: "2027-01-04", verified2027: true).count == 1)
        #expect(try session.calendarDays(market: 1, begin: "2027-01-01", end: "2027-01-04", verified2027: true).count == 1)
    }.value
    try await serving.value
}

@Test func us2027RVCalendarMergesVerifiedScheduleAcrossExpiriesAndCapsCoverage() async throws {
    let today = "2026-12-08"
    let formatter = MarketDate.formatter(.us)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = formatter.timeZone
    let baseDays = (-200...23).map { MarketDate.adding($0, to: today, market: .us)! }.filter {
        let weekday = calendar.component(.weekday, from: formatter.date(from: $0)!)
        return weekday != 1 && weekday != 7
    }.sorted()
    let calendarJSON = try cacheCalendarJSON(baseDays)
    let server = try CacheOpenD()
    let serving = server.serve { client in
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"serverVer":1011}}"#)
        let base = try request(client)
        try expectCalendarRequest(base, market: 2, begin: MarketDate.adding(-400, to: today, market: .us)!, end: "2026-12-31")
        try respond(client, request: base, json: calendarJSON)
        for end in ["2027-01-15", "2027-02-19", "2027-12-31"] {
            let future = try request(client)
            try expectCalendarRequest(future, market: 2, begin: "2027-01-01", end: end)
            // One verified observation is enough to cross-check the supplied fixed table.
            try respond(client, request: future, json: #"{"retType":0,"s2c":{"tradeDateList":[{"time":"2027-01-04","tradeDateType":0}]}}"#)
        }
    }
    try await Task.detached { () throws -> Void in
        let session = BrokerSession(port: server.port)
        let closes = Dictionary(uniqueKeysWithValues: baseDays.filter { $0 < today }.enumerated().map { index, day in
            (day, 100.0 + Double(index) * (index.isMultiple(of: 2) ? 0.4 : 0.1))
        })
        let january = try session.rvCalendar(market: .us, today: today, last: "2027-01-15")
        #expect(january.end == "2027-01-15")
        #expect(january.sessions.contains("2027-01-05"))
        #expect(!january.sessions.contains("2027-01-01"))
        var janRV = StrategyEngine.RVWindowCache(closes: closes, sessions: january.sessions, today: today)
        let expectedJanSessions = baseDays + USCalendar.schedule2027().keys.filter { $0 <= "2027-01-15" }
        let expectedJanRV = try #require(expectedCalendarRV(closes: closes, sessions: expectedJanSessions, today: today, expiry: "2027-01-15"))
        #expect(janRV.value(expiry: "2027-01-15") == expectedJanRV)
        let february = try session.rvCalendar(market: .us, today: today, last: "2027-02-19")
        #expect(february.end == "2027-02-19")
        #expect(!february.sessions.contains("2027-01-18"))
        var febRV = StrategyEngine.RVWindowCache(closes: closes, sessions: february.sessions, today: today)
        let expectedFebSessions = baseDays + USCalendar.schedule2027().keys.filter { $0 <= "2027-02-19" }
        let expectedFebRV = try #require(expectedCalendarRV(closes: closes, sessions: expectedFebSessions, today: today, expiry: "2027-02-19"))
        #expect(febRV.value(expiry: "2027-02-19") == expectedFebRV)
        let capped = try session.rvCalendar(market: .us, today: today, last: "2028-01-21")
        #expect(capped.end == "2027-12-31")
        #expect(capped.sessions.allSatisfy { $0 <= capped.end })
        #expect("2028-01-21" > capped.end)
    }.value
    try await serving.value
}

@Test func rvCalendar2027EmptyProviderMergesStaticScheduleWithoutCaching() async throws {
    let today = "2026-12-08"
    for market in [Market.hk, Market.us] {
        let marketCode = market == .us ? 2 : 1
        for emptyReply in [#"{"retType":0,"s2c":{}}"#, #"{"retType":0,"s2c":{"tradeDateList":[]}}"#] {
            let server = try CacheOpenD()
            let serving = server.serve { client in
                try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"serverVer":1012}}"#)
                let base = try request(client)
                try expectCalendarRequest(base, market: marketCode, begin: MarketDate.adding(-400, to: today, market: market)!, end: "2026-12-31")
                try respond(client, request: base, json: #"{"retType":0,"s2c":{"tradeDateList":[{"time":"2026-12-08","tradeDateType":0}]}}"#)
                let emptyFuture = try request(client)
                try expectCalendarRequest(emptyFuture, market: marketCode, begin: "2027-01-01", end: "2027-01-15")
                try respond(client, request: emptyFuture, json: emptyReply)
                // Empty 2027 reply must not be cached, so a second call probes OpenD again while reusing the cached base.
                let agreeingFuture = try request(client)
                try expectCalendarRequest(agreeingFuture, market: marketCode, begin: "2027-01-01", end: "2027-01-15")
                try respond(client, request: agreeingFuture, json: #"{"retType":0,"s2c":{"tradeDateList":[{"time":"2027-01-04","tradeDateType":0}]}}"#)
            }
            try await Task.detached { () throws -> Void in
                let session = BrokerSession(port: server.port)
                let mergedFromEmpty = try session.rvCalendar(market: market, today: today, last: "2027-01-15")
                #expect(mergedFromEmpty.end == "2027-01-15")
                #expect(mergedFromEmpty.sessions.contains("2026-12-08"))
                #expect(mergedFromEmpty.sessions.contains("2027-01-05"))
                #expect(!mergedFromEmpty.sessions.contains("2027-01-01"))
                let mergedFromAgreeing = try session.rvCalendar(market: market, today: today, last: "2027-01-15")
                #expect(mergedFromAgreeing.end == "2027-01-15")
                #expect(mergedFromAgreeing.sessions == mergedFromEmpty.sessions)
                // Agreeing non-empty reply is cached: third call needs no server round-trip.
                let cached = try session.rvCalendar(market: market, today: today, last: "2027-01-15")
                #expect(cached.sessions == mergedFromAgreeing.sessions)
            }.value
            try await serving.value
        }
    }
}

@Test func us2027RVCalendarConflictCapsCoverageAt2026WithoutCaching() async throws {
    let today = "2026-12-08"
    let server = try CacheOpenD()
    let serving = server.serve { client in
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"serverVer":1011}}"#)
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"tradeDateList":[{"time":"2026-12-08","tradeDateType":0}]}}"#)
        let bad = try request(client)
        try expectCalendarRequest(bad, market: 2, begin: "2027-01-01", end: "2027-01-15")
        try respond(client, request: bad, json: #"{"retType":0,"s2c":{"tradeDateList":[{"time":"2027-01-04","tradeDateType":1}]}}"#)
        // The conflicting future range must not be cached; the valid base stays cached.
        let good = try request(client)
        try expectCalendarRequest(good, market: 2, begin: "2027-01-01", end: "2027-01-15")
        try respond(client, request: good, json: #"{"retType":0,"s2c":{"tradeDateList":[{"time":"2027-01-04","tradeDateType":0}]}}"#)
    }
    try await Task.detached { () throws -> Void in
        let session = BrokerSession(port: server.port)
        let capped = try session.rvCalendar(market: .us, today: today, last: "2027-01-15")
        #expect(capped.end == "2026-12-31")
        #expect(capped.sessions == ["2026-12-08"])
        let recovered = try session.rvCalendar(market: .us, today: today, last: "2027-01-15")
        #expect(recovered.end == "2027-01-15")
        #expect(recovered.sessions.contains("2027-01-05"))
        let cached = try session.rvCalendar(market: .us, today: today, last: "2027-01-15")
        #expect(cached.sessions == recovered.sessions)
    }.value
    try await serving.value
}

}

private func cacheCalendarJSON(_ dates: [String]) throws -> String {
    let value: [String: Any] = ["retType": 0, "s2c": ["tradeDateList": dates.map { ["time": $0, "tradeDateType": 0] as [String: Any] }]]
    return String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
}

private func expectCalendarRequest(_ frame: OpenDFrame, market: Int, begin: String, end: String) throws {
    #expect(frame.protocolID == QuoteProtocol.calendar.rawValue)
    let envelope = try #require(try JSONSerialization.jsonObject(with: frame.body) as? [String: [String: Any]])
    #expect(envelope["c2s"]?["market"] as? Int == market)
    #expect(envelope["c2s"]?["beginTime"] as? String == begin)
    #expect(envelope["c2s"]?["endTime"] as? String == end)
}

// Reference formula uses the expected merged dates, independent of the scanner's RV cache.
private func expectedCalendarRV(closes: [String: Double], sessions: [String], today: String, expiry: String) -> Double? {
    let ordered = Array(Set(sessions)).sorted()
    let futureCount = ordered.filter { $0 >= today && $0 <= expiry }.count
    guard futureCount > 0 else { return nil }
    let count = max(20, futureCount)
    let dates = ordered.filter { $0 < today }.suffix(count + 1)
    let values = dates.compactMap { closes[$0] }
    guard dates.count == count + 1, values.count == count + 1 else { return nil }
    let changes = zip(values, values.dropFirst()).map { log($1 / $0) }
    let mean = changes.reduce(0, +) / Double(count)
    let variance = changes.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(count - 1)
    let annualized = sqrt(252 * variance)
    return (annualized * 1_000_000).rounded() / 1_000_000
}
