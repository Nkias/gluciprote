import Foundation
import os

/// Aliments par défaut, d'après les fiches du service diététique :
/// - glucides : « Guide pratique pour calculer les glucides » (insulinothérapie fonctionnelle) ;
/// - protéines : 100 g de viande ou poisson ≈ 22 g, 2 œufs ≈ 12 g, 1 laitage ou 30 g de
///   fromage ≈ 5 g, 125 g de féculents cuits ≈ 5 g ;
/// - sel : 80 g de pain, 1 viennoiserie, 50 g de jambon blanc, 20 g de jambon cru, 100 g de
///   thon ≈ 1 g ; 4 biscottes, 30 g de fromage, 50 g de sardines, 1 càs de moutarde ≈ 0,5 g ;
/// - potassium : liste des aliments très riches (fiche « Le potassium »).
/// Les poids des unités, les calories et les autres valeurs sont des moyennes indicatives
/// (table Ciqual) : calories pour 100 g (aliment au poids) ou pour 1 unité (aliment qui se compte).
///
/// Les fiches sont dans `default-foods.json`, par groupe (V103). Valeurs par portion déjà ramenées à 100 g,
/// lipides déjà calculés. Notes sur les valeurs :
/// - plats maison : portion normale de 400 g (un grand bol fait 650 g) ; soupe et bao saisis sur l'iPhone de test ;
/// - `sharedProducts` : iPhones de test. « Salade verte » : sel saisi à 18,3 g
///   (erreur de scan), remplacé par celui de la laitue (Ciqual) ;
/// - `sharedProductsIn317` : « Chou chinoi » (scan faux) remplacé par le pé-tsaï cru de Ciqual 2025 (code 20167) ;
/// - `sharedProductsIn51` : doublons écartés (« Saint Albray », carotte cuite à l'eau, pomme de terre nouvelle).
enum DefaultFoods {
    /// Groupes dans l'ordre de la liste d'origine.
    private static let groupOrder = ["homeMade", "base", "scannedProducts", "drinks",
                                     "sharedProducts", "sharedProductsIn317", "sharedProductsIn51"]

    /// Ressource absente ou illisible : liste vide, signalée. `Store` ne pose alors aucun repère « déjà ajouté »,
    /// pour que les aliments reviennent avec la version suivante.
    private static let groups: [String: [Food]] = load(resourceURL())

    static func load(_ url: URL?) -> [String: [Food]] {
        do {
            guard let url else { throw CocoaError(.fileNoSuchFile) }
            return try JSONDecoder().decode([String: [Food]].self, from: Data(contentsOf: url))
        } catch {
            Log.store.error("Aliments par défaut illisibles : \(String(describing: error), privacy: .public)")
            return [:]
        }
    }

    /// Comme `FreshFoods.catalogURL` : dans l'app, ou dans le paquet de ressources de GlucoprotKit.
    private static func resourceURL() -> URL? {
        for host in [Bundle.main, Bundle(for: ResourceToken.self)] {
            if let url = host.url(forResource: "default-foods", withExtension: "json") { return url }
            let bundles = host.urls(forResourcesWithExtension: "bundle", subdirectory: nil) ?? []
            for bundleURL in bundles {
                if let url = Bundle(url: bundleURL)?.url(forResource: "default-foods", withExtension: "json") { return url }
            }
        }
        return nil
    }

    private final class ResourceToken {}

    private static func groupNames(_ keys: String...) -> Set<String> {
        Set(keys.flatMap { groups[$0] ?? [] }.map(\.name))
    }

    static let all: [Food] = groupOrder.flatMap { groups[$0] ?? [] }

    /// Aliments ajoutés en 3.1 : proposés automatiquement une fois sur les iPhones déjà installés.
    static let addedIn31: Set<String> = groupNames("homeMade", "scannedProducts")
        .subtracting(addedIn310)

    /// Aliments ajoutés en 3.10, saisis sur l'iPhone de test : proposés une fois, comme ceux de la 3.1.
    static let addedIn310: Set<String> = [
        "Soupe de légumes (poireaux, carottes, pomme de terre)",
        "Bao (brioche vapeur farcie)",
        "Salade veggie",
    ]

    /// Boissons ajoutées en 3.14 (vins, bières, alcools, cocktails, jus, sodas) : proposées une fois.
    static let addedIn314: Set<String> = groupNames("drinks")

    /// Aliments enregistrés sur les iPhones de test : proposés une fois à tous.
    static let addedIn316: Set<String> = groupNames("sharedProducts")

    /// Aliments de l'iPhone de test au 3 novembre 2026 : proposés une fois à tous.
    static let addedIn317: Set<String> = groupNames("sharedProductsIn317")
    static let addedIn51: Set<String> = groupNames("sharedProductsIn51")

    /// 3.2 : les aliments qui se mangent cuits le disent dans leur nom (valeurs pour le poids cuit).
    static let renamedIn32: [String: String] = [
        "Légumes secs (lentilles, pois chiches, haricots…)": "Légumes secs cuits (lentilles, pois chiches, haricots…)",
        "Pommes de terre (eau, four, purée)": "Pommes de terre cuites (eau, four, purée)",
        "Quinoa": "Quinoa cuit",
        "Riz": "Riz cuit",
        "Pâtes": "Pâtes cuites",
        "Pâtes complètes": "Pâtes complètes cuites",
        "Blé": "Blé cuit",
        "Semoule": "Semoule cuite",
        "Gnocchi": "Gnocchi cuits",
        "Viande rouge ou blanche": "Viande rouge ou blanche cuite",
        "Volaille": "Volaille cuite",
        "Poisson": "Poisson cuit",
        "Œuf": "Œuf cuit",
        "Légumes verts": "Légumes verts cuits",
    ]

    /// 3.2 : produits scannés dont les valeurs sont celles du produit cru (pâtes, perles de blé).
    static let removedBarcodesIn32: Set<String> = ["8076800195057", "3600900006972"]

    /// Noms des aliments d'origine, pour reconnaître ceux ajoutés sur l'iPhone.
    static let names: Set<String> = Set(all.map { $0.name.lowercased() })

    /// Fiches de référence par code-barres, construites une fois (la correction passe à chaque enregistrement).
    private static let fixes = Dictionary(all.compactMap { food in food.barcode.map { ($0, food) } },
                                          uniquingKeysWith: { first, _ in first })

    /// Fiches fausses ou périmées déjà enregistrées sur un iPhone, corrigées à chaque lecture (les deux apps du
    /// même iPhone se relisent : une correction faite une seule fois serait défaite par l'autre). Seules les
    /// valeurs changent ; favori et dernière quantité sont gardés. Les repas enregistrés gardent leurs valeurs.
    static func corrected(_ foods: [Food]) -> [Food] {
        var seen = Set<String>()
        return foods.compactMap { food in
            var food = food
            if let barcode = food.barcode, let fix = fixes[barcode], needsFix(food, barcode: barcode) {
                food.name = fix.name
                food.category = fix.category
                food.carbs = fix.carbs
                food.protein = fix.protein
                food.salt = fix.salt
                food.kcal = fix.kcal
                food.fat = fix.fat
                food.satFat = fix.satFat
                food.fiber = fix.fiber
                food.unit = fix.unit
                food.unitGrams = fix.unitGrams
                food.servingGrams = fix.servingGrams
                food.tracking = fix.tracking
            }
            // Fiche corrigée en double d'une autre (même nom) : une seule gardée.
            return seen.insert(food.name.lowercased()).inserted ? food : nil
        }
    }

    /// Seulement les valeurs fausses connues : une fiche modifiée ensuite par l'utilisateur n'est pas touchée.
    private static func needsFix(_ food: Food, barcode: String) -> Bool {
        switch barcode {
        case "8712785501109": food.carbs > 20 || food.name == "Chou chinoi"
        case "00005081": food.salt > 5
        case "3228857001118": food.unitGrams == 50 && food.carbs == 44.7
        default: false
        }
    }
}
