import ArgumentParser
import Foundation
import TuistNooraExtension
import TuistServer

public struct SimulatorCommand: AsyncParsableCommand {
    public init() {}

    public static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "simulator",
            abstract: "Boot iOS simulators on your account's Tuist Macs and drive them from any machine.",
            discussion: """
            Each simulator runs on one of the account's macOS sandboxes, which up to 6 of its simulators share, and \
            sees only its own device. Build the app on that sandbox (`tuist sandbox sync` and `tuist sandbox exec`), \
            then `launch --app-path` installs and opens it. A simulator unused for 15 minutes is deleted.
            """,
            subcommands: [
                SimulatorCreateCommand.self,
                SimulatorListCommand.self,
                SimulatorDeleteCommand.self,
                SimulatorLaunchCommand.self,
                SimulatorOpenURLCommand.self,
                SimulatorDescribeUICommand.self,
                SimulatorScreenshotCommand.self,
                SimulatorTapCommand.self,
                SimulatorSwipeCommand.self,
                SimulatorTypeCommand.self,
                SimulatorKeyCommand.self,
                SimulatorButtonCommand.self,
            ]
        )
    }
}

/// The simulator a command acts on.
struct SimulatorID: ParsableArguments {
    @Argument(help: "Simulator UUID, as `tuist simulator create` and `list` print it.")
    var simulatorID: String

    func validate() throws {
        guard UUID(uuidString: simulatorID) != nil else { throw ValidationError("Simulator ID must be a UUID.") }
    }
}

public struct SimulatorCreateCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Boot a simulator and print its ID once it is ready."
    )

    @OptionGroup var options: SandboxOptions

    @Option(name: .long, help: "The device type's name, such as \"iPhone 17 Pro\".")
    var device: String

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().createSimulator(options: options.values, device: device)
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

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().deleteSimulator(options: options.values, simulatorID: simulator.simulatorID)
    }
}

public struct SimulatorLaunchCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "launch",
        abstract: "Launch an app on the simulator, installing it first with --app-path."
    )

    @OptionGroup var simulator: SimulatorID
    @OptionGroup var options: SandboxOptions

    @Option(name: .long, help: "The app's bundle identifier. Optional with --app-path, whose .app names it.")
    var appID: String?

    @Option(
        name: .long,
        help: "An .app on the simulator's sandbox, absolute or relative to its workspace, such as build/dd/Build/Products/Debug-iphonesimulator/App.app."
    )
    var appPath: String?

    public var jsonThroughNoora: Bool { true }

    public func validate() throws {
        guard appID != nil || appPath != nil else { throw ValidationError("Pass --app-id, --app-path, or both.") }
    }

    public func run() async throws {
        try await SandboxCommandService().launchSimulatorApp(
            options: options.values,
            simulatorID: simulator.simulatorID,
            appID: appID,
            appPath: appPath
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
    var url: String
    @OptionGroup var options: SandboxOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().openSimulatorURL(options: options.values, simulatorID: simulator.simulatorID, url: url)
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

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().describeSimulatorUI(options: options.values, simulatorID: simulator.simulatorID)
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

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().simulatorScreenshot(
            options: options.values,
            simulatorID: simulator.simulatorID,
            localPath: out
        )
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

    public func validate() throws {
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
            simulatorID: simulator.simulatorID,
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

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().sendSimulatorInput(
            options: options.values,
            simulatorID: simulator.simulatorID,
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
    @Argument(help: "The text to type.") var text: String
    @OptionGroup var options: SandboxOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().sendSimulatorInput(
            options: options.values,
            simulatorID: simulator.simulatorID,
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
    @Argument(help: "The HID usage code, 0-255.") var code: Int
    @OptionGroup var options: SandboxOptions

    public var jsonThroughNoora: Bool { true }

    public func validate() throws {
        guard (0 ... 255).contains(code) else { throw ValidationError("The key code must be between 0 and 255.") }
    }

    public func run() async throws {
        try await SandboxCommandService().sendSimulatorInput(
            options: options.values,
            simulatorID: simulator.simulatorID,
            input: .init(input: .key, key: code),
            done: "Pressed key \(code)."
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
    @Argument(help: "home, lock, side-button, siri or apple-pay.") var button: Button
    @OptionGroup var options: SandboxOptions

    public var jsonThroughNoora: Bool { true }

    public func run() async throws {
        try await SandboxCommandService().sendSimulatorInput(
            options: options.values,
            simulatorID: simulator.simulatorID,
            input: .init(button: ServerSimulatorButton(rawValue: button.rawValue), input: .button),
            done: "Pressed \(button.rawValue)."
        )
    }
}
