
import Foundation
import Path
import TuistCore
import TuistSupport
import XcodeGraph
import XcodeProj
import XCTest
@testable import TuistGenerator
@testable import TuistTesting

final class XcodeProjWriterTests: TuistUnitTestCase {
    private var subject: XcodeProjWriter!

    override func setUp() {
        super.setUp()
        subject = XcodeProjWriter()
    }

    override func tearDown() {
        subject = nil
        super.tearDown()
    }

    func test_writeProject() async throws {
        // Given
        let path = try temporaryPath()
        let xcodeProjPath = path.appending(component: "Project.xcodeproj")
        let descriptor = ProjectDescriptor.test(path: path, xcodeprojPath: xcodeProjPath)

        // When
        try await subject.write(project: descriptor)

        // Then
        let exists = try await fileSystem.exists(xcodeProjPath)
        XCTAssertTrue(exists)
    }

    func test_writeProject_doesNotRewritePBXProjWhenUnchanged() async throws {
        // Given
        let path = try temporaryPath()
        let xcodeProjPath = path.appending(component: "Project.xcodeproj")
        let pbxprojPath = xcodeProjPath.appending(component: "project.pbxproj")
        let descriptor = ProjectDescriptor.test(path: path, xcodeprojPath: xcodeProjPath)

        try await subject.write(project: descriptor)
        let contentsAfterFirstWrite = try await fileSystem.readFile(at: pbxprojPath)

        // Pin the modification date in the past so an unnecessary rewrite would be observable.
        let pinnedDate = Date(timeIntervalSince1970: 0)
        try FileManager.default.setAttributes([.modificationDate: pinnedDate], ofItemAtPath: pbxprojPath.pathString)

        // When (re-generating an unchanged project)
        try await subject.write(project: descriptor)

        // Then (the file is left untouched, mtime preserved and contents intact)
        let modificationDate = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: pbxprojPath.pathString)[.modificationDate] as? Date
        )
        XCTAssertEqual(modificationDate, pinnedDate)
        let contentsAfterSecondWrite = try await fileSystem.readFile(at: pbxprojPath)
        XCTAssertEqual(contentsAfterSecondWrite, contentsAfterFirstWrite)
    }

    func test_writeProject_rewritesPBXProjWhenOnDiskDiffers() async throws {
        // Given
        let path = try temporaryPath()
        let xcodeProjPath = path.appending(component: "Project.xcodeproj")
        let pbxprojPath = xcodeProjPath.appending(component: "project.pbxproj")
        let descriptor = ProjectDescriptor.test(path: path, xcodeprojPath: xcodeProjPath)

        try await subject.write(project: descriptor)
        let expectedContents = try await fileSystem.readFile(at: pbxprojPath)

        // Simulate a stale/divergent project file on disk.
        try Data("stale".utf8).write(to: pbxprojPath.url)
        let pinnedDate = Date(timeIntervalSince1970: 0)
        try FileManager.default.setAttributes([.modificationDate: pinnedDate], ofItemAtPath: pbxprojPath.pathString)

        // When (re-generating with the same descriptor)
        try await subject.write(project: descriptor)

        // Then (the divergent file is rewritten with the freshly serialized content)
        let contents = try await fileSystem.readFile(at: pbxprojPath)
        XCTAssertEqual(contents, expectedContents)
        let modificationDate = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: pbxprojPath.pathString)[.modificationDate] as? Date
        )
        XCTAssertNotEqual(modificationDate, pinnedDate)
    }

    func test_writeProject_fileSideEffects() async throws {
        // Given
        let path = try temporaryPath()
        let xcodeProjPath = path.appending(component: "Project.xcodeproj")
        let filePath = path.appending(component: "MyFile")
        let expectedContents = "Testing".data(using: .utf8)!
        let sideEffect = SideEffectDescriptor.file(.init(
            path: filePath,
            contents: expectedContents
        ))
        let descriptor = ProjectDescriptor.test(
            path: path,
            xcodeprojPath: xcodeProjPath,
            sideEffects: [sideEffect]
        )

        // When
        try await subject.write(project: descriptor)

        // Then
        let exists = try await fileSystem.exists(filePath)
        XCTAssertTrue(exists)
        let contents = try await fileSystem.readFile(at: filePath)
        XCTAssertEqual(contents, expectedContents)
    }

    func test_writeProject_deleteFileSideEffects() async throws {
        // Given
        let path = try temporaryPath()
        let xcodeProjPath = path.appending(component: "Project.xcodeproj")
        let filePath = path.appending(component: "MyFile")
        try await fileSystem.touch(filePath)

        let sideEffect = SideEffectDescriptor.file(FileDescriptor(path: filePath, state: .absent))
        let descriptor = ProjectDescriptor.test(
            path: path,
            xcodeprojPath: xcodeProjPath,
            sideEffects: [sideEffect]
        )

        // When
        try await subject.write(project: descriptor)

        // Then
        let exists = try await fileSystem.exists(filePath)
        XCTAssertFalse(exists)
    }

    func test_generate_doesNotWipeUserData() async throws {
        // Given
        let path = try temporaryPath()
        let paths = try await createFiles([
            "Foo.xcodeproj/xcuserdata/a",
            "Foo.xcodeproj/xcuserdata/b/c",
        ])

        let xcodeProjPath = path.appending(component: "Foo.xcodeproj")
        let descriptor = ProjectDescriptor.test(
            path: path,
            xcodeprojPath: xcodeProjPath
        )

        // When
        for _ in 0 ..< 2 {
            try await subject.write(project: descriptor)
        }

        // Then
        let exists = try await paths.concurrentMap { try await self.fileSystem.exists($0) }
        XCTAssertTrue(exists.allSatisfy { $0 })
    }

    func test_generate_replacesProjectSharedSchemes() async throws {
        // Given
        let path = try temporaryPath()
        let xcodeProjPath = path.appending(component: "Project.xcodeproj")
        let schemeA = SchemeDescriptor.test(name: "SchemeA", shared: true)
        let schemeB = SchemeDescriptor.test(name: "SchemeB", shared: true)
        let schemeC = SchemeDescriptor.test(name: "SchemeC", shared: true)

        let schemesWriteOperations = [
            [schemeA, schemeB],
            [schemeA, schemeC],
        ]

        // When
        for schemes in schemesWriteOperations {
            let descriptor = ProjectDescriptor.test(
                path: path,
                xcodeprojPath: xcodeProjPath,
                schemes: schemes
            )
            try await subject.write(project: descriptor)
        }

        // Then
        let schemes = try await fileSystem.glob(directory: xcodeProjPath, include: ["**/*.xcscheme"]).collect().map(\.basename)
            .sorted()
        XCTAssertEqual(schemes, [
            "SchemeA.xcscheme",
            "SchemeC.xcscheme",
        ])
    }

    func test_generate_doesNotRewriteUnchangedSchemes() async throws {
        // Given
        let path = try temporaryPath()
        let xcworkspacePath = path.appending(component: "Workspace.xcworkspace")
        let xcodeProjPath = path.appending(component: "Project.xcodeproj")
        let schemes = [
            SchemeDescriptor.test(name: "Shared", shared: true),
            SchemeDescriptor.test(name: "User", shared: false),
        ]
        let workspace = WorkspaceDescriptor.test(
            path: path,
            xcworkspacePath: xcworkspacePath,
            projects: [ProjectDescriptor.test(path: path, xcodeprojPath: xcodeProjPath, schemes: schemes)],
            schemes: schemes
        )
        try await subject.write(workspace: workspace)
        let files = try await fileSystem.glob(
            directory: path, include: ["**/*.xcscheme", "**/xcschememanagement.plist"]
        ).collect()
        XCTAssertEqual(files.count, 6)
        // Pin the modification dates in the past so an unnecessary rewrite would be observable.
        let pinnedDate = Date(timeIntervalSince1970: 0)
        for file in files {
            try FileManager.default.setAttributes([.modificationDate: pinnedDate], ofItemAtPath: file.pathString)
        }

        // When (re-generating the unchanged workspace)
        try await subject.write(workspace: workspace)

        // Then
        for file in files {
            let modificationDate = try XCTUnwrap(
                FileManager.default.attributesOfItem(atPath: file.pathString)[.modificationDate] as? Date
            )
            XCTAssertEqual(modificationDate, pinnedDate, file.pathString)
        }
    }

    func test_generate_preservesProjectUserSchemes() async throws {
        // Given
        let path = try temporaryPath()
        let xcodeProjPath = path.appending(component: "Project.xcodeproj")
        let userSchemeA = SchemeDescriptor.test(name: "UserSchemeA", shared: false)
        let userSchemeB = SchemeDescriptor.test(name: "UserSchemeB", shared: false)

        let schemesWriteOperations = [
            [userSchemeA],
            [userSchemeB],
        ]

        // When
        for schemes in schemesWriteOperations {
            let descriptor = ProjectDescriptor.test(
                path: path,
                xcodeprojPath: xcodeProjPath,
                schemes: schemes
            )
            try await subject.write(project: descriptor)
        }

        // Then
        let schemes = try await fileSystem.glob(directory: xcodeProjPath, include: ["**/*.xcscheme"]).collect().map(\.basename)
            .sorted()
        XCTAssertEqual(schemes, [
            "UserSchemeA.xcscheme",
            "UserSchemeB.xcscheme",
        ])
    }

    func test_generate_replacesWorkspaceSharedSchemes() async throws {
        // Given
        let path = try temporaryPath()
        let xcworkspacePath = path.appending(component: "Workspace.xcworkspace")
        let schemeA = SchemeDescriptor.test(name: "SchemeA", shared: true)
        let schemeB = SchemeDescriptor.test(name: "SchemeB", shared: true)
        let schemeC = SchemeDescriptor.test(name: "SchemeC", shared: true)

        let schemesWriteOperations = [
            [schemeA, schemeB],
            [schemeA, schemeC],
        ]

        // When
        for schemes in schemesWriteOperations {
            let descriptor = WorkspaceDescriptor.test(
                path: path,
                xcworkspacePath: xcworkspacePath,
                schemes: schemes
            )
            try await subject.write(workspace: descriptor)
        }

        // Then
        let schemes = try await fileSystem.glob(directory: xcworkspacePath, include: ["**/*.xcscheme"]).collect().map(\.basename)
            .sorted()
        XCTAssertEqual(schemes, [
            "SchemeA.xcscheme",
            "SchemeC.xcscheme",
        ])
    }

    func test_generate_preservesWorkspaceUserSchemes() async throws {
        // Given
        let path = try temporaryPath()
        let xcworkspacePath = path.appending(component: "Workspace.xcworkspace")
        let userSchemeA = SchemeDescriptor.test(name: "UserSchemeA", shared: false)
        let userSchemeB = SchemeDescriptor.test(name: "UserSchemeB", shared: false)

        let schemesWriteOperations = [
            [userSchemeA],
            [userSchemeB],
        ]

        // When
        for schemes in schemesWriteOperations {
            let descriptor = WorkspaceDescriptor.test(
                path: path,
                xcworkspacePath: xcworkspacePath,
                schemes: schemes
            )
            try await subject.write(workspace: descriptor)
        }

        // Then
        let schemes = try await fileSystem.glob(directory: xcworkspacePath, include: ["**/*.xcscheme"]).collect().map(\.basename)
            .sorted()
        XCTAssertEqual(schemes, [
            "UserSchemeA.xcscheme",
            "UserSchemeB.xcscheme",
        ])
    }

    func test_generate_local_scheme() async throws {
        // Given
        let path = try temporaryPath()
        let xcodeProjPath = path.appending(component: "Project.xcodeproj")
        let userScheme = SchemeDescriptor.test(name: "UserScheme", shared: false)
        let descriptor = ProjectDescriptor.test(path: path, xcodeprojPath: xcodeProjPath, schemes: [userScheme])

        // When
        try await subject.write(project: descriptor)

        // Then
        let username = NSUserName()
        let schemesPath = xcodeProjPath.appending(components: "xcuserdata", "\(username).xcuserdatad", "xcschemes")
        let schemes = try await fileSystem.glob(directory: schemesPath, include: ["*.xcscheme"]).collect().map(\.basename)
            .sorted()
        XCTAssertEqual(schemes, [
            "UserScheme.xcscheme",
        ])
    }

    func test_writeWorkspace_ordersSchemesAlphabetically() async throws {
        // Given
        let path = try temporaryPath()
        let xcodeProjPath = path.appending(component: "Project.xcodeproj")
        let xcworkspacePath = path.appending(component: "Workspace.xcworkspace")
        let project = ProjectDescriptor.test(
            path: path,
            xcodeprojPath: xcodeProjPath,
            schemes: [
                SchemeDescriptor.test(name: "Beta", shared: true),
                SchemeDescriptor.test(name: "Alpha", shared: true),
            ]
        )
        let descriptor = WorkspaceDescriptor.test(
            path: path,
            xcworkspacePath: xcworkspacePath,
            projects: [project],
            schemes: [SchemeDescriptor.test(name: "Gamma", shared: true)]
        )

        // When
        try await subject.write(workspace: descriptor)

        // Then
        XCTAssertEqual(try orderHints(in: xcodeProjPath), ["Alpha.xcscheme": 0, "Beta.xcscheme": 1])
        XCTAssertEqual(try orderHints(in: xcworkspacePath), ["Gamma.xcscheme": 2])
    }

    func test_writeWorkspace_ordersSchemesWithOrderHintFirst() async throws {
        // Given
        let path = try temporaryPath()
        let xcodeProjPath = path.appending(component: "Project.xcodeproj")
        let xcworkspacePath = path.appending(component: "Workspace.xcworkspace")
        let project = ProjectDescriptor.test(
            path: path,
            xcodeprojPath: xcodeProjPath,
            schemes: [
                SchemeDescriptor.test(name: "Alpha", shared: true),
                SchemeDescriptor.test(name: "Beta", shared: true, orderHint: 1),
                SchemeDescriptor.test(name: "Gamma", shared: true, orderHint: 0),
            ]
        )
        let descriptor = WorkspaceDescriptor.test(
            path: path,
            xcworkspacePath: xcworkspacePath,
            projects: [project],
            schemes: [SchemeDescriptor.test(name: "Delta", shared: true)]
        )

        // When
        try await subject.write(workspace: descriptor)

        // Then
        XCTAssertEqual(try orderHints(in: xcodeProjPath), ["Gamma.xcscheme": 0, "Beta.xcscheme": 1, "Alpha.xcscheme": 2])
        XCTAssertEqual(try orderHints(in: xcworkspacePath), ["Delta.xcscheme": 3])
    }

    func test_writeProject_ordersSchemesWithTheSameOrderHintAlphabetically() async throws {
        // Given
        let path = try temporaryPath()
        let xcodeProjPath = path.appending(component: "Project.xcodeproj")
        let descriptor = ProjectDescriptor.test(
            path: path,
            xcodeprojPath: xcodeProjPath,
            schemes: [
                SchemeDescriptor.test(name: "Gamma", shared: true),
                SchemeDescriptor.test(name: "Beta", shared: true, orderHint: 0),
                SchemeDescriptor.test(name: "Alpha", shared: true, orderHint: 0),
            ]
        )

        // When
        try await subject.write(project: descriptor)

        // Then
        XCTAssertEqual(try orderHints(in: xcodeProjPath), ["Alpha.xcscheme": 0, "Beta.xcscheme": 1, "Gamma.xcscheme": 2])
    }

    func test_writeWorkspace_writesPerUserDerivedDataSettings() async throws {
        // Given
        let path = try temporaryPath()
        let xcworkspacePath = path.appending(component: "Workspace.xcworkspace")
        let derivedDataPath = try AbsolutePath(validating: "/tmp/DerivedData")
        let descriptor = WorkspaceDescriptor.test(
            path: path,
            xcworkspacePath: xcworkspacePath,
            workspaceSettingsDescriptor: WorkspaceSettingsDescriptor(
                enableAutomaticXcodeSchemes: false,
                derivedDataPath: .custom(derivedDataPath)
            )
        )

        // When
        try await subject.write(workspace: descriptor)

        // Then
        let username = NSUserName()
        let perUserSettingsPath = xcworkspacePath
            .appending(components: "xcuserdata", "\(username).xcuserdatad", "WorkspaceSettings.xcsettings")
        let perUserSettings = try WorkspaceSettings.at(path: perUserSettingsPath.path)
        XCTAssertEqual(perUserSettings.derivedDataLocationStyle, .absolutePath)
        XCTAssertEqual(perUserSettings.derivedDataCustomLocation, "/tmp/DerivedData")
    }

    func test_writeWorkspace_preservesExistingPerUserSettings() async throws {
        // Given
        let path = try temporaryPath()
        let xcworkspacePath = path.appending(component: "Workspace.xcworkspace")
        let username = NSUserName()
        let perUserSettingsPath = xcworkspacePath
            .appending(components: "xcuserdata", "\(username).xcuserdatad", "WorkspaceSettings.xcsettings")
        try await fileSystem.makeDirectory(at: perUserSettingsPath.parentDirectory)
        let existingSettings = WorkspaceSettings()
        existingSettings.autoCreateSchemes = true
        try existingSettings.write(path: perUserSettingsPath.path, override: true)

        let derivedDataPath = try AbsolutePath(validating: "/tmp/DerivedData")
        let descriptor = WorkspaceDescriptor.test(
            path: path,
            xcworkspacePath: xcworkspacePath,
            workspaceSettingsDescriptor: WorkspaceSettingsDescriptor(
                enableAutomaticXcodeSchemes: false,
                derivedDataPath: .custom(derivedDataPath)
            )
        )

        // When
        try await subject.write(workspace: descriptor)

        // Then
        let perUserSettings = try WorkspaceSettings.at(path: perUserSettingsPath.path)
        XCTAssertEqual(perUserSettings.derivedDataLocationStyle, .absolutePath)
        XCTAssertEqual(perUserSettings.derivedDataCustomLocation, "/tmp/DerivedData")
        XCTAssertEqual(perUserSettings.autoCreateSchemes, true)
    }

    func test_writeWorkspace_doesNotWritePerUserSettingsWithoutCustomDerivedData() async throws {
        // Given
        let path = try temporaryPath()
        let xcworkspacePath = path.appending(component: "Workspace.xcworkspace")
        let descriptor = WorkspaceDescriptor.test(
            path: path,
            xcworkspacePath: xcworkspacePath,
            workspaceSettingsDescriptor: WorkspaceSettingsDescriptor(
                enableAutomaticXcodeSchemes: false
            )
        )

        // When
        try await subject.write(workspace: descriptor)

        // Then
        let username = NSUserName()
        let perUserSettingsPath = xcworkspacePath
            .appending(components: "xcuserdata", "\(username).xcuserdatad", "WorkspaceSettings.xcsettings")
        let exists = try await fileSystem.exists(perUserSettingsPath)
        XCTAssertFalse(exists)
    }

    private func orderHints(in xccontainerPath: AbsolutePath) throws -> [String: Int] {
        let path = xccontainerPath
            .appending(components: "xcuserdata", "\(NSUserName()).xcuserdatad", "xcschemes", "xcschememanagement.plist")
        let schemeManagement = try XCSchemeManagement(path: path.path)
        return (schemeManagement.schemeUserState ?? []).reduce(into: [:]) { $0[$1.name] = $1.orderHint }
    }
}
