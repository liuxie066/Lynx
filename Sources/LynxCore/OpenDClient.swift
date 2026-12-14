import Foundation
import Darwin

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

public enum OpenDProduct: String, Equatable, Sendable {
    case futu
    case moomoo
    case unknown
}

public enum OpenDAppVariant: String, Equatable, Sendable {
    case gui
    case cli
    case unknown
}

struct RawOpenDBundleMetadata: Equatable, Sendable {
    let bundleIdentifier: String?
    let executableName: String?
    let shortVersion: String?
    let bundleVersion: String?
    let unreadableReason: String?

    var diagnosticSummary: String {
        if let unreadableReason { return unreadableReason }
        let exec = executableName ?? "无"
        let id = bundleIdentifier ?? "无"
        let ver = shortVersion ?? "无(CFBundleVersion=\(bundleVersion ?? "无"))"
        return "CFBundleExecutable=\(exec), CFBundleIdentifier=\(id), 版本=\(ver)"
    }
}

public struct OpenDInstallation: Equatable, Sendable {
    public let path: String
    public let version: String?
    public let bundleIdentifier: String?
    public let executableName: String?
    public let product: OpenDProduct
    public let variant: OpenDAppVariant

    /// 仅明确的富途 GUI 允许与富途官方源比较版本并执行「更新到 / 已是最新」。
    public var supportsFutuOfficialUpdate: Bool { product == .futu && variant == .gui }
    /// 仅明确核实的富途 CLI 允许一键触发富途图形版重装。
    public var needsFutuGUIReinstall: Bool { product == .futu && variant == .cli }
    /// 所有已确认 CLI（含富途 CLI 与带旁证 moomoo CLI）统一拦截图形启动与手选保存。
    public var isCLI: Bool { variant == .cli }
    public var isGUI: Bool { variant == .gui }

    public init(
        path: String,
        version: String?,
        bundleIdentifier: String?,
        executableName: String? = nil,
        product: OpenDProduct = .futu,
        variant: OpenDAppVariant = .gui
    ) {
        self.path = path
        self.version = version
        self.bundleIdentifier = bundleIdentifier
        self.executableName = executableName
        self.product = product
        self.variant = variant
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
            list.append("/Applications/moomoo_OpenD.app")
            list.append(NSHomeDirectory() + "/Applications/moomoo_OpenD.app")
            candidates = list
        }
        var seen = Set<String>()
        for raw in candidates {
            let key = URL(fileURLWithPath: raw).standardizedFileURL.path
            guard seen.insert(key).inserted else { continue }
            if let found = inspect(appPath: raw) { return found }
        }
        return nil
    }

    static func isStrictlyInside(child: URL, parent: URL) -> Bool {
        let childParts = child.standardizedFileURL.pathComponents
        let parentParts = parent.standardizedFileURL.pathComponents
        return childParts.count > parentParts.count
            && Array(childParts.prefix(parentParts.count)) == parentParts
    }

    static func containsOpenDToken(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        return lower.range(
            of: #"(?<![a-z])(?:(?:futu|moomoo)[_-]?)?opend(?:gui)?(?![a-z])"#,
            options: .regularExpression
        ) != nil
    }

    static func isValidExecutableName(_ raw: String) -> Bool {
        guard !raw.isEmpty, !raw.contains("/"), !raw.contains("..") else { return false }
        return !raw.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    static func hasSiblingCLIEvidence(nextTo appURL: URL, fileManager: FileManager = .default) -> Bool {
        let parent = appURL.deletingLastPathComponent()
        let markers = ["moomooOpenD.xml", "FutuOpenD.xml", "fixrun.sh"]
        return markers.contains { marker in
            var isDir: ObjCBool = false
            let path = parent.appendingPathComponent(marker).path
            return fileManager.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
        }
    }

    static func isRegularFile(at url: URL) -> Bool {
        var st = stat()
        guard Darwin.lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    static func inspectRawMetadata(appPath: String, fileManager: FileManager = .default) -> RawOpenDBundleMetadata {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: appPath, isDirectory: &isDir), isDir.boolValue else {
            return RawOpenDBundleMetadata(bundleIdentifier: nil, executableName: nil, shortVersion: nil, bundleVersion: nil, unreadableReason: "不可读取（目录不存在）")
        }
        let appURL = URL(fileURLWithPath: appPath, isDirectory: true)
        guard appURL.pathExtension.lowercased() == "app" else {
            return RawOpenDBundleMetadata(bundleIdentifier: nil, executableName: nil, shortVersion: nil, bundleVersion: nil, unreadableReason: "不可读取（非 .app 包）")
        }
        let resolvedApp = appURL.resolvingSymlinksInPath().standardizedFileURL
        var resolvedAppIsDir: ObjCBool = false
        guard fileManager.fileExists(atPath: resolvedApp.path, isDirectory: &resolvedAppIsDir), resolvedAppIsDir.boolValue else {
            return RawOpenDBundleMetadata(bundleIdentifier: nil, executableName: nil, shortVersion: nil, bundleVersion: nil, unreadableReason: "不可读取（应用根目录无效）")
        }

        let contentsURL = resolvedApp.appendingPathComponent("Contents", isDirectory: true)
        let resolvedContents = contentsURL.resolvingSymlinksInPath().standardizedFileURL
        var contentsIsDir: ObjCBool = false
        guard isStrictlyInside(child: resolvedContents, parent: resolvedApp),
              fileManager.fileExists(atPath: resolvedContents.path, isDirectory: &contentsIsDir),
              contentsIsDir.boolValue else {
            return RawOpenDBundleMetadata(bundleIdentifier: nil, executableName: nil, shortVersion: nil, bundleVersion: nil, unreadableReason: "不可读取（Contents 缺失或越界）")
        }

        let plistURL = contentsURL.appendingPathComponent("Info.plist", isDirectory: false)
        let resolvedPlist = plistURL.resolvingSymlinksInPath().standardizedFileURL
        guard isStrictlyInside(child: resolvedPlist, parent: resolvedContents),
              isRegularFile(at: resolvedPlist),
              let data = try? Data(contentsOf: resolvedPlist),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return RawOpenDBundleMetadata(bundleIdentifier: nil, executableName: nil, shortVersion: nil, bundleVersion: nil, unreadableReason: "不可读取（Info.plist 缺失、非常规文件、损坏或越界）")
        }

        func trimmed(_ key: String) -> String? {
            guard let raw = plist[key] as? String else { return nil }
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? nil : clean
        }

        return RawOpenDBundleMetadata(
            bundleIdentifier: trimmed("CFBundleIdentifier"),
            executableName: trimmed("CFBundleExecutable"),
            shortVersion: trimmed("CFBundleShortVersionString"),
            bundleVersion: trimmed("CFBundleVersion"),
            unreadableReason: nil
        )
    }

    public static func inspect(appPath: String) -> OpenDInstallation? {
        let fm = FileManager.default
        let raw = inspectRawMetadata(appPath: appPath, fileManager: fm)
        guard raw.unreadableReason == nil else { return nil }
        guard let execName = raw.executableName, isValidExecutableName(execName) else { return nil }

        let appURL = URL(fileURLWithPath: appPath, isDirectory: true)
        let resolvedApp = appURL.resolvingSymlinksInPath().standardizedFileURL
        let contentsURL = resolvedApp.appendingPathComponent("Contents", isDirectory: true)
        let resolvedContents = contentsURL.resolvingSymlinksInPath().standardizedFileURL
        guard isStrictlyInside(child: resolvedContents, parent: resolvedApp) else { return nil }

        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        let resolvedMacOS = macOSURL.resolvingSymlinksInPath().standardizedFileURL
        var macOSIsDir: ObjCBool = false
        guard isStrictlyInside(child: resolvedMacOS, parent: resolvedContents),
              fm.fileExists(atPath: resolvedMacOS.path, isDirectory: &macOSIsDir),
              macOSIsDir.boolValue else {
            return nil
        }

        let execURL = macOSURL.appendingPathComponent(execName, isDirectory: false)
        let resolvedExec = execURL.resolvingSymlinksInPath().standardizedFileURL
        guard isStrictlyInside(child: resolvedExec, parent: resolvedMacOS),
              isRegularFile(at: resolvedExec),
              fm.isExecutableFile(atPath: resolvedExec.path) else {
            return nil
        }

        let bundleID = raw.bundleIdentifier
        let lowerID = (bundleID ?? "").lowercased()
        let lowerExec = execName.lowercased()

        let classification: (OpenDProduct, OpenDAppVariant)?
        if bundleID == "cn.futu.FutuOpenDGUI" && execName == "Futu_OpenD" {
            classification = (.futu, .gui)
        } else if bundleID == "cn.futu.FutuOpenDGUI" && lowerExec == "futuopend" {
            classification = (.futu, .cli)
        } else if lowerID.contains("moomoo") && (containsOpenDToken(lowerID) || containsOpenDToken(execName)) {
            if lowerExec == "moomoo_opend" {
                classification = (.moomoo, .gui)
            } else if lowerExec == "moomooopend" && hasSiblingCLIEvidence(nextTo: appURL, fileManager: fm) {
                classification = (.moomoo, .cli)
            } else {
                classification = (.moomoo, .unknown)
            }
        } else if !lowerID.isEmpty && (containsOpenDToken(lowerID) || containsOpenDToken(execName)) {
            classification = (.unknown, .unknown)
        } else {
            classification = nil
        }

        guard let (product, variant) = classification else { return nil }
        let displayVersion: String? = raw.shortVersion ?? {
            guard let bv = raw.bundleVersion, bv != "0" else { return nil }
            return bv
        }()

        return OpenDInstallation(
            path: appPath,
            version: displayVersion,
            bundleIdentifier: bundleID,
            executableName: execName,
            product: product,
            variant: variant
        )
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

public enum OpenDPreservedBundleKind: Equatable, Sendable {
    case originalBackup
    case concurrentOrUnknown
}

public struct OpenDInstallOutcome: Equatable, Sendable {
    public let installation: OpenDInstallation
    public let remainingMountedPaths: [String]
    public var hasRemainingMounts: Bool { !remainingMountedPaths.isEmpty }

    public init(installation: OpenDInstallation, remainingMountedPaths: [String] = []) {
        self.installation = installation
        self.remainingMountedPaths = remainingMountedPaths
    }
}

public enum OpenDInstallError: LocalizedError, Equatable, Sendable {
    case targetRunning(path: String)
    case targetOccupied(path: String)
    case targetChanged(path: String, reason: String)
    case replacementFailed(reason: String, rolledBack: Bool)
    case rollbackFailed(reason: String, backupPath: String, preservedKind: OpenDPreservedBundleKind = .originalBackup)

    public var errorDescription: String? {
        switch self {
        case .targetRunning(let path):
            return "目标位置的 OpenD 正在运行（\(path)），请先退出 OpenD 后再重新安装或更新。"
        case .targetOccupied(let path):
            return "目标位置已被其他安装进程占用（\(path)），为保护现有应用已中止安装。"
        case .targetChanged(let path, let reason):
            return "\(reason)（\(path)）。"
        case .replacementFailed(let reason, let rolledBack):
            return rolledBack
                ? "安装校验失败，已回滚保留原有 OpenD：\(reason)"
                : "安装 OpenD 失败：\(reason)"
        case .rollbackFailed(let reason, let backupPath, let preservedKind):
            switch preservedKind {
            case .originalBackup:
                return "安装失败且无法自动恢复旧版（\(reason)）。原有 OpenD 备份已保留在：\(backupPath)"
            case .concurrentOrUnknown:
                return "安装失败且无法确认回滚对象身份（\(reason)）。已停止清理，并发或身份未知副本保留在：\(backupPath)"
            }
        }
    }
}

public enum OpenDInstaller {
    public static func normalizeVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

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
        let normalizedRemote = normalizeVersion(remote)
        guard let local else { return !normalizedRemote.isEmpty }
        let normalizedLocal = normalizeVersion(local)
        guard !normalizedLocal.isEmpty else { return !normalizedRemote.isEmpty }
        let lhs = normalizedRemote.split(separator: ".").map { Int($0) ?? 0 }
        let rhs = normalizedLocal.split(separator: ".").map { Int($0) ?? 0 }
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

    struct FileIdentity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
    }

    struct StrictBundleVerificationFailure: Error, Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case cli(executable: String, version: String?)
            case versionMismatch(expected: String, observed: String)
            case missingShortVersion(bundleVersion: String?)
            case invalidOrUnreadable(summary: String)
        }
        let kind: Kind
        let detail: String
    }

    struct InstallCandidate: Sendable {
        let appURL: URL
        let sourceRelativePath: String
        let installation: OpenDInstallation
        let shortVersion: String
    }

    private enum InitialTargetSnapshot: Equatable {
        case absent
        case existing(FileIdentity)
    }

    struct InstallDependencies: Sendable {
        var mountDMG: @Sendable (URL, URL, (@Sendable (String) -> Void)?) async throws -> Void
        var unmountDMG: @Sendable (URL, (@Sendable (String) -> Void)?) -> Bool
        var verifyCodeSignature: @Sendable (URL, Bool, (@Sendable (String) -> Void)?) async throws -> Void
        var copyBundle: @Sendable (URL, URL, (@Sendable (String) -> Void)?) async throws -> Void
        var exchangeAtomic: @Sendable (URL, URL) -> Int32
        var renameExclusive: @Sendable (URL, URL) -> Int32
        var removeBundle: @Sendable (URL) throws -> Void
        var fileIdentity: @Sendable (URL) -> FileIdentity?
        var isTargetRunning: @Sendable (URL) async -> Bool
        var beforeSwap: (@Sendable (URL, URL) async throws -> Void)?
        var beforePostVerify: (@Sendable (URL) -> Void)?

        static func live(isTargetRunning: (@Sendable (URL) async -> Bool)? = nil) -> InstallDependencies {
            InstallDependencies(
                mountDMG: { dmgURL, mountDir, onLog in
                    try await OpenDInstaller.attachDMG(dmgURL: dmgURL, mountDir: mountDir, onLog: onLog)
                },
                unmountDMG: { mountDir, onLog in
                    OpenDInstaller.detachDMG(mountDir: mountDir, onLog: onLog)
                },
                verifyCodeSignature: { appURL, cancellable, onLog in
                    if cancellable {
                        try await OpenDInstaller.runToolCancellable("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-v", appURL.path], onLog: onLog)
                    } else {
                        try OpenDInstaller.runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-v", appURL.path], onLog: onLog)
                    }
                },
                copyBundle: { source, dest, onLog in
                    try await OpenDInstaller.runToolCancellable("/usr/bin/ditto", [source.path, dest.path], onLog: onLog)
                },
                exchangeAtomic: { staged, target in
                    if Darwin.renamex_np(staged.path, target.path, UInt32(RENAME_SWAP)) == 0 {
                        return 0
                    }
                    return errno
                },
                renameExclusive: { staged, target in
                    if Darwin.renamex_np(staged.path, target.path, UInt32(RENAME_EXCL)) == 0 {
                        return 0
                    }
                    return errno
                },
                removeBundle: { url in
                    try FileManager.default.removeItem(at: url)
                },
                fileIdentity: { url in
                    OpenDInstaller.readFileIdentity(at: url)
                },
                isTargetRunning: isTargetRunning ?? { _ in false },
                beforeSwap: nil,
                beforePostVerify: nil
            )
        }
    }

    static func readFileIdentity(at url: URL) -> FileIdentity? {
        var st = stat()
        guard Darwin.lstat(url.path, &st) == 0 else { return nil }
        return FileIdentity(device: st.st_dev, inode: st.st_ino)
    }

    private static func posixErrorText(_ code: Int32) -> String {
        if let ptr = strerror(code) {
            return "\(String(cString: ptr)) (errno \(code))"
        }
        return "errno \(code)"
    }

    static func verifyStrictFutuGUIBundle(
        at appURL: URL,
        expectedVersion: String
    ) -> Result<(installation: OpenDInstallation, shortVersion: String), StrictBundleVerificationFailure> {
        let expected = normalizeVersion(expectedVersion)
        let raw = OpenDInstallation.inspectRawMetadata(appPath: appURL.path)
        guard raw.unreadableReason == nil else {
            return .failure(StrictBundleVerificationFailure(
                kind: .invalidOrUnreadable(summary: raw.diagnosticSummary),
                detail: raw.diagnosticSummary
            ))
        }
        guard let inspected = OpenDInstallation.inspect(appPath: appURL.path) else {
            return .failure(StrictBundleVerificationFailure(
                kind: .invalidOrUnreadable(summary: raw.diagnosticSummary),
                detail: "应用包不完整或非有效 OpenD 图形版（\(raw.diagnosticSummary)）"
            ))
        }
        if inspected.isCLI {
            let exec = inspected.executableName ?? raw.executableName ?? "未知"
            let observed = raw.shortVersion ?? inspected.version
            return .failure(StrictBundleVerificationFailure(
                kind: .cli(executable: exec, version: observed),
                detail: "命令行版 \(exec)（版本 \(observed ?? "未知")）"
            ))
        }
        guard inspected.product == .futu, inspected.variant == .gui else {
            return .failure(StrictBundleVerificationFailure(
                kind: .invalidOrUnreadable(summary: raw.diagnosticSummary),
                detail: "非富途官方图形版（\(raw.diagnosticSummary)）"
            ))
        }
        guard let rawShort = raw.shortVersion, !rawShort.isEmpty else {
            return .failure(StrictBundleVerificationFailure(
                kind: .missingShortVersion(bundleVersion: raw.bundleVersion),
                detail: "缺少 CFBundleShortVersionString（CFBundleVersion=\(raw.bundleVersion ?? "无")）"
            ))
        }
        guard normalizeVersion(rawShort) == expected else {
            return .failure(StrictBundleVerificationFailure(
                kind: .versionMismatch(expected: expected, observed: rawShort),
                detail: "版本不匹配（目标 \(expected)，实测 \(rawShort)）"
            ))
        }
        return .success((installation: inspected, shortVersion: rawShort))
    }

    public static func install(
        release: OpenDReleaseInfo,
        destinationDirectory: URL? = nil,
        isTargetRunning: (@Sendable (URL) async -> Bool)? = nil,
        onProgress: @escaping @Sendable (OpenDInstallProgress) -> Void,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws -> OpenDInstallation {
        try await installOutcome(
            release: release,
            destinationDirectory: destinationDirectory,
            isTargetRunning: isTargetRunning,
            onProgress: onProgress,
            onLog: onLog
        ).installation
    }

    public static func installOutcome(
        release: OpenDReleaseInfo,
        destinationDirectory: URL? = nil,
        isTargetRunning: (@Sendable (URL) async -> Bool)? = nil,
        onProgress: @escaping @Sendable (OpenDInstallProgress) -> Void,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws -> OpenDInstallOutcome {
        @Sendable func log(_ text: String) {
            let stamp = Date().formatted(date: .omitted, time: .standard)
            onLog("[\(stamp)] \(text)")
        }

        try Task.checkCancellation()
        onProgress(OpenDInstallProgress(step: 1, title: "解析并校验官方安装包来源", detail: release.downloadURL.absoluteString, fraction: 0.05))
        try validateOfficialDownloadURL(release.downloadURL)
        let targetVersion = normalizeVersion(release.version)
        guard !targetVersion.isEmpty else {
            throw AnalysisError.message("官方 OpenD 目标版本号为空，已中止安装")
        }
        log("[1/4] 目标版本：\(targetVersion)")
        log("[1/4] 校验官方来源域名：\(release.downloadURL.host ?? "") ✓")

        let fm = FileManager.default
        let downloadDir = fm.temporaryDirectory.appendingPathComponent("lynx-opend-download-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: downloadDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: downloadDir) }

        let archiveURL = downloadDir.appendingPathComponent(release.downloadURL.lastPathComponent)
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

        return try await installFromLocalArchiveOutcome(
            archiveURL: archiveURL,
            expectedVersion: targetVersion,
            destinationDirectory: destinationDirectory,
            dependencies: .live(isTargetRunning: isTargetRunning),
            onProgress: onProgress,
            onLog: onLog
        )
    }

    static func installFromLocalArchive(
        archiveURL: URL,
        expectedVersion: String,
        destinationDirectory: URL? = nil,
        workDirectory: URL? = nil,
        dependencies: InstallDependencies = .live(),
        onProgress: @escaping @Sendable (OpenDInstallProgress) -> Void,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws -> OpenDInstallation {
        try await installFromLocalArchiveOutcome(
            archiveURL: archiveURL,
            expectedVersion: expectedVersion,
            destinationDirectory: destinationDirectory,
            workDirectory: workDirectory,
            dependencies: dependencies,
            onProgress: onProgress,
            onLog: onLog
        ).installation
    }

    static func installFromLocalArchiveOutcome(
        archiveURL: URL,
        expectedVersion: String,
        destinationDirectory: URL? = nil,
        workDirectory: URL? = nil,
        dependencies: InstallDependencies = .live(),
        onProgress: @escaping @Sendable (OpenDInstallProgress) -> Void,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws -> OpenDInstallOutcome {
        @Sendable func log(_ text: String) {
            let stamp = Date().formatted(date: .omitted, time: .standard)
            onLog("[\(stamp)] \(text)")
        }

        let targetVersion = normalizeVersion(expectedVersion)
        guard !targetVersion.isEmpty else {
            throw AnalysisError.message("官方 OpenD 目标版本号为空，已中止安装")
        }

        try Task.checkCancellation()
        onProgress(OpenDInstallProgress(step: 3, title: "解压并校验 Apple 代码签名", detail: archiveURL.lastPathComponent, fraction: 0.78))

        let fm = FileManager.default
        let workDir = workDirectory ?? fm.temporaryDirectory.appendingPathComponent("lynx-opend-install-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        let extractDir = workDir.appendingPathComponent("extract", isDirectory: true)
        let mountsRoot = workDir.appendingPathComponent("mounts", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

        var mountedPoints: [URL] = []
        var finalizedOnSuccess = false

        func detachAllTrackedMounts(logWarnings: Bool) {
            var remaining: [URL] = []
            for mp in mountedPoints.reversed() {
                if dependencies.unmountDMG(mp, { line in log("[3/4] hdiutil detach: \(line)") }) {
                    continue
                } else {
                    remaining.append(mp)
                    if logWarnings {
                        log("[3/4] 警告：无法卸载挂载点 \(mp.path)，已保留该目录避免误删挂载卷内容")
                    }
                }
            }
            mountedPoints = remaining.reversed()
        }

        defer {
            if !finalizedOnSuccess {
                detachAllTrackedMounts(logWarnings: true)
            }
            if mountedPoints.isEmpty {
                try? fm.removeItem(at: workDir)
            } else {
                // Only remove non-mount scratch directories; never recursively delete an active mountpoint.
                try? fm.removeItem(at: extractDir)
            }
        }

        let lowerArchive = archiveURL.lastPathComponent.lowercased()
        var isArchiveDir: ObjCBool = false
        let archiveIsDirectory = fm.fileExists(atPath: archiveURL.path, isDirectory: &isArchiveDir) && isArchiveDir.boolValue
        let scanRoot: URL
        if archiveIsDirectory {
            scanRoot = archiveURL
        } else if lowerArchive.hasSuffix(".tar.gz") {
            log("[3/4] 执行 /usr/bin/tar -xzf 解压归档…")
            try await runToolCancellable("/usr/bin/tar", ["-xzf", archiveURL.path, "-C", extractDir.path]) { line in
                log("[3/4] tar: \(line)")
            }
            scanRoot = extractDir
        } else if lowerArchive.hasSuffix(".zip") {
            log("[3/4] 执行 /usr/bin/ditto -xk 解压归档…")
            try await runToolCancellable("/usr/bin/ditto", ["-xk", archiveURL.path, extractDir.path]) { line in
                log("[3/4] ditto: \(line)")
            }
            scanRoot = extractDir
        } else if lowerArchive.hasSuffix(".dmg") {
            scanRoot = extractDir
        } else {
            throw AnalysisError.message("不支持的安装包格式：\(archiveURL.lastPathComponent)")
        }

        try Task.checkCancellation()

        // Stage A: Discover ALL DMGs (names only sort/log, NEVER exclude).
        let dmgEntries: [(url: URL, relativePath: String)]
        if !archiveIsDirectory && lowerArchive.hasSuffix(".dmg") {
            dmgEntries = [(url: archiveURL, relativePath: archiveURL.lastPathComponent)]
        } else {
            let discovered = try enumerateNonSymlinkFiles(in: scanRoot, matchingExtension: "dmg")
            dmgEntries = sortDMGEntries(discovered, targetVersion: targetVersion)
        }

        var selectedCandidate: InstallCandidate?
        var stageACLI: [String] = []
        var stageAInvalid: [String] = []

        if !dmgEntries.isEmpty {
            try fm.createDirectory(at: mountsRoot, withIntermediateDirectories: true)
            var matchingGUI: [(candidate: InstallCandidate, mountPoint: URL)] = []
            var mismatchedGUI: [String] = []

            for (index, dmg) in dmgEntries.enumerated() {
                try Task.checkCancellation()
                let mountDir = mountsRoot.appendingPathComponent("dmg-\(index)", isDirectory: true)
                try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)
                log("[3/4] 挂载磁盘镜像 \(dmg.relativePath)…")
                do {
                    try await dependencies.mountDMG(dmg.url, mountDir) { line in
                        log("[3/4] hdiutil: \(line)")
                    }
                } catch {
                    if error is CancellationError || Task.isCancelled { throw error }
                    throw AnalysisError.message("无法挂载安装包镜像 \(dmg.relativePath)：\(error.localizedDescription)，未能完成全部镜像校验，已中止安装并保留原应用")
                }
                // Register mountpoint immediately BEFORE checking cancellation so defer always detaches it.
                mountedPoints.append(mountDir)
                try Task.checkCancellation()

                let appsInDMG: [(url: URL, relativePath: String)]
                do {
                    appsInDMG = try enumerateNonSymlinkAppBundles(in: mountDir)
                } catch {
                    throw AnalysisError.message("无法读取镜像内容 \(dmg.relativePath)：\(error.localizedDescription)，未能完成全部镜像校验，已中止安装并保留原应用")
                }

                var matchedInThisDMG = false
                for app in appsInDMG {
                    let sourcePath = "\(dmg.relativePath) -> \(app.relativePath)"
                    switch verifyStrictFutuGUIBundle(at: app.url, expectedVersion: targetVersion) {
                    case let .success((installed, shortVersion)):
                        matchedInThisDMG = true
                        matchingGUI.append((
                            candidate: InstallCandidate(
                                appURL: app.url,
                                sourceRelativePath: sourcePath,
                                installation: installed,
                                shortVersion: shortVersion
                            ),
                            mountPoint: mountDir
                        ))
                    case let .failure(failure):
                        switch failure.kind {
                        case .cli:
                            log("[3/4] 跳过命令行版：\(sourcePath)（\(failure.detail)）")
                            stageACLI.append("\(sourcePath)（\(failure.detail)）")
                        case .versionMismatch, .missingShortVersion:
                            log("[3/4] 跳过版本不匹配图形版：\(sourcePath)（\(failure.detail)）")
                            mismatchedGUI.append("\(sourcePath)（\(failure.detail)）")
                        case .invalidOrUnreadable:
                            log("[3/4] 跳过无效包：\(sourcePath)（\(failure.detail)）")
                            stageAInvalid.append("\(sourcePath)（\(failure.detail)）")
                        }
                    }
                }

                // Detach non-winning DMGs immediately; only remove from mountedPoints if detach succeeded.
                if !matchedInThisDMG {
                    if dependencies.unmountDMG(mountDir, { line in log("[3/4] hdiutil detach: \(line)") }) {
                        mountedPoints.removeAll { $0.standardizedFileURL == mountDir.standardizedFileURL }
                    } else {
                        log("[3/4] 警告：无法卸载非目标挂载点 \(mountDir.path)，已保留追踪")
                    }
                }
            }

            if matchingGUI.count == 1, let winner = matchingGUI.first {
                selectedCandidate = winner.candidate
            } else if matchingGUI.count > 1 {
                let paths = matchingGUI.map(\.candidate.sourceRelativePath).joined(separator: "；")
                throw AnalysisError.message("安装包镜像中存在多个匹配目标版本 \(targetVersion) 的图形版候选，无法唯一确认：\(paths)")
            } else if !mismatchedGUI.isEmpty {
                let details = mismatchedGUI.joined(separator: "；")
                throw AnalysisError.message("安装包镜像中未找到目标版本 \(targetVersion) 的图形版 Futu_OpenD.app，实测版本不匹配：\(details)")
            }
            // Only when ALL DMGs mounted & scanned cleanly with 0 GUI candidates do we fall through to Stage B.
        }

        // Stage B: Direct bare .app bundles in scanRoot (only when Stage A had no DMGs or cleanly scanned 0 GUI candidates).
        if selectedCandidate == nil {
            let bareApps = try enumerateNonSymlinkAppBundles(in: scanRoot)
            var matchingGUI: [InstallCandidate] = []
            var mismatchedGUI: [String] = []
            var cliList = stageACLI
            var invalidList = stageAInvalid

            for app in bareApps {
                switch verifyStrictFutuGUIBundle(at: app.url, expectedVersion: targetVersion) {
                case let .success((installed, shortVersion)):
                    matchingGUI.append(InstallCandidate(
                        appURL: app.url,
                        sourceRelativePath: app.relativePath,
                        installation: installed,
                        shortVersion: shortVersion
                    ))
                case let .failure(failure):
                    switch failure.kind {
                    case .cli:
                        log("[3/4] 跳过命令行版：\(app.relativePath)（\(failure.detail)）")
                        cliList.append("\(app.relativePath)（\(failure.detail)）")
                    case .versionMismatch, .missingShortVersion:
                        log("[3/4] 跳过版本不匹配图形版：\(app.relativePath)（\(failure.detail)）")
                        mismatchedGUI.append("\(app.relativePath)（\(failure.detail)）")
                    case .invalidOrUnreadable:
                        log("[3/4] 跳过无效包：\(app.relativePath)（\(failure.detail)）")
                        invalidList.append("\(app.relativePath)（\(failure.detail)）")
                    }
                }
            }

            if matchingGUI.count == 1, let winner = matchingGUI.first {
                selectedCandidate = winner
            } else if matchingGUI.count > 1 {
                let paths = matchingGUI.map(\.sourceRelativePath).joined(separator: "；")
                throw AnalysisError.message("安装包中存在多个匹配目标版本 \(targetVersion) 的图形版候选，无法唯一确认：\(paths)")
            } else if !mismatchedGUI.isEmpty {
                let details = mismatchedGUI.joined(separator: "；")
                throw AnalysisError.message("安装包中未找到目标版本 \(targetVersion) 的图形版 Futu_OpenD.app，实测版本不匹配：\(details)")
            } else if !cliList.isEmpty {
                let details = cliList.joined(separator: "；")
                throw AnalysisError.message("安装包中仅发现命令行版 OpenD（\(details)），未找到目标版本 \(targetVersion) 的图形版 Futu_OpenD.app")
            } else if !invalidList.isEmpty {
                let details = invalidList.joined(separator: "；")
                throw AnalysisError.message("安装包中未找到有效的图形版 Futu_OpenD.app（实测：\(details)）")
            } else {
                throw AnalysisError.message("安装包中未找到目标版本 \(targetVersion) 的图形版 Futu_OpenD.app，请前往官网手动安装")
            }
        }

        guard let candidate = selectedCandidate else {
            throw AnalysisError.message("安装包中未找到目标版本 \(targetVersion) 的图形版 Futu_OpenD.app")
        }
        let execName = candidate.installation.executableName ?? "Futu_OpenD"
        log("[3/4] 命中图形版源：\(candidate.sourceRelativePath)（可执行文件=\(execName)，实测版本=\(candidate.shortVersion)）")
        log("[3/4] 校验 Apple 代码签名（codesign --verify --deep --strict）…")
        try await dependencies.verifyCodeSignature(candidate.appURL, true) { line in
            log("[3/4] codesign: \(line)")
        }
        log("[3/4] 官方代码签名校验通过 ✓")

        try Task.checkCancellation()
        let targetDir: URL
        if let destinationDirectory {
            targetDir = destinationDirectory
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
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

        // Pre-check captures identity BEFORE inspect, blocks downgrading an already-installed Futu GUI (F03),
        // and checks identity BEFORE acting on isTargetRunning result (F01).
        let initialTarget: InitialTargetSnapshot
        if fm.fileExists(atPath: targetApp.path) {
            guard let oldID = dependencies.fileIdentity(targetApp) else {
                throw OpenDInstallError.targetChanged(path: targetApp.path, reason: "无法读取既有应用的文件身份，已停止覆盖")
            }
            guard let existingInstalled = OpenDInstallation.inspect(appPath: targetApp.path),
                  existingInstalled.supportsFutuOfficialUpdate || existingInstalled.needsFutuGUIReinstall else {
                let raw = OpenDInstallation.inspectRawMetadata(appPath: targetApp.path)
                throw OpenDInstallError.targetChanged(
                    path: targetApp.path,
                    reason: "目标位置存在非富途官方 OpenD 应用或未知文件（\(raw.diagnosticSummary)），为保护现有文件已中止覆盖"
                )
            }
            guard dependencies.fileIdentity(targetApp) == oldID else {
                throw OpenDInstallError.targetChanged(path: targetApp.path, reason: "目标位置在产品校验期间已被其他进程变更，已停止覆盖以保护当前应用")
            }
            if existingInstalled.supportsFutuOfficialUpdate,
               !isNewer(remote: targetVersion, than: existingInstalled.version) {
                let currentVer = existingInstalled.version ?? "未知"
                throw OpenDInstallError.targetChanged(
                    path: targetApp.path,
                    reason: "目标位置已安装更新或同版本的富途图形版 OpenD（\(currentVer) ≥ \(targetVersion)），已中止覆盖以防止降级"
                )
            }
            let targetWasRunning = await dependencies.isTargetRunning(targetApp)
            guard dependencies.fileIdentity(targetApp) == oldID else {
                throw OpenDInstallError.targetChanged(path: targetApp.path, reason: "目标位置在运行态检查期间已被其他进程变更，已停止覆盖以保护当前应用")
            }
            if targetWasRunning {
                throw OpenDInstallError.targetRunning(path: targetApp.path)
            }
            initialTarget = .existing(oldID)
        } else {
            initialTarget = .absent
        }

        // Stage copy on the same volume as targetApp (outside workDir).
        let stagedApp = targetDir.appendingPathComponent(".Futu_OpenD.staging-\(UUID().uuidString).app", isDirectory: true)
        var stagedOwnsUncommittedCopy = true
        defer {
            if stagedOwnsUncommittedCopy && fm.fileExists(atPath: stagedApp.path) {
                try? dependencies.removeBundle(stagedApp)
            }
        }

        try await dependencies.copyBundle(candidate.appURL, stagedApp) { line in
            log("[4/4] ditto: \(line)")
        }

        // Detach mounted DMG immediately once ditto succeeds.
        detachAllTrackedMounts(logWarnings: true)

        // Verify staged copy strictly before touching targetApp.
        switch verifyStrictFutuGUIBundle(at: stagedApp, expectedVersion: targetVersion) {
        case .success:
            break
        case let .failure(failure):
            throw OpenDInstallError.replacementFailed(reason: "暂存包校验失败：\(failure.detail)", rolledBack: false)
        }
        guard let stagedIdentity = dependencies.fileIdentity(stagedApp) else {
            throw OpenDInstallError.replacementFailed(reason: "无法读取暂存包文件身份", rolledBack: false)
        }

        if let beforeSwap = dependencies.beforeSwap {
            try await beforeSwap(stagedApp, targetApp)
        }

        // Last cancellation point before entering the non-cancellable atomic replacement critical section.
        try Task.checkCancellation()

        // --- ATOMIC REPLACEMENT CRITICAL SECTION (no cancellation abort; real disk outcome wins) ---
        if await dependencies.isTargetRunning(targetApp) {
            throw OpenDInstallError.targetRunning(path: targetApp.path)
        }

        enum PostVerifyOutcome {
            case valid(OpenDInstallation, String)
            case failed(String)
        }

        func verifyInstalledTarget() async -> PostVerifyOutcome {
            dependencies.beforePostVerify?(targetApp)
            guard dependencies.fileIdentity(targetApp) == stagedIdentity else {
                return .failed("目标位置在落盘复核期间已被其他进程变更")
            }
            switch verifyStrictFutuGUIBundle(at: targetApp, expectedVersion: targetVersion) {
            case let .success(verified):
                do {
                    try await dependencies.verifyCodeSignature(targetApp, false) { line in
                        log("[4/4] codesign(post): \(line)")
                    }
                    // F02: Re-verify target identity AFTER post codesign returns so concurrent takeover cannot slip through.
                    guard dependencies.fileIdentity(targetApp) == stagedIdentity else {
                        return .failed("落盘代码签名复核期间目标位置已被其他进程接管")
                    }
                    let confirmed = OpenDInstallation(
                        path: verified.installation.path,
                        version: verified.shortVersion,
                        bundleIdentifier: verified.installation.bundleIdentifier,
                        executableName: verified.installation.executableName,
                        product: verified.installation.product,
                        variant: verified.installation.variant
                    )
                    return .valid(confirmed, verified.shortVersion)
                } catch {
                    return .failed("落盘后代码签名复核失败：\(error.localizedDescription)")
                }
            case let .failure(failure):
                return .failed("落盘复核失败：\(failure.detail)")
            }
        }

        func finalizeSuccessOutcome(installed: OpenDInstallation, shortVersion: String) -> OpenDInstallOutcome {
            if !mountedPoints.isEmpty {
                detachAllTrackedMounts(logWarnings: false)
            }
            finalizedOnSuccess = true
            let remainingPaths = mountedPoints.map(\.path)
            let finalExec = installed.executableName ?? execName
            let unmountSuffix = remainingPaths.isEmpty ? "" : "（注意：部分镜像卸载失败，已保留挂载目录）"
            onProgress(OpenDInstallProgress(step: 4, title: "安装完成", detail: installed.path, fraction: 1.0))
            log("[4/4] 安装完成：源=\(candidate.sourceRelativePath)，可执行文件=\(finalExec)，目标=\(installed.path)，实测版本=\(shortVersion) ✓\(unmountSuffix)")
            return OpenDInstallOutcome(installation: installed, remainingMountedPaths: remainingPaths)
        }

        switch initialTarget {
        case .absent:
            let rc = dependencies.renameExclusive(stagedApp, targetApp)
            if rc == EEXIST {
                throw OpenDInstallError.targetOccupied(path: targetApp.path)
            }
            if rc != 0 {
                throw OpenDInstallError.replacementFailed(reason: "无法写入目标路径（\(posixErrorText(rc))）", rolledBack: false)
            }
            stagedOwnsUncommittedCopy = false

            switch await verifyInstalledTarget() {
            case let .valid(installed, shortVersion):
                return finalizeSuccessOutcome(installed: installed, shortVersion: shortVersion)
            case let .failed(verifyReason):
                if dependencies.fileIdentity(targetApp) == stagedIdentity {
                    try? dependencies.removeBundle(targetApp)
                }
                throw OpenDInstallError.replacementFailed(reason: verifyReason, rolledBack: false)
            }

        case .existing(let expectedOldID):
            guard let currentID = dependencies.fileIdentity(targetApp) else {
                throw OpenDInstallError.targetChanged(path: targetApp.path, reason: "原应用在安装期间已消失，已停止操作")
            }
            guard currentID == expectedOldID else {
                throw OpenDInstallError.targetChanged(path: targetApp.path, reason: "目标位置已被其他进程更新，已停止覆盖以保护当前应用")
            }

            let rc = dependencies.exchangeAtomic(stagedApp, targetApp)
            if rc != 0 {
                throw OpenDInstallError.replacementFailed(reason: "无法原子替换目标应用（\(posixErrorText(rc))）", rolledBack: false)
            }
            // Swap succeeded: stagedApp now holds whatever was at targetApp (outside workDir). Disarm auto-delete immediately!
            stagedOwnsUncommittedCopy = false

            let stamp = Int(Date().timeIntervalSince1970)
            let shortUUID = String(UUID().uuidString.prefix(8))
            let preferredBackup = targetDir.appendingPathComponent(".Futu_OpenD.backup-\(stamp)-\(shortUUID).app", isDirectory: true)
            let backupURL: URL
            if (try? fm.moveItem(at: stagedApp, to: preferredBackup)) != nil {
                backupURL = preferredBackup
            } else {
                backupURL = stagedApp
            }

            // F02: Verify the swapped-out item truly belongs to expectedOldID (guards lstat -> SWAP concurrent takeover).
            let swappedOutID = dependencies.fileIdentity(backupURL)
            if swappedOutID != expectedOldID {
                if dependencies.fileIdentity(targetApp) == stagedIdentity {
                    let rbRC = dependencies.exchangeAtomic(backupURL, targetApp)
                    if rbRC == 0 {
                        let restoredMatchesConcurrent = swappedOutID != nil && dependencies.fileIdentity(targetApp) == swappedOutID
                        let swappedBackMatchesStaged = dependencies.fileIdentity(backupURL) == stagedIdentity
                        if restoredMatchesConcurrent && swappedBackMatchesStaged {
                            try? dependencies.removeBundle(backupURL)
                            log("[4/4] 交换瞬间目标已被其他进程更新，已原子恢复对方应用并中止覆盖")
                            throw OpenDInstallError.targetChanged(path: targetApp.path, reason: "交换瞬间目标已被其他进程更新，已恢复对方应用并中止覆盖")
                        } else {
                            log("[4/4] 交换与恢复期间目标或副本身份无法确认，已停止清理并保留副本：\(backupURL.path)")
                            throw OpenDInstallError.rollbackFailed(
                                reason: "交换与恢复期间目标或副本身份无法确认，已停止清理",
                                backupPath: backupURL.path,
                                preservedKind: .concurrentOrUnknown
                            )
                        }
                    } else {
                        log("[4/4] 交换瞬间目标已被其他进程更新且恢复失败（\(posixErrorText(rbRC))），并发或未知副本保留在：\(backupURL.path)")
                        throw OpenDInstallError.rollbackFailed(
                            reason: "交换瞬间目标已被其他进程更新且无法恢复（\(posixErrorText(rbRC))）",
                            backupPath: backupURL.path,
                            preservedKind: .concurrentOrUnknown
                        )
                    }
                } else {
                    log("[4/4] 交换瞬间目标已被其他进程接管，已停止清理并保留并发或未知副本：\(backupURL.path)")
                    throw OpenDInstallError.rollbackFailed(
                        reason: "交换瞬间目标已被其他进程接管，已停止清理",
                        backupPath: backupURL.path,
                        preservedKind: .concurrentOrUnknown
                    )
                }
            }

            switch await verifyInstalledTarget() {
            case let .valid(installed, shortVersion):
                // Double-check backup still holds expectedOldID before cleaning it up.
                if dependencies.fileIdentity(backupURL) == expectedOldID {
                    do {
                        try dependencies.removeBundle(backupURL)
                    } catch {
                        log("[4/4] 警告：旧版备份清理失败（\(backupURL.path)）：\(error.localizedDescription)")
                    }
                } else {
                    log("[4/4] 警告：旧版备份身份变化，已停止清理并保留：\(backupURL.path)")
                }
                return finalizeSuccessOutcome(installed: installed, shortVersion: shortVersion)

            case let .failed(verifyReason):
                // F02: Re-verify backup source identity BEFORE rollback SWAP so a foreign bundle in the backup slot is NEVER swapped into targetApp.
                guard dependencies.fileIdentity(backupURL) == expectedOldID else {
                    log("[4/4] 备份槽位身份已与原有 OpenD 不符，已中止回滚并保留现场副本：\(backupURL.path)")
                    throw OpenDInstallError.rollbackFailed(
                        reason: "\(verifyReason)；备份槽位已被其他进程改动，身份与原有 OpenD 不符，已中止回滚并保留现场",
                        backupPath: backupURL.path,
                        preservedKind: .concurrentOrUnknown
                    )
                }
                guard dependencies.fileIdentity(targetApp) == stagedIdentity else {
                    log("[4/4] 目标位置已被其他进程修改，未覆盖当前应用；原有 OpenD 备份保留在：\(backupURL.path)")
                    throw OpenDInstallError.rollbackFailed(
                        reason: "\(verifyReason)；目标位置已被其他进程修改，未覆盖当前应用",
                        backupPath: backupURL.path,
                        preservedKind: .originalBackup
                    )
                }
                let rbRC = dependencies.exchangeAtomic(backupURL, targetApp)
                if rbRC == 0 {
                    // F02: Verify BOTH targetApp == expectedOldID AND backupURL == stagedIdentity before cleaning & reporting rollback success!
                    let targetRestoredToOriginal = dependencies.fileIdentity(targetApp) == expectedOldID
                    let swappedOutIsStaged = dependencies.fileIdentity(backupURL) == stagedIdentity
                    if targetRestoredToOriginal && swappedOutIsStaged {
                        try? dependencies.removeBundle(backupURL)
                        log("[4/4] \(verifyReason)，已原子回滚保留原有 OpenD")
                        throw OpenDInstallError.replacementFailed(reason: verifyReason, rolledBack: true)
                    } else {
                        let preservedKind: OpenDPreservedBundleKind = dependencies.fileIdentity(backupURL) == expectedOldID
                            ? .originalBackup
                            : .concurrentOrUnknown
                        let mismatchDetail = !targetRestoredToOriginal
                            ? "回滚后目标应用身份与原有 OpenD 不符"
                            : "回滚换出的副本并非本次新包"
                        log("[4/4] \(mismatchDetail)，已停止清理并保留副本：\(backupURL.path)")
                        throw OpenDInstallError.rollbackFailed(
                            reason: "\(verifyReason)；\(mismatchDetail)，已停止清理并保留现场",
                            backupPath: backupURL.path,
                            preservedKind: preservedKind
                        )
                    }
                } else {
                    let preservedKind: OpenDPreservedBundleKind = dependencies.fileIdentity(backupURL) == expectedOldID
                        ? .originalBackup
                        : .concurrentOrUnknown
                    log("[4/4] 回滚失败（\(posixErrorText(rbRC))），副本保留在：\(backupURL.path)")
                    throw OpenDInstallError.rollbackFailed(
                        reason: "\(verifyReason)；自动回滚失败（\(posixErrorText(rbRC))）",
                        backupPath: backupURL.path,
                        preservedKind: preservedKind
                    )
                }
            }
        }
    }

    private static func relativePath(of url: URL, under root: URL) -> String {
        let rootParts = root.standardizedFileURL.pathComponents
        let urlParts = url.standardizedFileURL.pathComponents
        if urlParts.count > rootParts.count && Array(urlParts.prefix(rootParts.count)) == rootParts {
            return urlParts.dropFirst(rootParts.count).joined(separator: "/")
        }
        return url.lastPathComponent
    }

    private static func sortDMGEntries(
        _ entries: [(url: URL, relativePath: String)],
        targetVersion: String
    ) -> [(url: URL, relativePath: String)] {
        let lowerVersion = targetVersion.lowercased()
        func rank(_ rel: String) -> Int {
            let lower = rel.lowercased()
            let hasGUI = lower.contains("gui")
            let hasVer = !lowerVersion.isEmpty && lower.contains(lowerVersion)
            if hasGUI && hasVer { return 0 }
            if hasGUI { return 1 }
            return 2
        }
        return entries.sorted { lhs, rhs in
            let lr = rank(lhs.relativePath)
            let rr = rank(rhs.relativePath)
            if lr != rr { return lr < rr }
            return lhs.relativePath < rhs.relativePath
        }
    }

    private static func enumerateNonSymlinkFiles(
        in directory: URL,
        matchingExtension ext: String
    ) throws -> [(url: URL, relativePath: String)] {
        let fm = FileManager.default
        let resolvedRoot = directory.resolvingSymlinksInPath().standardizedFileURL
        var enumerationError: Error?
        guard let enumerator = fm.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [],
            errorHandler: { _, err in
                enumerationError = err
                return false
            }
        ) else {
            throw AnalysisError.message("无法遍历目录：\(directory.path)")
        }
        var results: [(url: URL, relativePath: String)] = []
        let targetExt = ext.lowercased()
        for case let url as URL in enumerator {
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            } catch {
                throw AnalysisError.message("无法读取文件属性（\(relativePath(of: url, under: resolvedRoot))）：\(error.localizedDescription)")
            }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if url.pathExtension.lowercased() == "app" {
                enumerator.skipDescendants()
                continue
            }
            if url.pathExtension.lowercased() == targetExt, values.isDirectory != true {
                results.append((url: url, relativePath: relativePath(of: url, under: resolvedRoot)))
            }
        }
        if let enumerationError { throw enumerationError }
        return results.sorted { $0.relativePath < $1.relativePath }
    }

    private static func enumerateNonSymlinkAppBundles(in directory: URL) throws -> [(url: URL, relativePath: String)] {
        let fm = FileManager.default
        let resolvedRoot = directory.resolvingSymlinksInPath().standardizedFileURL
        var enumerationError: Error?
        guard let enumerator = fm.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [],
            errorHandler: { _, err in
                enumerationError = err
                return false
            }
        ) else {
            throw AnalysisError.message("无法遍历目录：\(directory.path)")
        }
        var results: [(url: URL, relativePath: String)] = []
        for case let url as URL in enumerator {
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            } catch {
                throw AnalysisError.message("无法读取文件属性（\(relativePath(of: url, under: resolvedRoot))）：\(error.localizedDescription)")
            }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if url.pathExtension.lowercased() == "app" {
                if values.isDirectory == true {
                    results.append((url: url, relativePath: relativePath(of: url, under: resolvedRoot)))
                }
                enumerator.skipDescendants()
            }
        }
        if let enumerationError { throw enumerationError }
        return results.sorted { $0.relativePath < $1.relativePath }
    }

    private static func attachDMG(
        dmgURL: URL,
        mountDir: URL,
        onLog: (@Sendable (String) -> Void)?
    ) async throws {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = ["attach", dmgURL.path, "-nobrowse", "-readonly", "-mountpoint", mountDir.path]
        // Do NOT call Task.checkCancellation() after terminationStatus == 0 here: caller must register mountDir first!
        try await withTaskCancellationHandler {
            try await Task.detached {
                try Self.runProcessDrainingPipes(process, executable: "/usr/bin/hdiutil", onLog: onLog)
            }.value
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    private static func detachDMG(mountDir: URL, onLog: (@Sendable (String) -> Void)?) -> Bool {
        if (try? runTool("/usr/bin/hdiutil", ["detach", mountDir.path, "-quiet"], onLog: onLog)) != nil {
            return true
        }
        return (try? runTool("/usr/bin/hdiutil", ["detach", mountDir.path, "-force", "-quiet"], onLog: onLog)) != nil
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
