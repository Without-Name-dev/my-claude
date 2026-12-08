import SwiftUI

struct ServiceEntryView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    @State private var showsPrivacyPolicy = false
    @State private var showsConnectorGuide = false
    /// AppState persists the last server after a successful sign-in under this
    /// key. Reading it here tells a returning device which server it used
    /// without introducing a second source of truth.
    @AppStorage("agentsAnywhere.serverURL") private var lastServerURL = ""
    /// Account sign-in is the primary path; browser OAuth stays available for
    /// servers and accounts that have not moved to account sessions yet.
    var onAccountLogin: () -> Void = {}
    var onManualLogin: () -> Void = {}

    var body: some View {
        NavigationStack {
            AuthWelcomeLayout {
                VStack(spacing: 18) {
                    AuthBrandLockup()

                    Text(String(localized: "Run Claude Code on your computer. Follow and reply from this iPhone."))
                        .font(.footnote)
                        .foregroundStyle(AppTheme.secondaryText(colorScheme))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 340)

                    VStack(spacing: 10) {
                        AuthPrimaryButton(title: String(localized: "Sign in with account"), systemImage: "person.crop.circle") {
                            onAccountLogin()
                        }

                        AuthGlassButton(String(localized: "Browser sign-in (OAuth, compatible)"), systemImage: "safari") {
                            onManualLogin()
                        }

                        if let host = lastServerHost {
                            HStack(spacing: 6) {
                                AppSymbol(systemName: "clock.arrow.circlepath", size: 12)
                                Text(String(localized: "Last used server"))
                                Text(host)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText(colorScheme))
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .frame(maxWidth: 340)

                    connectorGuide

                    if let error = appState.authError {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            AppSymbol(systemName: "exclamationmark.circle.fill", size: 13)
                            Text(error)
                        }
                        .font(.footnote)
                        .foregroundStyle(AppTheme.danger(colorScheme))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                    }
                }
            }
            .navigationTitle("")
            .safeAreaInset(edge: .bottom) {
                Button(String(localized: "privacyPolicy.title")) { showsPrivacyPolicy = true }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 44)
                    .padding(.horizontal, 24)
                    .buttonStyle(.plain)
            }
        }
        .sheet(isPresented: $showsPrivacyPolicy) {
            PrivacyPolicySheet()
        }
    }

    /// Collapsed by default: the setup steps explain the Connector without
    /// pushing the primary action off a small screen.
    private var connectorGuide: some View {
        DisclosureGroup(isExpanded: $showsConnectorGuide) {
            VStack(alignment: .leading, spacing: 10) {
                guideStep(1, String(localized: "Install the desktop app on the computer that runs Claude Code."))
                guideStep(2, String(localized: "Sign in with the same account and start the Connector."))
                guideStep(3, String(localized: "Return here and sign in. Your device appears in your workspace."))
            }
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack(spacing: 8) {
                AppSymbol(systemName: "laptopcomputer", size: 14)
                    .foregroundStyle(AppTheme.brand(colorScheme))
                Text(String(localized: "First, install the Connector on your computer"))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(AppTheme.primaryText(colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(AppTheme.secondaryText(colorScheme))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 340, alignment: .leading)
        .background(AppTheme.noticeSurface(colorScheme),
                    in: .rect(cornerRadius: AppRadius.md, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .strokeBorder(AppTheme.noticeBorder(colorScheme), lineWidth: 1)
        }
        .animation(.snappy(duration: 0.2), value: showsConnectorGuide)
    }

    private func guideStep(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(number, format: .number)
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(AppTheme.brand(colorScheme))
                .frame(width: 18, height: 18)
                .background(AppTheme.brand(colorScheme).opacity(0.12), in: .circle)
            Text(text)
                .font(.footnote)
                .foregroundStyle(AppTheme.secondaryText(colorScheme))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var lastServerHost: String? {
        guard !lastServerURL.isEmpty else { return nil }
        guard let url = URL(string: lastServerURL), let host = url.host else {
            return lastServerURL
        }
        let summary = url.port.map { "\(host):\($0)" } ?? host
        return summary.isEmpty ? nil : summary
    }
}

#Preview {
    ServiceEntryView()
        .environment(AppState())
}
