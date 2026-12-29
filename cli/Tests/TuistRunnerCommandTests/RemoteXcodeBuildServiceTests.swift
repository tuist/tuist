import ArgumentParser
import FileSystem
import FileSystemTesting
import Foundation
import TestCoverageAttribution
import Testing
@testable import TuistRunnerCommand

@Suite(.coverageAttribution)
struct RemoteXcodeBuildServiceTests {
    @Test func request_reads_xcodebuild_arguments_in_any_order() throws {
        let request = try RemoteXcodeBuildService.request(from: [
            "-workspace", "App.xcworkspace", "test", "-scheme", "AppTests",
            "-only-testing:AppTests/LoginTests", "-only-testing", "AppTests/SignupTests/testEmail",
            "-destination", "platform=iOS Simulator,name=iPhone 17 Pro",
        ])

        #expect(request == .init(
            action: "test",
            scheme: "AppTests",
            destination: "platform=iOS Simulator,name=iPhone 17 Pro",
            workspace: "App.xcworkspace",
            onlyTesting: ["AppTests/LoginTests", "AppTests/SignupTests/testEmail"]
        ))
    }

    @Test func request_refuses_what_it_cannot_send() {
        #expect(throws: RemoteXcodeBuildError.missingScheme) {
            try RemoteXcodeBuildService.request(from: ["build"])
        }
        #expect(throws: RemoteXcodeBuildError.missingAction) {
            try RemoteXcodeBuildService.request(from: ["-scheme", "App"])
        }
        // A flag that would change the build must not be dropped silently.
        #expect(throws: RemoteXcodeBuildError.unsupportedArgument("-sdk")) {
            try RemoteXcodeBuildService.request(from: ["build", "-scheme", "App", "-sdk", "iphoneos"])
        }
    }

    @Test(.inTemporaryDirectory) func snapshot_rebuilds_the_worktree_from_the_commit_alone_without_touching_the_repository(
    ) throws {
        let directory = try #require(FileSystem.temporaryTestDirectory)
        let source = directory.appending(component: "source").pathString
        let checkout = directory.appending(component: "checkout").pathString
        try FileManager.default.createDirectory(atPath: source, withIntermediateDirectories: true)
        try git(["init", "--quiet", "--initial-branch=main"], in: source)
        try "one\n".write(toFile: "\(source)/App.swift", atomically: true, encoding: .utf8)
        try git(["add", "-A"], in: source)
        try git(["commit", "--quiet", "-m", "first"], in: source)
        try "two\n".write(toFile: "\(source)/App.swift", atomically: true, encoding: .utf8)
        try git(["commit", "--quiet", "-am", "second"], in: source)
        // Never pushed: the commit is local, with an edit and an untracked file on top.
        try "three\n".write(toFile: "\(source)/App.swift", atomically: true, encoding: .utf8)
        try "new\n".write(toFile: "\(source)/New.swift", atomically: true, encoding: .utf8)
        let refsBefore = try git(["for-each-ref"], in: source)
        let statusBefore = try git(["status", "--porcelain"], in: source)

        let snapshot = try RemoteGit(directory: source).snapshot(root: source)
        defer { try? FileManager.default.removeItem(at: snapshot.directory) }

        // What tuist-job-runner does with the upload.
        try git(["init", "--quiet", checkout], in: directory.pathString)
        try "\(snapshot.base)\n".write(toFile: "\(checkout)/.git/shallow", atomically: true, encoding: .utf8)
        try git(["fetch", "--quiet", snapshot.bundle.path, RemoteGit.bundleRef], in: checkout)
        try git(["checkout", "--quiet", snapshot.base], in: checkout)
        #expect(try git(["rev-list", "--count", "HEAD"], in: checkout) == "1")
        try git(["apply", "--binary", snapshot.patch.path], in: checkout)

        #expect(try String(contentsOfFile: "\(checkout)/App.swift", encoding: .utf8) == "three\n")
        #expect(try String(contentsOfFile: "\(checkout)/New.swift", encoding: .utf8) == "new\n")
        #expect(snapshot.ref == "refs/heads/main")
        #expect(snapshot.changedFiles == 2)
        #expect(try git(["for-each-ref"], in: source) == refsBefore)
        #expect(try git(["status", "--porcelain"], in: source) == statusBefore)
    }

    @Test func command_takes_its_own_flags_from_among_xcodebuilds() throws {
        let command = try RemoteXcodeBuildCommand.parse(["build", "-scheme", "App", "--remote", "--detach", "--no-preview"])
        let (arguments, options) = RemoteXcodeBuildCommand.split(command.xcodebuildArguments, options: .init())

        #expect(arguments == ["build", "-scheme", "App"])
        #expect(options == .init(detach: true, preview: false))
        #expect(RemoteXcodeBuildCommand.delegatedArguments(in: ["xcodebuild", "build", "--remote"]) == ["build", "--remote"])
        #expect(RemoteXcodeBuildCommand.delegatedArguments(in: ["xcodebuild", "build", "-scheme", "App"]) == nil)
    }

    @Test func command_shows_its_help_instead_of_sending_help_to_the_runner() async throws {
        let command = try RemoteXcodeBuildCommand.parse(["--remote", "--help"])

        await #expect(throws: CleanExit.self) { try await command.run() }
    }
}

@Suite(.coverageAttribution)
struct RemoteGradleTests {
    @Test(.inTemporaryDirectory) func gradle_runs_the_nearest_wrapper_within_the_repository() throws {
        let root = try #require(FileSystem.temporaryTestDirectory).pathString
        try FileManager.default.createDirectory(atPath: "\(root)/android/app/src", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: "\(root)/android/gradlew", contents: nil)

        #expect(try RemoteXcodeBuildService.gradleWrapperDirectory(from: "\(root)/android/app/src", root: root) == "android")
        #expect(try RemoteXcodeBuildService.gradleWrapperDirectory(from: "\(root)/android", root: root) == "android")
        // Without one up to the root, there is nothing to run.
        #expect(throws: RemoteXcodeBuildError.missingGradleWrapper) {
            try RemoteXcodeBuildService.gradleWrapperDirectory(from: root, root: root)
        }
        FileManager.default.createFile(atPath: "\(root)/gradlew", contents: nil)
        #expect(try RemoteXcodeBuildService.gradleWrapperDirectory(from: root, root: root) == ".")
    }

    @Test func command_keeps_gradles_options_and_takes_its_own() throws {
        let command = try RemoteGradleCommand.parse([":app:assembleDebug", "--remote", "-Pflavor=demo", "--detach", "--info"])
        let (arguments, options) = RemoteXcodeBuildCommand.split(command.gradleArguments, options: .init())

        #expect(arguments == [":app:assembleDebug", "-Pflavor=demo", "--info"])
        #expect(options == .init(detach: true, preview: true))
    }
}

@discardableResult
private func git(_ arguments: [String], in directory: String) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git", "-C", directory, "-c", "user.name=Tuist", "-c", "user.email=tests@tuist.dev"] + arguments
    let output = Pipe()
    process.standardOutput = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw RemoteXcodeBuildError.git("git \(arguments.joined(separator: " ")) failed")
    }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}
