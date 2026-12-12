// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "JavascriptBridgeKit",
    platforms: [.iOS(.v15)],
    products: [.library(name: "JavascriptBridgeKit", targets: ["JavascriptBridgeKit"])],
    targets: [
        .target(name: "JavascriptBridgeKit", resources: [.copy("Resources/bridge.js")]),
        .testTarget(
            name: "JavascriptBridgeKitTests", dependencies: ["JavascriptBridgeKit"],
            resources: [
                .copy("Fixtures/v1.json"), .copy("Fixtures/ambiguous-envelopes.json"),
                .copy("Fixtures/call-generation.json"), .copy("Fixtures/control-fields.json"),
            ]),
    ],
    swiftLanguageModes: [.v6]
)
