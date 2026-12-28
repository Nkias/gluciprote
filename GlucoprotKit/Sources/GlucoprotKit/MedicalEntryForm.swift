import SwiftUI

/// Saisie d'un bilan médical (V106, lot HI). La valeur est gardée telle que rendue, dans l'unité choisie.
struct MedicalEntryForm: View {
    @Environment(\.dismiss) private var dismiss
    @State private var kind = MedicalKind.hba1c
    @State private var date = Date.now
    @State private var bound = ""
    @State private var value = ""
    @State private var secondValue = ""
    @State private var unit = MedicalKind.hba1c.units.first ?? ""
    @State private var text = ""
    @State private var source = ""
    @State private var failed = false

    var body: some View {
        Form {
            AnyView(fields)
            Section {
                Button("Enregistrer", action: save).disabled(entry == nil)
                if failed {
                    Text("L’enregistrement a échoué : rien n’a été ajouté.").foregroundStyle(Theme.warning)
                }
            } footer: {
                Text("La saisie reste sur cet iPhone. Elle n’est transmise à personne.")
            }
        }
        .themedList()
        .navigationTitle("Ajouter un bilan")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: kind) { _, new in
            unit = new.units.first ?? ""
            bound = ""
            value = ""
            secondValue = ""
            text = ""
        }
    }

    private var fields: some View {
        Section {
            Picker("Type", selection: $kind) {
                ForEach(MedicalKind.allCases) { Text($0.label).tag($0) }
            }
            DatePicker("Date", selection: $date, in: ...Date.now, displayedComponents: .date)
            if kind.isText {
                TextField(kind == .mriReport ? "Texte du compte rendu médical" : "Note", text: $text, axis: .vertical)
                    .lineLimit(3...10)
            } else {
                if kind.allowsBound {
                    Picker("Résultat rendu", selection: $bound) {
                        Text("Valeur exacte").tag("")
                        Text("Inférieur à (<)").tag("<")
                        Text("Supérieur à (>)").tag(">")
                    }
                }
                TextField(kind == .bloodPressure ? "Systolique" : "Valeur", text: $value).keyboardType(.decimalPad)
                if kind == .bloodPressure {
                    TextField("Diastolique", text: $secondValue).keyboardType(.decimalPad)
                }
                Picker("Unité", selection: $unit) {
                    ForEach(kind.units, id: \.self) { Text($0).tag($0) }
                }
            }
            TextField("Source (laboratoire, soignant, appareil)", text: $source)
        } footer: {
            Text(kind == .mriReport
                 ? "Recopie le compte rendu remis par le médecin. Gluciprote l’affiche tel quel, sans l’interpréter."
                 : "Recopie la valeur et l’unité du compte rendu. Gluciprote ne convertit rien et n’interprète rien.")
        }
    }

    private var entry: MedicalEntry? {
        MedicalEntry.make(kind: kind, date: date, now: .now, bound: bound.isEmpty ? nil : bound, value: value,
                          secondValue: secondValue, unit: unit, text: text, source: source)
    }

    private func save() {
        guard let entry else { return }
        do {
            try MedicalRecords.add(entry)
            dismiss()
        } catch {
            failed = true
        }
    }
}
