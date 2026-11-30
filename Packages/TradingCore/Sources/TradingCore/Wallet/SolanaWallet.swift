import Foundation

/// The tokens the app values in a Solana wallet.
public enum WalletAsset: String, CaseIterable, Codable, Sendable {
    case usdc, usdt, sol, btc, eth, jup

    public var symbol: String {
        switch self {
        case .usdc: return "USDC"
        case .usdt: return "USDT"
        case .sol: return "SOL"
        case .btc: return "BTC"
        case .eth: return "ETH"
        case .jup: return "JUP"
        }
    }

    /// SPL mints counted as this asset. SOL is also the wallet's native balance.
    public var mints: [String] {
        switch self {
        case .usdc: return ["EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v"]
        case .usdt: return ["Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB"]
        case .sol: return ["So11111111111111111111111111111111111111112"]
        // Wormhole wBTC (Jupiter Perps' BTC custody) and Coinbase cbBTC.
        case .btc: return ["3NZ9JMVBmGAqocybic2c7LQCJScmgsAZ6vQqTDzcqmJh", "cbbtcf3aa214zXHbiAZQwf4122FBYbraNdFqgw4iMij"]
        case .eth: return ["7vfCXTUXx5WJV5JADk17DUJ4ksgau7utNKj4b963voxs"]
        case .jup: return ["JUPyiwrYJFskUPiHa7hkeR8VUtAeFoSYbKedZNsDvCN"]
        }
    }

    public var isStablecoin: Bool { self == .usdc || self == .usdt }

    public static func asset(forMint mint: String) -> WalletAsset? {
        allCases.first { $0.mints.contains(mint) }
    }

    /// The asset of a Binance pair ("SOLUSDT" → .sol).
    public static func asset(forSymbol symbol: String) -> WalletAsset? {
        let base = symbol.uppercased().hasSuffix("USDT") ? String(symbol.uppercased().dropLast(4)) : symbol.uppercased()
        return allCases.first { $0.symbol == base }
    }
}

/// An open Jupiter Perps position, as `perps-api.jup.ag/v1/positions` reports it (SOL, ETH, BTC),
/// or GUM's Trading API for the beta markets on the order book (JUP…).
public struct JupiterPerpPosition: Hashable, Sendable, Identifiable, Codable {
    /// A take profit or stop loss standing on the position.
    public struct Trigger: Hashable, Sendable, Codable {
        public enum Kind: String, Hashable, Sendable, Codable {
            case takeProfit, stopLoss
        }

        public var kind: Kind
        public var price: Double
        /// Share of the position it closes (1: all of it).
        public var share: Double

        public init(kind: Kind, price: Double, share: Double) {
            self.kind = kind
            self.price = price
            self.share = share
        }
    }

    /// The position account (Jupiter reuses it for the next position on the same market and side);
    /// on the order book, the sub-account and the market.
    public var id: String
    /// "SOL", "ETH", "BTC", or a beta market ("JUP").
    public var market: String
    public var side: TradeSignal.Side
    public var sizeUsd: Double
    public var collateralUsd: Double
    public var leverage: Double
    public var entryPrice: Double
    public var markPrice: Double
    public var liquidationPrice: Double
    /// Profit or loss if closed now, fees included.
    public var pnlUsd: Double
    /// Take-profit and stop-loss requests standing on it.
    public var triggerOrders: Int
    /// Those of them with a trigger price.
    public var triggers: [Trigger] = []
    public var openedAt: Date?
    /// JLP pool (perps-api) or GUM's order book (beta markets).
    public var venue: PerpMarket.Kind = .pool

    /// How far the mark price can still go against the position, as a share of it.
    public var liquidationDistance: Double {
        guard markPrice > 0 else { return 0 }
        return side == .long ? (markPrice - liquidationPrice) / markPrice : (liquidationPrice - markPrice) / markPrice
    }
}

/// What a wallet holds, valued, and its open perps.
public struct WalletSnapshot: Sendable {
    public var balances: [WalletAsset: Double]
    public var prices: [WalletAsset: Double]
    public var positions: [JupiterPerpPosition]
    /// The order book could not be read this time: its positions are unknown, not gone.
    public var orderBookUnavailable: Bool
    public var date: Date

    public init(balances: [WalletAsset: Double], prices: [WalletAsset: Double], positions: [JupiterPerpPosition],
                orderBookUnavailable: Bool = false, date: Date = Date()) {
        self.balances = balances
        self.prices = prices
        self.positions = positions
        self.orderBookUnavailable = orderBookUnavailable
        self.date = date
    }

    /// USD value of an asset's balance (stablecoins at 1).
    public func value(of asset: WalletAsset) -> Double {
        let amount = balances[asset] ?? 0
        return asset.isStablecoin ? amount : amount * (prices[asset] ?? 0)
    }
}

/// Reads a Solana wallet without any key: balances through a public RPC, prices through
/// Jupiter's price API, perps through `perps-api.jup.ag` (undocumented; its shape documented
/// from live observation by candl's jupiter-perps-service) and, for the beta markets that trade
/// on GUM's order book, GUM's public Trading API. Nothing here can sign.
public struct SolanaWalletClient: Sendable {
    public static let mainnetRPC = URL(string: "https://api.mainnet-beta.solana.com")!
    private static let tokenPrograms = ["TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA",
                                        "TokenzQdBNbLqP5VEhdkAS6EPFLC1PHnBqCXEpPxuEb"]
    private static let base58 = Set("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")

    private let session: URLSession
    private let rpc: URL

    public init(session: URLSession = .shared, rpc: URL = SolanaWalletClient.mainnetRPC) {
        self.session = session
        self.rpc = rpc
    }

    /// A Solana address: 32 to 44 base58 characters.
    public static func isValidAddress(_ address: String) -> Bool {
        (32...44).contains(address.count) && address.allSatisfy { base58.contains($0) }
    }

    public func snapshot(address: String) async throws -> WalletSnapshot {
        async let positions = positions(address: address)
        async let orderBook = try? orderBookPositions(address: address)
        async let balances = balances(address: address)
        async let prices = prices(of: WalletAsset.allCases.filter { !$0.isStablecoin })
        let book = await orderBook
        return try await WalletSnapshot(balances: balances, prices: prices, positions: positions + (book ?? []),
                                        orderBookUnavailable: book == nil)
    }

    /// Positions on Jupiter's beta markets (JUP…): they trade on GUM's order book, which perps-api
    /// does not cover. GUM's Trading API (`api.gum.ag/app/v1`, documented, no key) reads them by
    /// the same wallet address.
    public func orderBookPositions(address: String) async throws -> [JupiterPerpPosition] {
        let url = URL(string: "https://api.gum.ag/app/v1/perps/accounts")!.appendingPathComponent(address)
        return try Self.parseOrderBookPositions(try await get(url))
    }

    public func positions(address: String) async throws -> [JupiterPerpPosition] {
        var components = URLComponents(string: "https://perps-api.jup.ag/v1/positions")!
        components.queryItems = [URLQueryItem(name: "walletAddress", value: address)]
        return try Self.parsePositions(try await get(components.url!))
    }

    /// The wallet's last `count` perp trades, most recent first (`perps-api.jup.ag/v1/trades`).
    public func trades(address: String, count: Int = 100) async throws -> [JupiterTrade] {
        var components = URLComponents(string: "https://perps-api.jup.ag/v1/trades")!
        components.queryItems = [URLQueryItem(name: "walletAddress", value: address),
                                 URLQueryItem(name: "start", value: "0"), URLQueryItem(name: "end", value: String(count))]
        return try Self.parseTrades(try await get(components.url!))
    }

    public func balances(address: String) async throws -> [WalletAsset: Double] {
        async let native = rpc("getBalance", [address])
        async let classic = rpc("getTokenAccountsByOwner", [address, ["programId": Self.tokenPrograms[0]], ["encoding": "jsonParsed"]])
        async let token2022 = rpc("getTokenAccountsByOwner", [address, ["programId": Self.tokenPrograms[1]], ["encoding": "jsonParsed"]])
        var result = try Self.parseTokenAccounts(try await classic)
        for (asset, amount) in (try? Self.parseTokenAccounts(try await token2022)) ?? [:] {
            result[asset, default: 0] += amount
        }
        result[.sol, default: 0] += try Self.parseLamports(try await native) / 1e9
        return result
    }

    public func prices(of assets: [WalletAsset]) async throws -> [WalletAsset: Double] {
        let mints = assets.flatMap(\.mints)
        var components = URLComponents(string: "https://lite-api.jup.ag/price/v3")!
        components.queryItems = [URLQueryItem(name: "ids", value: mints.joined(separator: ","))]
        return try Self.parsePrices(try await get(components.url!))
    }

    // MARK: Wire

    private func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw MarketDataError.http(status: http.statusCode, message: String(decoding: data.prefix(160), as: UTF8.self))
        }
        return data
    }

    private func rpc(_ method: String, _ params: [Any]) async throws -> Data {
        var request = URLRequest(url: rpc, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw MarketDataError.http(status: http.statusCode, message: String(decoding: data.prefix(160), as: UTF8.self))
        }
        return data
    }

    // MARK: Parsing (exposed for tests)

    /// Numbers come as strings. `collateral` is in dollars while `collateralUsd` is in
    /// micro-dollars (observed on a real position), so `collateral` is the one read.
    /// Markets of Jupiter Perps, by the mint of their token.
    static let perpMarkets = ["So11111111111111111111111111111111111111112": "SOL",
                              "7vfCXTUXx5WJV5JADk17DUJ4ksgau7utNKj4b963voxs": "ETH",
                              "3NZ9JMVBmGAqocybic2c7LQCJScmgsAZ6vQqTDzcqmJh": "BTC"]

    static func parsePositions(_ data: Data) throws -> [JupiterPerpPosition] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["dataList"] as? [[String: Any]] else {
            throw MarketDataError.decoding("perps-api: no dataList")
        }
        func number(_ row: [String: Any], _ key: String) -> Double {
            if let text = row[key] as? String { return Double(text) ?? 0 }
            return (row[key] as? NSNumber)?.doubleValue ?? 0
        }
        return rows.compactMap { row in
            guard let id = row["positionPubkey"] as? String,
                  let side = (row["side"] as? String)?.lowercased(),
                  side == "long" || side == "short" else { return nil }
            let mint = row["marketMint"] as? String ?? ""
            let created = (row["createdTime"] as? NSNumber)?.doubleValue
            let requests = row["tpslRequests"] as? [[String: Any]] ?? []
            let reference = number(row, "markPrice") > 0 ? number(row, "markPrice") : number(row, "entryPrice")
            let triggers: [JupiterPerpPosition.Trigger] = requests.compactMap { request in
                let kind: JupiterPerpPosition.Trigger.Kind
                switch (request["requestType"] as? String)?.lowercased() {
                case "tp": kind = .takeProfit
                case "sl": kind = .stopLoss
                default: return nil
                }
                // The docs give integers with 6 decimals ("73150000"), the API answers in dollars
                // ("73.15", November 2026): the reading closest to the position's price is the one.
                let raw = number(request, "triggerPriceUsd")
                guard raw > 0, reference > 0 else { return nil }
                let price = [raw, raw / 1_000_000].min { abs(log($0 / reference)) < abs(log($1 / reference)) } ?? raw
                let percentage = number(request, "sizePercentage")
                let share = request["entirePosition"] as? Bool == true || percentage <= 0 ? 1 : min(1, percentage / 100)
                return JupiterPerpPosition.Trigger(kind: kind, price: price, share: share)
            }
            return JupiterPerpPosition(
                id: id, market: Self.perpMarkets[mint] ?? String(mint.prefix(4)), side: side == "long" ? .long : .short,
                sizeUsd: number(row, "size"), collateralUsd: number(row, "collateral"), leverage: number(row, "leverage"),
                entryPrice: number(row, "entryPrice"), markPrice: number(row, "markPrice"),
                liquidationPrice: number(row, "liquidationPrice"), pnlUsd: number(row, "pnlAfterFeesUsd"),
                triggerOrders: (row["tpslRequests"] as? [Any])?.count ?? 0, triggers: triggers,
                openedAt: created.map { Date(timeIntervalSince1970: $0) })
        }
    }

    /// GUM's `/perps/accounts/{address}`: sub-accounts with their positions and resting orders.
    /// Numbers come as strings; a position's `size` counts the market's tokens (1 474.8 JUP), so
    /// its dollar size is taken at the entry price, as on the pool. A reduce-only limit order on
    /// the other side closes the position at its price: a take profit above the entry of a
    /// long, a stop below. Conditional (stop) orders are only counted: the API gives no price.
    /// `unrealizedPnl` is the price move alone: the taker fee of closing comes off, so that the
    /// PnL counts fees as perps-api's does.
    static func parseOrderBookPositions(_ data: Data) throws -> [JupiterPerpPosition] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MarketDataError.decoding("GUM perps: not an object")
        }
        func number(_ row: [String: Any], _ key: String) -> Double {
            if let text = row[key] as? String { return Double(text) ?? 0 }
            return (row[key] as? NSNumber)?.doubleValue ?? 0
        }
        let subaccounts = root["subaccounts"] as? [[String: Any]] ?? []
        return subaccounts.flatMap { subaccount -> [JupiterPerpPosition] in
            let rows = subaccount["positions"] as? [[String: Any]] ?? []
            let orders = subaccount["openOrders"] as? [[String: Any]] ?? []
            let conditional = (subaccount["conditionalOrdersCount"] as? NSNumber)?.intValue ?? 0
            let account = subaccount["pubkey"] as? String ?? String(describing: subaccount["subaccountId"] ?? "")
            return rows.compactMap { row in
                guard let symbol = (row["symbol"] as? String)?.uppercased(), !symbol.isEmpty,
                      let sideText = (row["side"] as? String)?.lowercased(),
                      sideText == "long" || sideText == "short" else { return nil }
                let side: TradeSignal.Side = sideText == "long" ? .long : .short
                let tokens = abs(number(row, "size"))
                let entry = number(row, "avgEntryPrice")
                let margin = number(row, "margin")
                guard tokens > 0, entry > 0 else { return nil }
                let sizeUsd = tokens * entry
                let closing = side == .long ? "sell" : "buy"
                let triggers: [JupiterPerpPosition.Trigger] = orders.compactMap { order in
                    guard order["reduceOnly"] as? Bool == true, (order["symbol"] as? String)?.uppercased() == symbol,
                          (order["side"] as? String)?.lowercased() == closing else { return nil }
                    let price = number(order, "price")
                    let remaining = number(order, "remainingSize")
                    guard price > 0 else { return nil }
                    let favorable = side == .long ? price > entry : price < entry
                    return JupiterPerpPosition.Trigger(kind: favorable ? .takeProfit : .stopLoss, price: price,
                                                       share: remaining > 0 ? min(1, remaining / tokens) : 1)
                }
                let leverage = (row["selectedLeverage"] as? NSNumber)?.doubleValue ?? (margin > 0 ? sizeUsd / margin : 0)
                let mark = number(row, "markPrice")
                let closeFee = (PerpMarket.jupiter(asset: symbol)?.closeFee ?? 0.00035) * tokens * (mark > 0 ? mark : entry)
                return JupiterPerpPosition(
                    id: "gum-\(account)-\(symbol)", market: symbol, side: side, sizeUsd: sizeUsd, collateralUsd: margin,
                    leverage: leverage, entryPrice: entry, markPrice: mark,
                    liquidationPrice: number(row, "liquidationPrice"), pnlUsd: number(row, "unrealizedPnl") - closeFee,
                    triggerOrders: triggers.count + (rows.count == 1 ? conditional : 0), triggers: triggers,
                    openedAt: nil, venue: .orderBook)
            }
        }
    }

    static func parseTokenAccounts(_ data: Data) throws -> [WalletAsset: Double] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MarketDataError.decoding("rpc: not an object")
        }
        if let error = root["error"] as? [String: Any] {
            throw MarketDataError.http(status: 0, message: error["message"] as? String)
        }
        let accounts = ((root["result"] as? [String: Any])?["value"] as? [[String: Any]]) ?? []
        var result: [WalletAsset: Double] = [:]
        for account in accounts {
            guard let info = (((account["account"] as? [String: Any])?["data"] as? [String: Any])?["parsed"] as? [String: Any])?["info"] as? [String: Any],
                  let mint = info["mint"] as? String, let asset = WalletAsset.asset(forMint: mint),
                  let amount = (info["tokenAmount"] as? [String: Any])?["uiAmountString"] as? String,
                  let value = Double(amount) else { continue }
            result[asset, default: 0] += value
        }
        return result
    }

    static func parseLamports(_ data: Data) throws -> Double {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = ((root["result"] as? [String: Any])?["value"] as? NSNumber)?.doubleValue else {
            throw MarketDataError.decoding("rpc: no balance")
        }
        return value
    }

    static func parsePrices(_ data: Data) throws -> [WalletAsset: Double] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MarketDataError.decoding("price: not an object")
        }
        var result: [WalletAsset: Double] = [:]
        for (mint, entry) in root {
            guard let asset = WalletAsset.asset(forMint: mint), result[asset] == nil,
                  let price = ((entry as? [String: Any])?["usdPrice"] as? NSNumber)?.doubleValue else { continue }
            result[asset] = price
        }
        return result
    }
}

/// What to buy or sell to bring holdings to their target shares of a capital.
public enum Rebalance {
    public struct Order: Hashable, Sendable {
        public var asset: WalletAsset
        public var currentUsd: Double
        public var targetUsd: Double
        /// Positive: buy that much; negative: sell.
        public var deltaUsd: Double { targetUsd - currentUsd }
    }

    /// One order per asset of `targets`, skipping differences under `threshold` of the capital
    /// (rebalancing every wobble of the volatility only pays fees).
    public static func orders(holdings: [WalletAsset: Double], targets: [WalletAsset: Double], capital: Double,
                              threshold: Double = 0.05) -> [Order] {
        targets.keys.sorted { $0.rawValue < $1.rawValue }.compactMap { asset in
            let order = Order(asset: asset, currentUsd: holdings[asset] ?? 0, targetUsd: capital * (targets[asset] ?? 0))
            return abs(order.deltaUsd) >= threshold * capital && abs(order.deltaUsd) >= 1 ? order : nil
        }
    }
}
