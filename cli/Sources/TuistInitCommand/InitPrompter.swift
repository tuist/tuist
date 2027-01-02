import Foundation
import Mockable
import Noora

public struct InitPromptAnswers: Codable {
    public let workflowType: InitPromptingWorkflowType
    public let integrateWithServer: Bool
    public let generatedProjectPlatform: String
    public let generatedProjectName: String
    public let accountType: InitPromptingAccountType
    public let newOrganizationAccountHandle: String

    public init(
        workflowType: InitPromptingWorkflowType,
        integrateWithServer: Bool,
        generatedProjectPlatform: String,
        generatedProjectName: String,
        accountType: InitPromptingAccountType,
        newOrganizationAccountHandle: String
    ) {
        self.workflowType = workflowType
        self.integrateWithServer = integrateWithServer
        self.generatedProjectPlatform = generatedProjectPlatform
        self.generatedProjectName = generatedProjectName
        self.accountType = accountType
        self.newOrganizationAccountHandle = newOrganizationAccountHandle
    }

    public func base64EncodedJSONString() throws -> String {
        let jsonData = try JSONEncoder().encode(self)
        return jsonData.base64EncodedString()
    }
}

public enum InitPromptingWorkflowType: Codable, Equatable, CustomStringConvertible {
    #if os(macOS)
        case connectProjectOrSwiftPackage(String?)
        case createGeneratedProject
    #endif
    case connectGradleProject
    case connectBazelWorkspace

    public var description: String {
        switch self {
        #if os(macOS)
            case let .connectProjectOrSwiftPackage(name):
                if let name {
                    "Integrate with \(name)"
                } else {
                    "Integrate an Xcode project"
                }
            case .createGeneratedProject: "Create a generated project"
        #endif
        case .connectGradleProject: "Integrate a Gradle project"
        case .connectBazelWorkspace: "Integrate a Bazel workspace"
        }
    }
}

public enum InitPromptingAccountType: Codable, Equatable, CustomStringConvertible {
    case userAccount(String)
    case organization(String)
    case createOrganizationAccount

    public var description: String {
        switch self {
        case let .userAccount(handle): "My personal account: '\(handle)'"
        case let .organization(handle): "Organization: \(handle)"
        case .createOrganizationAccount: "A new organization account"
        }
    }
}

@Mockable
protocol InitPrompting {
    func promptWorkflowType(
        xcodeProjectOrWorkspace: InitCommandService.XcodeProjectOrWorkspace?,
        bazelWorkspaceDetected: Bool
    ) -> InitPromptingWorkflowType
    func promptAccountType(authenticatedUserHandle: String?, organizations: [String])
        -> InitPromptingAccountType
    func promptNewOrganizationAccountHandle() -> String
    func promptGeneratedProjectPlatform() -> String
    func promptGeneratedProjectName() -> String
    func promptProjectName(defaultName: String) -> String
}

struct InitPrompter: InitPrompting {
    func promptAccountType(authenticatedUserHandle: String?, organizations: [String])
        -> InitPromptingAccountType
    {
        // The user's own account is listed with the organizations once it is one.
        var promptOptions: [InitPromptingAccountType] = []
        if let authenticatedUserHandle, !authenticatedUserHandle.isEmpty, !organizations.contains(authenticatedUserHandle) {
            promptOptions.append(.userAccount(authenticatedUserHandle))
        }
        promptOptions += organizations.map { InitPromptingAccountType.organization($0) }
        promptOptions.append(InitPromptingAccountType.createOrganizationAccount)
        return Noora.current.singleChoicePrompt(
            title: "Account",
            question: "In which account would you like to create the project?",
            options: promptOptions
        )
    }

    func promptNewOrganizationAccountHandle() -> String {
        Noora.current.textPrompt(
            title: "Organization handle",
            prompt: "Which handle would you like to use for the new organization account?",
            description: "We recommend hyphened lower-cased handles (e.g. my-organization)",
            collapseOnAnswer: true
        )
    }

    #if os(macOS)
        func promptWorkflowType(
            xcodeProjectOrWorkspace: InitCommandService.XcodeProjectOrWorkspace?,
            bazelWorkspaceDetected: Bool
        ) -> InitPromptingWorkflowType {
            var promptOptions: [InitPromptingWorkflowType] = [
                .createGeneratedProject,
                .connectProjectOrSwiftPackage(xcodeProjectOrWorkspace?.name),
                .connectGradleProject,
            ]
            if bazelWorkspaceDetected {
                promptOptions.append(.connectBazelWorkspace)
            }
            return Noora.current.singleChoicePrompt(
                title: "Start",
                question: "How would you like to start with Tuist?",
                options: promptOptions
            )
        }
    #else
        func promptWorkflowType(
            xcodeProjectOrWorkspace _: InitCommandService.XcodeProjectOrWorkspace?,
            bazelWorkspaceDetected: Bool
        ) -> InitPromptingWorkflowType {
            var promptOptions: [InitPromptingWorkflowType] = [
                .connectGradleProject,
            ]
            if bazelWorkspaceDetected {
                promptOptions.append(.connectBazelWorkspace)
            }
            return Noora.current.singleChoicePrompt(
                title: "Start",
                question: "How would you like to start with Tuist?",
                options: promptOptions
            )
        }
    #endif

    func promptGeneratedProjectPlatform() -> String {
        Noora.current.singleChoicePrompt(
            title: "Platform",
            question: "Which platform would you like to generate code for?",
            options: [
                "iOS",
                "macOS",
                "tvOS",
                "watchOS",
            ],
            description: "The generated project's main target platform",
            collapseOnSelection: true
        ).lowercased()
    }

    func promptGeneratedProjectName() -> String {
        Noora.current.textPrompt(
            title: "Name",
            prompt: "How would you like to name the project?",
            description: "The name of the project and its main target",
            collapseOnAnswer: true
        )
    }

    func promptProjectName(defaultName: String) -> String {
        Noora.current.textPrompt(
            title: "Name",
            prompt: "How would you like to name the project?",
            defaultValue: defaultName,
            collapseOnAnswer: true
        )
    }
}
