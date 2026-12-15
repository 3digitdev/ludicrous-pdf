// swift-tools-version: 5.9
import Foundation
import PackageDescription

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let package = Package(
  name: "LudicrousPDF", platforms: [.macOS(.v13)],
  products: [.executable(name: "LudicrousPDF", targets: ["LudicrousPDF"])],
  dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")],
  targets: [
    .target(
      name: "CBrick", path: "core", publicHeadersPath: "include",
      cxxSettings: [.headerSearchPath("../vendor/pdfium/include")],
      linkerSettings: [
        .linkedLibrary("pdfium"),
        .unsafeFlags([
          "-L", "\(root)/vendor/pdfium/lib", "-Xlinker", "-rpath", "-Xlinker",
          "@executable_path/../Frameworks",
        ]),
      ]),
    .executableTarget(
      name: "LudicrousPDF", dependencies: ["CBrick", .product(name: "Sparkle", package: "Sparkle")], path: "macos/Sources/LudicrousPDF",
      linkerSettings: [.linkedFramework("AppKit")]),
  ], cxxLanguageStandard: .cxx17)
