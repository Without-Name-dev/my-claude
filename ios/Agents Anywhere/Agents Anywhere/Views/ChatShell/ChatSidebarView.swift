import SwiftUI

struct ChatSidebarView: View {
    /// Passed as plain values: the sidebar must not re-evaluate for every
    /// published AppState change, only for the inputs it actually renders.
    let appState: AppState
    let agentSetup: AgentSetupCoordinator?
    let safeAreaInsets: EdgeInsets
    let devices: [ChatSidebarDevice]
    let pinnedSessions: [ChatSidebarSession]
    let recentSessions: [ChatSidebarSession]
    let repository: V2DashboardRepository?
    let onNewProjectSession: (String) -> Void
    let onRestoreSession: (String) async -> Bool
    let account: ChatSidebarAccount?
    let selectedDeviceId: V2ConnectorID?
    let selectedSessionId: V2SessionID?
    let isLoadingDevices: Bool
    let isLoadingSessions: Bool
    let onNewSession: () -> Void
    let onOpenDevice: (V2ConnectorID) -> Void
    let onOpenSession: (V2SessionID) -> Void
    let onRenameSession: (V2SessionID, String) -> Void
    let onToggleSessionPinned: (V2SessionID, Bool) -> Void
    let onArchiveSession: (V2SessionID) -> Void
    let onCopyDeviceId: (V2ConnectorID) -> Void
    let onCopySessionId: (V2SessionID) -> Void
    let onCloseSessionTerminal: (V2SessionID) -> Void

    @State private var isShowingPairing = false
    @State private var showsArchives = false
    @AppStorage(ProjectSidebarPreferences.sessionListKey) private var showsSessionList = false
    /// Flat list only: one line per session, without the project · device line.
    @AppStorage(ProjectSidebarPreferences.compactSessionListKey) private var compactSessionList = false

    private static let contentInset: CGFloat = 14

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ChatSidebarDeviceSection(
                    devices: devices,
                    selectedDeviceId: selectedDeviceId,
                    isLoading: isLoadingDevices,
                    onOpen: onOpenDevice,
                    onCopyId: onCopyDeviceId
                )
                ChatSidebarPairDeviceButton {
                    agentSetup?.pairingFormPresented = true
                    isShowingPairing = true
                }

                if let setup = agentSetup {
                    ForEach(setup.requests) { request in
                        HStack {
                            if request.ready { AppSymbol(systemName: "checkmark.circle.fill") }
                            else if request.error == nil { ProgressView().controlSize(.small) }
                            VStack(alignment: .leading) {
                                Text(request.connector.name).font(.subheadline)
                                Text(request.ready ? String(localized: "设备已连接") : request.error ?? String(localized: "等待设备连接…"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Menu {
                                if request.ready { Button(String(localized: "配置 Agent")) { setup.configure(request.id) } }
                                if request.error != nil { Button(String(localized: "重试")) { setup.retry(request.id) } }
                                Button(request.ready ? String(localized: "稍后配置") : String(localized: "停止等待")) { setup.finish(request.id) }
                            } label: {
                                AppSymbol(systemName: "ellipsis")
                                    .frame(width: 36, height: 36)
                                    .padding(4)
                                    .contentShape(Rectangle())
                            }
                        }.padding(.horizontal, 10).padding(.vertical, 8)
                    }
                }

                if let repository, repository.network.availability == .offline {
                    // Pull-to-refresh returns early when offline; without this
                    // row the spinner ended and nothing on screen changed.
                    Label(String(localized: "网络已断开，正在显示本地内容"), systemImage: "wifi.slash")
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                } else if let repository, let error = repository.error {
                    // dashboardError was published but read by no view. Keep
                    // the list usable and put the failure where it belongs:
                    // next to the list, with an explicit retry.
                    Button { Task { await repository.refresh() } } label: {
                        HStack(alignment: .top, spacing: 8) {
                            AppSymbol(systemName: "exclamationmark.triangle", size: 13).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(String(localized: "同步失败")).font(.footnote.weight(.medium))
                                Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer(minLength: 0)
                            Text(String(localized: "重试")).font(.caption).foregroundStyle(.tint)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if !pinnedSessions.isEmpty {
                    ChatSidebarSessionSection(
                        title: "Pinned",
                        sessions: pinnedSessions,
                        selectedSessionId: selectedSessionId,
                        emptyMessage: "No pinned sessions",
                        context: showsSessionList && !compactSessionList ? { sessionContext($0, after: $1) } : nil,
                        onOpen: onOpenSession,
                        onRename: onRenameSession,
                        onTogglePinned: onToggleSessionPinned,
                        onArchive: onArchiveSession,
                        onCopyId: onCopySessionId,
                        onCloseTerminal: onCloseSessionTerminal
                    )
                }

                if let repository {
                    if showsSessionList {
                        HStack {
                            Text("Recent").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            Spacer()
                            ChatSidebarListMenu(showsSessionList: $showsSessionList,
                                onShowArchives: { showsArchives = true }) {}
                        }
                        .padding(.horizontal, 10).padding(.top, 16)
                        ChatSidebarSessionSection(
                            title: nil,
                            sessions: recentSessions,
                            selectedSessionId: selectedSessionId,
                            isLoading: isLoadingSessions,
                            emptyMessage: "No sessions yet",
                            context: compactSessionList ? nil : { sessionContext($0, after: $1) },
                            onOpen: onOpenSession,
                            onRename: onRenameSession,
                            onTogglePinned: onToggleSessionPinned,
                            onArchive: onArchiveSession,
                            onCopyId: onCopySessionId,
                            onCloseTerminal: onCloseSessionTerminal
                        )
                    } else {
                        ChatSidebarProjects(repository: repository, showsSessionList: $showsSessionList,
                            selectedSessionID: selectedSessionId, onShowArchives: { showsArchives = true },
                            onNewSession: onNewProjectSession, onOpenSession: onOpenSession,
                            onRenameSession: onRenameSession, onPinSession: onToggleSessionPinned,
                            onArchiveSession: onArchiveSession, onCopySession: onCopySessionId,
                            onCloseTerminalSession: onCloseSessionTerminal)
                    }
                }

            }
            .padding(.leading, safeAreaInsets.leading + Self.contentInset)
            .padding(.trailing, safeAreaInsets.trailing + Self.contentInset)
            .padding(.top, 10)
            .padding(.bottom, safeAreaInsets.bottom + 82)
        }
        .refreshable { await repository?.refresh() }
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .overlay(alignment: .bottom) {
            if let account {
                ChatSidebarBottomControls(
                    appState: appState,
                    account: account,
                    onNewSession: onNewSession
                )
                    .padding(.leading, safeAreaInsets.leading + 18)
                    .padding(.trailing, safeAreaInsets.trailing + 18)
                    .padding(.bottom, max(safeAreaInsets.bottom, 12))
            }
        }
        .sheet(isPresented: $showsArchives) {
            if let repository {
                // Searchable + paginated browser. The older sheet lives in
                // ChatSidebarProjects.swift and loaded the whole archive at once.
                ChatSidebarArchivedSessionsSheet(repository: repository, onOpen: onOpenSession, onRestore: onRestoreSession)
            }
        }
        .sheet(isPresented: $isShowingPairing, onDismiss: {
            agentSetup?.pairingFormPresented = false
        }) {
            PairDeviceSheet()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// Web's flat-list second line: project first, then the device, which
    /// collapses to `^` when it repeats the row above.
    private func sessionContext(_ session: ChatSidebarSession, after previous: ChatSidebarSession?) -> String? {
        let project = repository?.projects.first { $0.id == session.projectId }?.name
            ?? session.cwd?.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
        let device = previous?.connectorId == session.connectorId ? "^"
            : devices.first { $0.id == session.connectorId }?.name ?? session.connectorId
        let parts = [project, device].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct ChatSidebarListMenu<Filters: View>: View {
    @Binding var showsSessionList: Bool
    let onShowArchives: () -> Void
    @ViewBuilder var filters: () -> Filters

    var body: some View {
        Menu {
            Picker(String(localized: "侧栏显示"), selection: $showsSessionList) {
                Text(String(localized: "按项目")).tag(false)
                Text(String(localized: "全部会话")).tag(true)
            }
            filters()
            Divider()
            Button(String(localized: "归档会话"), systemImage: "archivebox", action: onShowArchives)
        } label: {
            Label(String(localized: "列表选项"), systemImage: "ellipsis")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .modifier(ChatSidebarIconControlStyle())
    }
}

/// Give menu triggers and buttons the same native sizing, including when
/// Show Borders is enabled. A frame inside the label adds to system padding.
struct ChatSidebarIconControlStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .frame(width: 44, height: 44)
    }
}

struct ChatSidebarHeaderView: View {
    var body: some View {
        AAWordmark(fontSize: 24)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 18)
            .containerCornerOffset(.horizontal, sizeToFit: true)
    }
}

private struct ChatSidebarPairDeviceButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(String(localized: "Pair device"), appSymbol: "plus")
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .frame(minHeight: 46)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct ChatSidebarDeviceSection: View {
    let devices: [ChatSidebarDevice]
    let selectedDeviceId: V2ConnectorID?
    let isLoading: Bool
    let onOpen: (V2ConnectorID) -> Void
    let onCopyId: (V2ConnectorID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ChatSidebarSectionLabel(title: "Devices")

            if isLoading {
                ChatSidebarLoadingRow(title: "Loading devices...")
            } else if devices.isEmpty {
                ChatSidebarEmptyRow(title: "No devices")
            } else {
                ForEach(devices) { device in
                    ChatSidebarDeviceRow(
                        device: device,
                        isSelected: selectedDeviceId == device.id,
                        onOpen: { onOpen(device.id) },
                        onCopyId: { onCopyId(device.id) }
                    )
                }
            }
        }
    }
}

private struct ChatSidebarSessionSection: View {
    let title: LocalizedStringResource?
    let sessions: [ChatSidebarSession]
    let selectedSessionId: V2SessionID?
    var isLoading = false
    let emptyMessage: LocalizedStringResource
    var context: ((ChatSidebarSession, ChatSidebarSession?) -> String?)? = nil
    let onOpen: (V2SessionID) -> Void
    let onRename: (V2SessionID, String) -> Void
    let onTogglePinned: (V2SessionID, Bool) -> Void
    let onArchive: (V2SessionID) -> Void
    let onCopyId: (V2SessionID) -> Void
    let onCloseTerminal: (V2SessionID) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 4) {
            if let title { ChatSidebarSectionLabel(title: title) }

            if isLoading {
                ChatSidebarLoadingRow(title: "Loading sessions...")
            } else if sessions.isEmpty {
                ChatSidebarEmptyRow(title: emptyMessage)
            } else {
                ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
                    ChatSidebarSessionRow(
                        session: session,
                        isSelected: selectedSessionId == session.id,
                        context: context?(session, index > 0 ? sessions[index - 1] : nil),
                        showsDivider: context != nil && index < sessions.count - 1,
                        onOpen: { onOpen(session.id) },
                        onRename: { onRename(session.id, $0) },
                        onTogglePinned: { onTogglePinned(session.id, !session.pinned) },
                        onArchive: { onArchive(session.id) },
                        onCopyId: { onCopyId(session.id) },
                        onCloseTerminal: { onCloseTerminal(session.id) }
                    )
                }
            }
        }
        // Live dashboard pushes re-sort rows while the finger is aiming at
        // one. Animating the move at least keeps the change legible instead
        // of teleporting the row.
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: sessions.map(\.id))
    }
}

private struct ChatSidebarSectionLabel: View {
    let title: LocalizedStringResource

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 20)
            .padding(.bottom, 6)
    }
}

private struct ChatSidebarDeviceRow: View {
    @Environment(\.colorScheme) private var colorScheme

    let device: ChatSidebarDevice
    let isSelected: Bool
    let onOpen: () -> Void
    let onCopyId: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                Circle()
                    .fill(device.presence == .online ? AppTheme.success(colorScheme) : .secondary.opacity(0.45))
                    .frame(width: 7, height: 7)

                Text(device.name)
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(device.presence == .offline ? .secondary : .primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .frame(minHeight: 42)
            .background(isSelected ? AppTheme.sidebarSelectionFill(colorScheme) : .clear,
                        in: RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onOpen) {
                Label(String(localized: "Open"), systemImage: "folder.fill")
            }
            Divider()
            Button(action: onCopyId) {
                Label(String(localized: "Copy device ID"), systemImage: "doc.on.doc")
            }
        }
    }
}

struct ChatSidebarSessionRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// At accessibility sizes a fixed trailing slot would squeeze the title to
    /// a few characters. The status moves under the title instead.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let session: ChatSidebarSession
    let isSelected: Bool
    var context: String? = nil
    var showsDivider = false
    var inset = false
    let onOpen: () -> Void
    let onRename: (String) -> Void
    let onTogglePinned: () -> Void
    let onArchive: () -> Void
    let onCopyId: () -> Void
    let onCloseTerminal: () -> Void

    @State private var isRenaming = false
    @State private var titleDraft = ""
    @State private var confirmsCloseTerminal = false
    /// Swipe-to-reveal state. Only a leading (rightward) swipe is used: while
    /// the drawer is open a leftward swipe belongs to its close gesture.
    @State private var swipeOffset: CGFloat = 0
    @State private var suppressNextOpen = false

    private static let swipeRevealWidth: CGFloat = 112
    private static let swipeActionLimit: CGFloat = 128

    private var stacksStatus: Bool { dynamicTypeSize.isAccessibilitySize }
    private var canSwipe: Bool { !session.id.hasPrefix("local:") }

    var body: some View {
        ZStack(alignment: .leading) {
            if canSwipe, swipeOffset >= Self.swipeRevealWidth - 0.5 {
                swipeActions
            }
            rowButton
                .offset(x: swipeOffset)
        }
    }

    private var rowButton: some View {
        Button(action: openIfNotSwiping) {
            rowContent
        }
        .buttonStyle(.plain)
        .simultaneousGesture(swipeGesture)
        .contextMenu {
            Button(action: onOpen) {
                Label(String(localized: "Open"), systemImage: "bubble.left")
            }
            Button(action: beginRename) {
                Label(String(localized: "Rename"), systemImage: "pencil")
            }.disabled(session.id.hasPrefix("local:"))
            Button(action: onTogglePinned) {
                if session.pinned {
                    Label(String(localized: "Unpin"), systemImage: "pin.slash")
                } else {
                    Label(String(localized: "Pin"), systemImage: "pin")
                }
            }
            .disabled(session.id.hasPrefix("local:"))
            Button(action: onArchive) {
                Label(session.archived ? String(localized: "Restore") : String(localized: "Archive"), systemImage: "archivebox")
            }.disabled(session.id.hasPrefix("local:"))
            Divider()
            // Long press is how a conversation is restarted from the phone:
            // close the terminal here, send the next message to reopen it.
            // This ends a real process, so it asks first, like the session page.
            Button { confirmsCloseTerminal = true } label: {
                Label(String(localized: "Close terminal"), systemImage: "xmark.rectangle")
            }.disabled(session.id.hasPrefix("local:"))
            Button(action: onCopyId) {
                Label(String(localized: "Copy session ID"), systemImage: "doc.on.doc")
            }
        }
        .alert(String(localized: "Rename session"), isPresented: $isRenaming) {
            TextField(String(localized: "Session title"), text: $titleDraft)
            Button(String(localized: "Cancel"), role: .cancel) {}
            Button(String(localized: "Save"), action: submitRename)
                .disabled(titleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog(String(localized: "关闭这个会话的终端？"),
            isPresented: $confirmsCloseTerminal, titleVisibility: .visible) {
            Button(String(localized: "关闭终端"), role: .destructive) { onCloseTerminal() }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: {
            Text(session.live
                ? String(localized: "会中断这个会话正在运行的任务。对话记录会保留，下次发送消息会自动重新打开。")
                : String(localized: "会结束电脑上这个会话的进程，对话记录保留；下次发送消息会自动重新打开。"))
        }
    }

    private var rowContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                SessionAgentIcon(runtime: session.runtime, runtimeType: session.runtimeType)
                    .foregroundStyle(.primary)
                if session.live {
                    Circle().fill(AppTheme.success(colorScheme)).frame(width: 7, height: 7)
                        .accessibilityLabel(String(localized: "在线"))
                }
                Text(session.title ?? String(localized: "Untitled session"))
                    .font(.body).foregroundStyle(.primary)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if !stacksStatus {
                    ChatSidebarSessionIndicator(indicator: session.presentation.indicator)
                        // Size to the badge instead of reserving a fixed
                        // 60 pt strip: the empty strip truncated long
                        // titles on narrow sidebars.
                        .fixedSize()
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2),
                                   value: session.presentation.indicator)
                }
            }
            if stacksStatus {
                ChatSidebarSessionIndicator(indicator: session.presentation.indicator)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2),
                               value: session.presentation.indicator)
            }
            if let context {
                Text(verbatim: context).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Nested rows shift by at most half of the project's folder icon.
        .padding(.leading, inset ? 19 : 10)
        .padding(.trailing, 10)
        .padding(.vertical, context == nil ? 0 : 8)
        .frame(minHeight: 42)
        // Selection is an inset rounded row, matching the device row. The
        // old full-bleed bar needed a negative-edge environment hack.
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                    .fill(AppTheme.sidebarSelectionFill(colorScheme))
            }
        }
        .overlay(alignment: .bottom) {
            if showsDivider { Divider().padding(.horizontal, 10).offset(y: 2) }
        }
        .contentShape(Rectangle())
    }

    private var swipeActions: some View {
        HStack(spacing: 8) {
            swipeActionButton(session.pinned ? "pin.slash" : "pin",
                label: session.pinned ? String(localized: "Unpin") : String(localized: "Pin")) {
                onTogglePinned()
                closeSwipe()
            }
            swipeActionButton("archivebox",
                label: session.archived ? String(localized: "Restore") : String(localized: "Archive")) {
                onArchive()
                closeSwipe()
            }
        }
        .padding(.leading, 10)
    }

    private func swipeActionButton(_ symbol: String, label: String,
                                   action: @escaping () -> Void) -> some View {
        Button(action: action) {
            AppSymbol(systemName: symbol, size: 15)
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: .circle)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 18)
            .onChanged { value in
                guard canSwipe else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                // Rightward only: leftward belongs to the drawer's close
                // gesture, and vertical belongs to the scroll view.
                guard dx > 0, abs(dx) > abs(dy) * 1.2 else { return }
                swipeOffset = min(dx, Self.swipeActionLimit)
            }
            .onEnded { value in
                guard canSwipe else { return }
                let dx = value.translation.width
                let horizontal = dx > 0 && abs(dx) > abs(value.translation.height) * 1.2
                let revealed = horizontal && dx >= Self.swipeRevealWidth * 0.55
                if dx > 12 { suppressOpenOnce() }
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                    swipeOffset = revealed ? Self.swipeRevealWidth : 0
                }
            }
    }

    private func openIfNotSwiping() {
        if suppressNextOpen {
            suppressNextOpen = false
            return
        }
        // A revealed row is first closed, matching native swipe rows.
        if swipeOffset > 0 {
            closeSwipe()
            return
        }
        onOpen()
    }

    private func closeSwipe() {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { swipeOffset = 0 }
    }

    /// A drag that ends over the row can still deliver the button's tap;
    /// ignore exactly that one tap.
    private func suppressOpenOnce() {
        suppressNextOpen = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            suppressNextOpen = false
        }
    }

    private func beginRename() {
        titleDraft = session.title ?? ""
        isRenaming = true
    }

    private func submitRename() {
        let title = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        onRename(title)
    }
}

struct ChatSidebarSessionIndicator: View {
    let indicator: SessionSidebarPresentation.Indicator
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch indicator {
        case .waitingApproval:
            Text(String(localized: "等待批准")).font(AppTypography.meta)
                .foregroundStyle(AppTheme.warning(colorScheme)).padding(.horizontal, 8).padding(.vertical, 3)
                .background(AppTheme.warning(colorScheme).opacity(0.16), in: .capsule)
                .fixedSize().accessibilityLabel(String(localized: "等待批准"))
        case .running:
            ProgressView().controlSize(.mini).tint(.primary)
                .frame(width: 14, height: 14).accessibilityLabel(String(localized: "运行中"))
        case .unread:
            Circle().fill(AppTheme.success(colorScheme)).frame(width: 8, height: 8).accessibilityLabel(String(localized: "未读"))
        case .none:
            EmptyView()
        }
    }
}

private struct ChatSidebarLoadingRow: View {
    let title: LocalizedStringResource

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(title)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(minHeight: 38)
    }
}

private struct ChatSidebarEmptyRow: View {
    let title: LocalizedStringResource

    var body: some View {
        Text(title)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .frame(minHeight: 38)
    }
}

private struct ChatSidebarBottomControls: View {
    let appState: AppState
    let account: ChatSidebarAccount
    let onNewSession: () -> Void

    @State private var isShowingSettings = false

    var body: some View {
        HStack(spacing: 10) {
            AppGlassButton(
                String(localized: "New session"),
                systemImage: "square.and.pencil",
                style: .prominent,
                maxWidth: nil,
                action: onNewSession
            )

            Spacer(minLength: 12)

            Button {
                isShowingSettings = true
            } label: {
                ChatSidebarAvatar(account: account)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel(String(localized: "Account"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $isShowingSettings) {
            AccountSettingsSheet(appState: appState)
        }
    }
}

private struct ChatSidebarAvatar: View {
    let account: ChatSidebarAccount

    var body: some View {
        AccountAvatarView(
            displayName: account.displayName,
            source: account.avatarSource,
            size: 38
        )
    }
}

/// Archive browser with a search field and incremental paging. The sidebar can
/// hold years of archived sessions; rendering all of them at once made opening
/// this sheet slow and the last row land under the home indicator.
private struct ChatSidebarArchivedSessionsSheet: View {
    let repository: V2DashboardRepository
    let onOpen: (String) -> Void
    let onRestore: (String) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var visibleCount = 30
    @State private var busy: Set<String> = []
    @State private var restoreError = false

    private static let pageSize = 30

    private var archived: [V2SessionMeta] {
        let all = ProjectSidebarPresentation.sessions(repository.sessions, projectID: nil, filter: .archived)
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return all }
        return all.filter { session in
            let project = repository.projects.first { $0.id == session.projectId }?.name ?? ""
            return (session.title ?? "").localizedStandardContains(needle)
                || project.localizedStandardContains(needle)
                || (session.cwd ?? "").localizedStandardContains(needle)
        }
    }

    private var visible: [V2SessionMeta] { Array(archived.prefix(visibleCount)) }

    var body: some View {
        NavigationStack {
            List {
                ForEach(visible) { session in
                    row(session)
                }
                if visibleCount < archived.count {
                    Button(String(localized: "加载更多归档会话")) {
                        visibleCount = min(archived.count, visibleCount + Self.pageSize)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
            }
            .searchable(text: $query, prompt: String(localized: "搜索归档会话"))
            .onChange(of: query) { _, _ in visibleCount = Self.pageSize }
            .overlay {
                if archived.isEmpty {
                    ContentUnavailableView(
                        query.isEmpty ? String(localized: "没有归档会话") : String(localized: "未找到匹配的会话"),
                        systemImage: "archivebox",
                        description: Text(query.isEmpty
                            ? String(localized: "归档的会话会显示在这里。")
                            : String(localized: "换个关键词再试一次。"))
                    )
                }
            }
            // Offline or stale, the restore buttons die silently. Show this as a
            // reserved banner above the list instead of drawing it over rows.
            .safeAreaInset(edge: .top, spacing: 0) {
                if !archived.isEmpty && !repository.canWrite {
                    Label(String(localized: "网络已断开或数据过期，下拉刷新后可恢复会话。"), systemImage: "wifi.slash")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.regularMaterial)
                }
            }
            .navigationTitle(String(localized: "归档会话")).navigationBarTitleDisplayMode(.inline)
            .toolbar { SheetCloseToolbar { dismiss() } }
            .refreshable { await repository.refresh() }
        }
        .appSheetPresentation(.compact)
        .alert(String(localized: "无法恢复会话，请稍后重试。"), isPresented: $restoreError) {
            Button(String(localized: "好"), role: .cancel) {}
        }
    }

    private func row(_ session: V2SessionMeta) -> some View {
        HStack {
            Button { dismiss(); onOpen(session.id) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(session.title ?? String(localized: "未命名会话"))
                        .foregroundStyle(.primary).lineLimit(2)
                    Text(repository.projects.first { $0.id == session.projectId }?.name ?? session.cwd ?? "")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }.buttonStyle(.plain)
            Spacer()
            Button {
                busy.insert(session.id)
                Task {
                    let restored = await onRestore(session.id)
                    busy.remove(session.id)
                    restoreError = !restored
                }
            } label: {
                if busy.contains(session.id) { ProgressView() }
                else { AppSymbol("tray.and.arrow.up").frame(width: 44, height: 44) }
            }
            .buttonStyle(.borderless)
            .contentShape(Rectangle())
            .disabled(busy.contains(session.id) || !repository.canWrite)
            .accessibilityLabel(String(localized: "恢复会话"))
        }
    }
}
