// swift-tools-version:5.9
// Cod3Tool SPM manifest.
//
// This package contains the *portable* core:
//   - Cod3ToolCore: pure Swift (no UIKit / SwiftUI). Builds and tests on Linux
//     (CI) and macOS. Contains the signaling/pairing/relay protocol and the
//     WebSocket networking clients.
//   - Cod3ToolSSH: NIOSSH-based SSH client bridged over the relay WebSocket
//     via EmbeddedChannel, plus a custom SFTP v3 implementation. Depends on
//     swift-nio-ssh and swift-nio.
//
// The iPhone app (`Cod3ToolApp`) is a separate XcodeGen project in
// `Cod3ToolApp/` that consumes this local package plus the third-party SPM
// dependencies (SwiftTerm). SPM cannot build an iOS `@main` app bundle, so
// the app target deliberately lives outside this package.
//
// Testing:
//   - Cod3ToolCoreTests: runs on Linux (no AppKit/UIKit) and macOS in CI.
//   - Cod3ToolSSHTests: SFTP protocol framing/encoding tests (pure, no network).

import PackageDescription

let package = Package(
    name: "Cod3Tool",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "Cod3ToolCore", targets: ["Cod3ToolCore"]),
        .library(name: "Cod3ToolSSH", targets: ["Cod3ToolSSH"]),
        .executable(name: "SpikeRunner", targets: ["SpikeRunner"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio-ssh.git", from: "0.15.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.60.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
        // tree-sitter syntax highlighting (語法高亮 todo item, option A)
        .package(url: "https://github.com/ChimeHQ/SwiftTreeSitter.git", from: "0.9.0"),
        // tree-sitter-swift main branch gitignores src/parser.c (only scanner.c is
        // committed), so SPM checkouts fail to build. The with-generated-files
        // branch ships parser.c + src/tree_sitter/parser.h (same branch SwiftTreeSitter
        // uses as its submodule), so pin to it.
        .package(url: "https://github.com/alex-pinkus/tree-sitter-swift.git", branch: "with-generated-files"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-json.git", from: "0.7.0"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-html.git", from: "0.23.0")
    ],
    targets: [
        .target(
            name: "Cod3ToolCore",
            dependencies: [
                .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
                .product(name: "TreeSitterSwift", package: "tree-sitter-swift"),
                .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
                .product(name: "TreeSitterHTML", package: "tree-sitter-html")
            ],
            resources: [.copy("Highlighting/queries")]
        ),
        .target(
            name: "Cod3ToolSSH",
            dependencies: [
                "Cod3ToolCore",
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOEmbedded", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto")
            ]
        ),
        .executableTarget(
            name: "SpikeRunner",
            dependencies: [
                "Cod3ToolCore",
                "Cod3ToolSSH"
            ]
        ),
        .testTarget(
            name: "Cod3ToolCoreTests",
            dependencies: ["Cod3ToolCore"]
        ),
        .testTarget(
            name: "Cod3ToolSSHTests",
            dependencies: [
                "Cod3ToolCore",
                "Cod3ToolSSH",
                .product(name: "Crypto", package: "swift-crypto")
            ]
        )
    ]
)

