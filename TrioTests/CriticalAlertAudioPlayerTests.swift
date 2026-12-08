import Foundation
import Testing
@testable import Trio

/// `AVAudioSession` activation and `AVAudioPlayer.play()` can block for a long
/// time (90 s on the simulator in the TandemKit stress harness). These tests
/// pin that `CriticalAlertAudioPlayer` keeps that work off the main thread
/// while still starting and stopping the alarm in order.
@MainActor
@Suite("Trio Alerts: CriticalAlertAudioPlayer threading", .serialized) struct CriticalAlertAudioPlayerTests {
    /// Records each call and whether it ran on the main thread. With a gate,
    /// `activateSession` blocks until the gate is signalled (5 s at most, so a
    /// regression fails the test instead of hanging it).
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

    /// Polls without blocking the main actor, so main-actor hops from the
    /// audio queue can run while we wait.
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
        // The gate holds activateSession for up to 5 s; a synchronous call
        // would show up here as play() taking that long.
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
        // Serial audio queue: the stop lands behind the start, never before
        // it, so a stopped alarm can't be left sounding.
        #expect(engine.calls == [.activateSession, .startPlayback, .stopPlayback, .deactivateSession])

        // The start's late report back to main must not mark the stopped
        // alarm as playing.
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

        // The fallback timer fires while activation is still blocked. It
        // ends vibration but must not cancel the pending audio.
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(!player.isPlaying)
        #expect(engine.calls == [.activateSession])

        gate.signal()
        let started = await waitUntil { player.isPlaying }
        #expect(started)

        // The 1 s test sound gets a 6 s burst once it starts, so it is still
        // sounding well past the 0.1 s fallback interval.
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

        // The failure comes back to main, but vibration keeps going until
        // the fallback timer rather than stopping at once.
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(!player.isPlaying)
        #expect(engine.calls == [.activateSession])

        // Then the timer ends the alarm and tidies up on the audio queue.
        let stopped = await waitUntil { engine.calls.contains(.deactivateSession) }
        #expect(stopped)
        #expect(engine.calls == [.activateSession, .stopPlayback, .deactivateSession])
        #expect(!player.isPlaying)
        #expect(!engine.anyCallOnMainThread)
    }
}
