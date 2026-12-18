# Andiamo

An iPhone chart for inspecting a downloaded stretch of Mediterranean coast. The bundled overview and port index are geographic context. Mapped objects cannot establish access, clearance, safe water or navigational accuracy.

## Record a free trip

Tap **Start free trip** on the chart. Home and recording begin together with a reliable position. Keep Andiamo open and unlocked. Locking or leaving interrupts recording and monitoring. Return and tap **Resume** after a fresh location check. Use **Mark stop** and **Leave** to log a stay. **Finish and save** opens a confirmation. Reopen a saved track from **Library** without a connection. See [GPS checks, gap rules and replay](docs/trip-measurement.md).

Tap the top trip alert for the affected water, timing and other incidents. **Show affected water** frames the stretch. **Back** restores the prior view. Under **Alarms**, mute individual classes without removing facts or entry blocks. A closure leaves recording active. **Replan** checks another approach to the same destination for review. When the current leg becomes available again, check the conditions and choose **Continue on this leg**. Regional weather and gaps remain in area warnings.

## Build and test

On x86-64 Ubuntu WSL use Git, Make, curl, Python 3, GCC, libc development headers and libssl-dev. This checkout was tested on Ubuntu 26.04. Run from the repository root.

```sh
make bootstrap
make check
make benchmark-coasts
make replay-offline
```

Bootstrap needs network access and roughly 5 GB free. It verifies a Swift 6.2 tarball if that release is absent, uses the matching swift-format 6.2.0, unpacks missing development packages locally from the configured Ubuntu indexes and resolves the locked SwiftPM dependency. It regenerates the checked-in overview from hash-pinned inputs. The app does none of these build operations. The make environment points to .tools and .build, both ignored. SwiftPM may warn that global cache directories are read-only in a sandbox.

- `make lint` checks formatting without modifying sources and treats style diagnostics as failures. `make format` applies the formatter. `make build` treats Swift warnings as errors. `make unit` and `make integration` select the two test targets. `make check` runs lint, build and the entire deterministic suite. Development tests accept a regex such as `make test FILTER=PM`.
- `make benchmark-coasts` runs the optimized Swift client twice in distinct cold processes against public rectangles. It requires network access, uses no credentials and prints public archive ranges. A failed run is unverified. `make replay-offline` separates writer and readers, denies any chart transport, interrupts migration, staging, promotion and cleanup, and damages synthetic sections and indexes. Resolve package dependencies before going offline.
- `make live-warnings` opts into real public warning checks for a sample rectangle from the Camargue to Toulon. It uses local map fixtures, checks download and manual refresh, opens the saved reports offline and checks the eastern service limit. The trace omits user data and response bodies. A passing transport check alone cannot verify that an active warning exists. The separate-process offline replay uses synthetic incidents and no live feeds.
- On a Mac use Xcode 26.0 with Swift 6.2, open Andiamo.xcodeproj, choose the shared Andiamo scheme and an iPhone simulator. The proposed deployment floor is iOS 26. Use `make ui` with an installed iPhone 17 runtime. Choose any personal development team locally for physical devices. No signing material, keys or accounts are needed for portable tests. See [Phase 20 handoff](docs/ui-handoff.md).

## Take a coast offline

Pan or use the direction controls, zoom and open **Download area**. Tap two corners or set each at the crosshair. Reset either corner to adjust the striped part outside the dashed edge. **Download** reveals the general area and network address to archive hosts. Browsing and inspection perform no data requests. Use the solid saved boundary and stripes to see where detail is available. Choose **Inspect** or tap the chart and choose a mark if several overlap. Tap the collapsed title to inspect it again.

**Saved areas** shows all local rectangles together. Frame an outline or look up a saved feature by name. Drag either corner, use its arrows or reset it to choose another point. Crosses show coverage a replacement would lose. **Save as new** keeps the original. Requested dates default to the next 48 hours. Downloads include the static chart, original geometry and applicable public warning checks. The separate seabed grid is for Explore only. Forecasts and route search remain outside this release.

Check the estimated transfer, free space and request budget before starting. Downloads run one at a time in the foreground. Use **Pause**, then **Resume** to continue. After relaunch all pending work waits for you. A changed archive requires a restart. An incomplete replacement leaves the saved map intact. Retry or save the verified sections separately. The date beside **Saved** belongs to the available map throughout.

After a successful update the previous map can provide offline recovery. Releasing that copy gives up this protection. Removing an area also discards unfinished updates for it. Shared content remains until its last reference is gone. Space shown is the exclusive payload size. Database pages and temporary files can change the amount the filesystem returns.

## Draw and review a leg

**Measure** adds ruler points at the crosshair. Select a leg to read its closest position, signed side and distance beyond either end. **Convert whole line to passage** copies the measurement. **Plan** starts an empty outward draft. **Plan from here** starts at the crosshair. A tap changes the aim. **Add** commits it. Enter degrees and decimal minutes, including both hemisphere letters, for precise placement.

Open **Library** to return to a passage or edit a waypoint. Saving a waypoint copies its position. Undo history belongs to the draft. A solid stop requires an edit. A missing stretch needs different geometry or a download. Open the first block, then step through issues in travel order. **Route reviewed** still leaves depth, boat limits and incomplete notices unchecked. A return needs its own review. When changing both directions together the previous selections stay together until final replacement.

Use **Layers** for names, marks, aids and survey details. See [available surveys](docs/leg-evidence.md) and [Explore](docs/seabed.md) for coverage and references. The opt-in `make live-leg` downloads public chart and grid cells and checks two pinned survey archives. Allow roughly 200 MB and several minutes. No private records are needed.

## Check warnings

Open the status at the top of the chart. Counts include located notices throughout saved rectangles touching the view. Use **Saved areas** to open one rectangle or **Refresh warnings** without downloading another map. Public warning requests disclose the network address and general region. Opening the chart, moving the crosshair and inspecting a notice work locally. **Back** restores the chart view.

The enabled services cover part of the French Mediterranean. PING supplies selected Toulon coastal notices. Météo-France supplies district and shoreline alerts for regional context. Offshore weather remains unchecked. Neither service can establish complete coverage. Check the scope, dates and official wording, including notices marked **Location uncertain**. No automatic polling runs in this version. See the [warning inspector and device scenes](docs/warning-helm.md).

See the [product register](docs/register.md), [live measurements](docs/measurements.md) and [device checks](docs/ui-handoff.md).
