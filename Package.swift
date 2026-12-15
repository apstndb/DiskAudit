// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DiskAudit", platforms: [.macOS(.v14)],
    targets: [
        .target(name: "Accounting"),
        .target(name: "AuditCore", dependencies: ["Accounting"]),
        .executableTarget(name: "DiskAudit", dependencies: ["AuditCore"]),
        .testTarget(name: "AuditCoreTests", dependencies: ["AuditCore"])
    ]
)
