import FileSystem
import FileSystemTesting
import Foundation
import Path
import TestCoverageAttribution
import Testing
import TSCUtility
import TuistEnvironment
import TuistProcess
import TuistSupport
@testable import TuistGit
@testable import TuistTesting

@Suite(.coverageAttribution)
struct GitControllerTests {
    private let commandRunner = MockCommandRunner()
    private var subject: GitController!

    init() {
        subject = GitController(commandRunner: commandRunner)
    }

    @Test(.inTemporaryDirectory) func topLevelDirectory() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)

        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse", "--show-toplevel"], output: "/path/to/root")

        let gitDirectory = try await subject.topLevelGitDirectory(workingDirectory: path)
        #expect(gitDirectory == "/path/to/root")
        #expect(commandRunner.called(["git", "-C", path.pathString, "rev-parse", "--show-toplevel"]) == true)
    }

    @Test(.inTemporaryDirectory) func sourceFileBlobIds() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]

        commandRunner.succeedCommand(
            git + ["ls-files", "--stage", "-z"],
            output: [
                "100644 aaa 0\tSources/A.swift",
                "100644 bbb 0\tSources/B.swift",
                "100644 ccc 0\tREADME.md",
                "160000 ddd 0\tVendor/Submodule.swift",
            ].joined(separator: "\0") + "\0"
        )
        commandRunner.succeedCommand(git + ["diff", "--name-only", "--diff-filter=d", "-z"], output: "Sources/B.swift\0")
        commandRunner.succeedCommand(
            git + ["ls-files", "--others", "--exclude-standard", "-z"],
            output: "Sources/New.m\0notes.txt\0"
        )
        commandRunner.succeedCommand(
            git + ["hash-object", "--", "Sources/B.swift", "Sources/New.m"],
            output: "b2\nnew\n"
        )

        let got = try await subject.sourceFileBlobIds(workingDirectory: path, pathExtensions: ["swift", "m"])

        // The working tree's contents win over the index's for a changed file.
        #expect(got == ["Sources/A.swift": "aaa", "Sources/B.swift": "b2", "Sources/New.m": "new"])
    }

    @Test(.inTemporaryDirectory) func cloneInto() async throws {
        let url = "https://some/url/to/repo.git"
        let path = try #require(FileSystem.temporaryTestDirectory)

        commandRunner.succeedCommand(["git", "-C", path.pathString, "clone", url])

        try await subject.clone(url: url, into: path)
        #expect(commandRunner.called(["git", "-C", path.pathString, "clone", url]) == true)
    }

    @Test(.inTemporaryDirectory) func cloneTo() async throws {
        let url = "https://some/url/to/repo.git"

        commandRunner.succeedCommand(["git", "clone", url])

        try await subject.clone(url: url)
        #expect(commandRunner.called(["git", "clone", url]) == true)
    }

    @Test(.inTemporaryDirectory) func cloneTo_WITH_path() async throws {
        let url = "https://some/url/to/repo.git"
        let path = try #require(FileSystem.temporaryTestDirectory)

        commandRunner.succeedCommand(["git", "clone", url, path.pathString])

        try await subject.clone(url: url, to: path)
        #expect(commandRunner.called(["git", "clone", url, path.pathString]) == true)
    }

    @Test(.inTemporaryDirectory) func test_checkout() async throws {
        let id = "main"

        commandRunner.succeedCommand(["git", "checkout", id])

        try await subject.checkout(id: id, in: nil)
    }

    @Test(.inTemporaryDirectory) func checkout_WITH_path() async throws {
        let id = "main"
        let path = try #require(FileSystem.temporaryTestDirectory)

        let expectedCommand = [
            "git",
            "--git-dir",
            path.appending(component: ".git").pathString,
            "--work-tree",
            path.pathString,
            "checkout",
            id,
        ]

        commandRunner.succeedCommand(expectedCommand)

        try await subject.checkout(id: id, in: path)
        #expect(commandRunner.called([
            "git",
            "--git-dir",
            path.appending(component: ".git").pathString,
            "--work-tree",
            path.pathString,
            "checkout",
            id,
        ]) == true)
    }

    @Test(.inTemporaryDirectory) func parsed_versions() async throws {
        let url = "https://some/url/to/repo.git"

        let expectedCommand = [
            "git",
            "ls-remote",
            "-t",
            "--sort=v:refname",
            url,
        ]

        let output = """
            4e4230bb95e1c57e82a1e5f9b4c79486fc2543fb    refs/tags/1.9.0
            There are no versions on this line.
            d265964d42bb934783246c3158297592b4977c3c    refs/tags/1.52.0
            5e17254d4a3c14454ecab6575b4a44d6685d3865    refs/tags/2.0.0
        """

        let expectedResult = [Version(1, 9, 0), Version(1, 52, 0), Version(2, 0, 0)]

        commandRunner.succeedCommand(expectedCommand, output: output)

        let result = try await subject.remoteTaggedVersions(url: url)

        #expect(commandRunner.called(expectedCommand) == true)
        #expect(result == expectedResult)
    }

    @Test(.inTemporaryDirectory) func test_currentCommitSHA() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "rev-parse", "HEAD"],
            output: "5e17254d4a3c14454ecab6575b4a44d6685d3865\n"
        )

        // When
        let gitCommitSHA = try await subject.currentCommitSHA(workingDirectory: path)

        // Then
        #expect(gitCommitSHA == "5e17254d4a3c14454ecab6575b4a44d6685d3865")
    }

    @Test func isGitAvailable_when_git_exists() async {
        // Given
        commandRunner.whichStub = { name in
            #expect(name == "git")
            return "/usr/bin/git"
        }

        // When
        let isGitAvailable = await subject.isGitAvailable()

        // Then
        #expect(isGitAvailable == true)
    }

    @Test func isGitAvailable_when_git_does_not_exist() async {
        // Given
        commandRunner.whichStub = { name in
            #expect(name == "git")
            return nil
        }

        // When
        let isGitAvailable = await subject.isGitAvailable()

        // Then
        #expect(isGitAvailable == false)
    }

    @Test(.inTemporaryDirectory) func test_currentTag() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "describe", "--tags", "--exact-match"],
            output: "1.2.3\n"
        )

        // When
        let tag = try await subject.currentTag(workingDirectory: path)

        // Then
        #expect(tag == "1.2.3")
    }

    @Test(.inTemporaryDirectory) func currentTag_when_head_does_not_point_to_a_tag() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        commandRunner.errorCommand(["git", "-C", path.pathString, "describe", "--tags", "--exact-match"])

        // When
        let tag = try await subject.currentTag(workingDirectory: path)

        // Then
        #expect(tag == nil)
    }

    @Test(.inTemporaryDirectory) func hasUncommittedChanges_when_status_has_output() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "status", "--porcelain"],
            output: " M Package.swift\n"
        )

        // When
        let hasUncommittedChanges = try await subject.hasUncommittedChanges(workingDirectory: path)

        // Then
        #expect(hasUncommittedChanges == true)
    }

    @Test(.inTemporaryDirectory) func hasUncommittedChanges_when_status_is_empty() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "status", "--porcelain"],
            output: "\n"
        )

        // When
        let hasUncommittedChanges = try await subject.hasUncommittedChanges(workingDirectory: path)

        // Then
        #expect(hasUncommittedChanges == false)
    }

    @Test(.inTemporaryDirectory) func test_urlOrigin() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "remote", "get-url", "origin"],
            output: "https://github.com/tuist/tuist\n"
        )

        // When
        let urlOrigin = try await subject.urlOrigin(workingDirectory: path)

        // Then
        #expect(urlOrigin == "https://github.com/tuist/tuist")
    }

    // MARK: - gitInfo() tests

    /// `GITHUB_HEAD_REF` is a pull-request variable, so a push falls through to
    /// git, and a workflow that checks out an explicit SHA is detached, where git
    /// cannot name the branch either. CI on the default branch is where most of a
    /// project's cache comes from, so reporting no branch there is the whole
    /// point of the branch being reported at all.
    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func gitInfo_when_github_actions_pushes_to_a_branch_with_a_detached_head() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [
            "GITHUB_REF": "refs/heads/main",
            "GITHUB_REF_NAME": "main",
            "GITHUB_REF_TYPE": "branch",
        ]
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "log", "-1"])
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "rev-parse", "HEAD"],
            output: "some-sha\n"
        )
        // Detached: git reports no current branch.
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "branch", "--show-current"],
            output: "\n"
        )
        commandRunner.succeedCommand(["git", "-C", path.pathString, "remote"], output: "origin")
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "remote", "get-url", "origin"],
            output: "https://github.com/tuist/tuist"
        )

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.branch == "main")
    }

    /// A CI system Tuist doesn't detect that checks out a bare commit names its branch with `TUIST_GIT_BRANCH`,
    /// which wins over the provider variables too.
    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func gitInfo_when_the_branch_is_overridden_on_a_detached_head() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = ["CI": "true", "TUIST_GIT_BRANCH": "refs/heads/main", "CI_COMMIT_REF_NAME": "v1.0.0"]
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "log", "-1"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse", "HEAD"], output: "some-sha\n")
        commandRunner.succeedCommand(["git", "-C", path.pathString, "branch", "--show-current"], output: "\n")
        commandRunner.succeedCommand(["git", "-C", path.pathString, "remote"], output: "")

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.branch == "main")
        #expect(gitInfo.sha == "some-sha")
        #expect(await GitController.ciBranch(environment: mockEnvironment.variables) == "main")
    }

    /// A tag push sets `GITHUB_REF_NAME` to the tag. Reporting it as the branch
    /// would attribute the build to a ref no branch ever matches.
    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func gitInfo_when_github_actions_pushes_a_tag() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [
            "GITHUB_REF": "refs/tags/4.1.0",
            "GITHUB_REF_NAME": "4.1.0",
            "GITHUB_REF_TYPE": "tag",
        ]
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "log", "-1"])
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "rev-parse", "HEAD"],
            output: "some-sha\n"
        )
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "branch", "--show-current"],
            output: "\n"
        )
        commandRunner.succeedCommand(["git", "-C", path.pathString, "remote"], output: "origin")
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "remote", "get-url", "origin"],
            output: "https://github.com/tuist/tuist"
        )

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.branch == nil, "a tag is not a branch")
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment()) func gitInfo_when_github_actions() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [
            "GITHUB_REF": "refs/pull/1/merge",
            "GITHUB_HEAD_REF": "feature-branch",
        ]
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "log", "-1"])
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "rev-parse", "HEAD"],
            output: "merge-commit-sha\n"
        )
        commandRunner.succeedCommand(["git", "-C", path.pathString, "remote"], output: "origin")
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "remote", "get-url", "origin"],
            output: "https://github.com/tuist/tuist"
        )

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.ref == "refs/pull/1/merge")
        #expect(gitInfo.branch == "feature-branch")
        // The merge commit the run measured, not the pull request's head.
        #expect(gitInfo.sha == "merge-commit-sha")
        #expect(gitInfo.remoteURLOrigin == "https://github.com/tuist/tuist")
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment()) func gitInfo_strips_the_credentials_of_the_remote() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "log", "-1"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse", "HEAD"], output: "sha\n")
        commandRunner.succeedCommand(["git", "-C", path.pathString, "remote"], output: "origin")
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "remote", "get-url", "origin"],
            output: "https::https://x-access-token:secret-token@github.com/tuist/tuist.git\n"
        )

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.remoteURLOrigin == "https::https://github.com/tuist/tuist.git")
    }

    @Test(arguments: [
        ("https://x-access-token:secret@github.com/tuist/tuist.git", "https://github.com/tuist/tuist.git"),
        ("https::https://x-access-token:secret@github.com/tuist/tuist.git", "https::https://github.com/tuist/tuist.git"),
        // Whatever the case, and however many `@` the userinfo holds.
        ("HTTPS::https://oauth2:p@ss@gitlab.com:8443/group/repo", "HTTPS::https://gitlab.com:8443/group/repo"),
        ("ftps::ftps://u:t@ftp.example.com/repo.git", "ftps::ftps://ftp.example.com/repo.git"),
        // A helper whose userinfo names a profile rather than a secret, and remotes that hold no credential.
        ("codecommit::us-east-1://profile@repo", "codecommit::us-east-1://profile@repo"),
        ("https://github.com/user@example.com/repo.git", "https://github.com/user@example.com/repo.git"),
        ("git@github.com:tuist/tuist.git", "git@github.com:tuist/tuist.git"),
        ("ssh://git@github.com/tuist/tuist.git", "ssh://git@github.com/tuist/tuist.git"),
    ]) func remoteWithoutCredentials(remote: String, expected: String) {
        #expect(GitController.remoteWithoutCredentials(remote) == expected)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment()) func gitInfo_reads_the_base_branch_and_pull_request_number()
        async throws
    {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [
            "GITHUB_REF": "refs/pull/17/merge",
            "GITHUB_HEAD_REF": "feature",
            "GITHUB_BASE_REF": "main",
        ]
        commandRunner.errorCommand(["git", "-C", path.pathString, "rev-parse"])

        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        #expect(gitInfo.baseBranch == "main")
        #expect(gitInfo.pullRequestNumber == 17)
        #expect(GitController.pullRequestNumber(ref: nil, environment: ["CI_MERGE_REQUEST_IID": "9"]) == 9)
        #expect(GitController.pullRequestNumber(ref: "refs/heads/main", environment: [:]) == nil)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment()) func gitInfo_strips_a_full_base_ref() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = ["SYSTEM_PULLREQUEST_TARGETBRANCH": "refs/heads/develop"]
        commandRunner.errorCommand(["git", "-C", path.pathString, "rev-parse"])

        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        #expect(gitInfo.baseBranch == "develop")
        #expect(gitInfo.pullRequestNumber == nil)
    }

    @Test func ciBuildParameters_parse_reads_javas_xml_properties_format() throws {
        let properties = try #require(CIBuildParameters.parse(Data(
            """
            <?xml version="1.0" encoding="UTF-8" standalone="no"?>
            <!DOCTYPE properties SYSTEM "http://java.sun.com/dtd/properties.dtd">
            <properties>
            <comment>TeamCity configuration parameters</comment>
            <entry key="vcsroot.url">https://github.example.com/org/repo.git</entry>
            <entry key="path">C:\\agent\\temp\\config.parameters</entry>
            <entry key="escaped">a &lt;b&gt; &amp; &quot;c&quot;</entry>
            <entry key="unicode">café 😀</entry>
            <entry key="empty"/>
            </properties>
            """.utf8
        )))

        #expect(properties["vcsroot.url"] == "https://github.example.com/org/repo.git")
        #expect(properties["path"] == "C:\\agent\\temp\\config.parameters")
        #expect(properties["escaped"] == "a <b> & \"c\"")
        #expect(properties["unicode"] == "café 😀")
        #expect(properties["empty"] == "")
        #expect(properties.count == 5)
        #expect(CIBuildParameters.parse(Data("<properties><entry key=".utf8)) == nil)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func gitInfo_when_teamcity_builds_a_pull_request() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        try await mockTeamCity(
            at: path,
            configuration: [
                "teamcity.build.branch": "pull/42",
                "teamcity.pullRequest.number": "42",
                "teamcity.pullRequest.source.branch": "refs/heads/feature",
                "teamcity.pullRequest.target.branch": "refs/heads/master",
            ]
        )
        commandRunner.errorCommand(["git", "-C", path.pathString, "rev-parse"])

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.ref == "refs/pull/42/merge")
        #expect(gitInfo.pullRequestNumber == 42)
        #expect(gitInfo.branch == "feature")
        #expect(gitInfo.baseBranch == "master")
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func gitInfo_when_teamcity_builds_a_branch() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        try await mockTeamCity(at: path, configuration: ["teamcity.build.branch": "master"])
        commandRunner.errorCommand(["git", "-C", path.pathString, "rev-parse"])

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.ref == nil)
        #expect(gitInfo.pullRequestNumber == nil)
        #expect(gitInfo.branch == "master")
        #expect(gitInfo.baseBranch == nil)
    }

    /// Without a branch specification naming it, TeamCity calls the default branch `<default>`.
    @Test(.inTemporaryDirectory, .withMockedEnvironment())
    func gitInfo_when_teamcity_builds_the_default_branch_without_a_name() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        try await mockTeamCity(at: path, configuration: ["teamcity.build.branch": "<default>"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "log", "-1"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse", "HEAD"], output: "master-sha\n")
        commandRunner.succeedCommand(["git", "-C", path.pathString, "branch", "--show-current"], output: "master\n")
        commandRunner.succeedCommand(["git", "-C", path.pathString, "remote"], output: "")

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.branch == "master")
    }

    /// Writes the parameter files a TeamCity agent writes for a build, in the XML format it writes
    /// next to the `.properties` ones, and points the environment at them.
    private func mockTeamCity(at path: AbsolutePath, configuration: [String: String]) async throws {
        let buildParameters = path.appending(component: "teamcity.build.parameters")
        let configurationParameters = path.appending(component: "teamcity.config.parameters")
        try await writeJavaXMLProperties(
            ["teamcity.configuration.properties.file": configurationParameters.pathString],
            to: buildParameters
        )
        try await writeJavaXMLProperties(configuration, to: configurationParameters)
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [
            "TEAMCITY_VERSION": "2025.07 (build 197242)",
            "TEAMCITY_BUILD_PROPERTIES_FILE": buildParameters.pathString,
            "BUILD_NUMBER": "1234",
        ]
    }

    private func writeJavaXMLProperties(_ properties: [String: String], to path: AbsolutePath) async throws {
        let escape = { (string: String) in
            string.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        let entries = properties.sorted { $0.key < $1.key }
            .map { "<entry key=\"\(escape($0.key))\">\(escape($0.value))</entry>" }
        try await FileSystem().writeText(
            ([
                #"<?xml version="1.0" encoding="UTF-8" standalone="no"?>"#,
                #"<!DOCTYPE properties SYSTEM "http://java.sun.com/dtd/properties.dtd">"#,
                "<properties>",
            ] + entries + ["</properties>"]).joined(separator: "\n"),
            at: path.parentDirectory.appending(component: path.basename + ".xml")
        )
    }

    @Test func parseCommits_reads_sha_parents_and_time() {
        let commits = GitHistoryParser.parseCommits("head mid 1700000000\nmid base other 1600000000\nroot 1500000000\nbad\n")

        #expect(commits.map(\.sha) == ["head", "mid", "root"])
        #expect(commits.map(\.parents) == [["mid"], ["base", "other"], []])
        #expect(commits[0].committedAt == Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test(.inTemporaryDirectory) func gitHistory_collects_the_merge_base_and_commits() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        commandRunner.succeedCommand(git + ["rev-parse", "--show-object-format"], output: "sha1\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--is-shallow-repository"], output: "false\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--verify", "--quiet", "origin/main^{commit}"], output: "basehead\n")
        commandRunner.succeedCommand(git + ["merge-base", "origin/main", "head"], output: "base\n")
        commandRunner.succeedCommand(
            git + ["log", "--format=%H %P %ct", "--max-count=10", "--since=30.days.ago", "head", "basehead"],
            output: "basehead base 1700000200\nhead base 1700000100\nbase 1700000000\n"
        )

        let history = try await subject.gitHistory(
            workingDirectory: path,
            headSHA: "head",
            baseBranch: "main",
            limits: GitHistoryLimits(windowDays: 30, windowCommits: 10)
        )

        #expect(history.objectFormat == "sha1")
        #expect(history.headSHA == "head")
        #expect(history.mergeBaseSHA == "base")
        // The base branch's commits are listed too, so the server knows the head it is told about.
        #expect(history.baseHeadSHA == "basehead")
        #expect(history.commits.map(\.sha) == ["basehead", "head", "base"])
        #expect(history.fallbackReason == nil)
    }

    @Test(.inTemporaryDirectory) func gitHistory_never_deepens_without_history_access() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        commandRunner.succeedCommand(git + ["rev-parse", "--show-object-format"], output: "sha1\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--is-shallow-repository"], output: "true\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--verify", "--quiet", "origin/main^{commit}"], output: "basehead\n")
        commandRunner.errorCommand(git + ["merge-base", "origin/main", "head"])
        commandRunner.succeedCommand(
            git + ["log", "--format=%H %P %ct", "--max-count=10", "--since=30.days.ago", "head", "basehead"],
            output: "basehead 1700000200\nhead 1700000100\n"
        )

        let history = try await subject.gitHistory(
            workingDirectory: path,
            headSHA: "head",
            baseBranch: "main",
            limits: GitHistoryLimits(windowDays: 30, windowCommits: 10, remoteAccess: .none)
        )

        #expect(history.mergeBaseSHA == nil)
        #expect(history.baseHeadSHA == "basehead")
        #expect(history
            .fallbackReason == "shallow clone: the merge base with main is not in the checkout")
        #expect(!commandRunner.called(git + [
            "fetch",
            "--no-tags",
            "--filter=blob:none",
            "--deepen=50",
            "origin",
            "+main:refs/remotes/origin/main",
        ]))
    }

    @Test(.inTemporaryDirectory) func gitHistory_never_reaches_the_remote_without_remote_access() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        commandRunner.succeedCommand(git + ["rev-parse", "--show-object-format"], output: "sha1\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--is-shallow-repository"], output: "true\n")
        commandRunner.errorCommand(git + ["rev-parse", "--verify", "--quiet", "origin/main^{commit}"])
        commandRunner.errorCommand(git + ["rev-parse", "--verify", "--quiet", "main^{commit}"])
        commandRunner.succeedCommand(
            git + ["log", "--format=%H %P %ct", "--max-count=10", "--since=30.days.ago", "head"],
            output: "head 1700000100\n"
        )

        let history = try await subject.gitHistory(
            workingDirectory: path,
            headSHA: "head",
            baseBranch: "main",
            limits: GitHistoryLimits(windowDays: 30, windowCommits: 10, remoteAccess: .none)
        )

        #expect(history.baseHeadSHA == nil)
        #expect(history.fallbackReason == "the base branch main is not in the checkout")
        #expect(!commandRunner.called(git + [
            "fetch",
            "--no-tags",
            "--filter=blob:none",
            "--depth=1",
            "origin",
            "+main:refs/remotes/origin/main",
        ]))
        #expect(!commandRunner.called(git + ["ls-remote", "origin", "refs/heads/main"]))
    }

    @Test(.inTemporaryDirectory) func gitHistory_asks_the_remote_only_for_the_base_branch_head() async throws {
        // A depth-1 pull request checkout has no base branch. Its latest commit is one `ls-remote`
        // away; finding the merge base would take fetching history.
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        commandRunner.succeedCommand(git + ["rev-parse", "--show-object-format"], output: "sha1\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--is-shallow-repository"], output: "true\n")
        commandRunner.errorCommand(git + ["rev-parse", "--verify", "--quiet", "origin/main^{commit}"])
        commandRunner.errorCommand(git + ["rev-parse", "--verify", "--quiet", "main^{commit}"])
        commandRunner.succeedCommand(
            git + ["ls-remote", "origin", "refs/heads/main"],
            output: "mainhead\trefs/heads/main\n"
        )
        commandRunner.succeedCommand(
            git + ["log", "--format=%H %P %ct", "--max-count=10", "--since=30.days.ago", "head"],
            output: "head 1700000100\n"
        )

        let history = try await subject.gitHistory(
            workingDirectory: path,
            headSHA: "head",
            baseBranch: "main",
            limits: GitHistoryLimits(windowDays: 30, windowCommits: 10, remoteAccess: .baseHead)
        )

        #expect(history.baseHeadSHA == "mainhead")
        #expect(history.mergeBaseSHA == nil)
        #expect(history.commits.map(\.sha) == ["head"])
        #expect(!commandRunner.called(git + [
            "fetch",
            "--no-tags",
            "--filter=blob:none",
            "--depth=1",
            "origin",
            "+main:refs/remotes/origin/main",
        ]))
    }

    @Test(.inTemporaryDirectory) func gitHistory_reads_the_base_branch_the_checkout_has_without_the_remote() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        commandRunner.succeedCommand(git + ["rev-parse", "--show-object-format"], output: "sha1\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--is-shallow-repository"], output: "false\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--verify", "--quiet", "origin/main^{commit}"], output: "basehead\n")
        commandRunner.succeedCommand(git + ["merge-base", "origin/main", "head"], output: "base\n")
        commandRunner.succeedCommand(
            git + ["log", "--format=%H %P %ct", "--max-count=10", "--since=30.days.ago", "head", "basehead"],
            output: "basehead base 1700000200\nhead base 1700000100\nbase 1700000000\n"
        )

        let history = try await subject.gitHistory(
            workingDirectory: path,
            headSHA: "head",
            baseBranch: "main",
            limits: GitHistoryLimits(windowDays: 30, windowCommits: 10, remoteAccess: .baseHead)
        )

        #expect(history.mergeBaseSHA == "base")
        #expect(history.baseHeadSHA == "basehead")
        #expect(!commandRunner.called(git + ["ls-remote", "origin", "refs/heads/main"]))
    }

    @Test(.inTemporaryDirectory) func gitHistory_stops_deepening_at_the_history_window() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        commandRunner.succeedCommand(git + ["rev-parse", "--show-object-format"], output: "sha1\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--is-shallow-repository"], output: "true\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--verify", "--quiet", "origin/main^{commit}"], output: "basehead\n")
        // Never resolves, so deepening runs until a bound stops it.
        commandRunner.errorCommand(git + ["merge-base", "origin/main", "head"])
        commandRunner.succeedCommand(git + [
            "fetch",
            "--no-tags",
            "--filter=blob:none",
            "--deepen=50",
            "origin",
            "+main:refs/remotes/origin/main",
        ])
        commandRunner.succeedCommand(
            git + ["log", "--format=%H %P %ct", "--max-count=10", "--since=30.days.ago", "head", "basehead"],
            output: "head 1700000100\n"
        )

        let history = try await subject.gitHistory(
            workingDirectory: path,
            headSHA: "head",
            baseBranch: "main",
            limits: GitHistoryLimits(windowDays: 30, windowCommits: 10, deepenBudgetSeconds: 5)
        )

        #expect(history.mergeBaseSHA == nil)
        #expect(commandRunner.called(git + [
            "fetch",
            "--no-tags",
            "--filter=blob:none",
            "--deepen=50",
            "origin",
            "+main:refs/remotes/origin/main",
        ]))
        #expect(!commandRunner.called(git + [
            "fetch",
            "--no-tags",
            "--filter=blob:none",
            "--deepen=100",
            "origin",
            "+main:refs/remotes/origin/main",
        ]))
    }

    @Test(.inTemporaryDirectory) func gitHistory_keeps_the_deepening_steps_within_the_window_together() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        commandRunner.succeedCommand(git + ["rev-parse", "--show-object-format"], output: "sha1\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--is-shallow-repository"], output: "true\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--verify", "--quiet", "origin/main^{commit}"], output: "basehead\n")
        commandRunner.errorCommand(git + ["merge-base", "origin/main", "head"])
        commandRunner.succeedCommand(git + [
            "fetch",
            "--no-tags",
            "--filter=blob:none",
            "--deepen=50",
            "origin",
            "+main:refs/remotes/origin/main",
        ])
        commandRunner.succeedCommand(git + [
            "fetch",
            "--no-tags",
            "--filter=blob:none",
            "--deepen=70",
            "origin",
            "+main:refs/remotes/origin/main",
        ])
        commandRunner.succeedCommand(
            git + ["log", "--format=%H %P %ct", "--max-count=120", "--since=30.days.ago", "head", "basehead"],
            output: "head 1700000100\n"
        )

        _ = try await subject.gitHistory(
            workingDirectory: path,
            headSHA: "head",
            baseBranch: "main",
            limits: GitHistoryLimits(windowDays: 30, windowCommits: 120, deepenBudgetSeconds: 5)
        )

        // 50 + 70 reaches the window's 120 commits; doubling to 100 would go past it.
        #expect(commandRunner.called(git + [
            "fetch",
            "--no-tags",
            "--filter=blob:none",
            "--deepen=70",
            "origin",
            "+main:refs/remotes/origin/main",
        ]))
        #expect(!commandRunner.called(git + [
            "fetch",
            "--no-tags",
            "--filter=blob:none",
            "--deepen=100",
            "origin",
            "+main:refs/remotes/origin/main",
        ]))
    }

    @Test(.inTemporaryDirectory) func gitHistory_stops_deepening_when_a_fetch_fails() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        commandRunner.succeedCommand(git + ["rev-parse", "--show-object-format"], output: "sha1\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--is-shallow-repository"], output: "true\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--verify", "--quiet", "origin/main^{commit}"], output: "basehead\n")
        commandRunner.errorCommand(git + ["merge-base", "origin/main", "head"])
        // The deepen fetch fails, as it does offline. Retrying it until the
        // budget expires would overflow the depth long before that.
        commandRunner.errorCommand(git + [
            "fetch",
            "--no-tags",
            "--filter=blob:none",
            "--deepen=50",
            "origin",
            "+main:refs/remotes/origin/main",
        ])
        commandRunner.succeedCommand(
            git + ["log", "--format=%H %P %ct", "--max-count=5000", "--since=365.days.ago", "head", "basehead"],
            output: "head 1700000100\n"
        )

        let history = try await subject.gitHistory(
            workingDirectory: path, headSHA: "head", baseBranch: "main", limits: GitHistoryLimits()
        )

        #expect(history.mergeBaseSHA == nil)
        #expect(!commandRunner.called(git + [
            "fetch",
            "--no-tags",
            "--filter=blob:none",
            "--deepen=100",
            "origin",
            "+main:refs/remotes/origin/main",
        ]))
    }

    @Test(.inTemporaryDirectory) func gitHistory_reads_a_shallow_clones_boundary_parents_from_the_commit_objects() async throws {
        // `git log` lists a shallow clone's boundary commits with no parents, which they have.
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        try await FileSystem().makeDirectory(at: path.appending(component: ".git"))
        try await FileSystem().writeText("boundary\nside\n", at: path.appending(components: ".git", "shallow"))
        commandRunner.succeedCommand(git + ["rev-parse", "--show-object-format"], output: "sha1\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--git-path", "shallow"], output: ".git/shallow\n")
        commandRunner.succeedCommand(
            git + ["log", "--format=%H %P %ct", "--max-count=5000", "--since=365.days.ago", "head"],
            output: "head mid side 1700000200\nmid boundary 1700000100\nside  1700000050\nboundary  1700000000\n"
        )
        commandRunner.succeedCommand(
            git + ["log", "--no-walk", "--no-decorate", "--format=raw", "side", "boundary"],
            output: """
            commit side
            tree t
            parent fork
            author A <a@tuist.dev> 1700000050 +0000
            committer A <a@tuist.dev> 1700000050 +0000
            gpgsig -----BEGIN PGP SIGNATURE-----
             parent signature
             -----END PGP SIGNATURE-----

                parent message

            commit boundary
            tree t
            parent outside
            parent other
            author A <a@tuist.dev> 1700000000 +0000
            committer A <a@tuist.dev> 1700000000 +0000

                merge

            """
        )

        let history = try await subject.gitHistory(
            workingDirectory: path, headSHA: "head", baseBranch: nil, limits: GitHistoryLimits()
        )

        #expect(history.commits.map(\.sha) == ["head", "mid", "side", "boundary"])
        #expect(history.commits.map(\.parents) == [["mid", "side"], ["boundary"], ["fork"], ["outside", "other"]])
        #expect(history.commits.map(\.committedAt.timeIntervalSince1970) == [
            1_700_000_200,
            1_700_000_100,
            1_700_000_050,
            1_700_000_000,
        ])
    }

    @Test(.inTemporaryDirectory) func gitHistory_keeps_a_depth_one_clones_head_with_its_parent() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        try await FileSystem().makeDirectory(at: path.appending(component: ".git"))
        try await FileSystem().writeText("head\n", at: path.appending(components: ".git", "shallow"))
        commandRunner.succeedCommand(git + ["rev-parse", "--show-object-format"], output: "sha1\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--git-path", "shallow"], output: ".git/shallow\n")
        commandRunner.succeedCommand(
            git + ["log", "--format=%H %P %ct", "--max-count=5000", "--since=365.days.ago", "head"],
            output: "head  1700000000\n"
        )
        commandRunner.succeedCommand(
            git + ["log", "--no-walk", "--no-decorate", "--format=raw", "head"],
            output: "commit head (grafted, HEAD -> main)\ntree t\nparent previous\nauthor A <a@tuist.dev> 1700000000 +0000\n\n    message\n"
        )

        let history = try await subject.gitHistory(
            workingDirectory: path, headSHA: "head", baseBranch: nil, limits: GitHistoryLimits()
        )

        #expect(history.commits == [
            GitHistoryCommit(sha: "head", parents: ["previous"], committedAt: Date(timeIntervalSince1970: 1_700_000_000)),
        ])
    }

    @Test(.inTemporaryDirectory) func gitHistory_leaves_out_boundary_commits_whose_parents_cannot_be_read() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        try await FileSystem().makeDirectory(at: path.appending(component: ".git"))
        try await FileSystem().writeText("boundary\n", at: path.appending(components: ".git", "shallow"))
        commandRunner.succeedCommand(git + ["rev-parse", "--show-object-format"], output: "sha1\n")
        commandRunner.succeedCommand(git + ["rev-parse", "--git-path", "shallow"], output: ".git/shallow\n")
        commandRunner.succeedCommand(
            git + ["log", "--format=%H %P %ct", "--max-count=5000", "--since=365.days.ago", "head"],
            output: "head boundary 1700000100\nboundary  1700000000\n"
        )
        commandRunner.errorCommand(git + ["log", "--no-walk", "--no-decorate", "--format=raw", "boundary"])

        let history = try await subject.gitHistory(
            workingDirectory: path, headSHA: "head", baseBranch: nil, limits: GitHistoryLimits()
        )

        #expect(history.commits.map(\.sha) == ["head"])
    }

    /// What the server was asked about, in order, answered from a list of replies.
    private final class Server: @unchecked Sendable {
        private(set) var asked: [[String]] = []
        private var replies: [[String]]
        private let onAsk: (Int) -> Void

        init(replies: [[String]], onAsk: @escaping (Int) -> Void = { _ in }) {
            self.replies = replies
            self.onAsk = onAsk
        }

        func unknown(_ shas: [String]) -> [String] {
            asked.append(shas)
            onAsk(asked.count)
            return replies.isEmpty ? [] : replies.removeFirst()
        }
    }

    private func depthOneHistory() -> GitHistory {
        GitHistory(
            objectFormat: "sha1",
            headSHA: "head",
            baseBranch: nil,
            mergeBaseSHA: nil,
            commits: [GitHistoryCommit(
                sha: "head",
                parents: ["previous"],
                committedAt: Date(timeIntervalSince1970: 1_700_000_100)
            )],
            fallbackReason: nil
        )
    }

    private func deepen(_ git: [String], by commits: Int, through refs: [String] = ["main"]) -> [String] {
        git + ["fetch", "--no-tags", "--refmap=", "--filter=blob:none", "--deepen=\(commits)", "origin"] + refs
    }

    @Test(.inTemporaryDirectory) func connectedGitHistory_deepens_until_the_server_has_the_parent() async throws {
        // A depth-1 push: the checkout holds the head, the server lacks its parent.
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        let shallow = path.appending(components: ".git", "shallow")
        try await FileSystem().makeDirectory(at: path.appending(component: ".git"))
        try await FileSystem().writeText("head\n", at: shallow)
        commandRunner.succeedCommand(git + ["rev-parse", "--git-path", "shallow"], output: ".git/shallow\n")
        commandRunner.succeedCommand(deepen(git, by: 50))
        // What the checkout holds once it was deepened: it now stops at the parent.
        commandRunner.succeedCommand(
            git + ["log", "--format=%H %P %ct", "--max-count=5000", "--since=365.days.ago", "head"],
            output: "head previous 1700000100\nprevious  1700000000\n"
        )
        commandRunner.succeedCommand(
            git + ["log", "--no-walk", "--no-decorate", "--format=raw", "previous"],
            output: "commit previous\ntree t\nparent older\nauthor A <a@tuist.dev> 1700000000 +0000\n\n    message\n"
        )
        let server = Server(replies: [["previous"], []]) { asks in
            if asks == 1 { try? "previous\n".write(toFile: shallow.pathString, atomically: true, encoding: .utf8) }
        }

        let history = await subject.connectedGitHistory(
            depthOneHistory(), workingDirectory: path, refs: ["main"], limits: GitHistoryLimits(), unknown: server.unknown
        )

        // The parent goes up with the head, and the server has the commit below it.
        #expect(server.asked == [["previous"], ["older"]])
        #expect(history.commits.map(\.sha) == ["head", "previous"])
        #expect(history.commits.map(\.parents) == [["previous"], ["older"]])
        #expect(history.headSHA == "head")
        #expect(!commandRunner.called(deepen(git, by: 100)))
    }

    @Test(.inTemporaryDirectory) func connectedGitHistory_fetches_nothing_when_the_server_has_the_parent() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        try await FileSystem().makeDirectory(at: path.appending(component: ".git"))
        try await FileSystem().writeText("head\n", at: path.appending(components: ".git", "shallow"))
        commandRunner.succeedCommand(git + ["rev-parse", "--git-path", "shallow"], output: ".git/shallow\n")
        let server = Server(replies: [[]])

        let history = await subject.connectedGitHistory(
            depthOneHistory(), workingDirectory: path, refs: ["main"], limits: GitHistoryLimits(), unknown: server.unknown
        )

        #expect(server.asked == [["previous"]])
        #expect(history == depthOneHistory())
        #expect(!commandRunner.called(deepen(git, by: 50)))
    }

    @Test(.inTemporaryDirectory) func connectedGitHistory_asks_nothing_about_a_whole_clone() async throws {
        // No `shallow` file: the chain ends at the history window or at a root, never short.
        let path = try #require(FileSystem.temporaryTestDirectory)
        let server = Server(replies: [["previous"]])

        let history = await subject.connectedGitHistory(
            depthOneHistory(), workingDirectory: path, refs: ["main"], limits: GitHistoryLimits(), unknown: server.unknown
        )

        #expect(server.asked.isEmpty)
        #expect(history == depthOneHistory())
    }

    @Test(.inTemporaryDirectory) func connectedGitHistory_asks_nothing_about_a_chain_that_ends_at_the_window() async throws {
        // The clone stops at another commit; the head's chain ends where the window does.
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        try await FileSystem().makeDirectory(at: path.appending(component: ".git"))
        try await FileSystem().writeText("elsewhere\n", at: path.appending(components: ".git", "shallow"))
        commandRunner.succeedCommand(git + ["rev-parse", "--git-path", "shallow"], output: ".git/shallow\n")
        let server = Server(replies: [["previous"]])

        _ = await subject.connectedGitHistory(
            depthOneHistory(), workingDirectory: path, refs: ["main"], limits: GitHistoryLimits(), unknown: server.unknown
        )

        #expect(server.asked.isEmpty)
    }

    @Test(
        .inTemporaryDirectory,
        arguments: [
            (GitHistoryRemoteAccess.baseHead, ["main"]),
            (GitHistoryRemoteAccess.none, ["main"]),
            (GitHistoryRemoteAccess.history, []),
        ]
    ) func connectedGitHistory_never_fetches_without_history_access_or_a_branch(
        remoteAccess: GitHistoryRemoteAccess,
        refs: [String]
    ) async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        try await FileSystem().makeDirectory(at: path.appending(component: ".git"))
        try await FileSystem().writeText("head\n", at: path.appending(components: ".git", "shallow"))
        commandRunner.succeedCommand(git + ["rev-parse", "--git-path", "shallow"], output: ".git/shallow\n")
        let server = Server(replies: [["previous"]])

        let history = await subject.connectedGitHistory(
            depthOneHistory(),
            workingDirectory: path,
            refs: refs,
            limits: GitHistoryLimits(remoteAccess: remoteAccess),
            unknown: server.unknown
        )

        #expect(server.asked.isEmpty)
        #expect(history == depthOneHistory())
        #expect(!commandRunner.calls.contains { $0.contains("fetch") })
    }

    @Test(.inTemporaryDirectory) func connectedGitHistory_follows_the_base_branch_the_run_reports_too() async throws {
        // A pull request's merge commit: its first parent is the base branch's commit, which the
        // run also reports as that branch's head, and the clone stops there.
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        try await FileSystem().makeDirectory(at: path.appending(component: ".git"))
        try await FileSystem().writeText("head\nbasehead\n", at: path.appending(components: ".git", "shallow"))
        commandRunner.succeedCommand(git + ["rev-parse", "--git-path", "shallow"], output: ".git/shallow\n")
        let collected = GitHistory(
            objectFormat: "sha1",
            headSHA: "head",
            baseBranch: "main",
            mergeBaseSHA: "basehead",
            baseHeadSHA: "basehead",
            commits: [
                GitHistoryCommit(sha: "head", parents: ["basehead", "pull"], committedAt: Date(timeIntervalSince1970: 2)),
                GitHistoryCommit(sha: "basehead", parents: ["below"], committedAt: Date(timeIntervalSince1970: 1)),
            ],
            fallbackReason: nil
        )
        let server = Server(replies: [[]])

        let history = await subject.connectedGitHistory(
            collected, workingDirectory: path, refs: ["main"], limits: GitHistoryLimits(), unknown: server.unknown
        )

        // Only first parents place a commit on its branch, and both chains end at the same one.
        #expect(server.asked == [["below"]])
        #expect(history == collected)
    }

    @Test(.inTemporaryDirectory) func connectedGitHistory_keeps_the_deepening_steps_within_the_window_together() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        let shallow = path.appending(components: ".git", "shallow")
        try await FileSystem().makeDirectory(at: path.appending(component: ".git"))
        try await FileSystem().writeText("head\n", at: shallow)
        commandRunner.succeedCommand(git + ["rev-parse", "--git-path", "shallow"], output: ".git/shallow\n")
        commandRunner.succeedCommand(deepen(git, by: 50))
        commandRunner.succeedCommand(deepen(git, by: 10))
        let commandRunner = commandRunner
        // The server has none of the branch, and each fetch moves the clone one commit down it.
        let server = Server(replies: Array(repeating: ["unknown"], count: 10)) { asks in
            let chain = ["head"] + (1 ... asks).map { "c\($0)" }
            try? "c\(asks)\n".write(toFile: shallow.pathString, atomically: true, encoding: .utf8)
            commandRunner.succeedCommand(
                git + ["log", "--format=%H %P %ct", "--max-count=60", "--since=30.days.ago", "head"],
                output: zip(chain, chain.dropFirst()).map { "\($0) \($1) 1700000100\n" }.joined() + "c\(asks)  1700000000\n"
            )
            commandRunner.succeedCommand(
                git + ["log", "--no-walk", "--no-decorate", "--format=raw", "c\(asks)"],
                output: "commit c\(asks)\ntree t\nparent c\(asks + 1)\nauthor A <a@tuist.dev> 1700000000 +0000\n\n    message\n"
            )
        }

        let history = await subject.connectedGitHistory(
            GitHistory(
                objectFormat: "sha1",
                headSHA: "head",
                baseBranch: nil,
                mergeBaseSHA: nil,
                commits: [GitHistoryCommit(
                    sha: "head",
                    parents: ["c1"],
                    committedAt: Date(timeIntervalSince1970: 1_700_000_100)
                )],
                fallbackReason: nil
            ),
            workingDirectory: path,
            refs: ["main"],
            limits: GitHistoryLimits(windowDays: 30, windowCommits: 60, deepenBudgetSeconds: 5),
            unknown: server.unknown
        )

        #expect(server.asked == [["c1"], ["c2"]])
        #expect(commandRunner.called(deepen(git, by: 50)))
        #expect(commandRunner.called(deepen(git, by: 10)))
        #expect(!commandRunner.called(deepen(git, by: 100)))
        #expect(history.commits.map(\.sha) == ["head", "c1", "c2"])
    }

    @Test(.inTemporaryDirectory) func connectedGitHistory_stops_when_a_fetch_leaves_the_parent_out_of_reach() async throws {
        // The branch was rewritten on the remote, so deepening it never brings the head's parent.
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        try await FileSystem().makeDirectory(at: path.appending(component: ".git"))
        try await FileSystem().writeText("head\n", at: path.appending(components: ".git", "shallow"))
        commandRunner.succeedCommand(git + ["rev-parse", "--git-path", "shallow"], output: ".git/shallow\n")
        commandRunner.succeedCommand(deepen(git, by: 50))
        commandRunner.succeedCommand(
            git + ["log", "--format=%H %P %ct", "--max-count=5000", "--since=365.days.ago", "head"],
            output: "head  1700000100\n"
        )
        commandRunner.succeedCommand(
            git + ["log", "--no-walk", "--no-decorate", "--format=raw", "head"],
            output: "commit head\ntree t\nparent previous\nauthor A <a@tuist.dev> 1700000100 +0000\n\n    message\n"
        )
        let server = Server(replies: Array(repeating: ["previous"], count: 10))

        let history = await subject.connectedGitHistory(
            depthOneHistory(), workingDirectory: path, refs: ["main"], limits: GitHistoryLimits(), unknown: server.unknown
        )

        #expect(server.asked == [["previous"]])
        #expect(commandRunner.called(deepen(git, by: 50)))
        #expect(!commandRunner.called(deepen(git, by: 100)))
        #expect(history == depthOneHistory())
    }

    @Test(.inTemporaryDirectory) func connectedGitHistory_stops_deepening_when_a_fetch_fails() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        try await FileSystem().makeDirectory(at: path.appending(component: ".git"))
        try await FileSystem().writeText("head\n", at: path.appending(components: ".git", "shallow"))
        commandRunner.succeedCommand(git + ["rev-parse", "--git-path", "shallow"], output: ".git/shallow\n")
        // As it does offline, or for a checkout without the remote's credentials.
        commandRunner.errorCommand(deepen(git, by: 50))
        let server = Server(replies: Array(repeating: ["previous"], count: 10))

        let history = await subject.connectedGitHistory(
            depthOneHistory(), workingDirectory: path, refs: ["main"], limits: GitHistoryLimits(), unknown: server.unknown
        )

        #expect(history == depthOneHistory())
        #expect(server.asked.count == 1)
        #expect(!commandRunner.called(deepen(git, by: 100)))
    }

    /// A remote that stops answering leaves `git fetch` waiting forever. The stand-in's fetch
    /// starts a child that ignores SIGTERM, as `git-remote-https` stands for here.
    @Test(.inTemporaryDirectory, .withMockedEnvironment(), arguments: [false, true])
    func gitHistory_tears_down_a_fetch_that_outlasts_the_budget(baseBranchInCheckout: Bool) async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let bin = path.appending(component: "bin")
        try await FileSystem().makeDirectory(at: bin)
        let fetchPID = path.appending(component: "fetch.pid")
        let remotePID = path.appending(component: "remote.pid")
        try await FileSystem().writeText(
            """
            #!/bin/sh
            case "$*" in
              *"rev-parse --show-object-format"*) echo sha1 ;;
              *"rev-parse --is-shallow-repository"*) echo true ;;
              *"rev-parse --verify"*) \(baseBranchInCheckout ? "echo basehead" : "exit 1") ;;
              *" fetch "*)
                echo $$ > "\(fetchPID.pathString)"
                (trap '' TERM; exec sleep 600) &
                echo $! > "\(remotePID.pathString)"
                wait ;;
              *" log "*) ;;
              *) exit 1 ;;
            esac
            """,
            at: bin.appending(component: "git")
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: bin.appending(component: "git").pathString
        )
        try #require(Environment.mocked).variables = ["PATH": "\(bin.pathString):/usr/bin:/bin"]
        // Long enough for the stand-in's fetch to start and write both PIDs on a loaded machine, as
        // the steps before it share the budget. A fetch the teardown misses would run for 600 s.
        let budget = 3

        let start = Date()
        let history = try await GitController(commandRunner: CommandRunner()).gitHistory(
            workingDirectory: path,
            headSHA: "head",
            baseBranch: "main",
            limits: GitHistoryLimits(deepenBudgetSeconds: budget)
        )

        #expect(Date().timeIntervalSince(start) < Double(budget) + 10)
        #expect(history.mergeBaseSHA == nil)
        #expect(history.fallbackReason == (
            baseBranchInCheckout
                ? "shallow clone: the merge base with main was not found within \(budget)s"
                : "the base branch main is not in the checkout and could not be fetched within \(budget)s"
        ))
        for pidFile in [fetchPID, remotePID] {
            let contents = try await FileSystem().readTextFile(at: pidFile)
            let pid = try #require(pid_t(contents.trimmingCharacters(in: .whitespacesAndNewlines)))
            #expect(await processExits(pid), "\(pidFile.basename): process \(pid) outlived the fetch.")
        }
    }

    /// `kill(pid, 0)` also succeeds for a zombie, which the orphaned child is until launchd or init reaps it.
    private func processExits(_ pid: pid_t) async -> Bool {
        for _ in 0 ..< 50 {
            if kill(pid, 0) != 0, errno == ESRCH { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        kill(pid, SIGKILL)
        return false
    }

    @Test(.inTemporaryDirectory) func gitHistory_explains_a_missing_base_branch() async throws {
        let path = try #require(FileSystem.temporaryTestDirectory)
        let git = ["git", "-C", path.pathString]
        commandRunner.succeedCommand(git + ["rev-parse", "--show-object-format"], output: "sha256\n")
        commandRunner.succeedCommand(
            git + ["log", "--format=%H %P %ct", "--max-count=5000", "--since=365.days.ago", "head"],
            output: "head 1700000100\n"
        )

        let history = try await subject.gitHistory(
            workingDirectory: path, headSHA: "head", baseBranch: nil, limits: GitHistoryLimits()
        )

        #expect(history.objectFormat == "sha256")
        #expect(history.mergeBaseSHA == nil)
        #expect(history.fallbackReason == "no base branch is known")
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment()) func gitInfo_when_gitlab_ci() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [
            "CI_COMMIT_REF_NAME": "develop",
            "CI_EXTERNAL_PULL_REQUEST_IID": "42",
        ]
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "log", "-1"])
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "rev-parse", "HEAD"],
            output: "def456\n"
        )
        commandRunner.succeedCommand(["git", "-C", path.pathString, "remote"], output: "none")

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.ref == "refs/pull/42/merge")
        #expect(gitInfo.branch == "develop")
        #expect(gitInfo.sha == "def456")
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment()) func gitInfo_when_circleci() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [
            "CIRCLE_PULL_REQUEST": "https://github.com/tuist/tuist/pull/6740",
            "CIRCLE_BRANCH": "fix-bug",
        ]
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "log", "-1"])
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "rev-parse", "HEAD"],
            output: "ghi789\n"
        )
        commandRunner.succeedCommand(["git", "-C", path.pathString, "remote"], output: "none")

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.ref == "refs/pull/6740/merge")
        #expect(gitInfo.branch == "fix-bug")
        #expect(gitInfo.sha == "ghi789")
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment()) func gitInfo_when_buildkite() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [
            "BUILDKITE_BRANCH": "main",
            "BUILDKITE_PULL_REQUEST": "123",
        ]
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "log", "-1"])
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "rev-parse", "HEAD"],
            output: "jkl012\n"
        )
        commandRunner.succeedCommand(["git", "-C", path.pathString, "remote"], output: "none")

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.ref == "refs/pull/123/merge")
        #expect(gitInfo.branch == "main")
        #expect(gitInfo.sha == "jkl012")
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment()) func gitInfo_when_local_git_repo() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [:]
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "log", "-1"])
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "rev-parse", "HEAD"],
            output: "mno345\n"
        )
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "branch", "--show-current"],
            output: "local-branch\n"
        )
        commandRunner.succeedCommand(["git", "-C", path.pathString, "remote"], output: "none")

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.ref == nil)
        #expect(gitInfo.branch == "local-branch")
        #expect(gitInfo.sha == "mno345")
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment()) func gitInfo_when_not_git_repo() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [:]
        commandRunner.errorCommand(["git", "-C", path.pathString, "rev-parse"])

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.ref == nil)
        #expect(gitInfo.branch == nil)
        #expect(gitInfo.sha == nil)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment()) func gitInfo_when_no_commits() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [:]
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse"])
        commandRunner.errorCommand(["git", "-C", path.pathString, "log", "-1"])
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "branch", "--show-current"],
            output: "main\n"
        )
        commandRunner.succeedCommand(["git", "-C", path.pathString, "remote"], output: "none")

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.ref == nil)
        #expect(gitInfo.branch == "main")
        #expect(gitInfo.sha == nil)
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment()) func gitInfo_when_detached_head() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [:]
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "log", "-1"])
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "rev-parse", "HEAD"],
            output: "pqr678\n"
        )
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "branch", "--show-current"],
            output: ""
        )
        commandRunner.succeedCommand(["git", "-C", path.pathString, "remote"], output: "none")

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.ref == nil)
        #expect(gitInfo.branch == nil)
        #expect(gitInfo.sha == "pqr678")
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment()) func gitInfo_when_azure_devops() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [
            "BUILD_SOURCEBRANCHNAME": "feature/new-feature",
        ]
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "log", "-1"])
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "rev-parse", "HEAD"],
            output: "stu901\n"
        )
        commandRunner.succeedCommand(["git", "-C", path.pathString, "remote"], output: "none")

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.ref == nil)
        #expect(gitInfo.branch == "feature/new-feature")
        #expect(gitInfo.sha == "stu901")
    }

    @Test(.inTemporaryDirectory, .withMockedEnvironment()) func gitInfo_ci_branch_priority_over_git() async throws {
        // Given - CI environment variable should take priority over git command
        let path = try #require(FileSystem.temporaryTestDirectory)
        let mockEnvironment = try #require(Environment.mocked)
        mockEnvironment.variables = [
            "GITHUB_HEAD_REF": "ci-branch",
        ]
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse"])
        commandRunner.succeedCommand(["git", "-C", path.pathString, "log", "-1"])
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "rev-parse", "HEAD"],
            output: "vwx234\n"
        )
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "branch", "--show-current"],
            output: "local-branch\n"
        )
        commandRunner.succeedCommand(["git", "-C", path.pathString, "remote"], output: "none")

        // When
        let gitInfo = try await subject.gitInfo(workingDirectory: path)

        // Then
        #expect(gitInfo.ref == nil)
        #expect(gitInfo.branch == "ci-branch") // CI variable takes priority
        #expect(gitInfo.sha == "vwx234")
    }

    @Test(.inTemporaryDirectory) func inGitRepository_when_rev_parse_succeeds() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        commandRunner.succeedCommand(["git", "-C", path.pathString, "rev-parse"])

        // When
        let isInGitRepository = await subject.isInGitRepository(workingDirectory: path)

        // Then
        #expect(isInGitRepository == true)
    }

    @Test(.inTemporaryDirectory) func inGitRepository_when_rev_parse_fails() async throws {
        // Given
        let path = try #require(FileSystem.temporaryTestDirectory)
        commandRunner.errorCommand(["git", "-C", path.pathString, "rev-parse"])

        // When
        let isInGitRepository = await subject.isInGitRepository(workingDirectory: path)

        // Then
        #expect(isInGitRepository == false)
    }

    @Test(.inTemporaryDirectory) func commitFiles_lists_the_commits_tree_with_blobs_and_modes_up_to_the_limit() async throws {
        // The commit's tree, not the index: the reported commit may not be the checkout's.
        let path = try #require(FileSystem.temporaryTestDirectory)
        commandRunner.succeedCommand(
            ["git", "-C", path.pathString, "ls-tree", "-r", "-z", "--full-tree", "tip"],
            output: [
                "100644 blob aaa\tPackage.resolved",
                "100755 blob bbb\tScripts/run.sh",
                "120000 blob ccc\tSources/Link.swift",
                "160000 commit ddd\tVendor/Submodule",
                "100644 blob eee\tTuist/Package.swift",
            ].joined(separator: "\0") + "\0"
        )

        let listing = try await subject.commitFiles(workingDirectory: path, sha: "tip", limit: 2)

        #expect(listing.files == [
            GitCommitFile(path: "Package.resolved", blobId: "aaa", mode: 0o100644),
            GitCommitFile(path: "Scripts/run.sh", blobId: "bbb", mode: 0o100755),
        ])
        #expect(listing.truncated)

        let whole = try await subject.commitFiles(workingDirectory: path, sha: "tip", limit: 10)
        #expect(whole.files.map(\.path) == ["Package.resolved", "Scripts/run.sh", "Sources/Link.swift", "Tuist/Package.swift"])
        #expect(whole.files[2].mode == 0o120000)
        #expect(!whole.truncated)
    }
}
