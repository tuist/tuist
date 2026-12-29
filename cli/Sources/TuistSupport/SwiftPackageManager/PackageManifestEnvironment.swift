import Foundation
import SwifterPMCore

public enum PackageManifestEnvironment {
    public struct Configuration: Sendable {
        let usesAutomaticProviderDefaults: Bool
        let includedVariablePatterns: [String]
        let excludedVariablePatterns: [String]

        public init(
            usesAutomaticProviderDefaults: Bool = true,
            includedVariablePatterns: [String] = [],
            excludedVariablePatterns: [String] = []
        ) {
            self.usesAutomaticProviderDefaults = usesAutomaticProviderDefaults
            self.includedVariablePatterns = includedVariablePatterns
            self.excludedVariablePatterns = excludedVariablePatterns
        }
    }

    @TaskLocal public static var configuration = Configuration()

    /// The variables SwiftPM reads credentials from. `swift package dump-package` runs without them: evaluating a
    /// manifest needs none, and a dependency's manifest must not read them.
    public static let swiftPMCredentialVariables = SwifterPM.credentialVariables

    public static func withConfiguration<T>(
        _ configuration: Configuration,
        operation: () async throws -> T
    ) async rethrows -> T {
        try await $configuration.withValue(configuration) {
            try await operation()
        }
    }

    static func filtered(_ variables: [String: String], forDependencyResolution: Bool = false) -> [String: String]? {
        let configuration = configuration
        let automaticPatterns = configuration
            .usesAutomaticProviderDefaults ? automaticExcludedVariablePatterns(in: variables) : []
        let excludedVariablePatterns = automaticPatterns + configuration.excludedVariablePatterns
        guard !excludedVariablePatterns.isEmpty else { return nil }

        return variables.filter { key, _ in
            // A project may exclude PATH to keep it out of manifest fingerprints, but native
            // resolution still needs it to find git and unzip.
            if forDependencyResolution, key == "PATH" { return true }
            return (!matches(key: key, patterns: automaticPatterns) ||
                automaticallyRetained(key, forDependencyResolution: forDependencyResolution)) &&
                !matches(key: key, patterns: configuration.excludedVariablePatterns) ||
                matches(key: key, patterns: configuration.includedVariablePatterns)
        }
    }

    private static func automaticallyRetained(_ key: String, forDependencyResolution: Bool) -> Bool {
        if ["GITHUB_ACTIONS", "RUNNER_OS", "RUNNER_ARCH"].contains(key) { return true }
        guard forDependencyResolution else { return false }
        return [
            "TUIST_OIDC_TOKEN",
            "TUIST_TOKEN",
            "SSH_AUTH_SOCK",
            "SSH_AGENT_PID",
            "GITHUB_TOKEN",
            "ACTIONS_ID_TOKEN_REQUEST_TOKEN",
            "ACTIONS_ID_TOKEN_REQUEST_URL",
            "ACTIONS_RUNTIME_TOKEN",
            "ACTIONS_RUNTIME_URL",
            "ACTIONS_RESULTS_URL",
        ].contains(key)
    }

    private static func automaticExcludedVariablePatterns(in variables: [String: String]) -> [String] {
        var patterns = [
            "_",
            "PWD",
            "OLDPWD",
            "SHLVL",
            "TERM_SESSION_ID",
            "ITERM_SESSION_ID",
            "SECURITYSESSIONID",
            "TMUX_PANE",
            "XPC_SERVICE_NAME",
            // launchd gives the agent socket a new path at each macOS login or boot,
            // so a machine restored from a disk snapshot never matched the manifests
            // its snapshot cached. Native resolution keeps it for fetching.
            "SSH_AUTH_SOCK",
            // Every ssh-agent start, such as one per CI job, gets a new PID, so warm
            // installs evaluated every manifest and validated the lockfile again.
            "SSH_AGENT_PID",
            "__MISE_*",
            // mise sets these for the hooks and tasks it runs, such as a
            // postinstall hook running `tuist install`, and the shell lacks them.
            "MISE_INSTALLED_TOOLS",
            "MISE_NO_HOOKS",
            "MISE_ORIGINAL_CWD",
            "MISE_PROJECT_ROOT",
            "CLAUDECODE",
            "CLAUDE_*",
            "TUIST_CACHE_ENDPOINT",
            "TUIST_CACHE_MAX_BYTES",
            "TUIST_CACHE_SIGNING_GRANT",
            // Tuist Runners' per-host and per-job values (pool, image, pod, dispatch,
            // the API job's ID, name and commit), which change between runs of one job.
            "TUIST_RUNNER_*",
            "TUIST_JOB_*",
            // A Tuist sandbox sets these afresh for every command.
            "TUIST_COMMAND_ID",
            "TUIST_OIDC_TOKEN",
            // A remote build gets a new account token and presigned source URLs for every job.
            "TUIST_TOKEN",
            "TUIST_REMOTE_BUILD_*",
            "STRUO_PROGRESS",
            "ONCE_PROGRESS",
            // Set only on the Mac that builds a repository's disk snapshot, so with it
            // the sessions restored from the snapshot never matched its manifests.
            "TUIST_SANDBOX_SNAPSHOT",
            // Test sharding identifies each run (`TUIST_SHARD_REFERENCE`, `TUIST_SHARD_PLAN_ID`)
            // and shard (`TUIST_SHARD_INDEX`), and CI exports them job-wide.
            "TUIST_SHARD_*",
        ].filter { pattern in variables.keys.contains { matches(key: $0, patterns: [pattern]) } }

        if variables["GITLAB_CI"] == "true" {
            patterns += [
                "CI_CONCURRENT_ID",
                "CI_CONCURRENT_PROJECT_ID",
                "CI_JOB_ID",
                "CI_JOB_RETRY_COUNT",
                "CI_JOB_STARTED_AT",
                "CI_JOB_STARTED_AT_SLUG",
                "CI_JOB_STATUS",
                "CI_JOB_URL",
                "CI_PIPELINE_CREATED_AT",
                "CI_PIPELINE_ID",
                "CI_PIPELINE_IID",
                "CI_PIPELINE_URL",
                "CI_TRACEPARENT",
                "CI_TRACESTATE",
                "CI_UPSTREAM_JOB_ID",
                "CI_UPSTREAM_PIPELINE_ID",
            ]
        }

        if variables["GITHUB_ACTIONS"] == "true" {
            patterns += ["ACTIONS_*", "GITHUB_*", "MISE_GITHUB_TOKEN", "RUNNER_*"]
        }

        if variables["BITRISE_IO"] == "true" {
            patterns += [
                "BITRISE_BUILD_NUMBER",
                "BITRISE_BUILD_SLUG",
                "BITRISE_BUILD_TRIGGER_TIMESTAMP",
                "BITRISE_BUILD_URL",
                "BITRISE_DEPLOY_DIR",
                "BITRISE_TEST_DEPLOY_DIR",
                "BITRISE_TEST_RESULT_DIR",
                "BITRISEIO_PIPELINE_BUILD_URL",
                "BITRISEIO_PIPELINE_ID",
            ]
        }

        if variables["CM_BUILD_ID"] != nil {
            patterns += [
                "CM_ARTIFACT_LINKS",
                "CM_BUILD_ID",
                "CM_BUILD_OUTPUT_DIR",
                "CM_ENV",
                "CM_EXPORT_DIR",
            ]
        }

        return patterns
    }

    private static func matches(key: String, patterns: [String]) -> Bool {
        patterns.contains { pattern in
            if pattern.hasSuffix("*") {
                let prefix = pattern.dropLast()
                return !prefix.isEmpty && key.hasPrefix(prefix)
            }
            return key == pattern
        }
    }
}
