// swift-tools-version: 5.9
import PackageDescription
import Foundation

let commandLineToolsFrameworks = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
let commandLineToolsTestingFramework = "\(commandLineToolsFrameworks)/Testing.framework"
let hasCommandLineToolsTesting = FileManager.default.fileExists(atPath: commandLineToolsTestingFramework)

let testSwiftSettings: [SwiftSetting] = hasCommandLineToolsTesting
    ? [.unsafeFlags(["-F", commandLineToolsFrameworks])]
    : []

let testLinkerSettings: [LinkerSetting] = hasCommandLineToolsTesting
    ? [
        .unsafeFlags([
            "-F", commandLineToolsFrameworks,
            "-Xlinker", "-rpath", "-Xlinker", commandLineToolsFrameworks,
            "-Xlinker", "-rpath", "-Xlinker",
            "/Library/Developer/CommandLineTools/Library/Developer/usr/lib"
        ]),
        .linkedFramework("Testing")
    ]
    : []

let package = Package(
    name: "CodexIsland",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "CodexIsland",
            targets: ["CodexIsland"]
        )
    ],
    targets: [
        .executableTarget(
            name: "CodexIsland",
            path: "Sources"
        ),
        .testTarget(
            name: "CodexIslandTests",
            dependencies: ["CodexIsland"],
            path: "Tests",
            resources: [.copy("Fixtures")],
            swiftSettings: testSwiftSettings,
            linkerSettings: testLinkerSettings
        )
    ]
)
