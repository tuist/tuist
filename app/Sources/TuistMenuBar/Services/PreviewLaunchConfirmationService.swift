import AppKit
import Foundation
import Mockable

@Mockable
protocol PreviewLaunchConfirmationServicing {
    /// Asks whether to download and run a preview that a link, rather than the app's own UI, requested.
    @MainActor func confirm(appName: String, fullHandle: String, serverURL: URL) -> Bool
}

struct PreviewLaunchConfirmationService: PreviewLaunchConfirmationServicing {
    @MainActor func confirm(appName: String, fullHandle: String, serverURL: URL) -> Bool {
        NSApp.activate()
        return alert(appName: appName, fullHandle: fullHandle, serverURL: serverURL).runModal() == .alertFirstButtonReturn
    }

    @MainActor func alert(appName: String, fullHandle: String, serverURL: URL) -> NSAlert {
        let appName = Self.singleLine(appName)
        let server = (serverURL.host ?? "") + (serverURL.port.map { ":\($0)" } ?? "")
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Run a preview from \(fullHandle)?")
        alert.informativeText = String(
            localized: "This link will download and run “\(appName)” from \(server). Only continue if you trust \(fullHandle) and expected to open this preview."
        )
        // A link can raise this alert while the user is typing, so Return must not accept it.
        alert.addButton(withTitle: String(localized: "Run")).keyEquivalent = ""
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        return alert
    }

    /// The uploader chooses the app's name, so it can't add lines, reorder text, close the quotes or push the buttons away.
    private static func singleLine(_ name: String) -> String {
        var line = String.UnicodeScalarView()
        for scalar in name.unicodeScalars.prefix(80) {
            switch (scalar, scalar.properties.generalCategory) {
            case ("“", _), ("”", _), ("\"", _), (_, .control), (_, .format), (_, .lineSeparator), (_, .paragraphSeparator):
                line.append(" ")
            default: line.append(scalar)
            }
        }
        return String(line)
    }
}
