import SwiftUI

/// True when the window is narrow: iPhone, folded iPhone Duo (outer screen),
/// Slide Over… The chart then moves its toolbar to the bottom, within thumb reach.
private struct CompactLayoutKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isCompactLayout: Bool {
        get { self[CompactLayoutKey.self] }
        set { self[CompactLayoutKey.self] = newValue }
    }
}

extension View {
    /// Liquid Glass on iOS / macOS 26, a material before that.
    @ViewBuilder
    func floatingBackground<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }
}

extension Duration {
    var timeInterval: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
