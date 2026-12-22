// Réglages : heures des repas (sorti de SettingsView.swift).
import SwiftUI
import ActivityKit

/// Heures des repas : une heure pour tous les jours (ou « auto », calculée d'après l'heure des bolus), puis des plages
/// pour certains jours (le week-end, ou lundi et mardi…). Servent à l'alerte du bolus et à l'îlot.
struct MealHoursSection: View {
    @Environment(Store.self) private var store
    let footer: String

    var body: some View {
        ForEach(MealSchedule.moments) { moment in
            Section {
                defaultRow(moment)
                ForEach(rules(moment)) { rule in
                    RuleRow(rule: ruleBinding(rule.id))
                }
                .onDelete { offsets in
                    let ids = Set(offsets.map { rules(moment)[$0].id })
                    store.settings.mealTimeRules.removeAll { ids.contains($0.id) }
                }
                HStack {
                    Button {
                        addRule(moment, days: [])
                    } label: {
                        Label("Jours différents", systemImage: "plus.circle")
                    }
                    Spacer()
                    if !rules(moment).contains(where: { $0.weekdays == MealTimeRule.weekend }) {
                        Button("Week-end") { addRule(moment, days: MealTimeRule.weekend) }
                    }
                }
                .buttonStyle(.borderless)
            } header: {
                Text(moment.label)
            } footer: {
                if moment == MealSchedule.moments.last {
                    Text("« Auto » : calculée d'après l'heure de tes bolus, semaine et week-end séparés. Une plage de jours l'emporte sur l'heure de tous les jours ; glisse vers la gauche pour la supprimer. \(footer)")
                }
            }
        }
    }

    @ViewBuilder
    private func defaultRow(_ moment: MealMoment) -> some View {
        HStack {
            Text("Tous les jours")
            Spacer()
            if let minutes = store.settings.mealTimes[moment.rawValue] {
                DatePicker("\(moment.label), tous les jours", selection: timeBinding(minutes) {
                    store.settings.mealTimes[moment.rawValue] = $0
                }, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                Button("Auto") { store.settings.mealTimes[moment.rawValue] = nil }
                    .buttonStyle(.borderless)
                    .font(.subheadline)
            } else {
                let auto = MealSchedule.earlyMinutes(moment, weekend: false, meals: store.meals, now: .now)
                Button {
                    store.settings.mealTimes[moment.rawValue] = auto ?? Self.defaultMinutes(moment)
                } label: {
                    Text(auto.map { "auto : \(timeLabel($0))" } ?? "auto")
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func rules(_ moment: MealMoment) -> [MealTimeRule] {
        store.settings.mealTimeRules.filter { $0.moment == moment }
    }

    private func ruleBinding(_ id: UUID) -> Binding<MealTimeRule> {
        Binding {
            store.settings.mealTimeRules.first { $0.id == id } ?? MealTimeRule(moment: .lunch, weekdays: [], minutes: 0)
        } set: { rule in
            if let index = store.settings.mealTimeRules.firstIndex(where: { $0.id == id }) { store.settings.mealTimeRules[index] = rule }
        }
    }

    /// Nouvelle plage à l'heure de tous les jours (ou calculée), sur les jours donnés : il reste à choisir les jours.
    private func addRule(_ moment: MealMoment, days: Set<Int>) {
        let weekend = days == MealTimeRule.weekend
        let minutes = store.settings.mealTimes[moment.rawValue]
            ?? MealSchedule.earlyMinutes(moment, weekend: weekend, meals: store.meals, now: .now)
            ?? Self.defaultMinutes(moment)
        store.settings.mealTimeRules.append(MealTimeRule(moment: moment, weekdays: days, minutes: minutes))
    }

    static func timeBinding(_ minutes: Int, set: @escaping (Int) -> Void) -> Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now) ?? .now
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            set((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
        }
    }

    private func timeBinding(_ minutes: Int, set: @escaping (Int) -> Void) -> Binding<Date> {
        Self.timeBinding(minutes, set: set)
    }

    private static func defaultMinutes(_ moment: MealMoment) -> Int {
        switch moment {
        case .breakfast: 7 * 60
        case .lunch: 12 * 60 + 30
        default: 20 * 60
        }
    }

    /// Une plage : les jours à cocher (L M M J V S D), puis l'heure.
    private struct RuleRow: View {
        @Binding var rule: MealTimeRule
        private static let letters = ["L", "M", "M", "J", "V", "S", "D"]

        var body: some View {
            HStack(spacing: 6) {
                ForEach(Array(MealTimeRule.weekOrder.enumerated()), id: \.offset) { index, weekday in
                    let on = rule.weekdays.contains(weekday)
                    Button {
                        if on { rule.weekdays.remove(weekday) } else { rule.weekdays.insert(weekday) }
                    } label: {
                        Text(Self.letters[index])
                            .font(.caption.bold())
                            .frame(width: 24, height: 24)
                            .background(on ? Theme.accent : Color.secondary.opacity(0.15), in: Circle())
                            .foregroundStyle(on ? Color.white : Color.primary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(rule.daysText.isEmpty ? "jour" : rule.daysText)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
                Spacer(minLength: 4)
                DatePicker("Heure", selection: MealHoursSection.timeBinding(rule.minutes) { rule.minutes = $0 },
                           displayedComponents: .hourAndMinute)
                    .labelsHidden()
            }
        }
    }
}
