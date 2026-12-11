import Foundation
import Testing

@testable import Trio

/// `BaseAPSManager.isSuspended` and `isManualTempBasal` are `@Persisted`, written on the main thread by the
/// pump's Combine sinks and read on the loop's thread by `NotLoopingMonitor` when it decides whether to arm
/// the not-looping alarm. `lastLoopDate` is written from the loop's task and read elsewhere. ThreadSanitizer
/// reported the first pair as a Swift access race: the wrapper's setter was `mutating`, so every write was
/// a write access to the owner's stored `_isSuspended` while another thread read it.
///
/// These tests pin the contract that keeps that from coming back: the wrapper holds no value of its own,
/// its setter does not mutate it, and the value itself is synchronized by its storage.
@Suite("Persisted wrapper thread safety") struct PersistedThreadSafetyTests {
    /// Same shape as `BaseAPSManager`: a class that owns `@Persisted` properties and is shared across threads.
    private final class Owner: @unchecked Sendable {
        @Persisted var counter: Int
        @Persisted var observed: Int {
            didSet { didSetCount += 1 }
        }

        /// Only touched from one thread, in `didSetStillFires`.
        var didSetCount = 0

        init(storage: KeyValueStorage) {
            _counter = Persisted(wrappedValue: 0, key: "PersistedThreadSafetyTests.counter", storage: storage)
            _observed = Persisted(wrappedValue: 0, key: "PersistedThreadSafetyTests.observed", storage: storage)
        }
    }

    private final class LockedCount: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func increment() {
            lock.lock()
            defer { lock.unlock() }
            count += 1
        }

        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }

    /// A private defaults suite per test, so tests never touch the app's own values or each other's.
    private static func withDefaults(_ body: (UserDefaults) async throws -> Void) async rethrows {
        let suiteName = "PersistedThreadSafetyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        try await body(defaults)
    }

    @Test("Writing goes to storage without mutating the wrapper") func setterIsNonmutating() async {
        await Self.withDefaults { defaults in
            // Assigning through a `let` only compiles while the setter is `nonmutating`. A mutating setter turns
            // every write into a write access to the owner's stored wrapper, which is the race this pins.
            let persisted = Persisted(wrappedValue: false, key: "PersistedThreadSafetyTests.flag", storage: defaults)
            persisted.wrappedValue = true
            #expect(persisted.wrappedValue == true)

            // A copy reads and writes the same value, because the value lives in storage, not in the wrapper.
            let copy = persisted
            copy.wrappedValue = false
            #expect(persisted.wrappedValue == false)
            #expect(defaults.getValue(Bool.self, forKey: "PersistedThreadSafetyTests.flag") == false)
        }
    }

    @Test("A property observer on the owner still runs once per write") func didSetStillFires() async {
        await Self.withDefaults { defaults in
            // `BaseAPSManager.lastLoopDate` publishes from its `didSet`, which `NotLoopingMonitor` subscribes to.
            let owner = Owner(storage: defaults)
            owner.observed = 1
            owner.observed = 2
            owner.observed = 2
            #expect(owner.didSetCount == 3)
            #expect(owner.observed == 2)
        }
    }

    @Test("Main-thread writes and background reads stay consistent") func mainWritesBackgroundReads() async {
        await Self.withDefaults { defaults in
            let owner = Owner(storage: defaults)
            let writes = 1000

            // Writes run in order on the main thread, as the pump's sinks do, while readers on other threads
            // read the same property, as `NotLoopingMonitor` does. With one ordered writer, no reader may
            // see a value go backwards or a value that was never written.
            async let writerFinished: Void = Self.writeOnMain(owner, upTo: writes)
            let violations = await Self.readConcurrently(owner, readers: 8, readsPerReader: 1000, ceiling: writes)
            await writerFinished

            #expect(violations == 0)
            #expect(owner.counter == writes)
        }
    }

    @Test("Writes from several queues leave one of the written values") func writesFromSeveralQueues() async {
        await Self.withDefaults { defaults in
            let owner = Owner(storage: defaults)
            let writers = 8
            let writesPerWriter = 250

            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    DispatchQueue.concurrentPerform(iterations: writers) { writer in
                        for index in 1 ... writesPerWriter {
                            owner.counter = writer * writesPerWriter + index
                            _ = owner.counter
                        }
                    }
                    continuation.resume()
                }
            }

            // Every writer ends on its own last value, so the final value is one of those.
            let lastValues = Set((0 ..< writers).map { $0 * writesPerWriter + writesPerWriter })
            #expect(lastValues.contains(owner.counter))
        }
    }

    private static func writeOnMain(_ owner: Owner, upTo count: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            for value in 1 ... count {
                DispatchQueue.main.async { owner.counter = value }
            }
            // The main queue is serial, so this runs after every write above.
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    /// Returns how many reads saw a value lower than an earlier read on the same thread, or above `ceiling`.
    private static func readConcurrently(_ owner: Owner, readers: Int, readsPerReader: Int, ceiling: Int) async -> Int {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let violations = LockedCount()
                DispatchQueue.concurrentPerform(iterations: readers) { _ in
                    var previous = 0
                    for _ in 0 ..< readsPerReader {
                        let value = owner.counter
                        if value < previous || value > ceiling {
                            violations.increment()
                        }
                        previous = value
                    }
                }
                continuation.resume(returning: violations.value)
            }
        }
    }
}
