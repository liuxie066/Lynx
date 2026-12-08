import Foundation

public struct QuoteSecurity: Codable, Equatable, Hashable, Sendable {
    public let market: Int
    public let code: String
    public init(market: Int, code: String) { self.market = market; self.code = code }
}

public struct Snapshot: Decodable, Sendable {
    public struct Basic: Decodable, Sendable {
        public let security: QuoteSecurity
        public let name: String?
        public let curPrice: Double?
        public let bidPrice: Double?
        public let askPrice: Double?
        public let lotSize: Int?
        public let updateTime: String?
        public let priceSpread: Double?
        public let isSuspend: Bool?
        public let secStatus: Int?
        public let type: Int?
    }
    public struct Option: Decodable, Sendable {
        public let owner: QuoteSecurity?
        public let strikeTime: String?
        public let strikePrice: Double?
        public let contractSize: Int?
        public let contractSizeFloat: Double?
        public let contractMultiplier: Double?
        public let ownerLotMultiplier: Double?
        public let openInterest: Int?
        public let delta: Double?
        public let impliedVolatility: Double?
        public let type: Int?
    }
    public let basic: Basic
    public let optionExData: Option?

    public var missingOptionFields: [String] {
        var missing: [String] = []
        if basic.bidPrice == nil { missing.append("bidPrice") }
        if basic.askPrice == nil { missing.append("askPrice") }
        if basic.updateTime == nil { missing.append("updateTime") }
        guard let option = optionExData else { return missing + ["optionExData"] }
        if option.owner == nil { missing.append("owner") }
        if option.strikeTime == nil { missing.append("strikeTime") }
        if option.strikePrice == nil { missing.append("strikePrice") }
        if option.contractSize == nil && option.contractSizeFloat == nil { missing.append("contractSize / contractSizeFloat") }
        if option.contractMultiplier == nil { missing.append("contractMultiplier") }
        if option.ownerLotMultiplier == nil { missing.append("ownerLotMultiplier") }
        if option.openInterest == nil { missing.append("openInterest") }
        if option.delta == nil { missing.append("delta") }
        return missing
    }
}

public struct ProbeReport: Sendable {
    public let checkedAt: Date
    public let serverVersion: Int
    public let snapshots: [Snapshot]
    public let notes: [String]
    public init(checkedAt: Date, serverVersion: Int, snapshots: [Snapshot] = [], notes: [String] = []) {
        self.checkedAt = checkedAt
        self.serverVersion = serverVersion
        self.snapshots = snapshots
        self.notes = notes
    }
}

public enum ProbeMode: Sendable {
    case handshake
    case options(market: Market, code: String)
}

public struct OpenDClient: Sendable {
    public let port: UInt16
    public init(port: UInt16 = 11111) { self.port = port }

    // Every run owns a short-lived socket. There is no account or trading API.
    public func probe(_ mode: ProbeMode = .handshake, timeout: Duration = .seconds(20)) async throws -> ProbeReport {
        let worker = Task.detached { try self.run(mode, timeout: timeout) }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    private func run(_ mode: ProbeMode, timeout: Duration) throws -> ProbeReport {
        try Task.checkCancellation()
        let requestedOwner: QuoteSecurity?
        switch mode {
        case .handshake: requestedOwner = nil
        case let .options(market, code):
            let stock = try WatchStock(market: market, code: code)
            requestedOwner = QuoteSecurity(market: market.openDCode, code: stock.code)
        }
        let session = try OpenDSession(port: port, timeout: timeout)
        let handshake: HandshakeReply = try session.request(.initialize, HandshakeRequest())
        guard handshake.serverVer > 0 else { throw OpenDError.invalidResponse }
        if case .handshake = mode {
            return ProbeReport(checkedAt: Date(), serverVersion: handshake.serverVer, snapshots: [],
                               notes: ["协议握手成功；尚未验证市场行情权限。短连接已结束。"])
        }
        guard let owner = requestedOwner else { throw OpenDError.invalidResponse }
        let underlying: SnapshotReply = try session.request(.snapshot, SnapshotRequest(securityList: [owner]))
        guard underlying.snapshotList?.count == 1, let spot = underlying.snapshotList?.first, spot.basic.security == owner else { throw OpenDError.invalidResponse }
        let expiries: ExpiryReply = try session.request(.expiration, OwnerRequest(owner: owner))
        guard let expiry = expiries.dateList?.filter({ ($0.optionExpiryDateDistance ?? -1) >= 0 })
            .compactMap(\.strikeTime).sorted().first else {
            return ProbeReport(checkedAt: Date(), serverVersion: handshake.serverVer, snapshots: [spot], notes: ["未返回有效期权到期日；未验证期权行情。"])
        }
        let chain: ChainReply = try session.request(.chain, ChainRequest(owner: owner, beginTime: expiry, endTime: expiry))
        let securities = Array((chain.optionChain ?? []).flatMap { $0.option ?? [] }
            .flatMap { [$0.call?.basic.security, $0.put?.basic.security].compactMap { $0 } }.prefix(2))
        guard !securities.isEmpty else {
            return ProbeReport(checkedAt: Date(), serverVersion: handshake.serverVer, snapshots: [spot], notes: ["最近到期日期权链为空；未验证期权快照。"])
        }
        let quotes: SnapshotReply = try session.request(.snapshot, SnapshotRequest(securityList: securities))
        let values = quotes.snapshotList ?? []
        guard values.count == securities.count, securities.allSatisfy({ security in
            values.filter { $0.basic.security == security }.count == 1
        }) else { throw OpenDError.invalidResponse }
        return ProbeReport(checkedAt: Date(), serverVersion: handshake.serverVer, snapshots: [spot] + values,
                           notes: ["只读样本：一个标的、一个期限、最多两份期权快照。",
                                   "合约规模字段为原始协议值；计算口径与 OM 一致性尚未验证。"])
    }
}

enum QuoteProtocol: UInt32 {
    case keepAlive = 1004, initialize = 1001, snapshot = 3203, chain = 3209, expiration = 3224, history = 3103, calendar = 3219, marketState = 3223, earnings = 3401, staticInfo = 3202
    // Read-only account query protocols (only used when user explicitly enables account coverage check; never unlock or place orders).
    case trdGetAccList = 2001, trdGetFunds = 2101, trdGetPositionList = 2102
}
struct RequestEnvelope<Body: Encodable>: Encodable { let c2s: Body }
struct ResponseEnvelope<Body: Decodable>: Decodable {
    let retType: Int
    let errCode: Int?
    let retMsg: String?
    let s2c: Body?
    private enum CodingKeys: String, CodingKey { case retType, errCode, retMsg, s2c }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        retType = try container.decode(Int.self, forKey: .retType)
        errCode = try container.decodeIfPresent(Int.self, forKey: .errCode)
        retMsg = try container.decodeIfPresent(String.self, forKey: .retMsg)
        // An error response may have an empty/partial s2c. Preserve its actual error code.
        s2c = retType == 0 ? try container.decodeIfPresent(Body.self, forKey: .s2c) : nil
    }
}
// Only the needed server version is decoded; identity, connection keys and IDs are discarded.
struct FlexibleUInt64: Decodable, Equatable, Sendable {
    let rawValue: UInt64
    init(_ rawValue: UInt64) { self.rawValue = rawValue }
    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let value = try? single.decode(UInt64.self) {
            rawValue = value
        } else if let text = try? single.decode(String.self), let value = UInt64(text) {
            rawValue = value
        } else {
            throw DecodingError.dataCorruptedError(in: single, debugDescription: "Expected UInt64 or numeric string")
        }
    }
}

public struct OpenDAccountSummary: Equatable, Sendable, Identifiable {
    public let accID: UInt64
    public let accType: Int
    public let markets: [Market]
    public let maskedLabel: String
    public let hasAssets: Bool?
    public var id: String { String(accID) }
    public init(accID: UInt64, accType: Int, markets: [Market], maskedLabel: String, hasAssets: Bool? = nil) {
        self.accID = accID
        self.accType = accType
        self.markets = markets
        self.maskedLabel = maskedLabel
        self.hasAssets = hasAssets
    }
    public static func maskedID(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count <= 4 ? "***\(trimmed)" : "***\(trimmed.suffix(4))"
    }
    public static func maskedAccountID(_ accID: UInt64) -> String {
        maskedID(String(accID))
    }
}

struct HandshakeReply: Decodable {
    let serverVer: Int
    let loginUserID: FlexibleUInt64?

    private enum CodingKeys: String, CodingKey { case serverVer, loginUserID }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        serverVer = try container.decode(Int.self, forKey: .serverVer)
        loginUserID = try? container.decodeIfPresent(FlexibleUInt64.self, forKey: .loginUserID)
    }
}
struct TrdGetAccListRequest: Encodable {
    let userID: UInt64
    let trdCategory: Int = 1 // TrdCategory_Security
    let needGeneralSecAccount: Bool = true
}
struct TrdGetAccListReply: Decodable {
    struct TrdAcc: Decodable {
        let trdEnv: Int
        let accID: FlexibleUInt64
        let trdMarketAuthList: [Int]?
        let accType: Int?
        let accStatus: Int?
        let securityFirm: Int?
        let cardNum: String?
        let uniCardNum: String?
    }
    let accList: [TrdAcc]?
}
struct TrdHeaderPayload: Encodable {
    let trdEnv: Int
    let accID: UInt64
    let trdMarket: Int
}
struct TrdGetFundsRequest: Encodable {
    let header: TrdHeaderPayload
    let refreshCache: Bool
    let currency: Int
}
struct TrdGetFundsReply: Decodable {
    struct AccCashInfo: Decodable {
        let currency: Int?
        let cash: Double?
        let availableBalance: Double?
    }
    struct Funds: Decodable {
        let totalAssets: Double?
        let cash: Double?
        let currency: Int?
        let cashInfoList: [AccCashInfo]?
    }
    let funds: Funds?
}
struct TrdGetPositionListRequest: Encodable {
    let header: TrdHeaderPayload
    let refreshCache: Bool
}
struct TrdGetPositionListReply: Decodable {
    struct Position: Decodable {
        let positionSide: Int?
        let code: String
        let qty: Double?
        let canSellQty: Double?
        let secMarket: Int?
        let currency: Int?
        // OM defines avg_cost strictly as OpenD averageCostPrice, never diluted/economic costPrice.
        let averageCostPrice: Double?
    }
    let positionList: [Position]?
}
struct HandshakeRequest: Encodable {
    let clientVer = 300
    let clientID = "Lynx-Swift-Probe"
    let recvNotify = false
    let packetEncAlgo = -1 // Common.PacketEncAlgo_None (0 is legacy encryption)
    let pushProtoFmt = 1
    let programmingLanguage = "Swift"
}
struct SnapshotRequest: Encodable { let securityList: [QuoteSecurity] }
struct SnapshotReply: Decodable { let snapshotList: [Snapshot]? }
struct OwnerRequest: Encodable { let owner: QuoteSecurity }
struct ExpiryReply: Decodable {
    struct Expiry: Decodable { let strikeTime: String?; let optionExpiryDateDistance: Int? }
    let dateList: [Expiry]?
}
struct ChainRequest: Encodable { let owner: QuoteSecurity; let beginTime: String; let endTime: String }
struct ChainReply: Decodable {
    struct StaticInfo: Decodable {
        struct Basic: Decodable { let security: QuoteSecurity; let lotSize: Int?; let secType: Int?; let name: String? }
        struct Option: Decodable { let owner: QuoteSecurity; let strikeTime: String; let strikePrice: Double; let type: Int; let suspend: Bool; let optionStandardType: Int? }
        let basic: Basic
        let optionExData: Option?
    }
    struct Item: Decodable { let call: StaticInfo?; let put: StaticInfo? }
    struct Chain: Decodable { let option: [Item]? }
    let optionChain: [Chain]?
}

final class OpenDSession {
    private var socket: LoopbackSocket?
    var nextNumber: UInt32 = 1
    init(port: UInt16, timeout: Duration) throws { socket = try LoopbackSocket(port: port, timeout: timeout) }

    func close() { socket = nil }
    func resetDeadline(timeout: Duration) { socket?.resetDeadline(timeout: timeout) }

    func request<Input: Encodable, Output: Decodable>(_ proto: QuoteProtocol, _ input: Input) throws -> Output {
        guard let socket else { throw OpenDError.closed }
        let number = nextNumber
        nextNumber += 1
        let body = try JSONEncoder().encode(RequestEnvelope(c2s: input))
        try socket.write(OpenDFrame(protocolID: proto.rawValue, sequenceNumber: number, body: body).encoded())
        let header = try socket.read(count: OpenDFrame.headerSize)
        let payload = try socket.read(count: OpenDFrame.bodyLength(header: header))
        let frame = try OpenDFrame.decode(header: header, body: payload)
        guard frame.protocolID == proto.rawValue, frame.sequenceNumber == number else { throw OpenDError.mismatchedResponse }
        let response: ResponseEnvelope<Output>
        do { response = try JSONDecoder().decode(ResponseEnvelope<Output>.self, from: frame.body) }
        catch { throw OpenDError.invalidResponse }
        guard response.retType == 0 else { throw OpenDError.rejected(protocolID: proto.rawValue, code: response.errCode, message: response.retMsg.map { String($0.prefix(500)) }) }
        guard let value = response.s2c else { throw OpenDError.invalidResponse }
        return value
    }
}

extension OpenDClient {
    public func listRealAccounts(timeout: Duration = .seconds(10)) async throws -> [OpenDAccountSummary] {
        let port = self.port
        let worker = Task.detached {
            try Task.checkCancellation()
            let session = try OpenDSession(port: port, timeout: timeout)
            let handshake: HandshakeReply = try session.request(.initialize, HandshakeRequest())
            guard handshake.serverVer > 0 else { throw OpenDError.invalidResponse }
            let reply: TrdGetAccListReply = try session.request(
                .trdGetAccList,
                TrdGetAccListRequest(userID: handshake.loginUserID?.rawValue ?? 0)
            )
            let prelim = Self.extractRealAccounts(from: reply)
            var assetsByAccID: [UInt64: Bool] = [:]
            for account in prelim {
                var sawFunds = false
                var hasAnyAssets = false
                for market in account.markets {
                    let header = TrdHeaderPayload(trdEnv: 1, accID: account.accID, trdMarket: market.trdMarketCode)
                    let currencyCode = market == .us ? 2 : 1
                    if let fundsReply: TrdGetFundsReply = try? session.request(
                        .trdGetFunds,
                        TrdGetFundsRequest(header: header, refreshCache: false, currency: currencyCode)
                    ), let funds = fundsReply.funds {
                        sawFunds = true
                        let positiveTotal = (funds.totalAssets ?? 0) > 0
                        let positiveCash = (funds.cash ?? 0) > 0
                        let positiveCurrencyCash = funds.cashInfoList?.contains { ($0.cash ?? 0) > 0 } ?? false
                        if positiveTotal || positiveCash || positiveCurrencyCash {
                            hasAnyAssets = true
                            break
                        }
                    }
                }
                if sawFunds {
                    assetsByAccID[account.accID] = hasAnyAssets
                }
            }
            return Self.extractRealAccounts(from: reply, assetsByAccID: assetsByAccID)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    static func extractRealAccounts(
        from reply: TrdGetAccListReply,
        assetsByAccID: [UInt64: Bool] = [:]
    ) -> [OpenDAccountSummary] {
        let summaries: [OpenDAccountSummary] = (reply.accList ?? []).compactMap { acc in
            guard acc.trdEnv == 1 else { return nil } // TrdEnv_Real only
            guard (acc.accStatus ?? 0) == 0 else { return nil } // Active accounts only (exclude disabled/legacy)
            let auth = Set(acc.trdMarketAuthList ?? [])
            var markets: [Market] = []
            if auth.contains(Market.us.trdMarketCode) { markets.append(.us) }
            if auth.contains(Market.hk.trdMarketCode) { markets.append(.hk) }
            guard !markets.isEmpty else { return nil }

            let firmName: String? = switch acc.securityFirm {
            case 1: "富途香港"
            case 2: "富途美国"
            case 3: "富途新加坡"
            case 4: "富途澳洲"
            case 5: "富途日本"
            default: nil
            }
            let typeName: String = switch acc.accType ?? 0 {
            case 1: "现金"
            case 2: "保证金"
            default: "证券"
            }
            let marketTags = markets.map(\.title).joined(separator: "/")
            let displayID: String = {
                if let uni = acc.uniCardNum?.trimmingCharacters(in: .whitespacesAndNewlines), !uni.isEmpty {
                    return OpenDAccountSummary.maskedID(uni)
                }
                if let card = acc.cardNum?.trimmingCharacters(in: .whitespacesAndNewlines), !card.isEmpty {
                    return OpenDAccountSummary.maskedID(card)
                }
                return OpenDAccountSummary.maskedAccountID(acc.accID.rawValue)
            }()
            let hasAssets = assetsByAccID[acc.accID.rawValue]
            let prefix = [firmName, marketTags, typeName].compactMap { $0 }.joined(separator: " · ")
            let assetSuffix = hasAssets.map { $0 ? " · 有资产" : " · 无资产" } ?? ""
            let label = "\(prefix) (\(displayID))\(assetSuffix)"
            return OpenDAccountSummary(
                accID: acc.accID.rawValue,
                accType: acc.accType ?? 0,
                markets: markets,
                maskedLabel: label,
                hasAssets: hasAssets
            )
        }
        return summaries.sorted { lhs, rhs in
            let lRank = lhs.hasAssets == true ? 0 : (lhs.hasAssets == nil ? 1 : 2)
            let rRank = rhs.hasAssets == true ? 0 : (rhs.hasAssets == nil ? 1 : 2)
            if lRank != rRank { return lRank < rRank }
            if lhs.markets.count != rhs.markets.count { return lhs.markets.count > rhs.markets.count }
            return lhs.accID < rhs.accID
        }
    }
}

public struct OpenDInstallation: Equatable, Sendable {
    public let path: String
    public let version: String?
    public let bundleIdentifier: String?

    public init(path: String, version: String?, bundleIdentifier: String?) {
        self.path = path
        self.version = version
        self.bundleIdentifier = bundleIdentifier
    }

    public static func detect(customPath: String? = nil, searchPaths: [String]? = nil) -> OpenDInstallation? {
        let candidates: [String]
        if let searchPaths {
            candidates = searchPaths
        } else {
            var list: [String] = []
            if let customPath, !customPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                list.append(customPath)
            }
            list.append("/Applications/Futu_OpenD.app")
            list.append(NSHomeDirectory() + "/Applications/Futu_OpenD.app")
            candidates = list
        }
        var seen = Set<String>()
        for raw in candidates where seen.insert(raw).inserted {
            if let found = inspect(appPath: raw) { return found }
        }
        return nil
    }

    public static func inspect(appPath: String) -> OpenDInstallation? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: appPath, isDirectory: &isDir), isDir.boolValue else { return nil }
        let appURL = URL(fileURLWithPath: appPath)
        guard appURL.pathExtension.lowercased() == "app" else { return nil }
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        let version = (plist["CFBundleShortVersionString"] as? String) ?? (plist["CFBundleVersion"] as? String)
        let bundleID = plist["CFBundleIdentifier"] as? String
        let lowerName = appURL.lastPathComponent.lowercased()
        let lowerID = (bundleID ?? "").lowercased()
        let lowerExec = ((plist["CFBundleExecutable"] as? String) ?? "").lowercased()
        let looksLikeOpenD = lowerID.contains("futu")
            || lowerID.contains("moomoo")
            || lowerID.contains("opend")
            || lowerName.contains("opend")
            || lowerExec.contains("opend")
        guard looksLikeOpenD else { return nil }
        return OpenDInstallation(path: appPath, version: version, bundleIdentifier: bundleID)
    }
}

public struct OpenDReleaseInfo: Equatable, Sendable {
    public let version: String
    public let downloadURL: URL
    public let expectedBytes: Int64?

    public init(version: String, downloadURL: URL, expectedBytes: Int64? = nil) {
        self.version = version
        self.downloadURL = downloadURL
        self.expectedBytes = expectedBytes
    }

    public static let officialRedirectURL = URL(string: "https://www.futunn.com/download/fetch-lasted-link?name=opend-macos")!
    public static let moomooDownloadPageURL = URL(string: "https://openapi.moomoo.com/")!
}

public struct OpenDInstallProgress: Equatable, Sendable {
    public let step: Int
    public let totalSteps: Int
    public let title: String
    public let detail: String
    public let fraction: Double?

    public init(step: Int, totalSteps: Int = 4, title: String, detail: String, fraction: Double? = nil) {
        self.step = step
        self.totalSteps = totalSteps
        self.title = title
        self.detail = detail
        self.fraction = fraction
    }
}

private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class OfficialHostRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, OpenDInstaller.isOfficialHostURL(url) else {
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }
}

public enum OpenDInstaller {
    public static func isOfficialHostURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else { return false }
        return host == "futunn.com" || host.hasSuffix(".futunn.com")
    }

    public static func validateOfficialDownloadURL(_ url: URL) throws {
        guard isOfficialHostURL(url) else {
            throw AnalysisError.message("拒绝非富途官方下载地址：\(url.absoluteString)")
        }
        let lower = url.lastPathComponent.lowercased()
        guard lower.hasSuffix(".tar.gz") || lower.hasSuffix(".dmg") || lower.hasSuffix(".zip") else {
            throw AnalysisError.message("不支持的官方安装包格式：\(url.lastPathComponent)")
        }
    }

    public static func parseVersion(from url: URL) -> String? {
        let name = url.lastPathComponent
        guard let range = name.range(of: #"[0-9]+\.[0-9]+(?:\.[0-9]+)*"#, options: .regularExpression) else { return nil }
        return String(name[range])
    }

    public static func isNewer(remote: String, than local: String?) -> Bool {
        guard let local, !local.isEmpty else { return true }
        let lhs = remote.split(separator: ".").map { Int($0) ?? 0 }
        let rhs = local.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(lhs.count, rhs.count)
        for index in 0..<count {
            let a = index < lhs.count ? lhs[index] : 0
            let b = index < rhs.count ? rhs[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    public static func checkLatestRelease() async throws -> OpenDReleaseInfo {
        let delegate = NoRedirectSessionDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: OpenDReleaseInfo.officialRedirectURL)
        req.httpMethod = "HEAD"
        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse,
              (300...399).contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location"),
              let resolved = URL(string: location, relativeTo: OpenDReleaseInfo.officialRedirectURL)?.absoluteURL else {
            throw AnalysisError.message("无法解析富途官方 OpenD 下载地址")
        }
        try validateOfficialDownloadURL(resolved)
        guard let version = parseVersion(from: resolved) else {
            throw AnalysisError.message("无法识别官方 OpenD 版本号：\(resolved.lastPathComponent)")
        }
        let strictSession = URLSession(configuration: config, delegate: OfficialHostRedirectDelegate(), delegateQueue: nil)
        defer { strictSession.finishTasksAndInvalidate() }
        var headReq = URLRequest(url: resolved)
        headReq.httpMethod = "HEAD"
        let (_, headResp) = try await strictSession.data(for: headReq)
        if let finalURL = headResp.url, !isOfficialHostURL(finalURL) {
            throw AnalysisError.message("拒绝跳转到非富途官方域名：\(finalURL.absoluteString)")
        }
        let bytes: Int64? = (headResp as? HTTPURLResponse).flatMap {
            let len = $0.expectedContentLength
            return len > 0 ? len : nil
        }
        return OpenDReleaseInfo(version: version, downloadURL: resolved, expectedBytes: bytes)
    }

    public static func install(
        release: OpenDReleaseInfo,
        destinationDirectory: URL? = nil,
        onProgress: @escaping @Sendable (OpenDInstallProgress) -> Void,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws -> OpenDInstallation {
        @Sendable func log(_ text: String) {
            let stamp = Date().formatted(date: .omitted, time: .standard)
            onLog("[\(stamp)] \(text)")
        }

        try Task.checkCancellation()
        onProgress(OpenDInstallProgress(step: 1, title: "解析并校验官方安装包来源", detail: release.downloadURL.absoluteString, fraction: 0.05))
        try validateOfficialDownloadURL(release.downloadURL)
        log("[1/4] 目标版本：\(release.version)")
        log("[1/4] 校验官方来源域名：\(release.downloadURL.host ?? "") ✓")

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("lynx-opend-install-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let archiveURL = workDir.appendingPathComponent(release.downloadURL.lastPathComponent)
        let startTime = Date()
        onProgress(OpenDInstallProgress(step: 2, title: "从富途官方下载 OpenD 安装包", detail: "GET \(release.downloadURL.absoluteString)", fraction: 0.08))
        log("[2/4] 开始下载 \(release.downloadURL.lastPathComponent)")

        let downloadConfig = URLSessionConfiguration.ephemeral
        downloadConfig.timeoutIntervalForRequest = 30
        let downloadSession = URLSession(configuration: downloadConfig, delegate: OfficialHostRedirectDelegate(), delegateQueue: nil)
        defer { downloadSession.finishTasksAndInvalidate() }
        let (bytesStream, response) = try await downloadSession.bytes(from: release.downloadURL)
        if let finalURL = response.url, !isOfficialHostURL(finalURL) {
            throw AnalysisError.message("拒绝跳转到非富途官方域名：\(finalURL.absoluteString)")
        }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AnalysisError.message("官方安装包下载失败（HTTP 非 200）")
        }
        let totalBytes = http.expectedContentLength > 0 ? http.expectedContentLength : (release.expectedBytes ?? 0)
        fm.createFile(atPath: archiveURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: archiveURL)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(65_536)
        var downloaded: Int64 = 0
        var lastUI = Date.distantPast
        var lastLogBytes: Int64 = 0
        for try await byte in bytesStream {
            buffer.append(byte)
            if buffer.count >= 65_536 {
                try Task.checkCancellation()
                try handle.write(contentsOf: buffer)
                downloaded += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                let now = Date()
                if now.timeIntervalSince(lastUI) >= 0.35 {
                    lastUI = now
                    let mb = Double(downloaded) / 1_048_576
                    let totalMB = totalBytes > 0 ? Double(totalBytes) / 1_048_576 : 0
                    let frac = totalBytes > 0 ? min(0.75, 0.08 + 0.67 * Double(downloaded) / Double(totalBytes)) : nil
                    let detail = totalBytes > 0
                        ? String(format: "GET %d %@ · %.1f / %.1f MB", http.statusCode, release.downloadURL.lastPathComponent, mb, totalMB)
                        : String(format: "GET %d %@ · %.1f MB", http.statusCode, release.downloadURL.lastPathComponent, mb)
                    onProgress(OpenDInstallProgress(step: 2, title: "从富途官方下载 OpenD 安装包", detail: detail, fraction: frac))
                    if downloaded - lastLogBytes >= 40 * 1_048_576 {
                        lastLogBytes = downloaded
                        let elapsed = max(0.1, now.timeIntervalSince(startTime))
                        let speed = mb / elapsed
                        log(String(format: "[2/4] 已下载 %.1f / %.1f MB (%.1f MB/s)", mb, totalMB, speed))
                    }
                }
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            downloaded += Int64(buffer.count)
        }
        try handle.close()
        log(String(format: "[2/4] 下载完成（%.1f MB）", Double(downloaded) / 1_048_576))

        try Task.checkCancellation()
        onProgress(OpenDInstallProgress(step: 3, title: "解压并校验 Apple 代码签名", detail: archiveURL.lastPathComponent, fraction: 0.78))
        let extractDir = workDir.appendingPathComponent("extract", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

        var mountedPoint: URL?
        defer {
            if let mountedPoint {
                _ = try? runTool("/usr/bin/hdiutil", ["detach", mountedPoint.path, "-quiet"], onLog: nil)
            }
        }

        let lowerArchive = archiveURL.lastPathComponent.lowercased()
        if lowerArchive.hasSuffix(".tar.gz") {
            log("[3/4] 执行 /usr/bin/tar -xzf 解压归档…")
            try await runToolCancellable("/usr/bin/tar", ["-xzf", archiveURL.path, "-C", extractDir.path]) { line in
                log("[3/4] tar: \(line)")
            }
        } else if lowerArchive.hasSuffix(".zip") {
            log("[3/4] 执行 /usr/bin/ditto -xk 解压归档…")
            try await runToolCancellable("/usr/bin/ditto", ["-xk", archiveURL.path, extractDir.path]) { line in
                log("[3/4] ditto: \(line)")
            }
        }

        var sourceApp = findAppBundle(in: extractDir)
        if sourceApp == nil {
            let dmgURL = lowerArchive.hasSuffix(".dmg") ? archiveURL : findFile(in: extractDir, withExtension: "dmg")
            if let dmgURL {
                let mountDir = workDir.appendingPathComponent("mount", isDirectory: true)
                try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)
                log("[3/4] 挂载磁盘镜像 \(dmgURL.lastPathComponent)…")
                try await runToolCancellable("/usr/bin/hdiutil", ["attach", dmgURL.path, "-nobrowse", "-readonly", "-mountpoint", mountDir.path]) { line in
                    log("[3/4] hdiutil: \(line)")
                }
                mountedPoint = mountDir
                sourceApp = findAppBundle(in: mountDir)
            }
        }

        guard let appBundle = sourceApp else {
            throw AnalysisError.message("安装包中未找到 Futu_OpenD.app，请前往官网手动安装")
        }
        log("[3/4] 已定位应用包：\(appBundle.lastPathComponent)")
        log("[3/4] 校验 Apple 代码签名（codesign --verify --deep --strict）…")
        try await runToolCancellable("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-v", appBundle.path]) { line in
            log("[3/4] codesign: \(line)")
        }
        log("[3/4] 官方代码签名校验通过 ✓")

        try Task.checkCancellation()
        let targetDir: URL
        if let destinationDirectory {
            targetDir = destinationDirectory
        } else if fm.isWritableFile(atPath: "/Applications") {
            targetDir = URL(fileURLWithPath: "/Applications", isDirectory: true)
        } else {
            let userApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
            try fm.createDirectory(at: userApps, withIntermediateDirectories: true)
            targetDir = userApps
        }
        let targetApp = targetDir.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        onProgress(OpenDInstallProgress(step: 4, title: "安装到应用程序目录", detail: targetApp.path, fraction: 0.92))
        log("[4/4] 安装目标：\(targetApp.path)")

        let stagedCopy = workDir.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try fm.copyItem(at: appBundle, to: stagedCopy)
        if fm.fileExists(atPath: targetApp.path) {
            let backup = workDir.appendingPathComponent("Futu_OpenD.backup.app", isDirectory: true)
            try fm.moveItem(at: targetApp, to: backup)
            do {
                try fm.moveItem(at: stagedCopy, to: targetApp)
            } catch {
                try? fm.moveItem(at: backup, to: targetApp)
                throw error
            }
        } else {
            try fm.moveItem(at: stagedCopy, to: targetApp)
        }

        guard let installed = OpenDInstallation.inspect(appPath: targetApp.path) else {
            throw AnalysisError.message("安装完成但无法读取 Futu_OpenD.app 版本信息")
        }
        onProgress(OpenDInstallProgress(step: 4, title: "安装完成", detail: installed.path, fraction: 1.0))
        log("[4/4] 安装成功：Futu_OpenD \(installed.version ?? release.version) (\(installed.path)) ✓")
        return installed
    }

    private static func findAppBundle(in directory: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return nil }
        for case let url as URL in enumerator {
            if url.pathExtension.lowercased() == "app" {
                let name = url.lastPathComponent.lowercased()
                if name.contains("opend") { return url }
                enumerator.skipDescendants()
            }
        }
        return nil
    }

    private static func findFile(in directory: URL, withExtension ext: String) -> URL? {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }
        for case let url as URL in enumerator where url.pathExtension.lowercased() == ext.lowercased() {
            return url
        }
        return nil
    }

    private final class OutputBox: @unchecked Sendable {
        var data = Data()
    }

    private static func runToolCancellable(
        _ executable: String,
        _ arguments: [String],
        onLog: (@Sendable (String) -> Void)?
    ) async throws {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try await withTaskCancellationHandler {
            try await Task.detached {
                try Self.runProcessDrainingPipes(process, executable: executable, onLog: onLog)
            }.value
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        try Task.checkCancellation()
    }

    private static func runTool(_ executable: String, _ arguments: [String], onLog: ((String) -> Void)?) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try runProcessDrainingPipes(process, executable: executable, onLog: onLog)
    }

    private static func runProcessDrainingPipes(_ process: Process, executable: String, onLog: ((String) -> Void)?) throws {
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        // Drain stdout and stderr concurrently to avoid 64KB pipe buffer deadlocks.
        let outBox = OutputBox()
        let errBox = OutputBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        process.waitUntilExit()
        group.wait()
        let combined = [String(data: outBox.data, encoding: .utf8), String(data: errBox.data, encoding: .utf8)]
            .compactMap { $0 }
            .joined(separator: "\n")
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        for line in combined.prefix(30) { onLog?(line) }
        guard process.terminationStatus == 0 else {
            let tail = combined.last ?? "退出码 \(process.terminationStatus)"
            throw AnalysisError.message("命令执行失败（\(URL(fileURLWithPath: executable).lastPathComponent)）：\(tail)")
        }
    }
}
