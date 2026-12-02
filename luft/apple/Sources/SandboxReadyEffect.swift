import SwiftUI

#if os(iOS)
    /// One first breath per ready residency. The decoration never intercepts a touch,
    /// and stops drawing after four seconds rather than running an idle animation.
    struct SandboxReadyEffect: View {
        let residency: String?
        @State private var started: Date?
        @State private var shown: String?
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.scenePhase) private var scenePhase

        var body: some View {
            TimelineView(.animation(paused: started == nil || reduceMotion)) { timeline in
                if let started {
                    let elapsed = max(0, timeline.date.timeIntervalSince(started))
                    let fadeIn = min(1, elapsed / 0.6)
                    let fadeOut = min(1, max(0, (4 - elapsed) / 2.5))
                    let strength = reduceMotion ? 0.6 : 0.8
                        * fadeIn * fadeIn * (3 - 2 * fadeIn)
                        * fadeOut * fadeOut * (3 - 2 * fadeOut)
                    let gradient = AngularGradient(
                        colors: [Noora.primary, .pink, .purple, .cyan, Noora.primary],
                        center: reduceMotion ? .center : UnitPoint(
                            x: 0.5 + 0.14 * sin(elapsed * 0.8),
                            y: 0.5 + 0.14 * cos(elapsed * 0.7)
                        ),
                        angle: .degrees(reduceMotion ? 0 : elapsed * 28 + 18 * sin(elapsed * 1.2))
                    )
                    RoundedRectangle(cornerRadius: 42, style: .continuous)
                        .strokeBorder(gradient, lineWidth: reduceMotion ? 2 : 20 + 4 * sin(elapsed * 1.5))
                        .blur(radius: reduceMotion ? 0 : 18 + 2 * cos(elapsed * 1.3))
                        .overlay {
                            if !reduceMotion {
                                RoundedRectangle(cornerRadius: 42, style: .continuous)
                                    .strokeBorder(gradient, lineWidth: 1)
                                    .blur(radius: 1.5)
                                    .opacity(0.3)
                            }
                        }
                        .padding(3)
                        .opacity(strength)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: scenePhase == .active ? residency : nil) {
                started = nil
                guard let residency, residency != shown, scenePhase == .active else { return }
                shown = residency
                started = .now
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                started = nil
            }
        }
    }

    #if targetEnvironment(simulator)
        /// Signed-out composer fixture using the production controls and local draft operation.
        struct ComposerPreview: View {
            @State private var reply = ""
            @State private var voice = VoiceInput()
            @State private var attachments: [PromptAttachment] = []
            @State private var sent = 0
            @State private var showingLibrary = false
            @FocusState private var focused: Bool

            private let prompts = [
                SavedPrompt(name: "ship", title: "Ship", body: "Prepare changes for Ship.", standard: true),
                SavedPrompt(name: "review", title: "Review", body: "Review changes.", standard: true),
                SavedPrompt(name: "update-base", title: "Rebase", body: "Update the base.", standard: true),
                SavedPrompt(name: "refactor-commits", title: "Restack", body: "Organize commits.", standard: true),
                SavedPrompt(name: "summarize", title: "Summarize", body: "Summarize changes.", standard: true),
                SavedPrompt(name: "check-accessibility", title: "Check accessibility", body: "Check controls.", standard: false),
            ]

            var body: some View {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            Text("Composer preview · local drafts only").font(.caption).foregroundStyle(Noora.labelSecondary)
                            MessageRow(message: AppMessage(id: "user", role: "user", content: "Align the composer with Amp’s layout and controls.")) { _ in }
                            MessageRow(message: AppMessage(id: "assistant", role: "assistant", content: "The composer now keeps organization prompts, suggested replies, and attachments separate. Pick a next step or use the Ship dropdown to prepare an editable draft.")) { reply = $0 }
                            Text("Messages sent: \(sent)").font(.caption).accessibilityIdentifier("preview-sent-count")
                            Button("Clear draft") { reply = ""; focused = false }
                        }.padding()
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .safeAreaInset(edge: .bottom) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                SavedPromptActions(prompts: prompts, select: { name in
                                    Task {
                                        let data = try await AppClient.shared.call("prompt_draft", ["name": name, "content": reply])
                                        if let draft = data["content"] as? String { reply = draft; focused = true }
                                    }
                                }, library: { showingLibrary = true })
                                if reply.isEmpty, !voice.busy {
                                    SuggestedReplies(suggestions: ["Run the tests", "Explain the tradeoff"], icons: ["Run the tests": "test", "Explain the tradeoff": "explain"]) {
                                        reply = $0
                                        focused = true
                                    }
                                } else {
                                    Spacer(minLength: 0)
                                }
                                Button("Prompts", systemImage: "list.bullet") { showingLibrary = true }
                                    .labelStyle(.iconOnly)
                                    .font(.system(size: 17, weight: .medium))
                                    .glassButtonStyle()
                                    .controlSize(.large)
                                    .buttonBorderShape(.circle)
                                    .frame(width: 44, height: 44)
                            }
                            ReplyComposer(reply: $reply, disabled: false, sending: false, voice: voice, focus: $focused, attachments: $attachments) {
                                sent += 1
                                reply = ""
                            }
                        }.padding(.horizontal).padding(.vertical, 8)
                    }
                    .background(Noora.backgroundPrimary)
                    .navigationTitle("Composer preview")
                    .navigationBarTitleDisplayMode(.inline)
                    .sheet(isPresented: $showingLibrary) { Text("Preview only · no organization is connected.").padding() }
                }
                .preferredColorScheme(ProcessInfo.processInfo.arguments.contains("-LuftComposerLight") ? .light : .dark)
            }
        }

        /// A signed-out native motion fixture, like CardPreview. Its simulated event
        /// drives exactly the overlay used in ConversationView; it starts no real VM.
        struct SandboxReadyPreview: View {
            @State private var residency: String?
            @State private var waking = false
            @State private var failed = ProcessInfo.processInfo.arguments.contains("-LuftSandboxFailure")
            @State private var reply = ""
            @State private var voice = VoiceInput()
            @State private var attempt = 0
            @State private var dark = !ProcessInfo.processInfo.arguments.contains("-LuftSandboxLight")

            private var status: LocalizedStringKey {
                waking ? "Waking the sandbox…" : failed ? "Workspace unavailable" : residency == nil ? "Sandbox paused" : "Sandbox ready"
            }

            var body: some View {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            Text("Motion preview · simulated readiness")
                                .font(.caption).foregroundStyle(Noora.labelSecondary)
                            MessageRow(message: message("user", "Could the thread feel alive when my sandbox is ready?")) { _ in }
                            MessageRow(message: message(
                                "assistant",
                                "I’ll prepare the workspace so I can read the repository and run commands."
                            )) { _ in }
                            HStack(spacing: 8) {
                                if waking { ProgressView().controlSize(.small) }
                                Text(status).font(.subheadline).foregroundStyle(Noora.labelSecondary)
                            }
                            HStack {
                                Button("Replay startup") { failed = false; attempt += 1 }
                                Button("Try failure") { failed = true; attempt += 1 }
                            }
                            .buttonStyle(.bordered)
                            Button(dark ? "Light appearance" : "Dark appearance") { dark.toggle() }
                                .buttonStyle(.bordered)
                        }
                        .padding()
                    }
                    .safeAreaInset(edge: .bottom) {
                        VStack(alignment: .leading, spacing: 8) {
                            if residency != nil {
                                Label("Sandbox ready", systemImage: "checkmark.circle")
                                    .font(.caption).foregroundStyle(Noora.labelSecondary)
                            }
                            ReplyComposer(reply: $reply, disabled: true, sending: false, voice: voice) {}
                        }
                        .padding()
                    }
                    .background {
                        Noora.backgroundPrimary
                            .overlay { SandboxReadyEffect(residency: residency) }
                    }
                    .navigationTitle("Sandbox first breath")
                    .navigationBarTitleDisplayMode(.inline)
                    .task(id: attempt) {
                        residency = nil
                        waking = true
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        waking = false
                        if !failed { residency = UUID().uuidString }
                    }
                }
                .preferredColorScheme(dark ? .dark : .light)
            }

            private func message(_ role: String, _ content: String) -> AppMessage {
                AppMessage(id: role, role: role, content: content)
            }
        }
    #endif
#endif
