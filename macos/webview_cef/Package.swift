// swift-tools-version: 5.9
// Added by Polyglot Contributors (2026): Swift Package Manager manifest (Apache-2.0)
// The swift-tools-version declares the minimum version of Swift required to build this package.

import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let packagePath = packageDir.path

// Resolve CEF headers and libcef_dll_wrapper.a from the stable symlink
// <app>/macos/Flutter/ephemeral/webview_cef_dir/third/cef (prepared by the
// host app's pre-action script) when built via Flutter SwiftPM, or directly
// from ../third/cef when built standalone.
let cefDir: String = {
    for marker in ["/macos/Flutter/ephemeral/Packages/.packages/", "/build/macos/SourcePackages/"] {
        if let range = packagePath.range(of: marker) {
            let appRoot = String(packagePath[..<range.lowerBound])
            return appRoot + "/macos/Flutter/ephemeral/webview_cef_dir/third/cef"
        }
    }
    return packageDir
        .deletingLastPathComponent()
        .appendingPathComponent("third/cef")
        .path
}()

let package = Package(
    name: "webview_cef",
    platforms: [
        .macOS("12.0")
    ],
    products: [
        .library(name: "webview-cef", targets: ["webview_cef"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework")
    ],
    targets: [
        .target(
            name: "webview_cef",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework")
            ],
            publicHeadersPath: "include",
            cSettings: [
                .define("WEBVIEW_CEF_GPU_TEXTURE", to: "1"),
                .define("NDEBUG", .when(configuration: .release))
            ],
            cxxSettings: [
                .define("WEBVIEW_CEF_GPU_TEXTURE", to: "1"),
                .define("NDEBUG", .when(configuration: .release)),
                .unsafeFlags(["-I\(cefDir)", "-Wno-comma"])
            ],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedFramework("Cocoa"),
                .linkedFramework("Metal"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("IOSurface"),
                .unsafeFlags([
                    "\(cefDir)/libcef_dll_wrapper.a",
                    "-ObjC"
                ])
            ]
        )
    ],
    cxxLanguageStandard: .cxx20
)
