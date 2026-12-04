import Foundation
import Observation
import TradingCore

/// Section header of the watchlist (as in TradingView).
struct WatchlistSection: Codable, Hashable, Identifiable {
    var id: UUID
    var title: String

    init(id: UUID = UUID(), title: String) {
        self.id = id
        self.title = title
    }
}

/// One row of the watchlist: a section header or a symbol.
enum WatchlistEntry: Codable, Hashable, Identifiable {
    case section(WatchlistSection)
    case instrument(Instrument)

    var id: String {
        switch self {
        case .section(let section): "section:\(section.id.uuidString)"
        case .instrument(let instrument): instrument.id
        }
    }

    var instrument: Instrument? {
        if case .instrument(let instrument) = self { return instrument }
        return nil
    }

    var section: WatchlistSection? {
        if case .section(let section) = self { return section }
        return nil
    }
}

/// Persisted watchlist (symbols grouped in collapsible sections).
/// Live quotes come from the shared `QuoteHub`.
@MainActor
@Observable
final class WatchlistStore {
    /// Synced with iCloud.
    static let storageKey = "watchlist.v2"
    private static let collapsedKey = "watchlist.collapsedSections"

    private(set) var entries: [WatchlistEntry] {
        didSet {
            Persistence.save(entries, forKey: Self.storageKey)
            hub.subscribe("watchlist", to: items)
        }
    }
    /// Collapsed sections (kept on this device only).
    private(set) var collapsedSections: Set<UUID> {
        didSet { Persistence.save(collapsedSections, forKey: Self.collapsedKey) }
    }
    /// Order of the symbols within each section (kept on this device only).
    var sortOrder: WatchlistSort {
        didSet { UserDefaults.standard.set(sortOrder.rawValue, forKey: Self.sortKey) }
    }
    private static let sortKey = "watchlist.sort"

    @ObservationIgnored private let hub: QuoteHub

    init(hub: QuoteHub) {
        self.hub = hub
        entries = Persistence.load([WatchlistEntry].self, forKey: Self.storageKey) ?? Self.defaults
        collapsedSections = Persistence.load(Set<UUID>.self, forKey: Self.collapsedKey) ?? []
        sortOrder = UserDefaults.standard.string(forKey: Self.sortKey).flatMap(WatchlistSort.init(rawValue:)) ?? .manual
        hub.subscribe("watchlist", to: items)
    }

    var quotes: [Instrument.ID: Quote] { hub.quotes }

    var items: [Instrument] { entries.compactMap(\.instrument) }

    /// Rows on screen: every header, and the symbols of expanded sections.
    var visibleEntries: [WatchlistEntry] {
        var rows: [WatchlistEntry] = []
        var hidden = false
        for entry in entries {
            if let section = entry.section {
                hidden = collapsedSections.contains(section.id)
                rows.append(entry)
            } else if !hidden {
                rows.append(entry)
            }
        }
        return rows
    }

    /// Rows on screen in the chosen order: each section's symbols sorted by their change (those
    /// without one last, in their own order); as arranged by hand in manual order.
    var displayedEntries: [WatchlistEntry] {
        let visible = visibleEntries
        guard sortOrder != .manual else { return visible }
        var rows: [WatchlistEntry] = []
        var run: [WatchlistEntry] = []
        func flush() {
            rows += sortOrder.sorted(run) { quotes[$0.id] }
            run = []
        }
        for entry in visible {
            if entry.section != nil {
                flush()
                rows.append(entry)
            } else {
                run.append(entry)
            }
        }
        flush()
        return rows
    }

    /// Removes rows by their id (from a sorted list, where positions differ from the saved order).
    func remove(ids: Set<String>) {
        entries.removeAll { ids.contains($0.id) }
        collapsedSections = collapsedSections.filter { id in entries.contains { $0.section?.id == id } }
    }

    func contains(_ instrument: Instrument) -> Bool {
        entries.contains { $0.id == instrument.id }
    }

    func instrument(withID id: Instrument.ID) -> Instrument? {
        items.first { $0.id == id }
    }

    // MARK: Symbols

    func add(_ instrument: Instrument) {
        guard !contains(instrument) else { return }
        entries.append(.instrument(instrument))
    }

    func remove(_ instrument: Instrument) {
        entries.removeAll { $0.id == instrument.id }
    }

    func toggle(_ instrument: Instrument) {
        if contains(instrument) { remove(instrument) } else { add(instrument) }
    }

    /// Deletes rows by their position on screen (a section header deletion keeps its symbols).
    func remove(atVisibleOffsets offsets: IndexSet) {
        let visible = visibleEntries
        let ids = Set(offsets.map { visible[$0].id })
        entries.removeAll { ids.contains($0.id) }
        collapsedSections = collapsedSections.filter { id in entries.contains { $0.section?.id == id } }
    }

    /// Reorders rows by their position on screen. A collapsed section moves with its hidden symbols.
    func move(fromVisibleOffsets source: IndexSet, toVisibleOffset destination: Int) {
        let visible = visibleEntries
        var moving: [WatchlistEntry] = []
        for offset in source {
            let entry = visible[offset]
            moving.append(entry)
            if let section = entry.section, collapsedSections.contains(section.id) {
                moving.append(contentsOf: hiddenEntries(of: section.id))
            }
        }
        let movingIDs = Set(moving.map(\.id))
        var remaining = entries.filter { !movingIDs.contains($0.id) }
        // Insert before the first row at or after `destination` that stays in place.
        let anchor = visible[min(destination, visible.count)...].first { !movingIDs.contains($0.id) }
        let index = anchor.flatMap { anchor in remaining.firstIndex { $0.id == anchor.id } } ?? remaining.count
        remaining.insert(contentsOf: moving, at: index)
        entries = remaining
    }

    private func hiddenEntries(of sectionID: UUID) -> [WatchlistEntry] {
        guard let start = entries.firstIndex(where: { $0.section?.id == sectionID }) else { return [] }
        return Array(entries[(start + 1)...].prefix { $0.section == nil })
    }

    // MARK: Sections

    @discardableResult
    func addSection(title: String = "Nouvelle section") -> WatchlistSection {
        let section = WatchlistSection(title: title)
        entries.append(.section(section))
        return section
    }

    func renameSection(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = entries.firstIndex(where: { $0.section?.id == id }) else { return }
        entries[index] = .section(WatchlistSection(id: id, title: trimmed))
    }

    /// Removes the header only: its symbols join the previous section.
    func removeSection(_ id: UUID) {
        entries.removeAll { $0.section?.id == id }
        collapsedSections.remove(id)
    }

    func toggleCollapsed(_ id: UUID) {
        if collapsedSections.contains(id) {
            collapsedSections.remove(id)
        } else {
            collapsedSections.insert(id)
        }
    }

    /// Re-reads the saved list (after an iCloud update, for instance).
    func reload() {
        guard let saved = Persistence.load([WatchlistEntry].self, forKey: Self.storageKey), saved != entries else { return }
        entries = saved
    }

    // MARK: Initial list

    static let defaults: [WatchlistEntry] = {
        func stock(_ symbol: String, _ name: String, _ exchange: String = "NasdaqGS") -> WatchlistEntry {
            .instrument(Instrument(symbol: symbol, name: name, source: .yahoo, assetClass: .stock, exchange: exchange, currency: "USD"))
        }
        func crypto(_ symbol: String, _ name: String) -> WatchlistEntry {
            .instrument(Instrument(symbol: symbol, name: name, source: .binance, assetClass: .crypto, exchange: "Binance", currency: "USDT"))
        }
        return [
            .section(WatchlistSection(id: UUID(uuidString: "5E1C7A10-0000-4000-8000-000000000001")!, title: "Stocks")),
            stock("PLTR", "Palantir Technologies Inc."),
            stock("TSLA", "Tesla, Inc."),
            stock("GOOGL", "Alphabet Inc."),
            crypto("BTCUSDT", "Bitcoin / TetherUS"),
            stock("AVGO", "Broadcom Inc."),
            stock("ASML", "ASML Holding N.V."),
            crypto("SOLUSDT", "Solana / TetherUS"),
            stock("MSTR", "Strategy Inc"),
            stock("TSM", "Taiwan Semiconductor Manufacturing", "NYSE"),
            crypto("JUPUSDT", "Jupiter / TetherUS"),
            stock("SPCX", "Space Exploration Technologies Corp."),
            stock("NVDA", "NVIDIA Corporation"),
            stock("LRCX", "Lam Research Corporation"),
            stock("UMAC", "Unusual Machines, Inc.", "NYSE American"),
            stock("ARM", "Arm Holdings plc"),
            stock("MARA", "MARA Holdings, Inc.", "NasdaqCM"),
            stock("MRVL", "Marvell Technology, Inc."),
            stock("AMD", "Advanced Micro Devices, Inc."),
            stock("MU", "Micron Technology, Inc."),
            stock("ALAB", "Astera Labs, Inc."),
            .section(WatchlistSection(id: UUID(uuidString: "5E1C7A10-0000-4000-8000-000000000002")!, title: "Section 1")),
            stock("TTWO", "Take-Two Interactive Software, Inc."),
            stock("LCID", "Lucid Group, Inc."),
            stock("MSFT", "Microsoft Corporation"),
            stock("RIVN", "Rivian Automotive, Inc."),
        ]
    }()
}

/// How the symbols of each section are ordered: by hand, or by their change of the day or out
/// of the regular session (pre- / post-market), biggest rise or biggest fall first.
enum WatchlistSort: String, CaseIterable, Identifiable {
    case manual, dayChangeDown, dayChangeUp, extendedDown, extendedUp

    var id: String { rawValue }

    var title: String {
        switch self {
        case .manual: "Ordre manuel"
        case .dayChangeDown: "Variation du jour : hausses d'abord"
        case .dayChangeUp: "Variation du jour : baisses d'abord"
        case .extendedDown: "Pré / post-market : hausses d'abord"
        case .extendedUp: "Pré / post-market : baisses d'abord"
        }
    }

    var systemImage: String {
        switch self {
        case .manual: "line.3.horizontal"
        case .dayChangeDown, .extendedDown: "arrow.down.right"
        case .dayChangeUp, .extendedUp: "arrow.up.right"
        }
    }

    /// The value sorted on, nil when the symbol has none (no quote yet, no extended hours).
    func value(of quote: Quote?) -> Double? {
        switch self {
        case .manual: nil
        case .dayChangeDown, .dayChangeUp: quote?.changePercent
        case .extendedDown, .extendedUp: quote?.extended?.changePercent
        }
    }

    /// `rows` sorted on their value, stable; rows without one keep their order, after the others.
    func sorted(_ rows: [WatchlistEntry], quote: (Instrument) -> Quote?) -> [WatchlistEntry] {
        guard self != .manual else { return rows }
        let descending = self == .dayChangeDown || self == .extendedDown
        let keyed = rows.enumerated().map { (offset: $0.offset, row: $0.element, value: $0.element.instrument.flatMap { value(of: quote($0)) }) }
        return keyed.sorted { a, b in
            switch (a.value, b.value) {
            case let (x?, y?) where x != y: return descending ? x > y : x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.row)
    }
}
