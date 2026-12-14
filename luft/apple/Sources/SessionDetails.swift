import SwiftUI

/// The thread metadata already returned by the core, separate from its messages.
/// Read-only, so it closes with a single Close button.
struct SessionDetails: View {
    let thread: AppConversation
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        #if os(macOS)
            // A macOS sheet has no title bar: the title leads the content, Close sits bottom trailing.
            VStack(alignment: .leading, spacing: 0) {
                Text("Thread Details")
                    .font(.headline)
                    .padding([.horizontal, .top], 20)
                form
                HStack {
                    Spacer()
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                .padding([.horizontal, .bottom], 20)
            }
            .frame(minWidth: 440, idealWidth: 520, minHeight: 480, idealHeight: 600)
        #else
            NavigationStack {
                form
                    .navigationTitle("Thread Details")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            }
        #endif
    }

    private var form: some View {
        Form {
            Section("Overview") {
                if let title = thread.title, !title.isEmpty {
                    Text(verbatim: title).font(.headline)
                }
                if let goal = thread.goal, !goal.isEmpty {
                    LabeledContent("Original request") { Text(verbatim: goal) }
                }
                LabeledContent("Status") {
                    switch thread.state {
                    case "queued": Text("Queued")
                    case "running": Text("Running")
                    case "completed": Text("Ready to review")
                    case "failed": Text("Needs attention")
                    case "workspace_unavailable": Text("Workspace unavailable")
                    case "resuming_workspace": Text("Resuming workspace")
                    case "outcome_unknown": Text("Outcome unknown")
                    default: Text("Unknown")
                    }
                }
                if thread.section == "archived" {
                    Text("Archived")
                }
                if let snooze = thread.snooze {
                    Text(verbatim: snooze.label)
                }
            }
            Section("Configuration") {
                if let provider = thread.provider, !provider.isEmpty {
                    LabeledContent("Provider") { Text(verbatim: provider) }
                }
                if let model = thread.model, !model.isEmpty {
                    LabeledContent("Model") { Text(verbatim: model) }
                }
                if let repository = thread.repository, !repository.isEmpty {
                    LabeledContent("Repository") { Text(verbatim: repository) }
                }
                if let branch = thread.branch, !branch.isEmpty {
                    LabeledContent("Branch") { Text(verbatim: branch) }
                }
                if let runner = thread.runner_id, !runner.isEmpty {
                    LabeledContent("Runner ID") { Text(verbatim: runner) }
                }
                LabeledContent("Thread ID") { Text(verbatim: thread.id) }
            }
            Section("People") {
                if let owner = thread.owner {
                    LabeledContent("Owner") { Text(verbatim: owner.handle ?? String(owner.id)) }
                }
                ForEach(thread.participants ?? []) { person in
                    Text(verbatim: person.handle ?? String(person.id))
                }
                if thread.participants?.isEmpty == true {
                    Text("Private Thread")
                }
            }
        }
        .formStyle(.grouped)
        .textSelection(.enabled)
    }
}
