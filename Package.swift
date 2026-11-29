// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Machines",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "machines", targets: ["Machines"])
    ],
    targets: [
        .executableTarget(name: "Machines", path: "Sources/Machines")
    ]
)
