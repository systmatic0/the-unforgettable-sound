// swift-tools-version:5.9
// Build with ./build.sh (it keeps SwiftPM's build folder out of iCloud Drive).
import PackageDescription

let package = Package(
    name: "UnforgettableSound",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "UnforgettableSound", path: "Sources/UnforgettableSound",
            swiftSettings: [.enableUpcomingFeature("BareSlashRegexLiterals")])
    ]
)
