// swift-tools-version: 6.2
import PackageDescription

// Every target compiles in Swift 6 mode (the default for this tools version)
// with strict concurrency, and a warning fails the build.
let strict: [SwiftSetting] = [
    .treatAllWarnings(as: .error)
]

let package = Package(
    name: "Beam",
    platforms: [.macOS(.v14), .iOS(.v17)],
    // What the iPhone app (ios/Beam.xcodeproj) links.
    products: [
        .library(name: "BeamProtocol", targets: ["BeamProtocol"]),
        .library(name: "BeamTerminal", targets: ["BeamTerminal"]),
        .library(name: "BeamRenderer", targets: ["BeamRenderer"]),
    ],
    targets: [
        // Built from vendor/ghostty by scripts/build-ghostty.sh.
        .binaryTarget(
            name: "GhosttyKit",
            path: "vendor/ghostty/macos/GhosttyKit.xcframework"
        ),
        // libghostty-vt, which GhosttyKit does not export. Also built by
        // scripts/build-ghostty.sh.
        .binaryTarget(
            name: "GhosttyVt",
            path: "vendor/ghostty/macos/GhosttyVt.xcframework"
        ),
        // What a host and its clients say to each other, a phone among them:
        // Foundation and CryptoKit only, and built for iOS.
        .target(
            name: "BeamProtocol",
            swiftSettings: strict
        ),
        // libghostty-vt wrapped once: beamd's copy of every session's screen,
        // and the phone's terminal. Built for iOS too, so nothing only a Mac
        // has gets into it.
        .target(
            name: "BeamTerminal",
            dependencies: ["BeamProtocol", "GhosttyVt"],
            swiftSettings: strict,
            linkerSettings: [.linkedLibrary("c++")]
        ),
        // A terminal's viewport drawn with CoreText into any CGContext: the
        // phone's terminal. Apart from BeamTerminal, so beamd never loads
        // CoreText, and built for iOS.
        .target(
            name: "BeamRenderer",
            dependencies: ["BeamTerminal", "BeamProtocol"],
            swiftSettings: strict,
            linkerSettings: [.linkedFramework("CoreGraphics"), .linkedFramework("CoreText")]
        ),
        // Pure Swift: models, state machines, persistence. No AppKit, no GhosttyKit.
        .target(
            name: "BeamCore",
            dependencies: ["BeamProtocol"],
            swiftSettings: strict
        ),
        .executableTarget(
            name: "Beam",
            dependencies: ["BeamCore", "BeamProtocol", "GhosttyKit"],
            // An AppKit app lives on the main thread; code that runs elsewhere
            // opts out with `nonisolated`. SwiftPM copies both xcframeworks'
            // headers into one folder, where GhosttyKit's umbrella header
            // answers for GhosttyVt's too, and clang warns it includes none
            // of them.
            swiftSettings: strict + [
                .defaultIsolation(MainActor.self),
                .unsafeFlags(["-Xcc", "-Wno-incomplete-umbrella"]),
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreText"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("IOSurface"),
                .linkedFramework("Metal"),
                .linkedFramework("Quartz"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedLibrary("c++"),
            ]
        ),
        // The `beam` helper agent hooks run, bundled as
        // Beam.app/Contents/Helpers/beam. Named apart from `Beam` because the
        // two binaries share a build folder, and APFS ignores case.
        .executableTarget(
            name: "BeamCLI",
            dependencies: ["BeamCore", "BeamProtocol"],
            swiftSettings: strict
        ),
        // beamd, bundled as Beam.app/Contents/Helpers/beamd: owns every pane's
        // pty, so shells and agents outlive Beam (docs/sessions.md). It runs
        // everything on the main queue, like the app.
        .executableTarget(
            name: "BeamDaemon",
            dependencies: ["BeamCore", "BeamProtocol", "BeamTerminal", "SessionSpawn"],
            swiftSettings: strict + [.defaultIsolation(MainActor.self)]
        ),
        // beam-serve, bundled as Beam.app/Contents/Helpers/beam-serve: what a
        // paired device connects to, and the only process that listens on the
        // network. Apart from beamd, so nothing a stranger can send reaches
        // the process that owns the sessions. On the main queue, as beamd is.
        .executableTarget(
            name: "BeamServe",
            dependencies: ["BeamCore", "BeamProtocol"],
            swiftSettings: strict + [.defaultIsolation(MainActor.self)]
        ),
        // beam-attach, bundled as Beam.app/Contents/Helpers/beam-attach: the
        // command each pane's terminal runs. C, so it starts at once and the
        // one process per pane stays small.
        .executableTarget(
            name: "BeamAttach",
            cSettings: [.treatAllWarnings(as: .error), .enableWarning("all"), .enableWarning("extra")]
        ),
        // How beamd starts a session's shell: C, because it forks, which
        // Swift does not allow (see SessionSpawn.c).
        .target(
            name: "SessionSpawn",
            cSettings: [.treatAllWarnings(as: .error), .enableWarning("all"), .enableWarning("extra")]
        ),
        .testTarget(
            name: "BeamProtocolTests",
            dependencies: ["BeamProtocol"],
            swiftSettings: strict
        ),
        .testTarget(
            name: "BeamCoreTests",
            dependencies: ["BeamCore", "BeamProtocol"],
            swiftSettings: strict
        ),
        .testTarget(
            name: "BeamTerminalTests",
            dependencies: ["BeamTerminal", "BeamProtocol"],
            swiftSettings: strict
        ),
        .testTarget(
            name: "BeamRendererTests",
            dependencies: ["BeamRenderer", "BeamTerminal", "BeamProtocol"],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SessionSpawnTests",
            dependencies: ["SessionSpawn"],
            swiftSettings: strict
        ),
        .testTarget(
            name: "BeamServeTests",
            // beamd too, so streams are served from a real one.
            dependencies: ["BeamServe", "BeamDaemon", "BeamCore", "BeamProtocol"],
            swiftSettings: strict
        ),
        // beamd itself, run for real: real shells, libghostty-vt.
        .testTarget(
            name: "BeamDaemonTests",
            dependencies: ["BeamDaemon", "BeamCore", "BeamProtocol", "BeamTerminal"],
            swiftSettings: strict
        ),
    ]
)
