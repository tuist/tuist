import SwiftUI

/// Indeterminate activity; the adjacent status text describes the current work.
struct WorkingIndicator: View {
    var body: some View {
        ProgressView()
            .progressViewStyle(.circular)
            .controlSize(.small)
            .accessibilityHidden(true)
    }
}
