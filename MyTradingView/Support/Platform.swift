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

#if os(iOS)
/// Screen edge where iOS (27.1 and later) puts its vertical bar — the column that
/// holds the clock and the navigation buttons on the folded iPhone Duo's outer screen.
/// Its area stays reserved in the safe area even when the bar is empty.
enum VerticalBarEdge {
    case none, leading, trailing

    var edges: Edge.Set {
        switch self {
        case .none: []
        case .leading: .leading
        case .trailing: .trailing
        }
    }
}

private struct VerticalBarEdgeKey: EnvironmentKey, UITraitBridgedEnvironmentKey {
    static let defaultValue = VerticalBarEdge.none

    static func read(from traitCollection: UITraitCollection) -> VerticalBarEdge {
        if #available(iOS 27.1, *) {
            switch traitCollection.verticalBarEdge {
            case .leading: return .leading
            case .trailing: return .trailing
            default: return .none
            }
        }
        return .none
    }

    /// A system trait: nothing to write back.
    static func write(to mutableTraits: inout UIMutableTraits, value: VerticalBarEdge) {}
}

extension EnvironmentValues {
    var verticalBarEdge: VerticalBarEdge {
        get { self[VerticalBarEdgeKey.self] }
        set { self[VerticalBarEdgeKey.self] = newValue }
    }
}
#endif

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
