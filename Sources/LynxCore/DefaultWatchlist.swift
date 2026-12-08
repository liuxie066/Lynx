import Foundation

public struct DefaultStockPreset: Identifiable, Sendable {
    public let market: Market
    public let code: String
    public let name: String
    public let defaultCSPMaxStrike: String
    public let defaultCCMinStrike: String
    public var id: String { "\(market.rawValue).\(code)" }

    public func makeStock() -> WatchStock {
        // The curated symbols are validated constants, never user input.
        var stock = try! WatchStock(market: market, code: code)
        stock.name = name
        stock.csp.enabled = true
        stock.csp.maxStrike = defaultCSPMaxStrike
        stock.cc.enabled = true
        stock.cc.minStrike = defaultCCMinStrike
        for strategy in Strategy.allCases {
            stock[strategy].minDTE = String(market.defaultMinDTE)
            stock[strategy].maxDTE = String(market.defaultMaxDTE)
        }
        return stock
    }
}

public enum DefaultWatchlist {
    public static let presets: [DefaultStockPreset] = [
        .init(market: .us, code: "AAPL", name: "苹果", defaultCSPMaxStrike: "300", defaultCCMinStrike: "370"),
        .init(market: .us, code: "NVDA", name: "英伟达", defaultCSPMaxStrike: "120", defaultCCMinStrike: "160"),
        .init(market: .us, code: "TSLA", name: "特斯拉", defaultCSPMaxStrike: "350", defaultCCMinStrike: "440"),
        .init(market: .us, code: "MSFT", name: "微软", defaultCSPMaxStrike: "420", defaultCCMinStrike: "500"),
        .init(market: .hk, code: "00700", name: "腾讯控股", defaultCSPMaxStrike: "320", defaultCCMinStrike: "380"),
        .init(market: .hk, code: "09988", name: "阿里巴巴-W", defaultCSPMaxStrike: "75", defaultCCMinStrike: "95"),
        .init(market: .hk, code: "03690", name: "美团-W", defaultCSPMaxStrike: "60", defaultCCMinStrike: "75"),
        .init(market: .hk, code: "09992", name: "泡泡玛特", defaultCSPMaxStrike: "120", defaultCCMinStrike: "150")
    ]
}
