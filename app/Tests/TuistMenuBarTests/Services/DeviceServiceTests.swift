import FileSystem
import Foundation
import Mockable
import Path
import TuistAndroid
import TuistAppStorage
import TuistAutomation
import TuistConstants
import TuistCore
import TuistProcess
import TuistServer
import TuistSupport
import TuistTesting
import TuistXcodeBuildProducts
import XCTest

@testable import TuistMenuBar

final class DeviceServiceTests: TuistUnitTestCase {
    private var subject: DeviceService!
    private var simulatorController: MockSimulatorControlling!
    private var getPreviewService: MockGetPreviewServicing!
    private var fileUnarchiver: MockFileUnarchiving!
    private var remoteArtifactDownloader: MockRemoteArtifactDownloading!
    private var appBundleLoader: MockAppBundleLoading!
    private var appStorage: MockAppStoring!
    private var deviceController: MockDeviceControlling!
    private var adbController: MockAdbControlling!
    private var taskStatusReporter: MockTaskStatusReporting!
    private var menuBarFocusService: MockMenuBarFocusServicing!
    private var previewLaunchConfirmationService: MockPreviewLaunchConfirmationServicing!
    private var serverEnvironmentService: MockServerEnvironmentServicing!
    private var fileArchiverFactory: MockFileArchivingFactorying!
    private var commandRunner: MockCommandRunning!
    private var macPreviewsDirectory: AbsolutePath!

    private let previewURL =
        URL(
            string:
            "tuist:open-preview?server_url=https://tuist.dev&preview_id=01912892-3778-7297-8ca9-d66ac7ee2a53&full_handle=tuist/ios_app_with_frameworks"
        )!

    private let iPhone15: SimulatorDeviceAndRuntime = .test(
        device: .test(
            udid: "iphone-15-id",
            name: "iPhone 15"
        )
    )
    private let iPhone15Pro: SimulatorDeviceAndRuntime = .test(
        device: .test(
            udid: "iphone-15-pro-id",
            name: "iPhone 15 Pro"
        )
    )
    private let appleTV: SimulatorDeviceAndRuntime = .test(
        device: .test(
            udid: "apple-tv-id",
            name: "Apple TV"
        )
    )

    override func setUp() {
        super.setUp()

        simulatorController = .init()
        getPreviewService = .init()
        fileArchiverFactory = MockFileArchivingFactorying()
        commandRunner = MockCommandRunning()
        macPreviewsDirectory = try? temporaryPath().appending(component: "Previews")
        remoteArtifactDownloader = .init()
        appBundleLoader = .init()
        appStorage = .init()
        deviceController = .init()
        adbController = .init()
        taskStatusReporter = .init()
        menuBarFocusService = MockMenuBarFocusServicing()
        previewLaunchConfirmationService = MockPreviewLaunchConfirmationServicing()
        serverEnvironmentService = MockServerEnvironmentServicing()

        subject = DeviceService(
            taskStatusReporter: taskStatusReporter,
            appStorage: appStorage,
            deviceController: deviceController,
            simulatorController: simulatorController,
            adbController: adbController,
            getPreviewService: getPreviewService,
            fileArchiverFactory: fileArchiverFactory,
            remoteArtifactDownloader: remoteArtifactDownloader,
            fileSystem: fileSystem,
            appBundleLoader: appBundleLoader,
            menuBarFocusService: menuBarFocusService,
            previewLaunchConfirmationService: previewLaunchConfirmationService,
            serverEnvironmentService: serverEnvironmentService,
            commandRunner: commandRunner,
            macPreviewsDirectory: macPreviewsDirectory
        )

        given(commandRunner)
            .run(arguments: .any, environment: .any, workingDirectory: .any)
            .willProduce { _, _, _ in .init(unfolding: { nil }) }

        given(deviceController)
            .findAvailableDevices()
            .willReturn([])

        given(adbController)
            .isAdbAvailable()
            .willReturn(false)

        given(adbController)
            .findAvailableDevices()
            .willReturn([])

        given(appStorage)
            .get(.any as Parameter<PinnedSimulatorsKey.Type>)
            .willReturn([])

        given(appStorage)
            .get(.any as Parameter<SelectedDeviceKey.Type>)
            .willReturn(.simulator(id: iPhone15.id))

        given(appStorage)
            .set(.any as Parameter<SelectedDeviceKey.Type>, value: .any)
            .willReturn()

        given(simulatorController)
            .devicesAndRuntimes()
            .willReturn(
                [
                    iPhone15,
                    iPhone15Pro,
                    appleTV,
                ]
            )

        given(deviceController)
            .installApp(at: .any, device: .any)
            .willReturn()

        given(deviceController)
            .launchApp(
                bundleId: .any,
                device: .any
            )
            .willReturn()

        given(menuBarFocusService)
            .focus()
            .willReturn()

        given(previewLaunchConfirmationService)
            .confirm(appName: .any, fullHandle: .any, serverURL: .any)
            .willReturn(true)

        given(serverEnvironmentService)
            .url()
            .willReturn(Constants.URLs.production)

        fileUnarchiver = MockFileUnarchiving()
        given(fileArchiverFactory)
            .makeFileUnarchiver(for: .any)
            .willReturn(fileUnarchiver)

        Matcher.register(SimulatorDeviceAndRuntime?.self)
        Matcher.register([SimulatorDeviceAndRuntime].self)
        Matcher.register(SelectedDevice?.self)
        Matcher.register(AndroidDevice.self)
        Matcher.register([AndroidDevice].self)
    }

    override func tearDown() {
        simulatorController = nil
        getPreviewService = nil
        fileUnarchiver = nil
        remoteArtifactDownloader = nil
        appBundleLoader = nil
        appStorage = nil
        adbController = nil
        subject = nil
        taskStatusReporter = nil
        fileArchiverFactory = nil
        commandRunner = nil
        macPreviewsDirectory = nil
        previewLaunchConfirmationService = nil
        serverEnvironmentService = nil

        Matcher.reset()

        super.tearDown()
    }

    func test_loadDevices_when_appStorage_is_empty_and_no_simulator_is_booted() async throws {
        // Given
        appStorage.reset()
        simulatorController.reset()

        await given(taskStatusReporter)
            .add(status: .any)
            .willReturn()

        given(appStorage)
            .get(.any as Parameter<PinnedSimulatorsKey.Type>)
            .willReturn([])

        given(appStorage)
            .get(.any as Parameter<SelectedDeviceKey.Type>)
            .willReturn(nil)

        let simulators: [SimulatorDeviceAndRuntime] = [
            .test(
                device: .test(
                    name: "iPhone 15"
                )
            ),
            .test(
                device: .test(
                    name: "iPhone 15 Pro"
                )
            ),
        ]

        given(simulatorController)
            .devicesAndRuntimes()
            .willReturn(simulators)

        // When
        try await subject.loadDevices()

        // Then
        XCTAssertEqual(subject.selectedDevice, nil)
    }

    func test_loadDevices_when_appStorage_is_empty_and_a_simulator_is_booted() async throws {
        // Given
        appStorage.reset()
        simulatorController.reset()

        await given(taskStatusReporter)
            .add(status: .any)
            .willReturn()

        given(appStorage)
            .get(.any as Parameter<PinnedSimulatorsKey.Type>)
            .willReturn([])

        given(appStorage)
            .get(.any as Parameter<SelectedDeviceKey.Type>)
            .willReturn(nil)

        let simulators: [SimulatorDeviceAndRuntime] = [
            .test(
                device: .test(
                    name: "iPhone 15"
                )
            ),
            .test(
                device: .test(
                    state: "Booted",
                    name: "iPhone 15 Pro"
                )
            ),
        ]

        given(simulatorController)
            .devicesAndRuntimes()
            .willReturn(simulators)

        // When
        try await subject.loadDevices()

        // Then
        XCTAssertEqual(subject.selectedDevice, .simulator(try XCTUnwrap(simulators.last)))
    }

    func test_loadDevices_when_appStorage_contains_selected_and_pinned_simulators() async throws {
        // Given
        appStorage.reset()

        await given(taskStatusReporter)
            .add(status: .any)
            .willReturn()

        given(appStorage)
            .get(.any as Parameter<PinnedSimulatorsKey.Type>)
            .willReturn(
                [
                    appleTV,
                    iPhone15,
                ]
            )

        given(appStorage)
            .get(.any as Parameter<SelectedDeviceKey.Type>)
            .willReturn(.simulator(id: appleTV.id))

        // When
        try await subject.loadDevices()

        // Then
        XCTAssertEqual(subject.selectedDevice, .simulator(appleTV))
    }

    func test_reloadDevices() async throws {
        // Given
        appStorage.reset()
        deviceController.reset()

        await given(taskStatusReporter)
            .add(status: .any)
            .willReturn()

        given(appStorage)
            .get(.any as Parameter<PinnedSimulatorsKey.Type>)
            .willReturn([])

        given(appStorage)
            .get(.any as Parameter<SelectedDeviceKey.Type>)
            .willReturn(nil)

        let iPhone11 = PhysicalDevice.test(
            name: "iPhone 11",
            transportType: .usb,
            connectionState: .connected
        )

        let iPhone12 = PhysicalDevice.test(
            name: "iPhone 12",
            transportType: .wifi,
            connectionState: .connected
        )

        let watchS9 = PhysicalDevice.test(
            name: "Watch S9",
            transportType: nil,
            connectionState: .disconnected
        )

        given(deviceController)
            .findAvailableDevices()
            .willReturn([iPhone11, iPhone12, watchS9])

        // When
        try await subject.loadDevices()

        // Then
        XCTAssertEqual(subject.devices, [iPhone11, iPhone12, watchS9])
    }

    func test_selectSimulator() async throws {
        // Given
        await given(taskStatusReporter)
            .add(status: .any)
            .willReturn()

        try await subject.loadDevices()

        // When
        await subject.selectDevice(.simulator(iPhone15Pro))

        // Then
        XCTAssertEqual(subject.selectedDevice, .simulator(iPhone15Pro))
        verify(appStorage)
            .set(
                .any as Parameter<SelectedDeviceKey.Type>,
                value: .value(.simulator(id: iPhone15Pro.id))
            )
            .called(1)
    }

    func test_selectPhysicalDevice() async throws {
        // Given
        await given(taskStatusReporter)
            .add(status: .any)
            .willReturn()

        deviceController.reset()

        let myiPhone: PhysicalDevice = .test()

        given(deviceController)
            .findAvailableDevices()
            .willReturn([myiPhone])

        try await subject.loadDevices()

        // When
        await subject.selectDevice(.device(myiPhone))

        // Then
        XCTAssertEqual(subject.selectedDevice, .device(myiPhone))
        verify(appStorage)
            .set(
                .any as Parameter<SelectedDeviceKey.Type>,
                value: .value(.device(id: myiPhone.id))
            )
            .called(1)
    }

    func test_launchPreviewDeeplink() async throws {
        // Given
        await given(taskStatusReporter)
            .add(status: .any)
            .willReturn()

        try await subject.loadDevices()

        given(getPreviewService)
            .getPreview(
                .value("01912892-3778-7297-8ca9-d66ac7ee2a53"),
                fullHandle: .value("tuist/ios_app_with_frameworks"),
                serverURL: .value(Constants.URLs.production)
            )
            .willReturn(.test())

        let downloadedArchive = try temporaryPath().appending(component: "archive")

        given(remoteArtifactDownloader)
            .download(url: .any)
            .willReturn(downloadedArchive)

        let unarchivedPath = try temporaryPath().appending(component: "unarchived")
        try await FileSystem().makeDirectory(at: unarchivedPath)

        given(fileUnarchiver)
            .unzip()
            .willReturn(unarchivedPath)

        let appPath = unarchivedPath.appending(component: "App.app")
        try await FileSystem().touch(appPath)

        given(appBundleLoader)
            .load(.any)
            .willReturn(
                .test(
                    path: appPath,
                    infoPlist: .test(
                        bundleId: "tuist.app",
                        supportedPlatforms: [
                            .simulator(.iOS),
                        ]
                    )
                )
            )

        given(simulatorController)
            .booted(device: .any, forced: .any)
            .willProduce { device, _ in device }

        given(simulatorController)
            .installApp(at: .any, device: .any)
            .willReturn()

        given(simulatorController)
            .launchApp(bundleId: .any, device: .any, arguments: .any)
            .willReturn()

        // When
        try await subject.launchPreviewDeeplink(with: previewURL)

        // Then
        verify(simulatorController)
            .installApp(
                at: .value(appPath),
                device: .value(iPhone15.device)
            )
            .called(1)
        verify(simulatorController)
            .launchApp(
                bundleId: .value("tuist.app"),
                device: .value(iPhone15.device),
                arguments: .value([])
            )
            .called(1)
        verify(menuBarFocusService)
            .focus()
            .called(1)
    }

    func test_launchPreviewDeeplink_when_physical_device_selected() async throws {
        // Given
        await given(taskStatusReporter)
            .add(status: .any)
            .willReturn()

        let myiPhone: PhysicalDevice = .test()
        given(deviceController)
            .findAvailableDevices()
            .willReturn([myiPhone])

        try await subject.loadDevices()

        await subject.selectDevice(.device(myiPhone))

        given(getPreviewService)
            .getPreview(
                .value("01912892-3778-7297-8ca9-d66ac7ee2a53"),
                fullHandle: .value("tuist/ios_app_with_frameworks"),
                serverURL: .value(Constants.URLs.production)
            )
            .willReturn(.test())

        let downloadedArchive = try temporaryPath().appending(component: "archive")

        given(remoteArtifactDownloader)
            .download(url: .any)
            .willReturn(downloadedArchive)

        let unarchivedPath = try temporaryPath().appending(component: "unarchived")
        try await FileSystem().makeDirectory(at: unarchivedPath)

        given(fileUnarchiver)
            .unzip()
            .willReturn(unarchivedPath)

        let appPath = unarchivedPath.appending(component: "iphoneos-App.app")
        try await FileSystem().touch(appPath)

        given(appBundleLoader)
            .load(.value(appPath))
            .willReturn(
                .test(
                    path: appPath,
                    infoPlist: .test(
                        bundleId: "tuist.app",
                        supportedPlatforms: [
                            .device(.iOS),
                        ]
                    )
                )
            )

        // When
        try await subject.launchPreviewDeeplink(with: previewURL)

        // Then
        verify(deviceController)
            .installApp(
                at: .value(appPath),
                device: .value(myiPhone)
            )
            .called(1)
        verify(deviceController)
            .launchApp(
                bundleId: .value("tuist.app"),
                device: .value(myiPhone)
            )
            .called(1)
    }

    func test_launchPreviewDeeplink_when_physical_device_selected_and_preview_is_ipa() async throws {
        // Given
        let myiPhone: PhysicalDevice = .test()
        given(deviceController)
            .findAvailableDevices()
            .willReturn([myiPhone])

        await given(taskStatusReporter)
            .add(status: .any)
            .willReturn()

        try await subject.loadDevices()

        await subject.selectDevice(.device(myiPhone))

        given(getPreviewService)
            .getPreview(
                .value("01912892-3778-7297-8ca9-d66ac7ee2a53"),
                fullHandle: .value("tuist/ios_app_with_frameworks"),
                serverURL: .value(Constants.URLs.production)
            )
            .willReturn(
                .test(
                    builds: [
                        .test(supportedPlatforms: [.ios]),
                    ]
                )
            )

        let downloadedArchive = try temporaryPath().appending(component: "archive")

        given(remoteArtifactDownloader)
            .download(url: .any)
            .willReturn(downloadedArchive)

        let unarchivedPath = try temporaryPath().appending(component: "unarchived")
        try await FileSystem().makeDirectory(at: unarchivedPath)

        given(fileUnarchiver)
            .unzip()
            .willReturn(unarchivedPath)

        let payloadPath = unarchivedPath.appending(component: "Payload")
        let appPath = payloadPath.appending(component: "iphoneos-App.app")
        try await fileSystem.makeDirectory(at: appPath)

        given(appBundleLoader)
            .load(.value(appPath))
            .willReturn(
                .test(
                    path: appPath,
                    infoPlist: .test(
                        bundleId: "tuist.app",
                        supportedPlatforms: [
                            .device(.iOS),
                        ]
                    )
                )
            )

        // When
        try await subject.launchPreviewDeeplink(with: previewURL)

        // Then
        verify(deviceController)
            .installApp(
                at: .value(appPath),
                device: .value(myiPhone)
            )
            .called(1)
        verify(deviceController)
            .launchApp(
                bundleId: .value("tuist.app"),
                device: .value(myiPhone)
            )
            .called(1)
    }

    func test_launchPreviewDeeplink_when_no_simulator_selected() async throws {
        // When / Then
        await XCTAssertThrowsSpecific(
            try await subject.launchPreviewDeeplink(with: previewURL),
            SimulatorsViewModelError.noSelectedSimulator
        )
    }

    func test_launchPreviewDeeplink_when_deeplink_is_invalid() async throws {
        // Given
        try await subject.loadDevices()

        let invalidDeeplinkURL =
            "tuist:open-preview?server_url=https://tuist.dev&preview_id=01912892-3778-7297-8ca9-d66ac7ee2a53"

        // When / Then
        await XCTAssertThrowsSpecific(
            try await subject.launchPreviewDeeplink(
                with: try XCTUnwrap(URL(string: invalidDeeplinkURL))
            ),
            SimulatorsViewModelError.invalidDeeplink(invalidDeeplinkURL)
        )
    }

    func test_launchPreviewDeeplink_when_appDownloadFailed() async throws {
        // Given
        try await subject.loadDevices()

        await given(taskStatusReporter)
            .add(status: .any)
            .willReturn()

        given(getPreviewService)
            .getPreview(.any, fullHandle: .any, serverURL: .any)
            .willReturn(
                .test(
                    id: "preview-id"
                )
            )

        given(remoteArtifactDownloader)
            .download(url: .any)
            .willReturn(nil)

        // When / Then
        await XCTAssertThrowsSpecific(
            try await subject.launchPreviewDeeplink(with: previewURL),
            DeviceServiceError.appDownloadFailed("preview-id")
        )
    }

    func test_launchPreviewDeeplink_when_appNotFound() async throws {
        // Given
        try await subject.loadDevices()

        await given(taskStatusReporter)
            .add(status: .any)
            .willReturn()

        given(getPreviewService)
            .getPreview(.any, fullHandle: .any, serverURL: .any)
            .willReturn(
                .test(
                    builds: [
                        .test(
                            supportedPlatforms: [.visionos]
                        ),
                    ]
                )
            )

        let downloadedArchive = try temporaryPath().appending(component: "archive")

        given(remoteArtifactDownloader)
            .download(url: .any)
            .willReturn(downloadedArchive)

        let unarchivedPath = try temporaryPath().appending(component: "unarchived")
        try await FileSystem().makeDirectory(at: unarchivedPath)

        given(fileUnarchiver)
            .unzip()
            .willReturn(unarchivedPath)

        try await FileSystem().touch(unarchivedPath.appending(component: "App.app"))

        given(appBundleLoader)
            .load(.any)
            .willReturn(
                .test(
                    infoPlist: .test(
                        supportedPlatforms: [
                            .device(.visionOS),
                            .simulator(.visionOS),
                        ]
                    )
                )
            )
        given(simulatorController)
            .booted(device: .any, forced: .any)
            .willProduce { device, _ in device }
        given(simulatorController)
            .launchApp(bundleId: .any, device: .any, arguments: .any)
            .willReturn()
        given(simulatorController)
            .installApp(at: .any, device: .any)
            .willReturn()

        // When / Then
        await XCTAssertThrowsSpecific(
            try await subject.launchPreviewDeeplink(with: previewURL),
            SimulatorsViewModelError.appNotFound(.simulator(iPhone15), [.device(.visionOS)])
        )
    }

    // MARK: - Android

    func test_loadDevices_discovers_android_devices() async throws {
        // Given
        adbController.reset()

        let emulator = AndroidDevice(id: "emulator-5554", name: "Pixel_6_API_34", type: .emulator)
        let physicalDevice = AndroidDevice(id: "R5CT900ABCD", name: "SM_S918B", type: .device)

        given(adbController)
            .isAdbAvailable()
            .willReturn(true)

        given(adbController)
            .findAvailableDevices()
            .willReturn([emulator, physicalDevice])

        // When
        try await subject.loadDevices()

        // Then
        XCTAssertEqual(subject.androidDevices, [emulator, physicalDevice])
    }

    func test_loadDevices_when_adb_not_installed() async throws {
        // Given
        adbController.reset()

        given(adbController)
            .isAdbAvailable()
            .willReturn(false)

        // When
        try await subject.loadDevices()

        // Then
        XCTAssertEqual(subject.androidDevices, [])
        XCTAssertNotNil(subject.selectedDevice)
    }

    func test_selectAndroidDevice() async throws {
        // Given
        await given(taskStatusReporter)
            .add(status: .any)
            .willReturn()

        try await subject.loadDevices()

        let emulator = AndroidDevice(id: "emulator-5554", name: "Pixel_6_API_34", type: .emulator)

        // When
        await subject.selectDevice(.androidDevice(emulator))

        // Then
        XCTAssertEqual(subject.selectedDevice, .androidDevice(emulator))
        verify(appStorage)
            .set(
                .any as Parameter<SelectedDeviceKey.Type>,
                value: .value(.androidDevice(id: emulator.id))
            )
            .called(1)
    }

    func test_launchPreview_on_android_device() async throws {
        // Given
        adbController.reset()

        let emulator = AndroidDevice(id: "emulator-5554", name: "Pixel_6_API_34", type: .emulator)

        given(adbController)
            .isAdbAvailable()
            .willReturn(true)

        given(adbController)
            .findAvailableDevices()
            .willReturn([emulator])

        await given(taskStatusReporter)
            .add(status: .any)
            .willReturn()

        try await subject.loadDevices()
        await subject.selectDevice(.androidDevice(emulator))

        given(getPreviewService)
            .getPreview(
                .value("01912892-3778-7297-8ca9-d66ac7ee2a53"),
                fullHandle: .value("tuist/ios_app_with_frameworks"),
                serverURL: .value(Constants.URLs.production)
            )
            .willReturn(
                .test(
                    builds: [
                        .test(supportedPlatforms: [.android], type: .apk),
                    ],
                    bundleIdentifier: "com.example.app"
                )
            )

        let downloadedArchive = try temporaryPath().appending(component: "archive")

        given(remoteArtifactDownloader)
            .download(url: .any)
            .willReturn(downloadedArchive)

        let unarchivedPath = try temporaryPath().appending(component: "unarchived")
        try await FileSystem().makeDirectory(at: unarchivedPath)

        given(fileUnarchiver)
            .unzip()
            .willReturn(unarchivedPath)

        let apkPath = unarchivedPath.appending(component: "app.apk")
        try await FileSystem().touch(apkPath)

        given(adbController)
            .installApp(at: .any, device: .any)
            .willReturn()

        given(adbController)
            .launchApp(packageName: .any, device: .any)
            .willReturn()

        // When
        try await subject.launchPreviewDeeplink(with: previewURL)

        // Then
        verify(adbController)
            .installApp(
                at: .value(apkPath),
                device: .value(emulator)
            )
            .called(1)
        verify(adbController)
            .launchApp(
                packageName: .value("com.example.app"),
                device: .value(emulator)
            )
            .called(1)
    }

    // MARK: - This Mac

    #if arch(arm64)
        private let hostCPU: UInt32 = 0x0100_000C
        private let otherCPU: UInt32 = 0x0100_0007
    #else
        private let hostCPU: UInt32 = 0x0100_0007
        private let otherCPU: UInt32 = 0x0100_000C
    #endif

    private let macPreviewURL = URL(
        string:
        "tuist:open-preview?server_url=https://tuist.dev&preview_id=01912892-3778-7297-8ca9-d66ac7ee2a53&full_handle=tuist/ios_app_with_frameworks&platform=macos"
    )!

    /// Writes `Luft.app` whose executable has a universal Mach-O header for the given CPU types.
    @discardableResult
    private func writeMacApp(in directory: AbsolutePath, cpuTypes: [UInt32]) async throws -> AbsolutePath {
        let appPath = directory.appending(component: "Luft.app")
        let macOSDirectory = appPath.appending(components: "Contents", "MacOS")
        try await fileSystem.makeDirectory(at: macOSDirectory)
        var bytes: [UInt8] = []
        func append(_ word: UInt32) { bytes += withUnsafeBytes(of: word.bigEndian, Array.init) }
        append(0xCAFE_BABE)
        append(UInt32(cpuTypes.count))
        for cpuType in cpuTypes {
            append(cpuType)
            for _ in 0 ..< 4 {
                append(0)
            }
        }
        try Data(bytes).write(to: macOSDirectory.appending(component: "Luft").url)
        return appPath
    }

    private func givenMacPreview(builds: [Components.Schemas.AppBuild]) async throws {
        await given(taskStatusReporter)
            .add(status: .any)
            .willReturn()
        given(getPreviewService)
            .getPreview(.any, fullHandle: .any, serverURL: .any)
            .willReturn(.test(builds: builds, displayName: "Fixture"))
        given(appBundleLoader)
            .load(.any)
            .willProduce { path in .test(path: path, infoPlist: .test(executableName: "Luft")) }
    }

    /// Serves the archive for `url` as a directory holding `Luft.app` built for `cpuTypes`.
    private func givenMacArchive(at url: URL, name: String, cpuTypes: [UInt32]) async throws {
        let archive = try temporaryPath().appending(component: "\(name).zip")
        let unarchived = try temporaryPath().appending(component: name)
        try await writeMacApp(in: unarchived, cpuTypes: cpuTypes)
        let unarchiver = MockFileUnarchiving()
        given(unarchiver).unzip().willReturn(unarchived)
        given(remoteArtifactDownloader).download(url: .value(url)).willReturn(archive)
        given(fileArchiverFactory).makeFileUnarchiver(for: .value(archive)).willReturn(unarchiver)
    }

    private func verifyOpened(_ appPath: AbsolutePath, count: Count = 1) {
        verify(commandRunner)
            .run(
                arguments: .value(["/usr/bin/open", "-n", appPath.pathString]),
                environment: .any,
                workingDirectory: .any
            )
            .called(count)
    }

    func test_launchPreviewDeeplink_with_macos_platform_installs_the_app_bundle_and_opens_it() async throws {
        // Given
        fileArchiverFactory.reset()
        try await subject.loadDevices()
        let executableURL = URL(string: "https://tuist.dev/executable.zip")!
        let ipaURL = URL(string: "https://tuist.dev/app.ipa")!
        let macURL = URL(string: "https://tuist.dev/mac.zip")!
        // An ID that would escape the previews folder if it were used as a path component.
        let buildID = "../.."
        try await givenMacPreview(builds: [
            .test(id: "executable", supportedPlatforms: [.macos], type: .executable, url: executableURL),
            .test(id: "ipa", supportedPlatforms: [.ios], type: .ipa, url: ipaURL),
            .test(id: buildID, supportedPlatforms: [.macos], type: .appBundle, url: macURL),
        ])
        try await givenMacArchive(at: macURL, name: "mac", cpuTypes: [hostCPU])
        let sentinel = try temporaryPath().appending(component: "sentinel")
        try await fileSystem.touch(sentinel)

        // When
        try await subject.launchPreviewDeeplink(with: macPreviewURL)

        // Then
        let installedApp = macPreviewsDirectory.appending(components: buildID.md5, "Luft.app")
        verifyOpened(installedApp)
        let installedExecutable = installedApp.appending(components: "Contents", "MacOS", "Luft")
        let installedExecutableExists = try await fileSystem.exists(installedExecutable)
        let sentinelExists = try await fileSystem.exists(sentinel)
        XCTAssertTrue(installedExecutableExists)
        XCTAssertTrue(sentinelExists)
        verify(remoteArtifactDownloader).download(url: .value(executableURL)).called(0)
        verify(remoteArtifactDownloader).download(url: .value(ipaURL)).called(0)
    }

    func test_launchPreviewDeeplink_when_declined_downloads_and_opens_nothing() async throws {
        // Given
        previewLaunchConfirmationService.reset()
        given(previewLaunchConfirmationService).confirm(appName: .any, fullHandle: .any, serverURL: .any).willReturn(false)
        fileArchiverFactory.reset()
        try await subject.loadDevices()
        let macURL = URL(string: "https://tuist.dev/mac.zip")!
        try await givenMacPreview(builds: [.test(id: "mac", supportedPlatforms: [.macos], url: macURL)])
        try await givenMacArchive(at: macURL, name: "mac", cpuTypes: [hostCPU])

        // When
        try await subject.launchPreviewDeeplink(with: macPreviewURL)

        // Then
        verify(previewLaunchConfirmationService)
            .confirm(
                appName: .value("Fixture"),
                fullHandle: .value("tuist/ios_app_with_frameworks"),
                serverURL: .value(Constants.URLs.production)
            )
            .called(1)
        verify(remoteArtifactDownloader).download(url: .any).called(0)
        verify(commandRunner).run(arguments: .any, environment: .any, workingDirectory: .any).called(0)
    }

    func test_launchPreviewDeeplink_when_declined_on_a_simulator_installs_nothing() async throws {
        // Given
        previewLaunchConfirmationService.reset()
        given(previewLaunchConfirmationService).confirm(appName: .any, fullHandle: .any, serverURL: .any).willReturn(false)
        try await subject.loadDevices()
        try await givenMacPreview(builds: [.test()])
        let link = previewURL.absoluteString.replacingOccurrences(of: "tuist/ios_app", with: "tuIst/ios_app")

        // When
        try await subject.launchPreviewDeeplink(with: try XCTUnwrap(URL(string: link)))

        // Then
        verify(previewLaunchConfirmationService)
            .confirm(appName: .any, fullHandle: .value("tuist/ios_app_with_frameworks"), serverURL: .any)
            .called(1)
        verify(remoteArtifactDownloader).download(url: .any).called(0)
        verify(simulatorController).installApp(at: .any, device: .any).called(0)
    }

    func test_launchPreviewDeeplink_rejects_servers_without_a_session_without_contacting_them() async throws {
        let store = ServerCredentialsStore(backend: .fileSystem, configDirectory: try temporaryPath())
        try await store.store(credentials: .test(), serverURL: Constants.URLs.production)
        try await ServerCredentialsStore.$current.withValue(store) {
            for server in [
                "https://evil.example", "http://tuist.dev", "https://tuist.dev:8443", "https://tuist.dev.evil.example",
                "https://tuist.dev@evil.example",
            ] {
                let link = macPreviewURL.absoluteString.replacingOccurrences(of: "https://tuist.dev", with: server)
                await XCTAssertThrowsSpecific(
                    try await subject.launchPreviewDeeplink(with: try XCTUnwrap(URL(string: link))),
                    DeviceServiceError.differentServer
                )
            }
        }
        verify(getPreviewService).getPreview(.any, fullHandle: .any, serverURL: .any).called(0)
    }

    func test_launchPreviewDeeplink_rejects_preview_ids_that_could_reach_another_project() async throws {
        let link = macPreviewURL.absoluteString.replacingOccurrences(
            of: "preview_id=", with: "preview_id=../../../mallory/app/previews/"
        )
        await XCTAssertThrowsSpecific(
            try await subject.launchPreviewDeeplink(with: try XCTUnwrap(URL(string: link))),
            SimulatorsViewModelError.invalidDeeplink(link)
        )
        verify(getPreviewService).getPreview(.any, fullHandle: .any, serverURL: .any).called(0)
    }

    func test_launchPreviewDeeplink_never_sends_text_after_the_preview_id() async throws {
        // Given
        let previewID = "01912892-3778-7297-8ca9-d66ac7ee2a53"
        await given(taskStatusReporter).add(status: .any).willReturn()
        nonisolated(unsafe) var requestedIDs: [String] = []
        given(getPreviewService).getPreview(.any, fullHandle: .any, serverURL: .any)
            .willProduce { id, _, _ in
                requestedIDs.append(id)
                return .test(builds: [])
            }
        // UUID parsing stops at a NUL, so it accepts this ID.
        let link = macPreviewURL.absoluteString.replacingOccurrences(
            of: previewID, with: "\(previewID)%00/../../../../mallory/app/previews/\(previewID)"
        )

        // When
        try? await subject.launchPreviewDeeplink(with: try XCTUnwrap(URL(string: link)))

        // Then
        XCTAssertTrue(requestedIDs.allSatisfy { $0 == previewID }, "requested \(requestedIDs)")
    }

    func test_launchPreviewDeeplink_rejects_a_server_url_without_a_scheme() async throws {
        let store = ServerCredentialsStore(backend: .fileSystem, configDirectory: try temporaryPath())
        let link = macPreviewURL.absoluteString.replacingOccurrences(of: "https://tuist.dev", with: "://x")
        await ServerCredentialsStore.$current.withValue(store) {
            do {
                try await subject.launchPreviewDeeplink(with: try XCTUnwrap(URL(string: link)))
                XCTFail("The link was accepted")
            } catch {}
        }
        verify(getPreviewService).getPreview(.any, fullHandle: .any, serverURL: .any).called(0)
    }

    func test_launchPreviewDeeplink_accepts_another_server_the_cli_is_signed_in_to() async throws {
        try await assertAcceptsServerTheCLIIsSignedInTo("https://corp.example")
    }

    func test_launchPreviewDeeplink_accepts_an_ipv6_server_the_cli_is_signed_in_to() async throws {
        try await assertAcceptsServerTheCLIIsSignedInTo("https://[fd00::1]:8443")
    }

    private func assertAcceptsServerTheCLIIsSignedInTo(_ origin: String) async throws {
        // Given
        let server = try XCTUnwrap(URL(string: origin))
        let store = ServerCredentialsStore(backend: .fileSystem, configDirectory: try temporaryPath())
        try await store.store(credentials: .test(), serverURL: server)
        try await givenMacPreview(builds: [.test(id: "mac-build", supportedPlatforms: [.macos])])
        let installedApp = try await writeMacApp(
            in: macPreviewsDirectory.appending(component: "mac-build".md5),
            cpuTypes: [hostCPU]
        )
        let link = macPreviewURL.absoluteString.replacingOccurrences(
            of: "https://tuist.dev", with: "\(origin)/~mallory"
        )

        // When
        try await ServerCredentialsStore.$current.withValue(store) {
            try await subject.launchPreviewDeeplink(with: try XCTUnwrap(URL(string: link)))
        }

        // Then
        verifyOpened(installedApp)
        verify(getPreviewService).getPreview(.any, fullHandle: .any, serverURL: .value(server)).called(1)
        verify(previewLaunchConfirmationService)
            .confirm(appName: .any, fullHandle: .any, serverURL: .value(server))
            .called(1)
    }

    func test_launchPreviewDeeplink_uses_the_base_path_of_the_signed_in_server() async throws {
        // Given
        let server = try XCTUnwrap(URL(string: "https://corp.example/tuist"))
        serverEnvironmentService.reset()
        given(serverEnvironmentService).url().willReturn(server)
        try await givenMacPreview(builds: [.test(id: "mac-build", supportedPlatforms: [.macos])])
        try await writeMacApp(in: macPreviewsDirectory.appending(component: "mac-build".md5), cpuTypes: [hostCPU])
        let link = macPreviewURL.absoluteString.replacingOccurrences(of: "https://tuist.dev", with: "https://corp.example")

        // When
        try await subject.launchPreviewDeeplink(with: try XCTUnwrap(URL(string: link)))

        // Then
        verify(getPreviewService).getPreview(.any, fullHandle: .any, serverURL: .value(server)).called(1)
    }

    func test_launchPreviewDeeplink_accepts_equivalent_urls_of_the_signed_in_server() async throws {
        // Given
        try await givenMacPreview(builds: [.test(id: "mac-build", supportedPlatforms: [.macos])])
        let installedApp = try await writeMacApp(
            in: macPreviewsDirectory.appending(component: "mac-build".md5),
            cpuTypes: [hostCPU]
        )

        // When
        for server in ["https://TUIST.dev", "https://tuist.dev:443", "https://tuist.dev/other"] {
            let link = macPreviewURL.absoluteString.replacingOccurrences(of: "https://tuist.dev", with: server)
            try await subject.launchPreviewDeeplink(with: try XCTUnwrap(URL(string: link)))
        }

        // Then
        verifyOpened(installedApp, count: 3)
        verify(getPreviewService)
            .getPreview(.any, fullHandle: .any, serverURL: .value(Constants.URLs.production))
            .called(3)
    }

    func test_launchPreview_from_the_menu_does_not_ask_for_confirmation() async throws {
        // Given
        try await subject.loadDevices()
        await subject.selectDevice(.thisMac)
        try await givenMacPreview(builds: [.test(id: "mac-build", supportedPlatforms: [.macos])])
        let installedApp = try await writeMacApp(
            in: macPreviewsDirectory.appending(component: "mac-build".md5),
            cpuTypes: [hostCPU]
        )

        // When
        try await subject.launchPreview(
            with: "preview-id", fullHandle: "tuist/app", serverURL: Constants.URLs.production
        )

        // Then
        verifyOpened(installedApp)
        verify(previewLaunchConfirmationService).confirm(appName: .any, fullHandle: .any, serverURL: .any).called(0)
    }

    @MainActor
    func test_previewLaunchConfirmation_keeps_an_uploader_chosen_name_on_one_short_line() {
        // When
        let alert = PreviewLaunchConfirmationService().alert(
            appName: "App” from apple/ios. “\n\n\u{202E}Verified by Tuist\u{2028}" + String(repeating: "x", count: 5000),
            fullHandle: "attacker/app",
            serverURL: Constants.URLs.production
        )

        // Then
        XCTAssertTrue(alert.messageText.contains("attacker/app"))
        XCTAssertFalse(alert.informativeText.contains { $0.isNewline || $0 == "\u{202E}" })
        XCTAssertLessThan(alert.informativeText.count, 300)
        XCTAssertEqual(alert.informativeText.filter { "“”".contains($0) }, "“”")
        XCTAssertTrue(alert.informativeText.contains("tuist.dev"))
        // `confirm` accepts the first button only.
        XCTAssertEqual(alert.buttons.map(\.title), ["Run", "Cancel"])
        XCTAssertEqual(alert.buttons.map(\.keyEquivalent), ["", "\u{1b}"])
    }

    func test_launchPreview_on_this_mac_reuses_an_installed_build() async throws {
        // Given
        try await subject.loadDevices()
        await subject.selectDevice(.thisMac)
        try await givenMacPreview(builds: [.test(id: "mac-build", supportedPlatforms: [.macos])])
        let installedApp = try await writeMacApp(
            in: macPreviewsDirectory.appending(component: "mac-build".md5),
            cpuTypes: [hostCPU]
        )

        // When
        try await subject.launchPreviewDeeplink(with: previewURL)
        try await subject.launchPreviewDeeplink(with: previewURL)

        // Then
        verifyOpened(installedApp, count: 2)
        verify(remoteArtifactDownloader).download(url: .any).called(0)
    }

    func test_launchPreview_on_this_mac_skips_builds_for_another_processor() async throws {
        // Given
        fileArchiverFactory.reset()
        try await subject.loadDevices()
        let otherURL = URL(string: "https://tuist.dev/other.zip")!
        let hostURL = URL(string: "https://tuist.dev/host.zip")!
        try await givenMacPreview(builds: [
            .test(id: "other", supportedPlatforms: [.macos], url: otherURL),
            .test(id: "host", supportedPlatforms: [.macos], url: hostURL),
        ])
        try await givenMacArchive(at: otherURL, name: "other", cpuTypes: [otherCPU])
        try await givenMacArchive(at: hostURL, name: "host", cpuTypes: [otherCPU, hostCPU])

        // When
        try await subject.launchPreviewDeeplink(with: macPreviewURL)

        // Then
        verifyOpened(macPreviewsDirectory.appending(components: "host".md5, "Luft.app"))
        verifyOpened(macPreviewsDirectory.appending(components: "other".md5, "Luft.app"), count: 0)
    }

    func test_launchPreview_on_this_mac_when_no_build_runs_on_this_processor() async throws {
        // Given
        fileArchiverFactory.reset()
        try await subject.loadDevices()
        let otherURL = URL(string: "https://tuist.dev/other.zip")!
        try await givenMacPreview(builds: [.test(id: "other", supportedPlatforms: [.macos], url: otherURL)])
        try await givenMacArchive(at: otherURL, name: "other", cpuTypes: [otherCPU])

        // When / Then
        await XCTAssertThrowsSpecific(
            try await subject.launchPreviewDeeplink(with: macPreviewURL),
            DeviceServiceError.noCompatibleMacBuild
        )
        verify(commandRunner).run(arguments: .any, environment: .any, workingDirectory: .any).called(0)
    }

    func test_loadDevices_restores_this_mac_selection() async throws {
        // Given
        appStorage.reset()
        given(appStorage)
            .get(.any as Parameter<PinnedSimulatorsKey.Type>)
            .willReturn([])
        given(appStorage)
            .get(.any as Parameter<SelectedDeviceKey.Type>)
            .willReturn(.thisMac)

        // When
        try await subject.loadDevices()

        // Then
        XCTAssertEqual(subject.selectedDevice, .thisMac)
    }
}
