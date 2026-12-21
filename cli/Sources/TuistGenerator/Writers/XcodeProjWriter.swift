import FileSystem
import Foundation
import Path
import PathKit
import TuistCore
import TuistSupport
import XcodeProj

public protocol XcodeProjWriting {
    func write(project: ProjectDescriptor) async throws
    func write(workspace: WorkspaceDescriptor) async throws
}

/// Format used to serialize each `.xcodeproj` bundle to disk.
///
/// Mirrors `XcodeProj.ProjectFormat` at the `TuistGenerator` boundary so callers don't need to
/// `import XcodeProj` just to opt into the JSON5 project format that Xcode 27.2 introduced.
public enum XcodeProjectFormat: String, Sendable, Equatable {
    case pbxproj
    case xcproj
}

extension XcodeProjWriting {
    /// Sets the given format on every project inside `workspace` before delegating to
    /// `write(workspace:)`. `XcodeProj` is a class and `projectFormat` is a `var`, so mutating
    /// each descriptor here is enough for the writer to dispatch to the right serializer.
    public func write(workspace: WorkspaceDescriptor, projectFormat: XcodeProjectFormat) async throws {
        let format: ProjectFormat
        switch projectFormat {
        case .pbxproj: format = .pbxproj
        case .xcproj: format = .xcproj
        }
        for descriptor in workspace.projectDescriptors {
            descriptor.xcodeProj.projectFormat = format
        }
        try await write(workspace: workspace)
    }
}

// MARK: -

public struct XcodeProjWriter: XcodeProjWriting {
    public struct Config {
        /// The execution context to use when writing
        /// the project descriptors within a workspace descriptor
        public var projectDescriptorWritingContext: ExecutionContext
        public init(projectDescriptorWritingContext: ExecutionContext) {
            self.projectDescriptorWritingContext = projectDescriptorWritingContext
        }

        public static var `default`: Config {
            Config(projectDescriptorWritingContext: .concurrent)
        }
    }

    private let config: Config
    private let sideEffectDescriptorExecutor: SideEffectDescriptorExecuting
    private let fileSystem: FileSystem

    public init(
        sideEffectDescriptorExecutor: SideEffectDescriptorExecuting = SideEffectDescriptorExecutor(),
        config: Config = .default,
        fileSystem: FileSystem = FileSystem()
    ) {
        self.sideEffectDescriptorExecutor = sideEffectDescriptorExecutor
        self.config = config
        self.fileSystem = fileSystem
    }

    public func write(project: ProjectDescriptor) async throws {
        try await write(project: project, schemesOrderHint: nil)
    }

    public func write(workspace: WorkspaceDescriptor) async throws {
        let allSchemes = workspace.schemeDescriptors + workspace.projectDescriptors.flatMap(\.schemeDescriptors)
        let schemesOrderHint = schemesOrderHint(schemes: allSchemes)
        try await workspace.projectDescriptors.forEach(context: config.projectDescriptorWritingContext) { projectDescriptor in
            try await write(project: projectDescriptor, schemesOrderHint: schemesOrderHint)
        }
        try workspace.xcworkspace.write(path: workspace.xcworkspacePath.path, override: true)

        try await writeSchemes(schemeDescriptors: workspace.schemeDescriptors, xccontainerPath: workspace.xcworkspacePath)
        try await writeXCSchemeManagement(
            schemes: workspace.schemeDescriptors,
            xccontainerPath: workspace.xcworkspacePath,
            schemesOrderHint: schemesOrderHint
        )

        if let workspaceSettingsDescriptor = workspace.workspaceSettingsDescriptor {
            try await writeWorkspaceSettings(
                workspaceSettingsDescriptor: workspaceSettingsDescriptor,
                xccontainerPath: workspace.xcworkspacePath
            )
        } else {
            try await deleteWorkspaceSettingsIfNeeded(xccontainerPath: workspace.xcworkspacePath)
        }
        try await sideEffectDescriptorExecutor.execute(sideEffects: workspace.sideEffectDescriptors)
    }

    // MARK: - Private

    private func write(project: ProjectDescriptor, schemesOrderHint: [String: Int]?) async throws {
        let schemesOrderHint = schemesOrderHint ?? self.schemesOrderHint(schemes: project.schemeDescriptors)

        try writePBXProj(project.xcodeProj, at: project.xcodeprojPath)
        // Schemes are written here rather than through `XcodeProj.sharedData`, which deletes and rewrites every shared
        // scheme on each write.
        try await writeSchemes(schemeDescriptors: project.schemeDescriptors, xccontainerPath: project.xcodeprojPath)
        try await writeXCSchemeManagement(
            schemes: project.schemeDescriptors,
            xccontainerPath: project.xcodeprojPath,
            schemesOrderHint: schemesOrderHint
        )

        // Side effects run last so that anything depending on a written `.xcodeproj` — including
        // `.xctestplan` files that reference now-stable PBX blueprint identifiers — runs against
        // finalized state.
        try await sideEffectDescriptorExecutor.execute(sideEffects: project.sideEffectDescriptors)
    }

    /// Writes the `.xcodeproj`, mirroring `XcodeProj.write` (workspace → project body → shared data → user
    /// data). The body is serialized as either `project.pbxproj` (OpenStep plist) or `project.xcproj`
    /// (Xcode 27.2 JSON5) depending on `xcodeProj.projectFormat`.
    ///
    /// The body is only written when its freshly serialized bytes differ from what's already on disk.
    /// Tuist's generation is byte-deterministic for an unchanged input (PBX references are stable
    /// hashes of identity and output is sorted), so an unchanged regeneration produces identical bytes;
    /// leaving the file untouched preserves its modification time and avoids the inode/mtime churn an
    /// unconditional rewrite would cause. The serialized bytes are computed once and reused for the
    /// write, so the only added cost is a single read + compare.
    ///
    /// When switching formats between generations, the file for the previous format is removed so the
    /// bundle only contains the format currently in use (`XcodeProj` picks up the first one it finds
    /// when re-reading).
    private func writePBXProj(_ xcodeProj: XcodeProj, at xcodeprojPath: AbsolutePath) throws {
        let path = xcodeprojPath.path
        try path.mkpath()
        try xcodeProj.writeWorkspace(path: path, override: true)

        switch xcodeProj.projectFormat {
        case .pbxproj:
            let outputSettings = PBXOutputSettings()
            let pbxprojPath = XcodeProj.pbxprojPath(path)
            if let output = try xcodeProj.pbxproj.dataRepresentation(outputSettings: outputSettings) {
                let existing = pbxprojPath.exists ? try? pbxprojPath.read() : nil
                if existing != output {
                    if pbxprojPath.exists { try pbxprojPath.delete() }
                    try pbxprojPath.write(output)
                }
            }
            let staleXCProj = XcodeProj.xcprojPath(path)
            if staleXCProj.exists { try staleXCProj.delete() }
        case .xcproj:
            let xcprojPath = XcodeProj.xcprojPath(path)
            let output = try xcprojData(xcodeProj.pbxproj)
            let existing = xcprojPath.exists ? try? xcprojPath.read() : nil
            if existing != output {
                if xcprojPath.exists { try xcprojPath.delete() }
                try xcprojPath.write(output)
            }
            let stalePBXProj = XcodeProj.pbxprojPath(path)
            if stalePBXProj.exists { try stalePBXProj.delete() }
        }

        try xcodeProj.writeSharedData(path: path, override: true)
        try xcodeProj.writeUserData(path: path, override: true)
    }

    /// `project.xcproj` records build phase membership on the elements of the groups and files tree, so the
    /// encoder drops files that no group holds, such as the compile-only sources of a SwiftPM C-family target
    /// (`ProjectFileElements.finalizeBuildFileReferences`). Those files are held by a group while the body is
    /// encoded, named like the one Xcode creates when it converts such a project.
    private func xcprojData(_ pbxproj: PBXProj) throws -> Data {
        let groups: [PBXGroup] = pbxproj.groups + pbxproj.variantGroups + pbxproj.versionGroups
        let grouped = Set(groups.flatMap(\.children).map(ObjectIdentifier.init))
        let ungrouped = Dictionary(
            pbxproj.buildFiles.compactMap { $0.file as? PBXFileReference }.map { (ObjectIdentifier($0), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        .filter { !grouped.contains($0.key) }.values
        .sorted { ($0.path ?? "", $0.uuid) < ($1.path ?? "", $1.uuid) }
        guard !ungrouped.isEmpty, let mainGroup = try pbxproj.rootGroup() else { return try pbxproj.xcprojData() }

        let group = PBXGroup(children: ungrouped, sourceTree: .group, name: "Recovered References")
        pbxproj.add(object: group)
        mainGroup.children.append(group)
        defer {
            mainGroup.children.removeAll { $0 === group }
            pbxproj.delete(object: group)
        }
        return try pbxproj.xcprojData()
    }

    /// Writes the schemes, leaving the files of unchanged ones untouched, and removes shared schemes that are no longer
    /// generated. User schemes Tuist didn't generate are kept.
    private func writeSchemes(schemeDescriptors: [SchemeDescriptor], xccontainerPath: AbsolutePath) async throws {
        let sharedSchemesPath = try schemeDirectory(path: xccontainerPath, shared: true)
        let sharedSchemeFileNames = Set(schemeDescriptors.filter(\.shared).map { "\($0.xcScheme.name).xcscheme" })
        if try await fileSystem.exists(sharedSchemesPath) {
            if sharedSchemeFileNames.isEmpty {
                try await fileSystem.remove(sharedSchemesPath)
            } else {
                for path in try await fileSystem.contentsOfDirectory(sharedSchemesPath)
                    where !sharedSchemeFileNames.contains(path.basename)
                {
                    try await fileSystem.remove(path)
                }
            }
        }
        for schemeDescriptor in schemeDescriptors {
            try await write(scheme: schemeDescriptor, xccontainerPath: xccontainerPath)
        }
    }

    private func schemesOrderHint(schemes: [SchemeDescriptor]) -> [String: Int] {
        let sortedSchemes = schemes.sorted {
            ($0.orderHint ?? .max, $0.xcScheme.name) < ($1.orderHint ?? .max, $1.xcScheme.name)
        }
        return sortedSchemes.reduceWithIndex(into: [String: Int]()) { $0[$1.xcScheme.name] = $2 }
    }

    private func writeWorkspaceSettings(
        workspaceSettingsDescriptor: WorkspaceSettingsDescriptor,
        xccontainerPath: AbsolutePath
    ) async throws {
        let settingsPath = WorkspaceSettingsDescriptor.xcsettingsFilePath(relativeToWorkspace: xccontainerPath)

        let parentFolder = settingsPath.removingLastComponent()
        if try await !fileSystem.exists(parentFolder) {
            try await fileSystem.makeDirectory(at: parentFolder)
        }
        try workspaceSettingsDescriptor.settings
            .write(path: settingsPath.path, override: true)

        try await writePerUserWorkspaceSettings(
            workspaceSettingsDescriptor: workspaceSettingsDescriptor,
            xccontainerPath: xccontainerPath
        )
    }

    private func writePerUserWorkspaceSettings(
        workspaceSettingsDescriptor: WorkspaceSettingsDescriptor,
        xccontainerPath: AbsolutePath
    ) async throws {
        let settings = workspaceSettingsDescriptor.settings
        guard settings.derivedDataLocationStyle != nil else { return }

        let username = NSUserName()
        let perUserSettingsPath = xccontainerPath
            .appending(try RelativePath(validating: "xcuserdata/\(username).xcuserdatad/WorkspaceSettings.xcsettings"))
        let parentFolder = perUserSettingsPath.removingLastComponent()
        if try await !fileSystem.exists(parentFolder) {
            try await fileSystem.makeDirectory(at: parentFolder)
        }

        let perUserSettings: WorkspaceSettings
        if try await fileSystem.exists(perUserSettingsPath) {
            perUserSettings = try WorkspaceSettings.at(path: perUserSettingsPath.path)
        } else {
            perUserSettings = WorkspaceSettings()
        }
        perUserSettings.derivedDataLocationStyle = settings.derivedDataLocationStyle
        perUserSettings.derivedDataCustomLocation = settings.derivedDataCustomLocation
        try perUserSettings.write(path: perUserSettingsPath.path, override: true)
    }

    private func deleteWorkspaceSettingsIfNeeded(xccontainerPath: AbsolutePath) async throws {
        let settingsPath = WorkspaceSettingsDescriptor.xcsettingsFilePath(relativeToWorkspace: xccontainerPath)
        guard try await fileSystem.exists(settingsPath) else { return }
        try await fileSystem.remove(settingsPath)
    }

    private func writeXCSchemeManagement(
        schemes: [SchemeDescriptor],
        xccontainerPath: AbsolutePath,
        schemesOrderHint: [String: Int] = [:]
    ) async throws {
        let xcschememanagementPath = try schemeDirectory(
            path: xccontainerPath,
            shared: false
        ).appending(component: "xcschememanagement.plist")
        let userStateSchemes = schemes.map { scheme in
            XCSchemeManagement.UserStateScheme(
                name: "\(scheme.xcScheme.name).xcscheme",
                shared: scheme.shared,
                orderHint: schemesOrderHint[scheme.xcScheme.name],
                isShown: !scheme.hidden
            )
        }
        try await fileSystem.makeDirectory(at: xcschememanagementPath.parentDirectory)
        try writeIfChanged(
            XCSchemeManagement(schemeUserState: userStateSchemes, suppressBuildableAutocreation: nil).dataRepresentation(),
            to: xcschememanagementPath
        )
    }

    private func write(
        scheme: SchemeDescriptor,
        xccontainerPath: AbsolutePath
    ) async throws {
        let schemeDirectory = try schemeDirectory(path: xccontainerPath, shared: scheme.shared)
        let schemePath = schemeDirectory.appending(component: "\(scheme.xcScheme.name).xcscheme")
        try await fileSystem.makeDirectory(at: schemeDirectory)
        try writeIfChanged(scheme.xcScheme.dataRepresentation(), to: schemePath)
    }

    /// Writes the data unless the file already holds it, so regenerating an unchanged project keeps the file's inode and
    /// modification date.
    private func writeIfChanged(_ data: Data?, to path: AbsolutePath) throws {
        guard let data else { return }
        if (try? Data(contentsOf: path.url)) == data { return }
        try data.write(to: path.url, options: .atomic)
    }

    private func schemeDirectory(path: AbsolutePath, shared: Bool = true) throws -> AbsolutePath {
        if shared {
            return path.appending(try RelativePath(validating: "xcshareddata/xcschemes"))
        } else {
            let username = NSUserName()
            return path.appending(try RelativePath(validating: "xcuserdata/\(username).xcuserdatad/xcschemes"))
        }
    }
}

#if DEBUG
    public class MockXcodeProjWriter: XcodeProjWriting {
        public init() {}

        public var writeProjectCalls: [ProjectDescriptor] = []
        public func write(project: ProjectDescriptor) throws {
            writeProjectCalls.append(project)
        }

        public var writeworkspaceCalls: [WorkspaceDescriptor] = []
        public func write(workspace: WorkspaceDescriptor) throws {
            writeworkspaceCalls.append(workspace)
        }
    }
#endif
