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
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) } }
        guard named == 0 else { close(listener); throw OpenDError.transport(errno) }
        port = UInt16(bigEndian: address.sin_port)
    }
    deinit { close(listener) }

    func serve(_ handler: @escaping @Sendable (Int32) throws -> Void) -> Task<Void, Error> {
        let listener = listener
        return Task.detached {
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
        }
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
@Suite(.serialized)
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
            _ = try session.calendarDays(market: 1, begin: "2027-01-01", end: "2027-01-04", verifiedHK2027: true)
            Issue.record("Expected calendar conflict")
        } catch { }
        #expect(try session.calendarDays(market: 1, begin: "2027-01-01", end: "2027-01-04", verifiedHK2027: true).count == 1)
        #expect(try session.calendarDays(market: 1, begin: "2027-01-01", end: "2027-01-04", verifiedHK2027: true).count == 1)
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
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{}}"#)
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"tradeDateList":[]}}"#)
        try respond(client, request: request(client), json: #"{"retType":0,"s2c":{"tradeDateList":[{"time":"2027-01-04","tradeDateType":0}]}}"#)
    }
    try await Task.detached { () throws -> Void in
        let session = BrokerSession(port: server.port)
        #expect(try session.calendarDays(market: 1, begin: "2027-01-01", end: "2027-01-04", verifiedHK2027: true).isEmpty)
        #expect(try session.calendarDays(market: 1, begin: "2027-01-01", end: "2027-01-04", verifiedHK2027: true).isEmpty)
        #expect(try session.calendarDays(market: 1, begin: "2027-01-01", end: "2027-01-04", verifiedHK2027: true).count == 1)
    }.value
    try await serving.value
}

}
