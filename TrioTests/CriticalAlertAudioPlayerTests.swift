import Foundation
import LoopKit
import Testing
@testable import Trio

/// Checks that the blocking audio calls stay off the main thread and run in order.
@MainActor
@Suite("Trio Alerts: CriticalAlertAudioPlayer threading", .serialized) struct CriticalAlertAudioPlayerTests {
    /// Records each call and its thread. A gate blocks `activateSession` (5 s at most).
    private final class RecordingAudioEngine: CriticalAlertAudioEngine, @unchecked Sendable {
        enum Call: Equatable {
            case activateSession
            case startPlayback
            case stopPlayback
            case deactivateSession
        }

        private let lock = NSLock()
        private var recorded: [(call: Call, onMainThread: Bool)] = []
        private let gate: DispatchSemaphore?
        private let activationError: Error?

        init(gate: DispatchSemaphore? = nil, activationError: Error? = nil) {
            self.gate = gate
            self.activationError = activationError
        }

        var calls: [Call] {
            lock.lock()
            defer { lock.unlock() }
            return recorded.map(\.call)
        }

        var anyCallOnMainThread: Bool {
            lock.lock()
            defer { lock.unlock() }
            return recorded.contains { $0.onMainThread }
        }

        private func record(_ call: Call) {
            let onMainThread = Thread.isMainThread
            lock.lock()
            recorded.append((call, onMainThread))
            lock.unlock()
        }

        func activateSession() throws {
            record(.activateSession)
            if let gate {
                _ = gate.wait(timeout: .now() + 5)
            }
            if let activationError { throw activationError }
        }

        func startLoopingPlayback(of _: URL) throws -> TimeInterval {
            record(.startPlayback)
            return 1.0
        }

        func stopPlayback() {
            record(.stopPlayback)
        }

        func deactivateSession() {
            record(.deactivateSession)
        }
    }

    private struct ActivationFailed: Error {}

    /// Polls without blocking the main actor.
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return true
    }

    @Test("Session activation and playback start run off the main thread") func audioWorkOffMain() async {
        let engine = RecordingAudioEngine()
        let player = CriticalAlertAudioPlayer(engine: engine)

        player.play(soundNamed: "critical.caf")
        let started = await waitUntil { player.isPlaying }
        #expect(started)
        #expect(engine.calls == [.activateSession, .startPlayback])

        player.stop()
        let stopped = await waitUntil { engine.calls.contains(.deactivateSession) }
        #expect(stopped)
        #expect(engine.calls == [.activateSession, .startPlayback, .stopPlayback, .deactivateSession])
        #expect(!engine.anyCallOnMainThread)
    }

    @Test("play() returns without waiting for a blocked audio session") func playDoesNotWaitForSession() async {
        let gate = DispatchSemaphore(value: 0)
        let engine = RecordingAudioEngine(gate: gate)
        let player = CriticalAlertAudioPlayer(engine: engine)

        let begin = Date()
        player.play(soundNamed: "critical.caf")
        let elapsed = Date().timeIntervalSince(begin)
        #expect(elapsed < 1)
        #expect(!player.isPlaying)

        let entered = await waitUntil { engine.calls.contains(.activateSession) }
        #expect(entered)
        gate.signal()

        let started = await waitUntil { player.isPlaying }
        #expect(started)
        player.stop()
        _ = await waitUntil { engine.calls.contains(.deactivateSession) }
        #expect(!engine.anyCallOnMainThread)
    }

    @Test("stop() right after play() stops the audio after it starts") func stopRightAfterPlay() async {
        let gate = DispatchSemaphore(value: 0)
        let engine = RecordingAudioEngine(gate: gate)
        let player = CriticalAlertAudioPlayer(engine: engine)

        player.play(soundNamed: "critical.caf")
        player.stop()
        gate.signal()

        let stopped = await waitUntil { engine.calls.contains(.deactivateSession) }
        #expect(stopped)
        #expect(engine.calls == [.activateSession, .startPlayback, .stopPlayback, .deactivateSession])

        try? await Task.sleep(nanoseconds: 200_000_000)
        #expect(!player.isPlaying)
        #expect(!engine.anyCallOnMainThread)
    }

    @Test("A slow audio start outlasting the fallback timer still plays a full burst") func slowStartKeepsAlarm() async {
        let gate = DispatchSemaphore(value: 0)
        let engine = RecordingAudioEngine(gate: gate)
        let player = CriticalAlertAudioPlayer(engine: engine, fallbackStopInterval: 0.1)

        player.play(soundNamed: "critical.caf")
        let entered = await waitUntil { engine.calls.contains(.activateSession) }
        #expect(entered)

        // The fallback timer fires during activation but must not cancel the audio.
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(!player.isPlaying)
        #expect(engine.calls == [.activateSession])

        gate.signal()
        let started = await waitUntil { player.isPlaying }
        #expect(started)

        // A 1 s sound gets a 6 s burst, so it outlasts the 0.1 s fallback.
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(player.isPlaying)
        #expect(engine.calls == [.activateSession, .startPlayback])

        player.stop()
        let stopped = await waitUntil { engine.calls.contains(.deactivateSession) }
        #expect(stopped)
        #expect(!engine.anyCallOnMainThread)
    }

    @Test("A failed session activation never plays and ends on the fallback timer") func activationFailure() async {
        let engine = RecordingAudioEngine(activationError: ActivationFailed())
        let player = CriticalAlertAudioPlayer(engine: engine, fallbackStopInterval: 0.5)

        player.play(soundNamed: "critical.caf")
        let entered = await waitUntil { engine.calls.contains(.activateSession) }
        #expect(entered)

        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(!player.isPlaying)
        #expect(engine.calls == [.activateSession])

        let stopped = await waitUntil { engine.calls.contains(.deactivateSession) }
        #expect(stopped)
        #expect(engine.calls == [.activateSession, .stopPlayback, .deactivateSession])
        #expect(!player.isPlaying)
        #expect(!engine.anyCallOnMainThread)
    }
}

@MainActor
@Suite("Trio Alerts: CriticalAlertAlarmScheduler") struct CriticalAlertAlarmSchedulerTests {
    @Test("A delayed alarm rings at its own time, an immediate one right away") func fireDate() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(CriticalAlertAlarmScheduler.fireDate(for: .delayed(interval: 7200), now: now) == now.addingTimeInterval(7200))
        #expect(CriticalAlertAlarmScheduler.fireDate(for: .delayed(interval: 0), now: now) > now)
        #expect(CriticalAlertAlarmScheduler.fireDate(for: .immediate, now: now) == now.addingTimeInterval(2))
    }

    private let system = FakeAlarmSystem()
    private let alert: LoopKit.Alert = {
        let content = LoopKit.Alert.Content(title: "Title", body: "Body", acknowledgeActionButtonLabel: "OK")
        return LoopKit.Alert(
            identifier: LoopKit.Alert.Identifier(managerIdentifier: "test", alertIdentifier: "delayed"),
            foregroundContent: content,
            backgroundContent: content,
            trigger: .delayed(interval: 7200)
        )
    }()

    private var alarmID: UUID { CriticalAlertAlarmScheduler.alarmID(for: alert.identifier) }

    @Test("Cancelling removes a scheduled alarm") func cancel() async throws {
        let scheduler = CriticalAlertAlarmScheduler(system: system)
        scheduler.scheduleAlarm(for: alert) {}
        try await system.finishScheduling()

        scheduler.cancelAlarm(for: alert.identifier)

        #expect(system.cancelled == [alarmID])
        #expect(system.alarms.isEmpty)
        #expect(!scheduler.isScheduledForLater(alert.identifier))
    }

    @Test("Re-arming cancels the old alarm and sets a new one") func rearm() async throws {
        let scheduler = CriticalAlertAlarmScheduler(system: system)
        scheduler.scheduleAlarm(for: alert) {}
        try await system.finishScheduling()

        scheduler.scheduleAlarm(for: alert) {}
        try await system.finishScheduling()

        #expect(system.cancelled == [alarmID])
        #expect(system.alarms == [alarmID])
        #expect(scheduler.isScheduledForLater(alert.identifier))
    }

    @Test("Re-arming while the first is still scheduling leaves the alarm to the newer one") func rearmInFlight() async throws {
        let scheduler = CriticalAlertAlarmScheduler(system: system)
        scheduler.scheduleAlarm(for: alert) {}
        scheduler.scheduleAlarm(for: alert) {}

        try await system.finishScheduling()
        try await system.finishScheduling()

        #expect(system.cancelled.isEmpty)
        #expect(system.alarms == [alarmID])
        #expect(scheduler.isScheduledForLater(alert.identifier))
    }

    @Test("A retraction while AlarmKit is still scheduling cancels the alarm") func retractInFlight() async throws {
        let scheduler = CriticalAlertAlarmScheduler(system: system)
        scheduler.scheduleAlarm(for: alert) {}
        scheduler.cancelAlarm(for: alert.identifier)
        #expect(system.cancelled.isEmpty)

        try await system.finishScheduling()

        #expect(system.cancelled == [alarmID])
        #expect(system.alarms.isEmpty)
        #expect(!scheduler.isScheduledForLater(alert.identifier))
    }
}

/// Holds each schedule call open until `finishScheduling`, like AlarmKit still working on it.
@MainActor private final class FakeAlarmSystem: AlarmSystem {
    let isAuthorized = true
    private(set) var alarms: [UUID] = []
    private(set) var cancelled: [UUID] = []
    private var pending: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []

    func isAlerting(id: UUID) -> Bool? { alarms.contains(id) ? false : nil }

    func schedule(id: UUID, alert _: LoopKit.Alert, fireDate _: Date) async {
        await withCheckedContinuation { pending.append((id, $0)) }
    }

    func cancel(id: UUID) {
        cancelled.append(id)
        alarms.removeAll { $0 == id }
    }

    func stop(id: UUID) {
        alarms.removeAll { $0 == id }
    }

    /// Completes the oldest open call and lets the scheduler react to it.
    func finishScheduling() async throws {
        while pending.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let call = pending.removeFirst()
        if !alarms.contains(call.id) { alarms.append(call.id) }
        call.continuation.resume()
        try await Task.sleep(for: .milliseconds(100))
    }
}
