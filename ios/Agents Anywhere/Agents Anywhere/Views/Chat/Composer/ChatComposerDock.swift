import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import ImageIO

/// A one-tap remedy shown beside the composer when sending is unavailable
/// (offline, archived, blocked by a pending confirmation).
struct ComposerUnavailableAction {
    let title: String
    let perform: () -> Void
}

/// Both New Session and existing sessions use the same persistent editor and
/// picker hosts. Only the commit action and capability facts differ.
struct ChatComposerDock: View {
    @Bindable var draft: ComposerDraft
    let settings: ConversationSettings
    let maximumEditorHeight: CGFloat
    let controls: ChatControlMetrics
    var canSend = true
    var canAttach = true
    var canSelectModel = true
    var canSelectPermission = true
    var isStreaming = false
    var canStop = true
    var isBusy = false
    var sendUnavailableReason: String?
    /// Shown as a compact button when the reason has a concrete remedy.
    var unavailableAction: ComposerUnavailableAction?
    var placeholder = String(localized: "询问 Agents")
    var isLoadingSettings = false
    var settingsError: String?
    var sessionChat: SessionChatModel?
    let onSend: (String) async -> Void
    var onStop: () async -> Void = {}
    var onLoadSettings: () async -> Void = {}
    var onApplySettings: () async -> Bool = { true }
    var applyError: () -> String? = { nil }
    var onDraftChange: () -> Void = {}

    @State private var editor = ComposerEditorController()
    @State private var showsOptions = false
    @State private var pendingPicker: AttachmentPicker?
    @State private var picker: AttachmentPicker?
    @State private var photos: [PhotosPickerItem] = []
    /// The batch behind the current error, so "retry import" can replay it.
    @State private var retryPhotos: [PhotosPickerItem] = []
    @State private var retryFiles: [URL] = []
    @State private var isPreparingSend = false
    @State private var showsCommandMenu = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum AttachmentPicker { case photos, files }

    /// Approximate panel visibility for the container's insertion animation:
    /// the panel opens on a leading slash or the ⌘ button.
    private var commandPanelRough: Bool {
        showsCommandMenu || draft.text.hasPrefix("/")
    }

    var body: some View {
        VStack(spacing: 0) {
            if let sessionChat {
                CommandSuggestionPanel(chat: sessionChat, draft: draft, forced: $showsCommandMenu)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let unavailableAction, draft.hasSendableContent, !canSend, !isBusy, !draft.isImporting {
                HStack {
                    Spacer(minLength: 0)
                    Button(unavailableAction.title, action: unavailableAction.perform)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderless)
                }
                .padding(.horizontal, ChatControlMetrics.collapsedHorizontalInset)
                .padding(.bottom, 2)
            }
            ChatComposer(draft: draft, editor: editor, isStreaming: isStreaming,
                canSend: canSend && !draft.isImporting, canStop: canStop, isBusy: isBusy || isPreparingSend,
                isImporting: draft.isImporting,
                sendUnavailableReason: sendUnavailableReason,
                placeholder: placeholder,
                maximumEditorHeight: maximumEditorHeight, controls: controls,
                onSend: send, onStop: { Task { await onStop() } },
                onOptions: { showsOptions = true },
                showsCommands: sessionChat?.offersCommands == true, commandsActive: showsCommandMenu,
                onCommands: { showsCommandMenu.toggle() },
                onDraftChange: onDraftChange)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: commandPanelRough)
        .onChange(of: sessionChat?.optionsRequest) { _, _ in showsOptions = true }
        .frame(maxWidth: ChatControlMetrics.maximumContentWidth)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                Color.clear.photosPicker(isPresented: pickerBinding(.photos), selection: $photos,
                    maxSelectionCount: max(1, 5 - draft.attachments.count), matching: .images)
                Color.clear.fileImporter(isPresented: pickerBinding(.files), allowedContentTypes: [.item],
                    allowsMultipleSelection: true, onCompletion: importFiles)
            }
        }
        .sheet(isPresented: $showsOptions, onDismiss: presentPicker) {
            ComposerOptionsSheet(settings: settings,
                onPhotos: { queue(.photos) }, onFiles: { queue(.files) },
                canAttach: canAttach && draft.attachments.count < 5 && !draft.isImporting,
                attachDisabledReason: draft.attachments.count >= 5
                    ? String(localized: "每条消息最多添加 5 个附件。")
                    : (draft.isImporting ? String(localized: "附件正在导入，请稍候。") : nil),
                canSelectModel: canSelectModel, canSelectPermission: canSelectPermission,
                isLoading: isLoadingSettings, loadingError: settingsError,
                onReload: onLoadSettings, onApply: onApplySettings, applyError: applyError, sessionChat: sessionChat)
                .task(id: "\(canSelectModel):\(canSelectPermission)") { await onLoadSettings() }
        }
        .onChange(of: photos) { _, items in importPhotos(items) }
        .onChange(of: draft.isImporting) { _, importing in
            // A cancel (from the tray) or a timeout drops the batch, but the
            // PhotosPicker keeps its selection. Without resetting it the same
            // photo could not be picked again — onChange never fires.
            if !importing { photos = [] }
        }
        .onDisappear {
            editor.finishEditing()
            draft.isFocused = false
        }
        .alert(String(localized: "无法添加附件"), isPresented: Binding(
            get: { draft.attachmentError != nil },
            set: { if !$0 { draft.attachmentError = nil } }
        )) {
            if canRetryImport {
                Button(String(localized: "重试导入")) { draft.attachmentError = nil; retryImport() }
            }
            Button(String(localized: "好"), role: .cancel) { draft.attachmentError = nil }
        } message: {
            Text("\(draft.attachmentError ?? "")\n\n\(String(localized: "已添加的附件会保留。"))")
        }
    }

    private func send() {
        // Sending waits for the same batch the tray is showing; the tray's
        // cancel button is the explicit way out of a stuck import.
        guard !isPreparingSend, !isBusy, !draft.isImporting, canSend else { return }
        isPreparingSend = true
        Task { @MainActor in
            guard let text = await editor.committedTextForSend() else {
                isPreparingSend = false
                return
            }
            isPreparingSend = false
            await onSend(text)
        }
    }

    private func queue(_ next: AttachmentPicker) { pendingPicker = next; showsOptions = false }
    private func presentPicker() {
        guard let next = pendingPicker else { return }
        pendingPicker = nil; picker = next
    }
    private func pickerBinding(_ value: AttachmentPicker) -> Binding<Bool> {
        Binding(get: { picker == value }, set: { if $0 { picker = value } else if picker == value { picker = nil } })
    }

    private func append(name: String, data: Data, mediaType: String, epoch: Int) async -> String? {
        guard draft.isValid, draft.isCurrentImport(epoch) else { return nil }
        guard draft.attachments.count < 5 else { return String(localized: "每条消息最多添加 5 个附件。") }
        guard !data.isEmpty else { return String(localized: "文件为空。") }
        guard data.count <= 25 * 1024 * 1024 else { return String(localized: "单个附件请控制在 25 MiB 以内。") }
        var uploadName = name
        var uploadData = data
        var uploadType = mediaType
        // HEIC is accepted by the transport, but not by every Runtime that
        // consumes the picture. Convert before upload while keeping the
        // original file name (extension changed) and full pixel dimensions.
        if uploadType.lowercased() == "image/heic" || uploadType.lowercased() == "image/heif" {
            let sourceData = uploadData
            guard let converted = await Task.detached(priority: .userInitiated, operation: { Self.jpegData(from: sourceData) }).value else {
                return String(localized: "这张 HEIC 照片无法转换，请换一张照片或改用文件导入。")
            }
            uploadData = converted.data
            uploadType = "image/jpeg"
            uploadName = ((uploadName as NSString).deletingPathExtension as NSString).appendingPathExtension("jpg") ?? uploadName
        }
        let previewSource = uploadData
        let preview = uploadType.hasPrefix("image/")
            ? await Task.detached(priority: .utility) { ChatImageThumbnail.make(data: previewSource) }.value : nil
        // A cancel or session switch landed while thumbnailing; keep neither
        // the result nor the spinner.
        guard draft.isValid, draft.isCurrentImport(epoch) else { return nil }
        guard draft.attachments.count < 5 else { return String(localized: "每条消息最多添加 5 个附件。") }
        draft.attachments.append(ChatAttachment(name: uploadName, data: uploadData, mediaType: uploadType, previewData: preview))
        return nil
    }

    /// Re-encodes HEIC/HEIF to JPEG at the original pixel dimensions. Returns
    /// nil when ImageIO cannot decode the source, rather than uploading a file
    /// the Runtime may reject.
    nonisolated private static func jpegData(from data: Data) -> (data: Data, width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        // Keep the source metadata, including EXIF orientation, so a portrait
        // HEIC does not arrive rotated after re-encoding.
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        if let sourceProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            properties.merge(sourceProperties) { current, _ in current }
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return (output as Data, image.width, image.height)
    }

    private func importPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        retryPhotos = items; retryFiles = []
        draft.attachmentError = nil
        let epoch = draft.beginImport()
        let watchdog = importWatchdog(epoch)
        Task { @MainActor in
            defer {
                watchdog.cancel()
                // Only clear the picker/import state while this batch still owns
                // the draft. A cancel or timeout bumps the epoch, and a newer
                // selection must not be wiped by the abandoned task.
                if draft.isCurrentImport(epoch) { draft.finishImport(epoch); photos = [] }
            }
            var failures: [String] = []
            for item in items {
                guard draft.isCurrentImport(epoch), draft.isValid else { return }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        failures.append(String(localized: "有一张照片无法读取。"))
                        continue
                    }
                    let type = item.supportedContentTypes.first ?? .jpeg
                    if let failure = await append(name: "Photo-\(UUID().uuidString.prefix(8)).\(type.preferredFilenameExtension ?? "jpg")",
                           data: data, mediaType: type.preferredMIMEType ?? "image/jpeg", epoch: epoch) {
                        failures.append(failure)
                    } else {
                        // Retry replays only what did not make it in; a
                        // successful photo must not be attached twice.
                        retryPhotos.removeAll { $0 == item }
                    }
                } catch { failures.append(error.localizedDescription) }
            }
            guard draft.isValid, draft.isCurrentImport(epoch), !failures.isEmpty else { return }
            draft.attachmentError = failures.joined(separator: "\n")
        }
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        do {
            let urls = try result.get()
            retryFiles = urls; retryPhotos = []
            draft.attachmentError = nil
            let epoch = draft.beginImport()
            let watchdog = importWatchdog(epoch)
            Task { @MainActor in
                defer { watchdog.cancel(); draft.finishImport(epoch) }
                var failures: [String] = []
                for (index, url) in urls.enumerated() {
                    guard draft.isValid, draft.isCurrentImport(epoch) else { return }
                    if draft.attachments.count >= 5 {
                        let skipped = urls.count - index
                        failures.append(String(localized: "已达到 5 个附件的上限，另有 \(skipped) 个文件未添加。"))
                        break
                    }
                    do {
                        let file = try await Task.detached(priority: .userInitiated) { try ImportedChatFile.read(url) }.value
                        if let failure = await append(name: file.name, data: file.data, mediaType: file.mediaType, epoch: epoch) {
                            failures.append("\(file.name)：\(failure)")
                        } else {
                            // Keep retry scoped to the files that failed (or
                            // were skipped at the cap); successful ones stay.
                            retryFiles.removeAll { $0 == url }
                        }
                    } catch { failures.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
                }
                guard draft.isValid, draft.isCurrentImport(epoch), !failures.isEmpty else { return }
                draft.attachmentError = failures.joined(separator: "\n")
            }
        } catch { draft.attachmentError = error.localizedDescription }
    }

    /// A document provider can stall indefinitely. After the budget the batch
    /// is abandoned (its epoch is bumped) so the spinner clears and the old
    /// task can no longer write back, while the retry button keeps the inputs.
    private func importWatchdog(_ epoch: Int) -> Task<Void, Never> {
        Task { @MainActor in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            guard draft.isCurrentImport(epoch) else { return }
            draft.failImport(epoch, message: String(localized: "导入超时"))
            // The abandoned batch no longer owns the picker; clear it so the
            // same photo can be selected again immediately.
            photos = []
        }
    }

    private var canRetryImport: Bool {
        !draft.isImporting && draft.attachments.count < 5 && (!retryPhotos.isEmpty || !retryFiles.isEmpty)
    }

    private func retryImport() {
        if !retryPhotos.isEmpty { importPhotos(retryPhotos) }
        else if !retryFiles.isEmpty { importFiles(.success(retryFiles)) }
    }
}

nonisolated private struct ImportedChatFile: Sendable {
    let name: String
    let data: Data
    let mediaType: String

    static func read(_ url: URL) throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        // Bound the read even when the document provider has no file-size metadata.
        let data = try handle.read(upToCount: 25 * 1024 * 1024 + 1) ?? Data()
        let type = try url.resourceValues(forKeys: [.contentTypeKey]).contentType
        return Self(name: url.lastPathComponent, data: data, mediaType: type?.preferredMIMEType ?? "application/octet-stream")
    }
}
