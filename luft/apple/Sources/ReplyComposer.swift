import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// Draft attachments stay on content surfaces, above the glass control layer.
/// The input switches between text and dictation without replacing its native touch target.
struct ReplyComposer: View {
    @Binding var reply: String
    /// Blocks sending, not editing: the server takes no message while the agent works.
    let disabled: Bool
    let sending: Bool
    @ObservedObject var voice: VoiceInput
    /// Suggests people after `@` and says what mentioning them does; nil offers no mentions.
    var mentions: Mentions?
    /// The lounge's title, for the invite note.
    var place: String?
    var placeholder: LocalizedStringKey = "Reply"
    /// Lets the caller raise or hide the keyboard.
    var focus: FocusState<Bool>.Binding?
    /// Nil keeps lounge/DM composers text-only.
    var attachments: Binding<[PromptAttachment]>?
    /// Only agent-thread composers offer the organization's saved prompts.
    var promptClient: AppClient?
    let send: () -> Void
    @State private var pickingFiles = false
    @State private var pickingPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var attachmentError: String?
    /// Counts sends people make, so the send haptic follows their action and never a re-render.
    @State private var sent = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .body) private var scaledField: CGFloat = 40
    @ScaledMetric(relativeTo: .body) private var scaledTarget: CGFloat = 44
    /// The field and its buttons grow with Dynamic Type, never below their default sizes.
    private var field: CGFloat { max(Self.field, scaledField) }
    private var target: CGFloat { max(Self.target, scaledTarget) }
    private var inset: CGFloat { Self.inset * target / Self.target }

    private var recording: Bool { voice.phase != .idle }
    private var canSend: Bool {
        !disabled && !sending && !importing && !recording
            && (!reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || attachments?.wrappedValue.isEmpty == false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            #if os(iOS)
                if let promptClient, !recording {
                    SavedPromptPickerButton(client: promptClient, text: $reply) {
                        focus?.wrappedValue = true
                    }
                    .disabled(sending)
                    .padding(.bottom, 4)
                }
            #endif
            if let attachments, !attachments.wrappedValue.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(attachments.wrappedValue) { file in
                            HStack(spacing: 0) {
                                AttachmentLabel(file: file)
                                    .frame(width: dynamicTypeSize.isAccessibilitySize ? 240 : 156, alignment: .leading)
                                Button {
                                    attachments.wrappedValue.removeAll { $0.id == file.id }
                                } label: {
                                    Image(systemName: "xmark").font(.caption.weight(.semibold))
                                        .frame(width: 44, height: 44).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).foregroundStyle(.secondary).disabled(sending)
                                .accessibilityLabel(Text("Remove attachment: \(file.name)"))
                            }
                            .padding(.leading, 8).padding(.vertical, 4)
                            .background(Noora.neutralHover, in: RoundedRectangle(cornerRadius: 16))
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .fixedSize(horizontal: false, vertical: true)
            }
            if importing { ProgressView("Adding attachments…").font(.caption) }
            if let attachmentError {
                Text(verbatim: attachmentError).font(.caption).foregroundStyle(Noora.labelDestructive)
                    .padding(.horizontal, 12)
            }
            if let mentions, !recording {
                MentionBar(mentions: mentions, text: $reply, place: place)
            }
            if let message = voice.errorMessage {
                HStack(spacing: 8) {
                    Text(verbatim: message).font(.caption).foregroundStyle(Noora.labelDestructive)
                    if let permission = voice.deniedPermission {
                        Spacer(minLength: 0)
                        Button("Open Settings") { openSettings(for: permission) }
                            .font(.caption.weight(.medium))
                            .touchTarget()
                    }
                }
                .padding(.horizontal, 12)
            }
            if #available(iOS 26, macOS 26, *) {
                // Below the 6-point gap the attachment button's overhanging glass leaves beside the
                // field, so the two stay separate shapes instead of melting into one.
                GlassEffectContainer(spacing: 4) { composerControls }
            } else {
                composerControls
            }
        }
        .accessibilityElement(children: .contain)
        .onChange(of: reply) { _, text in mentions?.update(text) }
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case let .success(urls):
                guard urls.count + (attachments?.wrappedValue.count ?? 0) <= 4 else {
                    attachmentError = String(localized: "Attach up to four files.")
                    return
                }
                importFiles { try urls.map { try PromptAttachment.read($0) } }
            case let .failure(error): attachmentError = error.localizedDescription
            }
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $photos, maxSelectionCount: max(1, 4 - (attachments?.wrappedValue.count ?? 0)), matching: .images)
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            importFiles {
                var files: [PromptAttachment] = []
                for item in items {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        throw AppClientError(message: String(localized: "Could not read this image."))
                    }
                    files.append(try PromptAttachment.photo(data))
                }
                return files
            }
            photos = []
        }
    }

    private var composerControls: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if let attachments, !recording {
                Menu {
                    Section("Up to 4 Files, 1 MB Each") {
                        Button("Photos", systemImage: "photo") { pickingPhotos = true }
                        Button("Files", systemImage: "doc") { pickingFiles = true }
                    }
                } label: {
                    Image(systemName: "plus").font(.body.weight(.medium))
                        .foregroundStyle(Noora.labelPrimary)
                }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: field, height: field)
                .tint(Noora.labelPrimary)
                .interactiveGlass(in: Circle())
                #else
                .menuStyle(.button)
                .glassButtonStyle()
                .controlSize(.large)
                .buttonBorderShape(.circle)
                .frame(width: target, height: target)
                .padding(-2)
                #endif
                .accessibilityLabel("Add attachments")
                .disabled(sending || importing || attachments.wrappedValue.count >= 4)
            }
            #if os(macOS)
                // Saved prompts sit beside attachments as one more menu, like Messages' apps button.
                if let promptClient, !recording {
                    SavedPromptPickerButton(client: promptClient, text: $reply) {
                        focus?.wrappedValue = true
                    }
                    .frame(width: field, height: field)
                    .tint(Noora.labelPrimary)
                    .foregroundStyle(Noora.labelPrimary)
                    .interactiveGlass(in: Circle())
                    .disabled(sending)
                }
            #endif
            HStack(alignment: .bottom, spacing: 4) {
                Group {
                    if voice.phase == .requesting {
                        Text("Waiting for permission…").font(.callout).foregroundStyle(Noora.labelSecondary)
                            .frame(maxWidth: .infinity, minHeight: field, alignment: .leading)
                    } else if voice.phase == .recording {
                        HStack(alignment: .center, spacing: 3) {
                            ForEach(voice.levels.indices, id: \.self) { index in
                                Capsule().fill(Noora.primary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 4 + voice.levels[index] * 22)
                            }
                        }
                        .frame(height: field)
                        .animation(reduceMotion ? nil : .linear(duration: 0.05), value: voice.levels)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Recording on this device")
                        .accessibilityHint("Release the microphone or tap stop to add editable text. Nothing is sent automatically.")
                    } else {
                        TextField(placeholder, text: $reply, axis: .vertical)
                            // In a macOS Form the title would otherwise show as a label beside the text.
                            .labelsHidden()
                            .focused(given: focus)
                            // Keep the conversation above the keyboard at accessibility sizes.
                            .lineLimit(1 ... (dynamicTypeSize.isAccessibilitySize ? 2 : 6))
                            .textFieldStyle(.plain)
                            .padding(.vertical, 9)
                            // Typing stays open while the agent works; only sending waits for it.
                            .onSubmit(submit)
                    }
                }
                // Leaves room for the overlaid microphone.
                .padding(.leading, recording ? field : 14).padding(.trailing, recording ? 0 : field)
                if recording {
                    Button { voice.cancel() } label: {
                        Image(systemName: "xmark").font(.subheadline.weight(.medium))
                            .frame(width: target, height: target)
                            .foregroundStyle(Noora.labelSecondary)
                            .background { Circle().fill(.quaternary).padding(inset) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(-2)
                    .accessibilityLabel("Discard dictation")
                    .accessibilityHint("Keeps your typed reply unchanged.")
                }
            }
            .frame(minHeight: field)
            .overlay(alignment: recording ? .bottomLeading : .bottomTrailing) {
                // Like Amp's, the microphone lives in the field and Send sits beside it.
                // Keep the native touch target alive while a held microphone moves.
                MicrophoneButton(
                    active: recording,
                    start: { voice.begin() },
                    stop: { voice.finish { reply = VoiceInput.appending($0, to: reply) } },
                    cancel: { voice.cancel() }
                )
                .disabled(sending && !voice.busy)
                // The 44-point target overhangs the 40-point field so the visible circle sits 4 points in.
                .padding(-2)
            }
            .foregroundStyle(Noora.labelPrimary)
            .interactiveGlass(in: RoundedRectangle(cornerRadius: field / 2))
            #if os(macOS)
                sendButton
            #else
                sendButton.padding(-2)
            #endif
        }
    }

    private func submit() {
        guard canSend else { return }
        sent += 1
        send()
    }

    private var sendButton: some View {
        Button(action: submit) {
            #if os(macOS)
                Group {
                    if sending {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.up").font(.subheadline.weight(.bold))
                    }
                }
                .frame(width: 24, height: 24)
            #else
                ZStack {
                    // As big as the field, like Amp's send button.
                    // Gray while there is nothing to send, as in Messages.
                    Circle().fill(canSend || sending ? AnyShapeStyle(Noora.primary) : AnyShapeStyle(.fill))
                        .padding((target - field) / 2)
                    if sending {
                        ProgressView().controlSize(.small).tint(Noora.primaryLabel)
                    } else {
                        Image(systemName: "arrow.up").font(.subheadline.weight(.bold))
                            .foregroundStyle(canSend ? Noora.primaryLabel : Noora.labelSecondary)
                    }
                }
                .frame(width: target, height: target)
                .contentShape(Rectangle())
            #endif
        }
        #if os(macOS)
        .prominentGlassButtonStyle()
        .buttonBorderShape(.circle)
        .controlSize(.large)
        #else
        .buttonStyle(SendButtonStyle())
        #endif
        .disabled(!canSend)
        .keyboardShortcut(.return, modifiers: .command)
        // A light tap as the message leaves; macOS plays no haptic for it.
        .sensoryFeedback(.impact(weight: .light), trigger: sent)
        .accessibilityLabel("Send")
    }

    /// The field's minimum height; it grows with multi-line text.
    static let field: CGFloat = 40
    /// The tap target of the buttons in and beside the field.
    static let target: CGFloat = 44
    /// Insets a 32-point circle in the tap target.
    static let inset: CGFloat = 6

    /// Opens the app's settings on iOS, or the Privacy pane for the permission on the Mac.
    private func openSettings(for permission: VoiceInput.Permission) {
        #if os(iOS)
            let settings = UIApplication.openSettingsURLString
        #else
            let pane = permission == .speech ? "Privacy_SpeechRecognition" : "Privacy_Microphone"
            let settings = "x-apple.systempreferences:com.apple.preference.security?\(pane)"
        #endif
        if let url = URL(string: settings) { openURL(url) }
    }

    private func importFiles(_ load: @escaping @Sendable () async throws -> [PromptAttachment]) {
        guard !importing, !sending else { return }
        importing = true
        attachmentError = nil
        Task {
            defer { importing = false }
            do {
                let files = try await Task.detached { try await load() }.value
                guard let attachments, attachments.wrappedValue.count + files.count <= 4 else {
                    throw AppClientError(message: String(localized: "Attach up to four files."))
                }
                attachments.wrappedValue.append(contentsOf: files)
            } catch { attachmentError = error.localizedDescription }
        }
    }
}

#if os(iOS)
    /// Leaves the disabled look to the button's own gray, which `.plain` would fade further.
    private struct SendButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
        }
    }
#endif

struct SuggestedReplies: View {
    let suggestions: [String]
    let icons: [String: String]
    let select: (String) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Array(suggestions.enumerated()), id: \.offset) { _, suggestion in
                    Button { select(suggestion) } label: {
                        HStack(spacing: 6) {
                            if let icon = icons[suggestion],
                               let symbol = ["investigate": "magnifyingglass", "test": "checkmark.circle", "explain": "text.bubble", "retry": "arrow.clockwise"][icon] {
                                Image(systemName: symbol).accessibilityHidden(true)
                            }
                            Text(verbatim: suggestion).lineLimit(1)
                        }
                        .font(.subheadline)
                        #if os(iOS)
                            .frame(maxWidth: .infinity)
                        #endif
                    }
                    .glassButtonStyle()
                    .controlSize(.large)
                    .buttonBorderShape(.capsule)
                    .foregroundStyle(Noora.labelPrimary)
                    #if os(iOS)
                        // One at a time in the space beside Ship and Prompts; the Mac has room for several.
                        .containerRelativeFrame(.horizontal)
                        .compositingGroup()
                        .clipShape(Capsule())
                    #endif
                    .accessibilityHint("Adds an editable reply. Nothing is sent automatically.")
                }
            }
            .scrollTargetLayout()
            .padding(.vertical, 4)
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .padding(.trailing, 8)
    }
}

private extension View {
    @ViewBuilder func focused(given focus: FocusState<Bool>.Binding?) -> some View {
        if let focus { focused(focus) } else { self }
    }
}

private struct MicrophoneButton: View {
    let active: Bool
    let start: () -> Void
    let stop: () -> Void
    let cancel: () -> Void
    @Environment(\.isEnabled) private var enabled
    @ScaledMetric(relativeTo: .body) private var scaledTarget: CGFloat = ReplyComposer.target
    private var target: CGFloat { max(ReplyComposer.target, scaledTarget) }

    var body: some View {
        ZStack {
            if active {
                Circle().fill(Color.red.opacity(0.12)).padding(ReplyComposer.inset * target / ReplyComposer.target)
            }
            Image(systemName: active ? "stop.fill" : "mic")
                .font(active ? .subheadline : .body)
                .foregroundStyle(active ? Color.red : Noora.labelSecondary)
                .accessibilityHidden(true)
            MicrophoneTouchTarget(active: active, enabled: enabled, start: start, stop: stop, cancel: cancel)
        }
        .frame(width: target, height: target)
        .opacity(enabled ? 1 : 0.4)
    }
}

private enum MicrophoneCopy {
    static func label(active: Bool) -> String {
        active ? String(localized: "Stop dictation") : String(localized: "Transcribe a voice message")
    }

    static func hint(active: Bool) -> String {
        active ? String(localized: "Adds editable text to your reply. Does not send a message.")
            : String(localized: "Hold while speaking and release to add editable text. Tap to start or stop hands-free dictation. Nothing is sent automatically.")
    }
}

#if os(macOS)
    private struct MicrophoneTouchTarget: NSViewRepresentable {
        let active: Bool
        let enabled: Bool
        let start: () -> Void
        let stop: () -> Void
        let cancel: () -> Void

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        func makeNSView(context: Context) -> NSButton {
            let button = NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.tap))
            button.isBordered = false
            let hold = NSPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hold))
            hold.minimumPressDuration = 0.5
            hold.allowableMovement = 60
            // Delay button events until the hold fails, so a recognized hold never also clicks.
            hold.delaysPrimaryMouseButtonEvents = true
            button.addGestureRecognizer(hold)
            updateNSView(button, context: context)
            return button
        }

        func updateNSView(_ button: NSButton, context: Context) {
            context.coordinator.parent = self
            if button.isEnabled != enabled {
                button.isEnabled = enabled
                button.gestureRecognizers.forEach { $0.isEnabled = enabled }
            }
            button.setAccessibilityLabel(MicrophoneCopy.label(active: active))
            button.setAccessibilityHelp(MicrophoneCopy.hint(active: active))
        }

        static func dismantleNSView(_ button: NSButton, coordinator: Coordinator) {
            coordinator.endHold(cancelled: true)
            button.target = nil
        }

        final class Coordinator: NSObject {
            var parent: MicrophoneTouchTarget
            private var holding = false

            init(_ parent: MicrophoneTouchTarget) { self.parent = parent }

            @objc func tap() {
                guard parent.enabled else { return }
                if parent.active { parent.stop() } else { parent.start() }
            }

            @objc func hold(_ recognizer: NSPressGestureRecognizer) {
                switch recognizer.state {
                case .began:
                    guard parent.enabled else { return }
                    if parent.active { parent.stop(); return }
                    holding = true
                    parent.start()
                case .ended: endHold(cancelled: false)
                case .cancelled, .failed: endHold(cancelled: true)
                default: break
                }
            }

            func endHold(cancelled: Bool) {
                guard holding else { return }
                holding = false
                if cancelled { parent.cancel() } else { parent.stop() }
            }
        }
    }
#else
    private struct MicrophoneTouchTarget: UIViewRepresentable {
        let active: Bool
        let enabled: Bool
        let start: () -> Void
        let stop: () -> Void
        let cancel: () -> Void

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        func makeUIView(context: Context) -> UIButton {
            let button = UIButton(type: .custom)
            button.addTarget(context.coordinator, action: #selector(Coordinator.tap), for: .touchUpInside)
            let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hold))
            hold.minimumPressDuration = 0.5
            hold.allowableMovement = 60
            // Recognition cancels the button's tap, so releasing a hold cannot also restart recording.
            hold.cancelsTouchesInView = true
            button.addGestureRecognizer(hold)
            updateUIView(button, context: context)
            return button
        }

        func updateUIView(_ button: UIButton, context: Context) {
            context.coordinator.parent = self
            if button.isEnabled != enabled {
                button.isEnabled = enabled
                button.gestureRecognizers?.forEach { $0.isEnabled = enabled }
            }
            button.accessibilityLabel = MicrophoneCopy.label(active: active)
            button.accessibilityHint = MicrophoneCopy.hint(active: active)
        }

        final class Coordinator: NSObject {
            var parent: MicrophoneTouchTarget
            private var holding = false

            init(_ parent: MicrophoneTouchTarget) { self.parent = parent }

            @objc func tap() {
                guard parent.enabled else { return }
                if parent.active { parent.stop() } else { parent.start() }
            }

            @objc func hold(_ recognizer: UILongPressGestureRecognizer) {
                switch recognizer.state {
                case .began:
                    guard parent.enabled else { return }
                    if parent.active { parent.stop(); return }
                    holding = true
                    // Tells the finger the hold registered, before the microphone opens and
                    // iOS mutes haptics for the recording.
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    parent.start()
                case .ended: endHold(cancelled: false)
                case .cancelled, .failed: endHold(cancelled: true)
                default: break
                }
            }

            func endHold(cancelled: Bool) {
                guard holding else { return }
                holding = false
                if cancelled { parent.cancel() } else { parent.stop() }
            }
        }
    }
#endif
