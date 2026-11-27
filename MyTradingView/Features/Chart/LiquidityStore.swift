import CoreGraphics
import Foundation
import Observation
import TradingCore

/// Estimated liquidation heatmap (from Binance perpetual open interest) and live
/// liquidations of the displayed crypto. Rendered once into an image per update,
/// so that panning and zooming stay cheap.
@MainActor
@Observable
final class LiquidityStore {
    enum Window: String, CaseIterable, Identifiable {
        case days3, days7, days30

        var id: String { rawValue }

        var title: String {
            switch self {
            case .days3: "3 jours"
            case .days7: "7 jours"
            case .days30: "30 jours"
            }
        }

        var duration: TimeInterval {
            switch self {
            case .days3: 3 * 86_400
            case .days7: 7 * 86_400
            case .days30: 29.5 * 86_400
            }
        }

        /// Open interest sampling: finer on short windows.
        var period: Timeframe {
            switch self {
            case .days3: .m5
            case .days7: .m15
            case .days30: .h1
            }
        }
    }

    enum Status: Equatable {
        case off, loading, ready, unavailable(String)
    }

    private enum Keys {
        static let enabled = "liquidity.enabled"
        static let profile = "liquidity.profile"
        static let window = "liquidity.window"
    }

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            restart()
        }
    }
    var showProfile: Bool {
        didSet { UserDefaults.standard.set(showProfile, forKey: Keys.profile) }
    }
    var window: Window {
        didSet {
            guard window != oldValue else { return }
            UserDefaults.standard.set(window.rawValue, forKey: Keys.window)
            restart()
        }
    }

    private(set) var status: Status = .off
    private(set) var heatmap: LiquidationHeatmap?
    private(set) var image: CGImage?
    private(set) var clusters: [LiquidationCluster] = []
    /// Liquidations received live since the symbol was opened.
    private(set) var events: [LiquidationEvent] = []

    @ObservationIgnored private let futures: BinanceFuturesProvider
    @ObservationIgnored private var instrument: Instrument?
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?

    init(futures: BinanceFuturesProvider) {
        self.futures = futures
        let defaults = UserDefaults.standard
        isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? false
        showProfile = defaults.object(forKey: Keys.profile) as? Bool ?? true
        window = Window(rawValue: defaults.string(forKey: Keys.window) ?? "") ?? .days7
    }

    /// Perpetual contract of an instrument (Binance USDT pairs only).
    static func perpetualSymbol(of instrument: Instrument?) -> String? {
        guard let instrument, instrument.source == .binance, instrument.symbol.hasSuffix("USDT") else { return nil }
        return instrument.symbol
    }

    func show(_ instrument: Instrument?) {
        guard instrument?.id != self.instrument?.id else { return }
        self.instrument = instrument
        restart()
    }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        restart()
    }

    private func restart() {
        refreshTask?.cancel()
        eventsTask?.cancel()
        refreshTask = nil
        eventsTask = nil
        heatmap = nil
        image = nil
        clusters = []
        events = []
        guard isEnabled else {
            status = .off
            return
        }
        guard let symbol = Self.perpetualSymbol(of: instrument) else {
            status = .unavailable("Liquidations : cryptos Binance en USDT uniquement")
            return
        }
        guard isActive else { return }
        status = .loading
        let window = self.window
        let futures = self.futures
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let end = Date()
                    let start = end.addingTimeInterval(-window.duration)
                    async let oi = futures.openInterest(symbol: symbol, period: window.period, from: start, to: end)
                    async let bars = futures.candles(symbol: symbol, interval: window.period, from: start, to: end)
                    let (points, candles) = try await (oi, bars)
                    let map = await Task.detached(priority: .userInitiated) {
                        LiquidationHeatmapBuilder.build(candles: candles, openInterest: points, period: window.period.seconds)
                    }.value
                    guard !Task.isCancelled, let self else { return }
                    if let map {
                        self.heatmap = map
                        self.image = await Task.detached(priority: .userInitiated) { HeatmapImage.render(map) }.value
                        self.clusters = map.clusters()
                        self.status = .ready
                    } else {
                        self.status = .unavailable("Pas assez de données de futures pour \(symbol)")
                    }
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    if self.heatmap == nil {
                        self.status = .unavailable("Heatmap indisponible : \(error.localizedDescription)")
                    }
                }
                try? await Task.sleep(for: .seconds(300))
            }
        }
        eventsTask = Task { [weak self] in
            for await event in futures.liquidations(symbol: symbol) {
                guard let self else { return }
                self.events.append(event)
                let horizon = Date().timeIntervalSince1970 - window.duration
                if self.events.count > 600 || (self.events.first?.time ?? .infinity) < horizon {
                    self.events = self.events.suffix(600).filter { $0.time >= horizon }
                }
            }
        }
    }
}

/// Renders a heatmap into an image: one pixel per (period, price bin), with a
/// viridis-like color ramp whose transparency follows the amount at stake.
/// Only what stands above the typical level shows, so that the chart and the
/// Trend bands stay readable under it and the big clusters stand out.
enum HeatmapImage {
    static func render(_ map: LiquidationHeatmap) -> CGImage? {
        let width = map.columns
        let height = map.bins
        guard width > 0, height > 0, let scale = map.intensityScale() else { return nil }
        let base = scale.base
        let span = max(scale.reference - scale.base, .leastNormalMagnitude)

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for column in 0..<width {
            for bin in 0..<height {
                let value = map.value(column: column, bin: bin)
                guard value > base else { continue }
                let t = Double(min(1, (value - base) / span))
                guard t > 0.04 else { continue }
                let (r, g, b) = color(t)
                let alpha = min(0.9, 0.9 * pow(t, 0.75))
                let row = height - 1 - bin
                let offset = (row * width + column) * 4
                pixels[offset] = UInt8(r * alpha * 255)
                pixels[offset + 1] = UInt8(g * alpha * 255)
                pixels[offset + 2] = UInt8(b * alpha * 255)
                pixels[offset + 3] = UInt8(alpha * 255)
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Viridis-like ramp: deep purple → blue → teal → green → yellow.
    static func color(_ t: Double) -> (Double, Double, Double) {
        let stops: [(Double, (Double, Double, Double))] = [
            (0.0, (0.27, 0.00, 0.33)),
            (0.25, (0.23, 0.32, 0.55)),
            (0.5, (0.13, 0.57, 0.55)),
            (0.75, (0.37, 0.79, 0.38)),
            (1.0, (0.99, 0.91, 0.14)),
        ]
        for i in 1..<stops.count where t <= stops[i].0 {
            let (t0, c0) = stops[i - 1]
            let (t1, c1) = stops[i]
            let f = (t - t0) / (t1 - t0)
            return (c0.0 + (c1.0 - c0.0) * f, c0.1 + (c1.1 - c0.1) * f, c0.2 + (c1.2 - c0.2) * f)
        }
        return stops[stops.count - 1].1
    }
}
