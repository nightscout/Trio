import SlideButton
import SwiftUI

/// The sheet behind the long press on the + button: a gallery of quick-pick cards the user swipes between.
/// The slide button sits below the gallery and always acts on the visible card only.
struct QuickPickTreatmentsView: View {
    let cards: [Home.QuickPickCard]
    let bolusSuggestions: [Decimal]
    let carbSuggestions: [Decimal]
    let maxExternalInsulin: Decimal
    let onEnact: (_ bolusAmount: Decimal?, _ carbAmount: Decimal?) async -> Home.QuickPickTreatmentOutcome
    let onLogAfrezza: (_ picks: AfrezzaCartridgePicks) async -> Home.QuickPickAfrezzaOutcome
    @Binding var isPresented: Bool

    @State private var scrolledCard: Home.QuickPickCard?
    @State private var selectedBolusAmount: Decimal?
    @State private var selectedCarbAmount: Decimal?
    @State private var afrezzaPicks = AfrezzaCartridgePicks()
    @State private var showInfo = false
    @State private var isEnacting = false
    @State private var enactAlert: EnactAlert?
    @State private var cardsHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0

    private static let navigationBarAllowance: CGFloat = 70

    static var noHistoryMessage: String {
        String(
            localized: "Quick-Pick Treatments learns from your manual boluses and carb entries over time. Once you've logged a few, it will suggest amounts based on what you typically enter at this time of day.",
            comment: "Alert body explaining that quick-pick treatments history is empty"
        )
    }

    private struct EnactAlert: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        /// Whether the sheet should close once the user acknowledges this alert. False when the user can
        /// still retry the pick (e.g. nothing was saved), true when part or all of it already went through.
        let dismissesSheet: Bool
    }

    var body: some View {
        NavigationStack {
            ZStack {
                VStack(spacing: 0) {
                    // at the largest text sizes the cards are taller than the screen; only they scroll,
                    // so the slide button always stays in reach
                    ScrollView(.vertical) {
                        gallery
                            .frame(maxWidth: .infinity)
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { cardsHeight = $0 }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollDisabled(isEnacting)
                    .frame(maxHeight: cardsHeight > 0 ? cardsHeight : nil)

                    VStack(spacing: 0) {
                        if cards.count > 1 {
                            pageIndicator
                        }

                        slideToConfirmButton
                            .padding(.horizontal)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { footerHeight = $0 }
                }
                .frame(maxWidth: .infinity)
                .blur(radius: isEnacting ? 5 : 0)

                if isEnacting {
                    CustomProgressView(text: progressText.displayName)
                }
            }
            // a pick must never survive on a card the user can no longer see
            .onChange(of: currentCard) { clearSelection() }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(title)
                        .font(.title3.bold())
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showInfo = true
                    } label: {
                        Image(systemName: "questionmark.circle")
                            .accessibilityLabel(Text("More information"))
                    }
                }
            }
            .sheet(isPresented: $showInfo) {
                QuickPickTreatmentsInfoView(card: currentCard, isPresented: $showInfo)
            }
            .alert(
                enactAlert?.title ?? "",
                isPresented: Binding(
                    get: { enactAlert != nil },
                    set: { isPresented in if !isPresented { enactAlert = nil } }
                ),
                presenting: enactAlert
            ) { alert in
                Button(String(localized: "Got it!"), role: .cancel) {
                    if alert.dismissesSheet {
                        isPresented = false
                    }
                }
            } message: { alert in
                Text(alert.message)
            }
        }
        .presentationDetents([.height(sheetHeight)])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isEnacting || enactAlert != nil)
    }

    // MARK: - Gallery

    private var sheetHeight: CGFloat {
        guard cardsHeight > 0, footerHeight > 0 else { return 320 }
        return cardsHeight + footerHeight + Self.navigationBarAllowance
    }

    private var currentCard: Home.QuickPickCard { scrolledCard ?? cards.first ?? .treatments }

    private var title: String {
        switch currentCard {
        case .treatments:
            return String(localized: "Quick-Pick Treatments", comment: "Title of the quick-pick treatments sheet")
        case .afrezza:
            return String(localized: "Quick-Pick Afrezza", comment: "Title of the quick-pick sheet on its Afrezza card")
        }
    }

    @ViewBuilder private var gallery: some View {
        if cards.count > 1 {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(cards, id: \.self) { card in
                        cardContent(card)
                            .containerRelativeFrame(.horizontal, alignment: .topLeading)
                            .accessibilityHidden(card != currentCard)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $scrolledCard)
            .scrollIndicators(.hidden)
            .scrollDisabled(isEnacting)
        } else {
            cardContent(currentCard)
        }
    }

    @ViewBuilder private func cardContent(_ card: Home.QuickPickCard) -> some View {
        switch card {
        case .treatments:
            treatmentsCard
                .padding(.horizontal)
        case .afrezza:
            QuickPickAfrezzaCard(
                picks: $afrezzaPicks,
                maxExternalInsulin: maxExternalInsulin
            )
            .padding(.horizontal)
        }
    }

    private var pageIndicator: some View {
        HStack(spacing: 8) {
            ForEach(cards, id: \.self) { card in
                // the current card differs in shape too, because the sheet's glass evens out the colors
                Capsule()
                    .fill(card == currentCard ? Color.primary : Color.secondary.opacity(0.4))
                    .frame(width: card == currentCard ? 20 : 7, height: 7)
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 12)
        // the swipe is invisible to VoiceOver; expose the cards as an adjustable control
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Quick-pick card", comment: "Accessibility: control that switches between quick-pick cards"))
        .accessibilityValue(Text(title))
        .accessibilityAdjustableAction { direction in
            guard !isEnacting, let index = cards.firstIndex(of: currentCard) else { return }
            let target = direction == .increment ? index + 1 : index - 1
            guard cards.indices.contains(target) else { return }
            withAnimation { scrolledCard = cards[target] }
        }
    }

    private var treatmentsCard: some View {
        VStack(alignment: .leading) {
            if displayedCarbSuggestions.isEmpty, displayedBolusSuggestions.isEmpty {
                Text(Self.noHistoryMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding()
            } else {
                if !displayedCarbSuggestions.isEmpty {
                    pillRow(
                        amounts: displayedCarbSuggestions,
                        selected: selectedCarbAmount,
                        accentColor: Color.orange,
                        format: .number.precision(.fractionLength(0)),
                        unit: carbUnitLabel,
                        unitSpoken: String(localized: "grams", comment: "Accessibility: carb unit spoken"),
                        select: toggleCarbSelection
                    )
                    .padding(.top)
                }

                if !displayedBolusSuggestions.isEmpty {
                    pillRow(
                        amounts: displayedBolusSuggestions,
                        selected: selectedBolusAmount,
                        accentColor: Color.accentColor,
                        format: .insulin,
                        unit: bolusUnitLabel,
                        unitSpoken: String(localized: "units", comment: "Accessibility: insulin unit spoken"),
                        select: toggleBolusSelection
                    )
                    .padding(.top, displayedCarbSuggestions.isEmpty ? 0 : 12)
                }

                Text(
                    "Your most-used amounts at similar times on similar days. Tap a bolus, a carb amount, or both.",
                    comment: "Subtitle of the quick-pick treatments pill rows"
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .padding()
            }
        }
    }

    private func clearSelection() {
        selectedBolusAmount = nil
        selectedCarbAmount = nil
        afrezzaPicks = AfrezzaCartridgePicks()
    }

    private var hasSelection: Bool {
        switch currentCard {
        case .treatments:
            return selectedBolusAmount != nil || selectedCarbAmount != nil
        case .afrezza:
            return !afrezzaPicks.isEmpty &&
                !Home.StateModel.exceedsMaxExternal(afrezzaDose: afrezzaPicks.labelledTotal, maxExternal: maxExternalInsulin)
        }
    }

    // MARK: - Confirm

    private var slideToConfirmButton: some View {
        SlideButton(
            styling: .init(indicatorSystemName: "chevron.right.2", textAlignment: .globalCenter),
            action: { await enact() },
            label: {
                Text(slideToConfirmLabel)
                    .lineLimit(2)
                    .minimumScaleFactor(0.5)
            }
        )
        // a new card gets a new button, so a slide never carries over between cards
        .id(currentCard)
        // the button has a fixed height; larger text would cut the dose or the insulin off its label
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .disabled(!hasSelection)
        .padding(.horizontal)
        // the slide gesture is invisible to VoiceOver; expose an equivalent activatable action
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(slideToConfirmAccessibilityLabel))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text(String(localized: "Double tap to confirm", comment: "Accessibility hint")))
        .accessibilityAction { Task { await enact() } }
    }

    /// Action-oriented label for VoiceOver — the visual "Slide to…" wording implies a gesture
    /// screen-reader users cannot perform; they activate this with a double tap instead.
    private var slideToConfirmAccessibilityLabel: String {
        guard currentCard == .treatments else {
            guard !afrezzaPicks.isEmpty else {
                return String(localized: "Confirm", comment: "Accessibility: quick-pick confirm")
            }
            return String(
                localized: "Log Afrezza, \(afrezzaPicks.breakdown)",
                comment: "Accessibility: quick-pick confirm"
            )
        }
        switch (selectedBolusAmount != nil, selectedCarbAmount != nil) {
        case (true, true):
            return String(localized: "Log carbs and enact bolus", comment: "Accessibility: quick-pick confirm")
        case (true, false):
            return String(localized: "Enact bolus", comment: "Accessibility: quick-pick confirm")
        case (false, true):
            return String(localized: "Log carbs", comment: "Accessibility: quick-pick confirm")
        case (false, false):
            return String(localized: "Confirm", comment: "Accessibility: quick-pick confirm")
        }
    }

    private var displayedBolusSuggestions: [Decimal] { Self.displayedSuggestions(from: bolusSuggestions, limit: 3) }
    private var displayedCarbSuggestions: [Decimal] { Self.displayedSuggestions(from: carbSuggestions, limit: 3) }

    private var bolusUnitLabel: String {
        String(localized: "U", comment: "Insulin unit abbreviation shown next to a quick-pick bolus amount")
    }

    private var carbUnitLabel: String {
        String(localized: "g", comment: "Abbreviation for grams shown next to a quick-pick carb amount")
    }

    private func toggleBolusSelection(_ amount: Decimal) {
        selectedBolusAmount = selectedBolusAmount == amount ? nil : amount
    }

    private func toggleCarbSelection(_ amount: Decimal) {
        selectedCarbAmount = selectedCarbAmount == amount ? nil : amount
    }

    private static func displayedSuggestions(from suggestions: [Decimal], limit: Int) -> [Decimal] {
        var seen = Set<Decimal>()
        return suggestions.prefix(limit).filter { seen.insert($0).inserted }.sorted()
    }

    private var slideToConfirmLabel: String {
        guard currentCard == .treatments else {
            guard !afrezzaPicks.isEmpty else {
                return String(localized: "Slide to Log", comment: "Slide to confirm label when only carbs are picked")
            }
            return String(
                localized: "Slide to Log \(afrezzaPicks.breakdown) Afrezza",
                comment: "Slide to confirm label for an inhaled Afrezza dose"
            )
        }
        switch (selectedBolusAmount != nil, selectedCarbAmount != nil) {
        case (true, true):
            return String(
                localized: "Slide to Log and Enact",
                comment: "Slide to confirm label when both a bolus and carbs are picked"
            )
        case (true, false):
            return String(localized: "Slide to Enact", comment: "Slide to confirm label when only a bolus is picked")
        case (false, true):
            return String(localized: "Slide to Log", comment: "Slide to confirm label when only carbs are picked")
        case (false, false):
            return String(localized: "Slide to Confirm", comment: "Slide to confirm label when nothing is picked yet")
        }
    }

    /// Matches `TreatmentsRootView.progressText`, so the same "Updating IOB/COB" wording is used while a
    /// Quick-Pick Treatment is being enacted.
    private var progressText: ProgressText {
        guard currentCard == .treatments else { return .updatingIOB }
        switch (selectedBolusAmount != nil, selectedCarbAmount != nil) {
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

    private func enact() async {
        guard hasSelection, !isEnacting else { return }
        isEnacting = true
        switch currentCard {
        case .treatments:
            let outcome = await onEnact(selectedBolusAmount, selectedCarbAmount)
            await MainActor.run {
                handle(outcome)
            }
        case .afrezza:
            let outcome = await onLogAfrezza(afrezzaPicks)
            await MainActor.run {
                handle(outcome)
            }
        }
    }

    private func handle(_ outcome: Home.QuickPickAfrezzaOutcome) {
        isEnacting = false

        let message: String
        switch outcome {
        case .logged:
            isPresented = false
            return
        case .notAuthenticated:
            message = String(
                localized: "Face ID or Touch ID did not succeed. The Afrezza dose was not logged.",
                comment: "Alert body when biometric auth fails for a quick-pick Afrezza dose"
            )
        case .notSaved:
            message = String(
                localized: "The Afrezza dose could not be saved. Please try again.",
                comment: "Alert body when a quick-pick Afrezza dose fails to save"
            )
        case .rejected:
            message = String(
                localized: "The dose is above your limit for external insulin and was not logged.",
                comment: "Alert body when a quick-pick Afrezza dose is over the external insulin cap"
            )
        }
        enactAlert = EnactAlert(
            title: String(localized: "Afrezza Not Logged", comment: "Alert title when a quick-pick Afrezza dose was not logged"),
            message: message,
            dismissesSheet: false
        )
    }

    private func handle(_ outcome: Home.QuickPickTreatmentOutcome) {
        isEnacting = false

        switch (outcome.carbsResult, outcome.bolusResult) {
        case (nil, nil),
             (nil, .succeeded),
             (.succeeded, nil),
             (.succeeded, .succeeded):
            isPresented = false

        case (.succeeded, .failed):
            let message: String
            if let bolusFailureMessage = outcome.bolusFailureMessage {
                message = String(
                    localized: "Carbs were logged. \(bolusFailureMessage)",
                    comment: "Alert body when carbs saved but the bolus failed at the pump, with the pump's reason appended"
                )
            } else {
                message = String(
                    localized: "Carbs were logged, but the bolus could not be authenticated and was not enacted.",
                    comment: "Alert body when carbs saved but bolus authentication failed"
                )
            }
            enactAlert = EnactAlert(
                title: String(localized: "Bolus Not Enacted", comment: "Alert title when carbs saved but the bolus failed"),
                message: message,
                dismissesSheet: true
            )

        case (.failed, .succeeded):
            enactAlert = EnactAlert(
                title: String(
                    localized: "Carbs Not Logged",
                    comment: "Alert title when the bolus was enacted but carbs failed to save"
                ),
                message: String(
                    localized: "The bolus was enacted, but the carbs could not be logged. Please log them manually.",
                    comment: "Alert body when the bolus was enacted but carbs failed to save"
                ),
                dismissesSheet: true
            )

        case (.failed, .failed):
            enactAlert = EnactAlert(
                title: String(localized: "Nothing Was Saved", comment: "Alert title when both carbs and bolus failed"),
                message: String(
                    localized: "Neither the carbs nor the bolus could be saved. Please try again.",
                    comment: "Alert body when both carbs and bolus failed"
                ),
                dismissesSheet: false
            )

        case (nil, .failed):
            if let bolusFailureMessage = outcome.bolusFailureMessage {
                enactAlert = EnactAlert(
                    title: String(
                        localized: "Bolus Not Enacted",
                        comment: "Alert title when a bolus-only quick pick fails at the pump"
                    ),
                    message: bolusFailureMessage,
                    dismissesSheet: false
                )
            } else {
                enactAlert = EnactAlert(
                    title: String(
                        localized: "Could Not Authenticate",
                        comment: "Alert title when biometric auth fails for a quick-pick bolus"
                    ),
                    message: String(
                        localized: "Face ID or Touch ID did not succeed. The bolus was not enacted.",
                        comment: "Alert body when biometric auth fails for a quick-pick bolus"
                    ),
                    dismissesSheet: false
                )
            }

        case (.failed, nil):
            enactAlert = EnactAlert(
                title: String(localized: "Carbs Not Logged", comment: "Alert title when a carbs-only quick pick fails to save"),
                message: String(
                    localized: "The carbs could not be logged. Please try again.",
                    comment: "Alert body when a carbs-only quick pick fails to save"
                ),
                dismissesSheet: false
            )
        }
    }

    private func pillRow(
        amounts: [Decimal],
        selected: Decimal?,
        accentColor: Color,
        format: Decimal.FormatStyle,
        unit: String,
        unitSpoken: String,
        select: @escaping (Decimal) -> Void
    ) -> some View {
        let isCompact = amounts.count < 2
        return HStack(spacing: 16) {
            if isCompact { Spacer() }

            ForEach(amounts, id: \.self) { amount in
                QuickPickPill(
                    amount: amount.formatted(format),
                    unit: unit,
                    unitSpoken: unitSpoken,
                    isSelected: selected == amount,
                    accentColor: accentColor,
                    action: { select(amount) }
                )
                .frame(maxWidth: isCompact ? 160 : .infinity)
            }

            if isCompact { Spacer() }
        }
        .padding(.horizontal)
    }
}
