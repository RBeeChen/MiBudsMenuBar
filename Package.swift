// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MiBudsMenuBar",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "MiBudsMenuBar", targets: ["MiBudsMenuBar"])
    ],
    targets: [
        .executableTarget(
            name: "MiBudsMenuBar",
            resources: [
                .copy("Resources/device_catalog.json")
            ],
            linkerSettings: [
                .linkedFramework("IOBluetooth"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Charts"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications")
            ]
        )
    ]
)
