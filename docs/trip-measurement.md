# Free trip measurements

## Position

Locate, Start and ongoing measurements require full precision. Both coordinates must be finite, with longitude in −180…180° and latitude in −90…90°. Age is the check instant minus the measurement instant. The limits include 0 and 10 seconds and 0 and 30 metres of horizontal uncertainty. Speed and course are independent of these checks.

When local evidence supplies a clearance to an obstacle, turn or corridor edge, the uncertainty radius must be strictly smaller than that clearance. At 12 m clearance a radius of 11.9 m passes and 12 m fails. With no such evidence only the ordinary limits apply.

Measurement times must increase. At a later instant the same point is valid. For a changed point, require a WGS84 inverse solution and allow up to 50 m/s times the interval between fixes plus both uncertainty radii. This generous jump bound allows for fast craft and errors in both observations. With 2 m errors one second apart, 53.99 m passes and 54.01 m fails. A plausible 5 km change after 200 seconds can establish a new segment. No distance is credited between segments.

## Movement

Each segment starts with a fresh accumulator. For consecutive distinct points use the WGS84 inverse distance and initial bearing. A run needs two or more steps, each turning less than 90° from its predecessor, and a start-to-current displacement greater than both 1 m and the sum of the two endpoint uncertainties. Identical positions end the run. A turn of at least 90° starts a new candidate with that step. So does a step inside the uncertainty threshold at less than one third of the preceding measured rate, since the first scatter after arrival can still point along the course.

Once the run qualifies, credit all its measured steps and their intervals, then count each continuing step once. Stop marks never change this calculation. Pending movement confers no distance or moving time until confirmed. At 0.2 m/s with 2 m errors and one-second samples, the first 20 seconds cover only the combined uncertainty. The next sample establishes 4.2 m and credits all 21 seconds. Erratic short manoeuvres that never meet these bounds can be undercounted. Coherent position drift outside the reported uncertainty can resemble motion.

Run `make test FILTER=TripMeasurementTests`. The two-hour case uses the WGS84 equatorial radius as an independent reference. The first 45 minutes at 2 m/s contribute 5,400 m. After 20 minutes stationary and 10 minutes missing, the final 45 minutes at 3 m/s contribute 8,100 m. The 2,600 m change across the gap contributes nothing.

## What gets recorded

**Locate** runs one check. It releases GPS on success, cancellation, refusal or a 30-second timeout. **Start free trip** requests foreground access only if needed. A still-valid Locate fix saves its true observation time and radius. The departure clock starts at the tap. Otherwise the first reliable callback sets both home and the start clock. For a fix older than the start or Resume tap, keep the point as context and seed movement at the first observation on or after the tap. This avoids crediting a crossing made before the tap. Persist UTC instants with the original local time zone for display.

The coordinator checks elapsed age even in silence. For a reliable observation, contact checks use the original geometry and WGS84 distances or local east and north scales. The tested radius includes GPS error, half the known beam, the selected extra allowance and applicable chart or object uncertainty. Touching an edge counts as possible contact. A polygon interior is certain only when the whole disk fits inside, clear of holes. The deviation preference does not enlarge this disk. Missing detail alone leaves the ordinary GPS checks in force. A GPS outage opens one interval from the last reliable observation, bounded below by the segment start. The first plausible new observation starts its own segment. A lock or loss of precise access additionally requires **Resume**. A position check during interruption does not advance the saved point.

**Mark stop** records a time and any reliable position available at that instant. **Leave** records the departure time. A stay can overlap recorded travel or a gap. Finishing with an open stay caps its duration without inserting a Leave. If the trip is still interrupted, the proposed end is the latest segment start, measured activity or manual stop event. The next morning’s confirmation time is stored separately.

## Foreground alarms

A free trip checks the boat. Following adds the selected remaining leg and the next leg in travel order. Later closures and return holds are available separately. Crossing times use unrounded seconds. Missing speed or uncertain progress leaves passage time unknown. A prohibition with unresolved applicability still holds entry. The enabled weather service provides regional context only. Absence of an alarm cannot establish coverage.

A contact can signal again after ten continuous seconds of reliable observations wholly clear of it. A stop or GPS gap interrupts that evidence. The trip journal keeps transition times, categories, leg, mute state and comparison digests. Warning wording stays in the separate rights-controlled ledger. Deleting the trip removes its alarm history.

The alarm portion of `make replay-offline` launches three processes. The first starts a free trip inside a simulated marine warning, marks a stay, loses GPS, recovers and suspends. The second verifies quiet restoration, explicit Resume, a changed instruction and the saved transitions. The third reopens and deletes the trip. The runner checks diagnostics for private values.

## Cold replay

Run `make replay-offline` from the repository root. The trip portion launches three separate test processes with transport denied. The first saves a stay and ten seconds of movement, then forces a SQLite insert to fail at second 15. **Recording paused** shows the last successful save at second 10 even while GPS is live at second 15. This lets a skipper see which part of the track can actually be reopened. The process exits without a suspension callback. The second checks the unfinished stay, resumes at second 70 and confirms at second 72. The third opens the summary with location denied. Expect two segments, 72 seconds elapsed, ten moving and 60 missing. No line joins the two segments.

## Phase 20 native review

Use the Andiamo scheme’s `AndiamoUITests/testFreeTripCoast` to collect 24 screenshots. For a single scene launch the debug app with `--busy Night largest Inspector --trip unsaved`. Substitute Day or Night, standard or largest, and pending, live, frozen, unsaved, resume or history. The fixtures use a temporary journal and fixed clock. A solid dot marks measured GPS. A dashed ring marks the last saved position during a break. The cased line never runs through a gap.

On a normal launch with simulated locations, reset location authorization, verify that Recenter and browsing stay silent, then grant access from Start. Check cancel, denial, reduced precision, lock during acquisition, an active lock, force quit and return. Check automatic sleep before and after a trip and across Resume. Measure accepted-fix display latency under load against one second. At both type sizes inspect the warning edge, credits, scale and chart visibility. Exercise VoiceOver order and single transition announcements, Reduce Motion, taps without dragging, 56 pt critical targets with 8 pt spacing and 44 pt other controls. Check body contrast at 4.5:1 and large type and essential symbols at 3:1 or better.
