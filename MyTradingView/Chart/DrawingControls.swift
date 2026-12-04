import SwiftUI
import TradingCore

/// Shown while a drawing tool is active.
struct DrawingHintBanner: View {
    let model: ChartModel
    let tool: DrawingKind

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: model.toolLevel?.systemImage ?? tool.systemImage)
                .foregroundStyle(model.toolLevel.map { Color(hex: $0.colorHex) } ?? Color.accentColor)
            Text(model.isAwaitingSecondPoint ? "Place le second point"
                 : model.toolLevel.map { "\($0.menuTitle) : \(tool.hint.lowercased())" } ?? tool.hint)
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

/// Shown while the bell is armed: the next touch on the chart places an alert.
struct AlertPlacementBanner: View {
    let model: ChartModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "bell.badge.plus")
                .foregroundStyle(ChartRenderer.alertColor)
            Text(model.alertPlacement.map { "Alerte à \(model.priceFormat.string($0)) : relâche pour la poser" }
                 ?? "Touche le graphique au prix de l'alerte")
                .monospacedDigit()
                .lineLimit(2)
            Button("Annuler") { model.cancelAlertPlacement() }
                .fontWeight(.semibold)
                .buttonStyle(.borderless)
        }
        .font(.footnote)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .floatingBackground(in: Capsule())
    }
}

/// Edit bar of the selected drawing: color, extension, trade level and position size, alert, delete.
struct DrawingSelectionBar: View {
    let model: ChartModel
    let drawing: Drawing
    var onCreateAlert: ((Double) -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            // A trade level's color tells its role.
            if drawing.tradeLevel == nil {
                palette
                Divider().frame(height: 20)
            }

            if drawing.kind == .horizontalLine {
                TradeLevelMenu(model: model, drawing: drawing)
                if drawing.tradeLevel?.isEntry == true {
                    PositionSizeButton(model: model, drawing: drawing)
                }
            }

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

            // A Fibonacci retracement: an alert on one of its levels.
            if drawing.kind == .fibonacci, let onCreateAlert, drawing.points.count == 2 {
                Menu {
                    ForEach(Fibonacci.levels, id: \.self) { level in
                        let price = Fibonacci.price(at: level, from: drawing.points[0].price, to: drawing.points[1].price)
                        Button("\(String(format: "%g", level)) · \(model.priceFormat.string(price))") { onCreateAlert(price) }
                    }
                } label: {
                    Image(systemName: "bell.badge")
                        .frame(width: 32, height: 30)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Créer une alerte sur un niveau")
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

    private var palette: some View {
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
    }
}

/// Edit bar of the selected price alert: its level (it follows a drag), edit, delete.
struct AlertSelectionBar: View {
    let model: ChartModel
    let alert: PriceAlert

    var body: some View {
        let price = model.alertPreview?.id == alert.id ? model.alertPreview?.price ?? alert.price : alert.price
        HStack(spacing: 6) {
            Image(systemName: alert.isActive ? "bell.fill" : "bell.slash.fill")
                .foregroundStyle(alert.isActive ? ChartRenderer.alertColor : ChartRenderer.firedAlertColor)
                .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) {
                Text("Alerte \(model.priceFormat.string(price))")
                    .font(.footnote.weight(.semibold).monospacedDigit())
                if let triggeredAt = alert.triggeredAt {
                    Text("déclenchée \(AlertNotifier.when(triggeredAt))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.trailing, 4)

            Divider().frame(height: 20)

            if !alert.isActive {
                Button {
                    model.onRearmAlert(alert.id)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 32, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Réactiver l'alerte (la déplacer la réactive aussi)")
            }

            Button {
                model.onEditAlert(alert.id)
            } label: {
                Image(systemName: "pencil")
                    .frame(width: 32, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Modifier l'alerte : prix, note")

            Button(role: .destructive) {
                model.onRemoveAlert(alert.id)
                model.selectedAlertID = nil
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(Color.red)
                    .frame(width: 32, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Supprimer l'alerte (⌘⌫)")
        }
        .font(.system(size: 15))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .floatingBackground(in: Capsule())
    }
}

/// Bar of a selected line of a real Jupiter position: what it is, its price, and an alert at
/// that price (the line itself follows Jupiter and can't be moved).
struct PositionLineBar: View {
    let line: PositionLine
    let priceFormat: PriceFormat
    var onCreateAlert: ((Double) -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(line.color)
                .frame(width: 10, height: 10)
                .padding(.leading, 4)
            Text("\(line.title) \(priceFormat.string(line.price))")
                .font(.footnote.weight(.semibold).monospacedDigit())
                .padding(.trailing, 4)
            if let onCreateAlert {
                Divider().frame(height: 20)
                Button {
                    onCreateAlert(line.price)
                } label: {
                    Image(systemName: "bell.badge")
                        .frame(width: 32, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Créer une alerte à ce prix")
            }
        }
        .font(.system(size: 15))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .floatingBackground(in: Capsule())
    }
}

/// One button per trade level: the positions, then the liquidation and take profits.
struct TradeLevelButtons: View {
    let action: (TradeLevel) -> Void

    var body: some View {
        ForEach([TradeLevel.openLong, .openShort, .closedLong, .closedShort]) { button($0) }
        Divider()
        ForEach([TradeLevel.liquidation, .lastTakeProfit, .goalTakeProfit]) { button($0) }
    }

    private func button(_ level: TradeLevel) -> some View {
        Button { action(level) } label: { Label(level.menuTitle, systemImage: level.systemImage) }
    }
}

/// Role of a horizontal line: plain level, or a level of a trade.
private struct TradeLevelMenu: View {
    let model: ChartModel
    let drawing: Drawing

    var body: some View {
        Menu {
            Button { model.setTradeLevel(nil, of: drawing.id) } label: { Label("Niveau simple", systemImage: "minus") }
            Divider()
            TradeLevelButtons { model.setTradeLevel($0, of: drawing.id) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: drawing.tradeLevel?.systemImage ?? "tag")
                if let level = drawing.tradeLevel {
                    Text(level.title).font(.footnote.weight(.semibold))
                }
            }
            .foregroundStyle(drawing.tradeLevel.map { Color(hex: $0.colorHex) } ?? Color.primary)
            .padding(.horizontal, 4)
            .frame(minWidth: 32, minHeight: 30)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Type de niveau : position, liquidation, take profit")
    }
}

/// Deposit × leverage of the position an entry level marks.
private struct PositionSizeButton: View {
    let model: ChartModel
    let drawing: Drawing
    @State private var isEditing = false

    var body: some View {
        Button {
            isEditing = true
        } label: {
            Group {
                if let position = drawing.position, position.isValid {
                    Text("\(PositionSizeEditor.amount(position.collateral)) $ \(PlanText.leverage(position.leverage))")
                        .font(.footnote.weight(.semibold).monospacedDigit())
                } else {
                    Label("Taille", systemImage: "dollarsign.circle").font(.footnote.weight(.semibold))
                }
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Mise et levier de la position")
        .popover(isPresented: $isEditing) {
            PositionSizeEditor(model: model, drawingID: drawing.id, initial: drawing.position)
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// Deposit and leverage fields; the size and every gain on the chart follow as they are typed.
struct PositionSizeEditor: View {
    let model: ChartModel
    let drawingID: UUID
    @State private var collateral: String
    @State private var leverage: String

    init(model: ChartModel, drawingID: UUID, initial: PositionSize?) {
        self.model = model
        self.drawingID = drawingID
        _collateral = State(initialValue: initial.map { Self.amount($0.collateral) } ?? "")
        _leverage = State(initialValue: initial.map { Self.amount($0.leverage) } ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Position").font(.headline)
            field("Mise", text: $collateral, prompt: "100", unit: "$")
            field("Levier", text: $leverage, prompt: "10", unit: "x")
            if let position {
                Text("Taille : \(PlanText.dollars(position.size))")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            }
            Text("Le TP visé affiche le gain à son prix, frais d'ouverture et de fermeture Jupiter compris (pas l'emprunt horaire).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 270)
        .onChange(of: collateral) { apply() }
        .onChange(of: leverage) { apply() }
    }

    private func field(_ title: String, text: Binding<String>, prompt: String, unit: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(prompt, text: text)
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder)
                .frame(width: 100)
                #if os(iOS)
                .keyboardType(.decimalPad)
                #endif
            Text(unit).foregroundStyle(.secondary).frame(width: 14, alignment: .leading)
        }
    }

    private var position: PositionSize? {
        guard let collateral = Self.number(collateral), let leverage = Self.number(leverage) else { return nil }
        let size = PositionSize(collateral: collateral, leverage: leverage)
        return size.isValid ? size : nil
    }

    /// Both fields valid: the new size; both empty: no size; otherwise still typing.
    private func apply() {
        if let position {
            model.updateDrawing(drawingID) { $0.position = position }
        } else if collateral.isEmpty, leverage.isEmpty {
            model.updateDrawing(drawingID) { $0.position = nil }
        }
    }

    /// "100", "2.5", "x10" or "1 000,50" as typed.
    static func number(_ text: String) -> Double? {
        let cleaned = text.lowercased()
            .replacingOccurrences(of: "x", with: "")
            .replacingOccurrences(of: ",", with: ".")
            .filter { !$0.isWhitespace }
        return Double(cleaned)
    }

    /// "100", "2.5", "1000".
    static func amount(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%g", value)
    }
}

extension TradeLevel {
    var menuTitle: String {
        switch self {
        case .lastTakeProfit: "Dernier take profit"
        case .goalTakeProfit: "Take profit visé"
        default: title
        }
    }

    var systemImage: String {
        switch self {
        case .openLong: "arrow.up.forward.circle"
        case .openShort: "arrow.down.forward.circle"
        case .closedLong, .closedShort: "checkmark.circle"
        case .liquidation: "xmark.octagon"
        case .lastTakeProfit: "flag.checkered"
        case .goalTakeProfit: "target"
        }
    }
}
