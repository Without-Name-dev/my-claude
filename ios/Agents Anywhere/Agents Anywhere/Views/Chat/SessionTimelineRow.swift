import SwiftUI
import UIKit

struct SessionTimelineRow: View, Equatable {
    let row: ChatTimelineRowModel
    let chat: SessionChatModel
    let onAttachment: (V2AttachmentContent) -> Void
    var cwd: String?
    let disclosures: TimelineDisclosureState
    let onFile: (String) -> Void
    /// Snapshot of the row's content at view construction time. The row model
    /// is a mutable reference, so comparing `row === row` alone cannot detect a
    /// content change when a parent rebuild supplies a new view value.
    private let contentRevision: Int
    @ScaledMetric(relativeTo: .body) private var lineHeight: CGFloat = 22
    @State private var confirmsDeliveryIssue = false

    init(row: ChatTimelineRowModel, chat: SessionChatModel, onAttachment: @escaping (V2AttachmentContent) -> Void,
         cwd: String? = nil, disclosures: TimelineDisclosureState, onFile: @escaping (String) -> Void) {
        self.row = row; self.chat = chat; self.onAttachment = onAttachment
        self.cwd = cwd; self.disclosures = disclosures; self.onFile = onFile
        contentRevision = row.contentRevision
    }

    /// Observation still re-evaluates this row when its own model changes; the
    /// comparison only stops sibling invalidations from reaching every row.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row === rhs.row && lhs.contentRevision == rhs.contentRevision
            && lhs.chat === rhs.chat && lhs.cwd == rhs.cwd && lhs.disclosures === rhs.disclosures
    }

    var body: some View {
        Group {
            switch row.value.content {
            case let .message(message):
                let files = chat.session.attachmentPreviews.resolve(message.attachments, clientID: row.value.source["clientMessageId"]?.stringValue)
                if row.value.role == .user {
                    // A server-recorded failed/cancelled user message used to
                    // show a dead label with no way to recover it. Route the
                    // same state through the delivery-issue affordance the
                    // optimistic bubble already uses.
                    let hasIssue = row.value.status == .failed || row.value.status == .cancelled
                    UserMessageBubble(text: row.text, attachments: files, onAttachment: onAttachment,
                        loadThumbnail: chat.thumbnail, dispatchStatus: row.value.status,
                        onDeliveryIssue: hasIssue ? { confirmsDeliveryIssue = true } : nil)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        markdown
                        if !files.isEmpty {
                            ChatMessageAttachments(files: files, onOpen: onAttachment, loadThumbnail: chat.thumbnail, alignment: .leading)
                        }
                        // Waiting feedback lives in the fixed header slot. An
                        // extra placeholder row would disappear on the first token.
                        if !row.value.isStreamingText {
                            if row.value.status == .interrupted || row.value.status == .cancelled {
                                Text(String(localized: "已停止生成")).font(.caption2).foregroundStyle(.secondary)
                            }
                            if row.value.status == .failed { Text(String(localized: "生成未完成")).font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                }
            default:
                SessionTimelineEventView(row: row, cwd: cwd, disclosures: disclosures, onFile: onFile)

            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog(String(localized: "这条消息发送失败"),
            isPresented: $confirmsDeliveryIssue, titleVisibility: .visible) {
            if !row.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(String(localized: "重试发送")) { retryFailedMessage() }
                Button(String(localized: "复制文字")) { CopyAction.copy(row.text) }
            }
            Button(String(localized: "返回编辑")) { editFailedMessage() }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: {
            Text(String(localized: "可以重试发送、把内容放回输入框编辑，或复制这条消息。"))
        }
        // Long presses belong to the text selection interaction inside the row.
        // A row-wide context menu would intercept them and highlight the item.
    }

    /// Explicit retry for a message the server recorded as failed/cancelled.
    /// This is never automatic: the write may already have been seen.
    private func retryFailedMessage() {
        let text = row.text
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task { await chat.send(text) }
    }

    /// Puts the failed text back into the composer without overwriting a draft.
    private func editFailedMessage() {
        guard chat.session.composer.text.isEmpty, chat.session.composer.attachments.isEmpty else {
            chat.error = String(localized: "输入框里已有内容。请先发送或清空，再把这条消息放回输入框。")
            return
        }
        chat.session.draft = row.text
        chat.session.composer.isFocused = true
        chat.repository.draftDidChange(sessionID: chat.session.id)
    }

    private var markdown: some View {
        ChatMarkdownView(text: row.text, isStreaming: row.value.isStreamingText, resolvesFileReferences: true,
                         layoutGeneration: row.layoutGeneration)
            .frame(minHeight: row.value.isStreamingText ? lineHeight : nil, alignment: .topLeading)
    }
}

struct UserMessageBubble: View {
    let text: String
    var attachments: [ChatMessageAttachment] = []
    var onAttachment: (V2AttachmentContent) -> Void = { _ in }
    var loadThumbnail: (V2AttachmentContent) async throws -> Data? = { _ in nil }
    var isPending = false
    var pendingLabel: String?
    var dispatchStatus: V2TimelineItemStatus?
    var onDeliveryIssue: (() -> Void)?
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 8) {
                if !attachments.isEmpty {
                    ChatMessageAttachments(files: attachments, onOpen: onAttachment, loadThumbnail: loadThumbnail)
                }
                if !text.isEmpty {
                    ChatSelectableText(text: text).font(AppTypography.bodyText)
                        .padding(.horizontal, 17).padding(.vertical, 12)
                        // Bubble fill comes from the surface scale, not a raw white value.
                        .background(AppTheme.surface2(colorScheme),
                                    in: .rect(cornerRadius: AppRadius.md, style: .continuous))
                }
                if let pendingLabel {
                    Text(pendingLabel).font(.caption2).foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
                // State sits below the bubble instead of inside a fixed 44 pt
                // gutter, which clipped at accessibility text sizes.
                deliveryState
            }
            .overlay(alignment: .bottomLeading) {
                if isPending {
                    ProgressView().progressViewStyle(.circular).controlSize(.small)
                        .frame(width: 18, height: 44).offset(x: -26).accessibilityLabel(String(localized: "正在发送消息"))
                }
            }
        }
    }

    @ViewBuilder private var deliveryState: some View {
        if dispatchStatus == .pending || dispatchStatus == .running {
            Text(dispatchStatus == .pending ? String(localized: "排队中") : String(localized: "处理中"))
                .font(.caption2).foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel(dispatchStatus == .pending ? String(localized: "消息等待处理") : String(localized: "消息正在处理"))
        } else if dispatchStatus == .failed || dispatchStatus == .cancelled {
            if let onDeliveryIssue {
                Button(action: onDeliveryIssue) {
                    HStack(spacing: 4) {
                        AppSymbol(systemName: "exclamationmark.circle", size: 12)
                        Text(dispatchStatus == .failed ? String(localized: "发送失败") : String(localized: "已取消"))
                            .font(.caption2)
                    }
                    .foregroundStyle(AppTheme.danger(colorScheme))
                    .multilineTextAlignment(.trailing)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "查看发送问题"))
                .accessibilityHint(String(localized: "可以重试、返回编辑或复制"))
            } else {
                Text(dispatchStatus == .failed ? String(localized: "发送失败") : String(localized: "已取消"))
                    .font(.caption2).foregroundStyle(AppTheme.danger(colorScheme))
                    .multilineTextAlignment(.trailing)
            }
        } else if let onDeliveryIssue {
            Button(action: onDeliveryIssue) {
                HStack(spacing: 4) {
                    AppSymbol(systemName: "exclamationmark.circle", size: 12)
                    Text(String(localized: "查看发送问题")).font(.caption2)
                }
                .foregroundStyle(AppTheme.danger(colorScheme))
            }
            .buttonStyle(.plain)
        }
    }
}

struct PendingMessageRow: View {
    let pending: V2PendingMessage
    let chat: SessionChatModel
    let onAttachment: (V2AttachmentContent) -> Void
    let onDismiss: () -> Void
    let onCancelSend: () -> Void
    @State private var confirmsDismiss = false

    /// The staged bubble exists before the first byte leaves; that phase gets
    /// its own progress row with an explicit way out.
    private var uploadInProgress: Bool {
        pending.delivery == .sending && pending.attachments.contains { $0.uploaded == nil }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            UserMessageBubble(text: pending.content,
                attachments: chat.session.attachmentPreviews.resolve(pending.attachments.map(\.content), clientID: pending.id),
                onAttachment: onAttachment, loadThumbnail: chat.thumbnail,
                isPending: pending.delivery == .sending && !uploadInProgress,
                pendingLabel: uploadInProgress ? nil : pendingLabel,
                dispatchStatus: pending.delivery == .accepted ? .pending : nil,
                onDeliveryIssue: deliveryIssue == nil ? nil : { confirmsDismiss = true })
            if uploadInProgress, let pendingLabel {
                HStack(spacing: 8) {
                    // The upload API exposes no byte callback, so the bar stays
                    // indeterminate; the attachment count is in the label.
                    ProgressView().progressViewStyle(.linear)
                        .frame(width: 64)
                    Text(pendingLabel).font(.caption2).foregroundStyle(.secondary)
                    Button(String(localized: "取消发送"), action: onCancelSend)
                        .font(.caption2.weight(.semibold))
                        .buttonStyle(.borderless)
                        .accessibilityLabel(String(localized: "取消发送"))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .confirmationDialog(deliveryIssue ?? "", isPresented: $confirmsDismiss, titleVisibility: .visible) {
            Button(String(localized: "返回编辑")) {
                if chat.session.isLocalCreation { chat.onEditCreation?(pending) }
                // The person may have cleared or changed an automatically
                // restored draft since the failure. Check what is there now,
                // rather than relying on a historical restoration flag.
                else if pendingMatchesDraft { chat.session.composer.isFocused = true }
                else if !chat.session.restoreDraft(from: pending) {
                    // Refused because the composer already holds a draft;
                    // saying so beats a dialog that closes and does nothing.
                    chat.error = String(localized: "输入框里已有内容。请先发送或清空，再返回这条记录。")
                }
            }
            Button(String(localized: "移除此发送记录")) {
                if chat.session.isLocalCreation { chat.onDiscardCreation?() } else { onDismiss() }
            }
            Button(String(localized: "取消"), role: .cancel) {}
        }
    }
    private var pendingLabel: String? {
        guard pending.delivery == .sending else { return nil }
        let total = pending.attachments.count
        let completed = pending.attachments.filter { $0.uploaded != nil }.count
        if total > 0 && completed < total {
            return String(localized: "正在上传附件 \(completed + 1)/\(total)")
        }
        return String(localized: "正在发送…")
    }
    private var pendingMatchesDraft: Bool {
        chat.session.composer.text == pending.content
            && chat.session.composer.attachments.map(\.id) == pending.attachments.map(\.id)
    }
    private var deliveryIssue: String? {
        switch pending.delivery {
        case .uncertain:
            // The draft is only restored when the composer was empty; the old
            // fixed copy claimed it was kept even when it was not, then the
            // 返回编辑 action refused with "the input already has content".
            if pendingMatchesDraft {
                String(localized: "发送结果尚未确认，草稿已保留。请先检查会话是否已收到消息；移除记录后再次发送可能产生重复消息。")
            } else if chat.session.composer.text.isEmpty && chat.session.composer.attachments.isEmpty {
                String(localized: "发送结果尚未确认。可选择“返回编辑”取回内容；再次发送前请先检查会话，避免重复。")
            } else {
                String(localized: "发送结果尚未确认。这条内容没有恢复到输入框（输入框已有内容）；清空输入框后可用“返回编辑”取回。")
            }
        case let .rejected(error): error.message
        default: nil
        }
    }
}

extension JSONValue {
    var readableText: String {
        if case let .string(value) = self { return value }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}
