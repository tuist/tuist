import Foundation
import TuistLogging

/// Hides the values on a command line that can be secrets, such as `--password`, a sandbox's `--env NAME=VALUE`, a
/// forwarded command, or an Xcode build setting, before a run reports it. Everyone who can read a run reads its command
/// line: for a public project, everyone.
///
/// Values are hidden unless they are known to be harmless, so an option missing from the lists below shows its name only.
/// The server applies the same rules to what older versions report (`Tuist.CommandEvents.CommandLine`; keep the lists in
/// sync).
struct CommandLineRedactor {
    /// Commands whose operands are targets, schemes, paths and build settings. The operands of any other command are
    /// hidden after its subcommand.
    private static let commandsWithVisibleOperands: Set<String> = [
        "build", "cache", "clean", "coverage", "dump", "edit", "generate", "graph", "hash", "inspect", "install",
        "migration", "registry", "setup", "share", "teardown", "test", "xcodebuild",
    ]

    /// Options of those commands whose values are never secrets.
    private static let optionsWithVisibleValues: Set<String> = [
        "-p", "--path", "-P", "--project", "-C", "--configuration", "--configurations", "--skip-configurations",
        "--filter-configurations", "--scheme", "--platform", "--platforms", "--device", "--os", "--destination",
        "--derived-data-path", "-T", "--result-bundle-path", "--test-plan", "--test-targets", "--skip-test-targets",
        "--cache-profile", "--build-output-path", "--output-path", "--run-report-path", "--format", "--page",
        "--page-size", "--retry-count", "--git-branch", "--git-ref", "--branch", "--commit", "--status", "--sort-by",
        "--sort-order", "--inspect-mode", "--mode", "--shard-index", "--shard-total", "--shard-min", "--shard-max",
        "--shard-max-duration", "--shard-granularity", "--shard-reference", "--shard-plan-id", "--shard-archive-path",
        "-scheme", "-project", "-workspace", "-target", "-configuration", "-destination", "-sdk", "-arch", "-testPlan",
        "-xctestrun", "-only-testing", "-skip-testing", "-only-test-configuration", "-skip-test-configuration",
        "-derivedDataPath", "-resultBundlePath", "-archivePath", "-exportPath", "-exportOptionsPlist",
        "-clonedSourcePackagesDirPath", "-packageCachePath", "-xcconfig", "-toolchain", "-jobs", "-resultBundleVersion",
        "-test-iterations", "-parallel-testing-enabled", "-parallel-testing-worker-count",
        "-maximum-parallel-testing-workers", "-maximum-concurrent-test-simulator-destinations", "-enableCodeCoverage",
        "-destination-timeout",
    ]

    /// Options that take no value, so the argument after them is an operand.
    private static let switches: Set<String> = [
        "-c", "-d", "-m", "-n", "-o", "-t", "-u", "--force-refresh", "--lines", "--remote",
        "--skip-macro-support-targets", "--binary-cache", "--no-binary-cache", "--build-only", "--clean",
        "--external-only", "--generate", "--generate-only", "--json", "--no-open", "--no-selective-testing",
        "--no-snapshots", "--no-upload", "--only-current-directory", "--open", "--permanent", "--print-hashes",
        "--quiet", "--rosetta", "--selective", "--shard-skip-upload", "--skip-external-dependencies",
        "--skip-quarantine", "--skip-ui-tests", "--skip-unit-tests", "--snapshots", "--update", "--upload", "--verbose",
        "--without-building", "-allTargets", "-allowProvisioningDeviceRegistration", "-allowProvisioningUpdates",
        "-disable-concurrent-destination-testing", "-disableAutomaticPackageResolution", "-exportArchive",
        "-hideShellScriptEnvironment", "-json", "-onlyUsePackageVersionsFromResolvedFile", "-quiet",
        "-resolvePackageDependencies", "-retry-tests-on-failure", "-run-tests-until-failure", "-showBuildSettings",
        "-showBuildTimingSummary", "-skipMacroValidation", "-skipPackagePluginValidation",
        "-skipPackageSignatureValidation", "-skipPackageUpdates", "-skipUnavailableActions", "-verbose",
    ]

    /// Secrets in what a tool printed, which the command line says nothing about: a private key, a URL's userinfo (also when
    /// the message was cut inside it), known token formats, an authorization header, and values with a secret's name. The
    /// first group stays.
    private static let secretsInOutput = [
        ##"(?s)(-----BEGIN [A-Z ]{0,40}PRIVATE KEY).*+"##,
        ##"(?s)(://)(?!git@)[^/\s@"]++(?=@)"##,
        ##"(?s)(://[^/\s:@\["]{1,255}:)(?![0-9]{1,5}\.{0,3}(?:[^\w.~%!$&*+=-]|$))[^/\s@"]++(?!@)"##,
        ##"(?s)()(?:\b|(?<=_)|(?<=%[0-9A-Fa-f]{2}))(?:gh[pousr]_|github_pat_|glpat-|npm_(?!config|lifecycle|package|node|execpath|command)|xox[abeprs]-|xapp-|sk-|[rs]k_live_|[rs]k_test_|AKIA|ASIA|AIza|ATATT|ATCTT|ATBB|tuist_[0-9a-f]{8}-)[A-Za-z0-9_-]{8,}+"##,
        ##"(?s)()(?:\b|(?<=_)|(?<=%[0-9A-Fa-f]{2}))eyJ[A-Za-z0-9_-]{8,}+[A-Za-z0-9_.-]*+"##,
        ##"(?s)(?i)(\bauthorization: ?(?:bearer|basic|token) )[^\s"\x27]++"##,
        ##"(?s)(?i)(\b(?:bearer|basic) )(?=\S{0,200}[0-9])[A-Za-z0-9._~+/=-]{8,}+"##,
        ##"(?s)(?i)((?:\##(secretNames))[a-z0-9_-]{0,40}(?:\\?=| = |\\?"\s?:\s?))(?=\S)(?!\[REDACTED\])(?!(?:null|nil|true|false)(?![^\s,}\])]))(?:\\"(?:[^"\\]++|\\(?!"))*+(?:\\")?|"(?:[^"\\]++|\\.)*+"?|\x27[^\x27]*+\x27?|\S++)"##,
        ##"(?s)(?i)((?:\##(secretNames))[a-z0-9_-]{0,40}: ?)(?!\S{0,200}(?:://|\.[a-z]{1,10}(?::|\s|$)))(?=\S{0,200}[0-9])\S{16,}+"##,
        ##"(?s)(?i)(--[a-z-]{0,40}(?:\##(secretNames))[a-z-]{0,40} )(?=[^\s<\[-])(?!(?:is|to|or|and|must|was|with|for|requires?|option|flag|argument|cannot)(?=[\s.,;:]|$))\S++"##,
    ]

    private static let secretNames =
        "password|passwd|passphrase|token|secret|api[_-]?key|access[_-]?key|private[_-]?key|credential"

    /// Longer values overflow the regular expression engine's stack, which then matches nothing. The server keeps 240
    /// characters.
    private static let maximumErrorMessageLength = 50000

    private static let harmlessValues: Set<String> = ["YES", "NO", "true", "false", CredentialRedactor.placeholder]

    /// The command line to report.
    let arguments: [String]
    private let hiddenValues: [String]
    private let isRun: Bool

    init(_ arguments: [String]) {
        var output: [String] = []
        var hidden: [String] = []
        let showsOperands = arguments.first.map(Self.commandsWithVisibleOperands.contains) ?? false
        // The option the next argument is the value of.
        var option: String?

        func hide(_ value: String, prefix: String = "") {
            hidden.append(value)
            // Consecutive hidden arguments show as one.
            if prefix.isEmpty, output.last?.hasSuffix(CredentialRedactor.placeholder) == true { return }
            output.append(prefix + CredentialRedactor.placeholder)
        }

        for (index, argument) in arguments.enumerated() {
            // `tuist run` forwards the app's arguments.
            if index > 0, arguments.first == "run" {
                hide(argument)
                continue
            }

            if argument == "--" {
                output.append(argument)
                option = nil
                if showsOperands { continue }
                // A command to run elsewhere, or an app's arguments.
                arguments[(index + 1)...].forEach { hide($0) }
                break
            }

            // A lone dash is a word of a name such as `App - Staging`.
            if argument.hasPrefix("-"), argument != "-" {
                option = nil
                let separator = argument.firstIndex { $0 == "=" || $0 == ":" }
                let name = String(argument[..<(separator ?? argument.endIndex)])
                let showsValue = showsOperands && Self.optionsWithVisibleValues.contains(name)
                // An unknown single-dash option can have its value attached, as in `-ps3cret`.
                guard showsValue || Self.matches(name, showsOperands ? "--?[A-Za-z][A-Za-z0-9-]*" : "--[A-Za-z][A-Za-z0-9-]*")
                else {
                    hide(argument)
                    continue
                }
                if let separator {
                    let value = String(argument[argument.index(after: separator)...])
                    if Self.harmlessValues.contains(value) || (showsValue && Self.isPlain(value)) {
                        output.append(argument)
                    } else {
                        hide(value, prefix: String(argument[...separator]))
                    }
                } else {
                    output.append(argument)
                    if !Self.switches.contains(argument) { option = name }
                }
                continue
            }

            let currentOption = option
            option = nil
            let isOperand = showsOperands && currentOption == nil
            let isCommandName = index < 2 && currentOption == nil && Self.matches(argument, "[A-Za-z][A-Za-z0-9._/-]*")
            let isDestination = showsOperands && ["-destination", "--destination"].contains(currentOption) && !argument
                .contains("://")

            if isCommandName || isDestination || Self.harmlessValues.contains(argument) {
                output.append(argument)
            } else if isOperand,
                      let name = argument.range(of: #"\A[A-Za-z_][A-Za-z0-9_]*(\[[^\]]*\])*="#, options: .regularExpression)
            {
                let value = String(argument[name.upperBound...])
                if value.isEmpty || Self.harmlessValues.contains(value) {
                    output.append(argument)
                } else {
                    hide(value, prefix: String(argument[name]))
                }
            } else if Self.isPlain(argument),
                      isOperand || (showsOperands && currentOption.map(Self.optionsWithVisibleValues.contains) == true)
            {
                output.append(argument)
            } else {
                hide(argument)
            }
        }

        self.arguments = output
        hiddenValues = hidden
        isRun = arguments.first == "run"
    }

    /// Hides the command line's secrets in the error its run failed with, any child command line in it (a failed process
    /// reports its own arguments), and what looks like a secret in the output of a tool.
    func redact(errorMessage: String) -> String {
        let placeholder = CredentialRedactor.placeholder
        let message = hideChildCommands(String(errorMessage.prefix(Self.maximumErrorMessageLength)))
        // A tool can print the value of `--env NAME=VALUE` alone.
        let values = hiddenValues.flatMap { value in
            [value] + (value.firstIndex(of: "=").map { [String(value[value.index(after: $0)...])] } ?? [])
        }
        // Shorter values would mangle the message without hiding anything.
        let withoutValues = Set(values).subtracting(Self.harmlessValues).filter { $0.utf8.count >= 4 }
            .sorted { $0.count > $1.count }
            .reduce(message) { $0.replacingOccurrences(of: $1, with: placeholder) }
        let withoutSecrets = Self.secretsInOutput.reduce(withoutValues) {
            $0.replacingOccurrences(of: $1, with: "$1" + placeholder, options: .regularExpression)
        }
        // A placeholder in a child command's name ends the name, so that redacting the result again changes nothing.
        return hideChildCommands(withoutSecrets)
    }

    private func hideChildCommands(_ message: String) -> String {
        var parts = message.components(separatedBy: "The command '")
        // The output of an app started by `tuist run` can hold this text as well.
        if isRun, parts.count > 2 { parts = [parts[0], parts.dropFirst().joined(separator: "The command '")] }
        let commands = parts.dropFirst().map { part in
            guard let terminator = part.range(of: "' terminated") else {
                // The message was cut inside the command.
                return childCommandName(part + " ")
            }
            let rest = String(part[terminator.upperBound...])
            return childCommandName(String(part[..<terminator.lowerBound])) + "' terminated" +
                (isRun ? Self.hideOutput(rest) : rest)
        }
        return (parts.prefix(1) + commands).joined(separator: "The command '")
    }

    /// What an app started by `tuist run` prints can repeat its arguments, in pieces or changed.
    private static func hideOutput(_ rest: String) -> String {
        let exitCode = rest.range(of: #"\A with the code -?[0-9]+"#, options: .regularExpression).map { String(rest[$0]) } ?? ""
        return exitCode == rest ? rest : "\(exitCode):\n\(CredentialRedactor.placeholder)"
    }

    /// What failed, such as `swift package resolve`, without its other arguments. For `tuist run`, only the app.
    private func childCommandName(_ command: String) -> String {
        let visible = isRun ? 1 : 3
        let words = command.split(separator: " ", maxSplits: visible, omittingEmptySubsequences: false).map(String.init)
        let name = words.prefix(visible).prefix { Self.matches($0, "[A-Za-z/][A-Za-z0-9._/-]*") }
        return name.count == words.count ? command : (name + [CredentialRedactor.placeholder]).joined(separator: " ")
    }

    /// A URL can carry credentials, and `NAME=VALUE` anything.
    private static func isPlain(_ value: String) -> Bool {
        !value.contains("=") && !value.contains("://") && !value.contains(where: \.isNewline)
    }

    private static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: #"\A(?:\#(pattern))\z"#, options: .regularExpression) != nil
    }
}
