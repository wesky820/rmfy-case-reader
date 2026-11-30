// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CaseReaderCN",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .executableTarget(
            name: "CaseReaderCN",
            path: "Sources/CaseReaderCN"
        )
    ]
)
