import SwiftUI

struct LogInView: View {
    let client: AppClient
    @State private var selfHosted = false
    @State private var server = ""

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 36) {
                    welcome
                    providers
                }
                .frame(maxWidth: 360)
                .padding(.horizontal, 24)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .disabled(client.signingIn)
        .background(Noora.backgroundPrimary.ignoresSafeArea())
        .alert("Self-hosted", isPresented: $selfHosted) {
            TextField(text: $server, prompt: Text(verbatim: "https://example.com")) { Text("Server URL") }
                .autocorrectionDisabled()
            #if os(iOS)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            #endif
            Button("Sign in") { signIn(server: server.trimmingCharacters(in: .whitespaces), provider: "tuist") }
                .disabled(!secure(URL(string: server.trimmingCharacters(in: .whitespaces))))
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Use the root address of your Tuist server")
        }
    }

    private var welcome: some View {
        VStack(spacing: 10) {
            Image("LuftWindMark")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 92, height: 40)
                .foregroundStyle(Noora.labelPrimary)
                .accessibilityHidden(true)
            Text(verbatim: "Luft")
                .font(.largeTitle.bold())
                .foregroundStyle(Noora.labelPrimary)
                .accessibilityAddTraits(.isHeader)
            Text("A new way to work is in the air.")
                .font(.body)
                .foregroundStyle(Noora.labelSecondary)
        }
        .multilineTextAlignment(.center)
    }

    private var providers: some View {
        VStack(spacing: 10) {
            Button {
                signIn(server: "https://luft.work", provider: "tuist")
            } label: {
                providerLabel("Sign in with Tuist", icon: "TuistLogo")
                    .opacity(client.signingIn ? 0 : 1)
                    .overlay {
                        if client.signingIn { ProgressView().tint(Noora.primaryLabel) }
                    }
            }
            .prominentGlassButtonStyle()
            .tint(Noora.primary)
            provider("Sign in with Apple", icon: "AppleLogo", id: "apple")
            provider("Sign in with Google", icon: "GoogleLogo", id: "google")
            provider("Sign in with GitHub", icon: "GitHubLogo", id: "github")
            Button {
                server = client.view.profiles.map(\.server).last { !$0.hasPrefix("https://luft.work") } ?? ""
                selfHosted = true
            } label: {
                Label("Self-hosted server", systemImage: "server.rack")
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Noora.labelSecondary)
        }
        .multilineTextAlignment(.center)
    }

    private func provider(_ title: LocalizedStringKey, icon: String, id: String) -> some View {
        Button {
            signIn(server: "https://luft.work", provider: id)
        } label: {
            providerLabel(title, icon: icon)
        }
        .glassButtonStyle()
        .foregroundStyle(Noora.labelPrimary)
    }

    private func providerLabel(_ title: LocalizedStringKey, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(icon)
                .renderingMode(icon == "GoogleLogo" ? .original : .template)
                .resizable()
                .scaledToFit()
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
            Text(title)
                .font(.body.weight(.medium))
        }
        .frame(maxWidth: .infinity, minHeight: 44)
    }

    private func secure(_ url: URL?) -> Bool {
        url?.scheme == "https" || (url?.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(url?.host ?? ""))
    }

    private func signIn(server: String, provider: String) {
        Task { await client.signIn(server: server, provider: provider) }
    }
}
