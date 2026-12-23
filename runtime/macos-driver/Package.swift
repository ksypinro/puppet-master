// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "macos-driver",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "macos-driver-activity-monitor-probe", targets: ["DriverActivityMonitorProbe"]),
        .executable(name: "macos-driver-session-probe", targets: ["DriverSessionProbe"]),
        .executable(name: "macos-driver", targets: ["MacOSDriver"]),
        .executable(name: "macos-driver-fixture", targets: ["DriverFixture"]),
        .executable(name: "macos-driver-input-probe", targets: ["DriverInputProbe"]),
        .executable(name: "macos-driver-textedit-probe", targets: ["DriverTextEditProbe"]),
        .executable(name: "macos-driver-finder-probe", targets: ["DriverFinderProbe"])
    ],
    targets: [
        .executableTarget(
            name: "MacOSDriver",
            linkerSettings: [
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AppKit"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ImageIO")
            ]
        ),
        .executableTarget(
            name: "DriverFixture",
            path: "Fixtures/DriverFixture",
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("SwiftUI")]
        ),
        .executableTarget(name: "DriverInputProbe", path: "Fixtures/DriverInputProbe",
            linkerSettings: [.linkedFramework("CoreGraphics")]),
        .executableTarget(name: "DriverTextEditProbe", path: "Fixtures/DriverTextEditProbe",
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ApplicationServices")]),
        .executableTarget(name: "DriverFinderProbe", path: "Fixtures/DriverFinderProbe",
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ApplicationServices"), .linkedFramework("CoreGraphics")]),
        .executableTarget(name: "DriverActivityMonitorProbe", path: "Fixtures/DriverActivityMonitorProbe",
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ApplicationServices")]),
        .executableTarget(name: "DriverSessionProbe", path: "Fixtures/DriverSessionProbe",
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("ApplicationServices"), .linkedFramework("Security")]),
        .testTarget(name: "MacOSDriverTests", dependencies: ["MacOSDriver"])
    ]
)
