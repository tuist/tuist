import FileSystem
import Foundation
import Noora
import Path
import TuistAndroid
import TuistConfigLoader
import TuistConstants
import TuistEnvironment
import TuistLogging
import TuistProcess
import TuistServer
import TuistSupport

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#elseif os(Windows)
    import WinSDK
#endif

#if os(macOS)
    import struct TSCUtility.Version
    import TuistAutomation
    import TuistCore
    import TuistKit
    import TuistLoader
    import TuistSimulator
    import TuistXcodeBuildProducts
    import XcodeGraph
#endif

enum RunCommandServiceError: LocalizedError, Equatable {
    case invalidPreviewURL(String)
    case appNotFound(String)
    case appBundleNotFoundInArchive
    case apkNotFoundInArchive
    case missingPackageName
    case deviceNotFound(String)
    case noDevicesFound
    case multipleDestinationsFound([String])
    case schemeRunNotSupportedOnLinux
    case invalidExecutablePreview
    case incompatibleDesktopPreview
    #if os(macOS)
        case schemeNotFound(scheme: String, existing: [String])
        case schemeWithoutRunnableTarget(scheme: String)
        case invalidVersion(String)
        case workspaceNotFound(path: String)
        case missingFullHandle(displayName: String, specifier: String)
        case previewNotFound(displayName: String, specifier: String)
        case noCompatibleAppBuild(destination: String)
        case unspecifiedPlatform(target: String, platforms: [String])
    #endif

    var errorDescription: String? {
        switch self {
        case let .invalidPreviewURL(previewURL):
            return "The preview URL \(previewURL) is invalid."
        case let .appNotFound(url):
            return "The app at \(url) was not found."
        case .appBundleNotFoundInArchive:
            return "Could not find app bundle in the downloaded archive"
        case .apkNotFoundInArchive:
            return "Could not find APK in the downloaded archive"
        case .missingPackageName:
            return "The preview is missing a package name (bundle identifier). The APK cannot be launched without it."
        case let .deviceNotFound(device):
            return "Device '\(device)' not found among available devices or simulators"
        case .noDevicesFound:
            return "No devices found. Connect a device or start a simulator/emulator."
        case let .multipleDestinationsFound(devices):
            return "Multiple destinations are available (\(devices.joined(separator: ", "))). Specify one with --device in non-interactive environments."
        case .schemeRunNotSupportedOnLinux:
            return "Running schemes and specifiers is only supported on macOS. Use a preview URL instead."
        case .invalidExecutablePreview:
            return "The preview archive must contain a manifest pointing to an executable file inside the archive."
        case .incompatibleDesktopPreview:
            return "No compatible desktop build for \(ExecutablePreviewTarget.host.platform)/\(ExecutablePreviewTarget.host.architectures.joined(separator: ", ")). Publish a distribution for this operating system and CPU architecture."
        #if os(macOS)
            case let .schemeNotFound(scheme, existing):
                return "Couldn't find scheme \(scheme). The available schemes are: \(existing.joined(separator: ", "))."
            case let .schemeWithoutRunnableTarget(scheme):
                return "The scheme \(scheme) cannot be run because it contains no runnable target."
            case let .invalidVersion(version):
                return "The version \(version) is not a valid version specifier."
            case let .workspaceNotFound(path):
                return "Workspace not found expected xcworkspace at \(path)"
            case let .missingFullHandle(displayName: displayName, specifier: specifier):
                return "We couldn't run the preview \(displayName)@\(specifier) because the full handle is missing. Make sure to specify it in your \(Constants.tuistManifestFileName) file."
            case let .previewNotFound(displayName: displayName, specifier: specifier):
                return "We could not find a preview for \(displayName)@\(specifier). You can create one by running tuist share \(displayName)."
            case let .noCompatibleAppBuild(destination):
                return "No compatible app build found for destination: \(destination)"
            case let .unspecifiedPlatform(target, platforms):
                return
                    "Only single platform targets supported. The target \(target) specifies multiple supported platforms (\(platforms.joined(separator: ", ")))."
        #endif
        }
    }
}

enum DestinationDevice: Equatable, CustomStringConvertible {
    case android(AndroidDevice)
    #if os(macOS)
        case simulator(SimulatorDeviceAndRuntime)
        case physical(PhysicalDevice)
    #endif

    var isReady: Bool {
        switch self {
        case .android:
            return true
        #if os(macOS)
            case .physical:
                return true
            case let .simulator(sim):
                return !sim.device.isShutdown
        #endif
        }
    }

    var description: String {
        switch self {
        case let .android(device):
            return "\(device.name) (Android\(device.type == .emulator ? " Emulator" : ""))"
        #if os(macOS)
            case let .physical(physicalDevice):
                return physicalDevice.name
            case let .simulator(simulatorDevice):
                let description =
                    "\(simulatorDevice.device.name), \((try? simulatorDevice.runtime.platform().caseValue) ?? "Unknown platform") \(simulatorDevice.runtime.version), \(simulatorDevice.device.udid)"
                if simulatorDevice.device.isShutdown {
                    return description
                } else {
                    return description + " (Booted)"
                }
        #endif
        }
    }
}

// swiftlint:disable:next type_body_length
struct RunCommandService {
    private let configLoader: ConfigLoading
    private let getPreviewService: GetPreviewServicing
    private let fileSystem: FileSysteming
    private let remoteArtifactDownloader: RemoteArtifactDownloading
    private let fileArchiverFactory: FileArchivingFactorying
    private let adbController: AdbControlling
    private let commandRunner: CommandRunning
    private let execute: (AbsolutePath, [String]) async throws -> Void

    #if os(macOS)
        private let generatorFactory: GeneratorFactorying
        private let buildGraphInspector: BuildGraphInspecting
        private let targetBuilder: TargetBuilding
        private let targetRunner: TargetRunning
        private let listPreviewsService: ListPreviewsServicing
        private let appBundleLoader: AppBundleLoading
        private let deviceController: DeviceControlling
        private let simulatorController: SimulatorControlling
    #endif

    init() {
        #if os(macOS)
            self.init(
                configLoader: ConfigLoader(),
                getPreviewService: GetPreviewService(),
                fileSystem: FileSystem(),
                remoteArtifactDownloader: RemoteArtifactDownloader(),
                fileArchiverFactory: FileArchivingFactory(),
                adbController: AdbController(),
                generatorFactory: GeneratorFactory(),
                buildGraphInspector: BuildGraphInspector(),
                targetBuilder: TargetBuilder(),
                targetRunner: TargetRunner(),
                listPreviewsService: ListPreviewsService(),
                appBundleLoader: AppBundleLoader(),
                deviceController: DeviceController(),
                simulatorController: SimulatorController()
            )
        #else
            self.init(
                configLoader: ConfigLoader(),
                getPreviewService: GetPreviewService(),
                fileSystem: FileSystem(),
                remoteArtifactDownloader: RemoteArtifactDownloader(),
                fileArchiverFactory: FileArchivingFactory(),
                adbController: AdbController()
            )
        #endif
    }

    #if os(macOS)
        init(
            configLoader: ConfigLoading,
            getPreviewService: GetPreviewServicing,
            fileSystem: FileSysteming,
            remoteArtifactDownloader: RemoteArtifactDownloading,
            fileArchiverFactory: FileArchivingFactorying,
            adbController: AdbControlling,
            generatorFactory: GeneratorFactorying,
            buildGraphInspector: BuildGraphInspecting,
            targetBuilder: TargetBuilding,
            targetRunner: TargetRunning,
            listPreviewsService: ListPreviewsServicing,
            appBundleLoader: AppBundleLoading,
            deviceController: DeviceControlling,
            simulatorController: SimulatorControlling,
            commandRunner: CommandRunning = CommandRunner(),
            execute: @escaping (AbsolutePath, [String]) async throws -> Void = Self.execute
        ) {
            self.configLoader = configLoader
            self.getPreviewService = getPreviewService
            self.fileSystem = fileSystem
            self.remoteArtifactDownloader = remoteArtifactDownloader
            self.fileArchiverFactory = fileArchiverFactory
            self.adbController = adbController
            self.generatorFactory = generatorFactory
            self.buildGraphInspector = buildGraphInspector
            self.targetBuilder = targetBuilder
            self.targetRunner = targetRunner
            self.listPreviewsService = listPreviewsService
            self.appBundleLoader = appBundleLoader
            self.deviceController = deviceController
            self.simulatorController = simulatorController
            self.commandRunner = commandRunner
            self.execute = execute
        }
    #else
        init(
            configLoader: ConfigLoading,
            getPreviewService: GetPreviewServicing,
            fileSystem: FileSysteming,
            remoteArtifactDownloader: RemoteArtifactDownloading,
            fileArchiverFactory: FileArchivingFactorying,
            adbController: AdbControlling,
            commandRunner: CommandRunning = CommandRunner(),
            execute: @escaping (AbsolutePath, [String]) async throws -> Void = Self.execute
        ) {
            self.configLoader = configLoader
            self.getPreviewService = getPreviewService
            self.fileSystem = fileSystem
            self.remoteArtifactDownloader = remoteArtifactDownloader
            self.fileArchiverFactory = fileArchiverFactory
            self.adbController = adbController
            self.commandRunner = commandRunner
            self.execute = execute
        }
    #endif

    func run(
        path _: String?,
        runnable: Runnable,
        device: String?,
        arguments: [String] = []
    ) async throws {
        switch runnable {
        case let .url(previewLink):
            try await runPreviewLink(
                previewLink,
                device: device,
                arguments: arguments
            )
        case .scheme, .specifier:
            throw RunCommandServiceError.schemeRunNotSupportedOnLinux
        }
    }

    #if os(macOS)
        // swiftlint:disable:next function_body_length
        func run(
            path: String?,
            runnable: Runnable,
            generate: Bool,
            clean: Bool,
            configuration: String?,
            device: String?,
            osVersion: String?,
            rosetta: Bool,
            arguments: [String]
        ) async throws {
            let runPath = try await Environment.current.pathRelativeToWorkingDirectory(path)

            let osVersion = try osVersion.map { versionString in
                guard let version = versionString.version() else {
                    throw RunCommandServiceError.invalidVersion(versionString)
                }
                return version
            }

            switch runnable {
            case let .url(previewLink):
                try await runPreviewLink(
                    previewLink,
                    device: device,
                    arguments: arguments
                )
            case let .scheme(scheme):
                let device = arguments.first == "--" ? device : arguments.firstIndex(of: "-destination").flatMap {
                    arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil
                } ?? device
                let arguments = arguments.first == "--" ? Array(arguments.dropFirst()) : arguments
                try await runScheme(
                    scheme,
                    path: runPath,
                    generate: generate,
                    clean: clean,
                    configuration: configuration,
                    device: device,
                    version: osVersion,
                    rosetta: rosetta,
                    arguments: arguments
                )
            case let .specifier(
                displayName: displayName,
                specifier: specifier
            ):
                let config = try await configLoader.loadConfig(path: runPath)
                guard let fullHandle = config.fullHandle
                else {
                    throw RunCommandServiceError.missingFullHandle(
                        displayName: displayName,
                        specifier: specifier
                    )
                }
                guard let preview = try await listPreviewsService.listPreviews(
                    displayName: displayName,
                    specifier: specifier,
                    track: nil,
                    supportedPlatforms: Platform.allCases.map(DestinationType.simulator),
                    page: 1,
                    pageSize: 1,
                    distinctField: nil,
                    fullHandle: fullHandle,
                    serverURL: config.url
                ).previews.first
                else {
                    throw RunCommandServiceError.previewNotFound(
                        displayName: displayName,
                        specifier: specifier
                    )
                }
                try await runPreviewLink(
                    preview.url,
                    device: device,
                    arguments: arguments
                )
            }
        }
    #endif

    // MARK: - Preview link running

    // swiftlint:disable:next function_body_length
    private func runPreviewLink(
        _ previewLink: URL,
        device: String?,
        arguments: [String]
    ) async throws {
        guard let scheme = previewLink.scheme,
              let host = previewLink.host,
              let serverURL = URL(string: "\(scheme)://\(host)\(previewLink.port.map { ":" + String($0) } ?? "")"),
              previewLink.pathComponents.count > 4
        else { throw RunCommandServiceError.invalidPreviewURL(previewLink.absoluteString) }

        let preview = try await getPreviewService.getPreview(
            previewLink.lastPathComponent,
            fullHandle: "\(previewLink.pathComponents[1])/\(previewLink.pathComponents[2])",
            serverURL: serverURL
        )

        let device = arguments.first == "--" ? device : arguments.firstIndex(of: "-destination").flatMap {
            arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil
        } ?? device
        let arguments = arguments.first == "--" ? Array(arguments.dropFirst()) : arguments
        if device == nil || device?.lowercased() == "mac" || device?.lowercased() == "localhost" {
            if try await runDesktopPreview(preview, previewLink: previewLink, arguments: arguments) { return }
        }

        var destinationDevices: [DestinationDevice] = []

        if preview.supported_platforms.contains("android"),
           preview.builds.contains(where: { $0._type == "apk" && $0.supported_platforms.contains("android") })
        {
            let androidDevices = try await adbController.findAvailableDevices()
            destinationDevices.append(contentsOf: androidDevices.map(DestinationDevice.android))
        }

        #if os(macOS)
            let applePlatforms = preview.builds
                .filter { $0._type == "app_bundle" || $0._type == "ipa" }
                .flatMap(\.supported_platforms)
                .filter { preview.supported_platforms.contains($0) }
            if applePlatforms.contains(where: {
                [
                    "ios",
                    "ios_simulator",
                    "tvos",
                    "tvos_simulator",
                    "watchos",
                    "watchos_simulator",
                    "visionos",
                    "visionos_simulator",
                ]
                .contains($0)
            }) {
                let physicalDevices = try await deviceController.findAvailableDevices()
                destinationDevices.append(contentsOf: physicalDevices.map(DestinationDevice.physical))

                let simulators = try await appleSimulators(supportedPlatforms: applePlatforms)
                destinationDevices.append(contentsOf: simulators.map(DestinationDevice.simulator))
            }
        #endif

        if let device {
            if let matched = destinationDevices.first(where: { matchesDevice($0, name: device) }) {
                try await runApp(
                    on: matched,
                    preview: preview,
                    previewLink: previewLink
                )
            } else {
                throw RunCommandServiceError.deviceNotFound(device)
            }
            return
        }

        guard !destinationDevices.isEmpty else {
            throw RunCommandServiceError.noDevicesFound
        }

        let readyDevices = destinationDevices.filter(\.isReady)
        if readyDevices.count == 1, let readyDevice = readyDevices.first {
            try await runApp(
                on: readyDevice,
                preview: preview,
                previewLink: previewLink
            )
        } else if destinationDevices.count == 1, let onlyDevice = destinationDevices.first {
            try await runApp(
                on: onlyDevice,
                preview: preview,
                previewLink: previewLink
            )
        } else if !Environment.current.isStandardOutputInteractive || Environment.current.isCI {
            throw RunCommandServiceError.multipleDestinationsFound(destinationDevices.map(\.description))
        } else {
            let destination = Noora.current.singleChoicePrompt(
                title: nil,
                question: "Select a destination",
                options: destinationDevices,
                description: nil,
                collapseOnSelection: true,
                filterMode: .enabled,
                autoselectSingleChoice: true
            )
            try await runApp(
                on: destination,
                preview: preview,
                previewLink: previewLink
            )
        }
    }

    private func matchesDevice(_ device: DestinationDevice, name: String) -> Bool {
        switch device {
        case let .android(androidDevice):
            return androidDevice.name == name || androidDevice.id == name
        #if os(macOS)
            case let .physical(physicalDevice):
                return physicalDevice.name == name
            case let .simulator(simulatorDevice):
                return simulatorDevice.device.name == name
        #endif
        }
    }

    // MARK: - Dispatching to platform-specific run

    private func runApp(
        on destinationDevice: DestinationDevice,
        preview: Components.Schemas.Preview,
        previewLink: URL
    ) async throws {
        switch destinationDevice {
        case let .android(androidDevice):
            try await runAndroidApp(
                on: androidDevice,
                preview: preview,
                previewLink: previewLink
            )
        #if os(macOS)
            case let .physical(physicalDevice):
                let destination = DestinationType.device(physicalDevice.platform)
                let appBundle = try await downloadAppleAppBundle(
                    for: destination,
                    preview: preview,
                    previewLink: previewLink
                )
                try await runApp(
                    on: physicalDevice,
                    appBundle: appBundle
                )
            case let .simulator(simulatorDevice):
                let destination = DestinationType.simulator(try simulatorDevice.runtime.platform())
                let appBundle = try await downloadAppleAppBundle(
                    for: destination,
                    preview: preview,
                    previewLink: previewLink
                )
                try await runApp(
                    on: simulatorDevice.device,
                    appBundle: appBundle
                )
        #endif
        }
    }

    // MARK: - Desktop previews

    private func runDesktopPreview(
        _ preview: Components.Schemas.Preview,
        previewLink: URL,
        arguments: [String]
    ) async throws -> Bool {
        let hostPlatform = ExecutablePreviewTarget.host.platform
        let builds = preview.builds.filter {
            let architectures = $0.supported_architectures ?? []
            return architectures.isEmpty || architectures.contains(ExecutablePreviewTarget.host.architectures[0])
        }
        for build in builds.filter({
            $0._type == "executable" && $0.supported_platforms.contains(hostPlatform)
        }) {
            if try await runExecutablePreview(build, arguments: arguments) { return true }
        }
        #if os(macOS)
            for build in builds.filter({ $0._type == "app_bundle" && $0.supported_platforms.contains("macos") }) {
                var desktopPreview = preview
                desktopPreview.builds = [build]
                let appBundle = try await downloadAppleAppBundle(
                    for: .device(.macOS), preview: desktopPreview, previewLink: previewLink
                )
                guard let name = appBundle.infoPlist.executableName else {
                    throw RunCommandServiceError.appBundleNotFoundInArchive
                }
                let binary = appBundle.path.appending(components: "Contents", "MacOS", name)
                guard try ExecutablePreviewTarget.read(at: binary.url).isCompatible else { continue }
                try await commandRunner.runAndPrint(
                    arguments: ["/usr/bin/open", "-n", appBundle.path.pathString, "--args"] + arguments
                )
                return true
            }
        #endif
        if preview.builds.contains(where: {
            $0._type == "executable" || ($0._type == "app_bundle" && $0.supported_platforms.contains("macos"))
        }) {
            throw RunCommandServiceError.incompatibleDesktopPreview
        }
        return false
    }

    private func executableEntryPoint(in directory: AbsolutePath) async throws -> AbsolutePath {
        let manifestPath = directory.appending(component: ExecutablePreviewManifest.filename)
        guard let manifest: ExecutablePreviewManifest = try? await fileSystem.readJSONFile(at: manifestPath)
        else { throw RunCommandServiceError.invalidExecutablePreview }
        let root = try AbsolutePath(validating: directory.url.resolvingSymlinksInPath().path)
        let executable = directory.appending(manifest.executable)
        let resolved = try AbsolutePath(validating: executable.url.resolvingSymlinksInPath().path)
        guard resolved.isDescendant(of: root),
              let values = try? resolved.url.resourceValues(forKeys: [.isRegularFileKey, .isExecutableKey]),
              values.isRegularFile == true, values.isExecutable == true
        else { throw RunCommandServiceError.invalidExecutablePreview }
        return executable
    }

    private func runExecutablePreview(_ build: Components.Schemas.AppBuild, arguments: [String]) async throws -> Bool {
        guard let url = URL(string: build.url) else { throw RunCommandServiceError.appNotFound(build.url) }
        let cache = Environment.current.cacheDirectory.appending(components: "previews", (url.host ?? "local").md5)
        let directory = cache.appending(component: build.id.md5)
        if try await !fileSystem.exists(directory) {
            guard let archivePath = try await remoteArtifactDownloader.download(url: url)
            else { throw RunCommandServiceError.appNotFound(build.url) }
            let unarchiver = try FileUnarchiver(path: archivePath)
            let staging = cache.appending(component: UUID().uuidString)
            do {
                let unpacked = try await unarchiver.unzipSelfContained()
                _ = try await executableEntryPoint(in: unpacked)
                try await fileSystem.move(from: unpacked, to: staging)
                _ = try await executableEntryPoint(in: staging)
                // Only a same-filesystem rename may publish a complete distribution.
                #if os(Windows)
                    let moved = staging.pathString.withCString(encodedAs: UTF16.self) { source in
                        directory.pathString.withCString(encodedAs: UTF16.self) { MoveFileW(source, $0) }
                    }
                    if !moved {
                        let code = GetLastError()
                        guard code == ERROR_ALREADY_EXISTS || code == ERROR_FILE_EXISTS else {
                            throw NSError(domain: "Win32", code: Int(code))
                        }
                        _ = try await executableEntryPoint(in: directory)
                        try await fileSystem.remove(staging)
                    }
                #else
                    if rename(staging.pathString, directory.pathString) != 0 {
                        let code = errno
                        guard code == EEXIST || code == ENOTEMPTY else {
                            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                        }
                        _ = try await executableEntryPoint(in: directory)
                        try await fileSystem.remove(staging)
                    }
                #endif
                try? await unarchiver.delete()
                try await fileSystem.remove(archivePath)
            } catch {
                try? await fileSystem.remove(staging)
                try? await unarchiver.delete()
                try? await fileSystem.remove(archivePath)
                throw error
            }
        }
        let executable = try await executableEntryPoint(in: directory)
        guard try ExecutablePreviewTarget.read(at: executable.url).isCompatible else { return false }
        try await execute(executable, arguments)
        return true
    }

    private static func execute(_ executable: AbsolutePath, arguments: [String]) throws {
        #if os(Windows)
            let process = Process()
            process.executableURL = executable.url
            process.arguments = arguments
            try process.run()
            process.waitUntilExit()
            exit(process.terminationStatus)
        #else
            var argv = ([executable.pathString] + arguments).map { strdup($0) } + [nil]
            defer { argv.forEach { free($0) } }
            // Swift concurrency workers can block signals; the preview must receive them normally.
            var mask = sigset_t()
            var previousMask = sigset_t()
            sigemptyset(&mask)
            let error = pthread_sigmask(SIG_SETMASK, &mask, &previousMask)
            guard error == 0 else { throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO) }
            defer { pthread_sigmask(SIG_SETMASK, &previousMask, nil) }
            // Replace the wrapper, preserving the terminal, process identity, environment and exit status.
            execv(executable.pathString, &argv)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        #endif
    }

    // MARK: - Android

    private func runAndroidApp(
        on androidDevice: AndroidDevice,
        preview: Components.Schemas.Preview,
        previewLink: URL
    ) async throws {
        guard let build = preview.builds.first(where: { $0._type == "apk" && $0.supported_platforms.contains("android") })
        else { throw RunCommandServiceError.appNotFound(previewLink.absoluteString) }

        let displayName = preview.display_name ?? "app"
        guard let packageName = preview.bundle_identifier else {
            throw RunCommandServiceError.missingPackageName
        }
        try AdbController.validatePackageName(packageName)

        try await Noora.current.progressStep(
            message: "Installing \(displayName) on \(androidDevice.name)",
            successMessage: "\(displayName) was successfully launched",
            errorMessage: nil,
            showSpinner: true
        ) { updateProgress in
            guard let buildURL = URL(string: build.url)
            else { throw RunCommandServiceError.appNotFound(previewLink.absoluteString) }
            let archivePath = try await remoteArtifactDownloader.download(url: buildURL)
            guard let archivePath else { throw RunCommandServiceError.appNotFound(previewLink.absoluteString) }

            let unarchivedDirectory = try await fileArchiverFactory.makeFileUnarchiver(for: archivePath).unzip()

            let apkPath: AbsolutePath
            if try await fileSystem.exists(unarchivedDirectory.appending(component: "AndroidManifest.xml")) {
                // Artifact-backed previews return the signed APK itself, which is also a ZIP archive.
                // URLSession temporary downloads have no APK suffix, which adb requires.
                apkPath = unarchivedDirectory.appending(component: "application.apk")
                try await fileSystem.copy(archivePath, to: apkPath)
            } else if let nestedAPK = try await fileSystem.glob(directory: unarchivedDirectory, include: ["**/*.apk"])
                .collect()
                .first
            {
                apkPath = nestedAPK
            } else {
                throw RunCommandServiceError.apkNotFoundInArchive
            }

            updateProgress("Installing \(displayName) on \(androidDevice.name)")
            try await adbController.installApp(at: apkPath, device: androidDevice)

            updateProgress("Launching \(displayName) on \(androidDevice.name)")
            try await adbController.launchApp(packageName: packageName, device: androidDevice)

            try await fileSystem.remove(archivePath)
            try await fileSystem.remove(unarchivedDirectory)
        }
    }

    // MARK: - macOS-only Apple methods

    #if os(macOS)
        private func appleSimulators(
            supportedPlatforms: [String]
        ) async throws -> [SimulatorDeviceAndRuntime] {
            try await simulatorController.devicesAndRuntimes().filter { deviceAndRuntime in
                try supportedPlatforms.contains { supportedPlatform in
                    switch supportedPlatform {
                    case "ios_simulator":
                        return try deviceAndRuntime.runtime.platform() == .iOS
                    case "tvos_simulator":
                        return try deviceAndRuntime.runtime.platform() == .tvOS
                    case "watchos_simulator":
                        return try deviceAndRuntime.runtime.platform() == .watchOS
                    case "visionos_simulator":
                        return try deviceAndRuntime.runtime.platform() == .visionOS
                    default:
                        return false
                    }
                }
            }
            .sorted(by: {
                if $0.device.isShutdown != $1.device.isShutdown {
                    return !$0.device.isShutdown
                } else {
                    return $0.device.description < $1.device.description
                }
            })
        }

        private func previewSupportedPlatform(for destination: DestinationType) -> String {
            switch destination {
            case let .device(platform):
                switch platform {
                case .iOS: return "ios"
                case .macOS: return "macos"
                case .tvOS: return "tvos"
                case .watchOS: return "watchos"
                case .visionOS: return "visionos"
                }
            case let .simulator(platform):
                switch platform {
                case .iOS: return "ios_simulator"
                case .macOS: return "macos"
                case .tvOS: return "tvos_simulator"
                case .watchOS: return "watchos_simulator"
                case .visionOS: return "visionos_simulator"
                }
            case .android:
                return "android"
            }
        }

        private func downloadAppleAppBundle(
            for destination: DestinationType,
            preview: Components.Schemas.Preview,
            previewLink: URL
        ) async throws -> AppBundle {
            let targetPlatform = previewSupportedPlatform(for: destination)
            guard let buildURLString = preview.builds.first(where: {
                ($0._type == "app_bundle" || $0._type == "ipa") && $0.supported_platforms.contains(targetPlatform)
            })?.url,
                let buildURL = URL(string: buildURLString)
            else {
                throw RunCommandServiceError.noCompatibleAppBuild(destination: destination.description)
            }
            let archivePath = try await Noora.current.progressStep(message: "Downloading preview...") { _ in
                return try await remoteArtifactDownloader.download(url: buildURL)
            }
            guard let archivePath else { throw RunCommandServiceError.appNotFound(previewLink.absoluteString) }

            let unarchivedDirectory = try await fileArchiverFactory.makeFileUnarchiver(for: archivePath).unzip()
            try await fileSystem.remove(archivePath)

            guard let appBundlePath = try await
                fileSystem.glob(directory: unarchivedDirectory, include: ["*.app", "Payload/*.app"])
                .collect()
                .first
            else { throw RunCommandServiceError.appBundleNotFoundInArchive }
            return try await appBundleLoader.load(appBundlePath)
        }

        private func runApp(
            on physicalDevice: PhysicalDevice,
            appBundle: AppBundle
        ) async throws {
            try await Noora.current.progressStep(
                message: "Installing \(appBundle.infoPlist.name) on \(physicalDevice.name)",
                successMessage: "\(appBundle.infoPlist.name) was successfully launched",
                errorMessage: nil,
                showSpinner: true
            ) { updateProgress in
                try await deviceController.installApp(at: appBundle.path, device: physicalDevice)
                updateProgress("Launching \(appBundle.infoPlist.name) on \(physicalDevice.name)")
                try await deviceController.launchApp(bundleId: appBundle.infoPlist.bundleId, device: physicalDevice)
            }
        }

        private func runApp(
            on simulatorDevice: SimulatorDevice,
            appBundle: AppBundle
        ) async throws {
            try await Noora.current.progressStep(
                message: "Installing \(appBundle.infoPlist.name) on \(simulatorDevice.name)",
                successMessage: "\(appBundle.infoPlist.name) was successfully launched",
                errorMessage: nil,
                showSpinner: true
            ) { updateProgress in
                let device = try await simulatorController.booted(device: simulatorDevice)
                try await simulatorController.installApp(at: appBundle.path, device: device)
                updateProgress("Launching \(appBundle.infoPlist.name) on \(simulatorDevice.name)")
                try await simulatorController.launchApp(
                    bundleId: appBundle.infoPlist.bundleId,
                    device: device,
                    arguments: []
                )
            }
        }

        // swiftlint:disable:next function_body_length
        private func runScheme(
            _ scheme: String,
            path: AbsolutePath,
            generate: Bool,
            clean: Bool,
            configuration: String?,
            device: String?,
            version: Version?,
            rosetta: Bool,
            arguments: [String]
        ) async throws {
            let graph: Graph
            let config = try await configLoader.loadConfig(path: path)
            let generator = generatorFactory.defaultGenerator(
                config: config,
                includedTargets: [],
                coverage: .resolved(config: config)
            )
            let workspacePath = try await buildGraphInspector.workspacePath(directory: path)
            if generate || workspacePath == nil {
                Logger.current.info("Generating project for running", metadata: .section)
                graph = try await generator.generateWithGraph(
                    path: path,
                    options: config.project.generatedProject?.generationOptions
                ).1
            } else {
                graph = try await generator.load(
                    path: path,
                    options: config.project.generatedProject?.generationOptions
                )
            }

            guard let workspacePath = try await buildGraphInspector.workspacePath(directory: path) else {
                throw RunCommandServiceError.workspaceNotFound(path: path.pathString)
            }

            let graphTraverser = GraphTraverser(graph: graph)
            let runnableSchemes = buildGraphInspector.runnableSchemes(graphTraverser: graphTraverser)

            Logger.current
                .debug("Found the following runnable schemes: \(runnableSchemes.map(\.name).joined(separator: ", "))")

            guard let scheme = runnableSchemes.first(where: { $0.name == scheme }) else {
                throw RunCommandServiceError.schemeNotFound(
                    scheme: scheme,
                    existing: runnableSchemes.map(\.name)
                )
            }

            guard let graphTarget = graphTraverser.schemeRunnableTarget(scheme: scheme) else {
                throw RunCommandServiceError.schemeWithoutRunnableTarget(scheme: scheme.name)
            }

            try targetRunner.assertCanRunTarget(graphTarget.target)

            guard let buildPlatform = graphTarget.target.destinations.first?.platform,
                  graphTarget.target.destinations.platforms.count == 1
            else {
                throw RunCommandServiceError.unspecifiedPlatform(
                    target: graphTarget.target.name,
                    platforms: graphTarget.target.supportedPlatforms.map(\.rawValue)
                )
            }

            try await targetBuilder.buildTarget(
                graphTarget,
                platform: buildPlatform,
                workspacePath: workspacePath,
                scheme: scheme,
                clean: clean,
                configuration: configuration,
                buildOutputPath: nil,
                derivedDataPath: nil,
                device: device,
                osVersion: version.map { XcodeGraph.Version(stringLiteral: $0.description) },
                rosetta: rosetta,
                graphTraverser: graphTraverser,
                passthroughXcodeBuildArguments: []
            )

            let minVersion: Version?
            if let deploymentTargetVersion = graphTarget.target.deploymentTargets.configuredVersions.first?.1 {
                minVersion = deploymentTargetVersion.version()
            } else {
                minVersion = scheme.targetDependencies()
                    .flatMap {
                        graphTraverser
                            .directLocalTargetDependencies(path: $0.projectPath, name: $0.name)
                            .flatMap(\.target.deploymentTargets.configuredVersions)
                            .compactMap { $0.1.version() }
                    }
                    .sorted()
                    .first
            }

            try await targetRunner.runTarget(
                graphTarget,
                platform: buildPlatform,
                workspacePath: workspacePath,
                schemeName: scheme.name,
                configuration: configuration,
                minVersion: minVersion,
                version: version,
                deviceName: device,
                arguments: arguments
            )
        }
    #endif
}
