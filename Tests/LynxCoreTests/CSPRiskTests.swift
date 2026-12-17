import Foundation
import Testing
@testable import LynxCore
@testable import LynxApp

func riskCandidate(market: Market, strategy: Strategy = .csp, shares: Int? = 50) throws -> Candidate {
    var e = evidence(strategy: strategy, shares: shares)
    e.stockID = market == .us ? "us.TEST" : "hk.00700"
    e.id = e.stockID + "." + strategy.rawValue + "." + (shares.map(String.init) ?? "missing")
    return Candidate(evidence: e, policy: try policy(strategy: strategy, market: market), sellLimit: 2.1,
                     fee: market == .us ? 2.8233 : 21, netPremium: market == .us ? 102.1767 : 1014, holdingYield: 0.02, annualYield: 0.5,
                     distance: 0.07, collateral: 95 * Double(shares ?? 50), spread: 0.05)
}

@Test func cspRiskPrecisionAndInvalidInputs() throws {
    for shares in [50, 100, 200, 300, 500] {
        let c = try riskCandidate(market: .us, shares: shares)
        let risk = try #require(c.cspRiskMetrics)
        #expect(risk.breakEvenPrice == StrategyEngine.rounded(95 - 102.1767 / Double(shares)))
        #expect(risk.maxLossPerContract == StrategyEngine.rounded(Double(shares) * 95 - 102.1767))
    }
    #expect(try riskCandidate(market: .us).cspRiskMetrics?.breakEvenPrice == 92.956466)
    for shares: Int? in [nil, 0, -1] { #expect(try riskCandidate(market: .hk, shares: shares).cspRiskMetrics == nil) }
    #expect(try riskCandidate(market: .us, strategy: .cc).cspRiskMetrics == nil)
    for bad in [Double.nan, .infinity, -.infinity, 0, -1] {
        #expect(CSPRiskMetrics(strategy: .csp, strike: bad, netPremium: 1, collateral: 100, shares: 100) == nil)
        #expect(CSPRiskMetrics(strategy: .csp, strike: 95, netPremium: bad, collateral: 100, shares: 100) == nil)
        #expect(CSPRiskMetrics(strategy: .csp, strike: 95, netPremium: 1, collateral: bad, shares: 100) == nil)
    }
    #expect(CSPRiskMetrics(strategy: .csp, strike: 1, netPremium: 100, collateral: 100, shares: 100) == nil)
    #expect(CSPRiskMetrics(strategy: .csp, strike: 1, netPremium: 101, collateral: 200, shares: 100) == nil)
    #expect(StrategyEngine.rounded(1.2345665) == 1.234566)
    #expect(StrategyEngine.rounded(1.2345675) == 1.234568)
}

@Test @MainActor func cspRiskOldSnapshotAndBothAgentCommandsPreserveContracts() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let configuration = AppConfiguration()
    try JSONEncoder().encode(configuration).write(to: folder.appendingPathComponent("configuration.json"))
    var records: [String: MarketRecord] = [:]
    for market in Market.allCases {
        var groups: [StockResult] = []
        for strategy in Strategy.allCases {
            let stock = try WatchStock(market: market, code: market == .us ? "TEST" : "00700")
            var group = StockResult(stock: stock, strategy: strategy)
            group.candidates = [try riskCandidate(market: market, strategy: strategy, shares: market == .us ? 50 : 500)]
            if strategy == .csp { group.candidates.append(try riskCandidate(market: market, shares: nil)) }
            groups.append(group)
        }
        var record = MarketRecord()
        record.result = MarketResult(market: market, startedAt: Date(timeIntervalSince1970: 1_797_000_000), completedAt: Date(timeIntervalSince1970: 1_797_000_000), stocks: groups)
        records[market.rawValue] = record
    }
    let oldData = try JSONEncoder().encode(SavedResults(configuration: configuration, markets: records))
    #expect(!String(decoding: oldData, as: UTF8.self).contains("breakEvenPrice"))
    try oldData.write(to: folder.appendingPathComponent("results.json"))
    let store = AppStore(preview: false, configurationURL: folder.appendingPathComponent("configuration.json"))
    #expect(store.historyError == nil)
    for coverage in [false, true] {
        var plugins = store.configuration.effectivePlugins
        plugins.futuOpenD.checkAccountCoverage = coverage
        store.configuration.plugins = plugins // Offline fixture only: no account check or refresh.
        for market in Market.allCases {
            let snapshot = try #require(store.record(market).result)
            let display = OptionPresentation.rows(result: snapshot, strategy: .csp, expanded: [], changes: [:])
            #expect(display.first?.cspRiskMetrics == snapshot.stocks.first?.candidates.first?.cspRiskMetrics)
            #expect(display.first?.breakEvenLabel == (market == .us ? "$92.96 / 股（USD）" : "HK$92.97 / 股（HKD）"))
            #expect(display.first?.maxLossLabel == (market == .us ? "$4,647.82 / 张（USD）" : "HK$46,486 / 张（HKD）"))
            #expect(display.first?.breakEvenHelp == (market == .us ? "92.956466 USD/股" : "92.972000 HKD/股"))
            #expect(display.first?.maxLossHelp == (market == .us ? "4647.823300 USD/张" : "46486.000000 HKD/张"))
            let expanded = OptionPresentation.rows(result: snapshot, strategy: .csp, expanded: Set(snapshot.stocks.map { $0.stock.id }), changes: [:])
            #expect(Set(expanded.map(\.id)).count == expanded.count)
            let missingShares = try #require(expanded.first { $0.shares == nil })
            let ccRows = OptionPresentation.rows(result: snapshot, strategy: .cc, expanded: [], changes: [:])
            #expect(!ccRows.isEmpty)
            for row in [missingShares] + ccRows {
                #expect(row.cspRiskMetrics == nil && row.breakEvenLabel == nil && row.maxLossLabel == nil)
                #expect(row.breakEvenHelp == nil && row.maxLossHelp == nil)
            }
            for command in ["recommendations", "explain"] {
                let reply = await store.agentHandle(try JSONEncoder().encode(AgentRequest(command: command, arguments: ["market": market.rawValue])))
                let root = try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
                #expect(root["ok"] as? Bool == true)
                let data = try #require(root["data"] as? [String: Any])
                #expect(data["simulation"] as? Bool == !coverage)
                #expect(data["stale"] as? Bool == true)
                let rows = try #require(data["result"] as? [[String: Any]])
                let explanations = try #require(data["explanation"] as? [[String: Any]])
                var index = 0
                for (groupIndex, group) in snapshot.stocks.enumerated() {
                    let encoded = try #require(rows[groupIndex]["candidates"] as? [[String: Any]])
                    for (candidateIndex, candidate) in group.candidates.enumerated() {
                        let payload = encoded[candidateIndex]
                        let decoded = try JSONDecoder().decode(Candidate.self, from: JSONSerialization.data(withJSONObject: payload))
                        #expect(decoded == candidate)
                        let fields = AppStore.agentRiskFields(candidate, market: market)
                        for key in fields.keys { #expect(payload[key] as? NSObject == explanations[index][key] as? NSObject) }
                        #expect(payload["breakEvenPrice"] as? Double == candidate.cspRiskMetrics?.breakEvenPrice)
                        #expect(explanations[index]["maxLossPerContract"] as? Double == candidate.cspRiskMetrics?.maxLossPerContract)
                        #expect(explanations[index]["contract"] as? String == candidate.id)
                        #expect(explanations[index]["explanation"] as? String == candidate.explanation)
                        if candidate.cspRiskMetrics != nil {
                            #expect(payload["currency"] as? String == market.currency)
                            #expect(payload["riskAssumption"] as? String == CSPRiskMetrics.assumption)
                            #expect(payload["breakEvenUnit"] as? String == market.currency + "/share")
                            #expect(payload["sharesPerContract"] as? Int == candidate.evidence.multiplier)
                            #expect(payload["maxLossUnit"] as? String == market.currency + "/contract")
                            #expect(payload["feeVersion"] as? String == StrategyEngine.feeVersion)
                        } else {
                            for key in ["breakEvenPrice", "maxLossPerContract", "currency", "sharesPerContract", "breakEvenUnit", "maxLossUnit", "feeVersion", "riskAssumption"] {
                                #expect(payload[key] == nil && explanations[index][key] == nil)
                            }
                        }
                        index += 1
                    }
                }
                let ranking = try #require(data["ranking"] as? [String: [String]])
                let top = try #require(data["top"] as? [String: [String]])
                for strategy in Strategy.allCases {
                    #expect(ranking[strategy.rawValue] == snapshot.representatives(strategy).map(\.id))
                    #expect(top[strategy.rawValue] == snapshot.top(strategy))
                }
            }
        }
    }
}
