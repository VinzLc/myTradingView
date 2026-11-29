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
                    Text("Sur le graphique du symbole : entrée et PnL, liquidation, TP et SL posés sur Jupiter. À la fermeture, un niveau gris « fermé » reste à l'entrée.")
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
