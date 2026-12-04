import SwiftUI
import TradingCore

/// The user's wallet: its address, what it holds, and its open Jupiter perps.
struct WalletView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let wallet = app.wallet
        Form {
            Section {
                WalletAddressField(wallet: wallet)
            } header: {
                Text("Adresse")
            } footer: {
                Text("Lecture seule : l'app lit les soldes (RPC Solana public), les prix (Jupiter) et les positions perps (perps-api.jup.ag). Elle n'a aucune clé et ne peut rien signer. L'adresse reste sur cet appareil.")
            }

            if wallet.isValid {
                Section {
                    PerpPositionsList(wallet: wallet)
                    Toggle("Afficher sur le graphique", isOn: Bindable(wallet).showsOnChart)
                } header: {
                    Text("Positions perps Jupiter")
                } footer: {
                    Text("Sur le graphique du symbole : entrée et PnL, liquidation, TP et SL posés sur Jupiter, et la dernière position fermée (entrée, sortie et gain net).")
                }
                if !wallet.history.isEmpty {
                    Section {
                        ForEach(wallet.history.prefix(10)) { position in
                            ClosedPositionRow(position: position)
                        }
                    } header: {
                        Text("Positions fermées")
                    } footer: {
                        Text("D'après les 100 derniers trades du wallet. Gain net de tous les frais (ouverture, fermeture, emprunt), en part de la mise.")
                    }
                }
                Section {
                    if let snapshot = wallet.snapshot {
                        ForEach(WalletAsset.allCases, id: \.self) { asset in
                            BalanceRow(asset: asset, amount: snapshot.balances[asset] ?? 0, value: snapshot.value(of: asset))
                        }
                    } else if let problem = wallet.problem {
                        Text(problem).foregroundStyle(.orange)
                    } else {
                        ProgressView()
                    }
                } header: {
                    Text("Soldes")
                } footer: {
                    Text("BTC compte le wBTC et le cbBTC, ETH l'ETH de Wormhole. Les autres jetons ne sont pas affichés.")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Mon wallet")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .refreshable { await wallet.refresh() }
    }
}

/// Paste or type a Solana address.
struct WalletAddressField: View {
    @Bindable var wallet: WalletStore
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Adresse Solana", text: $text)
                    .font(.callout.monospaced())
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onSubmit(apply)
                if text != wallet.address {
                    Button("OK", action: apply).buttonStyle(.borderless)
                }
            }
            if !text.isEmpty, !SolanaWalletClient.isValidAddress(text.trimmingCharacters(in: .whitespaces)) {
                Text("Ce n'est pas une adresse Solana.").font(.caption).foregroundStyle(.orange)
            }
        }
        .onAppear { text = wallet.address }
    }

    private func apply() {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.isEmpty || SolanaWalletClient.isValidAddress(address) else { return }
        wallet.address = address
    }
}

/// The open perps, or a line saying there are none.
struct PerpPositionsList: View {
    let wallet: WalletStore

    var body: some View {
        if let snapshot = wallet.snapshot {
            if snapshot.positions.isEmpty {
                Text("Aucune position ouverte.").foregroundStyle(.secondary)
            } else {
                ForEach(snapshot.positions) { position in
                    PerpPositionRow(position: position)
                }
            }
        } else if let problem = wallet.problem {
            Text(problem).font(.caption).foregroundStyle(.orange)
        } else {
            ProgressView()
        }
    }
}

struct PerpPositionRow: View {
    let position: JupiterPerpPosition

    var body: some View {
        let isLong = position.side == .long
        let danger = position.liquidationDistance < WalletStore.liquidationWarning
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(isLong ? "▲ LONG" : "▼ SHORT") \(position.market) · \(PlanText.leverage((position.leverage * 10).rounded() / 10))")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color(hex: isLong ? "#22AB94" : "#F23645"), in: Capsule())
                Spacer()
                Text(signed(position.pnlUsd))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(position.pnlUsd >= 0 ? Color(hex: "#22AB94") : Color(hex: "#F23645"))
            }
            Text("Taille \(dollars(position.sizeUsd)) · mise \(dollars(position.collateralUsd))\(position.triggerOrders > 0 ? " · \(position.triggerOrders) TP/SL" : " · sans TP/SL")")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Text("Entrée \(WalletStore.price(position.entryPrice)) · prix \(WalletStore.price(position.markPrice)) · liq. \(WalletStore.price(position.liquidationPrice)) (\(PlanText.share(-position.liquidationDistance)))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(danger ? Color(hex: "#F23645") : Color.secondary)
        }
        .padding(.vertical, 2)
    }

    private func dollars(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2))) + " $"
    }

    private func signed(_ value: Double) -> String {
        (value > 0 ? "+" : value < 0 ? "−" : "") + dollars(abs(value))
    }
}

/// A position closed: side and market, how it ended, net result, entry → exit.
private struct ClosedPositionRow: View {
    let position: ClosedPerpPosition

    var body: some View {
        let green = Color(hex: "#22AB94")
        let red = Color(hex: "#F23645")
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("\(position.side == .long ? "▲ LONG" : "▼ SHORT") \(position.market)"
                     + (position.leverage.map { " · \(PlanText.leverage(($0 * 10).rounded() / 10))" } ?? ""))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(position.side == .long ? green : red)
                Text(ending).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text((position.netPnl > 0 ? "+" : position.netPnl < 0 ? "−" : "") + PlanText.dollars(abs(position.netPnl)))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(position.netPnl >= 0 ? green : red)
            }
            Text("\(WalletStore.price(position.entryPrice)) → \(WalletStore.price(position.exitPrice)) · \(PlanText.dollars(position.sizeUsd)) · \(PlanText.share(position.returnOnDeposit)) · \(position.closedAt.formatted(.dateTime.day().month(.abbreviated)))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private var ending: String {
        switch position.exit {
        case .market: "fermée"
        case .takeProfit: "TP"
        case .stopLoss: "SL"
        case .liquidation: "liquidée"
        }
    }
}

private struct BalanceRow: View {
    let asset: WalletAsset
    let amount: Double
    let value: Double

    var body: some View {
        HStack {
            Text(asset.symbol).font(.subheadline.weight(.semibold))
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(AllocationText.dollars(value)).font(.subheadline.monospacedDigit())
                Text(amount.formatted(.number.precision(.significantDigits(1...6))))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(amount > 0 ? Color.primary : Color.secondary)
    }
}
