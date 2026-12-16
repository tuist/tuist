import Foundation
import MachO
import OSLog
import Security
import SwiftUI

private let updateLog = Logger(subsystem: "dev.tuist.guild", category: "updates")

/// A newer internal preview of Luft than the running build, as the Rust core decides it.
struct PreviewUpdate: Decodable, Equatable {
    let id: String
    let version: String?
    let commit: String?
    let install_url: String
}

private struct PreviewUpdateResponse: Decodable {
    let update: PreviewUpdate?
    /// The core suggests each newer build once per launch.
    let suggest: Bool?
}

@MainActor @Observable
final class PreviewUpdater {
    private(set) var update: PreviewUpdate?
    private(set) var installing = false
    /// A check the person asked for is running.
    private(set) var checking = false
    /// When the last check finished, and whether it failed. Settings shows the result quietly.
    private(set) var lastChecked: Date?
    private(set) var checkFailed = false
    /// iOS took over the install: the app stays open until iOS replaces it.
    private(set) var awaitingInstall = false
    @ObservationIgnored private let client: AppClient

    init(client: AppClient) {
        self.client = client
    }

    /// Whether this copy can update itself: only distribution copies opt in, so a local
    /// build never replaces itself with a preview, and the simulator cannot install device builds.
    var available: Bool {
        #if targetEnvironment(simulator)
            false
        #else
            Bundle.main.object(forInfoDictionaryKey: "LuftPreviewUpdatesEnabled") as? Bool == true
        #endif
    }

    /// Asks the core whether tuist.dev has a newer internal preview for this platform.
    /// Automatic checks fail quietly: a missed check only delays the Settings row. A check
    /// the person asked for shows its progress and result there.
    func check(userInitiated: Bool = false) async {
        #if targetEnvironment(simulator)
            return
        #else
            guard available else {
                updateLog.info("Skipped: this build has no LuftPreviewUpdatesEnabled")
                return
            }
            if userInitiated {
                guard !checking else { return }
                checking = true
            }
            defer {
                if userInitiated {
                    checking = false
                }
            }
            guard client.view.active != nil else {
                updateLog.info("Skipped: no active profile")
                return
            }
            guard let binaryID = Self.binaryID else {
                updateLog.error("Skipped: no Mach-O UUID for the running executable")
                return
            }
            #if os(macOS)
                let platform = "macos"
            #else
                let platform = "ios"
            #endif
            updateLog.info("Checking \(platform, privacy: .public) previews for binary \(binaryID, privacy: .public)")
            let data: [String: Any]
            do {
                data = try await client.call("preview_update", ["platform": platform, "binary_id": binaryID])
            } catch {
                updateLog.error("Check failed: \(String(describing: error), privacy: .public)")
                if userInitiated {
                    checkFailed = true
                }
                return
            }
            guard let response = try? JSONDecoder().decode(
                PreviewUpdateResponse.self, from: JSONSerialization.data(withJSONObject: data)
            ) else {
                updateLog.error("Check failed: invalid response")
                if userInitiated {
                    checkFailed = true
                }
                return
            }
            updateLog.info(
                "Newer preview: \(response.update?.commit ?? "none", privacy: .public), suggest: \(response.suggest == true)"
            )
            update = response.update
            lastChecked = Date()
            checkFailed = false
        #endif
    }

    func install() async {
        guard let update, !installing, let url = URL(string: update.install_url) else { return }
        installing = true
        defer { installing = false }
        #if os(iOS)
            // iOS asks to confirm, then replaces this app from the preview's OTA manifest.
            if await UIApplication.shared.open(url) {
                awaitingInstall = true
            } else {
                client.error = String(localized: "The update could not be installed.")
            }
        #else
            do {
                try await MacInstaller.replaceAndRelaunch(from: url)
            } catch {
                client.error = String(localized: "The update could not be installed.")
            }
        #endif
    }

    /// The running executable's Mach-O UUID: the binary ID `tuist share` records for its preview.
    static let binaryID: String? = {
        guard let header = _dyld_get_image_header(0) else { return nil }
        var command = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
        for _ in 0 ..< header.pointee.ncmds {
            let load = command.load(as: load_command.self)
            if load.cmd == LC_UUID {
                return UUID(uuid: command.load(as: uuid_command.self).uuid).uuidString
            }
            command = command.advanced(by: Int(load.cmdsize))
        }
        return nil
    }()
}

#if os(macOS)
    /// Replaces this app with a downloaded preview after it quits, then reopens it.
    private enum MacInstaller {
        /// Only Tuist's Developer ID builds of this app may replace it.
        private static let requirement =
            #"anchor apple generic and identifier "dev.tuist.code" and certificate leaf[subject.OU] = "U6LC622NKF""#

        static func replaceAndRelaunch(from url: URL) async throws {
            let (archive, response) = try await URLSession.shared.download(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let directory = FileManager.default.temporaryDirectory.appending(path: "LuftUpdate-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try run("/usr/bin/ditto", ["-x", "-k", archive.path, directory.path])
            guard let app = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?
                .compactMap({ $0 as? URL }).first(where: { $0.pathExtension == "app" })
            else { throw CocoaError(.fileReadCorruptFile) }
            try verify(app)
            let current = Bundle.main.bundleURL
            // A detached shell waits for this process to exit, swaps the bundles, and reopens the app.
            let script = """
            while /bin/kill -0 "$0" 2>/dev/null; do /bin/sleep 0.2; done
            /bin/rm -rf "$2.old" && /bin/mv "$2" "$2.old" && /bin/mv "$1" "$2" && /bin/rm -rf "$2.old"
            /usr/bin/open "$2"
            """
            let helper = Process()
            helper.executableURL = URL(filePath: "/bin/sh")
            helper.arguments = ["-c", script, "\(ProcessInfo.processInfo.processIdentifier)", app.path, current.path]
            try helper.run()
            NSApplication.shared.terminate(nil)
        }

        private static func verify(_ app: URL) throws {
            var code: SecStaticCode?
            var requirement: SecRequirement?
            guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
                  SecRequirementCreateWithString(self.requirement as CFString, [], &requirement) == errSecSuccess,
                  SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), requirement)
                  == errSecSuccess
            else { throw CocoaError(.fileReadCorruptFile) }
        }

        private static func run(_ tool: String, _ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(filePath: tool)
            process.arguments = arguments
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
    }
#endif

/// Settings ▸ General's update row: the result of the last check, Check for Updates…,
/// and Update when a newer build is available. Nothing interrupts the person to suggest it.
struct PreviewUpdateRow: View {
    let updater: PreviewUpdater

    var body: some View {
        if let update = updater.update {
            LabeledContent {
                if updater.installing {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(Text("Updating…"))
                } else {
                    Button("Update") { Task { await updater.install() } }
                }
            } label: {
                Text("New Version Available")
                if let commit = update.commit {
                    Text("Build \(commit)").monospaced()
                }
                if updater.awaitingInstall {
                    Text("Confirm the install. iOS closes Luft to finish it.")
                }
            }
        } else if updater.available {
            LabeledContent {
                if updater.checking {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(Text("Checking for Updates…"))
                } else {
                    #if os(macOS)
                        Button("Check for Updates…") { Task { await updater.check(userInitiated: true) } }
                    #else
                        Button("Check Now") { Task { await updater.check(userInitiated: true) } }
                    #endif
                }
            } label: {
                Text("Updates")
                if updater.checkFailed {
                    Text("Luft couldn’t check for updates. Check your connection and try again.")
                } else if let checked = updater.lastChecked {
                    Text("Luft is up to date. Last checked \(checked, format: .relative(presentation: .named)).")
                }
            }
        }
    }
}
