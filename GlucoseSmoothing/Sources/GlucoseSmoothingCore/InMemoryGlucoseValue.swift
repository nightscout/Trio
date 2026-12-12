// Mirrors AndroidAPS `InMemoryGlucoseValue` (AGPL-3.0) for the UKF port. See ACKNOWLEDGEMENTS.md.
import Foundation

/// One CGM reading as the UKF reads it (`timestamp`, `value`) and writes it (`smoothed`).
/// `smooth()` takes these newest-first.
public struct InMemoryGlucoseValue: Equatable, Sendable {
    /// Epoch milliseconds.
    public var timestamp: Int64
    /// Raw glucose reading, mg/dL.
    public var value: Double
    /// Output: smoothed glucose, mg/dL. `nil` until the smoother writes it.
    public var smoothed: Double?

    public init(timestamp: Int64, value: Double, smoothed: Double? = nil) {
        self.timestamp = timestamp
        self.value = value
        self.smoothed = smoothed
    }
}
