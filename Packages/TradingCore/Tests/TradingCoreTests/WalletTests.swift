import Foundation
import Testing
@testable import TradingCore

@Suite("Solana wallet")
struct WalletTests {
    @Test func addresses() {
        #expect(SolanaWalletClient.isValidAddress("So11111111111111111111111111111111111111112"))
        #expect(!SolanaWalletClient.isValidAddress("0x12ab"))
        #expect(!SolanaWalletClient.isValidAddress("So1111111111111111111111111111111111111111O")) // O is not base58
    }

    @Test func assets() {
        #expect(WalletAsset.asset(forMint: "cbbtcf3aa214zXHbiAZQwf4122FBYbraNdFqgw4iMij") == .btc)
        #expect(WalletAsset.asset(forSymbol: "ETHUSDT") == .eth)
        #expect(WalletAsset.asset(forMint: "nothing") == nil)
    }

    @Test func positionAsPerpsApiReturnsIt() throws {
        // The row candl's service recorded for its first real position (2026-09-23): numbers are
        // strings, `collateral` is dollars while `collateralUsd` is micro-dollars.
        let json = """
        {"count":1,"dataList":[{"positionPubkey":"25BVTd3RGLtHQAB9tLUubZ9CmJnt19ePTiYUxyZMfc46",
          "marketMint":"So11111111111111111111111111111111111111112","side":"Long","size":"14.97",
          "collateral":"9.98","collateralUsd":"9980860","leverage":"1.49","entryPrice":"114.44",
          "markPrice":"114.50","liquidationPrice":"38.46","pnlAfterFeesUsd":"-0.01",
          "tpslRequests":[{}],"createdTime":1790194083,"updatedTime":1790194083}]}
        """
        let positions = try SolanaWalletClient.parsePositions(Data(json.utf8))
        let p = try #require(positions.first)
        #expect(p.market == "SOL" && p.side == .long && p.collateralUsd == 9.98 && p.sizeUsd == 14.97)
        #expect(p.liquidationPrice == 38.46 && p.pnlUsd == -0.01 && p.triggerOrders == 1)
        #expect(abs(p.liquidationDistance - (114.50 - 38.46) / 114.50) < 1e-12)
        #expect(try SolanaWalletClient.parsePositions(Data(#"{"dataList":[],"count":0}"#.utf8)).isEmpty)
    }

    @Test func takeProfitAndStopLossOrders() throws {
        // tpslRequests: the docs (perps-api.jup.ag/v1/docs) give prices as integers with 6 decimals,
        // the API answers in dollars ("73.15" on a real SOL short, November 2026). Both are read.
        let json = """
        {"count":1,"dataList":[{"positionPubkey":"Pos1","marketMint":"So11111111111111111111111111111111111111112",
          "side":"Short","size":"1000","collateral":"40","collateralUsd":"40000000","leverage":"25","entryPrice":"71.2",
          "markPrice":"72","liquidationPrice":"73.8","pnlAfterFeesUsd":"-12.5","createdTime":1795900000,
          "tpslRequests":[
            {"requestType":"tp","triggerPriceUsd":"68500000","entirePosition":false,"sizePercentage":"50"},
            {"requestType":"sl","triggerPriceUsd":"73.00","entirePosition":null,"sizePercentage":"100.00"},
            {"requestType":"tp","triggerPriceUsd":null,"entirePosition":true}]}]}
        """
        let p = try #require(try SolanaWalletClient.parsePositions(Data(json.utf8)).first)
        #expect(p.triggerOrders == 3)
        #expect(p.triggers == [.init(kind: .takeProfit, price: 68.5, share: 0.5), .init(kind: .stopLoss, price: 73, share: 1)])
    }

    @Test func orderBookPositionAsGumReturnsIt() throws {
        // GUM's /perps/accounts/{address} for a beta market (shape of November 2026, invented
        // numbers): `size` counts tokens, a reduce-only sell above the entry of a long is its take
        // profit, the conditional (stop) orders are only counted.
        let json = """
        {"account":"Acc1","address":"Acc1","exists":true,"subaccounts":[
          {"pubkey":"Sub0","subaccountId":255,"isolated":false,"positions":[],"openOrders":[],"conditionalOrdersCount":0},
          {"pubkey":"Sub1","subaccountId":255,"isolated":true,"market":"JUP","conditionalOrdersCount":1,
           "positions":[{"avgEntryPrice":"0.25","fundingAccrued":"0","isolated":true,"liquidationPrice":"0.21",
             "margin":"50","markPrice":"0.26","selectedLeverage":5,"side":"long","size":"1000","symbol":"JUP",
             "unrealizedPnl":"10","unrealizedPnlPercent":"20"}],
           "openOrders":[
             {"orderId":"1","symbol":"JUP","side":"sell","reduceOnly":true,"price":"0.30","initialSize":"500","remainingSize":"500","status":"open","isolated":true},
             {"orderId":"2","symbol":"JUP","side":"buy","reduceOnly":false,"price":"0.20","initialSize":"100","remainingSize":"100","status":"open","isolated":true}]}]}
        """
        let p = try #require(try SolanaWalletClient.parseOrderBookPositions(Data(json.utf8)).first)
        #expect(p.market == "JUP" && p.side == .long && p.venue == .orderBook && p.id == "gum-Sub1-JUP")
        #expect(p.sizeUsd == 250 && p.collateralUsd == 50 && p.leverage == 5 && p.entryPrice == 0.25)
        // GUM's PnL is the price move alone: the taker fee of closing (0.035 %) comes off.
        #expect(p.liquidationPrice == 0.21 && p.markPrice == 0.26 && abs(p.pnlUsd - (10 - 0.00035 * 1_000 * 0.26)) < 1e-9)
        #expect(p.triggers == [.init(kind: .takeProfit, price: 0.30, share: 0.5)] && p.triggerOrders == 2)
        #expect(p.isTraded(on: Instrument(symbol: "JUPUSDT", name: "JUP", source: .binance, assetClass: .crypto)))
        #expect(try SolanaWalletClient.parseOrderBookPositions(Data(#"{"exists":false,"subaccounts":[]}"#.utf8)).isEmpty)
    }

    @Test func balancesAndPrices() throws {
        let accounts = """
        {"result":{"value":[
          {"account":{"data":{"parsed":{"info":{"mint":"EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v","tokenAmount":{"uiAmountString":"12.5"}}}}}},
          {"account":{"data":{"parsed":{"info":{"mint":"3NZ9JMVBmGAqocybic2c7LQCJScmgsAZ6vQqTDzcqmJh","tokenAmount":{"uiAmountString":"0.01"}}}}}},
          {"account":{"data":{"parsed":{"info":{"mint":"cbbtcf3aa214zXHbiAZQwf4122FBYbraNdFqgw4iMij","tokenAmount":{"uiAmountString":"0.02"}}}}}},
          {"account":{"data":{"parsed":{"info":{"mint":"SomeMemecoin1111111111111111111111111111111","tokenAmount":{"uiAmountString":"1000"}}}}}}
        ]}}
        """
        let balances = try SolanaWalletClient.parseTokenAccounts(Data(accounts.utf8))
        #expect(balances[.usdc] == 12.5 && abs(balances[.btc]! - 0.03) < 1e-12 && balances.count == 2)
        #expect(try SolanaWalletClient.parseLamports(Data(#"{"result":{"value":12787846795}}"#.utf8)) == 12_787_846_795)
        let prices = try SolanaWalletClient.parsePrices(Data(#"{"So11111111111111111111111111111111111111112":{"usdPrice":70.5}}"#.utf8))
        #expect(prices[.sol] == 70.5)
        let snapshot = WalletSnapshot(balances: [.sol: 2, .usdc: 10], prices: prices, positions: [])
        #expect(snapshot.value(of: .sol) == 141 && snapshot.value(of: .usdc) == 10)
    }

    @Test func rebalanceSkipsSmallDifferences() {
        let orders = Rebalance.orders(holdings: [.sol: 900, .btc: 0, .eth: 30],
                                      targets: [.sol: 0, .btc: 0.2, .eth: 0.05], capital: 1_000)
        // SOL: sell all; BTC: buy 200; ETH: 50 wanted, 30 held — under 5 % of the capital.
        #expect(orders.count == 2)
        #expect(orders.first { $0.asset == .sol }?.deltaUsd == -900)
        #expect(orders.first { $0.asset == .btc }?.deltaUsd == 200)
    }
}
