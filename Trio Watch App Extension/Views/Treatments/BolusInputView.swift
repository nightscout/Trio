
import Foundation
import SwiftUI

// MARK: - Carbs Input View

struct CarbsInputView: View {
    @Binding var navigationPath: NavigationPath

    @State private var carbsAmount: Double = 0
    @State private var fatAmount: Double = 0
    @State private var proteinAmount: Double = 0

    @State private var selectedMealPreset: MealPresetWatch? = nil

    @State private var editingAmount: AmountField? = nil
    @State private var manualEntry: String = ""

    @FocusState private var focusedAmount: AmountField?

    enum AmountField: String, Identifiable, Hashable {
        case carbs
        case fat
        case protein

        var id: String { rawValue }

        var title: String {
            switch self {
            case .carbs: return "Carbohydrates"
            case .fat: return "Fat"
            case .protein: return "Protein"
            }
        }
    }

    let state: WatchState
    let continueToBolus: Bool

    private var effectiveCarbsLimit: Double {
        NSDecimalNumber(decimal: state.maxCarbs).doubleValue
    }

    private var effectiveFatLimit: Double {
        NSDecimalNumber(decimal: state.maxFat).doubleValue
    }

    private var effectiveProteinLimit: Double {
        NSDecimalNumber(decimal: state.maxProtein).doubleValue
    }

    private var trioBackgroundColor = LinearGradient(
        gradient: Gradient(colors: [
            Color.bgDarkBlue,
            Color.bgDarkerDarkBlue
        ]),
        startPoint: .top,
        endPoint: .bottom
    )

    var body: some View {
        VStack(spacing: 8) {

            // MARK: - Saved Meal Presets

            Menu {
                if state.mealPresets.isEmpty {
                    Text("No saved meals received")
                } else {
                    ForEach(
                        Array(state.mealPresets.enumerated()),
                        id: \.offset
                    ) { _, preset in
                        Button(preset.dish) {
                            selectedMealPreset = preset

                            carbsAmount = min(
                                NSDecimalNumber(decimal: preset.carbs).doubleValue,
                                effectiveCarbsLimit
                            )

                            fatAmount = min(
                                NSDecimalNumber(decimal: preset.fat).doubleValue,
                                effectiveFatLimit
                            )

                            proteinAmount = min(
                                NSDecimalNumber(decimal: preset.protein).doubleValue,
                                effectiveProteinLimit
                            )

                            state.markEntryEdited()
                        }
                    }
                }
            } label: {
                Label(
                    selectedMealPreset?.dish ?? "Select Saved Meal",
                    systemImage: "fork.knife"
                )
            }
            .tint(.orange)

            // MARK: - Carbohydrates

            amountRow(
                title: "Carbohydrates",
                field: .carbs,
                amount: $carbsAmount,
                limit: effectiveCarbsLimit,
                step: 5
            )

            // MARK: - Fat

            amountRow(
                title: "Fat",
                field: .fat,
                amount: $fatAmount,
                limit: effectiveFatLimit,
                step: 5
            )

            // MARK: - Protein

            amountRow(
                title: "Protein",
                field: .protein,
                amount: $proteinAmount,
                limit: effectiveProteinLimit,
                step: 5
            )

            Spacer()

            if carbsAmount >= effectiveCarbsLimit && carbsAmount > 0 {
                Text("Carbs Limit Reached!")
                    .font(.footnote)
                    .foregroundColor(.loopRed)
            }

            // MARK: - Continue / Log Carbs

            Button(
                continueToBolus
                    ? String(localized: "Proceed")
                    : String(localized: "Log Carbs")
            ) {
                let carbs = Int(min(carbsAmount, effectiveCarbsLimit))
                let fat = Int(min(fatAmount, effectiveFatLimit))
                let protein = Int(min(proteinAmount, effectiveProteinLimit))

                if continueToBolus {
                    state.carbsAmount = carbs
                    state.fatAmount = fat
                    state.proteinAmount = protein

                    navigationPath.append(
                        NavigationDestinations.bolusInput
                    )
                } else {
                    state.sendMealEntry(
                        carbs: carbs,
                        fat: fat,
                        protein: protein
                    )

                    navigationPath.append(
                        NavigationDestinations.acknowledgmentPending
                    )
                }
            }
            .buttonStyle(.bordered)
            .tint(.orange)
            .disabled(
                !(carbsAmount > 0 ||
                  fatAmount > 0 ||
                  proteinAmount > 0) ||
                carbsAmount > effectiveCarbsLimit ||
                fatAmount > effectiveFatLimit ||
                proteinAmount > effectiveProteinLimit
            )
        }
        .padding(.vertical, 6)
        .background(trioBackgroundColor)

        // MARK: - Entry Tracking

        .onAppear {
            state.markEntryEdited()
        }
        .onChange(of: carbsAmount) { state.markEntryEdited() }
        .onChange(of: fatAmount) { state.markEntryEdited() }
        .onChange(of: proteinAmount) { state.markEntryEdited() }

        // MARK: - Manual Number Entry

        .sheet(item: $editingAmount) { field in
            NavigationStack {
                Form {
                    Section(field.title) {
                        TextField(
                            "Enter grams",
                            text: $manualEntry
                        )
                    }
                }
                .navigationTitle("Enter Amount")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            editingAmount = nil
                        }
                    }

                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            if let value = Double(manualEntry),
                               value.isFinite,
                               value >= 0 {
                                switch field {
                                case .carbs:
                                    carbsAmount = min(
                                        value,
                                        effectiveCarbsLimit
                                    )

                                case .fat:
                                    fatAmount = min(
                                        value,
                                        effectiveFatLimit
                                    )

                                case .protein:
                                    proteinAmount = min(
                                        value,
                                        effectiveProteinLimit
                                    )
                                }
                            }

                            editingAmount = nil
                        }
                    }
                }
            }
        }

        // MARK: - Toolbar

        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Image(systemName: "fork.knife")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 14, height: 14)
                    .padding()
                    .background(Color.orange)
                    .foregroundStyle(.white)
                    .clipShape(Circle())
            }
        }
    }

    // MARK: - Amount Row

    private func amountRow(
        title: String,
        field: AmountField,
        amount: Binding<Double>,
        limit: Double,
        step: Double
    ) -> some View {
        VStack(spacing: 2) {
            HStack {
                // Minus button

                Button {
                    amount.wrappedValue = max(
                        0,
                        amount.wrappedValue - step
                    )
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.title3)
                        .foregroundColor(.orange)
                }
                .buttonStyle(.borderless)
                .disabled(amount.wrappedValue <= 0)

                Spacer()

                // Amount display - tap to enter a number

                Text(String(format: "%.0f g", amount.wrappedValue))
                    .font(.system(.title3, design: .rounded))
                    .fontWeight(.bold)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        manualEntry = String(
                            format: "%.0f",
                            amount.wrappedValue
                        )
                        editingAmount = field
                    }
                    .focusable(true)
                    .focused($focusedAmount, equals: field)
                    .digitalCrownRotation(
                        amount,
                        from: 0,
                        through: limit,
                        by: 1,
                        sensitivity: .medium,
                        isContinuous: false,
                        isHapticFeedbackEnabled: true
                    )

                Spacer()

                // Plus button

                Button {
                    amount.wrappedValue = min(
                        limit,
                        amount.wrappedValue + step
                    )
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                        .foregroundColor(.orange)
                }
                .buttonStyle(.borderless)
                .disabled(amount.wrappedValue >= limit)
            }
            .padding(.horizontal)

            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}
