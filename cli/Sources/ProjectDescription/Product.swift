/// Possible products types.
public enum Product: String, Codable, Equatable, Sendable {
    /// An application.
    case app
    /// A static library.
    case staticLibrary = "static_library"
    /// A dynamic library.
    case dynamicLibrary = "dynamic_library"
    /// A dynamic framework.
    case framework
    /// A static framework.
    case staticFramework
    /// A unit tests bundle.
    case unitTests = "unit_tests"
    /// A UI tests bundle.
    case uiTests = "ui_tests"
    /// A custom bundle. (currently only iOS resource bundles are supported).
    case bundle
    /// A command line tool (macOS platform only).
    case commandLineTool
    /// An appClip. (iOS platform only).
    case appClip
    /// An application extension.
    case appExtension = "app_extension"
    /// A Watch application. (watchOS platform only) .
    case watch2App
    /// A Watch application container. (iOS companion for watchOS-only apps).
    case watch2AppContainer
    /// A Watch application extension. (watchOS platform only).
    case watch2Extension
    /// A TV Top Shelf Extension.
    case tvTopShelfExtension
    /// An iMessage extension. (iOS platform only)
    case messagesExtension
    /// A sticker pack extension.
    case stickerPackExtension = "sticker_pack_extension"
    // case watchApp
    // case watchExtension
    // case tvIntentsExtension
    // case messagesApplication

    /// An XPC. (macOS platform only).
    case xpc
    /// An system extension. (macOS platform only).
    case systemExtension
    /// An ExtensionKit extension.
    case extensionKitExtension = "extension_kit_extension"
    /// A login item: a helper application embedded in `Contents/Library/LoginItems` of the macOS application that depends
    /// on it. (macOS platform only).
    ///
    /// It builds like an application, but the host application embeds the dynamic frameworks it links, the same way it
    /// does for app extensions, and the login item finds them through its runpath search paths.
    /// The login item must be defined in the same project as the application that embeds it.
    ///
    /// The default settings add `@executable_path/../../../../../Frameworks`, the host application's `Contents/Frameworks`,
    /// to `LD_RUNPATH_SEARCH_PATHS`. With `defaultSettings: .none`, add it to the login item's settings yourself.
    case loginItem = "login_item"
    /// A Swift Macro
    /// Although Apple doesn't officially support Swift Macro Xcode Project targets, we
    /// enable them by adding a command line tool target, a target dependency in
    /// the dependent targets, and the right build settings to use the macro executable.
    case macro
}
