import Foundation
import Observation
import Testing
@testable import Trio

/// SwiftUI reads `Home.StateModel.activeTherapyProfileName` on the main thread while it draws the
/// chart, so every write must happen on the main actor. Home's setup task used to write it from a
/// background thread, which ThreadSanitizer reported as a data race.
@MainActor @Suite("Home active therapy profile name", .serialized) struct HomeActiveTherapyProfileNameTests {
    private let sport = TherapyProfileFixtures.profile("Sport", basal: [(0, 0.5)], sens: [(0, 70)], target: [(0, 120, 120)])

    /// Records whether each write the Observation registrar saw ran on the main thread.
    private final class WriteThreads: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [Bool] = []
        var onMain: [Bool] { lock.withLock { recorded } }
        func record(_ isMain: Bool) { lock.withLock { recorded.append(isMain) } }
    }

    private func makeState(manager: TherapyProfileManager, name: String?) -> Home.StateModel {
        let state = Home.StateModel()
        state.therapyProfileManager = manager
        state.activeTherapyProfileName = name
        return state
    }

    /// The registrar calls `onChange` on the thread that is about to write the property.
    private func trackWrites(of state: Home.StateModel) -> WriteThreads {
        let writes = WriteThreads()
        withObservationTracking {
            _ = state.activeTherapyProfileName
        } onChange: {
            writes.record(Thread.isMainThread)
        }
        return writes
    }

    /// Calls the update the way Home's setup task does: from a task that is not on the main actor.
    private func updateFromBackground(_ state: Home.StateModel) async {
        await Task.detached {
            await state.updateActiveTherapyProfileName()
        }.value
    }

    @Test("An update started off the main actor writes the name on the main thread") func backgroundUpdateWritesOnMain() async throws {
        let context = try await TherapyProfileTestContext.make()
        try await context.manager.save(sport, originalName: nil, baseFingerprint: nil)
        let state = makeState(manager: context.manager, name: nil)
        let writes = trackWrites(of: state)

        await updateFromBackground(state)

        #expect(state.activeTherapyProfileName == "Default")
        #expect(writes.onMain == [true])
    }

    @Test("With only Default, an update off the main actor clears the name on the main thread") func backgroundClearWritesOnMain(
    ) async throws {
        let context = try await TherapyProfileTestContext.make()
        let state = makeState(manager: context.manager, name: "Sport")
        let writes = trackWrites(of: state)

        await updateFromBackground(state)

        #expect(state.activeTherapyProfileName == nil)
        #expect(writes.onMain == [true])
    }

    @Test("A profile change notification updates the name") func profilesChangedUpdatesName() async throws {
        let context = try await TherapyProfileTestContext.make()
        let state = makeState(manager: context.manager, name: nil)
        try await context.manager.save(sport, originalName: nil, baseFingerprint: nil)
        let writes = trackWrites(of: state)

        // TherapyProfileManager notifies observers on the main queue.
        state.therapyProfilesDidChange()

        #expect(state.activeTherapyProfileName == "Default")
        #expect(writes.onMain == [true])
    }
}
