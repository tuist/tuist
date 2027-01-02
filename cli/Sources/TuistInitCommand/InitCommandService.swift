import FileSystem
import Foundation
import Noora
import Path
import TuistAlert
import TuistAuthCommand
import TuistBazelCommand
import TuistConstants
import TuistEnvironment
import TuistProcess
import TuistServer

public enum InitCommandServiceError: LocalizedError {
    case emptyProjectHandle

    public var errorDescription: String? {
        switch self {
        case .emptyProjectHandle:
            return "The project handel introduced is empty."
        }
    }
}

public struct InitCommandService { // swiftlint:disable:this type_body_length
    private let fileSystem: FileSystem
    private let prompter: InitPrompting
    private let loginService: LoginCommandServicing
    private let createProjectService: CreateProjectServicing
    private let createOrganizationService: CreateOrganizationServicing
    private let listOrganizationsService: ListOrganizationsServicing
    private let serverAuthenticationController: ServerAuthenticationControlling
    private let keystrokeListener: KeyStrokeListening
    private let getProjectService: GetProjectServicing
    private let commandRunner: CommandRunning
    private let serverEnvironmentService: ServerEnvironmentServicing

    enum XcodeProjectOrWorkspace: Hashable, Equatable {
        case workspace(AbsolutePath)
        case project(AbsolutePath)

        var isWorkspace: Bool {
            switch self {
            case .workspace: true
            case .project: false
            }
        }

        var isProject: Bool {
            switch self {
            case .workspace: false
            case .project: true
            }
        }

        var name: String {
            switch self {
            case let .project(path): return path.basenameWithoutExt
            case let .workspace(path): return path.basenameWithoutExt
            }
        }
    }

    #if os(macOS)
        private let initGeneratedProjectService: InitGeneratedProjectServicing

        init(
            fileSystem: FileSystem = FileSystem(),
            prompter: InitPrompting = InitPrompter(),
            loginService: LoginCommandServicing = LoginCommandService(),
            createProjectService: CreateProjectServicing = CreateProjectService(),
            serverAuthenticationController: ServerAuthenticationControlling = ServerAuthenticationController(),
            initGeneratedProjectService: InitGeneratedProjectServicing =
                InitGeneratedProjectService(),
            keystrokeListener: KeyStrokeListening = KeyStrokeListener(),
            createOrganizationService: CreateOrganizationServicing = CreateOrganizationService(),
            listOrganizationsService: ListOrganizationsServicing = ListOrganizationsService(),
            getProjectService: GetProjectServicing = GetProjectService(),
            commandRunner: CommandRunning = CommandRunner(),
            serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService()
        ) {
            self.fileSystem = fileSystem
            self.prompter = prompter
            self.loginService = loginService
            self.createProjectService = createProjectService
            self.serverAuthenticationController = serverAuthenticationController
            self.initGeneratedProjectService = initGeneratedProjectService
            self.keystrokeListener = keystrokeListener
            self.createOrganizationService = createOrganizationService
            self.listOrganizationsService = listOrganizationsService
            self.getProjectService = getProjectService
            self.commandRunner = commandRunner
            self.serverEnvironmentService = serverEnvironmentService
        }
    #else
        init(
            fileSystem: FileSystem = FileSystem(),
            prompter: InitPrompting = InitPrompter(),
            loginService: LoginCommandServicing = LoginCommandService(),
            createProjectService: CreateProjectServicing = CreateProjectService(),
            serverAuthenticationController: ServerAuthenticationControlling = ServerAuthenticationController(),
            keystrokeListener: KeyStrokeListening = KeyStrokeListener(),
            createOrganizationService: CreateOrganizationServicing = CreateOrganizationService(),
            listOrganizationsService: ListOrganizationsServicing = ListOrganizationsService(),
            getProjectService: GetProjectServicing = GetProjectService(),
            commandRunner: CommandRunning = CommandRunner(),
            serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService()
        ) {
            self.fileSystem = fileSystem
            self.prompter = prompter
            self.loginService = loginService
            self.createProjectService = createProjectService
            self.serverAuthenticationController = serverAuthenticationController
            self.keystrokeListener = keystrokeListener
            self.createOrganizationService = createOrganizationService
            self.listOrganizationsService = listOrganizationsService
            self.getProjectService = getProjectService
            self.commandRunner = commandRunner
            self.serverEnvironmentService = serverEnvironmentService
        }
    #endif

    func run(from directory: AbsolutePath, answers: InitPromptAnswers?) async throws {
        let projectDirectory: AbsolutePath

        var nextSteps: [TerminalText] = []

        let workflowType = try await promptedWorkflowType(in: directory, answers: answers)
        switch workflowType {
        #if os(macOS)
            case .createGeneratedProject:
                nextSteps.append("Generate your project with \(.command("tuist generate"))")
                nextSteps.append(
                    "Visualize your project graph with \(.command("tuist graph"))")

                let name =
                    answers?.generatedProjectName ?? prompter.promptGeneratedProjectName()
                let platform =
                    answers?.generatedProjectPlatform
                        ?? prompter.promptGeneratedProjectPlatform()
                projectDirectory = try await createGeneratedProject(
                    at: directory, name: name, platform: platform
                )
                let tuistSwiftLine: String
                if let fullHandle = try await integrateWithXcodeProjectOrWorkspace(
                    named: name,
                    in: directory,
                    answers: answers,
                    nextSteps: &nextSteps
                ) {
                    tuistSwiftLine =
                        "let tuist = Tuist(fullHandle: \"\(fullHandle)\", project: .tuist())"
                } else {
                    tuistSwiftLine = "let tuist = Tuist(project: .tuist())"
                }
                try await writeTuistSwift(tuistSwiftLine, at: projectDirectory)
            case let .connectProjectOrSwiftPackage(name):
                projectDirectory = directory
                let tuistSwiftLine: String
                if let fullHandle = try await integrateWithXcodeProjectOrWorkspace(
                    named: name ?? projectDirectory.basename,
                    in: directory,
                    answers: answers,
                    nextSteps: &nextSteps
                ) {
                    tuistSwiftLine =
                        "let tuist = Tuist(fullHandle: \"\(fullHandle)\", project: .xcode())"
                } else {
                    tuistSwiftLine = "let tuist = Tuist(project: .xcode())"
                }
                try await writeTuistSwift(tuistSwiftLine, at: projectDirectory)
        #endif
        case .connectGradleProject:
            projectDirectory = directory
            let projectName = answers?.generatedProjectName
                ?? prompter.promptProjectName(defaultName: projectDirectory.basename)
            let fullHandle = try await connectToServer(
                named: projectName,
                answers: answers,
                buildSystem: .gradle
            )
            try await writeTuistToml(fullHandle: fullHandle, at: projectDirectory)
            if let fullHandle {
                nextSteps.append(contentsOf: [
                    "Your project dashboard is available at \(.link(title: fullHandle, href: "https://tuist.dev/\(fullHandle)"))",
                    "Accelerate your builds with the \(.link(title: "Gradle remote cache", href: "https://tuist.dev/en/docs/guides/features/cache/gradle-cache"))",
                    "Get insights into your \(.link(title: "builds", href: "https://tuist.dev/en/docs/guides/features/build-insights/gradle")) and \(.link(title: "tests", href: "https://tuist.dev/en/docs/guides/features/test-insights/gradle"))",
                ])
            }
        case .connectBazelWorkspace:
            projectDirectory = directory
            let projectName = answers?.generatedProjectName
                ?? prompter.promptProjectName(defaultName: projectDirectory.basename)
            let fullHandle = try await connectToServer(
                named: projectName,
                answers: answers,
                buildSystem: .bazel
            )
            try await writeTuistToml(fullHandle: fullHandle, at: projectDirectory)
            if fullHandle != nil {
                try await BazelSetupCommandService().run(
                    directory: projectDirectory.pathString
                )
                nextSteps.append(contentsOf: [
                    "Add \(.command(".bazelrc.tuist")) to your \(.command(".gitignore")) — the credential-helper path and cache region are per-machine",
                    "Run \(.command("bazel build //...")) to see cache activity",
                ])
            }
        }

        try await mise(path: projectDirectory, nextSteps: &nextSteps)

        let currentWorkingDirectory = try await Environment.current.currentWorkingDirectory()
        if projectDirectory != currentWorkingDirectory {
            nextSteps.insert(
                "Choose the project directory with \(.command("cd \(projectDirectory.relative(to: currentWorkingDirectory).pathString)"))",
                at: 0
            )
        }

        let successMessage: TerminalText = switch workflowType {
        case .connectGradleProject:
            "Add the Tuist plugin to your \(.command("settings.gradle.kts")) to finish the Gradle integration:\n\n  \(.command("plugins { id(\"dev.tuist\") version \"\(Constants.gradlePluginVersion)\" }"))"
        case .connectBazelWorkspace:
            "Bazel workspace connected. Commit the \(.command("try-import")) line in \(.command(".bazelrc"))."
        #if os(macOS)
            case .createGeneratedProject, .connectProjectOrSwiftPackage:
                "You are all set to explore the Tuist universe"
        #endif
        }

        AlertController.current.success(
            .alert(successMessage, takeaways: nextSteps)
        )
    }

    // MARK: - Private Helpers

    private func mise(path: AbsolutePath, nextSteps _: inout [TerminalText]) async throws {
        let version = (Constants.version == "x.y.z") ? "latest" : Constants.version
        try? await commandRunner.run(
            arguments: [
                "/usr/bin/env",
                "mise",
                "use",
                "tuist@\(version!)",
                "--path",
                path.appending(component: "mise.toml").pathString,
            ],
            workingDirectory: path
        ).awaitCompletion()
    }

    #if os(macOS)
        private func createGeneratedProject(
            at directory: AbsolutePath, name: String, platform: String
        )
            async throws -> AbsolutePath
        {
            let projectDirectory = directory.appending(component: name)
            try await Noora.current.progressStep(
                message: "Creating generated project",
                successMessage: "Generated project created",
                errorMessage: "Failed to create generated project",
                showSpinner: true,
                task: { _ in
                    if !(try await fileSystem.exists(projectDirectory)) {
                        try await fileSystem.makeDirectory(at: projectDirectory)
                    }
                    try await initGeneratedProjectService.run(
                        name: name,
                        platform: platform,
                        path: projectDirectory.pathString
                    )
                }
            )
            return projectDirectory
        }

        private func writeTuistSwift(_ tuistSwiftLine: String, at projectDirectory: AbsolutePath)
            async throws
        {
            let tuistSwiftFileContent = """
            import ProjectDescription

            \(tuistSwiftLine)
            """
            let tuistSwiftFilePath = projectDirectory.appending(component: "Tuist.swift")
            if try await fileSystem.exists(tuistSwiftFilePath) {
                try await fileSystem.remove(tuistSwiftFilePath)
            }
            try await fileSystem.writeText(tuistSwiftFileContent, at: tuistSwiftFilePath)
        }
    #endif

    private func writeTuistToml(fullHandle: String?, at projectDirectory: AbsolutePath)
        async throws
    {
        var tuistTomlContent = ""
        if let fullHandle {
            tuistTomlContent = "project = \"\(fullHandle)\"\n"
        }
        let tuistTomlFilePath = projectDirectory.appending(
            component: Constants.tuistTomlFileName
        )
        if try await fileSystem.exists(tuistTomlFilePath) {
            try await fileSystem.remove(tuistTomlFilePath)
        }
        try await fileSystem.writeText(tuistTomlContent, at: tuistTomlFilePath)
    }

    private func connectToServer(
        named projectHandle: String,
        answers: InitPromptAnswers?,
        buildSystem: ServerProjectBuildSystem
    ) async throws -> String? {
        // Server integration is assumed opted-in for the interactive flow;
        // agents can opt out with `--no-server` at the CLI, which surfaces here
        // as `answers?.integrateWithServer == false`.
        let integrateWithServer = answers?.integrateWithServer ?? true
        guard integrateWithServer else { return nil }
        guard !projectHandle.isEmpty else { throw InitCommandServiceError.emptyProjectHandle }

        let serverURL = try serverEnvironmentService.url(
            configServerURL: Constants.URLs.production)
        var token = try await serverAuthenticationController.authenticationToken(serverURL: serverURL)
        if token == nil {
            try await Noora.current.collapsibleStep(
                title: "Authentication",
                successMessage: "Authenticated",
                errorMessage: "Authentication failed",
                visibleLines: 3,
                task: { progress in
                    try await loginService.run(email: nil, password: nil, serverURL: nil) {
                        event in
                        switch event {
                        case let .openingBrowser(url):
                            await withCheckedContinuation { continuation in
                                progress(
                                    "Press ENTER to open \(url) in your browser to authenticate..."
                                )
                                keystrokeListener.listen { key in
                                    switch key {
                                    case .returnKey:
                                        continuation.resume()
                                        return .abort
                                    default:
                                        return .continue
                                    }
                                }
                            }
                        default:
                            progress("\(event.description)")
                        }
                    }
                }
            )
            token = try await serverAuthenticationController.authenticationToken(serverURL: serverURL)
        }
        guard case let .user(accessToken, _) = token else {
            throw ServerSessionControllerError.unauthenticated
        }
        let account = try await accountHandle(
            answers: answers, serverURL: serverURL, personalHandle: accessToken.preferredUsername
        )
        guard !account.isEmpty else { throw ServerSessionControllerError.noDefaultAccount }
        let fullHandle = "\(account)/\(projectHandle)"

        try await Noora.current.progressStep(
            message: "Creating Tuist project",
            successMessage: "Project connected",
            errorMessage: "Project connection failed",
            showSpinner: true,
            task: { _ in
                if (try? await getProjectService.getProject(
                    fullHandle: fullHandle, serverURL: serverURL
                )) == nil {
                    _ = try await createProjectService.createProject(
                        fullHandle: fullHandle,
                        buildSystem: buildSystem,
                        serverURL: serverURL
                    )
                }
            }
        )

        return fullHandle
    }

    #if os(macOS)
        private func integrateWithXcodeProjectOrWorkspace(
            named projectHandle: String,
            in _: AbsolutePath,
            answers: InitPromptAnswers?,
            nextSteps: inout [TerminalText]
        ) async throws -> String? {
            if let fullHandle = try await connectToServer(
                named: projectHandle, answers: answers, buildSystem: .xcode
            ) {
                nextSteps.append(contentsOf: [
                    "Accelerate your builds with the \(.link(title: "cache", href: "https://tuist.dev/en/docs/guides/features/cache"))",
                    "Accelerate your test runs with \(.link(title: "selective testing", href: "https://tuist.dev/en/docs/guides/features/selective-testing"))",
                    "Accelerate your Swift package resolution with \(.link(title: "the registry", href: "https://tuist.dev/en/docs/guides/features/registry"))",
                    "Share your app easily with \(.link(title: "previews", href: "https://tuist.dev/en/docs/guides/features/previews"))",
                ])

                return fullHandle
            } else {
                nextSteps.append(contentsOf: [
                    "Learn more about how our \(.link(title: "platform capabilities", href: "https://tuist.dev/en/docs/"))",
                ])
            }

            return nil
        }
    #endif

    private func accountHandle(
        answers: InitPromptAnswers?,
        serverURL: URL,
        personalHandle: String?
    ) async throws -> String {
        let accountType: InitPromptingAccountType
        if let answers {
            accountType = answers.accountType
        } else {
            let organizations: [String]
            do {
                organizations = try await listOrganizationsService.listOrganizations(serverURL: serverURL)
            } catch where personalHandle?.isEmpty == false {
                organizations = []
            }
            accountType = prompter.promptAccountType(authenticatedUserHandle: personalHandle, organizations: organizations)
        }
        switch accountType {
        case .createOrganizationAccount:
            let organizationHandle =
                answers?.newOrganizationAccountHandle
                    ?? prompter.promptNewOrganizationAccountHandle()
            _ = try await createOrganizationService.createOrganization(
                name: organizationHandle,
                serverURL: serverURL
            )
            return organizationHandle
        case let .userAccount(handle),
             let .organization(handle):
            return handle
        }
    }

    #if os(macOS)
        private func promptedWorkflowType(
            in directory: AbsolutePath,
            answers: InitPromptAnswers?
        ) async throws -> InitPromptingWorkflowType {
            let xcodeProjectsAndWorkspaces = try await findXcodeProjectsAndWorkspaces(
                in: directory)
            let bazelWorkspaceDetected = try await isBazelWorkspace(directory)
            return answers?.workflowType
                ?? prompter
                .promptWorkflowType(
                    xcodeProjectOrWorkspace:
                    xcodeProjectsAndWorkspaces
                        .first(where: \.isWorkspace)
                        ?? xcodeProjectsAndWorkspaces.first(where: \.isProject),
                    bazelWorkspaceDetected: bazelWorkspaceDetected
                )
        }

        private func findXcodeProjectsAndWorkspaces(in directory: AbsolutePath) async throws
            -> Set<
                XcodeProjectOrWorkspace
            >
        {
            var paths = Set(
                try await fileSystem.glob(directory: directory, include: ["*.xcworkspace"])
                    .collect()
                    .filter { $0.parentDirectory.extension != "xcodeproj" }
                    .map(XcodeProjectOrWorkspace.workspace)
            )
            paths
                .formUnion(
                    try await fileSystem.glob(directory: directory, include: ["*.xcodeproj"])
                        .collect()
                        .map(XcodeProjectOrWorkspace.project)
                )
            return paths
        }
    #else
        private func promptedWorkflowType(
            in directory: AbsolutePath,
            answers: InitPromptAnswers?
        ) async throws -> InitPromptingWorkflowType {
            let bazelWorkspaceDetected = try await isBazelWorkspace(directory)
            return answers?.workflowType
                ?? prompter.promptWorkflowType(
                    xcodeProjectOrWorkspace: nil,
                    bazelWorkspaceDetected: bazelWorkspaceDetected
                )
        }
    #endif

    private func isBazelWorkspace(_ directory: AbsolutePath) async throws -> Bool {
        for marker in ["WORKSPACE", "WORKSPACE.bazel", "MODULE.bazel"] {
            if try await fileSystem.exists(directory.appending(component: marker)) {
                return true
            }
        }
        return false
    }
}
