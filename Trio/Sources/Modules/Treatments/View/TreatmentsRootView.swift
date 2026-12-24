import Charts
import CoreData
import LoopKit
import LoopKitUI
import SwiftUI
import Swinject

extension Treatments {
    struct RootView: BaseView {
        enum FocusedField {
            case carbs
            case fat
            case protein
            case note
            case bolus
        }

        @FocusState private var focusedField: FocusedField?
        @ScaledMetric(relativeTo: .body) private var nutrientInputSize: CGFloat = 19

        let resolver: Resolver

        @State var state = StateModel()

        @State private var showPresetSheet = false
        @State private var autofocus: Bool = true
        @State private var calculatorDetent = PresentationDetent.large
        @State private var pushed: Bool = false
        @State private var debounce: DispatchWorkItem?
        @State private var showFatProteinOrderBanner = false

        /// Check whether the on-screen keyboard is currently up.
        @State private var isKeyboardVisible = false

        /// Que scroll target
        @State private var pendingScrollTarget: FocusedField?

        private enum Config {
            static let dividerHeight: CGFloat = 2
            static let spacing: CGFloat = 3
        }

        @Environment(\.colorScheme) var colorScheme
        @Environment(AppState.self) var appState

        private var formatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumIntegerDigits = 2
            formatter.maximumFractionDigits = 3
            return formatter
        }

        private var bolusProgressFormatter: NumberFormatter {
            let fractionDigits: Int = switch state.settingsManager.preferences.bolusIncrement {
            case 0.1: 1
            case 0.025: 3
            default: 2
            }

            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.minimum = 0
            formatter.maximumFractionDigits = fractionDigits
            formatter.minimumFractionDigits = fractionDigits
            formatter.allowsFloats = true
            formatter.roundingIncrement = Double(state.settingsManager.preferences.bolusIncrement) as NSNumber
            return formatter
        }

        private var mealFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumIntegerDigits = 3
            formatter.maximumFractionDigits = 0
            return formatter
        }

        /// Handles macro input (carb, fat, protein) in a debounced fashion.
        func handleDebouncedInput() {
            debounce?.cancel()
            debounce = DispatchWorkItem { [self] in
                Task {
                    await state.updateForecasts()
                    state.insulinCalculated = await state.calculateInsulin()
                }
            }
            if let debounce = debounce {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: debounce)
            }
        }

        @ViewBuilder private func proteinAndFat() -> some View {
            HStack {
                HStack {
                    Text("Fat").font(.body).accessibilityHidden(true)
                    TextFieldWithToolBar(
                        text: $state.fat,
                        placeholder: "0",
                        keyboardType: .numberPad,
                        numberFormatter: mealFormatter,
                        showArrows: true,
                        previousTextField: { focusedField = previousField(from: .fat) },
                        nextTextField: { focusedField = nextField(from: .fat) },
                        unitsText: String(localized: "g", comment: "Units for carbs"),
                        spokenLabel: String(localized: "Fat"),
                        cursorStartsAtEnd: true
                    )
                    .focused($focusedField, equals: .fat)
                }
                .modifier(EntryFieldAccessibility(
                    name: String(localized: "Fat"),
                    amount: state.fat,
                    isEditing: focusedField == .fat,
                    leading: 20,
                    trailing: 13,
                    edit: { focusedField = .fat }
                ))
                .onTapGesture { focusedField = .fat }

                Divider().foregroundStyle(.primary).fontWeight(.bold).frame(width: 10)

                HStack {
                    Text("Protein").font(.body).accessibilityHidden(true)
                    TextFieldWithToolBar(
                        text: $state.protein,
                        placeholder: "0",
                        keyboardType: .numberPad,
                        numberFormatter: mealFormatter,
                        showArrows: true,
                        previousTextField: { focusedField = previousField(from: .protein) },
                        nextTextField: { focusedField = nextField(from: .protein) },
                        unitsText: String(localized: "g", comment: "Units for carbs"),
                        spokenLabel: String(localized: "Protein"),
                        cursorStartsAtEnd: true
                    )
                    .focused($focusedField, equals: .protein)
                }
                .modifier(EntryFieldAccessibility(
                    name: String(localized: "Protein"),
                    amount: state.protein,
                    isEditing: focusedField == .protein,
                    leading: 13,
                    trailing: 20,
                    edit: { focusedField = .protein }
                ))
                .onTapGesture { focusedField = .protein }
            }
            .font(.system(size: nutrientInputSize))
        }

        private var reminderMinutesBinding: Binding<Int> {
            Binding(
                get: { min(max(Int(state.mealTimeReminderMinutes), 0), 60) },
                set: { state.mealTimeReminderMinutes = Decimal($0) }
            )
        }

        /// Checking the box arms the reminder at the first preset; unchecking it is the "off"
        /// state (minutes = 0), which all the downstream scheduling logic keys off.
        private var remindMeToEatBinding: Binding<Bool> {
            Binding(
                get: { state.mealTimeReminderMinutes > 0 },
                set: { isOn in
                    if isOn, state.mealTimeReminderMinutes <= 0 {
                        state.mealTimeReminderMinutes = state.mealTimeReminderPresets.first ?? 15
                    } else if !isOn {
                        state.mealTimeReminderMinutes = 0
                    }
                }
            )
        }

        /// "Remind Me to Eat" row: a checkbox that reveals preset buttons (the values configured
        /// in settings) on the left and a minutes wheel for fine control on the right.
        /// The checkbox starts unchecked every time the calculator opens.
        @ViewBuilder private func mealTimeReminderRow() -> some View {
            HStack {
                Text("Remind Me to Eat")
                Spacer()
                Toggle("", isOn: remindMeToEatBinding).toggleStyle(CheckboxToggleStyle())
            }
            .onChange(of: state.mealTimeReminderMinutes) {
                // Ask for the alarm permission only when the user actually arms a reminder.
                if state.mealTimeReminderMinutes > 0 {
                    Task { await state.mealTimeReminderService.requestAuthorization() }
                }
            }

            if state.mealTimeReminderMinutes > 0 {
                HStack(alignment: .center, spacing: 12) {
                    VStack(spacing: 8) {
                        ForEach(state.mealTimeReminderPresets, id: \.self) { preset in
                            reminderPresetPill(
                                minutes: Int(preset),
                                label: "\(Int(preset)) " +
                                    String(localized: "min", comment: "Units for meal-time reminder lead time")
                            )
                        }
                    }

                    Picker(
                        selection: reminderMinutesBinding,
                        label: Text("Remind Me to Eat")
                    ) {
                        ForEach(1 ... 60, id: \.self) { minute in
                            Text("\(minute) " + String(localized: "min", comment: "Units for meal-time reminder lead time"))
                                .tag(minute)
                        }
                    }
                    .pickerStyle(.wheel)
                    .frame(maxWidth: .infinity)
                    .clipped()
                }
            }
        }

        private func reminderPresetPill(minutes: Int, label: String) -> some View {
            let isSelected = Int(state.mealTimeReminderMinutes) == minutes

            return Button {
                state.mealTimeReminderMinutes = Decimal(minutes)
            } label: {
                Text(label)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
                    .frame(minWidth: 72, minHeight: 36)
                    .background(isSelected ? Color.accentColor : Color(.secondarySystemFill))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                        }
                    }
            }
            .buttonStyle(.plain)
            .animation(.easeInOut(duration: 0.15), value: isSelected)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        }

        @ViewBuilder private func carbsTextField() -> some View {
            HStack {
                Text("Carbs").font(.body).accessibilityHidden(true)
                Spacer()
                TextFieldWithToolBar(
                    text: $state.carbs,
                    placeholder: "0",
                    keyboardType: .numberPad,
                    numberFormatter: mealFormatter,
                    showArrows: true,
                    previousTextField: { focusedField = previousField(from: .carbs) },
                    nextTextField: { focusedField = nextField(from: .carbs) },
                    unitsText: String(localized: "g", comment: "Units for carbs"),
                    spokenLabel: String(localized: "Carbs"),
                    cursorStartsAtEnd: true
                )
                .focused($focusedField, equals: .carbs)
                .onChange(of: state.carbs) {
                    handleDebouncedInput()
                }
            }
            .font(.system(size: nutrientInputSize))
            .modifier(EntryFieldAccessibility(
                name: String(localized: "Carbs"),
                amount: state.carbs,
                isEditing: focusedField == .carbs,
                leading: 20,
                trailing: 20,
                edit: { focusedField = .carbs }
            ))
            .onTapGesture { focusedField = .carbs }
        }

        private static let noteMaxLength = 25

        @ViewBuilder private func noteTextField() -> some View {
            HStack {
                Image(systemName: "square.and.pencil")
                    .accessibilityHidden(true)
                // a SwiftUI field, not TextFieldWithToolBarString, so the note joins the focus navigation
                TextField(String(localized: "Note..."), text: $state.note)
                    .focused($focusedField, equals: .note)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onChange(of: state.note) { _, note in
                        if note.count > Self.noteMaxLength { state.note = String(note.prefix(Self.noteMaxLength)) }
                    }
                    .toolbar {
                        if focusedField == .note {
                            ToolbarItemGroup(placement: .keyboard) {
                                Button { state.note = "" } label: { Image(systemName: "trash") }
                                    .accessibilityLabel(Text("Clear"))
                                Button { focusedField = previousField(from: .note) } label: {
                                    Image(systemName: "chevron.up")
                                }
                                .accessibilityLabel(Text("Previous field"))
                                Button { focusedField = nextField(from: .note) } label: {
                                    Image(systemName: "chevron.down")
                                }
                                .accessibilityLabel(Text("Next field"))
                                Spacer()
                                Button { focusedField = nil } label: {
                                    Image(systemName: "keyboard.chevron.compact.down")
                                }
                                .accessibilityLabel(Text("Dismiss keyboard"))
                            }
                        }
                    }
            }
            .contentShape(Rectangle())
            .onTapGesture { focusedField = .note }
        }

        /// Determines the next field to focus on based on the current focused field.
        private func nextField(from current: FocusedField) -> FocusedField? {
            // If fat/protein fields are hidden, skip them in navigation
            let showFPU = state.useFPUconversion
            let hasBolusField = !state.isAfrezzaEntry

            switch current {
            case .fat:
                return .protein
            case .protein:
                return .note
            case .carbs:
                return showFPU ? .fat : .note
            case .note:
                return hasBolusField ? .bolus : .carbs
            case .bolus:
                return .carbs
            }
        }

        /// Determines the previous field to focus on based on the current focused field.
        private func previousField(from current: FocusedField) -> FocusedField? {
            let showFPU = state.useFPUconversion
            let hasBolusField = !state.isAfrezzaEntry

            switch current {
            case .fat:
                return .carbs
            case .protein:
                return .fat
            case .carbs:
                return hasBolusField ? .bolus : .note
            case .note:
                return showFPU ? .protein : .carbs
            case .bolus:
                return .note
            }
        }

        /// Scrolls the currently focused input row so it stays visible above the on-screen keyboard.
        private func scrollFocusedFieldIntoView(_ field: FocusedField?, proxy: ScrollViewProxy) {
            guard let field else {
                // drop any queued target so it can't be acted on later by an unrelated keyboard appearance.
                pendingScrollTarget = nil
                return
            }

            // Fat and Protein share a single row, which is tagged with `.fat`.
            let targetID: FocusedField = (field == .protein) ? .fat : field

            if isKeyboardVisible {
                // The keyboard is already on screen (e.g. the user is tabbing between fields with the
                // arrow buttons) - there's no animation to wait for, so scroll right away.
                withAnimation {
                    proxy.scrollTo(targetID, anchor: .center)
                }
            } else {
                // Queue the target
                pendingScrollTarget = targetID
            }
        }

        /// Performs the scroll queued by `scrollFocusedFieldIntoView`
        private func handleKeyboardWillShow(_ notification: Notification, proxy: ScrollViewProxy) {
            isKeyboardVisible = true

            guard let target = pendingScrollTarget else { return }
            pendingScrollTarget = nil

            // Confirm queued target is still in focus
            let currentTarget: FocusedField? = focusedField.map { $0 == .protein ? .fat : $0 }
            guard currentTarget == target else { return }

            let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
            withAnimation(.easeInOut(duration: duration)) {
                proxy.scrollTo(target, anchor: .center)
            }
        }

        /// Own view for Reduced Bolus / Super Bolus toggles, the recommendation readout and the Bolus field
        @ViewBuilder private var bolusSection: some View {
            // the recommendation and its modifiers are subcutaneous units; they do not apply to Afrezza
            if !state.isAfrezzaEntry, state.fattyMeals || state.sweetMeals {
                HStack(spacing: 10) {
                    if state.fattyMeals {
                        Toggle(isOn: $state.useFattyMealCorrectionFactor) {
                            Text("Reduced Bolus")
                        }
                        .toggleStyle(RadioButtonToggleStyle())
                        .font(.footnote)
                        .onChange(of: state.useFattyMealCorrectionFactor) {
                            Task {
                                state.insulinCalculated = await state.calculateInsulin()
                                if state.useFattyMealCorrectionFactor {
                                    state.useSuperBolus = false
                                }
                            }
                        }
                    }
                    if state.sweetMeals {
                        Toggle(isOn: $state.useSuperBolus) {
                            Text("Super Bolus")
                        }
                        .toggleStyle(RadioButtonToggleStyle())
                        .font(.footnote)
                        .onChange(of: state.useSuperBolus) {
                            Task {
                                state.insulinCalculated = await state.calculateInsulin()
                                if state.useSuperBolus {
                                    state.useFattyMealCorrectionFactor = false
                                }
                            }
                        }
                    }
                }
            }

            if !state.isAfrezzaEntry {
                HStack {
                    HStack {
                        Text("Recommendation")
                        Button(action: {
                            state.showInfo.toggle()
                        }, label: {
                            Image(systemName: "info.circle")
                        })
                            .foregroundStyle(.blue)
                            .buttonStyle(PlainButtonStyle())
                            .accessibilityLabel(Text("About the recommendation"))
                    }
                    Spacer()
                    Button {
                        state.amount = state.insulinCalculated
                    } label: {
                        HStack {
                            Text(state.insulinCalculated.formatted(.insulin))

                            Text(
                                String(
                                    localized:
                                    " U",
                                    comment: "Unit in number of units delivered (keep the space character!)"
                                )
                            ).foregroundColor(.secondary)
                        }
                    }
                    .disabled(state.insulinCalculated == 0 || state.amount == state.insulinCalculated)
                    .buttonStyle(.bordered).padding(.trailing, -10)
                    .accessibilityLabel(Text(
                        "Use recommended bolus, "
                            + state.insulinCalculated.formatted(.insulin)
                            + " " + String(localized: "units", comment: "Insulin units, spoken")
                    ))
                    .accessibilityHint(Text("Copies the recommended amount into the bolus field"))
                }

                HStack {
                    Text("Bolus")
                    Spacer()
                    TextFieldWithToolBar(
                        text: $state.amount,
                        placeholder: "0",
                        textColor: colorScheme == .dark ? .white : .blue,
                        maxLength: 5,
                        numberFormatter: formatter,
                        showArrows: true,
                        previousTextField: { focusedField = previousField(from: .bolus) },
                        nextTextField: { focusedField = nextField(from: .bolus) },
                        unitsText: String(localized: "U", comment: "Units for bolus amount")
                    ).focused($focusedField, equals: .bolus)
                        .onChange(of: state.amount) {
                            Task {
                                await state.updateForecasts()
                            }
                        }
                }
                .id(FocusedField.bolus)
            }

            if state.mealTimeReminderEnabled {
                mealTimeReminderRow()
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    Text("External Insulin").fixedSize()
                    Spacer(minLength: 0)
                    if state.externalInsulin {
                        externalInsulinPicker.fixedSize()
                    }
                    externalInsulinToggle
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 16) {
                        Text("External Insulin")
                        Spacer(minLength: 0)
                        externalInsulinToggle
                    }
                    if state.externalInsulin {
                        externalInsulinPicker.fixedSize()
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 44)
            .animation(.default, value: state.externalInsulin)
            .onChange(of: state.isAfrezzaEntry) {
                Task { await state.updateForecasts() }
            }

            if state.isAfrezzaEntry {
                afrezzaDoseRows
            }
        }

        private var externalInsulinToggle: some View {
            Toggle("", isOn: $state.externalInsulin).toggleStyle(CheckboxToggleStyle())
                .accessibilityLabel(Text("External Insulin"))
        }

        private var externalInsulinPicker: some View {
            Picker("Insulin", selection: $state.externalInsulinType) {
                if state.externalInsulinType == nil {
                    Text("Select").tag(InsulinType?.none)
                }
                ForEach(Treatments.StateModel.externalInsulinTypes, id: \.self) { type in
                    Text(type.brandName).tag(InsulinType?.some(type))
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .accessibilityLabel(Text("Insulin"))
        }

        @ViewBuilder private var afrezzaDoseRows: some View {
            let dose = "\(state.amount.formatted(.insulin)) U"
            Stepper(
                onIncrement: { state.amount += Treatments.StateModel.afrezzaDoseStep },
                onDecrement: state.amount > Treatments.StateModel.afrezzaDoseStep
                    ? { state.amount -= Treatments.StateModel.afrezzaDoseStep } : nil
            ) {
                LabeledContent("Dose") { Text(dose) }
            }
            .accessibilityLabel(Text("Dose, \(InsulinType.afrezza.brandName)"))
            .accessibilityValue(Text("\(state.amount.formatted(.insulin)) units"))
            .onChange(of: state.amount) {
                Task { await state.updateForecasts() }
            }

            LabeledContent("Counts as insulin on board") {
                Text("\(state.countedExternalAmount.formatted(.insulin)) U")
            }

            if state.shouldWarnAboutLargeAfrezzaDose {
                let maxModelledDose = Treatments.StateModel.afrezzaMaxModelledDose.formatted(.insulin)
                Label(
                    "Above \(maxModelledDose) U, Trio cannot estimate well how long Afrezza stays active. Insulin on board may read too low.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.footnote)
            }
        }

        var body: some View {
            ZStack(alignment: .center) {
                VStack {
                    ScrollViewReader { proxy in
                        List {
                            Section {
                                ForecastChart(state: state)
                                    // fixed insets: iOS 26 grew the default row insets, which doubled the space around the chart
                                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                            }.listRowBackground(Color.chart)

                            Section {
                                carbsTextField()
                                    .id(FocusedField.carbs)

                                if state.useFPUconversion {
                                    proteinAndFat()
                                        .id(FocusedField.fat)

                                    if showFatProteinOrderBanner {
                                        HStack {
                                            Image(systemName: "arrow.left.arrow.right")
                                            Text("The order of Fat and Protein inputs has changed.").font(.callout)
                                            Spacer()
                                            Button {
                                                PropertyPersistentFlags.shared.hasSeenFatProteinOrderChange = true
                                                withAnimation { showFatProteinOrderBanner = false }
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityLabel(Text("Dismiss"))
                                        }
                                        .listRowBackground(Color.orange.opacity(0.75))
                                        .transition(.opacity)
                                    }
                                }

                                // Time
                                HStack {
                                    // Semi-hacky workaround to make sure the List renders the horizontal divider properly between the `Time` and `Note` rows within the Section
                                    HStack {
                                        Text("")
                                        Image(systemName: "clock").padding(.leading, -7)
                                    }

                                    Spacer()
                                    if !pushed {
                                        Button {
                                            pushed = true
                                        } label: { Text("Now") }.buttonStyle(.borderless).foregroundColor(.secondary)
                                            .padding(.trailing, 5)
                                    } else {
                                        Button { state.date = state.date.addingTimeInterval(-15.minutes.timeInterval) }
                                        label: { Image(systemName: "minus.circle") }.tint(.blue).buttonStyle(.borderless)
                                            .accessibilityLabel(Text("15 minutes earlier"))

                                        DatePicker(
                                            "Time",
                                            selection: $state.date,
                                            displayedComponents: [.hourAndMinute]
                                        ).controlSize(.mini)
                                            .labelsHidden()
                                            .onChange(of: state.date) { _, _ in
                                                // Trigger simulation when date changes to update forecasts for backdated carbs
                                                Task {
                                                    // `updateForecasts()` does update the `simulatedDetermination` of type `Determination?` var on the main thread, so I can use this to pass its cob value into the bolus calc manager
                                                    await state.updateForecasts()
                                                    state.insulinCalculated = await state.calculateInsulin()
                                                }
                                            }
                                        Button {
                                            state.date = state.date.addingTimeInterval(15.minutes.timeInterval)
                                        }
                                        label: { Image(systemName: "plus.circle") }.tint(.blue).buttonStyle(.borderless)
                                            .accessibilityLabel(Text("15 minutes later"))
                                    }
                                }

                                // Notes
                                noteTextField()
                                    .id(FocusedField.note)
                            }.listRowBackground(Color.chart)

                            Section {
                                bolusSection
                            }.listRowBackground(Color.chart)

                            treatmentButton
                        }
                        .listSectionSpacing(sectionSpacing)
                        .contentMargins(.top, 8, for: .scrollContent)
                        .onChange(of: focusedField) { _, newValue in
                            scrollFocusedFieldIntoView(newValue, proxy: proxy)
                        }
                        .onReceive(
                            Foundation.NotificationCenter.default
                                .publisher(for: UIResponder.keyboardWillShowNotification)
                        ) { notification in
                            handleKeyboardWillShow(notification, proxy: proxy)
                        }
                        .onReceive(
                            Foundation.NotificationCenter.default
                                .publisher(for: UIResponder.keyboardWillHideNotification)
                        ) { _ in
                            isKeyboardVisible = false
                            // Belt-and-suspenders alongside the staleness check in handleKeyboardWillShow:
                            // if the keyboard went away before a queued target was ever consumed, drop it.
                            pendingScrollTarget = nil
                        }
                    }
                }
                .blur(radius: state.isAwaitingDeterminationResult ? 5 : 0)

                if state.isAwaitingDeterminationResult {
                    CustomProgressView(text: progressText.displayName)
                }
            }
            // The list keeps its safe area: ignoring it put the first row under the navigation bar.
            .scrollContentBackground(.hidden).background(appState.trioBackgroundColor(for: colorScheme).ignoresSafeArea())
            .blur(radius: state.showInfo ? 3 : 0)
            .navigationTitle("Treatments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(content: {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        state.hideModal()
                    } label: {
                        Text("Close")
                    }
                }
                if state.displayPresets {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: {
                            showPresetSheet = true
                        }, label: {
                            HStack {
                                Text("Presets")
                                Image(systemName: "plus")
                            }
                        })
                    }
                }
            })
            .onAppear {
                configureView {
                    state.isActive = true
                    Task { @MainActor in
                        state.insulinCalculated = await state.calculateInsulin()
                    }

                    if PropertyPersistentFlags.shared.hasSeenFatProteinOrderChange != true {
                        showFatProteinOrderBanner = true
                    }
                }
            }
            .onDisappear {
                state.isActive = false
                state.addButtonPressed = false

                // Cancel all Combine subscriptions and unregister State from broadcaster
                state.cleanupTreatmentState()
            }
            .sheet(isPresented: $state.showInfo) {
                PopupView(state: state)
            }
            .sheet(isPresented: $showPresetSheet, onDismiss: {
                showPresetSheet = false
            }) {
                MealPresetView(state: state)
            }
            .alert("Error while processing Treatment", isPresented: $state.showDeterminationFailureAlert) {
                Button("OK", role: .cancel) {
                    state.hideModal()
                }
            } message: {
                Text("\(state.determinationFailureMessage)")
            }
        }

        var progressText: ProgressText {
            switch (state.amount > 0, state.carbs > 0) {
            case (true, true):
                return .updatingIOBandCOB
            case (false, true):
                return .updatingCOB
            case (true, false):
                return .updatingIOB
            default:
                return .updatingTreatments
            }
        }

        @State private var showConfirmDialogForBolusing = false

        private var bolusWarning: (shouldConfirm: Bool, warningMessage: String, color: Color) {
            let isGlucoseVeryLow = state.currentBG < 54
            let isForecastVeryLow = state.minPredBG < 54

            // Only warn when enacting a bolus via pump
            guard !state.externalInsulin, state.amount > 0 else {
                return (false, "", .primary)
            }

            let warningMessage = isGlucoseVeryLow ? String(localized: "Glucose is very low.") :
                isForecastVeryLow ? String(localized: "Glucose forecast is very low.") :
                ""

            let warningColor: Color = isGlucoseVeryLow ? .red : colorScheme == .dark ? .orange : .accentColor

            let shouldConfirm = state.confirmBolus && (isGlucoseVeryLow || isForecastVeryLow)

            return (shouldConfirm, warningMessage, warningColor)
        }

        var treatmentButton: some View {
            let shouldDisplayBolusProgress = bolusInProgressForEntry

            var treatmentButtonBackground = Color(.systemBlue)
            if limitExceeded {
                treatmentButtonBackground = Color(.systemRed)
            } else if disableTaskButton {
                treatmentButtonBackground = Color(.systemGray)
            }

            return Section {
                if shouldDisplayBolusProgress {
                    bolusInProgressView
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                } else {
                    Button {
                        if bolusWarning.shouldConfirm {
                            showConfirmDialogForBolusing = true
                        } else {
                            state.invokeTreatmentsTask()
                        }
                    } label: {
                        HStack {
                            taskButtonLabel
                        }
                        .font(.headline)
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .frame(minHeight: 35)
                    }
                    .disabled(disableTaskButton)
                    .listRowBackground(treatmentButtonBackground)
                    .shadow(radius: 3)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .glassActionSheet(
                        Text(bolusWarning.warningMessage + " Bolus \(state.amount.formatted(.insulin)) U?"),
                        isPresented: $showConfirmDialogForBolusing,
                        actions: [
                            GlassSheetAction(
                                verbatim: bolusWarning.warningMessage
                                    .isEmpty ? String(localized: "Enact Bolus") :
                                    String(localized: "Ignore Warning and Enact Bolus"),
                                role: bolusWarning.warningMessage.isEmpty ? nil : .destructive
                            ) {
                                state.invokeTreatmentsTask()
                            }
                        ]
                    )
                }
            } header: {
                if !bolusWarning.warningMessage.isEmpty {
                    Text(bolusWarning.warningMessage)
                        .textCase(nil)
                        .font(.subheadline)
                        .foregroundColor(bolusWarning.color)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, -22)
                }
            }
        }

        /// Card-style in-progress visualizer matching Home's `bolusView` look:
        /// insulin-tinted background, cross.vial.fill icon, "Bolusing" + "X of Y U" text,
        /// xmark.app cancel, gradient progress bar overlaid at the bottom.
        @ViewBuilder private var bolusInProgressView: some View {
            let progress = state.bolusProgress ?? 0
            let bolusTotal = state.lastPumpBolus?.bolus?.amount as Decimal?
            let bolusFraction = (bolusTotal ?? 0) * progress
            let bolusString: String = {
                guard let bolusTotal = bolusTotal else { return String(localized: "Bolus In Progress...") }
                return (bolusProgressFormatter.string(from: bolusFraction as NSNumber) ?? "0")
                    + String(localized: " of ", comment: "Bolus string partial message: 'x U of y U' in home view")
                    + bolusTotal.formatted(.insulin)
                    + String(localized: " U", comment: "Insulin unit")
            }()
            let bolusLabel = state.bolusStatus == .inProgress ? String(localized: "Bolusing") : String(localized: "Initiating…")

            ZStack {
                // background card
                RoundedRectangle(cornerRadius: 15)
                    .fill(
                        colorScheme == .dark
                            ? Color(red: 0.03921568627, green: 0.133333333, blue: 0.2156862745)
                            : Color.insulin.opacity(0.2)
                    )
                    .frame(height: 56)
                    .shadow(
                        color: colorScheme == .dark
                            ? Color(red: 0.02745098039, green: 0.1098039216, blue: 0.1411764706)
                            : Color.black.opacity(0.33),
                        radius: 3
                    )

                // bolus content
                HStack {
                    Image(systemName: "cross.vial.fill")
                        .font(.system(size: 25))

                    Spacer()

                    VStack {
                        Text(bolusLabel)
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(bolusString)
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 5)

                    Spacer()

                    if state.bolusStatus == .inProgress {
                        Button { state.cancelBolus() } label: {
                            Image(systemName: "xmark.app")
                                .font(.system(size: 25))
                        }.tint(Color.tabBar)
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Cancel bolus")
                    } else if state.bolusStatus == .initiating {
                        ProgressView()
                    }
                }
                .padding(.horizontal, 10)
                .padding(.trailing, 8)
            }
            .padding(.horizontal, 10)
            .overlay(alignment: .bottom) {
                BolusProgressBar(progress: progress)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 15))
        }

        private var taskButtonLabel: some View {
            if pumpBolusLimitExceeded {
                return Text("Max Bolus of \(state.maxBolus.formatted(.insulin)) U Exceeded")
            } else if externalBolusLimitExceeded {
                return Text("Max External Bolus of \(state.maxExternal.formatted(.insulin)) U Exceeded")
            } else if carbLimitExceeded {
                return Text("Max Carbs of \(state.maxCarbs.description) g Exceeded")
            } else if fatLimitExceeded {
                return Text("Max Fat of \(state.maxFat.description) g Exceeded")
            } else if proteinLimitExceeded {
                return Text("Max Protein of \(state.maxProtein.description) g Exceeded")
            }

            let hasInsulin = state.amount > 0
            let hasCarbs = state.carbs > 0
            let hasFatOrProtein = state.fat > 0 || state.protein > 0
            let externalInsulinString = Treatments.StateModel.externalDoseString(
                amount: state.amount,
                insulinType: state.externalInsulinType,
                shouldIncludeInsulinName: true
            )
            let bolusString = state.externalInsulin ? externalInsulinString : String(localized: "Enact Bolus")

            // Note: when a pump bolus is in progress, the row is rendered by `bolusInProgressView`
            // (Home-style card), so this label's in-progress branch is intentionally absent.

            switch (hasInsulin, hasCarbs, hasFatOrProtein) {
            case (true, true, true):
                return Text("Log Meal and \(bolusString)")
            case (true, true, false):
                return Text("Log Carbs and \(bolusString)")
            case (true, false, true):
                return Text("Log FPU and \(bolusString)")
            case (true, false, false):
                if state.externalInsulin {
                    return Text("Log \(externalInsulinString)")
                }
                return Text("Enact Bolus")
            case (false, true, true):
                return Text("Log Meal")
            case (false, true, false):
                return Text("Log Carbs")
            case (false, false, true):
                return Text("Log FPU")
            default:
                return Text(
                    state.mealTimeReminderMinutes > 0
                        ? String(localized: "Start Meal-Time Reminder")
                        : String(localized: "Continue Without Treatment")
                )
            }
        }

        private var pumpBolusLimitExceeded: Bool {
            !state.externalInsulin && state.amount > state.maxBolus
        }

        private var externalBolusLimitExceeded: Bool {
            state.externalInsulin && state.countedExternalAmount > state.maxExternal
        }

        private var carbLimitExceeded: Bool {
            state.carbs > state.maxCarbs
        }

        private var fatLimitExceeded: Bool {
            state.fat > state.maxFat
        }

        private var proteinLimitExceeded: Bool {
            state.protein > state.maxProtein
        }

        private var limitExceeded: Bool {
            pumpBolusLimitExceeded || externalBolusLimitExceeded || carbLimitExceeded || fatLimitExceeded || proteinLimitExceeded
        }

        private var bolusInProgressForEntry: Bool {
            // .initiating covers pumps that take a few seconds before reporting progress
            (state.bolusProgress != nil || state.bolusStatus == .initiating) &&
                state.amount > 0 && !state.externalInsulin
        }

        private var disableTaskButton: Bool {
            bolusInProgressForEntry || state.addButtonPressed || limitExceeded || state.shouldBlockExternalInsulinWithoutType
        }
    }

    struct DividerDouble: View {
        var body: some View {
            VStack(spacing: 2) {
                Rectangle()
                    .frame(height: 1)
                    .foregroundColor(.gray.opacity(0.65))
                Rectangle()
                    .frame(height: 1)
                    .foregroundColor(.gray.opacity(0.65))
            }
            .frame(height: 4)
            .padding(.vertical)
        }
    }

    struct DividerCustom: View {
        var body: some View {
            Rectangle()
                .frame(height: 1)
                .foregroundColor(.gray.opacity(0.65))
                .padding(.vertical)
        }
    }
}

/// The whole row is one VoiceOver element; while editing, the text field itself is.
private struct EntryFieldAccessibility: ViewModifier {
    var name: String
    var amount: Decimal
    var isEditing: Bool
    /// How far the row's card or the divider is from the content, so the element fills its part of the row.
    var leading: CGFloat
    var trailing: CGFloat
    var edit: () -> Void

    private var value: String {
        let textField = String(localized: "text field", comment: "Accessibility: spoken after the amount")
        return "\(amount.formatted()) \(UnitSpelling.spoken("g")), \(textField)"
    }

    func body(content: Content) -> some View {
        content
            .padding(EdgeInsets(top: 14, leading: leading, bottom: 14, trailing: trailing))
            .contentShape(Rectangle())
            .accessibilityElement(children: isEditing ? .contain : .ignore)
            .accessibilityLabel(Text(verbatim: isEditing ? "" : name))
            .accessibilityValue(Text(verbatim: isEditing ? "" : value))
            .accessibilityHint(Text(verbatim: isEditing ? "" : String(localized: "Double-tap to edit.")))
            .accessibilityAction { edit() }
            .padding(EdgeInsets(top: -14, leading: -leading, bottom: -14, trailing: -trailing))
    }
}
