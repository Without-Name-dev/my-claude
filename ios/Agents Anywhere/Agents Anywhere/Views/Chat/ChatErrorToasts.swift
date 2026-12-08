import SwiftUI
import UIKit

/// Non-inline errors float below the header as one compact status line instead
/// of a paging card. Connection problems stay pinned to the top; a failed send
/// is shown next to the composer (see `ChatInlineSendFailure`). The full text
/// opens on tap, and several issues collapse into a count.
struct ChatErrorToasts: View {
    let store: ChatToastStore
    let isRetrying: Bool
    let onRetry: (String) async -> Void
    /// Supplied by the session page. A toast that says the conversation is not
    /// live offers this instead of a pointless retry.
    var onOpenOnComputer: ((String) async -> Void)? = nil
    var isOpeningOnComputer = false
    /// Sources rendered elsewhere (the failed send sits above the composer).
    var excludingSources: Set<String> = []
    @State private var showsDetails = false
    /// IDs already on screen. Dismissing a toast must not vibrate, so only a
    /// genuinely new issue advances the feedback tick.
    @State private var announcedToastIDs: Set<String> = []
    @State private var hapticTick = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var items: [ChatToast] { store.items.filter { !excludingSources.contains($0.id) } }

    var body: some View {
        Group {
            if let first = items.first {
                HStack(spacing: 8) {
                    AppSymbol(systemName: "exclamationmark.circle.fill", size: 15)
                        .foregroundStyle(AppTheme.warning(colorScheme))
                    Text(first.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if items.count > 1 {
                        Text(items.count, format: .number)
                            .font(.caption2.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.secondary.opacity(0.14), in: .capsule)
                            .accessibilityLabel(Text(items.count, format: .number))
                    }
                    if first.canRetry {
                        Button { Task { await onRetry(first.id) } } label: {
                            AppSymbol(systemName: "arrow.clockwise", size: 13)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isRetrying)
                        .accessibilityLabel(isRetrying ? String(localized: "正在刷新…") : String(localized: "刷新状态"))
                    }
                    Button { showsDetails = true } label: {
                        AppSymbol(systemName: "chevron.down", size: 12)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "查看详细信息"))
                }
                .padding(.leading, 14)
                .padding(.trailing, 2)
                .frame(minHeight: 44)
                .contentShape(Capsule())
                .onTapGesture { showsDetails = true }
                .background(AppTheme.noticeMaterial, in: .capsule)
                .overlay { Capsule().strokeBorder(AppTheme.noticeBorder(colorScheme), lineWidth: 1) }
                .contextMenu {
                    Button {
                        UIPasteboard.general.string = "\(first.title)\n\(first.message)"
                    } label: {
                        Label(String(localized: "Copy error details"), systemImage: "doc.on.doc")
                    }
                }
                .padding(.horizontal, ChatControlMetrics.collapsedHorizontalInset)
                .frame(maxWidth: ChatControlMetrics.maximumContentWidth)
                .transition(.move(edge: .top).combined(with: .opacity))
                .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: items.map(\.id))
                .onChange(of: items.map(\.id)) { _, ids in
                    let added = Set(ids).subtracting(announcedToastIDs)
                    announcedToastIDs = Set(ids)
                    if !added.isEmpty { hapticTick += 1 }
                }
                .sensoryFeedback(.impact(weight: .light), trigger: hapticTick)
                .accessibilityHint(String(localized: "轻点展开详细信息"))
            }
        }
        // Keep the sheet outside the count-driven branch: dismissing the last
        // toast must also reset the presentation, or the next toast reopens it.
        // The sheet is fed the unfiltered store so the pre-composer `send`
        // failure keeps its full text there too.
        .onChange(of: store.items.isEmpty) { _, isEmpty in
            if isEmpty { showsDetails = false }
        }
        // The strip disappears when its last item is dismissed, which can
        // swallow the per-row onChange; clear the baseline so a later failure
        // with the same source id still announces itself.
        .onChange(of: items.isEmpty) { _, isEmpty in
            if isEmpty { announcedToastIDs.removeAll() }
        }
        .sheet(isPresented: $showsDetails) {
            ChatErrorDetailsSheet(store: store, items: store.items, isRetrying: isRetrying,
                onRetry: onRetry, onOpenOnComputer: onOpenOnComputer,
                isOpeningOnComputer: isOpeningOnComputer)
        }
    }
}

/// Narrows the toast store observation to this strip: the session page must not
/// re-evaluate the transcript every time a toast changes.
struct ChatInlineSendFailureHost: View {
    let store: ChatToastStore
    let isRetrying: Bool
    let onRetry: () async -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sendID: String? { store.items.first(where: { $0.id == "send" })?.id }

    var body: some View {
        Group {
            if let toast = store.items.first(where: { $0.id == "send" }) {
                ChatInlineSendFailure(toast: toast, isRetrying: isRetrying,
                    onRetry: onRetry, onDismiss: { store.dismiss(toast.id) })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: sendID)
    }
}

/// A failed send belongs next to the message it belongs to, not in the header.
/// It renders directly above the composer, so it sits against the last bubble.
struct ChatInlineSendFailure: View {
    let toast: ChatToast
    let isRetrying: Bool
    let onRetry: () async -> Void
    let onDismiss: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false

    var body: some View {
        HStack(spacing: 8) {
            AppSymbol(systemName: "exclamationmark.circle.fill", size: 14)
                .foregroundStyle(AppTheme.warning(colorScheme))
            Text(String(localized: "发送失败")).font(.footnote.weight(.medium))
            Text(toast.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(isExpanded ? nil : 1)
                .truncationMode(.tail)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) {
                        isExpanded.toggle()
                    }
                }
                .accessibilityHint(String(localized: "轻点展开详细信息"))
            Spacer(minLength: 4)
            if toast.canRetry {
                Button { Task { await onRetry() } } label: {
                    Text(String(localized: "重试")).font(.footnote.weight(.medium))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isRetrying)
                .accessibilityLabel(String(localized: "重试"))
            }
            Button(action: onDismiss) {
                AppSymbol(systemName: "xmark", size: 11)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "关闭此提示"))
        }
        .padding(.leading, 14)
        .padding(.trailing, 2)
        .frame(minHeight: 44)
        .background(AppTheme.noticeSurface(colorScheme),
                    in: .rect(cornerRadius: AppRadius.lg, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous)
                .strokeBorder(AppTheme.noticeBorder(colorScheme), lineWidth: 1)
        }
        .padding(.horizontal, ChatControlMetrics.collapsedHorizontalInset)
        .padding(.bottom, 6)
        .frame(maxWidth: ChatControlMetrics.maximumContentWidth)
        .accessibilityElement(children: .contain)
        .contextMenu {
            Button {
                UIPasteboard.general.string = toast.message
            } label: {
                Label(String(localized: "Copy error details"), systemImage: "doc.on.doc")
            }
        }
        .onChange(of: toast.message) { _, _ in isExpanded = false }
        .sensoryFeedback(.warning, trigger: toast.id)
    }
}

/// Full error text, one issue per row. Each keeps its own retry/open/dismiss;
/// nothing is paged, so several simultaneous failures can be read at once.
private struct ChatErrorDetailsSheet: View {
    let store: ChatToastStore
    let items: [ChatToast]
    let isRetrying: Bool
    let onRetry: (String) async -> Void
    var onOpenOnComputer: ((String) async -> Void)?
    var isOpeningOnComputer = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        NavigationStack {
            List {
                ForEach(items) { item in
                    Section {
                        Text(item.message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        if item.offersOpenOnComputer, let onOpenOnComputer {
                            Button(isOpeningOnComputer ? String(localized: "正在打开…") : String(localized: "在电脑上打开")) {
                                Task { await onOpenOnComputer(item.id) }
                            }
                            .disabled(isOpeningOnComputer)
                        } else if item.canRetry {
                            Button(isRetrying ? String(localized: "正在刷新…") : String(localized: "刷新状态")) {
                                Task { await onRetry(item.id) }
                            }
                            .disabled(isRetrying)
                        }
                        Button(role: .destructive) { store.dismiss(item.id) } label: {
                            Text(String(localized: "关闭此提示"))
                        }
                    } header: {
                        Text(item.title)
                    }
                    .listRowBackground(AppTheme.noticeSurface(colorScheme))
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppTheme.surface0(colorScheme))
            .navigationTitle(String(localized: "问题详情"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "关闭")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
