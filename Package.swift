// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "MedDRAWorkstation",
    platforms: [.macOS(.v14)],
    products: [.library(name: "MedDRACore", targets: ["MedDRACore"]),
               .executable(name: "MedDRAApp", targets: ["MedDRAApp"])],
    targets: [
        .target(name: "MedDRACore", resources: [.process("Resources")]),
        .executableTarget(name: "MedDRAApp", dependencies: ["MedDRACore"]),
        .executableTarget(name: "MedDRABenchmark", dependencies: ["MedDRACore"]),
        .testTarget(name: "MedDRACoreTests", dependencies: ["MedDRACore", "MedDRAApp"], resources: [.process("Resources")])
    ]
)
