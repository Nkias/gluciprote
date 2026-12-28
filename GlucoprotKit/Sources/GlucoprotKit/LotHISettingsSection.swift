import SwiftUI

/// Les écrans de suivi du lot HI (V106), réunis pour ne toucher `SettingsView` qu'une fois. Tous sont en lecture
/// seule sur les données de traitement. Seul « Bilans médicaux » enregistre quelque chose : les saisies de la
/// personne, dans un fichier à part. Les lignes n'ont pas de valeur à droite : ces écrans n'ont pas d'état à résumer.
struct LotHISettingsSection: View {
    var body: some View {
        Section("Suivi") {
            SettingsLink(title: "Suivi 14, 30 et 90 jours", symbol: "calendar", color: Theme.accent, soft: Theme.accentSoft,
                         value: "") {
                FollowUpView()
            }
            SettingsLink(title: "Qualité des données", symbol: "checkmark.seal", color: Theme.good, soft: Theme.goodSoft,
                         value: "") {
                DataQualityView()
            }
            SettingsLink(title: "Traçabilité des heures", symbol: "clock.arrow.circlepath", color: Theme.neutral,
                         soft: Theme.neutralSoft, value: "") {
                TraceabilityView()
            }
            SettingsLink(title: "Journal d’incidents", symbol: "list.bullet.rectangle", color: Theme.warning,
                         soft: Theme.warningSoft, value: "") {
                IncidentsView()
            }
            SettingsLink(title: "Bilans médicaux", symbol: "cross.case", color: Theme.accent, soft: Theme.accentSoft,
                         value: "") {
                MedicalFollowUpView()
            }
        }
    }
}
