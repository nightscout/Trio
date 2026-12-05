import Foundation
import Swinject
import Testing
@testable import Trio

/// Pins the fix for a data race in `Swinject.Container.incrementResolutionDepth`.
///
/// Services keep the resolver Swinject passes to their factory (`BaseRouter`, `Injectable` types) and resolve from it
/// later on other threads. Every way of reaching the container must therefore take the one lock that `TrioResolver`
/// sets up, not only the resolver `TrioApp` hands out.
@Suite("Resolver Synchronization Tests", .serialized) struct ResolverSynchronizationTests {
    /// How a resolve reaches the container.
    enum EntryPoint: String, CaseIterable, Sendable {
        /// The resolver `TrioResolver.make` returns, which `TrioApp.resolver` hands out.
        case appResolver
        /// The resolver a factory received and a service kept, as `BaseRouter` does.
        case storedFactoryResolver
        /// `@Injected` properties filled by `injectServices` from a stored resolver, as `TelemetryAttestor` does.
        case injectServices
    }

    /// Records what the probe factories see. Its lock is separate from the container's.
    private final class Probe: @unchecked Sendable {
        let blockerEntered = DispatchSemaphore(value: 0)
        let releaseBlocker = DispatchSemaphore(value: 0)

        private let lock = NSLock()
        private var blockerRunning = false
        private var observations: [Bool] = []
        private var outerRunning = 0
        private var outerPeak = 0
        private var outerTotal = 0

        /// For each `Marker` created, whether a `Blocker` factory was running at that moment.
        var markerObservations: [Bool] { lock.withLock { observations } }
        /// The most `Outer` factories that ran at the same time.
        var peakOuterResolves: Int { lock.withLock { outerPeak } }
        var totalOuterResolves: Int { lock.withLock { outerTotal } }

        func blockerStarted() {
            lock.withLock { blockerRunning = true }
            blockerEntered.signal()
        }

        func blockerFinished() {
            lock.withLock { blockerRunning = false }
        }

        func markerCreated() {
            lock.withLock { observations.append(blockerRunning) }
        }

        func outerStarted() {
            lock.withLock {
                outerRunning += 1
                outerTotal += 1
                outerPeak = max(outerPeak, outerRunning)
            }
        }

        func outerFinished() {
            lock.withLock { outerRunning -= 1 }
        }
    }

    /// Keeps the resolver its factory received, like `BaseRouter`.
    private final class ResolverHolder {
        let resolver: Resolver

        init(resolver: Resolver) {
            self.resolver = resolver
        }
    }

    /// Its factory stays running until the test releases it, holding whatever lock the resolve took.
    private final class Blocker {}

    /// Its factory records whether a `Blocker` factory was running.
    private final class Marker {}

    /// Its factory resolves `Inner` re-entrantly through the resolver it was given.
    private final class Outer {}

    private final class Inner {}

    /// Fills `@Injected` properties from a resolver, like `TelemetryAttestor`.
    private final class InjectedConsumer<Service>: Injectable {
        @Injected() var service: Service!

        init(resolver: Resolver) {
            injectServices(resolver)
        }
    }

    private struct ProbeAssembly: Assembly {
        let probe: Probe

        func assemble(container: Container) {
            let probe = self.probe

            container.register(ResolverHolder.self) { r in ResolverHolder(resolver: r) }

            container.register(Blocker.self) { _ in
                probe.blockerStarted()
                // Bounded so a regression fails the test instead of hanging it
                _ = probe.releaseBlocker.wait(timeout: .now() + 10)
                probe.blockerFinished()
                return Blocker()
            }.inObjectScope(.transient)

            container.register(Marker.self) { _ in
                probe.markerCreated()
                return Marker()
            }.inObjectScope(.transient)

            container.register(Outer.self) { r in
                probe.outerStarted()
                _ = r.resolve(Inner.self)
                probe.outerFinished()
                return Outer()
            }.inObjectScope(.transient)

            container.register(Inner.self) { _ in Inner() }.inObjectScope(.transient)
        }
    }

    private static func makeResolvers() throws -> (probe: Probe, app: Resolver, stored: Resolver) {
        let probe = Probe()
        let app = TrioResolver.make([ProbeAssembly(probe: probe)])
        let stored = try #require(app.resolve(ResolverHolder.self)).resolver
        return (probe, app, stored)
    }

    @discardableResult private static func resolve<Service>(
        _: Service.Type,
        through entryPoint: EntryPoint,
        app: Resolver,
        stored: Resolver
    ) -> Service? {
        switch entryPoint {
        case .appResolver:
            return app.resolve(Service.self)
        case .storedFactoryResolver:
            return stored.resolve(Service.self)
        case .injectServices:
            return InjectedConsumer<Service>(resolver: stored).service
        }
    }

    @Test("Factories receive the same synchronized resolver the app hands out") func factoriesReceiveAppResolver() throws {
        let (_, app, stored) = try Self.makeResolvers()

        // A wrapper that locks only the outer resolver (the old LockedResolver) would hand factories something else
        #expect(stored as AnyObject === app as AnyObject)
    }

    @Test(
        "A resolve waits while another thread is inside a factory",
        arguments: EntryPoint.allCases
    ) func resolvesAreMutuallyExclusive(entryPoint: EntryPoint) throws {
        let (probe, app, stored) = try Self.makeResolvers()
        let finished = DispatchGroup()

        DispatchQueue.global().async(group: finished) {
            Self.resolve(Blocker.self, through: .appResolver, app: app, stored: stored)
        }
        #expect(probe.blockerEntered.wait(timeout: .now() + 10) == .success)

        let markerResolved = DispatchSemaphore(value: 0)
        DispatchQueue.global().async(group: finished) {
            Self.resolve(Marker.self, through: entryPoint, app: app, stored: stored)
            markerResolved.signal()
        }
        // Behind the shared lock the marker cannot be created until the blocker factory returns, so it always records
        // false. Without the lock it is created at once and records true. The timeout only bounds the wait.
        _ = markerResolved.wait(timeout: .now() + 1)
        probe.releaseBlocker.signal()

        #expect(finished.wait(timeout: .now() + 10) == .success)
        #expect(probe.markerObservations == [false])
    }

    @Test(
        "Concurrent re-entrant resolves from many queues never overlap or deadlock"
    ) func concurrentResolvesAreSerialized() throws {
        let (probe, app, stored) = try Self.makeResolvers()
        let queues = (0 ..< 8).map { DispatchQueue(label: "org.nightscout.Trio.ResolverSynchronizationTests.\($0)") }
        let entryPoints = EntryPoint.allCases
        let iterations = 300
        let finished = DispatchGroup()

        for index in 0 ..< iterations {
            queues[index % queues.count].async(group: finished) {
                Self.resolve(Outer.self, through: entryPoints[index % entryPoints.count], app: app, stored: stored)
            }
        }

        // A lock-order deadlock fails here instead of hanging the suite
        #expect(finished.wait(timeout: .now() + 30) == .success)
        #expect(probe.totalOuterResolves == iterations)
        #expect(probe.peakOuterResolves == 1)
    }
}
