import Foundation
import TestCoverageAttribution
import Testing

@testable import TuistKit

/// Keep the cases in sync with the server's `command_line_test.exs`.
@Suite(.coverageAttribution)
struct CommandLineRedactorTests {
    @Test(arguments: [
        ["generate", "App", "AppTests", "--no-open"],
        ["generate", "--no-open", "App"],
        ["generate", "--configuration", "DebugStaging", "--path", "./App"],
        ["cache", "warm", "App", "--external-only", "--cache-profile", "only-external"],
        ["cache", "--print-hashes", "App"],
        ["test", "App", "--test-targets", "AppTests/LoginTests", "--device=iPhone", "--retry-count", "2"],
        ["test", "--without-building", "--shard-index", "0"],
        ["build", "App", "--", "-quiet", "-jobs", "4"],
        ["inspect", "bundle", "App.ipa", "--json"],
        ["xcodebuild", "-workspace", "App.xcworkspace", "build", "-scheme", "App", "-allowProvisioningUpdates"],
        ["xcodebuild", "test", "-only-testing:AppTests/LoginTests", "-enableCodeCoverage", "YES", "CODE_SIGNING_ALLOWED=NO"],
        ["xcodebuild", "test", "-destination", "platform=iOS Simulator,name=iPhone 17", "-scheme", "App"],
        ["xcodebuild", "build", "CODE_SIGN_IDENTITY=", "CODE_SIGNING_REQUIRED=NO", "-scheme", "App"],
        ["xcodebuild", "CODE_SIGN_IDENTITY=", "build", "-scheme", "App"],
        ["xcodebuild", "build", "-scheme", "App - Staging build", "-configuration", "Debug"],
        ["xcodebuild", "test", "-destination", "platform=iOS Simulator,name=Bob - iPhone", "-scheme", "App"],
        ["xcodebuild", "test", "-destination", "platform=iOS Simulator, name=iPhone 17, OS=26.0", "-scheme", "App"],
        ["clean", "--remote", "dependencies"],
        ["project", "show"],
        ["auth", "login"],
        [],
    ] as [[String]])
    func shows_the_command_lines_people_look_up_runs_by(arguments: [String]) {
        #expect(CommandLineRedactor(arguments).arguments == arguments)
    }

    @Test(arguments: [
        (
            ["auth", "login", "--email", "a@b.c", "--password", "S3CRET one"],
            "auth login --email [REDACTED] --password [REDACTED]"
        ),
        (["auth", "login", "--password=S3CRET"], "auth login --password=[REDACTED]"),
        (
            ["sandbox", "exec", "id", "--env", "A=S3CRET", "--env", "B=S3CRET", "--", "curl", "-H", "S3CRET"],
            "sandbox exec [REDACTED] --env [REDACTED] --env [REDACTED] -- [REDACTED]"
        ),
        (["exec", "--", "mysql", "-pS3CRET"], "exec -- [REDACTED]"),
        (["simulator", "type", "S3CRET"], "simulator type [REDACTED]"),
        (["gradle", "build", "-Ptoken=S3CRET", "-P", "token=S3CRET"], "gradle build [REDACTED]"),
        (["run", "App", "--", "--token", "S3CRET"], "run [REDACTED]"),
        (
            ["xcodebuild", "build", "API_KEY=S3CRET a -b", "-scheme", "App", "K[sdk=iphone*]=S3CRET"],
            "xcodebuild build API_KEY=[REDACTED] -scheme App K[sdk=iphone*]=[REDACTED]"
        ),
        (
            ["test", "App", "--", "-authenticationKeyID", "S3CRET", "OTHER_SWIFT_FLAGS=-DKEY=S3CRET"],
            "test App -- -authenticationKeyID [REDACTED] OTHER_SWIFT_FLAGS=[REDACTED]"
        ),
        (["run", "App", "-p", "S3CRET", "--mode", "S3CRET"], "run [REDACTED]"),
        (["exec", "sshpass", "-p", "S3CRET"], "exec sshpass [REDACTED]"),
        (["build", "--unknown-option", "S3CRET"], "build --unknown-option [REDACTED]"),
        (["generate", "--path", "https://user:S3CRET@tuist.dev"], "generate --path [REDACTED]"),
        (["share", "https://tuist.dev/?token=S3CRET"], "share [REDACTED]"),
    ] as [([String], String)])
    func hides_values_that_can_be_secrets(arguments: [String], expected: String) {
        #expect(CommandLineRedactor(arguments).arguments.joined(separator: " ") == expected)
    }

    @Test
    func hides_secrets_in_error_messages() {
        let subject = CommandLineRedactor(["xcodebuild", "build", "-scheme", "App", "API_KEY=S3CRET one"])

        #expect(
            subject.redact(
                errorMessage: "The command 'xcodebuild it's API_KEY=S3CRET one' terminated with the code 65:\nbad S3CRET one"
            ) == "The command 'xcodebuild [REDACTED]' terminated with the code 65:\nbad [REDACTED]"
        )
        let failedInstall = "The command 'swift package resolve' terminated with the code 1"
        #expect(subject.redact(errorMessage: failedInstall) == failedInstall)
        #expect(subject.redact(errorMessage: "Scheme App not found") == "Scheme App not found")

        let failedApp = "The command '/tmp/MyCLI login S3CRET' terminated with the code 1:\nThe command 'S3CRET' is unknown"
        for arguments in [["run"], ["run", "Demo", "login", "S3CRET"]] {
            #expect(
                CommandLineRedactor(arguments).redact(errorMessage: failedApp) ==
                    "The command '/tmp/MyCLI [REDACTED]' terminated with the code 1:\n[REDACTED]"
            )
        }
    }
}
