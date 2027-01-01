// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WorkoutKit",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "WorkoutDomain", targets: ["WorkoutDomain"]),
        .library(name: "WorkoutStore", targets: ["WorkoutStore"]),
        .library(name: "WorkoutSync", targets: ["WorkoutSync"]),
    ],
    targets: [
        .target(name: "WorkoutDomain", resources: [.process("Resources")]),
        .target(name: "WorkoutStore", dependencies: ["WorkoutDomain"]),
        .target(name: "WorkoutSync", dependencies: ["WorkoutDomain", "WorkoutStore"]),
        .testTarget(
            name: "WorkoutDomainTests",
            dependencies: ["WorkoutDomain", "WorkoutStore"],
            resources: [.process("Fixtures"), .process("LibraryCases")]
        ),
        .testTarget(
            name: "WorkoutKitTests",
            dependencies: ["WorkoutDomain", "WorkoutStore", "WorkoutSync"],
            exclude: ["ReplicationCases/README.md"],
            resources: [.process("ReplicationCases/v1"), .process("ReplicationCases/v1-manifest.json"),
                        .process("ReplicationCases/goal-merge.json"),
                        .process("ReplicationCases/copied-goals.json"),
                        .copy("ReplicationCases/restored-goals"), .copy("AccountCases")]
        ),
    ]
)
