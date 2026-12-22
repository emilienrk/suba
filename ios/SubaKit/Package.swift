// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SubaKit",
    defaultLocalization: "fr",
    platforms: [.iOS("27.0"), .macOS("26.0")],
    products: [
        .library(name: "SubaCore", targets: ["SubaCore"]),
        .library(name: "SubaUI", targets: ["SubaUI"]),
        .library(name: "SubaSamples", targets: ["SubaSamples"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown", exact: "0.9.0"),
    ],
    targets: [
        // No UIKit here: `swift test` checks it on the Mac in seconds, without a simulator.
        .target(
            name: "SubaCore",
            dependencies: [.product(name: "Markdown", package: "swift-markdown")],
            resources: [.copy("Resources/highlight.min.js"), .copy("Resources/highlight.LICENSE.md")]
        ),
        .target(name: "SubaUI", dependencies: ["SubaCore"], resources: [.process("Resources")]),
        .target(name: "SubaSamples", dependencies: ["SubaCore"], resources: [.copy("Answers")]),
        .testTarget(name: "SubaCoreTests", dependencies: ["SubaCore", "SubaSamples"]),
    ],
    swiftLanguageModes: [.v6]
)
