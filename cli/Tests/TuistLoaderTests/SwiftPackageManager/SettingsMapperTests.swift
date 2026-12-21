import Path
import ProjectDescription
import Testing
import TSCUtility
import TuistCore
import TuistSupport
import XcodeGraph
import XCTest

import TestCoverageAttribution
@testable import TuistLoader
@testable import TuistTesting

final class SettingsMapperTests: XCTestCase {
    // Test that the right combinations end up in the right fields
    // Test that platforms exclude correctly
    // test that platform conflicts combine correctly

    func test_set_defaults() throws {
        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: []
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertTrue(resolvedSettings.isEmpty)
    }

    func test_set_GCC_PREPROCESSOR_DEFINITIONS() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .c, name: .define, condition: nil, value: ["C_DEFINE=C_VALUE"]),
            .init(tool: .c, name: .define, condition: nil, value: ["C_DEFINE_2"]),
            .init(tool: .cxx, name: .define, condition: nil, value: ["CXX_DEFINE=CXX_VALUE"]),
            .init(tool: .cxx, name: .define, condition: nil, value: ["CXX_DEFINE_2"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertEqual(
            resolvedSettings["GCC_PREPROCESSOR_DEFINITIONS"],
            .array([
                "$(inherited)",

                "CXX_DEFINE=CXX_VALUE",
                "CXX_DEFINE_2=1",
                "C_DEFINE=C_VALUE",
                "C_DEFINE_2=1",
            ])
        )
    }

    func test_set_SWIFT_OBJC_INTEROP_MODE_when_cplusplus() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .swift, name: .interoperabilityMode, condition: nil, value: ["Cxx"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertEqual(
            resolvedSettings["SWIFT_OBJC_INTEROP_MODE"],
            .string("objcxx")
        )
    }

    func test_set_SWIFT_OBJC_INTEROP_MODE_when_c() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .swift, name: .interoperabilityMode, condition: nil, value: ["C"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertEqual(
            resolvedSettings["SWIFT_OBJC_INTEROP_MODE"],
            .string("objc")
        )
    }

    func test_set_SWIFT_DEFAULT_ACTOR_ISOLATION_when_main_actor() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .swift, name: .defaultIsolation, condition: nil, value: ["MainActor"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertEqual(
            resolvedSettings["SWIFT_DEFAULT_ACTOR_ISOLATION"],
            .string("MainActor")
        )
    }

    func test_set_HEADER_SEARCH_PATHS() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .c, name: .headerSearchPath, condition: nil, value: ["cPath"]),
            .init(tool: .cxx, name: .headerSearchPath, condition: nil, value: ["cxxPath"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertEqual(
            resolvedSettings["HEADER_SEARCH_PATHS"],

            .array(["$(inherited)", "$(SRCROOT)/path/cPath", "$(SRCROOT)/path/cxxPath"])
        )
    }

    func test_set_SWIFT_ACTIVE_COMPILATION_CONDITIONS() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .swift, name: .define, condition: nil, value: ["Define1"]),
            .init(tool: .swift, name: .define, condition: nil, value: ["Define2"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertEqual(
            resolvedSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"],
            .array(["$(inherited)", "Define1", "Define2"])
        )
    }

    func test_set_OTHER_CFLAGS() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .c, name: .unsafeFlags, condition: nil, value: ["ArbitraryFlag"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertEqual(
            resolvedSettings["OTHER_CFLAGS"],
            .array(["$(inherited)", "ArbitraryFlag"])
        )
    }

    func test_set_OTHER_CPLUSPLUSFLAGS() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .cxx, name: .unsafeFlags, condition: nil, value: ["ArbitraryFlag"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertEqual(
            resolvedSettings["OTHER_CPLUSPLUSFLAGS"],
            .array(["$(inherited)", "ArbitraryFlag"])
        )
    }

    func test_set_OTHER_LDFLAGS() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .linker, name: .unsafeFlags, condition: nil, value: ["ArbitraryFlag"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertEqual(
            resolvedSettings["OTHER_LDFLAGS"],
            .array([
                "$(inherited)",
                "ArbitraryFlag",
            ])
        )
    }

    func test_strict_memory_safety_no_arguments() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .swift, name: .strictMemorySafety, condition: nil, value: []),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertEqual(
            resolvedSettings["OTHER_SWIFT_FLAGS"],
            .array(["$(inherited)", "-strict-memory-safety"])
        )
    }

    func test_strict_memory_safety_warnings() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .swift, name: .strictMemorySafety, condition: nil, value: ["warnings"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertEqual(
            resolvedSettings["OTHER_SWIFT_FLAGS"],
            .array(["$(inherited)", "-strict-memory-safety"])
        )
    }

    func test_strict_memory_safety_errors() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .swift, name: .strictMemorySafety, condition: nil, value: ["errors"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertEqual(
            resolvedSettings["OTHER_SWIFT_FLAGS"],
            .array(["$(inherited)", "-strict-memory-safety", "-Werror=StrictMemorySafety"])
        )
    }

    func test_set_OTHER_CFLAGS_with_disableWarning() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .c, name: .disableWarning, condition: nil, value: ["unused-variable"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertEqual(
            resolvedSettings["OTHER_CFLAGS"],
            .array(["$(inherited)", "-Wno-unused-variable"])
        )
    }

    func test_set_OTHER_CPLUSPLUSFLAGS_with_disableWarning() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .cxx, name: .disableWarning, condition: nil, value: ["deprecated"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertEqual(
            resolvedSettings["OTHER_CPLUSPLUSFLAGS"],
            .array(["$(inherited)", "-Wno-deprecated"])
        )
    }

    func test_set_OTHER_SWIFT_FLAGS_with_disableWarning() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .swift, name: .disableWarning, condition: nil, value: ["unused-parameter"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertEqual(
            resolvedSettings["OTHER_SWIFT_FLAGS"],
            .array(["$(inherited)", "-Wno-unused-parameter"])
        )
    }

    func test_set_warning_control_settings() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .swift, name: .treatAllWarnings, condition: nil, value: ["error"]),
            .init(tool: .swift, name: .treatAllWarnings, condition: nil, value: ["warning"]),
            .init(tool: .swift, name: .treatWarning, condition: nil, value: ["DeprecatedDeclaration", "warning"]),
            .init(tool: .swift, name: .treatWarning, condition: nil, value: ["StrictConcurrency", "error"]),
            .init(tool: .c, name: .treatAllWarnings, condition: nil, value: ["warning"]),
            .init(tool: .c, name: .treatAllWarnings, condition: nil, value: ["error"]),
            .init(tool: .c, name: .treatWarning, condition: nil, value: ["unused-variable", "error"]),
            .init(tool: .c, name: .treatWarning, condition: nil, value: ["deprecated-declarations", "warning"]),
            .init(tool: .c, name: .enableWarning, condition: nil, value: ["all"]),
            .init(tool: .cxx, name: .treatAllWarnings, condition: nil, value: ["error"]),
            .init(tool: .cxx, name: .treatAllWarnings, condition: nil, value: ["warning"]),
            .init(tool: .cxx, name: .treatWarning, condition: nil, value: ["unused", "warning"]),
            .init(tool: .cxx, name: .treatWarning, condition: nil, value: ["deprecated-declarations", "error"]),
            .init(tool: .cxx, name: .enableWarning, condition: nil, value: ["extra"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        XCTAssertEqual(
            resolvedSettings["OTHER_SWIFT_FLAGS"],
            .array([
                "$(inherited)", "-warnings-as-errors", "-no-warnings-as-errors",
                "-Wwarning", "DeprecatedDeclaration", "-Werror", "StrictConcurrency",
            ])
        )
        XCTAssertEqual(
            resolvedSettings["OTHER_CFLAGS"],
            .array([
                "$(inherited)", "-Wno-error", "-Werror",
                "-Werror=unused-variable", "-Wno-error=deprecated-declarations", "-Wall",
            ])
        )
        XCTAssertEqual(
            resolvedSettings["OTHER_CPLUSPLUSFLAGS"],
            .array([
                "$(inherited)", "-Werror", "-Wno-error",
                "-Wno-error=unused", "-Werror=deprecated-declarations", "-Wextra",
            ])
        )
    }
}

@Suite(.coverageAttribution)
struct SettingsMapperConditionalTests {
    @Test
    func mapSettingsDoesNotRepeatInjectedHeaderSearchPathsInPlatformCondition() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .c, name: .headerSearchPath, condition: nil, value: ["include"]),
            .init(
                tool: .c,
                name: .headerSearchPath,
                condition: PackageInfo.PackageConditionDescription(platformNames: ["macos"], config: nil),
                value: ["macos-include"]
            ),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: ["$(SRCROOT)/Sources/Target/PublicHeaders"],
            mainRelativePath: try RelativePath(validating: "Sources/Target"),
            settings: settings
        )

        let resolvedSettings = try mapper.mapSettings()

        #expect(
            resolvedSettings["HEADER_SEARCH_PATHS"] ==
                .array([
                    "$(inherited)",
                    "$(SRCROOT)/Sources/Target/PublicHeaders",
                    "$(SRCROOT)/Sources/Target/include",
                ])
        )
        #expect(
            resolvedSettings["HEADER_SEARCH_PATHS[sdk=macosx*]"] ==
                .array(["$(inherited)", "$(SRCROOT)/Sources/Target/macos-include"])
        )
    }

    @Test
    func mapSettingsDoesNotRepeatUnconditionalSwiftFlagsInPlatformCondition() throws {
        let availabilityMacro = "AvailabilityMacro=Repro_v1:iOS 13.0, macOS 13.0"
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .swift, name: .enableExperimentalFeature, condition: nil, value: [availabilityMacro]),
            .init(
                tool: .swift,
                name: .unsafeFlags,
                condition: PackageInfo.PackageConditionDescription(platformNames: ["macos"], config: nil),
                value: ["-index-ignore-system-modules"]
            ),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.mapSettings()

        #expect(
            resolvedSettings["OTHER_SWIFT_FLAGS"] ==
                .array(["$(inherited)", "-enable-experimental-feature \"\(availabilityMacro)\""])
        )
        #expect(
            resolvedSettings["OTHER_SWIFT_FLAGS[sdk=macosx*]"] ==
                .array(["$(inherited)", "-index-ignore-system-modules"])
        )
    }

    @Test
    func settingsSeparateUnconditionalAndPlatformConditions() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .swift, name: .define, condition: nil, value: ["Define1"]),
            .init(
                tool: .swift,
                name: .define,
                condition: PackageInfo.PackageConditionDescription(platformNames: ["ios", "tvos"], config: nil),
                value: ["Define2"]
            ),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let allPlatformSettings = try mapper.settingsDictionary()
        #expect(
            allPlatformSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] ==
                .array(["$(inherited)", "Define1"])
        )

        let iosPlatformSettings = try mapper.settingsDictionary(for: .iOS)
        #expect(
            iosPlatformSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] ==
                .array(["$(inherited)", "Define2"])
        )

        let combinedSettings = try mapper.mapSettings()
        #expect(
            combinedSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphoneos*]"] ==
                .array(["$(inherited)", "Define2"])
        )
        #expect(
            combinedSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphonesimulator*]"] ==
                .array(["$(inherited)", "Define2"])
        )
        #expect(
            combinedSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=appletvos*]"] ==
                .array(["$(inherited)", "Define2"])
        )
        #expect(
            combinedSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=appletvsimulator*]"] ==
                .array(["$(inherited)", "Define2"])
        )
        #expect(
            combinedSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] ==
                .array(["$(inherited)", "Define1"])
        )
    }

    @Test
    func settingsMapMacCatalystConditionToAppleMobilePlatforms() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .swift, name: .define, condition: nil, value: ["Define1"]),
            .init(
                tool: .swift,
                name: .define,
                condition: PackageInfo.PackageConditionDescription(platformNames: ["maccatalyst"], config: nil),
                value: ["Define2"]
            ),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let allPlatformSettings = try mapper.settingsDictionary()
        #expect(
            allPlatformSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] ==
                .array(["$(inherited)", "Define1"])
        )

        let iosPlatformSettings = try mapper.settingsDictionary(for: .iOS)
        #expect(
            iosPlatformSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] ==
                .array(["$(inherited)", "Define2"])
        )

        let combinedSettings = try mapper.mapSettings()
        #expect(
            combinedSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphoneos*]"] ==
                .array(["$(inherited)", "Define2"])
        )
        #expect(
            combinedSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphonesimulator*]"] ==
                .array(["$(inherited)", "Define2"])
        )
        #expect(
            combinedSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] ==
                .array(["$(inherited)", "Define1"])
        )
    }

    @Test
    func mapSettingsAppliesSettingsOfEnabledTraits() throws {
        let enabledTrait = PackageInfo.PackageConditionDescription(platformNames: [], config: nil, traits: ["Enabled"])
        let disabledTrait = PackageInfo.PackageConditionDescription(platformNames: [], config: nil, traits: ["Disabled"])
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .c, name: .define, condition: nil, value: ["UNCONDITIONAL"]),
            .init(tool: .c, name: .define, condition: enabledTrait, value: ["ENABLED_C"]),
            .init(tool: .c, name: .define, condition: disabledTrait, value: ["DISABLED_C"]),
            .init(
                tool: .c,
                name: .define,
                condition: PackageInfo.PackageConditionDescription(platformNames: [], config: nil, traits: []),
                value: ["EMPTY_TRAITS"]
            ),
            .init(tool: .cxx, name: .unsafeFlags, condition: enabledTrait, value: ["-fenabled-cxx"]),
            .init(tool: .cxx, name: .unsafeFlags, condition: disabledTrait, value: ["-fdisabled-cxx"]),
            .init(tool: .swift, name: .define, condition: enabledTrait, value: ["ENABLED_SWIFT"]),
            .init(tool: .swift, name: .define, condition: disabledTrait, value: ["DISABLED_SWIFT"]),
            .init(tool: .linker, name: .unsafeFlags, condition: enabledTrait, value: ["-lenabled"]),
            .init(tool: .linker, name: .unsafeFlags, condition: disabledTrait, value: ["-ldisabled"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings,
            enabledTraits: ["Enabled"]
        )

        let resolvedSettings = try mapper.mapSettings()

        #expect(
            resolvedSettings["GCC_PREPROCESSOR_DEFINITIONS"] ==
                .array(["$(inherited)", "ENABLED_C=1", "UNCONDITIONAL=1"])
        )
        #expect(resolvedSettings["OTHER_CPLUSPLUSFLAGS"] == .array(["$(inherited)", "-fenabled-cxx"]))
        #expect(resolvedSettings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] == .array(["$(inherited)", "ENABLED_SWIFT"]))
        #expect(resolvedSettings["OTHER_LDFLAGS"] == .array(["$(inherited)", "-lenabled"]))
        #expect(resolvedSettings.keys.allSatisfy { !$0.contains("[sdk=") })
    }

    @Test
    func mapSettingsAppliesSettingsWhenAnyOfTheirTraitsIsEnabled() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(
                tool: .c,
                name: .define,
                condition: PackageInfo.PackageConditionDescription(
                    platformNames: [],
                    config: nil,
                    traits: ["Disabled", "Enabled"]
                ),
                value: ["ANY_ENABLED"]
            ),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings,
            enabledTraits: ["Enabled"]
        )

        let resolvedSettings = try mapper.mapSettings()

        #expect(resolvedSettings["GCC_PREPROCESSOR_DEFINITIONS"] == .array(["$(inherited)", "ANY_ENABLED=1"]))
    }

    @Test
    func mapSettingsDropsTraitConditionedSettingsWhenNoTraitsAreEnabled() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .c, name: .define, condition: nil, value: ["UNCONDITIONAL"]),
            .init(
                tool: .c,
                name: .define,
                condition: PackageInfo.PackageConditionDescription(platformNames: [], config: nil, traits: ["Enabled"]),
                value: ["ENABLED_C"]
            ),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.mapSettings()

        #expect(resolvedSettings["GCC_PREPROCESSOR_DEFINITIONS"] == .array(["$(inherited)", "UNCONDITIONAL=1"]))
    }

    @Test
    func mapSettingsAppliesTraitAndPlatformConditionedSettingsToThatPlatform() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(
                tool: .c,
                name: .define,
                condition: PackageInfo.PackageConditionDescription(
                    platformNames: ["macos"],
                    config: nil,
                    traits: ["Enabled"]
                ),
                value: ["MACOS_ENABLED"]
            ),
            .init(
                tool: .c,
                name: .define,
                condition: PackageInfo.PackageConditionDescription(
                    platformNames: ["macos"],
                    config: nil,
                    traits: ["Disabled"]
                ),
                value: ["MACOS_DISABLED"]
            ),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings,
            enabledTraits: ["Enabled"]
        )

        let resolvedSettings = try mapper.mapSettings()

        #expect(resolvedSettings["GCC_PREPROCESSOR_DEFINITIONS"] == nil)
        #expect(
            resolvedSettings["GCC_PREPROCESSOR_DEFINITIONS[sdk=macosx*]"] ==
                .array(["$(inherited)", "MACOS_ENABLED=1"])
        )
        #expect(resolvedSettings["GCC_PREPROCESSOR_DEFINITIONS[sdk=iphoneos*]"] == nil)
    }

    @Test
    func settingsForBuildConfigurationAppliesTraitAndConfigurationConditionedSettings() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(
                tool: .swift,
                name: .define,
                condition: PackageInfo.PackageConditionDescription(platformNames: [], config: "debug", traits: ["Enabled"]),
                value: ["DEBUG_ENABLED"]
            ),
            .init(
                tool: .swift,
                name: .define,
                condition: PackageInfo.PackageConditionDescription(platformNames: [], config: "debug", traits: ["Disabled"]),
                value: ["DEBUG_DISABLED"]
            ),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings,
            enabledTraits: ["Enabled"]
        )

        #expect(try mapper.mapSettings()["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] == nil)
        #expect(
            try mapper.settingsForBuildConfiguration("Debug")["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] ==
                .array(["$(inherited)", "DEBUG_ENABLED"])
        )
        #expect(try mapper.settingsForBuildConfiguration("Release")["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] == nil)
    }
}

// OTHER_LDFLAGS

extension XcodeGraph.SettingsDictionary {
    func stringValueFor(_ key: String) throws -> String {
        try XCTUnwrap(self[key]?.stringValue)
    }

    func arrayValueFor(_ key: String) throws -> [String] {
        try XCTUnwrap(self[key]?.arrayValue)
    }
}

extension XcodeGraph.SettingValue {
    var stringValue: String? {
        if case let .string(string) = self {
            return string
        } else {
            return nil
        }
    }

    var arrayValue: [String]? {
        if case let .array(array) = self {
            return array
        } else {
            return nil
        }
    }
}

extension PackageInfo.Platform {
    static var ios = PackageInfo.Platform(platformName: "ios", version: "12.0", options: [])
    static var macos = PackageInfo.Platform(platformName: "macos", version: "10.13", options: [])
    static var watchos = PackageInfo.Platform(platformName: "watchos", version: "4.0", options: [])
    static var tvos = PackageInfo.Platform(platformName: "tvos", version: "12.0", options: [])
    static var visionos = PackageInfo.Platform(platformName: "visionos", version: "1.0", options: [])
}

@Suite(.coverageAttribution)
struct SettingsMapperSwiftLanguageModeTests {
    @Test func set_OTHER_SWIFT_FLAGS_without_swift_version_flag() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .swift, name: .unsafeFlags, condition: nil, value: ["ArbitraryFlag"]),
            .init(tool: .swift, name: .enableUpcomingFeature, condition: nil, value: ["NewFeature"]),
            .init(tool: .swift, name: .enableExperimentalFeature, condition: nil, value: ["Experimental"]),
            .init(tool: .swift, name: .swiftLanguageMode, condition: nil, value: ["5"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        #expect(
            resolvedSettings["OTHER_SWIFT_FLAGS"] == .array([
                "$(inherited)",
                "ArbitraryFlag",
                "-enable-upcoming-feature \"NewFeature\"",
                "-enable-experimental-feature \"Experimental\"",
            ])
        )
    }

    @Test func swiftLanguageMode_sets_only_SWIFT_VERSION() throws {
        let settings: [PackageInfo.Target.TargetBuildSettingDescription.Setting] = [
            .init(tool: .swift, name: .swiftLanguageMode, condition: nil, value: ["6"]),
        ]

        let mapper = SettingsMapper(
            headerSearchPaths: [],
            mainRelativePath: try RelativePath(validating: "path"),
            settings: settings
        )

        let resolvedSettings = try mapper.settingsDictionary()

        #expect(resolvedSettings["SWIFT_VERSION"] == .string("6"))
        // Xcode 27 warns if -swift-version is passed alongside SWIFT_VERSION,
        // so swiftLanguageMode must not inject the flag into OTHER_SWIFT_FLAGS.
        #expect(resolvedSettings["OTHER_SWIFT_FLAGS"] == nil)
    }
}
