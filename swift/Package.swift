// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Yatt",
    platforms: [
        // Liquid Glass (`NSGlassEffectView`) and the current AppKit appearance.
        .macOS("26.0"),
    ],
    products: [
        .executable(name: "Yatt", targets: ["YattApp"]),
    ],
    dependencies: [
        // Auto-updates: the appcast lives on GitHub Releases. Sparkle's
        // private EdDSA key stays in the developer's Keychain; only the
        // public key ships in Info.plist.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
    ],
    targets: [
        // Rust core via UniFFI: static library + generated C header.
        .binaryTarget(
            name: "YattFFI",
            path: "YattFFI.xcframework"
        ),
        // Generated UniFFI Swift bindings (`uniffi-bindgen ... --language swift`).
        .target(
            name: "YattFFIBindings",
            dependencies: ["YattFFI"],
            path: "Sources/YattFFIBindings"
        ),
        .target(
            name: "YattUI",
            dependencies: ["YattFFIBindings"],
            resources: [
                .process("Resources"),
            ]
        ),
        // Tasks into Notion: its window, its API, the token. Knows nothing of
        // the app; the app knows it only through `NotionSend`.
        .target(name: "NotionDrop"),
        // Tests only: keeps test windows invisible and unfocused.
        .target(
            name: "YattTestQuiet",
            path: "Tests/YattTestQuiet",
            linkerSettings: [.linkedFramework("AppKit")]
        ),
        .testTarget(
            name: "YattUITests",
            dependencies: ["NotionDrop", "YattUI", "YattApp", "YattFFIBindings", "YattTestQuiet"],
            // The Rust static library needs the same frameworks as the app.
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("UserNotifications"),
            ]
        ),
        .executableTarget(
            name: "YattApp",
            dependencies: [
                "NotionDrop",
                "YattUI",
                "YattFFIBindings",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            // Frameworks the Rust static library needs (gpui-pre-macos
            // `#[link]` attributes do not travel inside the .a).
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("UserNotifications"),
                // `make_app.sh` copies Sparkle.framework into the bundle's
                // Contents/Frameworks, so the executable must look there.
                .unsafeFlags([
                    "-Xlinker", "-rpath",
                    "-Xlinker", "@executable_path/../Frameworks",
                ]),
            ]
        ),
    ]
)
