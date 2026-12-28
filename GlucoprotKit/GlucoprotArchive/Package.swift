// swift-tools-version: 5.9

// Archivage chiffré incrémental de Gluciprote (V106, lot G). Module volontairement indépendant :
// ni LoopKit, ni pompe, ni calcul de dose, ni réseau. Il lit des copies des données et n'écrit que dans son dossier.
// Il est rangé dans le dossier de GlucoprotKit pour le suivre partout où ce dossier est copié, mais il se compile
// et se teste seul sur le Mac : `swift test` depuis ce dossier.

import PackageDescription

let package = Package(
    name: "GlucoprotArchive",
    platforms: [.iOS("17.0"), .macOS("13.0")],
    products: [
        .library(name: "GlucoprotArchive", targets: ["GlucoprotArchive"]),
        .executable(name: "gpar-mac", targets: ["gpar-mac"]),
    ],
    targets: [
        .target(name: "GlucoprotArchive"),
        .executableTarget(name: "gpar-mac", dependencies: ["GlucoprotArchive"]),
        .testTarget(name: "GlucoprotArchiveTests", dependencies: ["GlucoprotArchive"]),
    ]
)
