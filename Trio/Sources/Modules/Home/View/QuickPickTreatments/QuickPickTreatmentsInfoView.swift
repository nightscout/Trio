import SwiftUI

struct QuickPickTreatmentsInfoView: View {
    let card: Home.QuickPickCard
    @Binding var isPresented: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(infoText)
                    .padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)

            Button {
                isPresented = false
            } label: {
                Text("Got it!", comment: "Dismiss button for Quick-Pick Treatments info sheet")
                    .bold()
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .center)
            }
            .buttonStyle(.bordered)
            .padding([.horizontal, .bottom])
            .padding(.top, 4)
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private var title: String {
        switch card {
        case .treatments:
            return String(
                localized: "About Quick-Pick Treatments",
                comment: "Info sheet title for quick-pick treatments feature"
            )
        case .afrezza:
            return String(
                localized: "About Quick-Pick Afrezza",
                comment: "Info sheet title for the quick-pick Afrezza card"
            )
        }
    }

    private var infoText: String {
        switch card {
        case .treatments:
            return String(
                localized: "Quick-Pick Treatments looks at your manual boluses and carb entries from the past 90 days and suggests the amounts you most commonly enter at this time of day.\n\nIt gives more weight to entries from similar times of day, and treats weekdays and weekends separately. Older entries gradually count less.\n\nTap a bolus amount, a carb amount, or both, then slide to confirm.\n\nFor calculator or recommendations, use the Treatments View.",
                comment: "Info sheet body explaining how quick-pick treatments scoring works"
            )
        case .afrezza:
            return String(
                localized: "Quick-Pick Afrezza logs a dose you inhaled yourself. Your pump does not deliver it.\n\nTap once for each cartridge you inhaled. For two cartridges of the same size, tap it twice. Tap the minus button to take one back. Then slide to confirm.\n\nTrio logs the whole dose as one entry at the current time. A larger dose peaks later and works for longer, so two 4 U cartridges are logged as one 8 U dose, noted 2 x 4 U.\n\nUnits on Afrezza cartridges are not the same as units from your pump. The card shows how much Trio counts as insulin on board.\n\nFor a dose you took earlier, use External Insulin in the Treatments View. To correct a mistake, delete the entry in History.\n\nThis is not medical advice. Ask your care team about your Afrezza dose.",
                comment: "Info sheet body explaining the quick-pick Afrezza card"
            )
        }
    }
}
