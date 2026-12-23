// swift-tools-version: 6.2
import Foundation
import PackageDescription

// Command Line Tools ship the swift-testing macro plugin outside the default search path. Only for them: with Xcode
// selected its compiler finds its own plugin, and the Command Line Tools' one (another version) would shadow it.
let testingPluginPath = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let developerDir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
    ?? (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")) ?? ""
let usesCommandLineTools = developerDir.hasPrefix("/Library/Developer/CommandLineTools")

let package = Package(
    name: "FrameScrub",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "FrameScrub", targets: ["FrameScrub"]),
        .executable(name: "FrameScrubBench", targets: ["FrameScrubBench"]),
        .executable(name: "FrameScrubPlaybackProvider", targets: ["FrameScrubPlaybackProvider"]),
        .library(name: "FrameScrubPlayback", type: .static, targets: ["FrameScrubCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/ampire5/EverythingMac.git", from: "0.1.3"),
        .package(url: "https://github.com/ampire5/LogiHIDPP.git", from: "0.1.0"),
        .package(url: "https://github.com/ampire5/InfoPanelKit.git", from: "0.2.0"),
        .package(url: "https://github.com/ampire5/StashKit.git", from: "0.3.0"),
        .package(url: "https://github.com/ampire5/HomeScreenKit.git", from: "0.16.4"),
        .package(url: "https://github.com/ampire5/SettingsKit.git", from: "0.10.0"),
        // The Logitech mouse goes through MouseService (a local mirror in .swiftpm/configuration/mirrors.json while
        // working on both).
        .package(url: "https://github.com/ampire5/MouseService.git", from: "0.5.0"),
    ],
    targets: [
        .systemLibrary(
            name: "CFFmpeg",
            pkgConfig: "libavformat libavcodec libavfilter libavutil libswresample libswscale",
            providers: [.brew(["ffmpeg"])]
        ),
        .systemLibrary(name: "CSQLite"),
        .target(name: "ObjCCatch"),
        .target(name: "CNV12Bitpack"),
        .target(
            name: "FrameScrubCore",
            dependencies: [
                "CFFmpeg",
                "ObjCCatch",
                "CSQLite",
                "CNV12Bitpack",
                .product(name: "LogiHIDPP", package: "LogiHIDPP"),
                .product(name: "InfoPanelModel", package: "InfoPanelKit"),
                .product(name: "HomeScreenModel", package: "HomeScreenKit"),
                .product(name: "SlotModel", package: "HomeScreenKit"),
                .product(name: "StashKit", package: "StashKit"),
                .product(name: "MouseClient", package: "MouseService"),
            ],
            resources: [.copy("Resources/GrainTemplates")]
        ),
        // The settings window's store, pages and binding tables (SettingsKit), apart from the app for tests and the bench.
        .target(
            name: "FrameScrubSettings",
            dependencies: [
                "FrameScrubCore",
                .product(name: "LogiHIDPP", package: "LogiHIDPP"),
                .product(name: "SettingsKit", package: "SettingsKit"),
                .product(name: "StashKit", package: "StashKit"),
            ]
        ),
        // Benches of the real windows (docs/bench): `FrameScrubBench settings`.
        .executableTarget(
            name: "FrameScrubBench",
            dependencies: [
                "FrameScrubCore",
                "FrameScrubSettings",
                .product(name: "SlotChrome", package: "HomeScreenKit"),
                .product(name: "SettingsKit", package: "SettingsKit"),
                .product(name: "Filmstrip", package: "HomeScreenKit"),
                .product(name: "FilmstripModel", package: "HomeScreenKit"),
                .product(name: "HomeChrome", package: "HomeScreenKit"),
                .product(name: "HomeScreenModel", package: "HomeScreenKit"),
                .product(name: "SlotModel", package: "HomeScreenKit"),
            ]
        ),
        .executableTarget(
            name: "FrameScrub",
            dependencies: [
                .product(name: "Slots", package: "HomeScreenKit"),
                "FrameScrubCore",
                "FrameScrubSettings",
                .product(name: "SlotChrome", package: "HomeScreenKit"),
                .product(name: "LogiHIDPP", package: "LogiHIDPP"),
                .product(name: "InfoPanelKit", package: "InfoPanelKit"),
                .product(name: "StashKitUI", package: "StashKit"),
                .product(name: "HomeScreenKit", package: "HomeScreenKit"),
                .product(name: "HomeChrome", package: "HomeScreenKit"),
                .product(name: "Filmstrip", package: "HomeScreenKit"),
                .product(name: "FilmstripModel", package: "HomeScreenKit"),
                .product(name: "SettingsKit", package: "SettingsKit"),
                .product(name: "MouseClient", package: "MouseService"),
                .product(name: "EverythingSearchUI", package: "EverythingMac"),
            ]
        ),
        .executableTarget(
            name: "FrameScrubPlaybackProvider",
            dependencies: ["FrameScrubCore"],
            swiftSettings: [.swiftLanguageMode(.v5), .unsafeFlags(["-application-extension"])],
            // Match Xcode's ExtensionKit bundle entry point. Foundation starts the extension runtime
            // before calling the Swift AppExtension main.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
        ),
        .testTarget(
            name: "FrameScrubCoreTests",
            dependencies: [
                "FrameScrubCore",
                "CFFmpeg",
                .product(name: "LogiHIDPP", package: "LogiHIDPP"),
                .product(name: "InfoPanelModel", package: "InfoPanelKit"),
                .product(name: "HomeScreenModel", package: "HomeScreenKit"),
                .product(name: "SlotModel", package: "HomeScreenKit"),
                .product(name: "StashKit", package: "StashKit"),
                .product(name: "MouseClient", package: "MouseService"),
            ],
            swiftSettings: usesCommandLineTools ? [.unsafeFlags(["-plugin-path", testingPluginPath])] : []
        ),
        .testTarget(
            name: "FrameScrubSettingsTests",
            dependencies: [
                "FrameScrubSettings",
                "FrameScrubCore",
                .product(name: "SettingsKit", package: "SettingsKit"),
            ],
            swiftSettings: usesCommandLineTools ? [.unsafeFlags(["-plugin-path", testingPluginPath])] : []
        ),
    ],
    swiftLanguageModes: [.v6]
)
