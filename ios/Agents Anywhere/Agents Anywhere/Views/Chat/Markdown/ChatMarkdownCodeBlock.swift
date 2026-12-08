import SwiftUI
import Textual
import UIKit

/// The header is a real control outside the selectable, horizontally scrolling
/// code area. Textual supplies syntax highlighting, not the button interaction.
struct ChatMarkdownCodeBlock<Code: View>: View {
    let code: String
    let language: String?
    @ViewBuilder let highlightedCode: () -> Code
    @Environment(\.colorScheme) private var colorScheme
    @State private var copyCount = 0
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(verbatim: language ?? "text").font(.caption.weight(.medium)).lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    copyCount += 1
                } label: {
                    ZStack {
                        copyLabel(copied: false).hidden()
                        copyLabel(copied: true).hidden()
                        copyLabel(copied: copied)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("markdown.copyCode")
                .sensoryFeedback(.success, trigger: copyCount)
                .task(id: copyCount) {
                    guard copyCount > 0 else { return }
                    do { try await Task.sleep(for: .seconds(2)); copied = false } catch {}
                }
            }
            .foregroundStyle(.secondary).padding(.horizontal, 14)
            .background(.primary.opacity(0.04))
            // The header copy button is an embedded control: keep the message's
            // selection overlay away from it.
            .textual.textSelectionExcluded()
            Divider().opacity(0.5)
            ScrollView(.horizontal) {
                highlightedCode()
                    .textual.textSelectionScope()
                    // Keep the code's text layouts out of the message-wide
                    // selection collection; this region selects locally.
                    .transformPreference(Text.LayoutKey.self) { $0 = [] }
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(12)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .fixedSize(horizontal: false, vertical: true)
            // Lets this horizontal scroll region keep receiving pans while
            // the enclosing message body has selection enabled.
            .textual.textSelectionExcluded()
        }
        .background(AppTheme.surface2(colorScheme))
        .clipShape(.rect(cornerRadius: AppRadius.sm))
        .overlay(RoundedRectangle(cornerRadius: AppRadius.sm).stroke(AppTheme.border(colorScheme), lineWidth: 0.5).allowsHitTesting(false))
    }

    private func copyLabel(copied: Bool) -> some View {
        Label(copied ? String(localized: "已复制") : String(localized: "复制代码"),
            appSymbol: copied ? "checkmark" : "document.on.document")
            .font(.caption)
    }
}
