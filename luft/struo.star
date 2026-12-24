# Luft workspace. Cargo owns the GPUI graph; native frontends share
# the Rust core without pulling GPUI or a second HTTP stack into native builds.
load("desktop.star", "desktop")
load("modules/browser.star", "tuist_browser")
load("modules/nsh.star", "luft_nsh_apple")
load("modules/runner.star", "luft_runner_apple")
load("modules/web.star", "luft_vite", "luft_wasm_bindgen")
load("modules/widget.star", "luft_widget_extension")

workspace(exclude = ["Cargo.toml"])

infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "tuist",
    project = "luft",
)

use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)

# Luft shares its repository with other products: only changes under luft/
# count for its coverage and test selection.
coverage(paths = ["**"])

# Generated Cargo metadata is isolated from desktop feature unification.
# prepare-native.py derives manifests/versions from the checked-in Cargo files.
def native_dependencies():
    cargo_dependencies(
        name = "Host",
        manifest = "Cargo.toml",
        lockfile = "Cargo.lock",
        resolver_inputs = ["Cargo.toml", "Cargo.lock", "crates/*/Cargo.toml"],
    )

    cargo_dependencies(
        name = "IOS",
        manifest = "Cargo.toml",
        lockfile = "Cargo.lock",
        target = "aarch64-apple-ios-sim",
        resolver_inputs = ["Cargo.toml", "Cargo.lock", "crates/*/Cargo.toml"],
    )

    cargo_dependencies(
        name = "IOSDevice",
        manifest = "Cargo.toml",
        lockfile = "Cargo.lock",
        target = "aarch64-apple-ios",
        resolver_inputs = ["Cargo.toml", "Cargo.lock", "crates/*/Cargo.toml"],
    )

    cargo_dependencies(
        name = "Android",
        manifest = "Cargo.toml",
        lockfile = "Cargo.lock",
        target = "aarch64-linux-android",
        # Build scripts get a fresh PATH: name the NDK clang so cc-rs finds it (and llvm-ar beside it)
        # for C dependencies such as bundled SQLite. The NDK's toolchain bin must be on PATH.
        build_script_tools = [
            "cmake",
            "nasm",
            "perl",
            "pkg-config",
            "protoc",
            "python3",
            "aarch64-linux-android21-clang",
        ],
        resolver_inputs = ["Cargo.toml", "Cargo.lock", "crates/*/Cargo.toml"],
    )

    cargo_dependencies(
        name = "Web",
        manifest = "Cargo.toml",
        lockfile = "Cargo.lock",
        target = "wasm32-unknown-unknown",
        resolver_inputs = ["Cargo.toml", "Cargo.lock", "crates/*/Cargo.toml"],
    )

directory("native-dependencies", native_dependencies)

desktop()

rust_library(
    name = "LuftCoreIOS",
    srcs = ["crates/core/src/**/*.rs"],
    deps = ["native-dependencies/IOS", "./LuftOAuthIOS", "./LuftJWTIOS"],
    crate_name = "tuist_app_core",
    cargo_package = "tuist-app-core",
    crate_root = "crates/core/src/lib.rs",
    edition = "2024",
    target = "aarch64-apple-ios-sim",
    crate_type = "staticlib",
)

rust_library(
    name = "LuftCoreIOSDevice",
    srcs = ["crates/core/src/**/*.rs"],
    deps = ["native-dependencies/IOSDevice", "./LuftOAuthIOSDevice", "./LuftJWTIOSDevice"],
    crate_name = "tuist_app_core",
    cargo_package = "tuist-app-core",
    crate_root = "crates/core/src/lib.rs",
    edition = "2024",
    target = "aarch64-apple-ios",
    crate_type = "staticlib",
)

rust_library(
    name = "LuftCoreMacOS",
    srcs = ["crates/core/src/**/*.rs"],
    deps = ["native-dependencies/Host", "./LuftOAuthMacOS", "./LuftJWTMacOS"],
    crate_name = "tuist_app_core",
    cargo_package = "tuist-app-core",
    crate_root = "crates/core/src/lib.rs",
    edition = "2024",
    target = "aarch64-apple-darwin",
    crate_type = "staticlib",
)

rust_library(
    name = "LuftCoreAndroid",
    srcs = ["crates/core/src/**/*.rs"],
    deps = ["native-dependencies/Android", "./LuftOAuthAndroid", "./LuftJWTAndroid"],
    crate_name = "tuist_app_core",
    cargo_package = "tuist-app-core",
    crate_root = "crates/core/src/lib.rs",
    edition = "2024",
    target = "aarch64-linux-android",
    crate_type = "cdylib",
    android_abi = "arm64-v8a",
    android_api = 26,
)

rust_test(
    name = "LuftCoreTests",
    srcs = ["crates/core/src/**/*.rs"],
    deps = ["native-dependencies/Host", "./LuftOAuth", "./LuftJWT"],
    crate_name = "tuist_app_core_tests",
    cargo_package = "tuist-app-core",
    crate_root = "crates/core/src/lib.rs",
    edition = "2024",
)

apple_system_module(
    name = "LuftCoreFFI",
    modulemap = "crates/core/include/module.modulemap",
    headers = ["crates/core/include/tuist_app.h"],
    header_dirs = ["crates/core/include"],
)

apple_application(
    name = "LuftIOS",
    srcs = ["apple/Sources/**/*.swift", "ios/LiveActivity/LuftActivityAttributes.swift"],
    deps = ["./LuftCoreIOS", "./LuftCoreFFI", "./LuftNSHSimulator", "./LuftLiveActivitySimulator"],
    platform = "ios",
    bundle_id = "dev.tuist.code",
    product_name = "Luft",
    minimum_os = "17.0",
    sdk_variant = "simulator",
    families = ["iphone", "ipad"],
    info_plist = "ios/Info.plist",
    info_plist_substitutions = {
        "SUPPORTED_PLATFORM": "iPhoneSimulator",
        "PLATFORM_NAME": "iphonesimulator",
        "LUFT_PUSH_ENVIRONMENT": "sandbox",
    },
    entitlements = "ios/Simulator.entitlements",
    asset_catalogs = ["apple/Resources/Assets.xcassets"],
    resources = [
        "apple/Resources/en.lproj/Localizable.strings",
        "ios/Resources/*.png",
        "cards/bundle.js",
        "cards/decision-bundle.js",
        "workspaces/customer-management/session/session-bundle.js",
    ],
    postbuild_actions = [
        "{\"id\":\"embed-live-activity\",\"argv\":[\"/bin/bash\",\"modules/embed-widget.sh\",\".struo/out/LuftIOS/LuftLiveActivity.appex\",\".struo/out/LuftIOS/Luft.app/PlugIns/LuftLiveActivity.appex\"],\"inputs\":[\"modules/embed-widget.sh\",\".struo/out/LuftIOS/LuftLiveActivity.appex\"],\"outputs\":[\".struo/out/LuftIOS/Luft.app/PlugIns/LuftLiveActivity.appex\"],\"cacheable\":true}",
        "{\"id\":\"app-intents-metadata\",\"argv\":[\"/bin/bash\",\"modules/appintents.sh\",\"iphonesimulator\",\"apple/Sources/AppShortcuts.swift\",\".struo/out/LuftIOS/Luft.app\"],\"inputs\":[\"modules/appintents.sh\",\"apple/Sources/AppShortcuts.swift\"],\"outputs\":[\".struo/out/LuftIOS/Luft.app/Metadata.appintents\"],\"cacheable\":false}",
    ],
)

apple_application(
    name = "LuftIOSDevice",
    srcs = ["apple/Sources/**/*.swift", "ios/LiveActivity/LuftActivityAttributes.swift"],
    deps = ["./LuftCoreIOSDevice", "./LuftCoreFFI", "./LuftNSHDevice", "./LuftLiveActivityDevice"],
    platform = "ios",
    bundle_id = "dev.tuist.code",
    product_name = "Luft",
    minimum_os = "17.0",
    sdk_variant = "device",
    families = ["iphone", "ipad"],
    info_plist = "ios/Info.plist",
    info_plist_substitutions = {
        "SUPPORTED_PLATFORM": "iPhoneOS",
        "PLATFORM_NAME": "iphoneos",
        "LUFT_PUSH_ENVIRONMENT": "",
    },
    asset_catalogs = ["apple/Resources/Assets.xcassets"],
    resources = ["apple/Resources/en.lproj/Localizable.strings", "ios/Resources/*.png"],
    postbuild_actions = [
        "{\"id\":\"embed-live-activity\",\"argv\":[\"/bin/bash\",\"modules/embed-widget.sh\",\".struo/out/LuftIOSDevice/LuftLiveActivity.appex\",\".struo/out/LuftIOSDevice/Luft.app/PlugIns/LuftLiveActivity.appex\"],\"inputs\":[\"modules/embed-widget.sh\",\".struo/out/LuftIOSDevice/LuftLiveActivity.appex\"],\"outputs\":[\".struo/out/LuftIOSDevice/Luft.app/PlugIns/LuftLiveActivity.appex\"],\"cacheable\":true}",
        "{\"id\":\"app-intents-metadata\",\"argv\":[\"/bin/bash\",\"modules/appintents.sh\",\"iphoneos\",\"apple/Sources/AppShortcuts.swift\",\".struo/out/LuftIOSDevice/Luft.app\"],\"inputs\":[\"modules/appintents.sh\",\"apple/Sources/AppShortcuts.swift\"],\"outputs\":[\".struo/out/LuftIOSDevice/Luft.app/Metadata.appintents\"],\"cacheable\":false}",
    ],
)

apple_application(
    name = "LuftMacOS",
    srcs = ["apple/Sources/**/*.swift"],
    deps = ["./LuftCoreMacOS", "./LuftCoreFFI", "./LuftRunnerApple"],
    # Copies the runner daemon beside the app's executable before signing.
    prepackage_actions = [
        "{\"id\": \"embed-runner\", \"display_name\": \"Embed the runner daemon\", \"cacheable\": true, \"inputs\": [\".struo/out/LuftRunnerApple/luft-runner\"], \"outputs\": [\".struo/out/LuftMacOS/Luft.app/Contents/MacOS/luft-runner\"], \"script\": \"install -m 755 .struo/out/LuftRunnerApple/luft-runner \\\".struo/out/LuftMacOS/Luft.app/Contents/MacOS/luft-runner\\\"\"}",
    ],
    platform = "macos",
    bundle_id = "dev.tuist.code",
    product_name = "Luft",
    module_name = "Luft",
    minimum_os = "14.0",
    info_plist = "macos/Info.plist",
    asset_catalogs = ["apple/Resources/Assets.xcassets"],
    resources = ["apple/Resources/en.lproj/Localizable.strings", "macos/Resources/AppIcon.icns"],
)

# The threads Live Activity's WidgetKit extension (modules/widget.star), which
# each iOS host embeds before Struo signs it. It only draws the document the
# server pushes; see ios/LiveActivity/AGENTS.md.
luft_widget_extension(
    name = "LuftLiveActivitySimulator",
    srcs = ["ios/LiveActivity/*.swift", "apple/Sources/LuftStroke.swift"],
    sdk_variant = "simulator",
    bundle_id = "dev.tuist.code.live-activity",
    info_plist = "ios/LiveActivity/Info.plist",
)

luft_widget_extension(
    name = "LuftLiveActivityDevice",
    srcs = ["ios/LiveActivity/*.swift", "apple/Sources/LuftStroke.swift"],
    sdk_variant = "device",
    bundle_id = "dev.tuist.code.live-activity",
    info_plist = "ios/LiveActivity/Info.plist",
)

# NSH's iOS runtime, which shows the cards models write in conversations
# (modules/nsh.star). macOS has no NSH slice yet; it shows the cards' text.
luft_nsh_apple(
    name = "LuftNSHSimulator",
    sdk = "simulator",
)

luft_nsh_apple(
    name = "LuftNSHDevice",
    sdk = "device",
)

android_binary(
    name = "LuftAndroid",
    srcs = ["android/src/**/*.kt"],
    deps = ["./LuftCoreAndroid", "./LuftBrowser"],
    application_id = "dev.tuist.guild",
    manifest = "android/AndroidManifest.xml",
    resource_files = ["android/res/**"],
    resource_dirs = ["android/res"],
    compile_sdk = 36,
    target_sdk_version = 35,
    min_sdk_version = 26,
    build_tools_version = "35.0.0",
    version_code = 1,
    version_name = "0.1.0",
    launch_activity = ".MainActivity",
    signing = "debug",
)

# Android WebSocket framing and bridge executor ownership use only the JDK.
kotlin_jvm_test(
    name = "LuftAndroidWebSocketTests",
    srcs = [
        "android/src/dev/tuist/guild/WebSocket.kt",
        "android/src/dev/tuist/guild/AppCoreExecutors.kt",
        "android/test/**/*.kt",
    ],
    # Needs a Kotlin toolchain and covers nothing Windows ships.
    target_compatible_with = select({"windows": ["incompatible"], "default": []}),
    labels = ["unit"],
)

rust_library(
    name = "LuftOAuth",
    srcs = ["crates/oauth/src/**/*.rs"],
    deps = ["native-dependencies/Host"],
    crate_name = "tuist_oauth",
    crate_root = "crates/oauth/src/lib.rs",
    cargo_package = "tuist-oauth",
    edition = "2024",
)

rust_library(
    name = "LuftJWT",
    srcs = ["crates/jwt/src/**/*.rs"],
    deps = ["native-dependencies/Host"],
    crate_name = "tuist_jwt",
    crate_root = "crates/jwt/src/lib.rs",
    cargo_package = "tuist-jwt",
    edition = "2024",
)

rust_library(
    name = "LuftOAuthIOS",
    srcs = ["crates/oauth/src/**/*.rs"],
    deps = ["native-dependencies/IOS"],
    crate_name = "tuist_oauth",
    crate_root = "crates/oauth/src/lib.rs",
    cargo_package = "tuist-oauth",
    edition = "2024",
    target = "aarch64-apple-ios-sim",
)

rust_library(
    name = "LuftJWTIOS",
    srcs = ["crates/jwt/src/**/*.rs"],
    deps = ["native-dependencies/IOS"],
    crate_name = "tuist_jwt",
    crate_root = "crates/jwt/src/lib.rs",
    cargo_package = "tuist-jwt",
    edition = "2024",
    target = "aarch64-apple-ios-sim",
)

rust_library(
    name = "LuftOAuthIOSDevice",
    srcs = ["crates/oauth/src/**/*.rs"],
    deps = ["native-dependencies/IOSDevice"],
    crate_name = "tuist_oauth",
    crate_root = "crates/oauth/src/lib.rs",
    cargo_package = "tuist-oauth",
    edition = "2024",
    target = "aarch64-apple-ios",
)

rust_library(
    name = "LuftJWTIOSDevice",
    srcs = ["crates/jwt/src/**/*.rs"],
    deps = ["native-dependencies/IOSDevice"],
    crate_name = "tuist_jwt",
    crate_root = "crates/jwt/src/lib.rs",
    cargo_package = "tuist-jwt",
    edition = "2024",
    target = "aarch64-apple-ios",
)

rust_library(
    name = "LuftOAuthMacOS",
    srcs = ["crates/oauth/src/**/*.rs"],
    deps = ["native-dependencies/Host"],
    crate_name = "tuist_oauth",
    crate_root = "crates/oauth/src/lib.rs",
    cargo_package = "tuist-oauth",
    edition = "2024",
    target = "aarch64-apple-darwin",
)

rust_library(
    name = "LuftJWTMacOS",
    srcs = ["crates/jwt/src/**/*.rs"],
    deps = ["native-dependencies/Host"],
    crate_name = "tuist_jwt",
    crate_root = "crates/jwt/src/lib.rs",
    cargo_package = "tuist-jwt",
    edition = "2024",
    target = "aarch64-apple-darwin",
)

rust_library(
    name = "LuftOAuthAndroid",
    srcs = ["crates/oauth/src/**/*.rs"],
    deps = ["native-dependencies/Android"],
    crate_name = "tuist_oauth",
    crate_root = "crates/oauth/src/lib.rs",
    cargo_package = "tuist-oauth",
    edition = "2024",
    target = "aarch64-linux-android",
)

rust_library(
    name = "LuftJWTAndroid",
    srcs = ["crates/jwt/src/**/*.rs"],
    deps = ["native-dependencies/Android"],
    crate_name = "tuist_jwt",
    crate_root = "crates/jwt/src/lib.rs",
    cargo_package = "tuist-jwt",
    edition = "2024",
    target = "aarch64-linux-android",
)

tuist_browser(
    name = "LuftBrowser",
    srcs = [
        "android/dependencies.py",
        "android/dependencies.lock.json",
        "android/AndroidManifest.xml",
        "android/res/**/*",
    ],
)

# The runner daemon (crates/runner): a library, the binary every desktop app
# bundles, and its tests. The macOS app embeds the binary as
# Contents/MacOS/luft-runner, which installs itself as a launchd agent.
rust_library(
    name = "LuftRunnerLibMacOS",
    srcs = ["crates/runner/src/**/*.rs"],
    deps = ["native-dependencies/Host"],
    crate_name = "luft_runner",
    crate_root = "crates/runner/src/lib.rs",
    cargo_package = "luft-runner",
    edition = "2024",
    target = "aarch64-apple-darwin",
)

rust_binary(
    name = "LuftRunnerMacOS",
    srcs = ["crates/runner/src/main.rs"],
    deps = ["native-dependencies/Host", "./LuftRunnerLibMacOS"],
    crate_name = "luft_runner_bin",
    crate_root = "crates/runner/src/main.rs",
    cargo_package = "luft-runner",
    edition = "2024",
    target = "aarch64-apple-darwin",
    _binary_output_name = "luft-runner",
)

luft_runner_apple(
    name = "LuftRunnerApple",
    deps = ["./LuftRunnerMacOS"],
)

rust_test(
    name = "LuftRunnerTests",
    srcs = ["crates/runner/src/**/*.rs"],
    deps = ["native-dependencies/Host"],
    crate_name = "luft_runner_tests",
    cargo_package = "luft-runner",
    crate_root = "crates/runner/src/lib.rs",
    edition = "2024",
)

# The web edge (web/, served at luft.work): the core compiled to wasm, bound
# for the browser by wasm-bindgen, and bundled with the TypeScript edge by
# Vite (modules/web.star).
rust_library(
    name = "LuftOAuthWeb",
    srcs = ["crates/oauth/src/**/*.rs"],
    deps = ["native-dependencies/Web"],
    crate_name = "tuist_oauth",
    crate_root = "crates/oauth/src/lib.rs",
    cargo_package = "tuist-oauth",
    edition = "2024",
    target = "wasm32-unknown-unknown",
)

rust_library(
    name = "LuftJWTWeb",
    srcs = ["crates/jwt/src/**/*.rs"],
    deps = ["native-dependencies/Web"],
    crate_name = "tuist_jwt",
    crate_root = "crates/jwt/src/lib.rs",
    cargo_package = "tuist-jwt",
    edition = "2024",
    target = "wasm32-unknown-unknown",
)

rust_library(
    name = "LuftCoreWeb",
    srcs = ["crates/core/src/**/*.rs"],
    deps = ["native-dependencies/Web", "./LuftOAuthWeb", "./LuftJWTWeb"],
    crate_name = "tuist_app_core",
    cargo_package = "tuist-app-core",
    crate_root = "crates/core/src/lib.rs",
    edition = "2024",
    target = "wasm32-unknown-unknown",
)

rust_library(
    name = "LuftCoreWasm",
    srcs = ["crates/web/src/**/*.rs"],
    deps = ["native-dependencies/Web", "./LuftCoreWeb"],
    crate_name = "luft_web",
    cargo_package = "luft-web",
    crate_root = "crates/web/src/lib.rs",
    edition = "2024",
    target = "wasm32-unknown-unknown",
    crate_type = "cdylib",
    rustc_flags = ["-C", "opt-level=s"],
    # The wasm_bindgen macro reads Cargo's package identity.
    rustc_env = {
        "CARGO_PKG_NAME": "luft-web",
        "CARGO_PKG_VERSION": "0.1.0",
        "CARGO_MANIFEST_DIR": "crates/web",
    },
)

luft_wasm_bindgen(
    name = "LuftCoreBindings",
    deps = ["./LuftCoreWasm"],
    out_name = "luft_core",
)

luft_vite(
    name = "LuftWeb",
    srcs = ["web/index.html", "web/vite.config.ts", "web/package.json", "web/src/**/*.ts"],
    deps = ["./LuftCoreBindings"],
    package_dir = "web",
)
