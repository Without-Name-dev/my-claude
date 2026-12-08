import SwiftUI

struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    @State private var showingManualLogin = false
    @State private var manualLoginPrefersAccountForm = true
    @State private var confirmsReturnToLogin = false

    var body: some View {
        Group {
            switch appState.route {
            case .loading:
                // Restoring the account and the cached transcript can take a
                // moment on a cold launch; a bare background looked like the
                // app had failed to start.
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text(String(localized: "正在恢复…")).font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.appBackground(colorScheme))
            case .signedOut:
                ServiceEntryView(
                    onAccountLogin: {
                        manualLoginPrefersAccountForm = true
                        showingManualLogin = true
                    },
                    onManualLogin: {
                        manualLoginPrefersAccountForm = false
                        showingManualLogin = true
                    },
                )
            case .signedIn:
                ChatShellView()
            }
        }
        .sheet(isPresented: $showingManualLogin) {
            ManualLoginView(
                appState: appState,
                prefersAccountForm: manualLoginPrefersAccountForm
            ) {
                appState.activateSignedInRoute()
                showingManualLogin = false
            }
            // Once the account is signed in, the sheet owns the route change;
            // swiping it away would leave a signed-in account on the login
            // screen with no way forward except signing in again.
            .interactiveDismissDisabled(appState.me != nil)
        }
        .announcementGate(
            server: appState.serverURL,
            route: appState.route,
            blocked: showingManualLogin
        )
        .safeAreaInset(edge: .top, spacing: 0) {
            // A safe-area inset reserves room instead of drawing the banner
            // over the navigation title and its menu. The old top overlay hid
            // both while an error was pending.
            if appState.route == .signedIn, let error = appState.restoreConnectionError {
                HStack(spacing: 12) {
                    AppSymbol(systemName: "wifi.exclamationmark")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "暂时无法连接，正在显示本地内容")).font(.footnote.weight(.medium))
                        Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Menu {
                        Button(String(localized: "立即重试"), action: retryServerConnection)
                        Button(String(localized: "返回登录")) { confirmsReturnToLogin = true }
                    } label: {
                        AppSymbol(systemName: "ellipsis")
                            .frame(width: 36, height: 36)
                            .padding(4)
                            .contentShape(Rectangle())
                    }
                }
                .padding(14).glassEffect(.regular, in: .rect(cornerRadius: 20))
                .padding(.horizontal, 22).padding(.vertical, 6).frame(maxWidth: 540)
                .frame(maxWidth: .infinity)
            }
        }
        .confirmationDialog(String(localized: "返回登录？"), isPresented: $confirmsReturnToLogin,
            titleVisibility: .visible) {
            Button(String(localized: "返回登录"), role: .destructive) { appState.returnToLogin() }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: {
            Text(String(localized: "这会从本机清除登录凭据和离线缓存，需要重新登录才能继续使用。"))
        }
        .tint(AppTheme.primaryText(colorScheme))
        .background(AppTheme.appBackground(colorScheme))
    }

    private func retryServerConnection() {
        Task {
            await appState.retryServerConnection()
        }
    }
}

#Preview {
    RootView()
        .environment(AppState())
}
