import FileSystem
import FileSystemTesting
import Foundation
import Mockable
import Noora
import TestCoverageAttribution
import Testing
import TuistAuthCommand
import TuistConstants
import TuistProcess
import TuistServer
import TuistSupport
import TuistTesting
@testable import TuistInitCommand

private struct MockKeyStrokeListening: KeyStrokeListening {
    var stubbedKeyStrokes: [KeyStroke] = []

    func listen(terminal _: any Terminaling, onKeyPress: @escaping (KeyStroke) -> OnKeyPressResult) {
        for keyStroke in stubbedKeyStrokes {
            _ = onKeyPress(keyStroke)
        }
    }
}

@Suite(.coverageAttribution)
struct InitCommandServiceTests {
    private let fileSystem = FileSystem()
    private let prompter = MockInitPrompting()
    private let loginService = MockLoginCommandServicing()
    private let createProjectService = MockCreateProjectServicing()
    private let serverAuthenticationController = MockServerAuthenticationControlling()
    #if os(macOS)
        private let initGeneratedProjectService = MockInitGeneratedProjectServicing()
    #endif
    private let keystrokeListener = MockKeyStrokeListening()
    private let createOrganizationService = MockCreateOrganizationServicing()
    private let listOrganizationsService = MockListOrganizationsServicing()
    private let getProjectService = MockGetProjectServicing()
    #if os(macOS)
        private let commandRunner = MockCommandRunning()
    #endif
    private let serverEnvironmentService = MockServerEnvironmentServicing()
    private let subject: InitCommandService

    init() {
        #if os(macOS)
            subject = InitCommandService(
                fileSystem: fileSystem,
                prompter: prompter,
                loginService: loginService,
                createProjectService: createProjectService,
                serverAuthenticationController: serverAuthenticationController,
                initGeneratedProjectService: initGeneratedProjectService,
                keystrokeListener: keystrokeListener,
                createOrganizationService: createOrganizationService,
                listOrganizationsService: listOrganizationsService,
                getProjectService: getProjectService,
                commandRunner: commandRunner,
                serverEnvironmentService: serverEnvironmentService
            )
        #else
            subject = InitCommandService(
                fileSystem: fileSystem,
                prompter: prompter,
                loginService: loginService,
                createProjectService: createProjectService,
                serverAuthenticationController: serverAuthenticationController,
                keystrokeListener: keystrokeListener,
                createOrganizationService: createOrganizationService,
                listOrganizationsService: listOrganizationsService,
                getProjectService: getProjectService,
                serverEnvironmentService: serverEnvironmentService
            )
        #endif

        given(serverEnvironmentService)
            .url(configServerURL: .any)
            .willReturn(Constants.URLs.production)

        #if os(macOS)
            given(initGeneratedProjectService)
                .run(name: .any, platform: .any, path: .any)
                .willReturn()
        #endif
    }

    #if os(macOS)
        @Test(.inTemporaryDirectory, arguments: [true, false])
        func selectsOrganizationWithoutAPersonalHandle(unattended: Bool) async throws {
            try await withMockedDependencies {
                let directory = try #require(FileSystem.temporaryTestDirectory)
                given(serverAuthenticationController).authenticationToken(serverURL: .any)
                    .willReturn(.user(accessToken: .test(email: "private@example.com"), refreshToken: .test()))
                let answers: InitPromptAnswers?
                if unattended {
                    answers = InitPromptAnswers(
                        workflowType: .connectGradleProject, integrateWithServer: true,
                        generatedProjectPlatform: "", generatedProjectName: "app",
                        accountType: .organization("second"), newOrganizationAccountHandle: ""
                    )
                } else {
                    answers = nil
                    given(prompter).promptWorkflowType(xcodeProjectOrWorkspace: .any, bazelWorkspaceDetected: .any)
                        .willReturn(.connectGradleProject)
                    given(prompter).promptProjectName(defaultName: .any).willReturn("app")
                    given(listOrganizationsService).listOrganizations(serverURL: .any).willReturn(["first", "second"])
                    given(prompter).promptAccountType(
                        authenticatedUserHandle: .value(nil),
                        organizations: .value(["first", "second"])
                    )
                    .willReturn(.organization("second"))
                }
                given(getProjectService).getProject(fullHandle: .value("second/app"), serverURL: .any)
                    .willReturn(.test(fullName: "second/app"))
                given(commandRunner).run(arguments: .any, environment: .any, workingDirectory: .any)
                    .willReturn(.init(unfolding: { nil }))

                try await subject.run(from: directory, answers: answers)

                let config = try await fileSystem.readTextFile(at: directory.appending(component: "tuist.toml"))
                #expect(config == "project = \"second/app\"\n")
            }
        }

        @Test func generatesTheRightConfiguration_when_generatedAndConnectedToServer() async throws {
            try await withMockedDependencies {
                given(prompter).promptWorkflowType(xcodeProjectOrWorkspace: .any, bazelWorkspaceDetected: .any).willReturn(
                    .createGeneratedProject
                )
                given(prompter).promptGeneratedProjectName().willReturn("Test")
                given(prompter).promptGeneratedProjectPlatform().willReturn("ios")
                given(prompter).promptAccountType(
                    authenticatedUserHandle: .value("account"), organizations: .value(["org"])
                )
                .willReturn(.createOrganizationAccount)
                given(prompter).promptNewOrganizationAccountHandle().willReturn("organization")
                given(createOrganizationService).createOrganization(
                    name: .value("organization"),
                    serverURL: .value(Constants.URLs.production)
                ).willReturn(.test())
                given(loginService).run(
                    email: .value(nil), password: .value(nil), serverURL: .any, onEvent: .any
                ).willReturn()
                given(serverAuthenticationController).authenticationToken(serverURL: .value(Constants.URLs.production))
                    .willReturn(.user(accessToken: .test(preferredUsername: "account"), refreshToken: .test()))
                given(getProjectService).getProject(
                    fullHandle: .value("organization/Test"),
                    serverURL: .value(Constants.URLs.production)
                ).willReturn(.test(fullName: "organization/Test"))
                given(createProjectService).createProject(
                    fullHandle: .value("organization/Test"),
                    buildSystem: .any,
                    serverURL: .value(Constants.URLs.production)
                ).willReturn(.test(fullName: "organization/Test"))
                given(listOrganizationsService).listOrganizations(
                    serverURL: .value(Constants.URLs.production)
                ).willReturn(["org"])

                try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) {
                    temporaryDirectory in
                    given(commandRunner).run(
                        arguments: .matching { $0.contains("mise") }, environment: .any,
                        workingDirectory: .any
                    )
                    .willReturn(.init(unfolding: { nil }))

                    // When
                    try await subject.run(from: temporaryDirectory, answers: nil)

                    // Then
                    let tuistSwift = try await fileSystem.readTextFile(
                        at: temporaryDirectory.appending(components: [
                            "Test",
                            "Tuist.swift",
                        ])
                    )
                    #expect(
                        tuistSwift == """
                        import ProjectDescription

                        let tuist = Tuist(fullHandle: "organization/Test", project: .tuist())
                        """
                    )
                }
            }
        }

        @Test func generatesTheRightConfiguration_when_generatedAndNotConnectedToServer() async throws {
            try await withMockedDependencies {
                given(prompter).promptWorkflowType(xcodeProjectOrWorkspace: .any, bazelWorkspaceDetected: .any).willReturn(
                    .createGeneratedProject
                )
                given(prompter).promptGeneratedProjectName().willReturn("Test")
                given(prompter).promptGeneratedProjectPlatform().willReturn("ios")

                try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) {
                    temporaryDirectory in
                    given(commandRunner).run(
                        arguments: .matching { $0.contains("mise") }, environment: .any,
                        workingDirectory: .any
                    )
                    .willReturn(.init(unfolding: { nil }))

                    // When
                    try await subject.run(
                        from: temporaryDirectory,
                        answers: .init(
                            workflowType: .createGeneratedProject,
                            integrateWithServer: false,
                            generatedProjectPlatform: "ios",
                            generatedProjectName: "Test",
                            accountType: .organization(""),
                            newOrganizationAccountHandle: ""
                        )
                    )

                    // Then
                    let tuistSwift = try await fileSystem.readTextFile(
                        at: temporaryDirectory.appending(components: [
                            "Test",
                            "Tuist.swift",
                        ])
                    )
                    #expect(
                        tuistSwift == """
                        import ProjectDescription

                        let tuist = Tuist(project: .tuist())
                        """
                    )
                }
            }
        }

        @Test
        func
            generatesTheRightConfiguration_when_connectingAnExistingXcodeProject_and_connectedToServer()
            async throws
        {
            try await withMockedDependencies {
                let projectName = UUID().uuidString
                given(prompter).promptWorkflowType(xcodeProjectOrWorkspace: .any, bazelWorkspaceDetected: .any)
                    .willReturn(.connectProjectOrSwiftPackage(projectName))
                given(prompter).promptAccountType(
                    authenticatedUserHandle: .value("account"), organizations: .value(["org"])
                )
                .willReturn(.userAccount("account"))
                given(loginService).run(
                    email: .value(nil), password: .value(nil), serverURL: .any, onEvent: .any
                ).willReturn()
                given(serverAuthenticationController).authenticationToken(serverURL: .value(Constants.URLs.production))
                    .willReturn(.user(accessToken: .test(preferredUsername: "account"), refreshToken: .test()))
                given(getProjectService).getProject(
                    fullHandle: .value("account/\(projectName)"),
                    serverURL: .value(Constants.URLs.production)
                ).willReturn(.test(fullName: "account/\(projectName)"))
                given(createProjectService).createProject(
                    fullHandle: .value("account/\(projectName)"),
                    buildSystem: .any,
                    serverURL: .value(Constants.URLs.production)
                ).willReturn(.test(fullName: "account/\(projectName)"))
                given(listOrganizationsService).listOrganizations(
                    serverURL: .value(Constants.URLs.production)
                ).willReturn(["org"])

                try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) {
                    temporaryDirectory in
                    // Given
                    given(commandRunner).run(
                        arguments: .matching { $0.contains("mise") }, environment: .any,
                        workingDirectory: .any
                    )
                    .willReturn(.init(unfolding: { nil }))
                    try await fileSystem.makeDirectory(
                        at: temporaryDirectory.appending(component: "\(projectName).xcodeproj")
                    )

                    // When
                    try await subject.run(from: temporaryDirectory, answers: nil)

                    // Then
                    let tuistSwift = try await fileSystem.readTextFile(
                        at: temporaryDirectory.appending(components: ["Tuist.swift"])
                    )
                    #expect(
                        tuistSwift == """
                        import ProjectDescription

                        let tuist = Tuist(fullHandle: "account/\(projectName)", project: .xcode())
                        """
                    )
                }
            }
        }

        @Test
        func
            generatesTheRightConfiguration_when_connectingAnExistingXcodeProject_and_NotConnectedToServer()
            async throws
        {
            try await withMockedDependencies {
                let projectName = UUID().uuidString
                given(prompter).promptWorkflowType(xcodeProjectOrWorkspace: .any, bazelWorkspaceDetected: .any)
                    .willReturn(.connectProjectOrSwiftPackage(projectName))

                try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) {
                    temporaryDirectory in
                    // Given
                    given(commandRunner).run(
                        arguments: .matching { $0.contains("mise") }, environment: .any,
                        workingDirectory: .any
                    )
                    .willReturn(.init(unfolding: { nil }))
                    try await fileSystem.makeDirectory(
                        at: temporaryDirectory.appending(component: "\(projectName).xcodeproj")
                    )

                    // When
                    try await subject.run(
                        from: temporaryDirectory,
                        answers: .init(
                            workflowType: .connectProjectOrSwiftPackage(projectName),
                            integrateWithServer: false,
                            generatedProjectPlatform: "",
                            generatedProjectName: projectName,
                            accountType: .organization(""),
                            newOrganizationAccountHandle: ""
                        )
                    )

                    // Then
                    let tuistSwift = try await fileSystem.readTextFile(
                        at: temporaryDirectory.appending(components: ["Tuist.swift"])
                    )
                    #expect(
                        tuistSwift == """
                        import ProjectDescription

                        let tuist = Tuist(project: .xcode())
                        """
                    )
                }
            }
        }

        @Test func generatesTheRightConfiguration_whenGeneratedForOrganization_andConnectedToServer()
            async throws
        {
            try await withMockedDependencies {
                let organizationName = UUID().uuidString
                given(prompter).promptWorkflowType(xcodeProjectOrWorkspace: .any, bazelWorkspaceDetected: .any).willReturn(
                    .createGeneratedProject
                )
                given(prompter).promptGeneratedProjectName().willReturn("Test")
                given(prompter).promptGeneratedProjectPlatform().willReturn("ios")
                given(prompter).promptAccountType(
                    authenticatedUserHandle: .value("account"),
                    organizations: .value([organizationName])
                ).willReturn(.organization(organizationName))
                given(loginService).run(
                    email: .value(nil), password: .value(nil), serverURL: .any, onEvent: .any
                ).willReturn()
                given(serverAuthenticationController).authenticationToken(serverURL: .value(Constants.URLs.production))
                    .willReturn(.user(accessToken: .test(preferredUsername: "account"), refreshToken: .test()))
                given(getProjectService).getProject(
                    fullHandle: .value("\(organizationName)/Test"),
                    serverURL: .value(Constants.URLs.production)
                ).willReturn(.test(fullName: "\(organizationName)/Test"))
                given(createProjectService).createProject(
                    fullHandle: .value("\(organizationName)/Test"),
                    buildSystem: .any,
                    serverURL: .value(Constants.URLs.production)
                ).willReturn(.test(fullName: "\(organizationName)/Test"))
                given(listOrganizationsService).listOrganizations(
                    serverURL: .value(Constants.URLs.production)
                ).willReturn([organizationName])

                try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) {
                    temporaryDirectory in
                    given(commandRunner).run(
                        arguments: .matching { $0.contains("mise") }, environment: .any,
                        workingDirectory: .any
                    )
                    .willReturn(.init(unfolding: { nil }))

                    // When
                    try await subject.run(from: temporaryDirectory, answers: nil)

                    // Then
                    let tuistSwift = try await fileSystem.readTextFile(
                        at: temporaryDirectory.appending(components: [
                            "Test",
                            "Tuist.swift",
                        ])
                    )
                    #expect(
                        tuistSwift == """
                        import ProjectDescription

                        let tuist = Tuist(fullHandle: "\(organizationName)/Test", project: .tuist())
                        """
                    )
                }
            }
        }
    #endif

    #if os(macOS)
        @Test func generatesTheRightConfiguration_when_connectingGradleProject_and_connectedToServer()
            async throws
        {
            try await withMockedDependencies {
                #if os(macOS)
                    given(prompter).promptWorkflowType(xcodeProjectOrWorkspace: .any, bazelWorkspaceDetected: .any)
                        .willReturn(.connectGradleProject)
                #endif
                given(prompter).promptAccountType(
                    authenticatedUserHandle: .value("account"), organizations: .value(["org"])
                )
                .willReturn(.userAccount("account"))
                given(loginService).run(
                    email: .value(nil), password: .value(nil), serverURL: .any, onEvent: .any
                ).willReturn()
                given(serverAuthenticationController).authenticationToken(serverURL: .value(Constants.URLs.production))
                    .willReturn(.user(accessToken: .test(preferredUsername: "account"), refreshToken: .test()))
                given(listOrganizationsService).listOrganizations(
                    serverURL: .value(Constants.URLs.production)
                ).willReturn(["org"])

                try await fileSystem.runInTemporaryDirectory(prefix: UUID().uuidString) {
                    temporaryDirectory in
                    let projectName = temporaryDirectory.basename
                    given(prompter).promptProjectName(defaultName: .value(projectName))
                        .willReturn(projectName)
                    given(getProjectService).getProject(
                        fullHandle: .value("account/\(projectName)"),
                        serverURL: .value(Constants.URLs.production)
                    ).willReturn(.test(fullName: "account/\(projectName)"))
                    given(createProjectService).createProject(
                        fullHandle: .value("account/\(projectName)"),
                        buildSystem: .any,
                        serverURL: .value(Constants.URLs.production)
                    ).willReturn(.test(fullName: "account/\(projectName)"))
                    given(commandRunner).run(
                        arguments: .matching { $0.contains("mise") }, environment: .any,
                        workingDirectory: .any
                    )
                    .willReturn(.init(unfolding: { nil }))

                    // When
                    try await subject.run(from: temporaryDirectory, answers: nil)

                    // Then
                    let tuistToml = try await fileSystem.readTextFile(
                        at: temporaryDirectory.appending(component: "tuist.toml")
                    )
                    #expect(
                        tuistToml == "project = \"account/\(projectName)\"\n"
                    )
                    let tuistSwiftExists = try await fileSystem.exists(
                        temporaryDirectory.appending(component: "Tuist.swift")
                    )
                    #expect(!tuistSwiftExists)
                }
            }
        }
    #endif
}
