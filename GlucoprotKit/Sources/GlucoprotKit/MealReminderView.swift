import SwiftUI

struct MealReminderView: View {
    let title: String
    let meal: Date
    let choose: (Date) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var custom: Date
    @State private var choosingTime = false

    init(title: String, meal: Date, choose: @escaping (Date) -> Void) {
        self.title = title
        self.meal = meal
        self.choose = choose
        _custom = State(initialValue: max(Date(), meal).addingTimeInterval(30 * 60))
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Repas prévu à " + meal.hourMinuteText) {
                    ForEach(MealReminderPolicy.options(meal: meal, now: Date()), id: \.delay) { option in
                        Button {
                            select(option.time)
                        } label: {
                            HStack {
                                Text("Reporter de " + GlucoseTimeline.delayText(option.delay))
                                Spacer()
                                Text(option.time.hourMinuteText).monospacedDigit().bold()
                            }
                        }
                    }
                    DisclosureGroup("Choisir une heure", isExpanded: $choosingTime) {
                        DatePicker("Aujourd’hui", selection: $custom, displayedComponents: .hourAndMinute)
                            .datePickerStyle(.wheel).labelsHidden()
                        if let target = MealReminderPolicy.target(MealReminderPolicy.minutes(custom), after: meal, now: Date()) {
                            Button("Reporter à " + target.hourMinuteText) { select(target) }
                        } else {
                            Text("Choisis une heure ultérieure aujourd’hui.").foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    Text("Le report modifie l’horaire du repas. Il ne garantit pas l’arrêt d’un bolus déjà transmis à la pompe.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } } }
        }
    }

    private func select(_ date: Date) {
        dismiss()
        choose(date)
    }
}
