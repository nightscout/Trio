import Foundation
@testable import GlucoseSmoothingCore
import Testing

/// The UKF's input preparation: the 12-minute gap cut, the 2-minute merge and the write-back.
@Suite("Glucose bucketing") struct GlucoseBucketingTests {
    private let anchor: Int64 = 1_700_000_000_000

    /// Build newest-first from (minuteOffset, value) pairs given oldest-first.
    private func series(_ pairs: [(Int, Double)]) -> [InMemoryGlucoseValue] {
        pairs.map { InMemoryGlucoseValue(timestamp: anchor + Int64($0.0) * 60000, value: $0.1) }
            .reversed()
    }

    /// The real tester trace (anonymized: minute-of-day offset + glucose), oldest-first.
    private func testerTrace() -> [(Int, Double)] {
        [
            (427, 72), (432, 71), (437, 77), (442, 69), (447, 70), (452, 91), (457, 82), (462, 99),
            (467, 105), (472, 111), (477, 115), (482, 129), (487, 125), (492, 146), (497, 152),
            (502, 146), (507, 151), (512, 157), (517, 163), (522, 173), (527, 171), (532, 155),
            (537, 151), (542, 163), (547, 150), (552, 152), (557, 144), (562, 136), (566, 124),
            (567, 116), (572, 110), (581, 102), (586, 86), (591, 85), (596, 85), (601, 75),
            (611, 80), (612, 65), (617, 78), (619, 70), (624, 84), (629, 85), (634, 96), (635, 98), (640, 86)
        ]
    }

    @Test("Regular 5-min data passes through unchanged") func regular5minDataPassesThroughUnchanged() throws {
        let s = series((0 ..< 20).map { ($0 * 5, 100.0 + Double($0)) })
        #expect(GlucoseBucketing.recentWindow(s) == s)
    }

    @Test("The window stops at the newest gap of 12 min or more") func windowStopsAtTheNewestGapOf12MinutesOrMore() throws {
        // 11 min 31 s rounds to 12 and cuts, as the exponential smoother counts it; 11 min does not.
        let anchorSeries = series([(0, 100), (5, 101), (10, 102)])
        var cut = anchorSeries
        cut.insert(InMemoryGlucoseValue(timestamp: anchor + 10 * 60000 + 691_000, value: 150), at: 0)
        #expect(GlucoseBucketing.recentWindow(cut).map(\.value) == [150])
        let kept = series([(0, 100), (5, 101), (10, 102), (21, 150)])
        #expect(GlucoseBucketing.recentWindow(kept).count == 4)
    }

    @Test("Readings 2 min apart or less are averaged") func readingsTwoMinutesApartOrLessAreAveraged() throws {
        let s = series([(0, 100), (5, 110), (6, 120), (7, 130), (12, 140)])
        let w = GlucoseBucketing.recentWindow(s)
        #expect(w.map(\.value) == [140, 120, 100], "the 5, 6 and 7 min readings merge to their mean")
        #expect(w[1].timestamp == anchor + 7 * 60000, "a merged point keeps its newest timestamp")
    }

    @Test("A gap is measured from the oldest reading of a merged point") func gapIsMeasuredFromTheOldestReadingOfAMergedPoint() throws {
        // 0 and -1.5 min merge; -12 is 10.5 min before the older of the pair, which rounds to 11.
        let s = [
            InMemoryGlucoseValue(timestamp: anchor, value: 100),
            InMemoryGlucoseValue(timestamp: anchor - 90000, value: 102),
            InMemoryGlucoseValue(timestamp: anchor - 12 * 60000, value: 104)
        ]
        #expect(GlucoseBucketing.recentWindow(s).count == 2)
    }

    @Test("The window stops at the newest error reading and leaves it out") func windowStopsAtErrorReading() throws {
        let s = series([(0, 100), (5, 38), (6, 101)])
        #expect(GlucoseBucketing.recentWindow(s).map(\.value) == [101])
        #expect(GlucoseBucketing.recentWindow(series([(0, 100), (5, 38)])).isEmpty)
    }

    // The 10:12 reading arrived a minute after 10:11; it used to split a segment and spike to raw.
    @Test("Sub-minute spacing no longer spikes to raw") func subMinuteSpacingSpikeRemoved() throws {
        let raw = series(testerTrace())
        let ts612 = anchor + Int64(612) * 60000
        let ts611 = anchor + Int64(611) * 60000

        let before = try #require(UnscentedKalmanFilter().smooth(raw).first { $0.timestamp == ts612 }?.smoothed)
        #expect(before < 68, "fed unmerged, 10:12 spikes down to about raw")

        let smoothed = UnscentedKalmanFilter().smooth(GlucoseBucketing.recentWindow(raw))
        let after612 = try #require(GlucoseBucketing.interpolatedSmoothed(at: ts612, grid: smoothed))
        let after611 = try #require(GlucoseBucketing.interpolatedSmoothed(at: ts611, grid: smoothed))
        #expect(after612 > 70, "merged, 10:12 follows the smoothed trend")
        #expect(abs(after612 - after611) < 4, "no vertical jump at 10:11 to 10:12")
    }

    // Interpolation clamps to the grid endpoints outside the grid's time span.
    @Test("Interpolation clamps at the grid edges") func interpolationClampsAtEdges() throws {
        var grid = series((0 ..< 5).map { ($0 * 5, 100.0) })
        for i in grid.indices { grid[i].smoothed = grid[i].value } // newest-first, all 100
        let newest = grid[0].timestamp, oldest = try #require(grid.last).timestamp
        #expect(abs((GlucoseBucketing.interpolatedSmoothed(at: newest + 60000, grid: grid) ?? .nan) - 100) <= 1E-9)
        #expect(abs((GlucoseBucketing.interpolatedSmoothed(at: oldest - 60000, grid: grid) ?? .nan) - 100) <= 1E-9)
    }
}
