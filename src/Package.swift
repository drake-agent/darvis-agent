// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Darvis",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "DarvisCore", targets: ["DarvisCore"]),
        .library(name: "DarvisUI", targets: ["DarvisUI"]),
        .library(name: "AmbientContextKit", targets: ["AmbientContextKit"]),
        .executable(name: "darvis", targets: ["DarvisMac"]),
        .executable(name: "darvis-selftest", targets: ["DarvisSelfTest"]),
        .executable(name: "darvis-chrome-bridge", targets: ["DarvisChromeBridge"]),
        .executable(name: "darvis-trace", targets: ["DarvisTrace"]),
        .executable(name: "darvis-ask", targets: ["DarvisAsk"]),
        .executable(name: "darvis-agent-hook", targets: ["DarvisAgentHook"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0")
    ],
    targets: [
        .target(name: "DarvisCore"),
        .target(name: "AmbientContextKit"),
        .target(name: "DarvisHost", dependencies: ["DarvisCore", "DarvisChrome"]),
        .target(name: "DarvisChrome", dependencies: ["DarvisCore", "AmbientContextKit"]),
        .target(name: "SpeexDSP", exclude: ["COPYING", "UPSTREAM"], cSettings: [
            .define("FLOATING_POINT"), .define("USE_KISS_FFT"), .define("EXPORT", to: ""), .headerSearchPath(".")
        ]),
        .target(name: "DarvisUI", dependencies: ["DarvisCore", "SpeexDSP"], resources: [
            .copy("Guide/phone-guide-1.jpg"), .copy("Guide/phone-guide-2.jpg"), .copy("Guide/phone-guide-3.jpg"),
            .copy("Guide/phone-guide-4.jpg"), .copy("Guide/phone-guide-5.jpg"),
            .copy("Character/sphere-body.png"), .copy("Character/sphere-glass.png"), .copy("Character/sphere-floor.png")
        ]),
        .executableTarget(name: "DarvisMac", dependencies: ["DarvisCore", "DarvisHost", "DarvisUI",
                                                       .product(name: "Sparkle", package: "Sparkle")], exclude: ["Info.plist"]),
        .executableTarget(name: "DarvisSelfTest", dependencies: ["DarvisCore", "DarvisHost", "DarvisUI", "DarvisTraceKit", "AmbientContextKit"], exclude: ["Fixtures"]),
        .target(name: "DarvisTraceKit", dependencies: ["DarvisCore", "DarvisHost"]),
        .executableTarget(name: "DarvisTrace", dependencies: ["DarvisCore", "DarvisTraceKit"]),
        .executableTarget(name: "DarvisChromeBridge", dependencies: ["DarvisChrome"]),
        .executableTarget(name: "DarvisAsk", dependencies: ["DarvisCore"]),
        .executableTarget(name: "DarvisAgentHook", dependencies: ["DarvisCore"])
    ],
    swiftLanguageModes: [.v5]
)
