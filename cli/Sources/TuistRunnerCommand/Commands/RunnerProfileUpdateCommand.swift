import ArgumentParser
import Foundation
import TuistNooraExtension
import TuistServer

public struct RunnerProfileUpdateCommand: AsyncParsableCommand, NooraReadyCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "update",
        abstract: "Change a profile's machine shape, Xcode version, account image, or the branches that save its cache volumes. Omitted options keep their value."
    )

    @Argument(help: "Profile name, without the runs-on label prefix.")
    var name: String

    @Option(name: .long, help: "vCPUs of an available shape for the profile's platform. Pass with --memory-gb.")
    var vcpus: Int?

    @Option(name: .customLong("memory-gb"), help: "Memory in GB of an available shape for the profile's platform.")
    var memoryGB: Int?

    @Option(name: .customLong("xcode-version"), help: "An available Xcode version for a macOS profile.")
    var xcodeVersion: String?

    @Option(
        name: .customLong("image"),
        help: "ID of a converted account image for a Linux profile's jobs."
    )
    var imageID: String?

    @Flag(
        name: .customLong("clear-image"),
        help: "Run a Linux profile's jobs on the Tuist runner image again instead of an account image."
    )
    var clearImage = false

    @OptionGroup var cacheOptions: RunnerProfileCacheOptions

    @OptionGroup var options: RunnerProfileOptions

    var changes: RunnerProfileChanges {
        RunnerProfileChanges(
            vcpus: vcpus,
            memoryGB: memoryGB,
            xcodeVersion: xcodeVersion,
            // The server reads an empty ID as no image: the generated client can't send null.
            accountImageID: clearImage ? "" : imageID,
            saveCacheFromAllBranches: cacheOptions.saveCacheFromAllBranches,
            saveCacheFromDefaultBranch: cacheOptions.saveCacheFromDefaultBranch,
            saveCacheFromBranches: cacheOptions.branches
        )
    }

    public var jsonThroughNoora: Bool { true }

    public func validate() throws {
        if clearImage, imageID != nil {
            throw ValidationError("Pass either --image or --clear-image.")
        }
        if changes == RunnerProfileChanges() {
            throw ValidationError("Pass at least one option to change.")
        }
    }

    public func run() async throws {
        try await RunnerProfileUpdateCommandService().run(
            name: name,
            changes: changes,
            account: options.account,
            path: options.path,
            json: options.json
        )
    }
}
