// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PenPDF",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        // An xtool project should contain exactly one library product,
        // representing the main app.
        .library(
            name: "PenPDF",
            targets: ["PenPDF"]
        ),
    ],
    targets: [
        .target(
            name: "PenPDF",
            linkerSettings: [
                // Built outside Xcode, the linker records the oldest supported system as the SDK the app
                // was made with, and the system then gives it the looks and behaviour of that year.
                .unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "ios", "-Xlinker", "17.0", "-Xlinker", "27.1"]),
                // Apple Intelligence (AppleIntelligence.swift) exists from iPadOS 26 on: linked weakly, so the app
                // still starts on older systems.
                .unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "FoundationModels"]),
                // No debug map: it would name every source file with its path on the computer that built the app.
                .unsafeFlags(["-Xlinker", "-S"]),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
