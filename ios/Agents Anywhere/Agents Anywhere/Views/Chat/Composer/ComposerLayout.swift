import SwiftUI

/// Repositions the same three subviews, preserving the editor and its IME state.
struct ComposerLayout: Layout {
    let expanded: Bool
    let maximumEditorHeight: CGFloat
    let controls: ChatControlMetrics

    /// One action row is only safe while the editor keeps a usable width.
    /// Callers use this to fold secondary actions into a menu first, so the
    /// fixed slots here never collide and Send always keeps its right edge.
    static func fitsSingleActionRow(width: CGFloat, controls: ChatControlMetrics, extraActions: Int) -> Bool {
        guard width > 0 else { return true }
        // 296 pt (a 336 pt window minus insets) with four action buttons used
        // to leave under 110 pt for text and read as an overlap; folding there
        // keeps about two lines of input visible.
        let minimumEditor = max(120, controls.touchTarget * 2)
        let required = controls.collapsedInset * 2
            + controls.touchTarget * CGFloat(2 + extraActions)
            + controls.collapsedTextGap * 2 + minimumEditor
        return width >= required
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = max(1, proposal.width ?? 350)
        let textHeight = editorHeight(width: width, subviews: subviews)
        let expandedHeight = controls.textInset + textHeight + controls.textToActions
            + controls.touchTarget + controls.expandedBottomInset
        return CGSize(width: width, height: expanded ? expandedHeight : controls.diameter)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let button = controls.touchTarget
        let inset = expanded ? controls.expandedBottomInset : controls.collapsedInset
        let buttonY = expanded ? bounds.maxY - inset - button : bounds.midY - button / 2
        // A narrow row must never push Send outside the card: the leading
        // control and Send are placed first, and Send keeps the right edge.
        subviews[0].place(at: CGPoint(x: bounds.minX + inset, y: buttonY), proposal: .init(width: button, height: button))
        let sendX = max(bounds.minX + inset + button, bounds.maxX - inset - button)
        subviews[2].place(at: CGPoint(x: sendX, y: buttonY), proposal: .init(width: button, height: button))
        // Optional controls occupy stable slots immediately before send.
        if subviews.count > 3 {
            for index in 3..<subviews.count {
                let slot = CGFloat(index - 1)
                let slotX = max(bounds.minX + inset + button, bounds.maxX - inset - button * slot)
                subviews[index].place(at: CGPoint(x: slotX, y: buttonY),
                    proposal: .init(width: button, height: button))
            }
        }
        let textHeight = editorHeight(width: bounds.width, subviews: subviews)
        let textX = expanded ? controls.textInset : inset + button + controls.collapsedTextGap
        subviews[1].place(
            at: CGPoint(x: bounds.minX + textX, y: expanded ? bounds.minY + controls.textInset : bounds.midY - textHeight / 2),
            proposal: .init(width: editorWidth(in: bounds.width, subviews: subviews), height: textHeight)
        )
    }

    private func editorWidth(in width: CGFloat, subviews: Subviews) -> CGFloat {
        let extra = CGFloat(max(0, subviews.count - 3)) * controls.touchTarget
        return max(1, expanded ? width - controls.textInset * 2
            : width - (controls.touchTarget + controls.collapsedInset + controls.collapsedTextGap) * 2 - extra)
    }

    private func editorHeight(width: CGFloat, subviews: Subviews) -> CGFloat {
        min(maximumEditorHeight, subviews[1].sizeThatFits(.init(width: editorWidth(in: width, subviews: subviews), height: nil)).height)
    }
}
