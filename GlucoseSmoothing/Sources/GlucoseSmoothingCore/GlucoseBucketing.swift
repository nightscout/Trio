import Foundation

/// Prepares stored readings for the UKF. Lists are newest-first.
public enum GlucoseBucketing {
    private static let msMin = 60000.0

    /// Readings after the newest gap of 12 min or more (rounded, as the exponential smoother counts
    /// it), with readings 2 min or less apart averaged into one point. Gaps are never filled, so the
    /// filter restarts after a gap and a close backfill pair cannot split a segment. The window also
    /// stops at the newest error reading (38 or below) and leaves it out, as the exponential smoother
    /// does at a 38: kept in, the UKF would start the next stretch from 38.
    public static func recentWindow(_ bg: [InMemoryGlucoseValue]) -> [InMemoryGlucoseValue] {
        var out: [InMemoryGlucoseValue] = []
        var merged = 1.0
        var groupOldest: Int64 = 0 // the gap is measured from the oldest reading of a merged point
        for reading in bg {
            if reading.value <= 38 { break }
            guard let last = out.last else {
                out.append(reading)
                groupOldest = reading.timestamp
                continue
            }
            let minutes = Double(last.timestamp - reading.timestamp) / msMin
            if minutes <= 2 {
                merged += 1
                out[out.count - 1].value = last.value + (reading.value - last.value) / merged
                groupOldest = reading.timestamp
                continue
            }
            if (Double(groupOldest - reading.timestamp) / msMin).rounded() >= 12 { break }
            out.append(reading)
            merged = 1
            groupOldest = reading.timestamp
        }
        return out
    }

    /// Linear interpolation of the smoothed values in `grid` (newest-first) at `timestamp`, clamped at
    /// the ends. Maps the smoothed points back onto stored rows, including rows a merge absorbed.
    public static func interpolatedSmoothed(at timestamp: Int64, grid: [InMemoryGlucoseValue]) -> Double? {
        guard !grid.isEmpty else { return nil }
        if timestamp >= grid[0].timestamp { return grid[0].smoothed }
        if let last = grid.last, timestamp <= last.timestamp { return last.smoothed }
        for i in 0 ..< (grid.count - 1) {
            let newer = grid[i], older = grid[i + 1]
            if timestamp <= newer.timestamp, timestamp >= older.timestamp {
                guard let sNewer = newer.smoothed, let sOlder = older.smoothed else { return newer.smoothed ?? older.smoothed }
                let span = Double(newer.timestamp - older.timestamp)
                if span <= 0 { return sNewer }
                let frac = Double(timestamp - older.timestamp) / span
                return sOlder + (sNewer - sOlder) * frac
            }
        }
        return grid[0].smoothed
    }
}
