// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "OmniTools",
    // Italiano = lingua di sviluppo e ripiego; le traduzioni stanno nei .lproj (ora solo inglese).
    defaultLocalization: "it",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .executable(name: "OmniTools", targets: ["OmniTools"]),
        // Il motore comune, usato anche dall'app per iPhone (cartella iOS/).
        .library(name: "UtilityCore", targets: ["UtilityCore"]),
    ],
    targets: [
        // Logica pura (scansione, regole, duplicati, pulizia): niente interfaccia, testabile.
        // Resources/ contiene solo le traduzioni (it.lproj, en.lproj): si leggono con L(), bundle .module.
        .target(name: "UtilityCore", resources: [.process("Resources")]),
        // App con finestra (SwiftUI).
        .executableTarget(name: "OmniTools", dependencies: ["UtilityCore"],
                          resources: [.process("Resources")]),
        .testTarget(name: "UtilityCoreTests", dependencies: ["UtilityCore"]),
    ]
)
