import FileSystem
import FileSystemTesting
import Foundation
import Path
import Testing
import TuistEnvironment
import TuistTesting
import TuistXcodeBuildProducts

import TestCoverageAttribution
@testable import TuistXcodeBuildProducts

@Suite(.coverageAttribution)
struct DerivedDataLocatorTests {
    private let subject = DerivedDataLocator()

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_uses_DERIVED_DATA_DIR_when_different_from_default() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let projectPath = temporaryDirectory.appending(component: "App.xcodeproj")

        let mockedEnvironment = try #require(Environment.mocked)
        let customDerivedDataPath = temporaryDirectory.appending(component: "custom-derived-data")
        mockedEnvironment.variables["DERIVED_DATA_DIR"] = customDerivedDataPath.pathString

        let result = try await subject.locate(for: projectPath)

        #expect(result == customDerivedDataPath)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_ignores_DERIVED_DATA_DIR_when_equal_to_default() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let projectPath = temporaryDirectory.appending(component: "App.xcodeproj")

        let mockedEnvironment = try #require(Environment.mocked)
        let defaultDerivedDataDirectory = try await Environment.current.derivedDataDirectory()
        mockedEnvironment.variables["DERIVED_DATA_DIR"] = defaultDerivedDataDirectory.pathString

        let result = try await subject.locate(for: projectPath)

        #expect(result != defaultDerivedDataDirectory)
        #expect(result.parentDirectory == defaultDerivedDataDirectory)
        #expect(result.basename.hasPrefix("App-"))
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_uses_BUILD_DIR_when_DERIVED_DATA_DIR_matches_default() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let projectPath = temporaryDirectory.appending(component: "App.xcodeproj")

        let mockedEnvironment = try #require(Environment.mocked)
        let defaultDerivedDataDirectory = try await Environment.current.derivedDataDirectory()
        mockedEnvironment.variables["DERIVED_DATA_DIR"] = defaultDerivedDataDirectory.pathString

        let customDerivedDataPath = temporaryDirectory.appending(component: "custom-derived-data")
        mockedEnvironment.variables["BUILD_DIR"] =
            customDerivedDataPath.appending(components: "Build", "Products", "Debug-iphonesimulator").pathString

        let result = try await subject.locate(for: projectPath)

        #expect(result == customDerivedDataPath)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_uses_BUILD_DIR_when_DERIVED_DATA_DIR_not_set() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let projectPath = temporaryDirectory.appending(component: "App.xcodeproj")

        let mockedEnvironment = try #require(Environment.mocked)
        let customDerivedDataPath = temporaryDirectory.appending(component: "custom-derived-data")
        mockedEnvironment.variables["BUILD_DIR"] =
            customDerivedDataPath.appending(components: "Build", "Products", "Debug").pathString

        let result = try await subject.locate(for: projectPath)

        #expect(result == customDerivedDataPath)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_falls_back_to_hash_based_path() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let projectPath = temporaryDirectory.appending(component: "App.xcodeproj")

        let defaultDerivedDataDirectory = try await Environment.current.derivedDataDirectory()

        let result = try await subject.locate(for: projectPath)

        #expect(result.parentDirectory == defaultDerivedDataDirectory)
        #expect(result.basename.hasPrefix("App-"))
    }

    @Test(.withMockedEnvironment())
    func locate_replaces_spaces_in_hash_based_path_prefix() async throws {
        let projectPath = try AbsolutePath(
            validating: "/Users/developer/Projects/Example App/Example App.xcodeproj"
        )

        let result = try await subject.locate(for: projectPath)

        #expect(result.basename == "Example_App-haqlyztoonwvfngqefjfdacmpopg")
    }

    @Test(
        .withMockedEnvironment(),
        arguments: [
            ("/private/tmp/checkout/Tuist.xcworkspace", "Tuist-dpjpnkssqpthzhhhfxjnhiqlkqag"),
            ("/tmp/checkout/Tuist.xcworkspace", "Tuist-dpjpnkssqpthzhhhfxjnhiqlkqag"),
            ("/private/var/folders/ab/T/checkout/Tuist.xcworkspace", "Tuist-bxjqiptddbsgrbdcigrcfulltmsb"),
            ("/private/etc/checkout/Tuist.xcworkspace", "Tuist-fjxftmuartejcyclfypinywdfaup"),
            ("/private/opt/checkout/Tuist.xcworkspace", "Tuist-gusvznatpyrclbbpwtdlpbarvsiu"),
        ]
    )
    func locate_hashes_the_path_xcode_standardizes(path: String, expectedBasename: String) async throws {
        let projectPath = try AbsolutePath(validating: path)

        let result = try await subject.locate(for: projectPath)

        #expect(result.basename == expectedBasename)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_hashes_the_path_xcode_standardizes_for_custom_absolute_location() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let customDerivedDataDirectory = temporaryDirectory.appending(component: "CustomDerivedData")
        let mockedEnvironment = try #require(Environment.mocked)
        mockedEnvironment.derivedDataLocationStub = .custom(customDerivedDataDirectory)

        let result = try await subject.locate(
            for: try AbsolutePath(validating: "/private/tmp/checkout/Tuist.xcworkspace")
        )

        #expect(result == customDerivedDataDirectory.appending(component: "Tuist-dpjpnkssqpthzhhhfxjnhiqlkqag"))
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_uses_workspace_name_without_hash_for_relative_location() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let projectPath = temporaryDirectory.appending(component: "Capivara.xcworkspace")

        let mockedEnvironment = try #require(Environment.mocked)
        mockedEnvironment.derivedDataLocationStub = try .relativeToWorkspace(RelativePath(validating: ".derived-data"))

        let result = try await subject.locate(for: projectPath)

        #expect(result == temporaryDirectory.appending(components: ".derived-data", "Capivara"))
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_uses_hash_based_path_for_custom_absolute_location() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let projectPath = temporaryDirectory.appending(component: "Capivara.xcworkspace")
        let customDerivedDataDirectory = temporaryDirectory.appending(component: "CustomDerivedData")

        let mockedEnvironment = try #require(Environment.mocked)
        mockedEnvironment.derivedDataLocationStub = .custom(customDerivedDataDirectory)

        let result = try await subject.locate(for: projectPath)

        #expect(result.parentDirectory == customDerivedDataDirectory)
        #expect(result.basename.hasPrefix("Capivara-"))
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_prefers_DERIVED_DATA_DIR_over_relative_location() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let projectPath = temporaryDirectory.appending(component: "Capivara.xcworkspace")

        let mockedEnvironment = try #require(Environment.mocked)
        mockedEnvironment.derivedDataLocationStub = try .relativeToWorkspace(RelativePath(validating: ".derived-data"))
        let buildDerivedDataPath = temporaryDirectory.appending(component: "build-derived-data")
        mockedEnvironment.variables["DERIVED_DATA_DIR"] = buildDerivedDataPath.pathString

        let result = try await subject.locate(for: projectPath)

        #expect(result == buildDerivedDataPath)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_uses_BUILD_DIR_when_nested_under_DERIVED_DATA_DIR() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let projectPath = temporaryDirectory.appending(component: "App.xcworkspace")

        let mockedEnvironment = try #require(Environment.mocked)
        let customRoot = temporaryDirectory.appending(component: "DerivedData")
        let projectDerivedData = customRoot.appending(component: "App-abcdefghijklmnopqrstuvwxzyab")
        mockedEnvironment.variables["DERIVED_DATA_DIR"] = customRoot.pathString
        mockedEnvironment.variables["BUILD_DIR"] =
            projectDerivedData.appending(components: "Build", "Products", "Debug-iphonesimulator").pathString

        let result = try await subject.locate(for: projectPath)

        #expect(result == projectDerivedData)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_uses_DERIVED_DATA_DIR_when_equal_to_BUILD_DIR() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let projectPath = temporaryDirectory.appending(component: "App.xcworkspace")

        let mockedEnvironment = try #require(Environment.mocked)
        let cliDerivedData = temporaryDirectory.appending(component: "cli-derived-data")
        mockedEnvironment.variables["DERIVED_DATA_DIR"] = cliDerivedData.pathString
        mockedEnvironment.variables["BUILD_DIR"] =
            cliDerivedData.appending(components: "Build", "Products", "Debug").pathString

        let result = try await subject.locate(for: projectPath)

        #expect(result == cliDerivedData)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_uses_DERIVED_DATA_DIR_when_BUILD_DIR_is_outside() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let projectPath = temporaryDirectory.appending(component: "App.xcworkspace")

        let mockedEnvironment = try #require(Environment.mocked)
        let cliDerivedData = temporaryDirectory.appending(component: "cli-derived-data")
        let unrelatedBuildRoot = temporaryDirectory.appending(component: "other-output")
        mockedEnvironment.variables["DERIVED_DATA_DIR"] = cliDerivedData.pathString
        mockedEnvironment.variables["BUILD_DIR"] =
            unrelatedBuildRoot.appending(components: "Build", "Products", "Debug").pathString

        let result = try await subject.locate(for: projectPath)

        #expect(result == cliDerivedData)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_reads_workspace_settings_absolute_location() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let workspacePath = temporaryDirectory.appending(component: "App.xcworkspace")
        let customRoot = temporaryDirectory.appending(component: "CustomDerivedData")
        try await writeWorkspaceSettings(
            workspacePath: workspacePath,
            style: "AbsolutePath",
            customLocation: customRoot.pathString
        )

        let result = try await subject.locate(for: workspacePath)

        #expect(result.parentDirectory == customRoot)
        #expect(result.basename.hasPrefix("App-"))
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_reads_workspace_settings_relative_location() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let workspacePath = temporaryDirectory.appending(component: "App.xcworkspace")
        try await writeWorkspaceSettings(
            workspacePath: workspacePath,
            style: "WorkspaceRelativePath",
            customLocation: "RelDerivedData"
        )

        let result = try await subject.locate(for: workspacePath)

        #expect(result == temporaryDirectory.appending(components: "RelDerivedData", "App"))
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_reads_xcodeproj_workspace_settings_location() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let projectPath = temporaryDirectory.appending(component: "App.xcodeproj")
        let customRoot = temporaryDirectory.appending(component: "CustomDerivedData")
        try await writeWorkspaceSettings(
            workspacePath: projectPath.appending(component: "project.xcworkspace"),
            style: "AbsolutePath",
            customLocation: customRoot.pathString
        )

        let result = try await subject.locate(for: projectPath)

        #expect(result.parentDirectory == customRoot)
        #expect(result.basename.hasPrefix("App-"))
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_ignores_DERIVED_DATA_DIR_matching_workspace_root() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let workspacePath = temporaryDirectory.appending(component: "App.xcworkspace")
        let customRoot = temporaryDirectory.appending(component: "CustomDerivedData")
        try await writeWorkspaceSettings(
            workspacePath: workspacePath,
            style: "AbsolutePath",
            customLocation: customRoot.pathString
        )

        let mockedEnvironment = try #require(Environment.mocked)
        mockedEnvironment.variables["DERIVED_DATA_DIR"] = customRoot.pathString

        let result = try await subject.locate(for: workspacePath)

        #expect(result.parentDirectory == customRoot)
        #expect(result.basename.hasPrefix("App-"))
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func locate_falls_back_when_workspace_settings_is_default() async throws {
        let temporaryDirectory = try #require(FileSystem.temporaryTestDirectory)
        let workspacePath = temporaryDirectory.appending(component: "App.xcworkspace")
        let globalCustomRoot = temporaryDirectory.appending(component: "GlobalCustom")
        try await writeWorkspaceSettings(
            workspacePath: workspacePath,
            style: "Default",
            customLocation: nil
        )

        let mockedEnvironment = try #require(Environment.mocked)
        mockedEnvironment.derivedDataLocationStub = .custom(globalCustomRoot)

        let result = try await subject.locate(for: workspacePath)

        #expect(result.parentDirectory == globalCustomRoot)
        #expect(result.basename.hasPrefix("App-"))
    }
}

private func writeWorkspaceSettings(
    workspacePath: AbsolutePath,
    style: String,
    customLocation: String?
) async throws {
    let fileSystem = FileSystem()
    let username = ProcessInfo.processInfo.userName
    let settingsPath = workspacePath.appending(
        components: "xcuserdata",
        "\(username).xcuserdatad",
        "WorkspaceSettings.xcsettings"
    )
    try await fileSystem.makeDirectory(at: settingsPath.parentDirectory)
    var entries = """
        <key>DerivedDataLocationStyle</key>
        <string>\(style)</string>
    """
    if let customLocation {
        entries += """

            <key>DerivedDataCustomLocation</key>
            <string>\(customLocation)</string>
        """
    }
    let plist = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    \(entries)
    </dict>
    </plist>
    """
    try await fileSystem.writeText(plist, at: settingsPath)
}
