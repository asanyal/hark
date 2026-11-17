// swift-tools-version:6.2
import PackageDescription

// Built with plain SwiftPM (no Xcode project); build.sh wraps the executable
// into Hark.app with an Info.plist so macOS privacy prompts work.
//
// Local text-to-speech (Kokoro) runs through the sherpa-onnx C library in
// Vendor/sherpa-onnx — fetch it with scripts/fetch-kokoro.sh. build.sh copies
// its dylibs into the app's Frameworks folder.
let sherpaLib = Context.packageDirectory + "/Vendor/sherpa-onnx/lib"

let package = Package(
    name: "Hark",
    platforms: [.macOS(.v26)],
    targets: [
        .systemLibrary(name: "CSherpaOnnx", path: "Sources/CSherpaOnnx"),
        .executableTarget(
            name: "Hark",
            dependencies: ["CSherpaOnnx"],
            path: "Sources/Hark",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags([
                    "-L", sherpaLib,
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                ]),
            ]
        ),
    ]
)
