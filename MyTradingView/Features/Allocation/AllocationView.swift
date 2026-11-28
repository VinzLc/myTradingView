import Charts
import SwiftUI
import TradingCore

/// The trend portfolio: what to hold after the last daily close, its replay since 2020 against
/// the three assets held all along, and how to follow it on Jupiter.
struct AllocationView: View {
    @Environment(AppModel.self) private var app
    @State private var capitalText = ""

    private static let green = Color(hex: "#22AB94")
    private static let red = Color(hex: "#F23645")

    var body: some View {
        let allocation = app.allocation
        Form {
            Section {
                summary(allocation)
                ForEach(AllocationCenter.instruments) { instrument in
                    AssetRow(instrument: instrument, position: allocation.positions[instrument.id],
                             share: allocation.share(of: instrument), capital: allocation.effectiveCapital)
                }
                if let problem = allocation.problem {
                    Text(problem).font(.caption).foregroundStyle(.orange)
                }
            } header: {
                Text(todayTitle(allocation))
            } footer: {
                Text("Chaque crypto a un tiers du capital. Elle est détenue quand la tendance journalière est haussière (Trend v1.3 de candl : bougie lissée verte et clôture au-dessus de sa ligne), dans la part qui ramène sa volatilité à \(AllocationText.percent(allocation.volatilityTarget)) par an. Le reste attend en USDC. Décidé à chaque clôture journalière, 01:00 à Paris en hiver.")
            }

            WalletOrdersSection(allocation: allocation, wallet: app.wallet)

            if let backtest = allocation.backtest, backtest.equity.count > 30 {
                Section {
                    EquityChart(backtest: backtest)
                        .frame(height: 220)
                        .padding(.vertical, 4)
                    ForEach(yearRows(backtest), id: \.year) { row in
                        YearRow(row: row)
                    }
                } header: {
                    Text("Rejoué depuis 2020")
                } footer: {
                    Text("Le même portefeuille rejoué jour après jour sur l'historique de Binance, frais de 0,07 % par achat ou vente compris, face aux trois cryptos détenues en parts égales tout du long. Investi en moyenne à \(AllocationText.percent(backtest.exposure)). Le passé ne garantit rien : c'est la tenue dans les baisses (2022, 2026) qu'il faut regarder.")
                }
            } else if allocation.isLoading {
                Section { ProgressView("Chargement de l'historique…") }
            }

            Section {
                HStack {
                    Text(allocation.usesWalletCapital ? "Capital (si pas de wallet)" : "Capital")
                    Spacer()
                    TextField("1000", text: $capitalText)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 120)
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                        .onSubmit(applyCapital)
                    Text("$").foregroundStyle(.secondary)
                }
                @Bindable var allocation = allocation
                Picker("Volatilité visée", selection: $allocation.volatilityTarget) {
                    ForEach(AllocationCenter.volatilityTargets, id: \.self) { target in
                        Text(targetLabel(target)).tag(target)
                    }
                }
                Toggle("Me prévenir des changements", isOn: $allocation.notifies)
            } header: {
                Text("Réglages")
            } footer: {
                Text("30 % : le réglage mesuré, environ +30 %/an avec des baisses de 13 à 26 %. 20 % est plus calme, 50 % gagne et chute davantage. Notification quand une crypto entre dans sa tendance ou en sort.")
            }

            Section {
                Text("Au comptant, sans levier : échange USDC ↔ SOL, wBTC ou ETH dans Jupiter pour atteindre les montants du jour, une fois par jour après la clôture. Les perps coûteraient l'emprunt horaire (environ 13 % par an sur un long de BTC tenu en continu).")
                Text("Une notification arrive quand une crypto entre dans sa tendance ou en sort : c'est l'essentiel des ordres. Entre-temps, les montants bougent un peu avec la volatilité ; rééquilibrer quand l'écart dépasse 5 % du capital suffit.")
                Text("La part en USDC peut rapporter un intérêt (prêt d'USDC), avec le risque du protocole qui le sert.")
            } header: {
                Text("Sur Jupiter")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Portefeuille tendance")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear { capitalText = String(Int(allocation.capital)) }
        .onDisappear(perform: applyCapital)
        .refreshable { await allocation.refresh() }
    }

    private func applyCapital() {
        let value = Double(capitalText.replacingOccurrences(of: ",", with: ".").filter { "0123456789.".contains($0) }) ?? 0
        if value > 0 { app.allocation.capital = value }
    }

    private func targetLabel(_ target: Double) -> String {
        let name = target < 0.25 ? "calme" : target < 0.4 ? "conseillé" : "dynamique"
        return "\(AllocationText.percent(target)) par an · \(name)"
    }

    private func todayTitle(_ allocation: AllocationCenter) -> String {
        guard let day = allocation.decidedDay else { return "Aujourd'hui" }
        let close = Date(timeIntervalSince1970: day + 86_400)
        return "Après la clôture du \(close.formatted(.dateTime.day().month(.wide)))"
    }

    private func summary(_ allocation: AllocationCenter) -> some View {
        let invested = allocation.invested
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Investi \(AllocationText.percent(invested))").font(.title3.weight(.semibold))
                Spacer()
                Text("\(AllocationText.dollars(allocation.effectiveCapital * invested)) sur \(AllocationText.dollars(allocation.effectiveCapital))")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(AllocationCenter.instruments) { instrument in
                        Rectangle()
                            .fill(color(of: instrument))
                            .frame(width: proxy.size.width * allocation.share(of: instrument))
                    }
                    Rectangle().fill(Color.secondary.opacity(0.25))
                }
                .clipShape(Capsule())
            }
            .frame(height: 8)
            Text("En USDC : \(AllocationText.percent(1 - invested)) · \(AllocationText.dollars(allocation.effectiveCapital * (1 - invested)))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func color(of instrument: Instrument) -> Color {
        switch AllocationText.asset(instrument) {
        case "BTC": return Color(hex: "#F7931A")
        case "ETH": return Color(hex: "#627EEA")
        default: return Color(hex: "#14F195")
        }
    }

    // MARK: Years

    struct YearStats {
        var year: String
        var portfolio: Double
        var drawdown: Double
        var market: Double
    }

    private func yearRows(_ backtest: TrendAllocation.Backtest) -> [YearStats] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        var rows: [YearStats] = []
        var start = 0
        for i in backtest.times.indices {
            let year = calendar.component(.year, from: Date(timeIntervalSince1970: backtest.times[i]))
            let isLast = i == backtest.times.count - 1
            let nextYear = isLast ? nil : calendar.component(.year, from: Date(timeIntervalSince1970: backtest.times[i + 1]))
            guard isLast || nextYear != year else { continue }
            if let p = TrendAllocation.performance(backtest.equity, times: backtest.times, from: start, to: i),
               let m = TrendAllocation.performance(backtest.benchmark, times: backtest.times, from: start, to: i) {
                rows.append(YearStats(year: isLast ? "\(year) (en cours)" : "\(year)", portfolio: p.totalReturn,
                                      drawdown: p.maxDrawdown, market: m.totalReturn))
            }
            start = i
        }
        if let p = TrendAllocation.performance(backtest.equity, times: backtest.times, from: 0, to: backtest.times.count - 1),
           let m = TrendAllocation.performance(backtest.benchmark, times: backtest.times, from: 0, to: backtest.times.count - 1) {
            rows.append(YearStats(year: "Par an depuis le début", portfolio: p.yearly, drawdown: p.maxDrawdown, market: m.yearly))
        }
        return rows
    }
}

private struct AssetRow: View {
    let instrument: Instrument
    let position: TrendAllocation.Position?
    let share: Double
    let capital: Double

    var body: some View {
        HStack(spacing: 10) {
            AssetIcon(instrument: instrument)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(AllocationText.asset(instrument)).font(.headline)
                    if let position {
                        Text(position.inTrend ? "Investi" : "À plat")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(position.inTrend ? Color.white : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(position.inTrend ? Color(hex: "#22AB94") : Color.secondary.opacity(0.18), in: Capsule())
                    }
                }
                if let position {
                    Text(detail(position))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text("Chargement…").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(AllocationText.dollars(capital * share)).font(.body.monospacedDigit().weight(.semibold))
                Text(AllocationText.percent(share)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    private func detail(_ position: TrendAllocation.Position) -> String {
        var parts = ["\(AllocationText.signedPercent(position.stretch)) de la ligne",
                     "volatilité \(AllocationText.percent(position.volatility))"]
        if let since = position.since {
            parts.append("depuis le \(Date(timeIntervalSince1970: since + 86_400).formatted(.dateTime.day().month(.abbreviated)))")
        }
        return parts.joined(separator: " · ")
    }
}

private struct YearRow: View {
    let row: AllocationView.YearStats

    var body: some View {
        HStack {
            Text(row.year).font(.subheadline)
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(AllocationText.signedPercent(row.portfolio))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(row.portfolio >= 0 ? Color(hex: "#22AB94") : Color(hex: "#F23645"))
                Text("baisse max \(AllocationText.signedPercent(row.drawdown)) · marché \(AllocationText.signedPercent(row.market))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The replayed portfolio against the three assets held all along, on a log scale.
private struct EquityChart: View {
    let backtest: TrendAllocation.Backtest

    struct Point: Identifiable {
        var id: String { "\(series)-\(time)" }
        var time: Date
        var value: Double
        var series: String
    }

    var body: some View {
        let step = max(1, backtest.times.count / 300)
        let points = stride(from: 0, to: backtest.times.count, by: step).flatMap { i in
            [Point(time: Date(timeIntervalSince1970: backtest.times[i]), value: backtest.equity[i], series: "Portefeuille tendance"),
             Point(time: Date(timeIntervalSince1970: backtest.times[i]), value: backtest.benchmark[i], series: "BTC · ETH · SOL détenus")]
        }
        Chart(points) { point in
            LineMark(x: .value("Date", point.time), y: .value("Valeur", point.value))
                .foregroundStyle(by: .value("Série", point.series))
                .lineStyle(StrokeStyle(lineWidth: point.series == "Portefeuille tendance" ? 2 : 1.2))
        }
        .chartForegroundStyleScale(["Portefeuille tendance": Color(hex: "#22AB94"), "BTC · ETH · SOL détenus": Color.secondary])
        .chartYScale(type: .log)
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel {
                    if let v = value.as(Double.self) { Text("×\(v.formatted(.number.precision(.significantDigits(2))))") }
                }
            }
        }
        .chartLegend(position: .bottom)
    }
}

/// The wallet against the day's targets: what to buy or sell to follow the portfolio.
private struct WalletOrdersSection: View {
    @Bindable var allocation: AllocationCenter
    let wallet: WalletStore

    var body: some View {
        Section {
            if !wallet.isValid {
                NavigationLink {
                    WalletView()
                } label: {
                    Label("Relier mon wallet (lecture seule)", systemImage: "wallet.bifold")
                }
            } else if let snapshot = wallet.snapshot {
                Toggle("Capital = mon wallet (USDC, SOL, BTC, ETH)", isOn: $allocation.usesWalletCapital)
                ForEach(AllocationCenter.instruments) { instrument in
                    if let asset = WalletAsset.asset(forSymbol: instrument.symbol) {
                        HoldingRow(asset: asset, held: snapshot.value(of: asset),
                                   target: allocation.effectiveCapital * allocation.share(of: instrument))
                    }
                }
                HoldingRow(asset: .usdc, held: snapshot.value(of: .usdc) + snapshot.value(of: .usdt),
                           target: allocation.effectiveCapital * (1 - allocation.invested))
                ordersLine(snapshot)
            } else if let problem = wallet.problem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            } else {
                ProgressView()
            }
        } header: {
            Text(wallet.isValid ? "Mon wallet \(wallet.shortAddress)" : "Mon wallet")
        } footer: {
            Text(allocation.usesWalletCapital
                 ? "Le capital est la valeur de tes USDC, SOL, BTC et ETH : les ordres ramènent chacun à son montant du jour. Les écarts de moins de 5 % du capital sont laissés, ils ne paieraient que des frais."
                 : "Active « Capital = mon wallet » pour que les ordres portent sur ce que tu détiens. Sinon, les montants du jour portent sur le capital indiqué plus bas.")
        }
    }

    @ViewBuilder
    private func ordersLine(_ snapshot: WalletSnapshot) -> some View {
        if allocation.usesWalletCapital {
            var targets: [WalletAsset: Double] = [:]
            let _ = AllocationCenter.instruments.forEach { instrument in
                if let asset = WalletAsset.asset(forSymbol: instrument.symbol) { targets[asset] = allocation.share(of: instrument) }
            }
            let holdings = Dictionary(uniqueKeysWithValues: targets.keys.map { ($0, snapshot.value(of: $0)) })
            let orders = Rebalance.orders(holdings: holdings, targets: targets, capital: allocation.effectiveCapital)
            VStack(alignment: .leading, spacing: 4) {
                Text("À faire aujourd'hui").font(.subheadline.weight(.semibold))
                if orders.isEmpty {
                    Text("Rien : ton wallet suit déjà le portefeuille.").font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(orders, id: \.asset) { order in
                        Text(order.deltaUsd > 0
                             ? "Acheter \(AllocationText.dollars(order.deltaUsd)) de \(order.asset.symbol) avec des USDC"
                             : "Vendre \(AllocationText.dollars(-order.deltaUsd)) de \(order.asset.symbol) contre des USDC")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(order.deltaUsd > 0 ? Color(hex: "#22AB94") : Color(hex: "#F23645"))
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }
}

private struct HoldingRow: View {
    let asset: WalletAsset
    let held: Double
    let target: Double

    var body: some View {
        HStack {
            Text(asset.symbol).font(.subheadline.weight(.semibold))
            Spacer()
            Text("détenu \(AllocationText.dollars(held)) · visé \(AllocationText.dollars(target))")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}
