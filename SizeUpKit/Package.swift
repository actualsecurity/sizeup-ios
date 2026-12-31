// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SizeUpKit",
    platforms: [.iOS(.v18), .macOS(.v15)],              // macOS: so its tests run without a Simulator
    // SizeUpLock: what the app and its widget extension share. No dependencies, so the extension stays small.
    products: [.library(name: "SizeUpKit", targets: ["SizeUpKit"]), .library(name: "SizeUpLock", targets: ["SizeUpLock"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-openapi-generator", from: "1.10.0"),
        .package(url: "https://github.com/apple/swift-openapi-runtime", from: "1.8.0"),
        .package(url: "https://github.com/apple/swift-openapi-urlsession", from: "1.1.0"),
    ],
    targets: [
        .target(
            name: "SizeUpAPI",
            dependencies: [.product(name: "OpenAPIRuntime", package: "swift-openapi-runtime")],
            plugins: [.plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator")]
        ),
        .target(name: "SizeUpLock"),
        .target(
            name: "SizeUpKit",
            dependencies: ["SizeUpAPI", "SizeUpLock", .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession")],
            // (MapFonts keeps its folders: the map asks for a letter range by the font's name)
            resources: [.process("Resources"), .copy("MapFonts")]
        ),
        .testTarget(name: "SizeUpKitTests", dependencies: ["SizeUpKit", "SizeUpAPI", "SizeUpLock"], resources: [.copy("Fixtures")]),
    ]
)
