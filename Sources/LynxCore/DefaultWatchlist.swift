import Foundation

public struct DefaultStockPreset: Identifiable, Sendable {
    public let market: Market
    public let code: String
    public let name: String
    public let defaultCSPMaxStrike: String
    public let defaultCCMinStrike: String?
    public var id: String { "\(market.rawValue).\(code)" }

    public func makeStock() -> WatchStock {
        // The curated symbols are validated constants, never user input.
        var stock = try! WatchStock(market: market, code: code)
        stock.name = name
        stock.csp.enabled = true
        stock.csp.maxStrike = defaultCSPMaxStrike
        if let defaultCCMinStrike {
            stock.cc.enabled = true
            stock.cc.minStrike = defaultCCMinStrike
        } else {
            stock.cc.enabled = false
            stock.cc.minStrike = ""
        }
        for strategy in Strategy.allCases {
            stock[strategy].minDTE = String(market.defaultMinDTE)
            stock[strategy].maxDTE = String(market.defaultMaxDTE)
        }
        return stock
    }
}

public enum DefaultWatchlist {
    public static let presets: [DefaultStockPreset] = [
        .init(market: .us, code: "NVDA", name: "英伟达", defaultCSPMaxStrike: "150", defaultCCMinStrike: "190"),
        .init(market: .us, code: "PDD", name: "拼多多", defaultCSPMaxStrike: "85", defaultCCMinStrike: "100"),
        .init(market: .us, code: "FUTU", name: "富途控股", defaultCSPMaxStrike: "100", defaultCCMinStrike: "100"),
        .init(market: .us, code: "GOOGL", name: "谷歌", defaultCSPMaxStrike: "240", defaultCCMinStrike: nil),
        .init(market: .us, code: "TCOM", name: "携程", defaultCSPMaxStrike: "45", defaultCCMinStrike: "45"),
        .init(market: .us, code: "TIGR", name: "老虎证券", defaultCSPMaxStrike: "4", defaultCCMinStrike: "6.5"),
        .init(market: .us, code: "SPY", name: "标普500 ETF", defaultCSPMaxStrike: "690", defaultCCMinStrike: nil),
        .init(market: .hk, code: "00700", name: "腾讯控股", defaultCSPMaxStrike: "400", defaultCCMinStrike: "470"),
        .init(market: .hk, code: "03690", name: "美团-W", defaultCSPMaxStrike: "70", defaultCCMinStrike: "90"),
        .init(market: .hk, code: "09992", name: "泡泡玛特", defaultCSPMaxStrike: "140", defaultCCMinStrike: "160"),
        .init(market: .hk, code: "00883", name: "中国海洋石油", defaultCSPMaxStrike: "18", defaultCCMinStrike: "30")
    ]
}
