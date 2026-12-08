import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

@MainActor @Observable
final class AppState {
    enum Route {
        case loading
        case signedOut
        case signedIn
    }

    /// Which credential backs the signed-in session. OAuth sessions keep the
    /// legacy Bearer token; account sessions use the HttpOnly cookie jar
    /// established by `/web/auth/login` and attach no Authorization header.
    enum AuthMode: String {
        case oauth
        case account
    }

    private(set) var route: Route = .loading
    private(set) var serverURL: URL?
    private(set) var authMode: AuthMode = .oauth
    private(set) var accountUsername: String?
    private(set) var me: AuthMe? {
        didSet {
            guard me != oldValue else { return }
            accountAvatarSource = AccountAvatarImageSource.parse(me?.avatar)
            if !isRestoringProfile, let me, let serverURL {
                if authMode == .account {
                    // A stale Keychain token must not label the account
                    // profile; the account fingerprint is the username.
                    restoration.save(profile: me, server: serverURL, token: accountCredentialFingerprint)
                } else if let token = accessToken(), !token.isEmpty {
                    restoration.save(profile: me, server: serverURL, token: token)
                }
            }
        }
    }
    var chatSelection = ChatShellSelection.newSession {
        didSet {
            guard let scope = cachedServices?.scope, scope.accountID == me?.userId else { return }
            restoration.save(selection: persistableSelection(chatSelection), in: scope)
        }
    }
    /// `local:` ids are process-scoped placeholders. Persisting one — or
    /// restoring it on a cold launch — opens a session the server never
    /// created, which ends in a 404 error overlay. Store the new-session
    /// composer instead.
    private func persistableSelection(_ selection: ChatShellSelection) -> ChatShellSelection {
        if case .session(let id) = selection, id.hasPrefix("local:") { return .newSession }
        return selection
    }
    private(set) var restoreConnectionError: String?
    private(set) var accountAvatarSource: AccountAvatarImageSource?
    private(set) var connectors: [V2Connector] = []
    private(set) var sessions: [V2SessionMeta] = []
    private(set) var projects: [V2Project] = []
    private(set) var isDashboardLoading = false
    private(set) var hasLoadedConnectors = false
    private(set) var hasLoadedSessions = false
    var authError: String?
    private(set) var authNeedsLocalNetworkSettings = false
    var dashboardError: String?
    var sessionsError: String?
    var connectorsError: String?
    var isWorking = false
    private(set) var isRetryingServerConnection = false
    private(set) var sessionActionError: String?
    private(set) var isAccountWorking = false
    private(set) var accountError: String?

    @ObservationIgnored private let keychain = KeychainStore()
    @ObservationIgnored private let restoration = V2RestorationStore()
    @ObservationIgnored private var accountSyncTask: Task<Void, Never>?
    /// When the last connectivity-recovery account sync ran. Cellular paths
    /// flap around radio transitions; each flap must not re-run a full sync.
    @ObservationIgnored private var lastConnectivityRecovery: Date?
    @ObservationIgnored private var accountSyncID = UUID()
    @ObservationIgnored private var authenticationEpoch = UUID()
    @ObservationIgnored private let serverDefaultsKey = "agentsAnywhere.serverURL"
    @ObservationIgnored private let authModeDefaultsKey = "agentsAnywhere.authMode"
    @ObservationIgnored private let accountUsernameDefaultsKey = "agentsAnywhere.accountUsername"
    @ObservationIgnored private let tokenAccount = "accessToken"
    @ObservationIgnored private let dashboardClientId = "ios-dashboard-\(UUID().uuidString)"
    @ObservationIgnored private var lastDashboardRefreshAt: Date?
    @ObservationIgnored private var dashboardUpdatesTask: Task<Void, Never>?
    @ObservationIgnored private var dashboardUpdatesID = UUID()
    @ObservationIgnored private var cachedServices: V2ClientServices?
    @ObservationIgnored private var cachedServicesTokenProvider: MutableAuthTokenProvider?
    /// Whether the cached service graph authenticates with the account
    /// cookie. Reusing a Bearer graph for an account session (or vice versa)
    /// across a mode change would silently send the wrong credential.
    @ObservationIgnored private var cachedServicesUsesAccountCookie = false
    /// Keychain is the durable source; view bodies and task identities read
    /// this copy instead of performing a Security framework round trip each time.
    @ObservationIgnored private var cachedToken: String?
    @ObservationIgnored private var isRestoringProfile = false
    @ObservationIgnored private var isInBackground = false
    @ObservationIgnored private var visibleSessionID: V2SessionID?

    init() {
        Task { await restoreSession() }
    }

    var api: APIClient? {
        guard let serverURL else { return nil }
        return APIClient(serverURL: serverURL)
    }

    /// Status copy still needs a confirmed snapshot: a reachable path with a
    /// stale dashboard is not proof the server answered. Writes use `canWrite`
    /// instead, which deliberately ignores freshness.
    var isServerConnected: Bool {
        guard let repository = cachedServices?.dashboardRepository else { return false }
        return repository.canWrite && repository.isFresh
    }

    func accessToken() -> String? {
        if let cachedToken { return cachedToken }
        let token = try? keychain.readString(account: tokenAccount)
        if let token, !token.isEmpty { cachedToken = token }
        return token
    }

    /// The account session has no bearer token to fingerprint the cached
    /// profile with. Server + username is the stable, non-secret identity the
    /// account APIs use, so a profile cached for one username is never shown
    /// to another.
    private var accountCredentialFingerprint: String {
        "account-session:" + (UserDefaults.standard.string(forKey: accountUsernameDefaultsKey) ?? "unknown")
    }

    func restoreSession() async {
        let epoch = authenticationEpoch
        authMode = UserDefaults.standard.string(forKey: authModeDefaultsKey)
            .flatMap(AuthMode.init(rawValue:)) ?? .oauth
        guard let serverValue = UserDefaults.standard.string(forKey: serverDefaultsKey),
              let url = URL(string: serverValue) else {
            route = .signedOut; return
        }
        if authMode == .account {
            await restoreAccountSession(serverURL: url, epoch: epoch)
            return
        }
        // Read the credential directly, not through accessToken(), so a
        // keychain that is locked or temporarily inaccessible is reported as
        // such. Treating that failure as "no saved session" showed the login
        // screen to a signed-in account with no explanation.
        let storedToken: String?
        do {
            let account = tokenAccount
            storedToken = try await Task.detached(priority: .userInitiated) {
                try KeychainStore().readString(account: account)
            }.value
        } catch {
            guard epoch == authenticationEpoch else { return }
            authError = String(localized: "无法读取保存的登录凭据，请稍后重试。")
            route = .signedOut
            return
        }
        guard epoch == authenticationEpoch else { return }
        guard let token = storedToken, !token.isEmpty else {
            route = .signedOut; return
        }
        cachedToken = token
        serverURL = url
        // OAuth mode is exclusive: a leftover account cookie must not become
        // a fallback identity when the bearer is rejected.
        APIClient.clearAccountCookies(for: url)
        if let profile = restoration.profile(server: url, token: token) {
            isRestoringProfile = true
            me = profile
            isRestoringProfile = false
            chatSelection = persistableSelection(restoration.selection(in: .init(serverURL: url, accountID: profile.userId)))
            if let services = makeV2Services() { await services.restoreCache(selection: chatSelection) }
        }
        guard epoch == authenticationEpoch else { return }
        // Only local reads precede the first page. No HTTP response is needed to
        // display the saved navigation and durable session content.
        route = .signedIn
        startDashboardUpdates()
        beginAccountSynchronization()
    }

    /// Cold-launch restore for an account session. There is no bearer token:
    /// the HttpOnly cookie in the shared jar is the credential, and
    /// `/web/auth/me` confirms it before any cached content is trusted for
    /// writes. A missing cookie means the session cannot be restored; a
    /// network failure keeps the cached profile and surfaces the offline
    /// banner instead of signing out.
    private func restoreAccountSession(serverURL url: URL, epoch: UUID) async {
        accountUsername = UserDefaults.standard.string(forKey: accountUsernameDefaultsKey)
        guard APIClient.hasAccountCookie(for: url) else {
            discardAccountSessionDefaults()
            route = .signedOut
            return
        }
        serverURL = url
        if let profile = restoration.profile(server: url, token: accountCredentialFingerprint) {
            isRestoringProfile = true
            me = profile
            isRestoringProfile = false
            chatSelection = persistableSelection(restoration.selection(in: .init(serverURL: url, accountID: profile.userId)))
            if let services = makeV2Services() { await services.restoreCache(selection: chatSelection) }
        }
        guard epoch == authenticationEpoch else { return }
        route = .signedIn
        startDashboardUpdates()
        beginAccountSynchronization()
    }

    private func discardAccountSessionDefaults() {
        UserDefaults.standard.removeObject(forKey: authModeDefaultsKey)
        UserDefaults.standard.removeObject(forKey: accountUsernameDefaultsKey)
        authMode = .oauth
        accountUsername = nil
    }

    func retryServerConnection() async {
        beginAccountSynchronization(force: true)
        await accountSyncTask?.value
    }

    private func beginAccountSynchronization(force: Bool = false) {
        guard !isInBackground, route == .signedIn, let serverURL else { return }
        let token = accessToken()
        guard authMode == .account || (token?.isEmpty == false) else { return }
        if accountSyncTask != nil && !force { return }
        accountSyncTask?.cancel()
        let id = UUID(); accountSyncID = id
        let epoch = authenticationEpoch
        isRetryingServerConnection = true
        accountSyncTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if accountSyncID == id { accountSyncTask = nil; isRetryingServerConnection = false }
            }
            var attempt = 0
            while !Task.isCancelled, authenticationEpoch == epoch, !isInBackground {
                do {
                    let profile: AuthMe
                    if authMode == .account {
                        let account = try await APIClient(serverURL: serverURL).accountMe()
                        if accountUsername != account.username {
                            accountUsername = account.username
                            UserDefaults.standard.set(account.username, forKey: accountUsernameDefaultsKey)
                        }
                        profile = account.authMe
                    } else {
                        guard let token else { return }
                        profile = try await APIClient(serverURL: serverURL).me(token: token)
                    }
                    guard !Task.isCancelled, authenticationEpoch == epoch, accountSyncID == id else { return }
                    let accountChanged = me?.userId != profile.userId
                    if accountChanged {
                        chatSelection = persistableSelection(restoration.selection(in: .init(serverURL: serverURL, accountID: profile.userId)))
                    }
                    me = profile
                    if accountChanged, let services = makeV2Services() { await services.restoreCache(selection: chatSelection) }
                    guard !Task.isCancelled, authenticationEpoch == epoch else { return }
                    restoreConnectionError = nil
                    startDashboardUpdates()
                    await refreshDashboard()
                    return
                } catch {
                    guard !Task.isCancelled, authenticationEpoch == epoch, accountSyncID == id else { return }
                    if isAuthenticationFailure(error) {
                        handleSessionExpired(error); return
                    }
                    restoreConnectionError = error.localizedDescription
                    // A transport failure retains the profile, route and cache.
                    // Backoff performs reads only; pending sends are never replayed.
                    do { try await Task.sleep(for: .seconds(min(5 * (1 << min(attempt, 3)), 30))) } catch { return }
                    attempt += 1
                }
            }
        }
    }

    func returnToLogin() {
        signOut()
    }

    func checkServer(_ value: String) async -> URL? {
        authError = nil; authNeedsLocalNetworkSettings = false
        isWorking = true
        defer { isWorking = false }
        do {
            let url = try URL.agentsServer(from: value)
            try await LocalNetworkAccess.prepare(for: url)
            try Task.checkCancellation()
            let client = APIClient(serverURL: url)
            _ = try await client.health()
            _ = try await client.authConfig()
            try Task.checkCancellation()
            return url
        } catch {
            if Task.isCancelled { return nil }
            authNeedsLocalNetworkSettings = error is LocalNetworkAccessError
            authError = error.localizedDescription
            return nil
        }
    }

    /// Username/password sign-in against the Web account API. The login
    /// response only sets the HttpOnly cookie; `/web/auth/me` must confirm it
    /// before anything is persisted, so a cookie the server immediately
    /// rejects never becomes a saved session.
    ///
    /// Errors are rethrown to the form so it can show the lock countdown or
    /// credential message; network failures stay `URLError`s and callers must
    /// not treat them as an expired session.
    @discardableResult
    func signInWithAccount(serverURL: URL, username: String, password: String) async throws -> AccountUser {
        authError = nil
        authNeedsLocalNetworkSettings = false
        isWorking = true
        defer { isWorking = false }

        let normalized = serverURL.normalizedServerURL()
        try await LocalNetworkAccess.prepare(for: normalized)
        try Task.checkCancellation()

        let client = APIClient(serverURL: normalized)
        do {
            // A fresh sign-in must never inherit an older account's cookie;
            // the identity check below then compares against a clean jar.
            APIClient.clearAccountCookies(for: normalized)
            let signedIn = try await client.accountLogin(username: username, password: password)
            let account = try await client.accountMe()
            try Task.checkCancellation()
            // `/web/auth/me` is the authority. If it resolves to a different
            // user than the login response, the cookie jar held a stale
            // session that login did not replace; never keep that identity.
            guard account.id == signedIn.id else {
                APIClient.clearAccountCookies(for: normalized)
                throw AccountSignInError.sessionIdentityMismatch
            }
            // The iOS client has no forced password-change screen. Refusing
            // the session is safer than letting a temporary password drive a
            // signed-in app the server will keep restricting.
            guard !account.needsPasswordChange else {
                APIClient.clearAccountCookies(for: normalized)
                throw AccountSignInError.mustChangePassword
            }
            saveAccountSession(serverURL: normalized, username: account.username)
            self.serverURL = normalized
            me = account.authMe
            route = .signedIn
            await refreshDashboard()
            startDashboardUpdates()
            return account
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if let failure = error as? AccountAuthError, failure.isSessionExpired {
                APIClient.clearAccountCookies(for: normalized)
            }
            throw error
        }
    }

    private func saveAccountSession(serverURL: URL, username: String) {
        // The account session never uses the legacy bearer. Delete it so a
        // stale OAuth token cannot authenticate as the previous identity.
        try? keychain.delete(account: tokenAccount)
        cachedToken = nil
        UserDefaults.standard.set(serverURL.absoluteString, forKey: serverDefaultsKey)
        UserDefaults.standard.set(AuthMode.account.rawValue, forKey: authModeDefaultsKey)
        UserDefaults.standard.set(username, forKey: accountUsernameDefaultsKey)
        authMode = .account
        accountUsername = username
        authenticationEpoch = UUID(); accountSyncID = UUID()
        accountSyncTask?.cancel(); accountSyncTask = nil; isRetryingServerConnection = false
        restoreConnectionError = nil
    }

    func login(serverURL: URL, email: String, password: String) async {
        authError = nil
        isWorking = true
        defer { isWorking = false }
        do {
            let client = APIClient(serverURL: serverURL)
            let auth = try await client.login(email: email, password: password)
            let profile = try await client.me(token: auth.accessToken)
            try Task.checkCancellation()
            try saveSession(serverURL: serverURL, token: auth.accessToken)
            self.serverURL = serverURL
            me = profile
            route = .signedIn
            await refreshDashboard()
            startDashboardUpdates()
        } catch {
            authError = error.localizedDescription
        }
    }

    func verifyPasswordLogin(serverURL: URL, email: String, password: String) async -> AuthResponse? {
        authError = nil
        isWorking = true
        defer { isWorking = false }
        do {
            let client = APIClient(serverURL: serverURL)
            return try await client.login(email: email, password: password)
        } catch {
            authError = error.localizedDescription
            return nil
        }
    }

    func completePasswordLogin(serverURL: URL, auth: AuthResponse, showSignedInRoute: Bool = true) async {
        authError = nil
        isWorking = true
        defer { isWorking = false }
        do {
            let client = APIClient(serverURL: serverURL)
            let profile = try await client.me(token: auth.accessToken)
            try Task.checkCancellation()
            try saveSession(serverURL: serverURL, token: auth.accessToken)
            self.serverURL = serverURL
            me = profile
            if showSignedInRoute {
                route = .signedIn
                await refreshDashboard()
                startDashboardUpdates()
            }
        } catch {
            authError = error.localizedDescription
        }
    }

    func completeOAuthLogin(serverURL: URL, token: OAuthTokenResponse, showSignedInRoute: Bool = true) async {
        authError = nil
        isWorking = true
        defer { isWorking = false }
        do {
            let client = APIClient(serverURL: serverURL)
            let profile = try await client.me(token: token.accessToken)
            try Task.checkCancellation()
            try saveSession(serverURL: serverURL, token: token.accessToken)
            self.serverURL = serverURL
            me = profile
            if showSignedInRoute {
                route = .signedIn
                await refreshDashboard()
                startDashboardUpdates()
            }
        } catch {
            if !Task.isCancelled { authError = error.localizedDescription }
        }
    }

    func requestMobileLogin(payload: MobileLoginPayload) async -> Bool {
        authError = nil; authNeedsLocalNetworkSettings = false
        isWorking = true
        defer { isWorking = false }
        do {
            let serverURL = try URL.agentsServer(from: payload.webUrl)
            try await LocalNetworkAccess.prepare(for: serverURL)
            try Task.checkCancellation()
            let client = APIClient(serverURL: serverURL)
            _ = try await client.requestMobileLogin(
                payload: payload,
                deviceName: currentDeviceName(),
            )
            try Task.checkCancellation()
            self.serverURL = serverURL
            return true
        } catch {
            if Task.isCancelled { return false }
            authNeedsLocalNetworkSettings = error is LocalNetworkAccessError
            authError = error.localizedDescription
            return false
        }
    }

    func mobileLoginStatus(payload: MobileLoginPayload) async -> MobileLoginStatusResponse? {
        authError = nil
        do {
            let serverURL = try URL.agentsServer(from: payload.webUrl)
            let client = APIClient(serverURL: serverURL)
            return try await client.mobileLoginStatus(payload: payload)
        } catch {
            authError = error.localizedDescription
            return nil
        }
    }

    func exchangeMobileLogin(payload: MobileLoginPayload, showSignedInRoute: Bool = true) async {
        authError = nil
        isWorking = true
        defer { isWorking = false }
        do {
            let serverURL = try URL.agentsServer(from: payload.webUrl)
            let client = APIClient(serverURL: serverURL)
            let exchange = try await client.exchangeMobileLogin(payload: payload)
            let profile = try await client.me(token: exchange.auth.accessToken)
            try Task.checkCancellation()
            try saveSession(serverURL: serverURL, token: exchange.auth.accessToken)
            self.serverURL = serverURL
            me = profile
            if showSignedInRoute {
                route = .signedIn
                await refreshDashboard()
                startDashboardUpdates()
            }
        } catch {
            authError = error.localizedDescription
        }
    }

    func refreshDashboardIfStale(minimumInterval: TimeInterval = 1.5) async {
        if isDashboardLoading { return }
        if let lastDashboardRefreshAt,
           Date().timeIntervalSince(lastDashboardRefreshAt) < minimumInterval
        {
            return
        }
        await refreshDashboard()
    }

    func refreshDashboard() async {
        guard let services = makeV2Services() else { return }
        await services.dashboardRepository.refresh()
        if cachedServices === services { lastDashboardRefreshAt = Date() }
    }

    private func syncDashboard(_ services: V2ClientServices) {
        guard cachedServices === services else { return }
        let repository = services.dashboardRepository
        // Each tracked write invalidates every view reading that property; only publish real changes.
        if connectors != repository.connectors { connectors = repository.connectors }
        if projects != repository.projects { projects = repository.projects }
        if sessions != repository.sessions { sessions = repository.sessions }
        if isDashboardLoading != repository.isLoading { isDashboardLoading = repository.isLoading }
        if hasLoadedConnectors != repository.hasLoaded { hasLoadedConnectors = repository.hasLoaded }
        if hasLoadedSessions != repository.hasLoaded { hasLoadedSessions = repository.hasLoaded }
        if dashboardError != repository.error { dashboardError = repository.error }
        if connectorsError != repository.error { connectorsError = repository.error }
        if sessionsError != repository.error { sessionsError = repository.error }
        services.sessionReads.setActive(!isInBackground)
        // Dashboard staleness is not an offline device. Passing a synthetic
        // offline status here stopped read receipts — and made every write
        // path that shares this projection believe the server was unreachable
        // — until a snapshot happened to arrive. Read receipts only need the
        // real path state (and they are retried when it recovers).
        services.sessionReads.updateConnectivity(services.connectivity.status)
        services.sessionRepository.applyMetadata(sessions)
        services.updateAgentConnections()
        if repository.hasLoaded {
            services.newSession.updateProjects(projects)
            services.newSession.updateConnectors(connectors)
        }
    }

    /// Opens the dashboard WebSocket and continuously replaces the global Connector and Session projections.
    func startDashboardUpdates() {
        guard dashboardUpdatesTask == nil, !isInBackground, route == .signedIn else { return }
        guard let services = makeV2Services() else { return }
        guard services.connectivity.status.availability != .offline else { return }

        let id = UUID()
        dashboardUpdatesID = id
        dashboardUpdatesTask = Task { [weak self] in
            guard let self else { return }
            await receiveDashboardUpdates(services: services, id: id)
        }
    }

    func renameSession(sessionId: V2SessionID, title: String) async -> Bool {
        sessionActionError = nil
        guard let services = makeV2Services() else {
            sessionActionError = String(localized: "The signed-in server is unavailable.")
            return false
        }
        do {
            let updated = try await services.dashboard.renameSession(sessionId: sessionId, title: title)
            guard cachedServices === services else { return false }
            updateSession(updated)
            return true
        } catch {
            sessionActionError = error.localizedDescription
            return false
        }
    }

    func setVisibleSession(_ sessionId: V2SessionID?) {
        guard route == .signedIn else { return }
        visibleSessionID = sessionId
        makeV2Services()?.sessionReads.setVisibleSession(sessionId?.hasPrefix("local:") == true ? nil : sessionId)
    }

    func setSessionPinned(sessionId: V2SessionID, pinned: Bool) async -> Bool {
        sessionActionError = nil
        guard let services = makeV2Services() else {
            sessionActionError = String(localized: "The signed-in server is unavailable.")
            return false
        }
        do {
            let updated = try await services.dashboard.setSessionPinned(sessionId: sessionId, pinned: pinned)
            guard cachedServices === services else { return false }
            updateSession(updated)
            return true
        } catch {
            sessionActionError = error.localizedDescription
            return false
        }
    }

    /// Stops the terminal running one conversation on its connector. The
    /// transcript stays; the next message reopens it.
    func closeSessionTerminal(sessionId: V2SessionID) async -> Bool {
        sessionActionError = nil
        guard let services = makeV2Services() else {
            sessionActionError = String(localized: "The signed-in server is unavailable.")
            return false
        }
        do {
            try await services.sessionRepository.closeOnComputer(sessionId: sessionId)
            return true
        } catch {
            sessionActionError = error.localizedDescription
            return false
        }
    }

    func setSessionArchived(sessionId: V2SessionID, archived: Bool) async -> Bool {
        await setSessionsArchived(sessionIds: [sessionId], archived: archived)
    }

    func setSessionsArchived(sessionIds: [V2SessionID], archived: Bool) async -> Bool {
        sessionActionError = nil
        guard let services = makeV2Services() else {
            sessionActionError = String(localized: "The signed-in server is unavailable.")
            return false
        }
        do {
            let updatedSessions = if archived {
                try await services.dashboard.archive(sessionIds: sessionIds)
            } else {
                try await services.dashboard.unarchive(sessionIds: sessionIds)
            }
            guard cachedServices === services else { return false }
            for updated in updatedSessions {
                updateSession(updated)
            }
            return true
        } catch {
            sessionActionError = error.localizedDescription
            return false
        }
    }

    func dismissSessionActionError() {
        sessionActionError = nil
    }

    /// Performs authenticated network I/O and refreshes the current account profile.
    func refreshAccount() async -> Bool {
        guard !isAccountWorking else { return false }
        accountError = nil
        isAccountWorking = true
        defer { isAccountWorking = false }
        do {
            if authMode == .account, let serverURL {
                let account = try await APIClient(serverURL: serverURL).accountMe()
                accountUsername = account.username
                UserDefaults.standard.set(account.username, forKey: accountUsernameDefaultsKey)
                me = account.authMe
                return true
            }
            guard let services = makeV2Services() else {
                accountError = String(localized: "The signed-in server is unavailable.")
                return false
            }
            let profile = try await services.account.profile()
            guard cachedServices === services else { return false }
            me = profile
            return true
        } catch {
            if isAuthenticationFailure(error) {
                handleSessionExpired(error)
                return false
            }
            accountError = error.localizedDescription
            return false
        }
    }

    /// Performs authenticated network I/O and replaces the stored account avatar.
    func updateAccountAvatar(dataURL: String) async -> Bool {
        guard !isAccountWorking else { return false }
        accountError = nil
        guard let services = makeV2Services() else {
            accountError = String(localized: "The signed-in server is unavailable.")
            return false
        }
        isAccountWorking = true
        defer { isAccountWorking = false }
        do {
            let profile = try await services.account.updateAvatar(dataURL: dataURL)
            guard cachedServices === services else { return false }
            me = profile
            return true
        } catch {
            accountError = error.localizedDescription
            return false
        }
    }

    /// Performs authenticated network I/O and removes the stored account avatar.
    func clearAccountAvatar() async -> Bool {
        guard !isAccountWorking else { return false }
        accountError = nil
        guard let services = makeV2Services() else {
            accountError = String(localized: "The signed-in server is unavailable.")
            return false
        }
        isAccountWorking = true
        defer { isAccountWorking = false }
        do {
            let profile = try await services.account.clearAvatar()
            guard cachedServices === services else { return false }
            me = profile
            return true
        } catch {
            accountError = error.localizedDescription
            return false
        }
    }

    /// Performs authenticated network I/O and changes the current account password.
    func changeAccountPassword(newPassword: String, confirmation: String) async -> Bool {
        guard !isAccountWorking else { return false }
        accountError = nil
        guard let services = makeV2Services() else {
            accountError = String(localized: "The signed-in server is unavailable.")
            return false
        }
        isAccountWorking = true
        defer { isAccountWorking = false }
        do {
            try await services.account.changePassword(
                newPassword: newPassword,
                confirmation: confirmation
            )
            return true
        } catch {
            accountError = error.localizedDescription
            return false
        }
    }

    func accountAuthConfig() async throws -> AuthConfig {
        guard let services = makeV2Services() else {
            throw APIClientError.invalidServerURL
        }
        return try await services.account.authConfig()
    }

    func updateAccountProfile(displayName: String) async throws {
        guard let services = makeV2Services() else {
            throw APIClientError.invalidServerURL
        }
        let profile = try await services.account.updateProfile(displayName: displayName)
        guard cachedServices === services else { throw CancellationError() }
        me = profile
    }

    func sendAccountEmailCode(email: String) async throws -> V2EmailCodeResponse {
        guard let services = makeV2Services() else {
            throw APIClientError.invalidServerURL
        }
        return try await services.account.sendEmailCode(email: email)
    }

    func bindAccountEmail(email: String, code: String?) async throws {
        guard let services = makeV2Services() else {
            throw APIClientError.invalidServerURL
        }
        let profile = try await services.account.bindEmail(email: email, code: code)
        guard cachedServices === services else { throw CancellationError() }
        me = profile
    }

    func dismissAccountError() {
        accountError = nil
    }

    /// Creates durable connector credentials for a new device pairing attempt.
    func createDevicePairing(name: String) async throws -> V2ConnectorCreateResponse {
        guard let services = makeV2Services() else {
            throw V2BusinessError.signedInServerUnavailable
        }
        let response = try await services.devicePairing.createDevice(name: name)
        guard cachedServices === services else { throw CancellationError() }
        updateConnector(response.connector)
        return response
    }

    /// Claims a one-time code and updates the in-memory dashboard projection.
    func claimDevicePairing(
        code: String,
        name: String,
        connectorId: V2ConnectorID,
        connectorToken: String
    ) async throws -> V2Connector {
        guard let services = makeV2Services(), let serverURL else {
            throw V2BusinessError.signedInServerUnavailable
        }
        let connector = try await services.devicePairing.claimPairing(
            code: code,
            name: name,
            serverURL: serverURL,
            connectorId: connectorId,
            connectorToken: connectorToken
        )
        guard cachedServices === services else { throw CancellationError() }
        updateConnector(connector)
        return connector
    }

    /// Reads effective connector presence while a pairing flow waits for the device.
    func devicePairingConnector(connectorId: V2ConnectorID) async throws -> V2Connector {
        guard let services = makeV2Services() else {
            throw V2BusinessError.signedInServerUnavailable
        }
        let connector = try await services.devicePairing.connector(connectorId: connectorId)
        guard cachedServices === services else { throw CancellationError() }
        updateConnector(connector)
        return connector
    }

    /// Requests fresh Agent discovery from an online paired device.
    func discoverDevicePairingRuntimes(connectorId: V2ConnectorID) async throws -> [V2DeviceRuntime] {
        guard let services = makeV2Services() else {
            throw V2BusinessError.signedInServerUnavailable
        }
        return try await services.devicePairing.discoverRuntimes(connectorId: connectorId)
    }

    func devicePairingRuntimeConfigSchema(runtime: V2DeviceRuntime) throws -> V2RuntimeConfigSchema {
        guard let services = makeV2Services() else {
            throw V2BusinessError.signedInServerUnavailable
        }
        return try services.deviceManagement.configSchema(runtime: runtime)
    }

    /// Performs authenticated network I/O to save configuration and start a paired runtime.
    func configureAndStartDevicePairingRuntime(
        connectorId: V2ConnectorID,
        runtimeId: V2RuntimeID,
        config: [String: JSONValue]
    ) async throws -> V2DeviceRuntime {
        guard let services = makeV2Services() else {
            throw V2BusinessError.signedInServerUnavailable
        }
        return try await services.deviceManagement.configureAndStartRuntime(
            connectorId: connectorId,
            runtimeId: runtimeId,
            config: config
        )
    }

    var deviceManagementService: V2DeviceManagementService? {
        makeV2Services()?.deviceManagement
    }

    var workspaceFilesService: V2WorkspaceFilesService? {
        makeV2Services()?.workspaceFiles
    }

    /// Model provider management and device gateway control.
    var modelProviderService: V2ModelProviderService? {
        makeV2Services()?.modelProviders
    }

    func updateSession(_ updated: V2SessionMeta) {
        cachedServices?.dashboardRepository.upsert([updated])
    }

    func updateConnector(_ updated: V2Connector) {
        cachedServices?.dashboardRepository.upsertConnector(updated)
    }

    func removeConnector(connectorId: V2ConnectorID) {
        cachedServices?.sessionRepository.remove(sessionIds: sessions.filter { $0.connectorId == connectorId }.map(\.id))
        cachedServices?.dashboardRepository.removeConnector(connectorId)
    }

    func updateSessions(_ updated: [V2SessionMeta]) {
        cachedServices?.dashboardRepository.upsert(updated)
    }

    func signOut(showSignedOutRoute: Bool = true) {
        do {
            try signOutAndDeleteCredentials(showSignedOutRoute: showSignedOutRoute)
        } catch {
            authError = error.localizedDescription
        }
    }

    /// Signs out through the server first (account sessions only) so the
    /// session is revoked rather than left to expire, then clears every local
    /// credential and cached page. A failed request must never trap the person
    /// in a signed-in shell.
    func signOutAndLogout() async {
        isAccountWorking = true
        defer { isAccountWorking = false }
        if authMode == .account, let serverURL {
            await APIClient(serverURL: serverURL).logout()
        }
        signOut()
    }

    /// Deletes the persisted access token before clearing all authenticated in-memory state.
    func signOutAndDeleteCredentials(showSignedOutRoute: Bool = true) throws {
        dashboardUpdatesTask?.cancel()
        dashboardUpdatesTask = nil
        // A Keychain that refuses deletion must not keep the session alive in
        // memory. Throwing here used to skip the whole teardown, leaving a
        // signed-in UI whose every request failed with 401 and no way out.
        var deletionError: Error?
        do { try keychain.delete(account: tokenAccount) }
        catch { deletionError = error }
        cachedToken = nil
        // Account sessions hold no Keychain item; the HttpOnly cookie is the
        // credential and must not survive sign-out or a 401 teardown.
        if let serverURL { APIClient.clearAccountCookies(for: serverURL) }
        discardAccountSessionDefaults()
        authenticationEpoch = UUID(); accountSyncID = UUID()
        accountSyncTask?.cancel(); accountSyncTask = nil; isRetryingServerConnection = false
        restoration.clear(scope: cachedServices?.scope)
        cachedServices?.shutdown(removingCache: true)
        cachedServices = nil
        cachedServicesTokenProvider?.update(nil)
        cachedServicesTokenProvider = nil
        cachedServicesUsesAccountCookie = false
        chatSelection = .newSession; restoreConnectionError = nil
        visibleSessionID = nil
        me = nil
        serverURL = nil
        connectors = []
        sessions = []
        projects = []
        isDashboardLoading = false
        hasLoadedConnectors = false
        hasLoadedSessions = false
        lastDashboardRefreshAt = nil
        dashboardError = nil
        sessionsError = nil
        connectorsError = nil
        sessionActionError = nil
        isAccountWorking = false
        accountError = nil
        authError = nil
        if showSignedOutRoute {
            route = .signedOut
        }
        if let deletionError { throw deletionError }
    }

    func showSignedOutRoute() {
        route = .signedOut
    }

    func showSignedInRoute() async {
        route = .signedIn
        await refreshDashboard()
        startDashboardUpdates()
    }

    func activateSignedInRoute() {
        route = .signedIn
        Task {
            await refreshDashboard()
            startDashboardUpdates()
        }
    }

    /// Receives server-pushed dashboard snapshots and reconnects after transient failures.
    private func receiveDashboardUpdates(services: V2ClientServices, id: UUID) async {
        // Every exit path, including non-retryable failures, must release the
        // slot so a later connectivity recovery can reconnect.
        defer {
            if dashboardUpdatesID == id { dashboardUpdatesTask = nil }
        }
        var attempt = 0
        while !Task.isCancelled {
            do {
                let updates = try await services.dashboard.updates(clientId: dashboardClientId)
                for try await snapshot in updates {
                    if Task.isCancelled || cachedServices !== services { return }
                    attempt = 0
                    applyDashboardSnapshot(snapshot)
                }
            } catch {
                if Task.isCancelled { return }
                let failure = V2ClientFailure(error)
                guard cachedServices === services else { return }
                dashboardError = failure.message
                if isAuthenticationFailure(error) {
                    // The session expired or was revoked elsewhere. The socket
                    // used to just stop, leaving a UI that still looked
                    // connected but could not send anything.
                    handleSessionExpired(error)
                    return
                }
                // Any other failure is retried with backoff. Returning here
                // froze the session/device lists until the app was relaunched.
            }

            do {
                try await Task.sleep(for: .seconds(min(1 << min(attempt, 4), 15)))
                attempt += 1
            } catch {
                return
            }
        }
    }

    private func applyDashboardSnapshot(_ snapshot: V2DashboardSnapshot) {
        cachedServices?.dashboardRepository.apply(snapshot)
    }

    private func isAuthenticationFailure(_ error: Error) -> Bool {
        if case let APIClientError.server(status, _) = error { return status == 401 }
        // The Web account API throws a typed error; a 401 there means the
        // HttpOnly session expired or was revoked. Network failures stay
        // URLErrors and must keep the cached session for offline use.
        if let account = error as? AccountAuthError { return account.isSessionExpired }
        // V2 endpoints answer through HTTPError, not APIClientError. Mapping
        // through V2ClientFailure keeps both transports on one 401-only rule;
        // 403 is an authorization decision and never signs the account out.
        return V2ClientFailure(error).kind == .authentication
    }

    /// Clears local credentials and returns to the login screen. Account
    /// sessions get a stable expired-session message; OAuth keeps the server's
    /// description. Network failures never reach here.
    private func handleSessionExpired(_ error: Error) {
        let wasAccountSession = authMode == .account
        signOut()
        authError = wasAccountSession
            ? String(localized: "登录已过期，请重新登录。")
            : error.localizedDescription
    }

    var sessionRepository: V2SessionRepository? { makeV2Services()?.sessionRepository }
    var nativeChatServices: V2ClientServices? { makeV2Services() }

    func sessionModel(id: V2SessionID) -> V2SessionModel? { sessionRepository?.session(id: id) }

    func setAppInBackground(_ background: Bool) {
        guard isInBackground != background else { return }
        isInBackground = background
        cachedServices?.sessionReads.setActive(!background)
        cachedServices?.agentSetup.setActive(!background)
        if background {
            cachedServices?.streamCoordinator.setActive(false)
            accountSyncID = UUID(); accountSyncTask?.cancel(); accountSyncTask = nil; isRetryingServerConnection = false
            if let services = cachedServices { Task { await services.flushCache() } }
            dashboardUpdatesTask?.cancel()
            dashboardUpdatesTask = nil
            cachedServices?.sessionRepository.suspend()
        } else {
            // Restart the shared transport before reattaching session
            // observers. Both previously ran in separate scene callbacks,
            // so a session could subscribe while the transport was suspended.
            cachedServices?.streamCoordinator.setActive(true)
            cachedServices?.sessionRepository.resume()
            startDashboardUpdates()
            beginAccountSynchronization()
        }
    }

    private func makeV2Services() -> V2ClientServices? {
        guard
            let serverURL,
            let accountID = me?.userId
        else {
            return nil
        }
        let token = accessToken()
        let isAccountSession = authMode == .account
        guard isAccountSession || (token?.isEmpty == false) else {
            return nil
        }
        let scope = V2ClientScope(serverURL: serverURL, accountID: accountID)
        if let cachedServices, cachedServices.scope == scope,
           cachedServicesUsesAccountCookie == isAccountSession {
            if let provider = cachedServicesTokenProvider {
                provider.update(token)
            }
            return cachedServices
        }
        dashboardUpdatesTask?.cancel()
        dashboardUpdatesTask = nil
        isDashboardLoading = false
        cachedServicesTokenProvider?.update(nil)
        cachedServices?.shutdown()
        let tokenProvider: any AuthTokenProvider
        if isAccountSession {
            // Cookies authenticate the request; no Authorization header is
            // attached, and no Keychain token exists to update.
            tokenProvider = AccountCookieAuthTokenProvider()
            cachedServicesTokenProvider = nil
        } else {
            guard let token, !token.isEmpty else { return nil }
            let mutableProvider = MutableAuthTokenProvider(token: token)
            tokenProvider = mutableProvider
            cachedServicesTokenProvider = mutableProvider
        }
        let api = V2APIClient(
            serverURL: serverURL,
            tokenProvider: tokenProvider
        )
        let services = V2ClientServices(api: api, accountID: accountID)
        cachedServices = services
        cachedServicesUsesAccountCookie = isAccountSession
        // The unified stream has no request the person can retry: a 401 on
        // the socket means this credential is gone. Sign out instead of
        // leaving a page that still looks connected but can never receive
        // another frame. A 403 keeps the session and is shown in place.
        services.streamCoordinator.onAuthenticationFailure = { [weak self, weak services] error in
            guard let self, let services, self.cachedServices === services else { return }
            self.handleSessionExpired(error)
        }
        services.dashboardRepository.reconcile = { [weak services] in services?.sessionReads.ingest($0) ?? $0 }
        services.dashboardRepository.onChange = { [weak self, weak services] in
            guard let services else { return }
            self?.syncDashboard(services)
        }
        services.onSelectPage = { [weak self] selection in self?.chatSelection = selection }
        services.onCreationBound = { [weak self] localID, serverID in
            if self?.chatSelection == .session(localID) { self?.chatSelection = .session(serverID) }
        }
        syncDashboard(services)
        services.agentSetup.onOnline = { [weak services] connector in services?.dashboardRepository.upsertConnector(connector) }
        services.agentSetup.setActive(!isInBackground)
        services.sessionReads.setActive(!isInBackground)
        services.sessionReads.onChange = { [weak self, weak services] id in
            guard let self, let services, self.cachedServices === services,
                  let index = self.sessions.firstIndex(where: { $0.id == id }) else { return }
            let updated = services.sessionReads.project(self.sessions[index])
            if self.sessions[index] != updated {
                services.dashboardRepository.upsert([updated])
            }
        }
        services.sessionReads.setVisibleSession(visibleSessionID?.hasPrefix("local:") == true ? nil : visibleSessionID)
        if isInBackground {
            services.streamCoordinator.setActive(false)
            services.sessionRepository.suspend()
        }
        services.onConnectivityChange = { [weak self, weak services] status in
            guard let self, let services, self.cachedServices === services else { return }
            if status.availability == .offline {
                self.dashboardUpdatesTask?.cancel()
                self.dashboardUpdatesTask = nil
                self.lastConnectivityRecovery = nil
            } else {
                self.startDashboardUpdates()
                // A cellular path flaps between unsatisfied and satisfied for a
                // second or two around radio transitions. Each "recovery" used
                // to re-run the whole account sync (auth/me, announcement, a
                // full dashboard refresh) while an error was pending, which is
                // what made the app feel like it was synchronizing forever.
                let now = Date()
                if let last = self.lastConnectivityRecovery, now.timeIntervalSince(last) < 30 { return }
                self.lastConnectivityRecovery = now
                if self.restoreConnectionError != nil { self.beginAccountSynchronization(force: true) }
            }
        }
        return services
    }

    private func saveSession(serverURL: URL, token: String) throws {
        // A failed Keychain write must not replace the saved server or invalidate
        // the existing session. Commit in-memory/defaults changes only on success.
        try keychain.saveString(token, account: tokenAccount)
        cachedToken = token
        // An OAuth login must not inherit an old account cookie: the server
        // would fall back to it whenever the Bearer token is rejected.
        APIClient.clearAccountCookies(for: serverURL)
        UserDefaults.standard.set(AuthMode.oauth.rawValue, forKey: authModeDefaultsKey)
        UserDefaults.standard.removeObject(forKey: accountUsernameDefaultsKey)
        authMode = .oauth
        accountUsername = nil
        // A re-login with an unchanged profile must still bind the saved profile
        // to the new credential fingerprint, since `me` will not change.
        if let me { restoration.save(profile: me, server: serverURL, token: token) }
        authenticationEpoch = UUID(); accountSyncID = UUID()
        accountSyncTask?.cancel(); accountSyncTask = nil; isRetryingServerConnection = false
        restoreConnectionError = nil
        UserDefaults.standard.set(serverURL.absoluteString, forKey: serverDefaultsKey)
    }

    private func currentDeviceName() -> String {
        #if os(iOS)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? "My Claude iOS"
        #endif
    }
}
