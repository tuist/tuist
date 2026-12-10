import Testing
@testable import TuistRunnerCommand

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

    @Test func command_takes_its_own_flags_from_among_xcodebuilds() throws {
        let command = try RemoteXcodeBuildCommand.parse(["build", "-scheme", "App", "--remote", "--detach", "--no-preview"])
        let (arguments, options) = RemoteXcodeBuildCommand.split(command.xcodebuildArguments, options: .init())

        #expect(arguments == ["build", "-scheme", "App"])
        #expect(options == .init(detach: true, preview: false))
        #expect(RemoteXcodeBuildCommand.delegatedArguments(in: ["xcodebuild", "build", "--remote"]) == ["build", "--remote"])
        #expect(RemoteXcodeBuildCommand.delegatedArguments(in: ["xcodebuild", "build", "-scheme", "App"]) == nil)
    }
}
