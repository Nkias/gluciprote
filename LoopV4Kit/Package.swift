// swift-tools-version: 5.9

// Logique du fantôme de Loop v4 : décisions simulées, jamais envoyées à la pompe.
// Ce paquet ne dépend d'aucune bibliothèque de pompe ni d'aucun accès pompe (vérifié par SeparationTests).

import PackageDescription

let package = Package(
    name: "LoopV4Kit",
    defaultLocalization: "fr",
    platforms: [
        .iOS("17.0"),
        // Pour `swift test` sur Mac (l'onglet Fantôme utilise SwiftUI et Charts).
        .macOS("14.0")
    ],
    products: [
        .library(name: "LoopV4Kit", targets: ["LoopV4Kit"]),
        // Banc d'essai des détecteurs de repas, sur le Mac seulement (outils/meal-detect/meal-detect.sh).
        .executable(name: "meal-detect-bench", targets: ["MealDetectBench"])
    ],
    targets: [
        .target(name: "LoopV4Kit"),
        .executableTarget(name: "MealDetectBench", dependencies: ["LoopV4Kit"]),
        .executableTarget(name: "MealDetectDiag", dependencies: ["LoopV4Kit"]),
        .testTarget(name: "LoopV4KitTests", dependencies: ["LoopV4Kit"], resources: [.copy("Fixtures")])
    ]
)
