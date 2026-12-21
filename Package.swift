// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "InterviewMate",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "InterviewMateCore",
            targets: ["InterviewMateCore"]
        ),
        .library(
            name: "InterviewMatePlatform",
            targets: ["InterviewMatePlatform"]
        ),
        .library(
            name: "InterviewMateUI",
            targets: ["InterviewMateUI"]
        ),
        .executable(
            name: "InterviewMate",
            targets: ["InterviewMateApp"]
        ),
    ],
    targets: [
        .target(
            name: "InterviewMateCore",
            dependencies: []
        ),
        .target(
            name: "InterviewMatePlatform",
            dependencies: ["InterviewMateCore"]
        ),
        .target(
            name: "InterviewMateUI",
            dependencies: [
                "InterviewMateCore",
                "InterviewMatePlatform",
            ]
        ),
        .executableTarget(
            name: "InterviewMateApp",
            dependencies: [
                "InterviewMateUI",
            ]
        ),
        .testTarget(
            name: "InterviewMateCoreTests",
            dependencies: ["InterviewMateCore"]
        ),
        .testTarget(
            name: "InterviewMatePlatformTests",
            dependencies: [
                "InterviewMatePlatform",
                "InterviewMateCore",
            ]
        ),
        .testTarget(
            name: "InterviewMateAppTests",
            dependencies: [
                "InterviewMateUI",
                "InterviewMateCore",
                "InterviewMatePlatform",
            ]
        ),
    ]
)
