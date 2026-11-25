// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ThreadVault",
    platforms: [
        .macOS("27.0.1"),
    ],
    products: [
        .library(name: "ThreadVaultDomain", targets: ["ThreadVaultDomain"]),
        .library(name: "ThreadVaultStorage", targets: ["ThreadVaultStorage"]),
        .library(name: "ThreadVaultSearch", targets: ["ThreadVaultSearch"]),
        .library(name: "ThreadVaultCrypto", targets: ["ThreadVaultCrypto"]),
        .library(name: "ThreadVaultImport", targets: ["ThreadVaultImport"]),
        .library(name: "ThreadVaultProcess", targets: ["ThreadVaultProcess"]),
        .library(name: "ThreadVaultAdapters", targets: ["ThreadVaultAdapters"]),
        .library(name: "ThreadVaultUI", targets: ["ThreadVaultUI"]),
        .executable(name: "threadvault", targets: ["threadvault"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.11.1"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2"),
    ],
    targets: [
        // MARK: - Core
        .target(
            name: "ThreadVaultDomain",
            path: "Sources/ThreadVaultDomain",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "ThreadVaultStorage",
            dependencies: [
                "ThreadVaultDomain",
                "ThreadVaultCrypto",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            path: "Sources/ThreadVaultStorage",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "ThreadVaultSearch",
            dependencies: [
                "ThreadVaultDomain",
                "ThreadVaultStorage",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            path: "Sources/ThreadVaultSearch",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "ThreadVaultCrypto",
            dependencies: ["ThreadVaultDomain"],
            path: "Sources/ThreadVaultCrypto",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "ThreadVaultProcess",
            dependencies: ["ThreadVaultDomain"],
            path: "Sources/ThreadVaultProcess",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "ThreadVaultImport",
            dependencies: [
                "ThreadVaultDomain",
                "ThreadVaultStorage",
                "ThreadVaultAdapters",
                "ThreadVaultCrypto",
                "AdapterCore",
            ],
            path: "Sources/ThreadVaultImport",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),

        // MARK: - Adapters (compiled as one product; failure-isolated modules via separate targets)
        .target(
            name: "AdapterCore",
            dependencies: ["ThreadVaultDomain", "ThreadVaultProcess"],
            path: "Sources/ThreadVaultAdapters/AdapterCore",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "ChatGPTExportAdapter",
            dependencies: ["AdapterCore", "ThreadVaultDomain"],
            path: "Sources/ThreadVaultAdapters/ChatGPTExport",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "CodexAdapter",
            dependencies: ["AdapterCore", "ThreadVaultDomain", "ThreadVaultProcess"],
            path: "Sources/ThreadVaultAdapters/Codex",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "ClaudeExportAdapter",
            dependencies: ["AdapterCore", "ThreadVaultDomain"],
            path: "Sources/ThreadVaultAdapters/ClaudeExport",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "ClaudeCodeAdapter",
            dependencies: ["AdapterCore", "ThreadVaultDomain", "ThreadVaultProcess"],
            path: "Sources/ThreadVaultAdapters/ClaudeCode",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "GeminiTakeoutAdapter",
            dependencies: ["AdapterCore", "ThreadVaultDomain"],
            path: "Sources/ThreadVaultAdapters/GeminiTakeout",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "GeminiCLIAdapter",
            dependencies: ["AdapterCore", "ThreadVaultDomain", "ThreadVaultProcess"],
            path: "Sources/ThreadVaultAdapters/GeminiCLI",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "OllamaAdapter",
            dependencies: ["AdapterCore", "ThreadVaultDomain"],
            path: "Sources/ThreadVaultAdapters/Ollama",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "KimiAdapter",
            dependencies: ["AdapterCore", "ThreadVaultDomain", "ThreadVaultProcess"],
            path: "Sources/ThreadVaultAdapters/Kimi",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "CursorLegacyAdapter",
            dependencies: ["AdapterCore", "ThreadVaultDomain", "ThreadVaultProcess"],
            path: "Sources/ThreadVaultAdapters/CursorLegacy",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "AntigravityLegacyAdapter",
            dependencies: ["AdapterCore", "ThreadVaultDomain"],
            path: "Sources/ThreadVaultAdapters/AntigravityLegacy",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "ThreadVaultAdapters",
            dependencies: [
                "AdapterCore",
                "ChatGPTExportAdapter",
                "CodexAdapter",
                "ClaudeExportAdapter",
                "ClaudeCodeAdapter",
                "GeminiTakeoutAdapter",
                "GeminiCLIAdapter",
                "OllamaAdapter",
                "KimiAdapter",
                "CursorLegacyAdapter",
                "AntigravityLegacyAdapter",
            ],
            path: "Sources/ThreadVaultAdapters/Registry",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),

        // MARK: - UI + CLI
        .target(
            name: "ThreadVaultUI",
            dependencies: [
                "ThreadVaultDomain",
                "ThreadVaultStorage",
                "ThreadVaultSearch",
                "ThreadVaultImport",
                "ThreadVaultAdapters",
                "AdapterCore",
                "ThreadVaultProcess",
                "ThreadVaultCrypto",
            ],
            path: "Sources/ThreadVaultUI",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "threadvault",
            dependencies: [
                "ThreadVaultDomain",
                "ThreadVaultStorage",
                "ThreadVaultImport",
                "ThreadVaultSearch",
                "ThreadVaultAdapters",
                "ThreadVaultCrypto",
                "AdapterCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            path: "Sources/threadvault",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),

        // MARK: - Tests
        .testTarget(
            name: "DomainTests",
            dependencies: ["ThreadVaultDomain"],
            path: "Tests/DomainTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "StorageTests",
            dependencies: ["ThreadVaultStorage", "ThreadVaultDomain", "ThreadVaultCrypto"],
            path: "Tests/StorageTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "SearchTests",
            dependencies: [
                "ThreadVaultSearch",
                "ThreadVaultStorage",
                "ThreadVaultCrypto",
                "ThreadVaultDomain",
            ],
            path: "Tests/SearchTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "CryptoTests",
            dependencies: ["ThreadVaultCrypto", "ThreadVaultDomain"],
            path: "Tests/CryptoTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "ImportTests",
            dependencies: [
                "ThreadVaultImport",
                "ThreadVaultStorage",
                "ThreadVaultDomain",
                "ThreadVaultCrypto",
                "AdapterCore",
                "ClaudeCodeAdapter",
            ],
            path: "Tests/ImportTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "DedupTests",
            dependencies: ["ThreadVaultStorage", "ThreadVaultDomain", "ThreadVaultCrypto"],
            path: "Tests/DedupTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MigrationTests",
            dependencies: ["ThreadVaultStorage", "ThreadVaultCrypto"],
            path: "Tests/MigrationTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "AdapterTests",
            dependencies: [
                "ThreadVaultAdapters",
                "AdapterCore",
                "ChatGPTExportAdapter",
                "ClaudeExportAdapter",
                "GeminiTakeoutAdapter",
                "CodexAdapter",
                "ClaudeCodeAdapter",
                "GeminiCLIAdapter",
                "OllamaAdapter",
                "CursorLegacyAdapter",
                "KimiAdapter",
                "AntigravityLegacyAdapter",
                "ThreadVaultDomain",
            ],
            path: "Tests/AdapterTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "ProcessTests",
            dependencies: ["ThreadVaultProcess"],
            path: "Tests/ProcessTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "SecurityTests",
            dependencies: ["ThreadVaultCrypto", "ThreadVaultStorage", "ThreadVaultDomain"],
            path: "Tests/SecurityTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "CLITests",
            dependencies: [],
            path: "Tests/CLITests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "UITests",
            dependencies: [
                "ThreadVaultUI",
                "ThreadVaultDomain",
                "ThreadVaultStorage",
                "ThreadVaultAdapters",
                "ThreadVaultCrypto",
                "AdapterCore",
            ],
            path: "Tests/UITests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
