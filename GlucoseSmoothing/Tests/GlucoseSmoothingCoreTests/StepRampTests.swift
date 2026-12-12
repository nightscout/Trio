import Foundation
@testable import GlucoseSmoothingCore
import Testing

/// Step and ramp responses of the two smoothers as oref receives them: each 5-min reading is added in
/// turn, the whole history is smoothed as FetchGlucoseManager does it (the UKF through the bucketing,
/// one instance carrying its learned state), and the newest stored value and its delta from the value
/// 5 min earlier are read back. Traces are synthetic and noise-free.
@Suite("Step and ramp responses") struct StepRampTests {
    struct Cycle {
        let minute: Double
        let raw: Double
        let rawDelta: Double
        let exp: Double
        let expDelta: Double
        let ukf: Double
        let ukfDelta: Double
    }

    /// Readings as (minute, value), oldest-first. Returns one cycle per reading from `from` onwards.
    static func replay(_ readings: [(Double, Double)], from: Int) -> [Cycle] {
        let base: Int64 = 1_700_000_000_000
        let engine = UnscentedKalmanFilter()
        var out: [Cycle] = []
        for n in 1 ... readings.count {
            let history = Array(readings.prefix(n))
            let ts = history.map { base + Int64($0.0 * 60000) }
            let exp = ExponentialSmoother.smooth(
                values: history.map { Int($0.1.rounded()) },
                dates: ts.map { Date(timeIntervalSince1970: Double($0) / 1000) }
            )
            let window = GlucoseBucketing
                .recentWindow(zip(ts, history).reversed().map { InMemoryGlucoseValue(timestamp: $0.0, value: $0.1.1) })
            let grid = window.count >= 4 ? engine.smooth(window) : []
            func ukf(_ i: Int) -> Double {
                let raw = max(history[i].1.rounded(), 39)
                guard !grid.isEmpty, let s = GlucoseBucketing.interpolatedSmoothed(at: ts[i], grid: grid) else { return raw }
                return max(s.rounded(), 39)
            }
            func expAt(_ i: Int) -> Double {
                exp[i].map { NSDecimalNumber(decimal: $0).doubleValue } ?? max(history[i].1.rounded(), 39)
            }
            guard n - 1 >= from, n >= 2 else { continue }
            let i = n - 1
            // With no reading 2.5 to 7.5 min earlier oref's delta is 0 (getGlucoseStatus)
            let contiguous = history[i].0 - history[i - 1].0 <= 7.5
            out.append(Cycle(
                minute: history[i].0,
                raw: history[i].1, rawDelta: contiguous ? history[i].1 - history[i - 1].1 : 0,
                exp: expAt(i), expDelta: contiguous ? expAt(i) - expAt(i - 1) : 0,
                ukf: ukf(i), ukfDelta: contiguous ? ukf(i) - ukf(i - 1) : 0
            ))
        }
        return out
    }

    /// 2 h flat at `start`, then the event from minute 120.
    static func trace(start: Double, minutes: Int = 180, _ after: (Double) -> Double) -> [(Double, Double)] {
        stride(from: 0, through: Double(minutes), by: 5).map { m in (m, m < 120 ? start : after(m - 120)) }
    }

    static let scenarios: [(String, [(Double, Double)])] = [
        ("Drop -2 mg/dL/min from 160", trace(start: 160) { 160 - 2 * $0 }),
        ("Drop -3 mg/dL/min from 180", trace(start: 180) { 180 - 3 * $0 }),
        ("Drop -4 mg/dL/min from 200", trace(start: 200) { 200 - 4 * $0 }),
        ("Rise +3 mg/dL/min, plateau at 180", trace(start: 120) { min(120 + 3 * $0, 180) }),
        ("Calibration step +25", trace(start: 120) { _ in 145 }),
        ("Calibration step -25", trace(start: 120) { _ in 95 }),
        (
            "Gap 30 min, rise ends inside it, plateau at 160",
            trace(start: 100, minutes: 210) { min(100 + 3 * $0, 160) }.filter { !($0.0 > 120 && $0.0 < 150) }
        ),
        (
            "Gap 60 min, rise ends inside it, plateau at 220",
            trace(start: 100, minutes: 240) { min(100 + 3 * $0, 220) }.filter { !($0.0 > 120 && $0.0 < 180) }
        ),
        (
            "Gap 30 min, rise of +2 mg/dL/min goes on after it to 220",
            trace(start: 100, minutes: 240) { min(100 + 2 * $0, 220) }.filter { !($0.0 > 120 && $0.0 < 150) }
        ),
        ("Single 38 at 125 min in flat 150", trace(start: 150) { _ in 150 }.map { $0.0 == 125 ? ($0.0, 38) : $0 }),
        (
            "Single 38 at 125 min in a +2 mg/dL/min rise",
            trace(start: 100, minutes: 240) { min(100 + 2 * $0, 220) }.map { $0.0 == 125 ? ($0.0, 38) : $0 }
        )
    ]

    static func cycles(_ readings: [(Double, Double)]) -> [Cycle] {
        replay(readings, from: readings.firstIndex { $0.0 >= 115 } ?? 0)
    }

    /// Prints the table quoted in the PR; no assertions, so it runs only when asked for.
    @Test(
        "Print the step and ramp table",
        .enabled(if: ProcessInfo.processInfo.environment["PRINT_STEP_RAMP"] != nil)
    ) func printTable() {
        func d(_ v: Double) -> String { String(format: "%5.0f", v) }
        for (name, readings) in Self.scenarios {
            print("\n\(name)\nmin   raw  Δraw |  exp  Δexp |  ukf  Δukf")
            for c in Self.cycles(readings).prefix(10) {
                print(
                    String(format: "%3.0f %5.0f", c.minute, c.raw) + " \(d(c.rawDelta)) | " + String(format: "%4.0f", c.exp)
                        + " \(d(c.expDelta)) | " + String(format: "%4.0f", c.ukf) + " \(d(c.ukfDelta))"
                )
            }
        }
    }

    @Test("In every scenario the UKF's level is no further from raw than the exponential's, to 1 mg/dL") func ukfLevelNoFurther() {
        for (name, readings) in Self.scenarios {
            for c in Self.cycles(readings) {
                #expect(abs(c.ukf - c.raw) <= abs(c.exp - c.raw) + 1, "\(name) at \(c.minute) min")
            }
        }
    }

    @Test("Drop onset: the UKF's delta understates the first two cycles and is within 2 mg/dL of raw by the third") func dropOnset() throws {
        for (name, readings) in Self.scenarios.prefix(3) {
            let after = Self.cycles(readings).filter { $0.minute > 120 }
            try #require(after.count >= 3)
            let raw = after[0].rawDelta
            #expect(after[0].ukfDelta > raw && after[1].ukfDelta > raw, "\(name): first two cycles understated")
            #expect(abs(after[2].ukfDelta - raw) <= 2, "\(name): third cycle")
        }
    }

    @Test("A rise that stops overshoots the plateau less with the UKF than with exponential") func plateauOvershoot() {
        let rise = Self.cycles(Self.scenarios[3].1)
        #expect((rise.map(\.ukf).max() ?? 0) < (rise.map(\.exp).max() ?? 0))
    }
}
