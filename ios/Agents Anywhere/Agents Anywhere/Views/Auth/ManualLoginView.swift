import SwiftUI
import UIKit

struct ManualLoginView: View {
    let appState: AppState
    /// The entry the person tapped decides which form is shown first; both
    /// remain on the screen so neither path is hidden.
    var prefersAccountForm: Bool = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var oauthLogin = OAuthLoginCoordinator()
    @State private var path: [ServerLoginRoute] = []
    @State private var isClosing = false
    @State private var loginRequest: WebLoginRequest?
    @State private var statusMessage: String?
    @State private var alertMessage: String?
    @State private var alertTitle = String(localized: "Sign In Failed")
    @State private var accountServerText = ""
    @State private var accountUsername = ""
    @State private var accountPassword = ""
    @State private var isAccountSigningIn = false
    @State private var accountMessage: String?
    @State private var lockRemaining = 0
    @State private var showsQRCodeLogin = false
    @AppStorage("agentsAnywhere.serverURL") private var lastServerURL = ""

    static let cloudServer = "https://web.agents-anywhere.com"

    var onDashboardRequested: () -> Void = {}

    var body: some View {
        NavigationStack(path: $path) {
            AuthScreen(title: String(localized: "Sign In"), onCancel: close) {
                VStack(spacing: 26) {
                    if prefersAccountForm {
                        accountSection
                        browserCompatibilitySection
                    } else {
                        browserCompatibilitySection
                        accountSection
                    }
                }
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .navigationDestination(for: ServerLoginRoute.self) { route in
                switch route {
                case .selfHosted:
                    ServerAddressView(
                        isSigningIn: isSigningIn,
                        onCancel: close,
                        onConnect: { startSignIn(server: $0) },
                    ) {
                        loginStatus
                    }
                case .success:
                    AuthResultView(
                        title: String(localized: "Login Success"),
                        message: String(localized: "Your iPhone is signed in. Go to your dashboard to continue."),
                        buttonTitle: String(localized: "Go to Dashboard"),
                        buttonSystemImage: "arrow.right",
                        symbolName: "checkmark.circle.fill",
                        symbolColor: .green,
                        isLoading: isClosing,
                    ) {
                        guard !isClosing else { return }
                        isClosing = true
                        onDashboardRequested()
                    }
                    .navigationBarBackButtonHidden(true)
                }
            }
        }
        .task(id: loginRequest?.id) {
            if let request = loginRequest { await signIn(request) }
        }
        .onChange(of: path) { previous, next in
            if next.count < previous.count {
                cancelSignIn()
                statusMessage = nil
            }
        }
        .task(id: lockRemaining) {
            guard lockRemaining > 0 else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            lockRemaining = max(0, lockRemaining - 1)
        }
        .onAppear(perform: initializeAccountForm)
        .onDisappear { cancelSignIn() }
        .sheet(isPresented: $showsQRCodeLogin) {
            QRCodeLoginView(appState: appState, onDashboardRequested: onDashboardRequested)
        }
        .alert(alertTitle, isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } },
        )) {
            if appState.authNeedsLocalNetworkSettings {
                Button(String(localized: "Open Settings")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(alertMessage ?? String(localized: "The server could not be reached."))
        }
        .appSheetPresentation(.compact)
    }

    private var isSigningIn: Bool { loginRequest != nil }

    @ViewBuilder private var loginStatus: some View {
        if isSigningIn {
            Button(String(localized: "Cancel Sign In"), action: cancelSignIn)
                .font(.subheadline)
        }
        if let statusMessage { Text(statusMessage).font(.footnote).foregroundStyle(.secondary) }
    }

    /// Username/password against `/web/auth/login`. The session is an
    /// HttpOnly cookie; nothing is written to the Keychain on this path.
    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "Account sign-in"))
                .font(.headline)
            Text(String(localized: "Use the username and password of your server account."))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            UnderlinedTextField(
                placeholder: "https://your-server.example.com",
                text: $accountServerText,
                keyboardType: .URL,
                textContentType: .URL,
                submitLabel: .next,
            )
            .disabled(isAccountSigningIn)

            UnderlinedTextField(
                placeholder: String(localized: "Username"),
                text: $accountUsername,
                textContentType: .username,
                submitLabel: .next,
            )
            .disabled(isAccountSigningIn)

            UnderlinedTextField(
                placeholder: String(localized: "Password"),
                text: $accountPassword,
                textContentType: .password,
                submitLabel: .go,
                isSecure: true,
                onSubmit: startAccountSignIn,
            )
            .disabled(isAccountSigningIn)

            AuthPrimaryButton(
                title: String(localized: "Sign In"),
                systemImage: "person.crop.circle.badge.checkmark",
                isLoading: isAccountSigningIn,
                disabled: !canSubmitAccount,
                action: startAccountSignIn,
            )

            if lockRemaining > 0 {
                Label(String(localized: "Too many attempts. Try again in \(lockRemaining) s."), systemImage: "lock.fill")
                    .font(.footnote)
                    .foregroundStyle(AppTheme.danger(colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let accountMessage {
                Text(accountMessage)
                    .font(.footnote)
                    .foregroundStyle(AppTheme.danger(colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// OAuth and QR login remain available for compatibility; they are no
    /// longer the primary entry but must keep working against existing servers.
    private var browserCompatibilitySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text(String(localized: "Browser sign-in"))
                    .font(.headline)
                Text(String(localized: "Compatible"))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(AppTheme.groupedFill(colorScheme), in: Capsule())
            }
            Text(String(localized: "OAuth and QR sign-in stay available for servers that have not enabled account sessions yet."))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            AuthGlassButton(
                String(localized: "Connect to Anywhere Cloud"),
                systemImage: "cloud",
            ) {
                startSignIn(server: Self.cloudServer)
            }
            .disabled(isSigningIn)

            AuthGlassButton(String(localized: "Connect to your self-hosted instance"), systemImage: "server.rack") {
                statusMessage = nil
                path.append(.selfHosted)
            }
            .disabled(isSigningIn)

            AuthGlassButton(String(localized: "QR code sign-in"), systemImage: "qrcode.viewfinder") {
                showsQRCodeLogin = true
            }
            .disabled(isSigningIn)

            loginStatus
        }
    }

    private var canSubmitAccount: Bool {
        !isAccountSigningIn
            && lockRemaining == 0
            && !accountUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !accountPassword.isEmpty
            && !accountServerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func initializeAccountForm() {
        guard accountServerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let saved = lastServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        accountServerText = saved.isEmpty ? Self.cloudServer : saved
    }

    private func startAccountSignIn() {
        guard canSubmitAccount else { return }
        accountMessage = nil
        lockRemaining = 0
        let serverText = accountServerText
        let username = accountUsername
        let password = accountPassword
        isAccountSigningIn = true
        Task {
            defer { isAccountSigningIn = false }
            do {
                let url = try URL.agentsServer(from: serverText)
                _ = try await appState.signInWithAccount(
                    serverURL: url,
                    username: username,
                    password: password,
                )
                if appState.me != nil {
                    if !Task.isCancelled { path.append(.success) }
                } else {
                    accountMessage = appState.authError
                        ?? String(localized: "The login could not be completed.")
                }
            } catch is CancellationError {
            } catch let failure as AccountAuthError {
                applyAccountFailure(failure)
            } catch let failure as AccountSignInError {
                accountMessage = failure.localizedDescription
            } catch let failure as APIClientError {
                accountMessage = failure.localizedDescription
            } catch {
                accountMessage = String(localized: "The server could not be reached. Check the address and your network.")
            }
        }
    }

    private func applyAccountFailure(_ failure: AccountAuthError) {
        if failure.isLocked {
            let seconds = max(1, Int((failure.retryAfter ?? 30).rounded(.up)))
            lockRemaining = seconds
        }
        accountMessage = failure.message
    }

    private func startSignIn(server: String) {
        guard loginRequest == nil else { return }
        statusMessage = nil
        alertMessage = nil
        loginRequest = WebLoginRequest(server: server)
    }

    private func cancelSignIn() {
        loginRequest = nil
        oauthLogin.cancel()
    }

    private func close() {
        cancelSignIn()
        dismiss()
    }

    private func signIn(_ request: WebLoginRequest) async {
        // Snapshot the chosen server. Closing, going Back, or starting another
        // attempt invalidates late results before they can open a browser.
        defer { if loginRequest?.id == request.id { loginRequest = nil } }
        guard let url = await appState.checkServer(request.server) else {
            guard isCurrent(request) else { return }
            alertTitle = appState.authNeedsLocalNetworkSettings ? String(localized: "Local Network Access") : String(localized: "Server Unavailable")
            alertMessage = appState.authError ?? String(localized: "The server could not be reached.")
            return
        }
        guard isCurrent(request) else { return }
        do {
            let token = try await oauthLogin.authenticate(serverURL: url)
            guard isCurrent(request) else { return }
            await appState.completeOAuthLogin(serverURL: url, token: token, showSignedInRoute: false)
            guard isCurrent(request) else { return }
            if appState.authError == nil, appState.me != nil { path.append(.success) }
            else { alertTitle = String(localized: "Sign In Failed"); alertMessage = appState.authError ?? String(localized: "The login could not be completed.") }
        } catch is CancellationError { }
        catch OAuthLoginError.cancelled {
            if isCurrent(request) { statusMessage = OAuthLoginError.cancelled.localizedDescription }
        }
        catch {
            guard isCurrent(request) else { return }
            alertTitle = String(localized: "Sign In Failed"); alertMessage = error.localizedDescription
        }
    }

    private func isCurrent(_ request: WebLoginRequest) -> Bool {
        !Task.isCancelled && loginRequest?.id == request.id
    }
}

private struct WebLoginRequest {
    let id = UUID()
    let server: String
}

private enum ServerLoginRoute: Hashable {
    case selfHosted
    case success
}

private struct ServerAddressView<Status: View>: View {
    let isSigningIn: Bool
    let onCancel: () -> Void
    let onConnect: (String) -> Void
    @ViewBuilder let status: Status
    @State private var serverText = ""

    var body: some View {
        AuthScreen(
            title: String(localized: "Enter Server"),
            subtitle: String(localized: "Enter your server address, then sign in with the server's web login."),
            onCancel: onCancel,
        ) {
            VStack(alignment: .leading, spacing: 16) {
                UnderlinedTextField(
                    placeholder: "https://your-server.example.com",
                    text: $serverText,
                    keyboardType: .URL,
                    textContentType: .URL,
                    submitLabel: .continue,
                    onSubmit: connect,
                )
                .disabled(isSigningIn)

                AuthPrimaryButton(
                    title: String(localized: "Continue in Browser"),
                    isLoading: isSigningIn,
                    disabled: !canContinue,
                    action: connect,
                )

                status
                Text(String(localized: "The server login opens in a secure web session. You can use password login or any OAuth provider configured on that server."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var canContinue: Bool {
        !isSigningIn && !serverText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func connect() {
        guard canContinue else { return }
        onConnect(serverText)
    }
}

#Preview {
    ManualLoginView(appState: AppState())
}

private struct UnderlinedTextField: View {
    let placeholder: String
    @Binding var text: String
    var keyboardType: UIKeyboardType = .default
    var textContentType: UITextContentType? = nil
    var submitLabel: SubmitLabel = .done
    var isSecure = false
    var onSubmit: () -> Void = {}

    var body: some View {
        Group {
            if isSecure {
                SecureField(placeholder, text: $text)
            } else {
                TextField(placeholder, text: $text)
            }
        }
        .textFieldStyle(.plain)
        .textInputAutocapitalization(.never)
        .keyboardType(keyboardType)
        .autocorrectionDisabled()
        .textContentType(textContentType)
        .submitLabel(submitLabel)
        .onSubmit(onSubmit)
        .font(.title3)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}
