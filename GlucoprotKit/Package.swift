// swift-tools-version: 5.9

// Écrans et données de Glucoprot (repas, protéines, suivi), intégrés à l'app Loop.
// Le calcul et l'envoi du bolus restent ceux de Loop : voir GlucoprotLoopBridge.

import PackageDescription

let package = Package(
    name: "GlucoprotKit",
    defaultLocalization: "fr",
    platforms: [
        .iOS("17.0")
    ],
    products: [
        .library(name: "GlucoprotKit", targets: ["GlucoprotKit"])
    ],
    dependencies: [
        // Archivage chiffré (V106, lot G) : paquet indépendant de LoopKit et du calcul des doses, rangé dans ce
        // dossier pour suivre GlucoprotKit partout où il est copié (banc de pile, publication).
        .package(path: "GlucoprotArchive")
    ],
    targets: [
        // Catalogue des aliments frais (Ciqual), cherché par FreshFoods.catalogURL().
        // Options du compilateur : Xcode 26.6 (Mac de développement, Xcode 27 impossible) abandonne sinon les longues vues SwiftUI.
        .target(name: "GlucoprotKit", dependencies: [.product(name: "GlucoprotArchive", package: "GlucoprotArchive")],
                resources: [.copy("ciqual-frais.json"), .copy("default-foods.json")],
                swiftSettings: [.unsafeFlags(["-Xfrontend", "-enable-constraint-solver-performance-hacks",
                                              "-Xfrontend", "-solver-memory-threshold=2000000000",
                                             "-Xfrontend", "-solver-expression-time-threshold=600"])]),
        .testTarget(name: "GlucoprotKitTests", dependencies: ["GlucoprotKit"], path: "Tests/GlucoprotKitTests")
    ]
)
