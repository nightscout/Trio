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
}
