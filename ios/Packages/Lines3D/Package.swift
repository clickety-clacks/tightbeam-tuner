// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Lines3D",
    platforms: [.visionOS(.v2), .iOS(.v18), .macOS(.v15)],
    products: [.library(name: "Lines3D", targets: ["Lines3D"])],
    targets: [.target(name: "Lines3D")]
)
