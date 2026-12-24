import SwiftUI
import Swinject

/// Lets the user review, complete and confirm the therapy settings the legacy import holds, before they are stored.
struct TherapySettingsRecoveryView: View {
    enum Purpose {
        /// The settings files were read; the user confirms their values. Shown in place of the app, with no way around.
        case confirmImport
        /// The import failed; the user sets the therapy settings up again. Shown as a sheet.
        case setUpAfterFailedImport
    }

    let purpose: Purpose
    @State private var model: TherapySettingsRecoveryModel
    /// Called once the settings are stored and this view is about to go away.
    let onRecovered: () -> Void

    @State private var isConfirming = false
    @Environment(\.dismiss) private var dismiss

    init(resolver: Resolver, purpose: Purpose, onRecovered: @escaping () -> Void) {
        self.purpose = purpose
        _model = State(initialValue: TherapySettingsRecoveryModel(resolver: resolver))
        self.onRecovered = onRecovered
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    switch purpose {
                    case .confirmImport:
                        Text(
                            "Trio has read your therapy settings from the previous version. Check every schedule below and correct anything that is not what you use."
                        )
                        Label("Trio is not looping until you confirm them.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    case .setUpAfterFailedImport:
                        Text(
                            "Check every schedule below. Enter the missing ones and correct anything that is not what you use."
                        )
                    }
                }

                ForEach(TherapySettingsRecoveryModel.Kind.allCases) { kind in
                    section(kind)
                }

                Section {
                    Button {
                        isConfirming = true
                    } label: {
                        HStack {
                            Spacer()
                            if model.isSaving {
                                ProgressView()
                            } else {
                                Text("Use These Settings").bold()
                            }
                            Spacer()
                        }
                    }
                    .disabled(!model.isComplete || model.isSaving)
                }
            }
            .navigationTitle(purpose == .confirmImport ? "Review Therapy Settings" : "Set Up Therapy Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if purpose == .setUpAfterFailedImport {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .disabled(model.isSaving)
                    }
                }
            }
            .confirmationDialog("Use these therapy settings?", isPresented: $isConfirming, titleVisibility: .visible) {
                Button("Use These Settings") {
                    Task { await model.confirm() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Trio will use these settings.")
            }
            .alert(
                model.isRecovered ? "Therapy Settings Saved" : "Unable to Save",
                isPresented: Binding(
                    get: { model.errorMessage != nil },
                    set: { if !$0 { model.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {
                    if model.isRecovered { finish() }
                }
            } message: {
                Text(model.errorMessage ?? "")
            }
            .onChange(of: model.isRecovered) { _, isRecovered in
                if isRecovered, model.errorMessage == nil { finish() }
            }
            .task { await model.load() }
        }
        // Closing the sheet while saving would skip `onRecovered` and leave the error screen up
        .interactiveDismissDisabled(model.isSaving)
    }

    private func finish() {
        onRecovered()
        dismiss()
    }

    @ViewBuilder private func section(_ kind: TherapySettingsRecoveryModel.Kind) -> some View {
        Section(header: Text(kind.title)) {
            if let schedule = model.schedules[kind] {
                ForEach(schedule.items) { item in
                    HStack {
                        Text(Date(minuteOfDay: Int(item.time) / 60).formatted(.timeOfDay))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(kind.text(for: item.value, units: model.units))
                    }
                }
                Label(schedule.origin.text, systemImage: schedule.origin == .entered ? "pencil" : "tray.and.arrow.down")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Label("Missing. Enter this schedule to continue.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }

            NavigationLink(model.schedules[kind] == nil ? "Enter" : "Edit") {
                TherapySettingsRecoveryEditor(model: model, kind: kind)
            }
        }
    }
}

/// Edits one schedule. The entries count only once the user taps Done.
private struct TherapySettingsRecoveryEditor: View {
    let model: TherapySettingsRecoveryModel
    let kind: TherapySettingsRecoveryModel.Kind

    @State private var items: [TherapySettingItem]
    @Environment(\.dismiss) private var dismiss

    init(model: TherapySettingsRecoveryModel, kind: TherapySettingsRecoveryModel.Kind) {
        self.model = model
        self.kind = kind
        _items = State(initialValue: model.draft(for: kind))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.schedules[kind] == nil {
                Label(
                    "This schedule could not be recovered. The entry shown is a placeholder. Replace it with the values you use.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .foregroundStyle(.orange)
                .padding()
            }

            TherapySettingEditorView(
                items: $items,
                unit: kind.editorUnit(for: model.units),
                timeOptions: model.timeOptions(for: kind),
                valueOptions: model.valueOptions(for: kind)
            )
            .padding(.horizontal)
        }
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    model.setEntries(items, for: kind)
                    dismiss()
                }
                .disabled(items.isEmpty)
            }
        }
    }
}

private extension TherapySettingsRecoveryModel.Kind {
    var title: String {
        switch self {
        case .basal: return String(localized: "Basal Rates")
        case .carbRatio: return String(localized: "Carb Ratios")
        case .sensitivity: return String(localized: "Insulin Sensitivities")
        case .target: return String(localized: "Glucose Targets")
        }
    }

    func editorUnit(for units: GlucoseUnits) -> TherapySettingUnit {
        switch self {
        case .basal: return .unitPerHour
        case .carbRatio: return .gramPerUnit
        case .sensitivity: return units == .mgdL ? .mgdLPerUnit : .mmolLPerUnit
        case .target: return units == .mgdL ? .mgdL : .mmolL
        }
    }

    /// `value` is in mg/dL for glucose.
    func text(for value: Decimal, units: GlucoseUnits) -> String {
        switch self {
        case .basal: return value.formatted() + " " + String(localized: "U/hr")
        case .carbRatio: return value.formatted() + " " + String(localized: "g/U")
        case .sensitivity: return value.formattedISF(for: units) + " " + units.rawValue + "/" + String(localized: "U")
        case .target: return value.formatted(withUnits: units)
        }
    }
}

private extension TherapySettingsRecoveryModel.Origin {
    var text: String {
        switch self {
        case .legacyFile: return String(localized: "From the previous version")
        case .stored: return String(localized: "Saved in Trio")
        case .entered: return String(localized: "Entered by you")
        }
    }
}
