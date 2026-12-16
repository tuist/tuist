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
            Each iOS simulator runs on one of the account's Macs, which up to 3 of its simulators share, and each Android \
            emulator (`create --platform android`) on one of its Linux sandboxes, which up to 3 share; each sees only its \
            own device. Install an app from a Preview (`tuist share` of a build for `-sdk iphonesimulator`, or of an \
            APK) or from a local .app or .apk with `install`, or pass --preview to `create`. A simulator unused for 15 \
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
                SimulatorKeyCommand.self,
                SimulatorButtonCommand.self,
                SimulatorLogsCommand.self,
                SimulatorCrashesCommand.self,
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

    @Option(name: .long, help: "A Preview's ID or link to install and launch once the simulator is booted.")
    var preview: String?

    @Flag(name: .long, help: "Show the simulator in a window once it's booted, as `tuist simulator open` does (macOS only).")
    var open = false

    public var jsonThroughNoora: Bool { true }

    public func validate() throws {
        if open, platform == .android { throw ValidationError("--open shows iOS simulators only.") }
    }

    public func run() async throws {
        try await SandboxCommandService().createSimulator(
            options: options.values,
            platform: platform.rawValue,
            device: device,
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
        discussion: "Each element has its AXLabel, AXUniqueId, AXValue, role and frame in points, which tap and swipe take."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    public mutating func validate() throws {
        try simulator.resolve()
    }

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().describeSimulatorUI(options: options.values, simulatorID: simulator.id)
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

public struct SimulatorTapCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "tap",
        abstract: "Tap a point, or the element with an accessibility identifier or label."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(help: "Points from the left, as describe-ui's frames give them; not screenshot pixels.") var x: Double?
    @Option(help: "Points from the top.") var y: Double?
    @Option(name: .customLong("id"), help: "The element's accessibility identifier.") var elementID: String?
    @Option(help: "The element's accessibility label.") var label: String?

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
            input: .init(id: elementID, input: .tap, label: label, x: x, y: y),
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
            input: .init(end_x: endX, end_y: endY, input: .swipe, x: x, y: y),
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
            input: .init(input: ._type, text: text),
            done: "Typed \(text.count) characters."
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
            input: .init(input: .key, key: keyCode),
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
            input: .init(button: ServerSimulatorButton(rawValue: button.rawValue), input: .button),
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
