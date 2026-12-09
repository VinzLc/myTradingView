import SwiftUI
import TradingCore

struct SymbolSearchView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        @Bindable var search = app.search
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Symbole, nom ou paire : BTC, AAPL, CAC 40, BTC/SOL…", text: $search.query)
                        .textFieldStyle(.plain)
                        .focused($isFieldFocused)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.characters)
                        .submitLabel(.search)
                        #endif
                    if search.isSearching {
                        ProgressView().controlSize(.small)
                    } else if !search.query.isEmpty {
                        Button {
                            search.query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal)
                .padding(.top, 8)

                Picker("Catégorie", selection: $search.scope) {
                    ForEach(SymbolSearchModel.Scope.allCases) { scope in
                        Text(scope.title).tag(scope)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal)
                .padding(.vertical, 8)

                List {
                    if search.trimmedQuery.isEmpty {
                        Section("Suggestions") {
                            ForEach(filtered(SymbolSearchModel.suggestions, scope: search.scope)) { row($0) }
                        }
                    } else {
                        // In "Tout", keep both sections visible; dedicated scopes show everything.
                        let limit = search.scope == .all ? 8 : Int.max
                        let pairs = filtered(search.pairResults, scope: search.scope)
                        if !pairs.isEmpty {
                            Section("Paire · ratio des deux prix, en ligne") {
                                ForEach(pairs) { row($0) }
                            }
                        }
                        if search.scope != .markets, !search.cryptoResults.isEmpty {
                            Section("Crypto · Binance") {
                                ForEach(search.cryptoResults.prefix(limit)) { row($0) }
                            }
                        }
                        if search.scope != .crypto, !search.marketResults.isEmpty {
                            Section("Actions, indices, forex · Yahoo Finance") {
                                ForEach(search.marketResults.prefix(limit)) { row($0) }
                            }
                        }
                    }
                }
                .overlay { emptyState(search) }
            }
            .navigationTitle("Rechercher un symbole")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
        }
        .onAppear { isFieldFocused = true }
        #if os(macOS)
        .frame(minWidth: 540, idealWidth: 580, minHeight: 540, idealHeight: 640)
        #endif
    }

    @ViewBuilder
    private func emptyState(_ search: SymbolSearchModel) -> some View {
        let hasResults = (search.scope != .markets && !search.cryptoResults.isEmpty)
            || (search.scope != .crypto && !search.marketResults.isEmpty)
            || !filtered(search.pairResults, scope: search.scope).isEmpty
        if !search.trimmedQuery.isEmpty, !search.isSearching, !hasResults {
            if let error = search.errorMessage {
                ContentUnavailableView("Recherche impossible", systemImage: "wifi.exclamationmark", description: Text(error))
            } else {
                ContentUnavailableView.search(text: search.trimmedQuery)
            }
        }
    }

    private func filtered(_ instruments: [Instrument], scope: SymbolSearchModel.Scope) -> [Instrument] {
        // A pair counts as crypto when both its sides are.
        let isCrypto = { (instrument: Instrument) in
            instrument.assetClass == .crypto || (instrument.source == .ratio && !instrument.usesYahoo)
        }
        return switch scope {
        case .all: instruments
        case .crypto: instruments.filter(isCrypto)
        case .markets: instruments.filter { !isCrypto($0) }
        }
    }

    private func row(_ instrument: Instrument) -> some View {
        let inWatchlist = app.watchlist.contains(instrument)
        return HStack(spacing: 10) {
            Button {
                app.open(instrument)
                dismiss()
            } label: {
                HStack(spacing: 10) {
                    AssetIcon(instrument: instrument)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(instrument.displaySymbol).font(.body.weight(.semibold))
                        Text(instrument.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(instrument.assetClass.displayName)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                        Text(instrument.exchange ?? instrument.source.displayName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                app.watchlist.toggle(instrument)
            } label: {
                Image(systemName: inWatchlist ? "star.fill" : "star")
                    .foregroundStyle(inWatchlist ? Color.yellow : Color.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(inWatchlist ? "Retirer de la watchlist" : "Ajouter à la watchlist")
        }
    }
}
