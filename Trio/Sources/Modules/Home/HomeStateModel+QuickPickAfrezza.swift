import Foundation
import LoopKit

/// The cartridge strengths Afrezza comes in: 4 U blue, 8 U green and 12 U yellow
/// (FDA prescribing information, section 3).
enum AfrezzaCartridge: Int, CaseIterable, Identifiable {
    case units4 = 4
    case units8 = 8
    case units12 = 12

    var id: Int { rawValue }
    /// Labelled units, not subcutaneous units
    var units: Decimal { Decimal(rawValue) }
}

/// The cartridges picked on the Afrezza card. The card counts cartridges, because that is what the user
/// handles, but the picks are logged as a single dose of the labelled total.
///
/// The curve #1919 resolves is dose-dependent: a larger dose takes longer to reach its peak and acts for
/// longer. Cartridges inhaled in one sitting act as that combined dose, so splitting them into one entry per
/// cartridge would model a peak that is too early and a tail that is too short, and would understate late
/// insulin on board. Which cartridges were used is kept in the entry's note instead of in its amount.
struct AfrezzaCartridgePicks: Equatable {
    private var counts: [AfrezzaCartridge: Int] = [:]

    init(_ cartridges: [AfrezzaCartridge] = []) {
        cartridges.forEach { add($0) }
    }

    var isEmpty: Bool { counts.isEmpty }
    /// One element per cartridge, smallest first
    var cartridges: [AfrezzaCartridge] {
        AfrezzaCartridge.allCases.flatMap { Array(repeating: $0, count: count(of: $0)) }
    }

    /// The labelled units of every picked cartridge added up: what gets stored, what the cap is checked
    /// against and what the counted total is worked out from.
    var labelledTotal: Decimal { cartridges.reduce(0) { $0 + $1.units } }

    func count(of cartridge: AfrezzaCartridge) -> Int { counts[cartridge] ?? 0 }

    mutating func add(_ cartridge: AfrezzaCartridge) { counts[cartridge, default: 0] += 1 }

    mutating func remove(_ cartridge: AfrezzaCartridge) {
        let remaining = count(of: cartridge) - 1
        counts[cartridge] = remaining > 0 ? remaining : nil
    }

    /// The whole sitting as one dose of the labelled total, never in the future, with the cartridges that
    /// make it up kept in the note.
    func dose(inhaledAt date: Date) -> ExternalInsulinDose {
        ExternalInsulinDose(amount: labelledTotal, timestamp: date, note: note)
    }

    /// What goes on the stored event, shows in History and goes to Nightscout, for example
    /// "Afrezza: 1x12U + 2x8U + 3x4U": every picked strength with its count, largest cartridge first, added
    /// up. The sum is the dose itself, so it is not repeated here. Plain spaces and ASCII, since this is read
    /// in logs and in other apps rather than laid out on screen.
    var note: String {
        let unit = String(localized: "U", comment: "Insulin unit abbreviation shown next to a quick-pick bolus amount")
        let cartridges = AfrezzaCartridge.allCases.reversed()
            .filter { count(of: $0) > 0 }
            .map { "\(count(of: $0))x\($0.units.formatted(.insulin))\(unit)" }
            .joined(separator: " + ")
        return "Afrezza: " + cartridges
    }

    /// For example "2 × 4 U + 12 U", with non-breaking spaces so a line never ends between a number and its unit
    var breakdown: String {
        AfrezzaCartridge.allCases.filter { count(of: $0) > 0 }.map { cartridge in
            let count = count(of: cartridge)
            let amount = "\(cartridge.units.formatted(.insulin))\u{00A0}" +
                String(localized: "U", comment: "Insulin unit abbreviation shown next to a quick-pick bolus amount")
            return count > 1 ? "\(count)\u{00A0}×\u{00A0}\(amount)" : amount
        }.joined(separator: " + ")
    }
}

extension Home.StateModel {
    /// Pages of the quick-pick gallery, in swipe order. The order is fixed, so the long press always opens on the same card.
    var quickPickCards: [Home.QuickPickCard] {
        var cards: [Home.QuickPickCard] = []
        if enableQuickPickTreatments { cards.append(.treatments) }
        if enableQuickPickAfrezza { cards.append(.afrezza) }
        return cards
    }

    /// Same cap as the Treatments screen applies to external insulin
    var maxExternalInsulin: Decimal { settingsManager.pumpSettings.maxBolus * 3 }

    static func exceedsMaxExternal(afrezzaDose: Decimal, maxExternal: Decimal) -> Bool {
        Treatments.StateModel.countedInsulin(amount: afrezzaDose, insulinType: .afrezza) > maxExternal
    }

    /// Logs the inhaled cartridges as one external insulin dose of their labelled total. Nothing here reaches
    /// the pump, and the cartridges are stored as picked or not at all: they are never reduced to fit a limit.
    func logQuickPickAfrezza(_ picks: AfrezzaCartridgePicks) async -> Home.QuickPickAfrezzaOutcome {
        guard !picks.isEmpty,
              !Self.exceedsMaxExternal(afrezzaDose: picks.labelledTotal, maxExternal: maxExternalInsulin)
        else {
            warning(.treatments, "Quick pick Afrezza of \(picks.breakdown) rejected")
            return .rejected
        }

        let inhaledAt = Date()
        do {
            guard try await unlockmanager.unlock() else { return .notAuthenticated }
        } catch {
            warning(.treatments, "Authentication for quick pick Afrezza failed", error: error)
            return .notAuthenticated
        }

        guard await pumpHistoryStorage.storeExternalInsulinEvents(
            [picks.dose(inhaledAt: inhaledAt)],
            insulinType: .afrezza
        ) else {
            return .notSaved
        }
        info(.treatments, "Quick pick Afrezza of \(picks.breakdown) logged")

        // The dose is stored from here on. A failed determination must not read as "not logged",
        // or the user would log the same dose twice; the next loop picks it up.
        do {
            try await apsManager.determineBasalSync()
        } catch {
            warning(.treatments, "Determination after quick pick Afrezza failed", error: error)
        }
        return .logged
    }
}
