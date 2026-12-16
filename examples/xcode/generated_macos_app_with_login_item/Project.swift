import ProjectDescription

let project = Project(
    name: "App with Login Item",
    targets: [
        .target(
            name: "MainApp",
            destinations: [.mac],
            product: .app,
            bundleId: "dev.tuist.MainApp",
            infoPlist: "MainApp/Info.plist",
            sources: ["MainApp/Sources/**"],
            dependencies: [
                .target(name: "LoginItem"),
                .target(name: "SharedFramework"),
            ]
        ),
        .target(
            name: "LoginItem",
            destinations: [.mac],
            product: .loginItem,
            bundleId: "dev.tuist.MainApp.LoginItem",
            sources: ["LoginItem/Sources/**"],
            dependencies: [
                .target(name: "SharedFramework"),
                .target(name: "HelperFramework"),
            ]
        ),
        .target(
            name: "SharedFramework",
            destinations: [.mac],
            product: .framework,
            bundleId: "dev.tuist.SharedFramework",
            sources: ["SharedFramework/Sources/**"]
        ),
        .target(
            name: "HelperFramework",
            destinations: [.mac],
            product: .framework,
            bundleId: "dev.tuist.HelperFramework",
            sources: ["HelperFramework/Sources/**"]
        ),
    ]
)
