import SwiftUI
import TradingCore

/// A line of a real Jupiter position, open or last closed: drawn like a trade level, not
/// editable (it is what Jupiter reports), and selectable to set an alert at its price.
struct PositionLine: Equatable {
    /// Stable while the position lasts, so that a selection holds on across wallet readings.
    var key: String
    var price: Double
    var colorHex: String
    var dashed: Bool
    /// Name in the selection bar: "Liquidation Jupiter", "Dernier TP".
    var title: String
    /// Label on the chart, with size and result.
    var label: String
    /// Gold axis tag, with dark text.
    var onGold = false

    var color: Color { Color(hex: colorHex) }
}

enum PositionLines {
    /// The open positions' lines, then the last closed one's.
    static func make(live: [JupiterPerpPosition], lastClosed: ClosedPerpPosition?, market: PerpMarket?,
                     lastPrice: Double?) -> [PositionLine] {
        live.flatMap { open($0, market: market, lastPrice: lastPrice) } + (lastClosed.map(closed) ?? [])
    }

    /// Entry with its PnL at the chart's price (Jupiter's, fees included, moved with the price
    /// since its reading), liquidation, and the take profits and stop losses standing on it.
    private static func open(_ position: JupiterPerpPosition, market: PerpMarket?, lastPrice: Double?) -> [PositionLine] {
        let green = TradeLevel.openLong.colorHex
        let red = TradeLevel.liquidation.colorHex
        let gold = TradeLevel.goalTakeProfit.colorHex
        let key = "open-\(position.id)-\(Int(position.openedAt?.timeIntervalSince1970 ?? 0))"
        // Short enough for an iPhone: leverage and size (the deposit follows), PnL at the price.
        let title = (position.side == .long ? "▲ LONG" : "▼ SHORT") + " Jupiter"
        var entry = title
        if let size = position.size {
            let pnl = lastPrice.map(position.pnl(at:)) ?? position.pnlUsd
            // Jupiter's leverage (x3.5), to one decimal: size over deposit drifts a little (3.501).
            let leverage = position.leverage > 0 ? position.leverage : size.leverage
            entry += " \(PlanText.leverage((leverage * 10).rounded() / 10)) · \(PlanText.dollars(size.size))"
            entry += " · PnL \(PlanText.signedDollars(pnl)) (\(PlanText.share(pnl / size.collateral)))"
        }
        var lines = [PositionLine(key: "\(key)-entry", price: position.entryPrice, colorHex: green, dashed: false,
                                  title: title, label: entry)]
        if position.liquidationPrice > 0 {
            lines.append(PositionLine(key: "\(key)-liquidation", price: position.liquidationPrice, colorHex: red, dashed: false,
                                      title: "Liquidation Jupiter",
                                      label: "Liquidation Jupiter" + PlanText.distance(position.liquidationPrice, from: lastPrice)))
        }
        for (index, trigger) in position.triggers.enumerated() {
            let isTakeProfit = trigger.kind == .takeProfit
            let title = (isTakeProfit ? "TP Jupiter" : "SL Jupiter")
                + (trigger.share < 0.995 ? " \(Int((trigger.share * 100).rounded())) %" : "")
            var label = title
            if let outcome = TradeLevels.outcome(closingAt: trigger.price, entry: position.entryLevel, market: market) {
                label += " · \(PlanText.move(outcome.move))"
                if let pnl = outcome.pnl, let result = outcome.returnOnDeposit {
                    // A partial order closes only its share of the position.
                    label += " → \(PlanText.signedDollars(pnl * trigger.share)) (\(PlanText.share(result * trigger.share)))"
                }
            }
            lines.append(PositionLine(key: "\(key)-trigger\(index)", price: trigger.price, colorHex: isTakeProfit ? gold : red,
                                      dashed: !isTakeProfit, title: title, label: label, onGold: isTakeProfit))
        }
        return lines
    }

    /// Entry in grey, with the leverage, the size and the profit taken; and the exit: gold when it
    /// took a profit, red when liquidated or stopped, grey for a loss taken by hand.
    private static func closed(_ position: ClosedPerpPosition) -> [PositionLine] {
        let grey = TradeLevel.closedLong.colorHex
        let red = TradeLevel.liquidation.colorHex
        let gold = TradeLevel.lastTakeProfit.colorHex
        let key = "closed-\(position.id)"
        let entryTitle = "\(position.side == .long ? "LONG" : "SHORT") fermé"
        let result = "\(PlanText.signedDollars(position.netPnl)) (\(PlanText.share(position.returnOnDeposit)))"
        // "LONG fermé x5 · 6 435 $ · Profit réalisé +408 $ (+32 %) · 3 déc."
        var label = entryTitle
        if let leverage = position.leverage { label += " \(PlanText.leverage((leverage * 10).rounded() / 10))" }
        label += " · \(PlanText.dollars(position.sizeUsd))"
        label += " · \(position.netPnl >= 0 ? "Profit réalisé" : "Perte réalisée") \(result)"
        label += " · \(dates(from: position.openedAt, to: position.closedAt))"
        let entry = PositionLine(key: "\(key)-entry", price: position.entryPrice, colorHex: grey, dashed: true,
                                 title: entryTitle, label: label)
        let (title, color, onGold): (String, String, Bool) = switch position.exit {
        case .liquidation: ("Liquidé", red, false)
        case .stopLoss: ("SL touché", red, false)
        case .market, .takeProfit: position.netPnl >= 0 ? ("Dernier TP", gold, true) : ("Sortie", grey, false)
        }
        let exit = PositionLine(key: "\(key)-exit", price: position.exitPrice, colorHex: color, dashed: true,
                                title: title, label: "\(title) · \(result)", onGold: onGold)
        return [entry, exit]
    }

    /// "3 déc." for a single day, "24–27 nov." within a month, "29 oct. → 3 nov." across months.
    static func dates(from start: Date, to end: Date) -> String {
        let calendar = Calendar.current
        let dayMonth = Date.FormatStyle.dateTime.day().month(.abbreviated)
        if calendar.isDate(start, inSameDayAs: end) { return end.formatted(dayMonth) }
        if calendar.isDate(start, equalTo: end, toGranularity: .month) {
            return "\(start.formatted(.dateTime.day()))–\(end.formatted(dayMonth))"
        }
        return "\(start.formatted(dayMonth)) → \(end.formatted(dayMonth))"
    }
}
