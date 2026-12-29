import SwiftUI

struct LogInView: View {
    let client: AppClient
    @State private var selfHosted = false
    @State private var server = ""
    /// The provider whose button was tapped, so only that one shows progress.
    @State private var provider: String?
    @ScaledMetric(relativeTo: .body) private var logoSize = 18.0

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 36) {
                    welcome
                    providers
                }
                .frame(maxWidth: Self.columnWidth)
                .padding(.horizontal, 24)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Noora.backgroundPrimary.ignoresSafeArea())
        .sheet(isPresented: $selfHosted) {
            SelfHostedSignInSheet(server: $server) { url in
                signIn(server: url, provider: "tuist")
            }
        }
        .onChange(of: client.signingIn) { _, signingIn in if !signingIn { provider = nil } }
    }

    private var welcome: some View {
        VStack(spacing: 8) {
            Image("LuftIcon")
                .resizable()
                .frame(width: 64, height: 64)
                .padding(.bottom, 8)
                .accessibilityHidden(true)
            Text("Welcome to Luft")
                .font(.title.weight(.semibold))
                .foregroundStyle(Noora.labelPrimary)
                .accessibilityAddTraits(.isHeader)
            Text("Sign in to start threads and follow their work across your devices.")
                .foregroundStyle(Noora.labelSecondary)
        }
        .multilineTextAlignment(.center)
    }

    private var providers: some View {
        VStack(spacing: 10) {
            buttons
                .disabled(client.signingIn)
            if client.signingIn {
                // The browser sheet can be dismissed or lost behind other windows; never leave sign-in stuck.
                Button("Cancel Sign-In") { Task { await client.cancelSignIn() } }
                    .buttonStyle(.plain)
                    .font(.subheadline.weight(.medium))
                    .touchTarget()
                    .foregroundStyle(Noora.labelSecondary)
            } else {
                selfHostedButton
            }
        }
        #if os(macOS)
        .controlSize(.large)
        #endif
        .multilineTextAlignment(.center)
    }

    @ViewBuilder private var buttons: some View {
        VStack(spacing: 10) {
            Button {
                signIn(server: "https://luft.work", provider: "tuist")
            } label: {
                progressLabel(for: "tuist", tint: Noora.primaryLabel) {
                    providerLabel("Sign in with Tuist", icon: "TuistLogo")
                }
            }
            .prominentGlassButtonStyle()
            .keyboardShortcut(.defaultAction)
            AppleSignInButton(signingIn: provider == "apple") {
                signIn(server: "https://luft.work", provider: "apple")
            }
            provider("Sign in with Google", icon: "GoogleLogo", id: "google")
            provider("Sign in with GitHub", icon: "GitHubLogo", id: "github")
        }
    }

    private var selfHostedButton: some View {
        Button {
            server = client.view.profiles.map(\.server).last { !$0.hasPrefix("https://luft.work") } ?? ""
            selfHosted = true
        } label: {
            Label("Sign In to a Self-Hosted Server…", systemImage: "server.rack")
                .font(.subheadline.weight(.medium))
                .touchTarget()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Noora.labelSecondary)
    }

    #if os(macOS)
        /// macOS sign-in windows use standard large push buttons in a narrow column.
        static let columnWidth: CGFloat = 280
        static let labelHeight: CGFloat? = nil
        private let titleFont = Font.body.weight(.medium)
    #else
        static let columnWidth: CGFloat = 360
        /// With the button style's 7-point padding, a 44-point button.
        static let labelHeight: CGFloat? = 30
        /// Apple's button sets its title at 43% of its height; the others match it.
        @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 19
        private var titleFont: Font { .system(size: titleSize, weight: .medium) }
    #endif

    private func provider(_ title: LocalizedStringKey, icon: String, id: String) -> some View {
        Button {
            signIn(server: "https://luft.work", provider: id)
        } label: {
            progressLabel(for: id, tint: Noora.labelPrimary) { providerLabel(title, icon: icon) }
        }
        .glassButtonStyle()
        .foregroundStyle(Noora.labelPrimary)
    }

    /// Swaps the label for a spinner only on the provider that was tapped.
    private func progressLabel(for id: String, tint: Color, @ViewBuilder _ label: () -> some View) -> some View {
        let busy = client.signingIn && provider == id
        return label()
            .opacity(busy ? 0 : 1)
            .overlay { if busy { ProgressView().controlSize(.small).tint(tint) } }
    }

    private func providerLabel(_ title: LocalizedStringKey, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(icon)
                .renderingMode(icon == "GoogleLogo" ? .original : .template)
                .resizable()
                .scaledToFit()
                .frame(width: logoSize, height: logoSize)
                .accessibilityHidden(true)
            Text(title)
                .font(titleFont)
        }
        .frame(maxWidth: .infinity, minHeight: Self.labelHeight)
    }

    private func signIn(server: String, provider: String) {
        self.provider = provider
        Task { await client.signIn(server: server, provider: provider) }
    }
}

/// A custom Sign in with Apple button: solid black in light mode and white in dark, the
/// system font at 43% of the button's height and Apple's logo matched to the title, per the HIG.
/// AuthenticationServices' own button runs its native authorization request on tap, while
/// Luft signs in through the Luft server's web flow, so this button starts that flow instead.
private struct AppleSignInButton: View {
    let signingIn: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    #if os(macOS)
        /// As tall as a large push button, which puts the title at the body font's 13 points.
        private let height: CGFloat = 30
    #else
        /// As tall as the other providers' buttons: their label plus the button style's padding.
        @ScaledMetric(relativeTo: .body) private var scaledHeight: CGFloat = 44
        private var height: CGFloat { max(44, scaledHeight) }
    #endif

    var body: some View {
        let foreground: Color = colorScheme == .dark ? .black : .white
        Button(action: action) {
            // Apple's logo symbol set in the title's font, so it matches the text's height and scales with it.
            HStack(spacing: 6) {
                Image(systemName: "apple.logo")
                    .accessibilityHidden(true)
                Text("Sign in with Apple")
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .font(.system(size: (height * 0.43).rounded(), weight: .medium))
            .padding(.horizontal, height * 0.3)
            .opacity(signingIn ? 0 : 1)
            .overlay { if signingIn { ProgressView().controlSize(.small).tint(foreground) } }
            .frame(maxWidth: .infinity, minHeight: height)
            .foregroundStyle(foreground)
            .background(colorScheme == .dark ? Color.white : Color.black, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sign in with Apple")
    }

    /// The other providers' corners: capsules on the 26 releases' glass buttons, rounded rectangles before.
    private var shape: AnyShape {
        if #available(iOS 26, macOS 26, *) { return AnyShape(Capsule()) }
        #if os(macOS)
            return AnyShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        #else
            return AnyShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        #endif
    }
}

/// Signs in to a self-hosted Luft server by its root HTTPS address.
private struct SelfHostedSignInSheet: View {
    @Binding var server: String
    let signIn: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    private var trimmed: String { server.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        #if os(macOS)
            VStack(alignment: .leading, spacing: 20) {
                Text("Sign In to a Self-Hosted Server")
                    .font(.headline)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Server URL")
                    field
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                    Text(help)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Sign In", action: confirm)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!secure)
                }
            }
            .padding(24)
            .frame(width: 440)
            .task { focused = true }
        #else
            NavigationStack {
                Form {
                    Section {
                        field
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                    } footer: {
                        Text(help)
                    }
                }
                .navigationTitle("Self-Hosted Server")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Sign In", action: confirm).disabled(!secure)
                    }
                }
            }
            .presentationDetents([.medium])
            .task { focused = true }
        #endif
    }

    private var field: some View {
        TextField("Server URL", text: $server, prompt: Text(verbatim: "https://example.com"))
            .textContentType(.URL)
            .autocorrectionDisabled()
            .focused($focused)
            .onSubmit { if secure { confirm() } }
    }

    private var help: LocalizedStringKey {
        "Enter the root address of your Luft server. Use an https:// address: sign-in sends your credentials, so unencrypted http is only allowed for localhost."
    }

    private var secure: Bool {
        let url = URL(string: trimmed)
        return url?.scheme == "https" || (url?.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(url?.host ?? ""))
    }

    private func confirm() {
        dismiss()
        signIn(trimmed)
    }
}
