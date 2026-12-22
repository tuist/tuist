import ArgumentParser
import Foundation
import TuistEnvironment
import TuistNooraExtension
import TuistServer

public struct SimulatorCommand: AsyncParsableCommand {
    public init() {}

    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "simulator",
            abstract: "Boot iOS simulators and Android emulators on your account's Tuist sandboxes and drive them from any machine.",
            discussion: """
            Each iOS simulator runs on one of the account's Macs, which up to 4 of its simulators share, and each Android \
            emulator (`create --platform android`) on a Linux sandbox of its own; each sees only its own device. Install an app from a Preview (`tuist share` of a build for `-sdk iphonesimulator`, or of an \
            APK) or from a local .app or .apk with `install`, or pass --preview to `create`. A simulator unused for 10 \
            minutes is deleted.

            Commands take the simulator's ID first; set TUIST_SIMULATOR_ID to leave it out, as in \
            `tuist simulator tap --label Login`. An ID on the command line wins.
            """,
            subcommands: [
                SimulatorCreateCommand.self,
                SimulatorListCommand.self,
                SimulatorDeleteCommand.self,
                SimulatorInstallCommand.self,
                SimulatorLaunchCommand.self,
                SimulatorOpenURLCommand.self,
                SimulatorDescribeUICommand.self,
                SimulatorScreenshotCommand.self,
                SimulatorOpenCommand.self,
                SimulatorTapCommand.self,
                SimulatorSwipeCommand.self,
                SimulatorTypeCommand.self,
                SimulatorFillCommand.self,
                SimulatorKeyCommand.self,
                SimulatorButtonCommand.self,
                SimulatorPinchCommand.self,
                SimulatorRotateCommand.self,
                SimulatorLocationCommand.self,
                SimulatorPushCommand.self,
                SimulatorSettingsCommand.self,
                SimulatorStatusBarCommand.self,
                SimulatorClipboardCommand.self,
                SimulatorPrivacyCommand.self,
                SimulatorAppsCommand.self,
                SimulatorLogsCommand.self,
                SimulatorCrashesCommand.self,
                SimulatorNetworkCommand.self,
                SimulatorRecordCommand.self,
            ]
        )
    }
}

/// The simulator a command acts on: its argument, else `TUIST_SIMULATOR_ID`.
///
/// The ID is optional and comes first, so a command's other positional argument (`type`'s text,
/// `open-url`'s URL) lands in it when the ID is left out. `resolve(_:)` hands such a value back:
/// a lone value that is not a UUID is the other argument.
struct SimulatorID: ParsableArguments {
    static let environmentVariable = "TUIST_SIMULATOR_ID"

    @Argument(help: "Simulator UUID, as `tuist simulator create` and `list` print it. Defaults to $TUIST_SIMULATOR_ID.")
    var simulatorID: String?

    /// For commands with no other positional argument.
    mutating func resolve() throws {
        _ = try resolve(nil)
    }

    /// Settles the ID and returns the command's other positional argument, given as parsed.
    mutating func resolve(_ other: String?) throws -> String? {
        var other = other
        if other == nil, let value = simulatorID, UUID(uuidString: value) == nil {
            other = value
            simulatorID = nil
        }
        if let simulatorID {
            guard UUID(uuidString: simulatorID) != nil else { throw ValidationError("Simulator ID must be a UUID.") }
            return other
        }
        guard let fallback = Environment.current.variables[Self.environmentVariable].flatMap({ $0.isEmpty ? nil : $0 })
        else { throw ValidationError("Pass a simulator ID or set \(Self.environmentVariable).") }
        guard UUID(uuidString: fallback) != nil else {
            throw ValidationError("\(Self.environmentVariable) must be a simulator UUID, as `tuist simulator create` prints it.")
        }
        simulatorID = fallback
        return other
    }

    /// The resolved ID; commands call `resolve` in `validate()`, which runs before `run()`.
    var id: String { simulatorID ?? "" }
}

public struct SimulatorCreateCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Boot a simulator and print its ID once it is ready."
    )

    @OptionGroup var options: SandboxOptions

    enum Platform: String, ExpressibleByArgument, CaseIterable {
        case ios, android
    }

    @Option(name: .long, help: "ios for an iOS simulator on a Mac, android for an Android emulator on a Linux sandbox.")
    var platform: Platform = .ios

    @Option(
        name: .long,
        help: "The device type's name, such as \"iPhone 18 Pro\" (the default), or for Android a hardware profile, such as pixel_7 (the default)."
    )
    var device: String?

    @Option(
        name: .long,
        help: "iOS only: the runtime to run the simulator on, as Xcode names it, such as \"iOS 27.2\". Defaults to the newest the Mac has."
    )
    var runtime: String?

    @Option(name: .long, help: "A Preview's ID or link to install and launch once the simulator is booted.")
    var preview: String?

    @Flag(name: .long, help: "Show the simulator in a window once it's booted, as `tuist simulator open` does (macOS only).")
    var open = false

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().createSimulator(
            options: options.values,
            platform: platform.rawValue,
            device: device,
            runtime: runtime,
            previewID: preview,
            open: open
        )
    }
}

public struct SimulatorListCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(commandName: "list", abstract: "List the account's simulators.")

    @OptionGroup var options: SandboxOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().listSimulators(options: options.values)
    }
}

public struct SimulatorDeleteCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Delete a simulator. Its Mac goes with the account's last simulator on it."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().deleteSimulator(options: options.values, simulatorID: simulator.id)
    }
}

public struct SimulatorInstallCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "install",
        abstract: "Install an app on the simulator from a Preview or from this machine.",
        discussion: """
        Pass --preview with a Preview's ID or link, whose iOS simulator build (or, on an Android emulator, its APK) the \
        simulator's host downloads, or the path of a simulator .app (or a .zip holding one) or an .apk on this machine, \
        which is uploaded first. Device builds and .ipa files do not run on a simulator.
        """
    )

    @OptionGroup var simulator: SimulatorID
    @Argument(help: "A simulator .app, a .zip holding one, or an Android .apk, on this machine.", completion: .file())
    var app: String?
    @OptionGroup var options: SandboxOptions

    @Option(name: .long, help: "The ID or link of a Preview of one of the account's projects to install.")
    var preview: String?

    @Flag(name: .long, help: "Launch the app once installed, restarting a running copy.")
    var launch = false

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        // With --preview there is no app, so a lone non-UUID value is a misplaced app path, not the ID.
        app = try simulator.resolve(app)
        guard (app == nil) != (preview == nil) else { throw ValidationError("Pass either an app path or --preview.") }
    }

    public func run() async throws {
        try await SandboxCommandService().installSimulatorApp(
            options: options.values,
            simulatorID: simulator.id,
            previewID: preview,
            localPath: app,
            launch: launch
        )
    }
}

public struct SimulatorLaunchCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "launch",
        abstract: "Launch an installed app on the simulator, restarting a running copy."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(name: .long, help: "The app's bundle identifier, as `install` prints it.")
    var appID: String

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().launchSimulatorApp(
            options: options.values,
            simulatorID: simulator.id,
            appID: appID
        )
    }
}

public struct SimulatorOpenURLCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "open-url",
        abstract: "Open a web URL or an app's deep link on the simulator."
    )

    @OptionGroup var simulator: SimulatorID
    @Argument(help: "The URL to open.")
    var url: String?
    @OptionGroup var options: SandboxOptions

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        url = try simulator.resolve(url)
        guard url != nil else { throw ValidationError("Missing expected argument '<url>'") }
    }

    public func run() async throws {
        try await SandboxCommandService().openSimulatorURL(options: options.values, simulatorID: simulator.id, url: url ?? "")
    }
}

public struct SimulatorDescribeUICommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "describe-ui",
        abstract: "Print the simulator's accessibility tree as JSON.",
        discussion: """
        Each element has its AXLabel, AXUniqueId, AXValue, role and frame in points, which tap and swipe take. With \
        --short, prints only `screen`: the `affordances` to act on, each with the exact input that acts on it, the \
        `disabled` elements and the screen's `text`, about a tenth of the tree's size.
        """
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Flag(name: .long, help: "Print only what to act on, what is disabled and the text, instead of the whole tree.")
    var short = false

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().describeSimulatorUI(options: options.values, simulatorID: simulator.id, short: short)
    }
}

public struct SimulatorScreenshotCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "screenshot",
        abstract: "Capture the simulator's screen to a file on this machine.",
        discussion: "The server sends a scaled JPEG; with --json, prints its `path`, `width`, `height` and `mime_type`."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(name: [.customShort("o"), .long], help: "Where to write the image on this machine, replacing what is there.")
    var out: String

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().simulatorScreenshot(
            options: options.values,
            simulatorID: simulator.id,
            localPath: out
        )
    }
}

public struct SimulatorOpenCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "open",
        abstract: "Show the simulator live in a window you can click, drag and type into (macOS).",
        discussion: """
        Clicks are touches and Option adds a second finger. Keys type on the simulator's hardware keyboard, Cmd+V \
        pastes this Mac's clipboard, Cmd+Shift+H presses Home, Cmd+L or the frame's side button locks and Cmd+W \
        closes the window. Watching keeps the simulator from being deleted as unused. With --json, prints the view's \
        `websocket_url`, `access_token` and `stream_token` for another program instead of opening a window.
        """
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().openSimulator(options: options.values, simulatorID: simulator.id)
    }
}

/// `--then-describe-ui` on every input: the server waits for the screen to stop changing and answers it, so an agent
/// needs no sleep and describe-ui after each input.
struct ThenDescribeUI: ParsableArguments {
    @Flag(
        name: .customLong("then-describe-ui"),
        help: """
        Wait until the screen stops changing (up to 5 seconds) and print it as JSON: whether it changed, what to act on \
        next with the exact input for each, what is disabled and the text on screen.
        """
    )
    var enabled = false

    var value: Bool? { enabled ? true : nil }
}

public struct SimulatorTapCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "tap",
        abstract: "Tap a point, or the element with an accessibility identifier or label.",
        discussion: """
        A tap by --id or --label waits for exactly one enabled element with that exact identifier or label, and sends \
        nothing when several match or the one is disabled, listing them with their identifier and point.
        """
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions
    @OptionGroup var thenDescribe: ThenDescribeUI

    @Option(help: "Points from the left, as describe-ui's frames give them; not screenshot pixels.") var x: Double?
    @Option(help: "Points from the top.") var y: Double?
    @Option(name: .customLong("id"), help: "The element's accessibility identifier.") var elementID: String?
    @Option(help: "The element's accessibility label.") var label: String?
    @Option(help: "Seconds a tap by --id or --label waits for its element, 0-30. Defaults to 5.") var wait: Double?

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        try simulator.resolve()
        let point = x != nil || y != nil
        if point, x == nil || y == nil { throw ValidationError("Pass both --x and --y.") }
        guard [point, elementID != nil, label != nil].filter({ $0 }).count == 1 else {
            throw ValidationError("Pass --x and --y, --id, or --label.")
        }
    }

    public func run() async throws {
        let target = label.map { "\"\($0)\"" } ?? elementID ?? "(\(x ?? 0), \(y ?? 0))"
        try await SandboxCommandService().sendSimulatorInput(
            options: options.values,
            simulatorID: simulator.id,
            input: .init(
                id: elementID,
                input: .tap,
                label: label,
                then_describe: thenDescribe.value,
                wait_seconds: wait,
                x: x,
                y: y
            ),
            done: "Tapped \(target)."
        )
    }
}

public struct SimulatorSwipeCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "swipe",
        abstract: "Swipe from one point to another, in points."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @OptionGroup var thenDescribe: ThenDescribeUI

    @Option(help: "Where the swipe starts, in points from the left.") var x: Double
    @Option(help: "Where the swipe starts, in points from the top.") var y: Double
    @Option(help: "Where the swipe ends, in points from the left.") var endX: Double
    @Option(help: "Where the swipe ends, in points from the top.") var endY: Double

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().sendSimulatorInput(
            options: options.values,
            simulatorID: simulator.id,
            input: .init(end_x: endX, end_y: endY, input: .swipe, then_describe: thenDescribe.value, x: x, y: y),
            done: "Swiped from (\(x), \(y)) to (\(endX), \(endY))."
        )
    }
}

public struct SimulatorTypeCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "type",
        abstract: "Type text into the focused field."
    )

    @OptionGroup var simulator: SimulatorID
    @Argument(help: "The text to type. Text that is itself a UUID needs the simulator ID before it.") var text: String?
    @OptionGroup var options: SandboxOptions
    @OptionGroup var thenDescribe: ThenDescribeUI

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        text = try simulator.resolve(text)
        guard text != nil else { throw ValidationError("Missing expected argument '<text>'") }
    }

    public func run() async throws {
        let text = text ?? ""
        try await SandboxCommandService().sendSimulatorInput(
            options: options.values,
            simulatorID: simulator.id,
            input: .init(input: ._type, text: text, then_describe: thenDescribe.value),
            done: "Typed \(text.count) characters."
        )
    }
}

public struct SimulatorFillCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "fill",
        abstract: "Replace the text of the text field with an accessibility identifier or label, or at a point.",
        discussion: """
        It taps the field to focus it, selects its text and types over it, and waits for the field like \\
        `tap --id` or `--label` does. --x and --y name the text field at that point, as describe-ui offers a field \\
        without an identifier or label.
        """
    )

    @OptionGroup var simulator: SimulatorID
    @Argument(help: "The field's new text. Text that is itself a UUID needs the simulator ID before it.") var text: String?
    @OptionGroup var options: SandboxOptions
    @OptionGroup var thenDescribe: ThenDescribeUI

    @Option(name: .customLong("id"), help: "The field's accessibility identifier.") var elementID: String?
    @Option(help: "The field's accessibility label.") var label: String?
    @Option(help: "A point inside the field, in points from the left, with --y.") var x: Double?
    @Option(help: "A point inside the field, in points from the top.") var y: Double?
    @Option(help: "Seconds to wait for the field, 0-30. Defaults to 5.") var wait: Double?

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        text = try simulator.resolve(text)
        guard text != nil else { throw ValidationError("Missing expected argument '<text>'") }
        let point = x != nil || y != nil
        if point, x == nil || y == nil { throw ValidationError("Pass both --x and --y.") }
        guard [point, elementID != nil, label != nil].filter({ $0 }).count == 1 else {
            throw ValidationError("Pass --id, --label, or --x and --y.")
        }
    }

    public func run() async throws {
        let text = text ?? ""
        try await SandboxCommandService().sendSimulatorInput(
            options: options.values,
            simulatorID: simulator.id,
            input: .init(
                id: elementID,
                input: .fill,
                label: label,
                text: text,
                then_describe: thenDescribe.value,
                wait_seconds: wait,
                x: x,
                y: y
            ),
            done: "Filled \(label.map { "\"\($0)\"" } ?? elementID ?? "the field at (\(x ?? 0), \(y ?? 0))") with \(text.count) characters."
        )
    }
}

public struct SimulatorKeyCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "key",
        abstract: "Press a key by its HID usage code, such as 40 for Return or 42 for Backspace."
    )

    @OptionGroup var simulator: SimulatorID
    // A string, because a lone code first lands in the optional simulator ID before `validate()` moves it.
    @Argument(help: "The HID usage code, 0-255.") var code: String?
    @OptionGroup var options: SandboxOptions
    @OptionGroup var thenDescribe: ThenDescribeUI

    public var jsonThroughNoora: Bool { true }

    private var keyCode: Int { code.flatMap { Int($0) } ?? -1 }

    public mutating func validate() throws {
        code = try simulator.resolve(code)
        guard code != nil else { throw ValidationError("Missing expected argument '<code>'") }
        guard (0 ... 255).contains(keyCode) else { throw ValidationError("The key code must be between 0 and 255.") }
    }

    public func run() async throws {
        try await SandboxCommandService().sendSimulatorInput(
            options: options.values,
            simulatorID: simulator.id,
            input: .init(input: .key, key: keyCode, then_describe: thenDescribe.value),
            done: "Pressed key \(keyCode)."
        )
    }
}

public struct SimulatorButtonCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "button",
        abstract: "Press a hardware button."
    )

    enum Button: String, ExpressibleByArgument, CaseIterable {
        case home, lock, siri
        case sideButton = "side-button"
        case applePay = "apple-pay"
    }

    @OptionGroup var simulator: SimulatorID
    // A string, because a lone button first lands in the optional simulator ID before `validate()` moves it.
    @Argument(help: "home, lock, side-button, siri or apple-pay.") var name: String?
    @OptionGroup var options: SandboxOptions
    @OptionGroup var thenDescribe: ThenDescribeUI

    public var jsonThroughNoora: Bool { true }

    private var button: Button { name.flatMap(Button.init(rawValue:)) ?? .home }

    public mutating func validate() throws {
        name = try simulator.resolve(name)
        guard let name else { throw ValidationError("Missing expected argument '<name>'") }
        guard Button(rawValue: name) != nil else {
            throw ValidationError("The button must be one of \(Button.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
    }

    public func run() async throws {
        try await SandboxCommandService().sendSimulatorInput(
            options: options.values,
            simulatorID: simulator.id,
            input: .init(
                button: ServerSimulatorButton(rawValue: button.rawValue),
                input: .button,
                then_describe: thenDescribe.value
            ),
            done: "Pressed \(button.rawValue)."
        )
    }
}

public struct SimulatorLogsCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "logs",
        abstract: "Print an installed app's recent log lines.",
        discussion: """
        Reads only the app's own process, since the whole simulator logs tens of MB a second. Past about 900 KB the \
        oldest lines are cut.
        """
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(name: .long, help: "The app's bundle identifier, as `install` prints it.")
    var appID: String

    @Option(name: .long, help: "How many seconds back to read, 1-600. Defaults to 60.")
    var since: Int?

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        try simulator.resolve()
        if let since, !(1 ... 600).contains(since) { throw ValidationError("--since must be between 1 and 600.") }
    }

    public func run() async throws {
        try await SandboxCommandService().simulatorLogs(
            options: options.values,
            simulatorID: simulator.id,
            appID: appID,
            sinceSeconds: since
        )
    }
}

public struct SimulatorCrashesCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "crashes",
        abstract: "List the simulator's crash reports, or print one with --name.",
        discussion: "A report appears about 15 seconds after the crash. The report is the .ips JSON, with each thread's frames."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(name: .long, help: "A report's name, as the list prints it, to print the report.")
    var name: String?

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public func run() async throws {
        if let name {
            try await SandboxCommandService().simulatorCrash(options: options.values, simulatorID: simulator.id, name: name)
        } else {
            try await SandboxCommandService().simulatorCrashes(options: options.values, simulatorID: simulator.id)
        }
    }
}

public struct SimulatorNetworkCommand: AsyncParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "network",
        abstract: "List the HTTP(S) requests the simulator's apps make, and export them as a HAR.",
        discussion: """
        Every app on an iOS simulator records its requests from launch: method, URL (query values hidden), status, \
        timing and size. `configure --headers-and-bodies true` also keeps headers and bodies of the requests that \
        start next; Authorization and cookies stay hidden. Requests over background sessions and to apps that pin \
        their certificates in a delegate are not recorded. Android emulators record nothing yet.
        """,
        subcommands: [
            SimulatorNetworkListCommand.self,
            SimulatorNetworkShowCommand.self,
            SimulatorNetworkConfigureCommand.self,
            SimulatorNetworkClearCommand.self,
            SimulatorNetworkHarCommand.self,
        ],
        defaultSubcommand: SimulatorNetworkListCommand.self
    )
}

public struct SimulatorNetworkListCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List the recorded requests, oldest first.",
        discussion: "Pass the cursor a list prints to get only what came after it. A request still running shows again once it ends."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(help: "The cursor an earlier list printed, to list only newer requests.") var cursor: String?

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public func run() async throws {
        try await SandboxCommandService().simulatorNetworkRequests(
            options: options.values,
            simulatorID: simulator.id,
            cursor: cursor
        )
    }
}

public struct SimulatorNetworkShowCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Print one request with its timing, and its headers and bodies when it was recorded with them."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(name: .long, help: "The request's ID, as `list` prints it.") var id: String

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public func run() async throws {
        try await SandboxCommandService().simulatorNetworkRequest(
            options: options.values,
            simulatorID: simulator.id,
            requestID: id
        )
    }
}

public struct SimulatorNetworkConfigureCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "configure",
        abstract: "Pause or resume recording, and keep or drop headers and bodies.",
        discussion: "Changes apply to requests that start next. Without options, prints the current settings."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(help: "true stops recording until set back to false.") var paused: Bool?
    @Option(help: "true keeps headers and bodies (up to 1 MB each) and URLs' query values.") var headersAndBodies: Bool?

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public func run() async throws {
        try await SandboxCommandService().configureSimulatorNetwork(
            options: options.values,
            simulatorID: simulator.id,
            paused: paused,
            headersAndBodies: headersAndBodies
        )
    }
}

public struct SimulatorNetworkClearCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "clear",
        abstract: "Delete the requests recorded so far. Recording goes on."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public func run() async throws {
        try await SandboxCommandService().clearSimulatorNetwork(options: options.values, simulatorID: simulator.id)
    }
}

public struct SimulatorNetworkHarCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "har",
        abstract: "Export the requests as an HTTP Archive (HAR).",
        discussion: "Opens in browser developer tools, Proxyman and Charles. Without --out, prints a URL valid for an hour."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(name: .long, help: "Where to save the .har file.") var out: String?

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public func run() async throws {
        try await SandboxCommandService().exportSimulatorNetworkHar(
            options: options.values,
            simulatorID: simulator.id,
            localPath: out
        )
    }
}

public struct SimulatorRecordCommand: AsyncParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "record",
        abstract: "Record the simulator's screen.",
        discussion: """
        `tuist simulator record --out run.mp4` records until Ctrl+C or --duration, then saves the MP4. Agents, which \
        keep driving the simulator while it records, use `record start` and `record stop` instead.
        """,
        subcommands: [SimulatorRecordForegroundCommand.self, SimulatorRecordStartCommand.self, SimulatorRecordStopCommand.self],
        defaultSubcommand: SimulatorRecordForegroundCommand.self
    )
}

/// `tuist simulator record`: start, wait for Ctrl+C or the duration, stop and save.
public struct SimulatorRecordForegroundCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "foreground",
        abstract: "Record until Ctrl+C or --duration, then save the MP4.",
        shouldDisplay: false
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(name: [.customShort("o"), .long], help: "Where to write the MP4 on this machine, replacing what is there.")
    var out: String

    @Option(name: .long, help: "Stop after this many seconds, 1-300. Without it, recording runs until Ctrl+C or 5 minutes.")
    var duration: Int?

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        try simulator.resolve()
        if let duration, !(1 ... 300).contains(duration) { throw ValidationError("--duration must be between 1 and 300.") }
    }

    public func run() async throws {
        try await SandboxCommandService().recordSimulator(
            options: options.values,
            simulatorID: simulator.id,
            localPath: out,
            duration: duration
        )
    }
}

public struct SimulatorRecordStartCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "start",
        abstract: "Start recording; it stops by itself after 5 minutes. A running recording is kept."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public func run() async throws {
        try await SandboxCommandService().startSimulatorRecording(options: options.values, simulatorID: simulator.id)
    }
}

public struct SimulatorRecordStopCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "stop",
        abstract: "Stop recording and save the MP4, or print a link to it without --out.",
        discussion: "The link works for an hour."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(name: [.customShort("o"), .long], help: "Where to write the MP4 on this machine, replacing what is there.")
    var out: String?

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public func run() async throws {
        try await SandboxCommandService().stopSimulatorRecording(
            options: options.values,
            simulatorID: simulator.id,
            localPath: out
        )
    }
}

public struct SimulatorPinchCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "pinch",
        abstract: "Pinch with two fingers to zoom in or out, around the screen's center or a point."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions
    @OptionGroup var thenDescribe: ThenDescribeUI

    @Option(help: "The fingers' end distance over their start, 0.05-10: above 1 zooms in, below 1 out.") var scale: Double
    @Option(help: "The pinch's center in points from the left, with --y. Defaults to the screen's center.") var x: Double?
    @Option(help: "The pinch's center in points from the top.") var y: Double?

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        try simulator.resolve()
        if (x == nil) != (y == nil) { throw ValidationError("Pass both --x and --y, or neither for the screen's center.") }
        guard (0.05 ... 10).contains(scale), scale != 1 else {
            throw ValidationError("--scale must be between 0.05 and 10, and not 1.")
        }
    }

    public func run() async throws {
        try await SandboxCommandService().sendSimulatorInput(
            options: options.values,
            simulatorID: simulator.id,
            input: .init(input: .pinch, scale: scale, then_describe: thenDescribe.value, x: x, y: y),
            done: scale > 1 ? "Pinched out to zoom in \(scale)×." : "Pinched in to zoom out \(scale)×."
        )
    }
}

public struct SimulatorRotateCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "rotate",
        abstract: "Rotate the device a quarter turn, left or right, as an app that supports landscape sees it."
    )

    @OptionGroup var simulator: SimulatorID
    // A string, because a lone direction first lands in the optional simulator ID before `validate()` moves it.
    @Argument(help: "left or right.") var direction: String?
    @OptionGroup var options: SandboxOptions
    @OptionGroup var thenDescribe: ThenDescribeUI

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        direction = try simulator.resolve(direction)
        guard let direction else { throw ValidationError("Missing expected argument '<direction>'") }
        guard ["left", "right"].contains(direction) else { throw ValidationError("The direction must be left or right.") }
    }

    public func run() async throws {
        try await SandboxCommandService().sendSimulatorInput(
            options: options.values,
            simulatorID: simulator.id,
            input: .init(direction: .init(rawValue: direction ?? ""), input: .rotate, then_describe: thenDescribe.value),
            done: "Rotated \(direction ?? "")."
        )
    }
}

public struct SimulatorLocationCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "location",
        abstract: "Set the simulated GPS location, move along a route or a built-in scenario, or clear it.",
        discussion: """
        Pass --latitude and --longitude for a fixed point, --point latitude,longitude at least twice for a route the \
        device follows at --speed, --scenario for one of the simulator's recorded movements, or --clear. Apps see it \
        once they have location access; grant it with `tuist simulator privacy --grant location --app-id <id>`.
        """
    )

    enum Scenario: String, ExpressibleByArgument, CaseIterable {
        case cityRun = "city_run"
        case cityBicycleRide = "city_bicycle_ride"
        case freewayDrive = "freeway_drive"
    }

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(parsing: .unconditional, help: "Degrees, -90 to 90, with --longitude.") var latitude: Double?
    @Option(parsing: .unconditional, help: "Degrees, -180 to 180, with --latitude.") var longitude: Double?
    @Option(
        name: .customLong("point"),
        parsing: .unconditionalSingleValue,
        help: "A route's point as latitude,longitude, such as 52.52,13.405. Repeat it for each point, in order."
    )
    var points: [String] = []
    @Option(help: "How fast the route is followed, in meters per second. Defaults to 20.") var speed: Double?
    @Option(help: "city_run, city_bicycle_ride or freeway_drive.") var scenario: Scenario?
    @Flag(help: "Stop simulating a location.") var clear = false

    public var jsonThroughNoora: Bool { true }

    private var route: [ServerSimulatorLocationChange.routePayloadPayload] {
        points.compactMap { point in
            let parts = point.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == 2, let latitude = parts[0], let longitude = parts[1] else { return nil }
            return .init(latitude: latitude, longitude: longitude)
        }
    }

    public mutating func validate() throws {
        try simulator.resolve()
        if (latitude == nil) != (longitude == nil) { throw ValidationError("Pass both --latitude and --longitude.") }
        guard [latitude != nil, !points.isEmpty, scenario != nil, clear].filter({ $0 }).count == 1 else {
            throw ValidationError("Pass --latitude and --longitude, --point, --scenario, or --clear.")
        }
        guard route.count == points.count
        else { throw ValidationError("Each --point is latitude,longitude, such as 52.52,13.405.") }
        if !points.isEmpty, points.count < 2 { throw ValidationError("A route needs at least two --point values.") }
        if speed != nil, points.isEmpty { throw ValidationError("--speed applies to a route of --point values.") }
    }

    public func run() async throws {
        let done = if clear {
            "Cleared the simulated location."
        } else if let scenario {
            "Started the \(scenario.rawValue) scenario."
        } else if let latitude, let longitude {
            "Set the location to (\(latitude), \(longitude))."
        } else {
            "Started a route through \(points.count) points."
        }
        try await SandboxCommandService().setSimulatorLocation(
            options: options.values,
            simulatorID: simulator.id,
            location: .init(
                clear: clear ? true : nil,
                latitude: latitude,
                longitude: longitude,
                route: points.isEmpty ? nil : route,
                scenario: scenario.flatMap { .init(rawValue: $0.rawValue) },
                speed_mps: speed
            ),
            done: done
        )
    }
}

public struct SimulatorPushCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "push",
        abstract: "Deliver a push notification to an installed app, as APNs would.",
        discussion: """
        Pass --title and --body for an alert, or --payload with the whole APNs payload as JSON, which needs an `aps` \
        object and fits in 4096 bytes, such as '{"aps":{"alert":"Hi","badge":1},"orderID":"42"}'. The app shows it as \
        it would a real one; to see the banner, the app needs notification permission and must be in the background.
        """
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(name: .long, help: "The app's bundle identifier, as `install` prints it.") var appID: String
    @Option(help: "The alert's title.") var title: String?
    @Option(help: "The alert's body.") var body: String?
    @Option(help: "The whole APNs payload as JSON, instead of --title and --body.") var payload: String?

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        try simulator.resolve()
        guard (payload == nil) != (title == nil && body == nil) else {
            throw ValidationError("Pass --title and --body, or --payload.")
        }
        _ = try pushPayload()
    }

    func pushPayload() throws -> ServerSimulatorPushPayload {
        let json: Data
        if let payload {
            json = Data(payload.utf8)
        } else {
            let alert = ["title": title, "body": body].compactMapValues { $0 }
            json = try JSONSerialization.data(withJSONObject: ["aps": ["alert": alert]])
        }
        guard let decoded = try? JSONDecoder().decode(ServerSimulatorPushPayload.self, from: json) else {
            throw ValidationError("--payload must be a JSON object.")
        }
        return decoded
    }

    public func run() async throws {
        try await SandboxCommandService().pushSimulatorNotification(
            options: options.values,
            simulatorID: simulator.id,
            appID: appID,
            payload: try pushPayload()
        )
    }
}

public struct SimulatorSettingsCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "settings",
        abstract: "Print the simulator's appearance, increased contrast and text size, or change them.",
        discussion: "Running apps follow a change at once, as they do on a device."
    )

    typealias Appearance = ServerSimulatorSettingsChange.appearancePayload
    typealias ContentSize = ServerSimulatorSettingsChange.content_sizePayload

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(help: "light or dark.") var appearance: String?
    @Flag(inversion: .prefixedNo, help: "Turn Increase Contrast on or off.") var increaseContrast: Bool?
    @Option(
        help: "Dynamic Type's text size, from extra-small through extra-extra-extra-large and accessibility-medium through accessibility-extra-extra-extra-large."
    )
    var contentSize: String?

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        try simulator.resolve()
        if let appearance, Appearance(rawValue: appearance) == nil {
            throw ValidationError("--appearance must be light or dark.")
        }
        if let contentSize, ContentSize(rawValue: contentSize) == nil {
            throw ValidationError(
                "--content-size must be one of \(ContentSize.allCases.map(\.rawValue).joined(separator: ", "))."
            )
        }
    }

    public func run() async throws {
        let change = ServerSimulatorSettingsChange(
            appearance: appearance.flatMap(Appearance.init(rawValue:)),
            content_size: contentSize.flatMap(ContentSize.init(rawValue:)),
            increase_contrast: increaseContrast
        )
        try await SandboxCommandService().simulatorSettings(
            options: options.values,
            simulatorID: simulator.id,
            change: appearance == nil && contentSize == nil && increaseContrast == nil ? nil : change
        )
    }
}

public struct SimulatorStatusBarCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "status-bar",
        abstract: "Override what the status bar shows, such as 9:41 and full bars for screenshots, or --clear the overrides.",
        discussion: "Overrides last until --clear or the simulator's deletion. Fields you leave out keep their value."
    )

    typealias Body = ServerSimulatorStatusBarChange

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(help: "The time shown, such as 9:41.") var time: String?
    @Option(help: "The carrier name; an empty string hides it.") var operatorName: String?
    @Option(help: "0-100.") var batteryLevel: Int?
    @Option(help: "charging, charged or discharging.") var batteryState: String?
    @Option(help: "0-3.") var wifiBars: Int?
    @Option(help: "searching, failed or active.") var wifiMode: String?
    @Option(help: "0-4.") var cellularBars: Int?
    @Option(help: "notSupported, searching, failed or active.") var cellularMode: String?
    @Option(help: "hide, wifi, 3g, 4g, lte, lte-a, lte+, 5g, 5g+, 5g-uwb or 5g-uc.") var dataNetwork: String?
    @Flag(help: "Remove every override.") var clear = false

    public var jsonThroughNoora: Bool { true }

    private var anyOverride: Bool {
        [time, operatorName, batteryState, wifiMode, cellularMode, dataNetwork].contains { $0 != nil }
            || [batteryLevel, wifiBars, cellularBars].contains { $0 != nil }
    }

    public mutating func validate() throws {
        try simulator.resolve()
        guard clear != anyOverride else { throw ValidationError("Pass the fields to override, or --clear alone.") }
        let enums: [(String, String?, (String) -> Bool)] = [
            ("--battery-state", batteryState, { Body.battery_statePayload(rawValue: $0) != nil }),
            ("--wifi-mode", wifiMode, { Body.wifi_modePayload(rawValue: $0) != nil }),
            ("--cellular-mode", cellularMode, { Body.cellular_modePayload(rawValue: $0) != nil }),
            ("--data-network", dataNetwork, { Body.data_networkPayload(rawValue: $0) != nil }),
        ]
        for (name, value, valid) in enums {
            if let value, !valid(value) { throw ValidationError("\(name) does not take \(value); see --help.") }
        }
    }

    public func run() async throws {
        try await SandboxCommandService().setSimulatorStatusBar(
            options: options.values,
            simulatorID: simulator.id,
            statusBar: .init(
                battery_level: batteryLevel,
                battery_state: batteryState.flatMap(Body.battery_statePayload.init(rawValue:)),
                cellular_bars: cellularBars,
                cellular_mode: cellularMode.flatMap(Body.cellular_modePayload.init(rawValue:)),
                clear: clear ? true : nil,
                data_network: dataNetwork.flatMap(Body.data_networkPayload.init(rawValue:)),
                operator_name: operatorName,
                time: time,
                wifi_bars: wifiBars,
                wifi_mode: wifiMode.flatMap(Body.wifi_modePayload.init(rawValue:))
            )
        )
    }
}

public struct SimulatorClipboardCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "clipboard",
        abstract: "Print the simulator's clipboard text, or replace it with --set.",
        discussion: "Paste it in an app with a long press and Paste. Past about 900 KB, only the start is printed."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(help: "Text to put on the clipboard.") var set: String?

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public func run() async throws {
        try await SandboxCommandService().simulatorClipboard(options: options.values, simulatorID: simulator.id, text: set)
    }
}

public struct SimulatorPrivacyCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "privacy",
        abstract: "Grant, revoke or reset an app's access to photos, location, contacts and other protected data.",
        discussion: """
        Granting before the app asks skips its permission prompt. --reset without --app-id resets every app, so each \
        asks again. Services: \(ServerSimulatorPrivacyChange.servicePayload.allCases.map(\.rawValue).joined(separator: ", ")).
        """
    )

    typealias Service = ServerSimulatorPrivacyChange.servicePayload

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(help: "The service to grant.") var grant: String?
    @Option(help: "The service to revoke.") var revoke: String?
    @Option(help: "The service to reset, so the app asks again.") var reset: String?
    @Option(name: .long, help: "The app's bundle identifier. Needed to grant or revoke.") var appID: String?

    public var jsonThroughNoora: Bool { true }

    private var change: (ServerSimulatorPrivacyChange.actionPayload, String)? {
        if let grant { return (.grant, grant) }
        if let revoke { return (.revoke, revoke) }
        return reset.map { (.reset, $0) }
    }

    public mutating func validate() throws {
        try simulator.resolve()
        guard [grant, revoke, reset].compactMap({ $0 }).count == 1, let change else {
            throw ValidationError("Pass one of --grant, --revoke or --reset.")
        }
        guard Service(rawValue: change.1) != nil else {
            throw ValidationError("The service must be one of \(Service.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        if change.0 != .reset, appID == nil { throw ValidationError("--grant and --revoke need --app-id.") }
    }

    public func run() async throws {
        guard let change, let service = Service(rawValue: change.1) else { return }
        try await SandboxCommandService().setSimulatorPrivacy(
            options: options.values,
            simulatorID: simulator.id,
            privacy: .init(action: change.0, app_id: appID, service: service)
        )
    }
}

public struct SimulatorAppsCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "apps",
        abstract: "List the apps installed on the simulator, with the URL schemes each opens.",
        discussion: "Open a scheme's deep link with `tuist simulator open-url <scheme>://<path>`."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    public var jsonThroughNoora: Bool { true }

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public func run() async throws {
        try await SandboxCommandService().simulatorApps(options: options.values, simulatorID: simulator.id)
    }
}
