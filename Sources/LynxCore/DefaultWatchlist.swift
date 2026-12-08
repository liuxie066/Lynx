import Foundation

public struct DefaultStockPreset: Identifiable, Sendable {
    public let market: Market
    public let code: String
    public let name: String
    public var id: String { "\(market.rawValue).\(code)" }

    public func makeStock() -> WatchStock {
        // The curated symbols are validated constants, never user input.
        var stock = try! WatchStock(market: market, code: code)
        stock.name = name
        stock.cc.enabled = true
        for strategy in Strategy.allCases {
            stock[strategy].minDTE = String(market.defaultMinDTE)
            stock[strategy].maxDTE = String(market.defaultMaxDTE)
        }
        return stock
    }
}

public enum DefaultWatchlist {
    public static let presets: [DefaultStockPreset] = [
        .init(market: .us, code: "AAPL", name: "苹果"),
        .init(market: .us, code: "NVDA", name: "英伟达"),
        .init(market: .us, code: "TSLA", name: "特斯拉"),
        .init(market: .us, code: "MSFT", name: "微软"),
        .init(market: .hk, code: "00700", name: "腾讯控股"),
        .init(market: .hk, code: "09988", name: "阿里巴巴-W"),
        .init(market: .hk, code: "03690", name: "美团-W"),
        .init(market: .hk, code: "09992", name: "泡泡玛特")
    ]
}
