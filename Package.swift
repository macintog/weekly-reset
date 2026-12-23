// swift-tools-version: 5.9

import PackageDescription

let package = Package(
  name: "WeeklyReset",
  platforms: [
    .macOS(.v14)
  ],
  products: [
    .executable(name: "WeeklyReset", targets: ["WeeklyReset"])
  ],
  dependencies: [
    .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.9.0")
  ],
  targets: [
    .executableTarget(
      name: "WeeklyReset",
      dependencies: [
        .product(name: "Sparkle", package: "Sparkle")
      ],
      path: "Sources/WeeklyReset",
      linkerSettings: [
        .unsafeFlags([
          "-Xlinker", "-rpath",
          "-Xlinker", "@executable_path/../Frameworks"
        ])
      ]
    ),
    .testTarget(
      name: "WeeklyResetTests",
      dependencies: [
        "WeeklyReset",
        .product(name: "Sparkle", package: "Sparkle")
      ],
      path: "Tests/WeeklyResetTests",
      linkerSettings: [
        .unsafeFlags([
          "-Xlinker", "-rpath",
          "-Xlinker", "@loader_path/../../.."
        ])
      ]
    )
  ]
)
