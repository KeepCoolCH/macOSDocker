import SwiftUI
import AppKit

extension View {
    func dashboardCard(selected: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        return background(selected ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay {
                shape.strokeBorder(selected ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08))
                    .allowsHitTesting(false)
            }
    }

    func inventoryCard<Menu: View>(selected: Bool, select: @escaping (EventModifiers) -> Void, @ViewBuilder menu: () -> Menu) -> some View {
        let commandShift = TapGesture().modifiers([.command, .shift]).onEnded { select([.command, .shift]) }
        let command = TapGesture().modifiers(.command).onEnded { select(.command) }
        let shift = TapGesture().modifiers(.shift).onEnded { select(.shift) }
        let plain = TapGesture().onEnded { select([]) }
        return padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dashboardCard(selected: selected)
            .contentShape(Rectangle())
            .gesture(commandShift.exclusively(before: command).exclusively(before: shift).exclusively(before: plain))
            .contextMenu(menuItems: menu)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction(named: Text(String(localized: "Auswählen"))) { select([]) }
    }

}

struct DashboardStatus: View {
    let title: String
    let color: Color
    var working = false

    var body: some View {
        HStack(spacing: 5) {
            if working {
                ProgressView().controlSize(.mini).accessibilityHidden(true)
            } else {
                Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            }
            Text(title)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}


struct DashboardIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 30, height: 30)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
    }
}

struct DashboardHoverButtonStyle<Base: PrimitiveButtonStyle>: PrimitiveButtonStyle {
    let base: Base

    func makeBody(configuration: Configuration) -> some View {
        DashboardButtonHover(configuration: configuration, base: base)
    }
}

private struct DashboardButtonHover<Base: PrimitiveButtonStyle>: View {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    let configuration: PrimitiveButtonStyleConfiguration
    let base: Base

    var body: some View {
        let highlighted = enabled && hovering
        Button(configuration).buttonStyle(base)
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor.opacity(highlighted ? 0.10 : 0))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .scaleEffect(highlighted && !reduceMotion ? 1.025 : 1)
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: highlighted)
    }
}


struct ActionButtons<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder let content: () -> Content

    var body: some View {
        ActionButtonLayout(spacing: spacing) { content() }
    }
}

private struct ActionButtonLayout: Layout {
    let spacing: CGFloat

    private struct Row {
        var items: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(for: proposal.width, subviews: subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0,
                      height: rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var index = 0
        var y = bounds.minY
        for row in rows(for: proposal.width, subviews: subviews) {
            var x = bounds.minX
            for size in row.items {
                subviews[index].place(at: CGPoint(x: x, y: y + row.height / 2),
                                      anchor: .leading, proposal: ProposedViewSize(size))
                x += size.width + spacing
                index += 1
            }
            y += row.height + spacing
        }
    }

    private func rows(for availableWidth: CGFloat?, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        let limit = max(0, availableWidth ?? .infinity)
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let size = ideal.width > limit ? subview.sizeThatFits(.init(width: limit, height: nil)) : ideal
            if !row.items.isEmpty && row.width + spacing + size.width > limit {
                rows.append(row)
                row = Row()
            }
            if !row.items.isEmpty { row.width += spacing }
            row.items.append(size)
            row.width += size.width
            row.height = max(row.height, size.height)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}

struct DashboardTrashIcon: View {
    var body: some View {
        Image(systemName: "trash").foregroundStyle(.red)
    }
}


struct CompactInventoryRow<Information: View, Actions: View>: View {
    @ViewBuilder let information: () -> Information
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 12) {
            information()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions().fixedSize(horizontal: true, vertical: false)
        }
    }
}

struct ContainerCardLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let idealWidth = subviews[2].sizeThatFits(.unspecified).width + 12 + subviews[1].sizeThatFits(.unspecified).width
        let width = proposal.width ?? idealWidth
        let columns = columns(for: width, subviews: subviews)
        let information = subviews[0].sizeThatFits(columns.leading)
        let status = subviews[1].sizeThatFits(columns.trailing)
        let actions = subviews[2].sizeThatFits(columns.leading)
        return CGSize(width: width, height: max(information.height + 4 + actions.height, status.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columns = columns(for: bounds.width, subviews: subviews)
        let information = subviews[0].sizeThatFits(columns.leading)
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: columns.leading)
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing, proposal: columns.trailing)
        subviews[2].place(at: CGPoint(x: bounds.minX, y: bounds.minY + information.height + 4),
                          anchor: .topLeading, proposal: columns.leading)
    }

    private func columns(for width: CGFloat, subviews: Subviews) -> (leading: ProposedViewSize, trailing: ProposedViewSize) {
        let available = max(0, width - 12)
        let actionWidth = subviews[2].sizeThatFits(.unspecified).width
        let statusMinimum = min(subviews[1].sizeThatFits(.zero).width, available / 2)
        let leading = min(actionWidth, available - statusMinimum)
        return (.init(width: leading, height: nil), .init(width: available - leading, height: nil))
    }
}
