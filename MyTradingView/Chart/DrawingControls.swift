import SwiftUI
import TradingCore

/// Shown while a drawing tool is active.
struct DrawingHintBanner: View {
    let model: ChartModel
    let tool: DrawingKind

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: tool.systemImage)
                .foregroundStyle(Color.accentColor)
            Text(model.isAwaitingSecondPoint ? "Place le second point" : tool.hint)
                .lineLimit(2)
            Button("Annuler") { model.cancelDrawing() }
                .fontWeight(.semibold)
                .buttonStyle(.borderless)
        }
        .font(.footnote)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .floatingBackground(in: Capsule())
    }
}

/// Edit bar of the selected drawing: color, extension, alert, delete.
struct DrawingSelectionBar: View {
    let model: ChartModel
    let drawing: Drawing
    var onCreateAlert: ((Double) -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            ForEach(ChartModel.drawingPalette, id: \.self) { hex in
                Button {
                    model.updateDrawing(drawing.id) { $0.colorHex = hex }
                } label: {
                    Circle()
                        .fill(Color(hex: hex))
                        .frame(width: 18, height: 18)
                        .overlay {
                            if hex == drawing.colorHex {
                                Circle().stroke(Color.primary, lineWidth: 2).padding(-3)
                            }
                        }
                        .frame(width: 26, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Divider().frame(height: 20)

            if drawing.kind != .horizontalLine {
                Button {
                    model.updateDrawing(drawing.id) { $0.extendRight.toggle() }
                } label: {
                    Image(systemName: "arrow.right.to.line")
                        .foregroundStyle(drawing.extendRight ? Color.accentColor : Color.primary)
                        .frame(width: 32, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Prolonger vers la droite")
            }

            if drawing.kind == .horizontalLine, let onCreateAlert, let price = drawing.points.first?.price {
                Button {
                    onCreateAlert(price)
                } label: {
                    Image(systemName: "bell.badge")
                        .frame(width: 32, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Créer une alerte sur ce niveau")
            }

            Button(role: .destructive) {
                model.removeDrawing(drawing.id)
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(Color.red)
                    .frame(width: 32, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Supprimer le dessin (⌘⌫)")
        }
        .font(.system(size: 15))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .floatingBackground(in: Capsule())
    }
}
