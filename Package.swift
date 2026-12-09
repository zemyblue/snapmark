// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Snapmark",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Snapmark",
            path: "Sources/Snapmark",
            linkerSettings: [.linkedFramework("Carbon")]
        )
    ]
)
