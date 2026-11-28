import SwiftUI
import TradingCore

/// The Jupiter plan of a signal: TP, leverage and liquidation, what the same plan did on
/// the past signals, and the other TP and leverage choices with their own record.
struct PlanView: View {
    let instrumentID: Instrument.ID
    let timeframe: Timeframe
    let signal: TradeSignal
    /// Shows the signal on the chart (and closes the screens above it).
    var onOpenChart: (() -> Void)?

    @Environment(AppModel.self) private var app
    /// Choices made on this screen; nil keeps the plan's.
    @State private var leverage: Double?
    @State private var targetUnits: Double?

    private static let green = Color(hex: "#22AB94")
    private static let red = Color(hex: "#F23645")

    private var instrument: Instrument? { SignalCenter.instruments.first { $0.id == instrumentID } }
    private var format: PriceFormat { PriceFormat.infer(fromPrice: signal.price, assetClass: .crypto) }
    private var record: SignalRecord? {
        app.signals.journal.first {
            $0.instrumentID == instrumentID && $0.timeframe == timeframe
                && $0.signal.barTime == signal.barTime && $0.signal.side == signal.side
        }
    }

    var body: some View {
        Group {
            if let plan = currentPlan {
                content(plan)
            } else {
                ContentUnavailableView("Plan indisponible", systemImage: "scope",
                                       description: Text("Ce signal date d'avant les plans de trade : il lui manque la mesure de volatilité qui place le TP."))
            }
        }
        .navigationTitle("Plan Jupiter")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if let onOpenChart {
                ToolbarItem(placement: .primaryAction) {
                    Button("Graphique", systemImage: "chart.xyaxis.line", action: onOpenChart)
                }
            }
        }
    }

    /// The plan with this screen's choices, or as it was given with the signal.
    private var currentPlan: TradePlan? {
        let given = record?.plan
        var units = targetUnits
        if units == nil, let given, let unit = signal.unit, unit > 0 {
            units = abs(given.targetPrice - signal.price) / unit
        }
        return app.signals.plan(for: signal, instrumentID: instrumentID, timeframe: timeframe,
                                leverage: leverage ?? given?.leverage, targetUnits: units)
    }

    /// Another leverage, with the same TP.
    private func choose(leverage value: Double, in plan: TradePlan) {
        if targetUnits == nil { targetUnits = plan.chosen.targetUnits }
        leverage = value
    }

    // MARK: Content

    private func content(_ plan: TradePlan) -> some View {
        let choice = plan.chosen
        let history = app.signals.planHistory(for: signal, timeframe: timeframe)
        return Form {
            Section {
                header
                PlanRow(title: "Entrée", value: format.string(signal.price), detail: "Clôture de la bougie du signal.")
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    if let price = app.signals.lastPrice(of: instrumentID) {
                        let move = (signal.side == .long ? price - signal.price : signal.price - price) / signal.price
                        PlanRow(title: "Prix actuel", value: "\(format.string(price)) · \(PlanText.move(move))",
                                color: move >= 0 ? Self.green : Self.red)
                    }
                }
                if let outcome = record?.outcome {
                    PlanRow(title: "Résultat du plan", value: PlanText.result(outcome),
                            color: outcome.returnOnDeposit >= 0 ? Self.green : Self.red,
                            detail: "Après \(outcome.bars) bougie\(outcome.bars > 1 ? "s" : ""), au levier du plan donné avec le signal.")
                }
            }

            Section {
                PlanRow(title: "TP", value: "\(format.string(choice.targetPrice)) · \(PlanText.move(choice.targetMove))",
                        color: Self.green,
                        detail: choice.stats.count > 0
                            ? "Atteint par \(percent(choice.stats.targetRate)) des signaux semblables en \(SignalCenter.followedBars) bougies."
                            : "Pas encore d'historique pour ce TP.")
                leveragePicker(plan)
                PlanRow(title: "Liquidation", value: "\(format.string(choice.liquidationPrice)) · \(PlanText.move(choice.liquidationMove))",
                        color: Self.red, detail: liquidationDetail(plan))
                PlanRow(title: "Au TP", value: "\(PlanText.share(choice.returnAtTarget)) de la mise",
                        color: choice.returnAtTarget >= 0 ? Self.green : Self.red,
                        detail: choice.returnAtTarget >= 0
                            ? "Frais d'ouverture et de fermeture compris."
                            : "TP trop proche : il ne couvre pas les frais d'ouverture et de fermeture.")
                PlanRow(title: "Si liquidé", value: "\(PlanText.share(choice.returnIfLiquidated)) de la mise", color: Self.red,
                        detail: plan.market.kind == .orderBook ? "Jupiter rend la marge de maintien (2,5 % de la taille)." : nil)
                PlanRow(title: "Sortie", value: exitTime.formatted(date: .omitted, time: .shortened),
                        detail: "Sans TP ni liquidation après \(SignalCenter.followedBars) bougies, ferme la position.")
            } header: {
                Text("Le plan")
            }

            Section {
                verdict(plan, minLevel: history.minLevel)
            } header: {
                Text("Ce que dit l'historique")
            } footer: {
                Text("Chaque signal \(history.minLevel > 1 ? "de niveau \(history.minLevel) ou plus " : "")des \(windowDays) derniers jours sur BTC, SOL et JUP est rejoué avec ce plan, à la volatilité d'aujourd'hui : TP, liquidation selon les règles de Jupiter, ou fermeture à la fin du plan. Une bougie qui touche le TP et la liquidation compte comme une liquidation.")
            }

            Section {
                ForEach(plan.targets, id: \.targetPrice) { option in
                    Button {
                        targetUnits = option.targetUnits
                    } label: {
                        ChoiceRow(title: "\(PlanText.move(option.targetMove)) · \(format.string(option.targetPrice))",
                                  rate: "\(percent(option.stats.targetRate)) atteints",
                                  result: option.stats.averageReturn, count: option.stats.count,
                                  isChosen: abs(option.targetMove - choice.targetMove) < 1e-9)
                    }
                    .buttonStyle(.plain)
                }
                if let liquidity = plan.liquidityTarget {
                    ChoiceRow(title: "Cible de liquidités · \(format.string(liquidity.targetPrice))",
                              rate: "\(percent(liquidity.stats.targetRate)) atteints",
                              result: liquidity.stats.averageReturn, count: liquidity.stats.count, isChosen: false)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Où mettre le TP · à \(PlanText.leverage(choice.leverage))")
            } footer: {
                Text("Pour chaque TP : part des signaux semblables qui l'ont atteint, et résultat moyen par trade sur la mise. Un TP proche est souvent atteint mais rapporte peu face aux frais ; un TP lointain l'est rarement. La cible de liquidités est le plus gros paquet de liquidations du camp opposé.")
            }

            Section {
                ForEach(plan.leverages, id: \.leverage) { option in
                    Button {
                        choose(leverage: option.leverage, in: plan)
                    } label: {
                        ChoiceRow(title: "\(PlanText.leverage(option.leverage)) · liq. \(PlanText.move(option.liquidationMove))",
                                  rate: "\(percent(option.stats.liquidationRate)) liquidés",
                                  result: option.stats.averageReturn, count: option.stats.count,
                                  isChosen: option.leverage == choice.leverage,
                                  isRisky: option.leverage > plan.safeLeverage)
                    }
                    .buttonStyle(.plain)
                }
                if choice.leverage != app.signals.preferredLeverage {
                    Button("Utiliser \(PlanText.leverage(choice.leverage)) pour les prochains plans") {
                        app.signals.preferredLeverage = choice.leverage
                    }
                }
            } header: {
                Text("Quel levier · TP \(PlanText.move(choice.targetMove))")
            } footer: {
                Text("Plus de levier multiplie le gain au TP mais rapproche la liquidation : en orange, ceux qui auraient liquidé plus d'un signal sur 20 en gardant la position jusqu'à la sortie (le TP en sauve une partie, d'où des taux plus bas ici). Sans avantage mesuré, le levier multiplie surtout les pertes.")
            }

            Section {
                jupiterAdvice(plan)
            } header: {
                Text("Sur Jupiter")
            } footer: {
                Text("Estimation d'après les frais et les règles publiés par Jupiter. Le prix de liquidation exact est celui que Jupiter affiche à l'ouverture ; les frais d'emprunt et le funding varient.")
            }
        }
        .formStyle(.grouped)
    }

    private var header: some View {
        HStack(spacing: 10) {
            if let instrument {
                AssetIcon(instrument: instrument)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("\(instrument?.displaySymbol ?? signal.side.rawValue) · \(timeframe.label)").font(.headline)
                Text(Date(timeIntervalSince1970: signal.barTime + timeframe.seconds),
                     format: .dateTime.day().month().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            SignalBadge(signal: signal)
        }
    }

    private func leveragePicker(_ plan: TradePlan) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Picker("Levier", selection: Binding(get: { plan.chosen.leverage }, set: { choose(leverage: $0, in: plan) })) {
                ForEach(plan.leverages.map(\.leverage), id: \.self) { value in
                    Text(PlanText.leverage(value)).tag(value)
                }
            }
            Text(leverageDetail(plan))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func leverageDetail(_ plan: TradePlan) -> String {
        guard plan.sampleCount > 0 else { return "Pas encore d'historique pour conseiller un levier." }
        var text = "Au plus \(PlanText.leverage(plan.safeLeverage)) : au-delà, plus d'un signal sur 20 aurait été liquidé en gardant la position jusqu'à la sortie."
        if let recommended = plan.recommendedLeverage {
            text += " Meilleur résultat de l'historique : \(PlanText.leverage(recommended))."
        }
        return text
    }

    private func liquidationDetail(_ plan: TradePlan) -> String {
        switch plan.market.kind {
        case .pool:
            return "Frais d'emprunt compris : elle se rapproche d'environ \(PlanText.move(plan.market.hourlyFee).dropFirst()) par heure."
        case .orderBook:
            return "Sur le prix de marque : marge de maintien 2,5 %, frais de liquidation 0,75 %."
        }
    }

    private var exitTime: Date {
        Date(timeIntervalSince1970: signal.barTime + Double(SignalCenter.followedBars + 1) * timeframe.seconds)
    }

    private var windowDays: Int {
        Int((SignalCenter.liquidityWindow(for: timeframe).duration / 86_400).rounded())
    }

    // MARK: Verdict

    private func verdict(_ plan: TradePlan, minLevel: Int) -> some View {
        let stats = plan.chosen.stats
        let (title, icon, color): (String, String, Color) = switch plan.verdict {
        case .edge: ("Avantage mesuré", "checkmark.seal.fill", Self.green)
        case .noEdge: ("Pas d'avantage mesuré", "exclamationmark.triangle.fill", .orange)
        case .tooFewSignals: ("Historique insuffisant", "hourglass", .secondary)
        }
        let breakdown = "\(percent(stats.targetRate)) de TP, \(percent(stats.liquidationRate)) de liquidations, \(percent(stats.expiryRate)) fermés à la fin du plan"
        let detail: String = switch plan.verdict {
        case .edge:
            "Ce plan a rapporté en moyenne \(PlanText.share(stats.averageReturn)) de la mise par trade sur \(stats.count) signaux semblables (\(breakdown)), sur les plus anciens comme sur les plus récents."
        case .noEdge where stats.averageReturn < 0:
            "Rejoué sur \(stats.count) signaux semblables, ce plan perd en moyenne \(PlanText.share(stats.averageReturn)) de la mise par trade (\(breakdown)). Aucun TP ni levier n'a battu les frais de façon fiable : les signaux ne valent pas encore une position."
        case .noEdge:
            "Rejoué sur \(stats.count) signaux semblables, ce plan fait \(PlanText.share(stats.averageReturn)) de la mise par trade (\(breakdown)) : trop peu, ou trop irrégulier, pour écarter la chance."
        case .tooFewSignals where plan.sampleCount == 0:
            "Pas d'historique pour ce signal : les signaux sont maintenant analysés en \(app.signals.timeframe.label), ou l'analyse démarre. Les prix du plan restent justes."
        case .tooFewSignals:
            "Seulement \(plan.sampleCount) signaux semblables ont fini leur plan ; il en faut \(TradePlanner.minimumSamples) pour juger. Les prix du plan restent justes, pas ses statistiques."
        }
        return VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.headline)
                .foregroundStyle(color)
            Text(detail)
                .font(.callout)
        }
        .padding(.vertical, 2)
    }

    // MARK: Jupiter

    @ViewBuilder
    private func jupiterAdvice(_ plan: TradePlan) -> some View {
        let market = plan.market
        let choice = plan.chosen
        switch market.kind {
        case .pool:
            Text("Marché \(market.asset) (pool JLP) : levier de 1,1 à \(PlanText.leverage(market.maxLeverage)), mise de \(Int(market.minimumDeposit)) $ minimum.")
            Text("Frais : 0,06 % de la taille à l'ouverture et à la fermeture, plus l'emprunt horaire (environ 0,01 % de la taille par heure, selon l'utilisation du pool).")
            Text("Pose le TP à \(format.string(choice.targetPrice)) avec TP/SL : Jupiter ferme la position quand le prix oracle l'atteint. À partir de x150, un ordre au marché n'accepte pas de TP/SL.")
        case .orderBook:
            Text("Marché \(market.asset) (bêta, carnet d'ordres) : levier jusqu'à \(PlanText.leverage(market.maxLeverage)) jusqu'à 10 000 $ de taille, mise de \(Int(market.minimumDeposit)) $ minimum en USDC.")
            Text("Frais : 0,035 % de la taille à l'ouverture et à la fermeture (au marché), plus le funding horaire, payé ou reçu selon le camp.")
            Text("Pas de TP/SL sur les marchés bêta : l'app te prévient quand le prix touche \(format.string(choice.targetPrice)) (Signaux › Suivre les plans), à toi de fermer.")
        }
    }

    private func percent(_ rate: Double) -> String {
        "\(Int((rate * 100).rounded())) %"
    }
}

/// "Title …… value", with an optional explanation under it.
private struct PlanRow: View {
    let title: String
    let value: String
    var color: Color = .primary
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                Spacer(minLength: 12)
                Text(value)
                    .font(.body.monospacedDigit().weight(.semibold))
                    .foregroundStyle(color)
                    .multilineTextAlignment(.trailing)
            }
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// One TP or leverage choice: what it is, how often it hit / liquidated, average result.
private struct ChoiceRow: View {
    let title: String
    let rate: String
    let result: Double
    let count: Int
    var isChosen = false
    var isRisky = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.accentColor)
                .opacity(isChosen ? 1 : 0)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline.monospacedDigit().weight(isChosen ? .semibold : .regular))
                    .foregroundStyle(isRisky ? Color.orange : Color.primary)
                Text(count > 0 ? rate : "pas d'historique")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(count > 0 ? "\(PlanText.share(result)) / trade" : "—")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(count == 0 ? Color.secondary : (result >= 0 ? Color(hex: "#22AB94") : Color(hex: "#F23645")))
        }
        .contentShape(Rectangle())
    }
}
