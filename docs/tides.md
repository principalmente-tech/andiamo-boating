# Reading station tides

The crosshair action uses the chart center. In a feature inspector, use the feature’s verified anchor. Tap **Tide at crosshair**, or open **Saved areas** and choose a station by name. The chart stays north up and its warning edge and attribution remain available. The tide layer never alters a sounding, route, alarm or margin.

## Which stations appear

See the [data register](ticon.md) for the five qualified locations and [numerical evidence](harmonics.md) for the prediction contract. Unlisted stations, unreviewed series and other sea-level fields stay out. The archive and metadata revision pin the series. A record with an unresolved clock, unresolved reference, surge component or modeled level cannot enter the harmonic calculation.

A saved rectangle carries stations across its entire extent plus a conservative 2 NM search margin. This is an index only. At inspection time apply these tests separately in each covering save.

1. Check the station series and qualification. At the gauge coordinate itself the user is inspecting that station. A named inspection from Saved areas goes directly to that gauge in the selected save, even when outside its boundary.
2. For a different point, require a great-circle distance of at most 2 NM (mean Earth radius 3440.065 NM). This is a spatial search budget. At display zoom 12 the 360°/4096 tile width at the northern edge of the supported basin is about 3.6 NM. Two miles is roughly half a tile, also shorter than the minimum distance between the two independently identified Algeciras stations. It keeps the search local to the saved detail. There is no assumption of uniform tide over this distance.
3. Require both endpoints strictly inside one closed saved water polygon, with no intersection between the straight chart segment and any of its rings. Reject chart holes along the segment, land under either endpoint, and contact with land outlines, coastline, breakwaters, groynes or piers. The test uses the same even-odd fill as the display. No nearest-port, bounding-box-only, overview, GPS or network fallback. This deliberately rejects uncertain boundaries, including tile seams without a single continuous polygon. A full retained feature can establish connection just beyond a save without extending the map’s coverage mask. Chart omissions and positional uncertainty still apply. Never use this as evidence of navigability.
4. Sort survivors by distance, station identifier and saved area UUID. Distinct saves remain separately labeled with their own requested dates. Pin the entire chosen record and area for this point. If the match disappears, clear its values and leave alternatives for the user to select. When local matching fails, separate gauge inspection temporarily changes the displayed focus. The underlying chart, original point, selection and scale remain untouched. Back restores the previous sheet level.

## Local storage and time

The queue reserves one public archive transfer until a validated copy is available. The archive has no selection parameters or dates. On a new save the map can still publish after tide failure. **Add tides** or **Retry tides** acquires only the archive or reuses a local copy. A failed job can resume through the same queue. Check the incremental transfer, requests and free-space requirement before starting. The queue journals an in-flight attempt and conservatively charges a full body on unexpected termination.

A checksum-protected atomic file holds the shared original ZIP and retrieval date. The reader repeats the SHA-256 check, decompression, qualification and local calculation. A separate atomic receipt binds station IDs to a save, bounds and revision. An interrupted first association leaves a gap that can be repaired locally. A corrupt receipt cannot remove another save’s association. A corrupt archive disqualifies every dependent reading. There is only one approved ZIP, so a changed response cannot supersede usable data. The receipt never expands the chart. Reuse preserves acquisition age. Removal collects unused receipts and the last unreferenced archive.

A picked instant stays in UTC. Local labels include date and offset. The civil editor collects Gregorian fields on a fixed UTC clock, tries offsets on either side of the date and accepts only exact round trips. In the qualified European zones, that yields zero, one or two distinct UTC instants. Day steps select civil midnight. The curve spans elapsed minutes between local midnights, including both occurrences of a repeated hour. A supported turn rounds to the same minute for list membership, display and selection. A weak turn keeps its height and date without a tappable time. The next high and low scan through two additional days. At 23:45 this saves a day change, a search for each type and a return to the original instant.

## Replay and Phase 20 handoff

For full offline archive coverage, set TIDE_ARCHIVE to a local copy of the [pinned ZIP](https://download.pangaea.de/dataset/951610/files/TICON_3.zip) before running make check and make replay-offline. Without that environment variable the archive-dependent tests are omitted, while reference vectors, clock, matching, failure paths and sheet state run locally. Only make live-tides contacts PANGAEA in this set of checks. That check installs the benchmark footprints locally, acquires the tide supplement through the production queue, then reopens with network denied. It measures the incremental layer independently of map extraction.

On an Apple host in Phase 20, run AndiamoUITests.testStationTideMatrix on the portrait phone. The DEBUG arguments are --busy, Day or Night, standard or largest, one of Collapsed, Inspector or “Full list”, then --tide or --tide-gap. Both use the overlapping harbor scene with an active closure. The Genova training constants are the eight principal rows of the checked reference. The initial instant is 30 January 2027 at 23:45 in Rome.

- Read station, distance, area, both clocks, signed metres, reference, next turns and curve in order. Confirm the weak high on 31 January has a height and no time. Tap a timed turn across midnight and compare its selected reading. Tap Saved start, then +15 min to cross local midnight. Confirm UTC is still dated 30 January. Use Now and compare the device-independent instant after roaming.
- Tap the curve, then use Show quarter-hour readings to select the same minute. Try 29 March 2026 at 02:30 and 25 October 2026 at 02:30. The first has no selection and the second offers two offsets. Check with VoiceOver, Increase Contrast and Reduce Motion. Verify the dashed zero, solid time cursor, high and low text, spoken signs, metres, offset, download time, gaps and one announcement per transition. Inspect 44 pt targets, scrolling and readable attribution at each height.
- In the gap scene, tap Genova under Inspect a station separately. Change sheet height, then tap Back. Confirm the original pier, camera, warning edge, level and gap return. Tap Back again to resume ordinary crosshair or feature selection. Inspect chart scale, north and credits in each screenshot.

SwiftUI compilation, screenshots and device accessibility checks are reserved for Phase 20. Portable coverage includes the shared state transitions, exact tap-to-list mapping on 23 and 25 hour days, weak high, lost selection, competing updates, announcement counts and the existing 4.5:1 minimum contrast tests for ink and track on both opaque surfaces.

## Incremental measurements, 18 December 2026

At 12:55:41 UTC the Swift 6.2 debug live target used the two 40 × 40 NM [benchmark extents](measurements.md). It exercised existing-area repair with locally prepared chart footprints. No live map or warning retrieval was part of this measurement. The empty tide store acquired revision PANGAEA.951610/6680aaa9a9bf/gesla3-1 from one fixed public HTTPS URL. The sole request was GET TICON_3.zip with Range bytes=0-2836542, no query, credentials, cookies, location, names, dates or other personal details. The delegate disallows redirects and requires HTTP 206, application/zip, identity encoding and the exact content range before accepting the body. The public host can see the network address. Cost was zero.

| Save | Result | Requests | Body bytes | Seconds | Total tide files, bytes | Sampled peak bytes |
|---|---|---:|---:|---:|---:|---:|
| Genoa, cold | Genova | 1 | 2,836,543 | 1.789 | 3,841,126 | 3,841,126 |
| Cyrenaica, shared | No qualified stations | 0 | 0 | 0.0065 | 3,841,417 | 3,841,417 |
| Genoa, second save | Genova | 0 | 0 | 0.0069 | 3,841,726 | 3,841,726 |

Process high water was 64,260 KiB across the three operations. This includes the Swift test runner. File lengths sampled at 5 ms can miss shorter peaks. The first estimate reserved 5,738,622 bytes. The small association writes fit the 64 KiB incremental allowance on reuse. Device memory and storage costs may differ.

A new reader with chart and tide transport denied reopened genova-gen-ita-ispra and evaluated the instrument at the run instant. The display at 13:55 +01:00, 12:55 UTC, was +0.08 m relative to harmonic zero with four turns that station day. Credits appear as selectable offline text on both the Tide sheet and Saved areas. This is station coverage only. Both rectangles have gaps elsewhere. A previous Linux verification attempt aborted on teardown of a temporary FoundationNetworking session. A shared transport now owns the session and repeat runs passed.

The separate cold replay in Scripts/replay.py uses two Swift processes. Only its writer sees the archive path. Its reader denies all transport and exercises both Algeciras series on synthetic water, one off the saved edge, from a fixed start through midnight and beyond the saved window. This fixture tests selection and persistence. It makes no geographic claim about real water connectivity.
