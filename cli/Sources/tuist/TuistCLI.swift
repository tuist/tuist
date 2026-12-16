import Foundation
import Path
import SwifterPMCore
import TuistAlert
import TuistCargoCommand
import TuistConstants
import TuistSupport

@main
@_documentation(visibility: private)
private enum TuistCLI {
    static func main() async throws {
        CargoCommand.runsInTuistExecutable()
        if let arguments = CargoCommand.hookArguments(in: CommandLine.arguments) {
            exit(await CargoCommand.runHook(arguments))
        }
        if let arguments = CargoCommand.delegatedArguments(in: CommandLine.arguments),
           ["__compiler", "__native", "__script", "__test"].contains(arguments.first ?? "")
        {
            exit(await CargoCommand.runHook(arguments))
        }
        try await SwifterPM.withWarningHandler({ AlertController.current.warning(.alert("\($0)")) }) {
            let statusReporter = ProgramStatusReporter()
            try await ProgramStatusReporter.$current.withValue(statusReporter) {
                try await statusReporter.withCommandStatus {
                    try await Constants.$version.withValue(releaseVersion) {
                        try await initDependencies { sessionPaths in
                            try await TuistCommand.main(
                                logFilePath: sessionPaths.logFilePath,
                                sessionDirectory: sessionPaths.sessionDirectory,
                                networkFilePath: sessionPaths.networkFilePath
                            )
                        }
                    }
                }
            }
        }
    }
}
