import Charts
import CoreData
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
        /// Amount and unit in the Carbs, Fat and Protein rows: 19 pt, 2 above body, scaled with Dynamic Type like body.
        @ScaledMetric(relativeTo: .body) private var nutrientInputSize: CGFloat = 19

        let resolver: Resolver

        @State var state = StateModel()

        @State private var showPresetSheet = false
        @State private var autofocus: Bool = true
        @State private var calculatorDetent = PresentationDetent.large
        @State private var pushed: Bool = false
        /// Follows the note's focus inside an animation, so the time slides out instead of snapping away
        /// while the note takes the whole Time / Note row.
        @State private var noteExpanded = false
        /// Widths of the Time / Note row and of the time element in it: they decide whether the two sit side by side.
        @State private var noteRowWidth: CGFloat = 0
        @State private var timeControlsWidth: CGFloat = 0
        /// The room the note keeps next to the time; with less, the time goes under the note.
        @ScaledMetric(relativeTo: .body) private var noteMinWidth: CGFloat = 140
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
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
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
                    Text("Fat").font(.body)
                    TextFieldWithToolBar(
                        text: $state.fat,
                        placeholder: "0",
                        keyboardType: .numberPad,
                        numberFormatter: mealFormatter,
                        showArrows: true,
                        previousTextField: { focusedField = previousField(from: .fat) },
                        nextTextField: { focusedField = nextField(from: .fat) },
                        unitsText: String(localized: "g", comment: "Units for carbs")
                    )
                    .focused($focusedField, equals: .fat)
                }
                // tapping anywhere on the half, label included, focuses its field
                .contentShape(Rectangle())
                .onTapGesture { focusedField = .fat }

                Divider().foregroundStyle(.primary).fontWeight(.bold).frame(width: 10)

                HStack {
                    Text("Protein").font(.body)
                    TextFieldWithToolBar(
                        text: $state.protein,
                        placeholder: "0",
                        keyboardType: .numberPad,
                        numberFormatter: mealFormatter,
                        showArrows: true,
                        previousTextField: { focusedField = previousField(from: .protein) },
                        nextTextField: { focusedField = nextField(from: .protein) },
                        unitsText: String(localized: "g", comment: "Units for carbs")
                    )
                    .focused($focusedField, equals: .protein)
                }
                .contentShape(Rectangle())
                .onTapGesture { focusedField = .protein }
            }
            // amount and unit as in the carbs row; the labels stay body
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

        /// "External Insulin" and "Remind Me to Eat" checkboxes in one row; the reminder checkbox reveals
        /// preset buttons (the values configured in settings) on the left and a minutes wheel for fine control on the right.
        /// The checkbox starts unchecked every time the calculator opens.
        @ViewBuilder private func mealTimeReminderRow() -> some View {
            let remindToggle = Toggle(isOn: remindMeToEatBinding) { Text("Remind Me to Eat") }
                .toggleStyle(CheckboxToggleStyle())

            // Both checkboxes share one row, a vertical divider between them; with long translations or large text
            // they stack instead. At body size both labels need ~330 pt, more than a 6.1" iPhone row has (~321 pt),
            // so the one-row variant uses subheadline (~305 pt with the divider and no extra stack spacing); the
            // stacked fallback keeps body size.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    externalInsulinToggle
                    Spacer(minLength: 8)
                    Divider().frame(height: 22)
                    Spacer(minLength: 8)
                    remindToggle
                }
                .font(.subheadline)
                VStack(alignment: .leading, spacing: 12) {
                    externalInsulinToggle
                    remindToggle
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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

        /// Time and note share one row. The note starts compact next to the time; while it is being typed it
        /// takes the whole row, and the time comes back when editing ends. Where the row is too narrow for both,
        /// the time sits under the note instead.
        @ViewBuilder private func timeAndNoteRow() -> some View {
            // Side by side while the note keeps `noteMinWidth` next to the time. On narrower rows (iPhone mini
            // and SE, larger text, a custom time with its steppers) the time goes under the note, as the External
            // Insulin / Remind Me to Eat checkboxes do. AnyLayout keeps the note field's identity, so switching
            // doesn't end an edit.
            let stacked = noteRowWidth > 0 && noteMinWidth + 21 + timeControlsWidth > noteRowWidth
            let layout = stacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(spacing: 10))
            layout {
                HStack(spacing: 6) {
                    Image(systemName: "square.and.pencil")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    // A SwiftUI field rather than TextFieldWithToolBarString, so the note can join the
                    // focus navigation and get the same keyboard bar as the number fields.
                    TextField(String(localized: "Note..."), text: $state.note)
                        .focused($focusedField, equals: .note)
                        .onChange(of: state.note) { _, note in
                            if note.count > Self.noteMaxLength { state.note = String(note.prefix(Self.noteMaxLength)) }
                        }
                        // the same keyboard bar as the number fields: clear, previous / next field, dismiss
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

                if stacked {
                    // a line between them, as between the rows of the card
                    Divider()
                    // under the note there is room for both, so the time stays while the note is typed
                    timeControls
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { timeControlsWidth = $0 }
                } else if !noteExpanded {
                    Divider().frame(height: 22)

                    timeControls
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { timeControlsWidth = $0 }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { noteRowWidth = $0 }
            .animation(.snappy, value: stacked)
            .onChange(of: focusedField) { _, field in
                let expanded = field == .note
                if expanded != noteExpanded {
                    withAnimation(.snappy) { noteExpanded = expanded }
                }
            }
        }

        private static let noteMaxLength = 25

        /// A time other than the screen's opening time: the entry is backdated (or set ahead).
        /// Same test as the state model and the popup use.
        private var isCustomTime: Bool { abs(state.date.timeIntervalSince(state.defaultDate)) > 1.0 }

        /// The time element: "Now" until tapped, then −15 / time / +15. A time other than now tints the clock
        /// and puts a reset button at the end; reset goes back to the opening time and folds the element to "Now".
        /// Tapping the clock while the time is still now folds it back as well.
        @ViewBuilder private var timeControls: some View {
            HStack(spacing: 6) {
                Button {
                    if !isCustomTime { withAnimation(.snappy) { pushed.toggle() } }
                } label: {
                    Image(systemName: "clock")
                        .foregroundStyle(isCustomTime ? Color.blue : Color.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("Time"))

                if !pushed, !isCustomTime {
                    Button {
                        withAnimation(.snappy) { pushed = true }
                    } label: { Text("Now") }
                        .buttonStyle(.borderless)
                        .foregroundColor(.secondary)
                        .transition(.opacity)
                } else {
                    HStack(spacing: 4) {
                        Button { state.date = state.date.addingTimeInterval(-15.minutes.timeInterval) }
                        label: { Image(systemName: "minus.circle") }.tint(.blue).buttonStyle(.borderless)
                            .accessibilityLabel(Text("15 minutes earlier"))

                        DatePicker(
                            "Time",
                            selection: $state.date,
                            displayedComponents: [.hourAndMinute]
                        ).controlSize(.mini)
                            .labelsHidden()

                        Button {
                            state.date = state.date.addingTimeInterval(15.minutes.timeInterval)
                        }
                        label: { Image(systemName: "plus.circle") }.tint(.blue).buttonStyle(.borderless)
                            .accessibilityLabel(Text("15 minutes later"))
                    }
                    .transition(.opacity)

                    if isCustomTime {
                        // its own control after the steppers, set apart by spacing only
                        Button {
                            withAnimation(.snappy) {
                                state.date = state.defaultDate
                                pushed = false
                            }
                        } label: {
                            Image(systemName: "arrow.uturn.backward.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("Now"))
                        .padding(.leading, 4)
                        .transition(.scale.combined(with: .opacity))
                    }
                }
            }
            .animation(.snappy, value: isCustomTime)
            // On the whole element rather than the picker: reset removes the picker in the same change.
            // Trigger simulation when date changes to update forecasts for backdated carbs.
            .onChange(of: state.date) { _, _ in
                Task {
                    // `updateForecasts()` updates `simulatedDetermination` on the main thread, whose cob value
                    // feeds the bolus calc manager
                    await state.updateForecasts()
                    state.insulinCalculated = await state.calculateInsulin()
                }
            }
        }

        @ViewBuilder private func carbsTextField() -> some View {
            HStack {
                Text("Carbs").font(.body)
                Spacer()
                TextFieldWithToolBar(
                    text: $state.carbs,
                    placeholder: "0",
                    keyboardType: .numberPad,
                    numberFormatter: mealFormatter,
                    showArrows: true,
                    previousTextField: { focusedField = previousField(from: .carbs) },
                    nextTextField: { focusedField = nextField(from: .carbs) },
                    unitsText: String(localized: "g", comment: "Units for carbs")
                )
                .focused($focusedField, equals: .carbs)
                .onChange(of: state.carbs) {
                    handleDebouncedInput()
                }
            }
            // amount and unit 2 pt above body (see nutrientInputSize); the label stays body
            .font(.system(size: nutrientInputSize))
            // tapping anywhere on the row, label included, focuses the field
            .contentShape(Rectangle())
            .onTapGesture { focusedField = .carbs }
        }

        /// Determines the next field to focus on based on the current focused field.
        private func nextField(from current: FocusedField) -> FocusedField? {
            // If fat/protein fields are hidden, skip them in navigation
            let showFPU = state.useFPUconversion

            switch current {
            case .fat:
                return .protein
            case .protein:
                return .note
            case .carbs:
                return showFPU ? .fat : .note
            case .note:
                return .bolus
            case .bolus:
                return .carbs
            }
        }

        /// Determines the previous field to focus on based on the current focused field.
        private func previousField(from current: FocusedField) -> FocusedField? {
            let showFPU = state.useFPUconversion

            switch current {
            case .fat:
                return .carbs
            case .protein:
                return .fat
            case .carbs:
                return .bolus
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
            if state.fattyMeals || state.sweetMeals {
                HStack(spacing: 10) {
                    if state.fattyMeals {
                        Toggle(isOn: $state.useFattyMealCorrectionFactor) {
                            Text("Reduced Bolus")
                        }
                        .toggleStyle(RadioButtonToggleStyle())
                        .font(.subheadline)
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
                        .font(.subheadline)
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

            // Recommendation and Bolus as two tiles side by side: tapping the recommendation copies it into the
            // bolus field next to it. At accessibility text sizes the tiles stack.
            HStack(spacing: 10) {
                Button(action: {
                    state.showInfo.toggle()
                }, label: {
                    Image(systemName: "info.circle")
                        .font(.body)
                })
                    .foregroundStyle(.blue)
                    .buttonStyle(PlainButtonStyle())
                    .accessibilityLabel(Text("About the recommendation"))

                let tiles = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 10))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
                tiles {
                    recommendationTile
                    bolusTile
                }
            }
            .id(FocusedField.bolus)

            if state.mealTimeReminderEnabled {
                mealTimeReminderRow()
            } else {
                externalInsulinToggle
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        private var canUseRecommendation: Bool {
            state.insulinCalculated != 0 && state.amount != state.insulinCalculated
        }

        /// Tinted tile with the recommended amount; tapping it copies the amount into the bolus field.
        private var recommendationTile: some View {
            Button {
                state.amount = state.insulinCalculated
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recommendation")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(state.insulinCalculated.formatted(.insulin))
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(canUseRecommendation ? .primary : .secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Text(String(localized: "U", comment: "Units for bolus amount"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(canUseRecommendation ? Color.blue : Color.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.15), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canUseRecommendation)
            .accessibilityLabel(Text(
                "Use recommended bolus, "
                    + state.insulinCalculated.formatted(.insulin)
                    + " " + String(localized: "units", comment: "Insulin units, spoken")
            ))
            .accessibilityHint(Text("Copies the recommended amount into the bolus field"))
        }

        /// Neutral tile with the bolus field; tapping anywhere on it focuses the field.
        private var bolusTile: some View {
            VStack(alignment: .leading, spacing: 2) {
                Text("Bolus")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    TextFieldWithToolBar(
                        text: $state.amount,
                        placeholder: "0",
                        textColor: colorScheme == .dark ? .white : .blue,
                        textAlignment: .leading,
                        maxLength: 5,
                        numberFormatter: formatter,
                        showArrows: true,
                        previousTextField: { focusedField = previousField(from: .bolus) },
                        nextTextField: { focusedField = nextField(from: .bolus) }
                    )
                    .font(.title3.weight(.semibold))
                    .focused($focusedField, equals: .bolus)
                    .onChange(of: state.amount) {
                        Task {
                            await state.updateForecasts()
                        }
                    }
                    Text(String(localized: "U", comment: "Units for bolus amount"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { focusedField = .bolus }
        }

        private var externalInsulinToggle: some View {
            Toggle(isOn: $state.externalInsulin) { Text("External Insulin") }
                .toggleStyle(CheckboxToggleStyle())
        }

        var body: some View {
            ZStack(alignment: .center) {
                VStack {
                    ScrollViewReader { proxy in
                        List {
                            Section {
                                ForecastChart(state: state)
                                    // Explicit insets instead of `.padding(.vertical)` on top of the List's default
                                    // row insets: iOS 26 grew those defaults, which doubled the space above and below
                                    // the chart. Fixed insets keep the card the same on every iOS version.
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

                                timeAndNoteRow()
                                    .id(FocusedField.note)
                            }.listRowBackground(Color.chart)

                            Section {
                                bolusSection
                            }.listRowBackground(Color.chart)

                            treatmentButton
                        }
                        .listSectionSpacing(sectionSpacing)
                        // iOS's default on iPhone; iPhone Duo defaults to 0, which put the first row under the sheet's bar
                        .contentMargins(.top, 35, for: .scrollContent)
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
            .padding(.top)
            .ignoresSafeArea(edges: .top)
            .scrollContentBackground(.hidden).background(appState.trioBackgroundColor(for: colorScheme))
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
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, alignment: .center)
                        // taller target; a minimum instead of a fixed height lets large text wrap instead of clipping
                        .frame(minHeight: 50)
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
            let bolusString = state.externalInsulin ? String(localized: "External Insulin") : String(localized: "Enact Bolus")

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
                return Text(state.externalInsulin ? String(localized: "Log External Insulin") : String(localized: "Enact Bolus"))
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
            state.externalInsulin && state.amount > state.maxExternal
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
            bolusInProgressForEntry || state.addButtonPressed || limitExceeded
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
