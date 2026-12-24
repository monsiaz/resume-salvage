// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "resume-salvage",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "ResumeSalvage", targets: ["ResumeSalvage"]),
        .library(name: "FaultServer", targets: ["FaultServer"]),
    ],
    targets: [
        .target(name: "ResumeSalvage"),
        .target(name: "FaultServer"),
        .executableTarget(name: "salvage-demo", dependencies: ["ResumeSalvage", "FaultServer"]),
        .testTarget(name: "ResumeSalvageTests", dependencies: ["ResumeSalvage", "FaultServer"]),
        .testTarget(name: "FaultServerTests", dependencies: ["FaultServer"]),
    ]
)
