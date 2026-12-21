import SwiftUI

/// The open thread's actions in the menu bar on macOS and iPadOS, so Ship, Snooze,
/// Archive, Prompts and Details are listed and discoverable beyond the toolbar.
/// Items stay in place and dim while no thread is open or an action is unavailable.
struct ThreadCommands: Commands {
    @FocusedValue(\.threadActions) private var thread

    var body: some Commands {
        CommandMenu("Thread") {
            Button("Ship") { thread?.ship() }
                .disabled(thread?.canShip != true)
            Menu("Snooze") {
                if let thread {
                    SnoozeButtons(
                        choices: thread.snoozeChoices,
                        working: thread.working,
                        snoozed: thread.snoozed,
                        snooze: thread.snooze,
                        custom: thread.pickSnoozeTime
                    )
                }
            }
            .disabled(thread?.canSnooze != true)
            if thread?.archived == true {
                Button("Restore") { thread?.restore() }
                    .keyboardShortcut("a", modifiers: [.command, .control])
                    .disabled(thread?.canArchive != true)
            } else {
                Button("Archive") { thread?.archive() }
                    .keyboardShortcut("a", modifiers: [.command, .control])
                    .disabled(thread?.canArchive != true)
            }
            Divider()
            Button("Show Prompts") { thread?.showPrompts() }
                .disabled(thread == nil)
            Button("Show Thread Details") { thread?.showDetails() }
                .keyboardShortcut("i")
                .disabled(thread == nil)
        }
    }
}

/// What the open thread can do now, published by `ConversationView` for `ThreadCommands`.
struct ThreadActions {
    let canShip: Bool
    let ship: () -> Void
    let canSnooze: Bool
    let snoozeChoices: SnoozeChoices
    let working: Bool
    let snoozed: Bool
    let snooze: (String?) -> Void
    let pickSnoozeTime: () -> Void
    let archived: Bool
    let canArchive: Bool
    let archive: () -> Void
    let restore: () -> Void
    let showPrompts: () -> Void
    let showDetails: () -> Void
}

private struct ThreadActionsKey: FocusedValueKey {
    typealias Value = ThreadActions
}

extension FocusedValues {
    var threadActions: ThreadActions? {
        get { self[ThreadActionsKey.self] }
        set { self[ThreadActionsKey.self] = newValue }
    }
}
