// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "Andiamo", platforms: [.iOS("26.0"), .macOS(.v15)],
  products: [.library(name: "Coast", targets: ["Coast"])],
  dependencies: [.package(url: "https://github.com/facebook/zstd.git", exact: "1.5.7")],
  targets: [
    .systemLibrary(name: "COpenSSL"), .systemLibrary(name: "CZlib"),
    .systemLibrary(name: "CSQLite"),
    .target(
      name: "Coast",
      dependencies: [
        "CZlib", "CSQLite", .target(name: "COpenSSL", condition: .when(platforms: [.linux])),
        .product(name: "libzstd", package: "zstd"),
      ], resources: [.process("Resources")]),
    .executableTarget(name: "Bench", dependencies: ["Coast"]),
    .testTarget(name: "CoastTests", dependencies: ["Coast"]),
    .testTarget(name: "IntegrationTests", dependencies: ["Coast"]),
  ])
