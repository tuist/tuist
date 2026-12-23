import Foundation
import TestCoverageAttribution
import Testing

@testable import TuistLogging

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

    @Test(arguments: [
        (
            "fatal: unable to access 'https://user:S3CRET@github.com/a/b/': 403",
            "fatal: unable to access 'https://[REDACTED]@github.com/a/b/': 403"
        ),
        (
            "fatal: unable to access 'https://user:S3CRETS3C... (truncated)",
            "fatal: unable to access 'https://user:[REDACTED] (truncated)"
        ),
        (
            #"password="abc, operationInput: Input(name: "NPM", value: "S3CRET")"#,
            "password=[REDACTED]"
        ),
        ("GET https://a.dev/c?sp=r&sig=S3CRET%3D failed", "GET https://a.dev/c?sp=r&sig=REDACTED failed"),
        ("remote: gh" + "p_S3CRETS3CRET is expired", "remote: [REDACTED] is expired"),
        ("Request failed: Bearer ey" + "JS3CRETS3.eyJS3CRET.S3CRET", "Request failed: Bearer [REDACTED]"),
        ("export VERCEL_BYPASS_TOKEN=S3CRET done", "export VERCEL_BYPASS_TOKEN=[REDACTED] done"),
        ("export API_KEY=\"S3CRET two\" done", "export API_KEY=[REDACTED] done"),
        ("{\"access_token\": \"S3CRET\", \"id\": 1}", "{\"access_token\": [REDACTED], \"id\": 1}"),
        ("X-Api-Key: S3CRETS3CRETS3CRET", "X-Api-Key: [REDACTED]"),
        ("usage: login --password S3CRET --verbose", "usage: login --password [REDACTED] --verbose"),
        (
            "Authorization: token S3CRETS3CRET",
            "Authorization: token [REDACTED]"
        ),
        (
            "> Authorization: Bearer SECRETSECRET",
            "> Authorization: Bearer [REDACTED]"
        ),
        (
            "clone 'https://user:1234-S3CRET... (truncated)",
            "clone 'https://user:[REDACTED] (truncated)"
        ),
        (
            "export API_TOKEN\\=S3CRET done",
            "export API_TOKEN\\=[REDACTED] done"
        ),
        (
            "    API_TOKEN = S3CRET",
            "    API_TOKEN = [REDACTED]"
        ),
        (
            "https%3A%2F%2Fuser%3Agh" + "p_S3CRETS3CRET%40github.com",
            "https%3A%2F%2Fuser%3A[REDACTED]%40github.com"
        ),
        (
            "{\"password\":\"ab\\\"cd S3CRET\"}",
            "{\"password\":[REDACTED]}"
        ),
        (
            "The command 'xcodebuild test API_TOKEN=S3CRET' terminated with the code 65",
            "The command 'xcodebuild test [REDACTED]' terminated with the code 65"
        ),
    ] as [(String, String)])
    func hides_secrets_a_tool_printed(message: String, expected: String) {
        #expect(CommandLineRedactor(["install"]).redact(errorMessage: message) == expected)
    }

    @Test(arguments: [
        "Could not connect to https://tuist.dev:8080/api: timed out",
        "Failed to clone ssh://git@github.com/tuist/tuist.git",
        "error: unexpected token: expected '}'",
        "The token is invalid or expired. Run tuist auth login",
        "Unknown option '--token'",
        "Couldn't resolve https://github.com: basic authentication required",
        "Target App-3 has 12 duplicated keys in Sources/TokenStore.swift:42:10",
        "Missing expected argument '--token <token>'",
        "The option --token is required",
        "{\"token\": null, \"id\": 1}",
    ])
    func keeps_ordinary_error_messages(message: String) {
        #expect(CommandLineRedactor(["install"]).redact(errorMessage: message) == message)
    }

    @Test
    func hides_a_secret_longer_than_the_regular_expression_engine_can_match() {
        let message = "API_TOKEN=" + String(repeating: "S3CRET", count: 200_000)
        #expect(CommandLineRedactor(["install"]).redact(errorMessage: message) == "API_TOKEN=[REDACTED]")
    }

    @Test
    func keeps_the_end_of_a_long_log_message() {
        let warnings = String(repeating: "warning: API_TOKEN=S3CRET\n", count: 5000)
        let message = CommandLineRedactor(["install"]).redact(logMessage: warnings + "error: the cause")
        #expect(message == warnings.replacingOccurrences(of: "S3CRET", with: "[REDACTED]") + "error: the cause")
    }

    @Test
    func hides_an_environment_variables_value_that_a_tool_printed_alone() {
        let subject = CommandLineRedactor(["sandbox", "exec", "id", "--env", "A=S3CRET", "--env", "B=true"])
        #expect(subject.redact(errorMessage: "bad S3CRET, true") == "bad [REDACTED], true")
    }

    @Test
    func redacting_an_error_message_again_changes_nothing() {
        let subject = CommandLineRedactor(["xcodebuild", "test", "DIR=build"])
        let message = "The command 'xcodebuild test DIR=build' terminated with the code 65:\nbuild/build failed"
        let redacted = subject.redact(errorMessage: message)
        #expect(CommandLineRedactor(subject.arguments).redact(errorMessage: redacted) == redacted)
    }

    @Test
    func hides_secrets_in_error_messages() {
        let subject = CommandLineRedactor(["xcodebuild", "build", "-scheme", "App", "API_KEY=S3CRET one"])

        #expect(
            subject.redact(
                errorMessage: "The command 'xcodebuild it's API_KEY=S3CRET one' terminated with the code 65:\nbad S3CRET one"
            ) == "The command 'xcodebuild [REDACTED]' terminated with the code 65:\nbad [REDACTED]"
        )
        #expect(
            CommandLineRedactor(["xcodebuild", "API_URL=https://bob:S3CRET@tuist.dev/a?token=S3CRET", "KEY=S3CRET=="])
                .redact(errorMessage: #"No https://bob:S3CRET@tuist.dev/a?token=S3CRET, export KEY\=S3CRET\=\="#) ==
                #"No [REDACTED], export KEY\=[REDACTED]"#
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

    @Test
    func hides_build_settings_xcodebuild_prints() {
        let subject = CommandLineRedactor([
            "xcodebuild", "build", "-scheme", "App", "API_KEY=S3CRET one", #"QUOTED=S3CRET "two" \three"#,
            "TOKEN[sdk=iphoneos*]=S3CRET", "SYMROOT=/tmp/App", "KEY=S3$CRET ==", "CODE_SIGNING_ALLOWED=NO",
        ])

        let output = subject.redact(buildOutput: #"""
        Command line invocation:
            /usr/bin/xcodebuild build -scheme App "API_KEY=S3CRET one" "QUOTED=S3CRET \"two\" \\three" "TOKEN[sdk=iphoneos*]=S3CRET" SYMROOT=/tmp/App CODE_SIGNING_ALLOWED=NO

        Build settings from command line:
            API_KEY = S3CRET one
            CODE_SIGNING_ALLOWED = NO
            QUOTED = S3CRET "two" \three
            TOKEN = iphoneos*]=S3CRET
            export SYMROOT\=/tmp/App
            export KEY\=S3\$CRET\ \=\=
            export KEY="S3$CRET =="
        CompileC /tmp/App/main.o
        """#)

        #expect(output == #"""
        Command line invocation:
            /usr/bin/xcodebuild build -scheme App "API_KEY=[REDACTED]" "QUOTED=[REDACTED]" "TOKEN[sdk=iphoneos*]=[REDACTED]" SYMROOT=[REDACTED] CODE_SIGNING_ALLOWED=NO

        Build settings from command line:
            API_KEY = [REDACTED]
            CODE_SIGNING_ALLOWED = NO
            QUOTED = [REDACTED]
            TOKEN = [REDACTED]
            export SYMROOT\=[REDACTED]
            export KEY\=[REDACTED]
            export KEY="[REDACTED]"
        CompileC /tmp/App/main.o
        """#)
    }
}
