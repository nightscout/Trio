import Foundation
import LoopKit
import os

/// Requests from the watch plugin. Trio applies its own limits (Max Bolus, Max IOB,
/// Max Carbs); whether the watch may ask, and how often, is the plugin's policy.
extension BaseSmartwatchHost {
    // MARK: - Watch bolus

    /// Delivers a watch bolus. Unlike Trio's Apple Watch app, a plugin can't confirm past
    /// a failed check. Returns once the pump accepts it; a pump failure is
    /// `.deliveryFailed`, any other error means nothing was sent to the pump.
    @MainActor func smartwatchManager(
        _ manager: SmartwatchManager,
        deliverBolus units: Double,
        request: RemoteRequest?
    ) async throws -> Double {
        log(manager, .receive, String(format: "Bolus request: %.3f U", units) + Self.describe(request))
        guard isCurrentWatch(manager) else {
            log(manager, .error, "Bolus request rejected: notAllowed (the request isn't from the current watch)")
            throw SmartwatchActionError.notAllowed
        }
        // Checked and set without a suspension in between.
        guard !isDeliveringWatchBolus else {
            log(manager, .error, "Bolus request answered with inProgress: a watch bolus is still being delivered")
            throw SmartwatchActionError.inProgress
        }
        guard units.isFinite, units > 0 else {
            log(manager, .error, "Bolus request rejected: invalidAmount")
            throw SmartwatchActionError.invalidAmount
        }
        guard let pumpManager = deviceDataManager.pumpManager else {
            log(manager, .error, "Bolus request rejected: no pump")
            throw SmartwatchActionError.refusedByHost("no pump")
        }
        let rounded = pumpManager.roundToSupportedBolusVolume(units: units)
        let maximumBolus = Double(truncating: settingsManager.pumpSettings.maxBolus as NSNumber)
        // Before and after rounding, whichever way the pump rounds.
        guard units <= maximumBolus, rounded <= maximumBolus else {
            log(manager, .error, String(
                format: "Bolus request rejected: exceedsMaximum (%.3f U, rounded %.3f U; Max Bolus %.2f U)",
                units,
                rounded,
                maximumBolus
            ))
            throw SmartwatchActionError.exceedsMaximum
        }
        guard rounded > 0 else {
            log(manager, .error, String(format: "Bolus request rejected: invalidAmount (%.3f U rounds to 0 U)", units))
            throw SmartwatchActionError.invalidAmount
        }

        isDeliveringWatchBolus = true
        defer { isDeliveringWatchBolus = false }

        // Max Bolus, Max IOB and IOB availability are final here: the Apple Watch app lets the
        // user confirm past the last two, a plugin can't. The recent-bolus check is for
        // remote commands; request age and pacing are the plugin's.
        do {
            if case let .rejected(reason) = bolusSafetyValidator.validateLimits(bolusAmount: Decimal(rounded)) {
                log(manager, .error, "Bolus request rejected by Trio's bolus safety checks: \(reason)")
                throw Self.bolusError(for: reason)
            }
        } catch let error as SmartwatchActionError {
            throw error
        } catch {
            log(manager, .error, "Bolus request rejected: Trio's bolus safety checks failed (\(error))")
            throw SmartwatchActionError.refusedByHost(String(describing: error))
        }

        // Again after the await: the watch may have been removed meanwhile.
        guard isCurrentWatch(manager) else {
            log(manager, .error, "Bolus request rejected just before delivery: notAllowed (the watch was removed)")
            throw SmartwatchActionError.notAllowed
        }
        log(manager, .delegate, String(format: "Delivering watch bolus of %.3f U (Max Bolus %.2f U)", rounded, maximumBolus))

        // Answered when the pump reports, not after the determination that follows.
        let apsManager: APSManager = self.apsManager
        let outcome = await Self.pumpOutcome { completion in
            await apsManager.enactBolus(amount: rounded, isSMB: false, completion: completion)
        }
        if let error = Self.bolusError(for: outcome) {
            log(manager, .error, "Watch bolus not delivered or uncertain: \(error)")
            signal(.loop)
            throw error
        }
        log(manager, .delegateResponse, String(format: "Watch bolus of %.3f U delivered", rounded))
        signal(.loop)
        return rounded
    }

    /// Trio's bolus calculator with these carbs added (nothing is stored), counting
    /// watch carbs and insulin the latest determination doesn't include yet.
    @MainActor func smartwatchManager(
        _ manager: SmartwatchManager,
        recommendBolusForCarbs grams: Double,
        absorptionTime: TimeInterval?
    ) async throws -> Double {
        log(
            manager,
            .receive,
            String(format: "Bolus recommendation request with %.0f g of carbs", grams)
                // Trio's carb model has no per-entry absorption time.
                + (absorptionTime.map { String(format: ", %.0f min absorption (not used by Trio)", $0 / 60) } ?? "")
        )
        guard isCurrentWatch(manager) else {
            log(manager, .error, "Bolus recommendation refused: the request isn't from the current watch")
            throw SmartwatchActionError.notAllowed
        }
        let maximumGrams = Double(truncating: settingsManager.settings.maxCarbs as NSNumber)
        guard grams.isFinite, grams >= 0, grams <= maximumGrams else {
            log(manager, .error, String(
                format: "Bolus recommendation refused: %.0f g isn't a valid carb entry (Max Carbs %.0f g)",
                grams,
                maximumGrams
            ))
            throw SmartwatchActionError.invalidAmount
        }
        let determination = (try? await latestDetermination()) ?? nil
        let now = Date()
        let countedBefore = determinationSighting.seenAt(calculatedAt: determination?.calculatedAt, now: now)
        watchCarbEntries = Self.uncountedWatchCarbs(watchCarbEntries, determinationDate: countedBefore, now: now)
        let result = await bolusCalculationManager.handleBolusCalculation(
            carbs: Decimal(watchCarbEntries.reduce(0) { $0 + $1.grams } + grams),
            useFattyMealCorrection: false,
            useSuperBolus: false,
            lastLoopDate: apsManager.lastLoopDate,
            minPredBG: determination?.minPredBG ?? 54,
            simulatedCOB: nil,
            isBackdated: false
        )
        let calculated = Double(truncating: result.insulinCalculated as NSNumber)
        let deliveredSince = await insulinDelivered(since: determination?.calculatedAt)
        let recommended = Self.watchRecommendation(calculated: calculated, deliveredSinceDetermination: deliveredSince)
        let units = deviceDataManager.pumpManager?.roundToSupportedBolusVolume(units: recommended) ?? recommended
        let maximumBolus = Double(truncating: settingsManager.pumpSettings.maxBolus as NSNumber)
        if deliveredSince > 0 {
            log(manager, .delegateResponse, String(
                format: "Bolus recommendation: %.2f U less %.2f U delivered since the determination it uses",
                calculated,
                deliveredSince
            ))
        }
        log(manager, .delegateResponse, String(
            format: "Bolus recommendation with %.0f g of carbs: %.2f U (Max Bolus %.2f U)",
            grams,
            units,
            maximumBolus
        ))
        return units
    }

    struct WatchCarbEntry: Equatable {
        let date: Date
        let grams: Double
    }

    /// When the host first saw each determination; carbs stored before then are in
    /// its COB.
    struct DeterminationSighting {
        private var calculatedAt: Date?
        private var seen: Date?

        mutating func seenAt(calculatedAt: Date?, now: Date) -> Date? {
            guard let calculatedAt else { return nil }
            if calculatedAt != self.calculatedAt {
                self.calculatedAt = calculatedAt
                seen = now
            }
            return seen
        }
    }

    /// Watch carbs the determination doesn't count yet: stored after it was first
    /// seen (not `deliverAt`, which precedes its carb fetch), at most 30 minutes old.
    static func uncountedWatchCarbs(_ entries: [WatchCarbEntry], determinationDate: Date?, now: Date) -> [WatchCarbEntry] {
        entries.filter { entry in
            entry.date > now.addingTimeInterval(-30 * 60) && determinationDate.map { entry.date > $0 } ?? true
        }
    }

    /// Less insulin delivered since the determination, which its IOB doesn't count yet.
    static func watchRecommendation(calculated: Double, deliveredSinceDetermination: Double) -> Double {
        max(0, calculated - deliveredSinceDetermination)
    }

    static func bolusError(for rejection: BolusSafetyRejection) -> SmartwatchActionError {
        switch rejection {
        case .recentBolusWithinWindow: .rateLimited
        case .exceedsMaxBolus: .exceedsMaximum
        case .exceedsMaxIOB,
             .iobUnavailable: .refusedByHost(String(describing: rejection))
        }
    }

    /// Insulin delivered as boluses (SMBs included) since `date`; 0 without one.
    private func insulinDelivered(since date: Date?) async -> Double {
        guard let date, let total = try? await bolusSafetyValidator.fetchTotalRecentBolusAmount(since: date) else { return 0 }
        return Double(truncating: total as NSNumber)
    }

    /// What the watch is told about a bolus that wasn't enacted. `.deliveryFailed` only when the pump was
    /// asked, as the plugin then warns that insulin may have been delivered.
    static func bolusError(for outcome: BolusEnactmentResult?) -> SmartwatchActionError? {
        switch outcome {
        case .enacted:
            nil
        case let .failed(message, error):
            error == nil ? .refusedByHost(message) : .deliveryFailed(message)
        case let .uncertainDelivery(message, _):
            .deliveryFailed(message)
        case nil:
            .deliveryFailed("no answer from the pump")
        }
    }

    /// The first outcome `enact` reports; `nil` if it returns without one.
    static func pumpOutcome(
        of enact: @escaping @Sendable(@escaping (BolusEnactmentResult) -> Void) async -> Void
    ) async -> BolusEnactmentResult? {
        await withCheckedContinuation { continuation in
            let answered = OSAllocatedUnfairLock(initialState: false)
            let answer: @Sendable(BolusEnactmentResult?) -> Void = { outcome in
                let first = answered.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first {
                    continuation.resume(returning: outcome)
                }
            }
            Task {
                await enact { answer($0) }
                answer(nil)
            }
        }
    }

    static func describe(_ request: RemoteRequest?) -> String {
        guard let request else { return " (no watch request id)" }
        return " (watch request \(request.requestId ?? "without id"))"
    }

    // MARK: - Carbs

    /// Adds a carb entry dated when it was confirmed on the watch, within Max Carbs.
    @MainActor func smartwatchManager(
        _ manager: SmartwatchManager,
        addCarbEntry grams: Double,
        absorptionTime: TimeInterval?,
        date: Date,
        request: RemoteRequest?
    ) async throws -> Double {
        log(
            manager,
            .receive,
            String(format: "Carb entry request: %.0f g, confirmed at %@", grams, String(describing: date))
                + Self.describe(request)
                // Trio's carb model has no per-entry absorption time.
                + (absorptionTime.map { String(format: ", %.0f min absorption (not used by Trio)", $0 / 60) } ?? "")
        )
        guard isCurrentWatch(manager) else {
            log(manager, .error, "Carb entry request rejected: notAllowed (the request isn't from the current watch)")
            throw SmartwatchActionError.notAllowed
        }
        guard grams.isFinite, grams > 0 else {
            log(manager, .error, "Carb entry request rejected: invalidAmount")
            throw SmartwatchActionError.invalidAmount
        }
        let maximumGrams = Double(truncating: settingsManager.settings.maxCarbs as NSNumber)
        guard grams <= maximumGrams else {
            log(manager, .error, String(format: "Carb entry request rejected: exceedsMaximum (Max Carbs %.0f g)", maximumGrams))
            throw SmartwatchActionError.exceedsMaximum
        }
        do {
            let entry = carbsStorage.makeCarbEntry(carbs: Decimal(grams), date: date)
            try await carbsStorage.storeCarbs([entry], areFetchedFromRemote: false)
        } catch {
            log(manager, .error, "Watch carb entry failed: \(error)")
            throw SmartwatchActionError.failed(String(describing: error))
        }
        watchCarbEntries.append(WatchCarbEntry(date: Date(), grams: grams))
        log(manager, .delegateResponse, String(format: "Watch carb entry of %.0f g added", grams))
        signal(.loop)
        return grams
    }

    // MARK: - Snooze

    /// The longest snooze a watch can ask for.
    static let maximumMuteDuration: TimeInterval = 4 * 60 * 60

    /// Snoozes Trio's alerts for at most 4 hours; 0 ends the snooze.
    @MainActor func smartwatchManager(_ manager: SmartwatchManager, muteAlertsFor duration: TimeInterval) async throws -> Date {
        log(manager, .receive, String(format: "Mute request: %.0f min", duration / 60))
        guard isCurrentWatch(manager) else {
            log(manager, .error, "Mute request rejected: notAllowed (the request isn't from the current watch)")
            throw SmartwatchActionError.notAllowed
        }
        guard duration.isFinite, duration >= 0 else {
            log(manager, .error, "Mute request rejected: invalid duration")
            throw SmartwatchActionError.notAllowed
        }
        if duration == 0 {
            await trioAlertManager.applySnooze(for: 0)
            log(manager, .delegateResponse, "Snooze ended from the watch")
            return Date()
        }
        let muteDuration = min(duration, Self.maximumMuteDuration)
        await trioAlertManager.applySnooze(for: muteDuration)
        let end = Date().addingTimeInterval(muteDuration)
        log(manager, .delegateResponse, String(format: "Alerts snoozed from the watch for %.0f min", muteDuration / 60))
        return end
    }

    // MARK: - Overrides and temp targets

    @MainActor func smartwatchManager(_ manager: SmartwatchManager, enactOverride presetID: String?) async throws {
        try await handlePresetRequest(
            kind: "Override",
            presetID: presetID,
            from: manager,
            activate: { try await self.adjustmentManager.activateOverride(.presetID($0), source: .watch) },
            cancel: { try await self.adjustmentManager.cancelOverride(source: .watch) }
        )
    }

    @MainActor func smartwatchManager(_ manager: SmartwatchManager, enactTempTarget presetID: String?) async throws {
        try await handlePresetRequest(
            kind: "Temp target",
            presetID: presetID,
            from: manager,
            activate: { try await self.adjustmentManager.activateTempTarget(.presetID($0), source: .watch) },
            cancel: { try await self.adjustmentManager.cancelTempTarget(source: .watch) }
        )
    }

    @MainActor private func handlePresetRequest(
        kind: String,
        presetID: String?,
        from manager: SmartwatchManager,
        activate: (String) async throws -> AdjustmentOutcome,
        cancel: () async throws -> AdjustmentOutcome
    ) async throws {
        let description = presetID.map { "start preset \($0)" } ?? "end the running one"
        log(manager, .receive, "\(kind) request: \(description)")
        guard isCurrentWatch(manager) else {
            log(manager, .error, "\(kind) request rejected: notAllowed (the request isn't from the current watch)")
            throw SmartwatchActionError.notAllowed
        }
        do {
            if let presetID {
                let outcome = try await activate(presetID)
                log(manager, .delegateResponse, "\(kind) \"\(outcome.started?.name ?? presetID)\" started from the watch")
            } else {
                _ = try await cancel()
                log(manager, .delegateResponse, "\(kind) ended from the watch")
            }
        } catch AdjustmentError.nothingActive {
            log(manager, .delegateResponse, "\(kind) end requested from the watch: nothing was running")
        } catch AdjustmentError.presetNotFound {
            log(manager, .error, "\(kind) request rejected: unknownPreset")
            throw SmartwatchActionError.unknownPreset
        } catch {
            log(manager, .error, "\(kind) request from the watch failed: \(error)")
            throw SmartwatchActionError.failed(String(describing: error))
        }
        signal(.presets)
    }
}
