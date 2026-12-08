import AudioToolbox
import AVFoundation
import MediaPlayer
import UIKit

/// The blocking half of critical-alert audio: `AVAudioSession` activation and
/// `AVAudioPlayer` start/stop. These calls can stall for a long time while the
/// audio server brings up output (seen for 90 s on the iOS simulator, and
/// Apple documents session activation as blocking), so
/// `CriticalAlertAudioPlayer` only ever calls them on its own serial audio
/// queue, never on the main thread. Injectable so tests can check that.
protocol CriticalAlertAudioEngine: AnyObject, Sendable {
    /// Configure and activate the `.playback` session.
    func activateSession() throws
    /// Start looping playback of `url` and return the sound's length in seconds.
    func startLoopingPlayback(of url: URL) throws -> TimeInterval
    /// Stop playback if any. Safe to call when not playing.
    func stopPlayback()
    /// Deactivate the session, letting other audio resume.
    func deactivateSession()
}

enum CriticalAlertAudioEngineError: Error {
    /// `AVAudioPlayer.play()` returned false.
    case playbackDidNotStart
}

/// `AVAudioSession` + `AVAudioPlayer` implementation. Not thread-safe on its
/// own: every call comes from `CriticalAlertAudioPlayer`'s serial audio queue,
/// which is what makes the `@unchecked Sendable` sound.
final class SystemCriticalAlertAudioEngine: CriticalAlertAudioEngine, @unchecked Sendable {
    private var player: AVAudioPlayer?

    func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        // .playback ignores the silent switch and Focus modes. Must be
        // mixable: iOS refuses to activate a non-mixable session from
        // the background (AVAudioSessionErrorCodeCannotInterruptOthers,
        // 560557684 "Session activation failed"). .duckOthers +
        // .mixWithOthers ducks/mixes our alarm over other audio instead
        // of failing outright. Mixable .playback still plays at full
        // volume when nothing else is active and still bypasses the
        // silent switch.
        try session.setCategory(.playback, mode: .default, options: [.duckOthers, .mixWithOthers])
        try session.setActive(true, options: [])
    }

    func startLoopingPlayback(of url: URL) throws -> TimeInterval {
        let p = try AVAudioPlayer(contentsOf: url)
        p.numberOfLoops = -1
        p.volume = 1.0
        p.prepareToPlay()
        guard p.play() else { throw CriticalAlertAudioEngineError.playbackDidNotStart }
        player = p
        return p.duration
    }

    func stopPlayback() {
        player?.stop()
        player = nil
    }

    func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }
}

@MainActor
final class CriticalAlertAudioPlayer {
    private let engine: CriticalAlertAudioEngine
    /// Serial, so a `stop()` always runs after the `play()` before it and a
    /// stopped alarm can't start sounding afterwards.
    private let audioQueue: DispatchQueue
    /// How long vibration runs before audio has started (or if it fails).
    private let fallbackStopInterval: TimeInterval
    private var stopTimer: Timer?
    private var vibrationTimer: Timer?
    /// Bumped by every `play()` and `stop()`, so a late result from the audio
    /// queue for an alarm that has since been stopped or replaced is ignored.
    private var generation = 0
    /// Audio work has been handed to the audio queue and not stopped since.
    private var audioRequested = false
    /// The audio queue hasn't reported back yet for the current alarm.
    private var audioStartPending = false
    private var audioStarted = false

    private let vibrationInterval: TimeInterval = 2.0
    /// System volume floor for critical alarms. The alarm has to be audible
    /// with the ringer down, but forcing 100% wakes the whole household and
    /// leaves the user no way to turn it down. Raise only up to this floor;
    /// anything already louder is left alone.
    private let minimumSystemVolume: Float = 0.5
    private let volumeBooster = SystemVolumeBooster()

    var isPlaying: Bool { audioStarted }

    init(
        engine: CriticalAlertAudioEngine = SystemCriticalAlertAudioEngine(),
        audioQueue: DispatchQueue = DispatchQueue(label: "org.nightscout.Trio.CriticalAlertAudio", qos: .userInteractive),
        fallbackStopInterval: TimeInterval = CriticalAlertAudioPlayer.minBurstDuration
    ) {
        self.engine = engine
        self.audioQueue = audioQueue
        self.fallbackStopInterval = fallbackStopInterval
    }

    /// Shortest an alarm rings. A floor, not a cap: whole passes of the sound
    /// run until it is reached, so a short tone repeats and a long one plays
    /// through once rather than being cut off mid-phrase.
    nonisolated static let minBurstDuration: TimeInterval = 6

    /// Longest an alarm rings, so an unexpectedly long sound can't run on.
    nonisolated static let maxBurstDuration: TimeInterval = 30

    /// Whole passes of `duration`, enough to reach `minBurstDuration`, capped.
    nonisolated static func burstDuration(forSoundOfDuration duration: TimeInterval) -> TimeInterval {
        guard duration > 0 else { return minBurstDuration }
        let passes = max(1, Int((minBurstDuration / duration).rounded(.up)))
        return min(maxBurstDuration, duration * Double(passes))
    }

    /// Burst length for a bundled sound, or the floor if it can't be read.
    nonisolated static func burstDuration(forSoundNamed soundName: String) -> TimeInterval {
        guard let url = soundURL(named: soundName), let p = try? AVAudioPlayer(contentsOf: url) else {
            return minBurstDuration
        }
        return burstDuration(forSoundOfDuration: p.duration)
    }

    nonisolated private static func soundURL(named soundName: String) -> URL? {
        let resource = (soundName as NSString).deletingPathExtension
        let ext = (soundName as NSString).pathExtension.isEmpty ? "caf" : (soundName as NSString).pathExtension
        return Bundle.main.url(forResource: resource, withExtension: ext)
            ?? Bundle.main.url(forResource: "critical", withExtension: "caf")
    }

    /// Play one burst of a bundled critical alert sound (see
    /// `burstDuration`), then stop on its own. `retractAlert` /
    /// `handleAcknowledgement` in `BaseTrioAlertManager` can end it sooner.
    /// `.playback` audio session gives the app a privileged background state
    /// so the alarm plays even if the user has the screen locked.
    ///
    /// Returns at once: vibration starts here, and the session activation and
    /// playback start, which can block, run on the audio queue.
    func play(soundNamed soundName: String = "critical.caf") {
        stop()
        generation &+= 1
        let playGeneration = generation

        startVibration()
        // Bounds vibration if the audio setup below fails; re-armed to the
        // sound's burst length once it is known.
        scheduleStop(after: fallbackStopInterval)

        guard let url = Self.soundURL(named: soundName) else {
            error(.alerts, "Critical alert sound \(soundName) and fallback sound missing, audio fallback unavailable")
            return
        }

        audioRequested = true
        audioStartPending = true
        let engine = self.engine
        audioQueue.async { [weak self] in
            do {
                try engine.activateSession()
            } catch let sessionError {
                error(.alerts, "Critical alert audio playback failed", error: sessionError)
                Task { @MainActor in
                    self?.audioStartFinished(generation: playGeneration, sessionActive: false, soundDuration: nil)
                }
                return
            }

            var soundDuration: TimeInterval?
            do {
                soundDuration = try engine.startLoopingPlayback(of: url)
            } catch CriticalAlertAudioEngineError.playbackDidNotStart {
                error(.alerts, "Critical alert audio did not start for \(url.lastPathComponent)")
                engine.deactivateSession()
            } catch let playbackError {
                error(.alerts, "Critical alert audio playback failed", error: playbackError)
            }
            let startedDuration = soundDuration
            Task { @MainActor in
                self?.audioStartFinished(generation: playGeneration, sessionActive: true, soundDuration: startedDuration)
            }
        }
    }

    /// Back on main with the audio queue's result for the alarm started by
    /// `play()` number `generation`. A stale result is dropped: the
    /// `stop()` that superseded it has already been queued behind the start.
    private func audioStartFinished(generation: Int, sessionActive: Bool, soundDuration: TimeInterval?) {
        guard generation == self.generation else { return }
        audioStartPending = false
        if sessionActive {
            volumeBooster.boost(to: minimumSystemVolume)
        }
        guard let soundDuration else {
            // Audio failed. Vibration runs out on the stop timer, unless that
            // already fired while the audio was starting.
            if stopTimer == nil { stop() }
            return
        }
        audioStarted = true
        let burst = Self.burstDuration(forSoundOfDuration: soundDuration)
        scheduleStop(after: burst)
        info(
            .alerts,
            "Critical alert audio started, sound length \(String(format: "%.2f", soundDuration)) s, burst \(String(format: "%.2f", burst)) s"
        )
    }

    private func scheduleStop(after interval: TimeInterval) {
        stopTimer?.invalidate()
        stopTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] timer in
            // Scheduled on the main run loop, so handle the fire right here.
            // A hop through a Task could run after this timer was replaced
            // and stop the new burst just after the sound starts.
            MainActor.assumeIsolated {
                guard let self, timer === self.stopTimer else { return }
                self.stopTimerFired()
            }
        }
    }

    private func stopTimerFired() {
        stopTimer = nil
        guard audioStartPending else {
            stop()
            return
        }
        // The audio server is slow to start. End the vibration on time, but
        // keep the pending audio: `audioStartFinished` arms a full burst once
        // it sounds, so a slow start doesn't cut the alarm short.
        vibrationTimer?.invalidate()
        vibrationTimer = nil
    }

    private func startVibration() {
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        vibrationTimer = Timer.scheduledTimer(withTimeInterval: vibrationInterval, repeats: true) { _ in
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
    }

    /// Stop playback if any. Safe to call when not playing. Returns at once;
    /// the audio is stopped and the session deactivated on the audio queue,
    /// after any start still queued there.
    func stop() {
        guard audioRequested || stopTimer != nil || vibrationTimer != nil else { return }
        generation &+= 1
        let wasAudioRequested = audioRequested
        audioRequested = false
        audioStartPending = false
        audioStarted = false
        stopTimer?.invalidate()
        stopTimer = nil
        vibrationTimer?.invalidate()
        vibrationTimer = nil
        volumeBooster.restore()
        if wasAudioRequested {
            let engine = self.engine
            audioQueue.async {
                engine.stopPlayback()
                engine.deactivateSession()
            }
        }
        debug(.alerts, "Critical alert audio stopped")
    }
}

/// Best-effort override of the system output volume.
///
/// iOS has no public API to set the hardware volume. `MPVolumeView` hosts a
/// `UISlider` that drives the system volume when its value changes — the
/// long-standing workaround. Used ONLY for critical-alert audio on builds
/// without the Critical Alerts entitlement: without it an urgent-low alarm
/// can be silent when the ringer is down overnight.
///
/// Raises the system volume to a floor, never to maximum, and never lowers a
/// user who is already louder than the floor.
///
/// Best-effort: the slider only populates once the hosting view is in an
/// on-screen window, so it may no-op when the app is fully backgrounded. The
/// alarm's audio and vibration run regardless. Pre-boost level is restored on
/// `restore()` unless the user manually changed the volume in the meantime.
@MainActor private final class SystemVolumeBooster {
    private let volumeView = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 1, height: 1))
    private var savedVolume: Float?
    private var targetVolume: Float?
    private var generation = 0

    func boost(to target: Float) {
        guard let window = Self.activeWindow() else { return }
        attach(to: window)
        generation &+= 1
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, gen == self.generation, let slider = self.slider() else { return }
            let current = slider.value
            guard current < target else { return }
            self.savedVolume = current
            self.targetVolume = target
            slider.setValue(target, animated: false)
        }
    }

    func restore() {
        generation &+= 1
        if let saved = savedVolume,
           let target = targetVolume,
           let slider = slider(),
           abs(slider.value - target) < 0.05
        {
            slider.setValue(saved, animated: false)
        }
        savedVolume = nil
        targetVolume = nil
        volumeView.removeFromSuperview()
    }

    private func attach(to window: UIWindow) {
        volumeView.alpha = 0.0001
        volumeView.isUserInteractionEnabled = false
        if volumeView.superview !== window {
            volumeView.removeFromSuperview()
            window.addSubview(volumeView)
        }
    }

    private func slider() -> UISlider? {
        volumeView.subviews.compactMap { $0 as? UISlider }.first
    }

    private static func activeWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.first { $0.activationState == .foregroundActive }
        return active?.windows.first(where: { $0.isKeyWindow })
            ?? active?.windows.first
            ?? scenes.flatMap(\.windows).first
    }
}
