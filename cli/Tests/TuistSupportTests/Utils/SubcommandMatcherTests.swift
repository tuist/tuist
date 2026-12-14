import TestCoverageAttribution
import Testing
@testable import TuistSupport

@Suite(.coverageAttribution)
struct SubcommandMatcherTests {
    private let root = SubcommandNode(
        name: "tuist",
        subcommands: [
            SubcommandNode(
                name: "organization",
                subcommands: [
                    SubcommandNode(name: "create"),
                    SubcommandNode(name: "list"),
                    SubcommandNode(name: "show"),
                    SubcommandNode(name: "delete"),
                    SubcommandNode(
                        name: "remove",
                        subcommands: [
                            SubcommandNode(name: "member"),
                            SubcommandNode(name: "invite"),
                            SubcommandNode(name: "sso"),
                        ]
                    ),
                ]
            ),
            SubcommandNode(
                name: "auth",
                subcommands: [
                    SubcommandNode(name: "login"),
                    SubcommandNode(name: "logout"),
                    SubcommandNode(name: "whoami"),
                    SubcommandNode(name: "token", isDisplayed: false),
                ]
            ),
            SubcommandNode(
                name: "generate",
                hasDefaultSubcommand: true,
                subcommands: [
                    SubcommandNode(name: "run"),
                    SubcommandNode(name: "list"),
                    SubcommandNode(name: "show"),
                ]
            ),
            SubcommandNode(
                name: "scaffold",
                acceptsPositionalArguments: true,
                subcommands: [
                    SubcommandNode(name: "list"),
                ]
            ),
            SubcommandNode(name: "analytics-upload", isDisplayed: false),
        ]
    )

    @Test func suggests_top_level_subcommand_for_typo() {
        let match = SubcommandMatcher.match(arguments: ["orgnization"], root: root)

        #expect(
            match == UnknownSubcommandMatch(
                unknownSubcommand: "orgnization",
                commandPath: ["tuist"],
                suggestions: ["organization"]
            )
        )
        #expect(
            match?.formattedMessage == """
            Error: Unknown command 'orgnization' for 'tuist'.
            Did you mean 'organization'?
            Run 'tuist --help' to see available commands.
            """
        )
    }

    @Test func suggests_nested_subcommand_for_transposition() {
        let match = SubcommandMatcher.match(arguments: ["organization", "craete"], root: root)

        #expect(
            match == UnknownSubcommandMatch(
                unknownSubcommand: "craete",
                commandPath: ["tuist", "organization"],
                suggestions: ["create"]
            )
        )
        #expect(
            match?.formattedMessage == """
            Error: Unknown command 'craete' for 'tuist organization'.
            Did you mean 'create'?
            Run 'tuist organization --help' to see available commands.
            """
        )
    }

    @Test func suggests_deeply_nested_subcommand() {
        let match = SubcommandMatcher.match(arguments: ["organization", "remove", "memebr"], root: root)

        #expect(
            match == UnknownSubcommandMatch(
                unknownSubcommand: "memebr",
                commandPath: ["tuist", "organization", "remove"],
                suggestions: ["member"]
            )
        )
    }

    @Test func excludes_hidden_subcommands_from_suggestions() {
        let match = SubcommandMatcher.match(arguments: ["auth", "tokn"], root: root)

        #expect(
            match == UnknownSubcommandMatch(
                unknownSubcommand: "tokn",
                commandPath: ["tuist", "auth"],
                suggestions: []
            )
        )
        #expect(
            match?.formattedMessage == """
            Error: Unknown command 'tokn' for 'tuist auth'.
            Run 'tuist auth --help' to see available commands.
            """
        )
    }

    @Test func ignores_positional_arguments_for_commands_with_default_subcommand() {
        let match = SubcommandMatcher.match(arguments: ["generate", "MyApp"], root: root)

        #expect(match == nil)
    }

    @Test func ignores_unknown_flags() {
        let match = SubcommandMatcher.match(arguments: ["organization", "--unknown"], root: root)

        #expect(match == nil)
    }

    @Test func ignores_extra_arguments_to_leaf_commands() {
        let match = SubcommandMatcher.match(arguments: ["auth", "login", "extra"], root: root)

        #expect(match == nil)
    }

    @Test func ignores_positional_arguments_for_commands_accepting_positionals() {
        let match = SubcommandMatcher.match(arguments: ["scaffold", "my-template"], root: root)

        #expect(match == nil)
    }

    @Test func ignores_built_in_help_subcommand() {
        let match = SubcommandMatcher.match(arguments: ["help", "nonexistent"], root: root)

        #expect(match == nil)
    }

    @Test func prefers_distance_one_match_over_further_matches() {
        let match = SubcommandMatcher.match(arguments: ["auth", "logn"], root: root)

        #expect(match?.suggestions == ["login"])
    }
}
