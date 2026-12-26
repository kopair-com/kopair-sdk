// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Kopair",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [.library(name: "Kopair", targets: ["Kopair"])],
    targets: [
        .target(name: "Kopair", path: "ios/Sources/Kopair",
                resources: [.copy("PrivacyInfo.xcprivacy")]),
        .testTarget(name: "KopairTests", dependencies: ["Kopair"], path: "ios/Tests/KopairTests")
    ]
)
