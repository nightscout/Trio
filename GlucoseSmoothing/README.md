# Glucose smoothing (`GlucoseSmoothingCore`)

CGM smoothing for Trio, used when Smooth Glucose Value is on under Settings › CGM.

- Adaptive (UKF): an unscented Kalman filter over glucose and its rate of change, with measurement
  noise learned from the sensor's own residuals, Huber-style down-weighting of outliers, process-noise
  inflation when a 2-of-3 gate sees a real trend, and a Rauch–Tung–Striebel backward pass that
  revises past points (the newest point, which dosing uses, is causal). It writes `smoothedGlucose`,
  which oref doses from, and replaces the exponential smoother in that role.
- Exponential: Trio's previous double-exponential smoother, ported from AndroidAPS
  `ExponentialSmoothingPlugin` and moved here from `FetchGlucoseManager` unchanged in arithmetic.
  It still runs every cycle so its value can be logged beside the UKF's, and the step/ramp tests
  compare the two.

Both values, the UKF's learned noise and any learning reset are logged at debug under the CGM category.

## Gaps and close readings

Before the UKF runs, `GlucoseBucketing.recentWindow` keeps only readings after the newest gap of
12 minutes or more, counted as the exponential smoother counts it, and averages readings 2 minutes
or less apart. Gaps are never filled. While fewer than 4 readings follow a gap, the raw value
(floored at 39) is stored, as the exponential smoother does. This differs from AndroidAPS, which
interpolates across every gap before any smoother runs.

## Provenance

`UnscentedKalmanFilter` ports AndroidAPS `UnscentedKalmanFilterPlugin.kt` (AGPL-3.0; written by
piecycle, May 2026, with refactors by Milos Kozak). See ACKNOWLEDGEMENTS.md. `UkfGoldenVectorTests` carries
over the Kotlin unit test's checks, and `UkfReferenceOutputTests` pins exact levels on fixed inputs
from an independent implementation that matched the Kotlin plugin to within 1e-6.

## Use

```swift
let engine = UnscentedKalmanFilter(sensorChangedSinceLastCall: { sensorSwapped })
let smoothed = engine.smooth(GlucoseBucketing.recentWindow(readings)) // readings newest-first
```

`smooth()` needs newest-first input; given oldest-first readings it forms no segment and returns
raw. The app's `UkfOrderingRegressionTest` guards the reversal in `FetchGlucoseManager`.

## Test

```
swift test --package-path GlucoseSmoothing
```

CI runs the same command. `StepRampTests` replays drop onsets, a rise to a plateau, calibration
steps and gaps one reading at a time and asserts on the newest stored value and its 5-minute delta
from each smoother. `PRINT_STEP_RAMP=1 swift test --package-path GlucoseSmoothing --filter
StepRampTests` prints them.

## Scope

A sensing change: an estimate of the glucose signal and its rate. No dosing or glycaemic outcome is
claimed from retrospective data.
