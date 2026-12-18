# Phase 20 · one-handed chart review

Follow [Apple verification](apple-verification.md) for the pinned Xcode 26.6 setup and clean builds. The shared Andiamo scheme builds the app and AndiamoUITests. Resolve the local Coast package from the checkout root. Run the test action on a portrait iPhone simulator with no personal signing identity.

    xcodebuild test -project Andiamo.xcodeproj -scheme Andiamo -destination 'platform=iOS Simulator,name=iPhone 17'

No Apple build, simulator result, real device timing, VoiceOver audit or screenshot review was available on Linux. Run the suite on Apple hardware before treating these steps as verified. The package tests cover projection, focus, corner validation, collision selection, symbol categories, reading priority, announcement deduplication and palette contrast. These tests cannot establish actual accessibility or field accuracy.

## What to inspect

- Use a clean app container in airplane mode. Check that the first screen opens across the Mediterranean without prompts. North stays at the top. The alternating bar gives approximate nautical miles at the crosshair. A dashed ochre edge bounds downloads. Overview names and seed marks give context only. Keep credits legible at every height.
- Try the four direction controls, plus, minus and recenter. Repeat with a drag and pinch. The four short arms reserve the centre for the mark itself. Blue double outlines distinguish the proposed box from the solid saved edge. Stripes identify unsupported parts of a proposal or missing base coverage. Inspect at the crosshair or select a nearby mark in Full list. Compare stars for lights, squares for piers, diamonds for ports or marinas, and triangles for breakwaters.
- Choose Download area. Tap a corner or use Set corner at the crosshair. Set the other, reset each independently and reverse their order. Test a flat rectangle and a proposal that extends past the western edge. Verify that the outline stays put and Download remains disabled. Only the final Download action requests an area. Check the disclosure and cancel midway. Retry on a supported rectangle. Compare the blue saved edge with stripes and the expanded status text.
- Change System, Day and Night via Appearance in the scrolling strip. Check all heights, including on a short phone. Test largest Dynamic Type, Increase Contrast, Reduce Motion and VoiceOver. Verify each transition is announced once. Read nearby features, then status and instruments. The instrument sample adds the leg first. Confirm no text blocks the highlighted point, scale, north or copyright link. Check body contrast at 4.5 to 1, symbol contrast at 3 to 1, 56 pt critical controls with 8 pt separation, and 44 pt secondary targets.
- Use Instruments to measure main thread work, peak memory, disk use and redraw latency on busy and sparse live selections. Verify file protection and backup exclusion on a device. Check for a brief empty chart during initial resource loading and any label collisions. Watch for distortion near the coverage limits. The projection uses a local latitude correction for display only.

## Repeatable scenes

Debug builds accept four launch arguments. For example, use the following arguments in the scheme.

    --busy Night largest "Full list"

The matrix combines Day and Night, standard and largest, and Collapsed, Inspector and Full list. The UI test attaches 12 screenshots to the test report. The sample centre is 8.924° E, 44.407° N with longitude span 0.022°. Molo di prova, Fanale and Darsena overlap there. One striped gap lies southeast. A boat, cased course, alert and sample instruments are visual references. These are synthetic inputs for layout checks. They provide no live data evidence. The sample cannot make network downloads. Release builds omit the launch argument handler.

## Replay the highlight

The overlap UI test launches with the additional argument --record, selects Inspect, chooses Fanale and collapses the strip. It terminates the process and relaunches with --reopen. This uses an isolated UITestChart store. The second launch reads the persisted scene and must show Fanale in the collapsed strip. One tap on that title restores the inspector with the red light fact. Retaining the stable identity saves the skipper from locating the small cluster and resolving the overlaps again.

Repeat this comparison on a live cutout without launch arguments. Select a real mark, capture bounds, zoom, coordinates and displayed facts, terminate, switch to airplane mode, reopen and verify the same highlight, facts and gaps. Check that a missing feature clears its identity without removing valid neighbouring detail. Review the portable replay results separately.

## Phase 2 · saved detail during a failure

Use the same 12 scene combinations with the additional argument `--update`. The test named `testSavedBesideInterruptedUpdate` supplies the busy local coastline, a trip across a gap and a zero-space check in an isolated temporary directory. It makes no network requests. Inspect the saved date, count of missing sections and separate stopped state. Scroll the strip at each height. The proposed route key uses dashes, saved portions use solid strokes and uncovered portions use dots. Resize and removal previews use crosses for lost detail.

Keep the map and saved date visible while progress changes. A skipper looking for the same pier after an outage can tell which chart remains usable, see the gaps and decide whether to resume without having to locate the pier again. The portable replay stops a process during staging, reopens it offline, fails an explicit retry and reads the same highlighted Μώλος with its original date in a new process.

For the native check, start a second rectangle while the first transfers. Inspect a mark, move the chart, background the app, relaunch in airplane mode and confirm the last view. Check that pending jobs wait. Restore Wi-Fi and resume one job. Switch to cellular between pieces. Verify a per-download decision and no automatic continuation for the next job. Check dismissal of the replacement and removal confirmations. Confirm the read order, each transition announcement, the 56 pt Pause action and spacing with VoiceOver and accessibility text enabled.

Inspect Application Support/Andiamo on a physical device. Verify backup exclusion and protection on the database, rollback journal, queue, staging directories, partial files and personal record file. Repeat with the device locked after first unlock and after reboot before first unlock. Verify that unavailable protected storage cannot replace saved content with an empty chart. Use Instruments to measure extraction and chart publication for larger rectangles.

## Phase 5 · hand-drawn passage

Reserve Apple compilation, screenshots, Instruments and accessibility audits for Phase 20. Run the following on the short and standard portrait phones. Repeat Day and Night, normal and largest Dynamic Type, all three sheet positions, Increase Contrast on and off, Reduce Motion on and off, and VoiceOver. Capture the status, north, crosshair scale, detail label, coverage edges and credits in every frame. Confirm 4.5:1 body text, 3:1 large text and essential symbols, 56 pt critical controls separated by 8 pt, and other targets at least 44 pt. Check scrolling and stationary labels during crossfades. Verify a single spoken transition and the order leg, nearby feature, alert, instrument.

1. Run the busy harbor matrix above. Run `testWalkTwoPiers` or launch with `--busy Day standard Inspector --leg`. This isolated debug exercise draws an eastbound leg through two narrow piers toward a striped hole. The square is the start, rings are turns, numbered arrows follow travel and the dashed casing persists. Each stop has a minus badge. Check the first stop, Next, Previous and Back. Compare the focus outline with the corresponding interval on the sheet. A line contact has zero length and still needs a badge. Back must restore the original camera, selection, sheet and accessibility focus. Toggle layers in ordinary chart mode and reopen the passage. No switch can dismiss a stop.
2. Use a clean normal container with networking denied. From Measure, use Add point, the east arrow and Add point. Convert the whole line, name it and create it. Add a third point, terminate after save and relaunch. Verify direction, point order, bearings and view. Undo once. Confirm the third point disappears and the first two remain. Repeat a move with precise input and a saved waypoint. Rename or delete that waypoint and check the leg stays put. Compare long press with Save waypoint at the crosshair. Test the overlapping feature chooser before starting a new line.
3. On a downloaded coast plot a short line entirely on one side of an inspected shoreline. Review with supplemental unknowns. Reverse into an unchecked return and review it separately. Move the stop, choose both drafts and review one. Relaunch offline, edit the other to avoid a stop and complete replacement. During a second edit try the disconnected choice, Undo and Discard. Preview removal with overlapping areas and then remove the last covering area. Confirm gaps, prior selection and pending edits remain distinguishable. Repeat with an interrupted save and storage unavailable.
4. Follow the [Explore replay](seabed.md). Use a saved 0.1° rectangle off Naples (14.2–14.3° E, 40.7–40.8° N) and one off Málaga (4.5–4.4° W, 36.6–36.7° N). Select a grid cell, zoom, return to the prior chart and reopen a passage. Confirm no grid values appear on the leg. In separate Rimini and Muro downloads inspect the dated, referenced surveys described in [chart evidence](leg-evidence.md). Verify credits remain readable offline.

### Interaction counts

The portable `passageIssueWalk` exercise selects a first stop, advances, returns to the first and verifies the leg fits at every height. The first block takes one tap from the summary. The second takes one more via Next. Closing the first detail and choosing the second through All stretches would require Back, disclosure and selection, three taps for that transition. Next saves two and retains the same leg in view. Previous and Back each take one. These counts follow the tested state transitions. Measure actual device taps, scrolling and VoiceOver focus in the native replay.

## Phase 6 · compare a headland

Use the Phase 5 matrix with `--busy Day standard Inspector --suggest` and
repeat with `--gap`. Run `testCompareHeadland` and
`testSuggestionRecoveryAndReturn` in Phase 20. For each height and text
size repeat with Increase Contrast and Reduce Motion enabled. Compare
the cape tip against the crosshair, north, scale and alerts in both
frames. The line changes in place, so a skipper can judge which side of
the tip a bend passes without recentering or matching two maps. Check the
cobalt line with dashed uncertainty casing, solid stop and minus sign,
distinct gap with question mark, and unobscured offline credits.

| From a passage with two points | Control taps |
| --- | ---: |
| Preview via Suggest | 1 |
| Compare Draft or Selected and return to Suggestion | 2 more |
| Use in draft, then Undo | 1 each |
| Open Add return and preview Suggest return | 2 |
| View first block and suggest for that leg | 2 |

These are counts from the control flow, excluding scrolling. Measure on
device with and without VoiceOver. Confirm one announcement per transition,
the direction, the selected comparison button, signed difference in NM,
required point or suggested turn and checks in leg order. Check that Back
from an issue restores focus, chart and sheet. Confirm an opacity change
without a camera animation. Pan with arrows during a longer search, cancel
and check the original draft. With the gap, try Edit point 2 and Expand
download separately. Returning from expansion must require an explicit
retry. Use the ordinary saved library for restart and write-failure checks.

## Phase 7 · Compare departures

Use the Debug training scene on a portrait iPhone. Launch in airplane mode with
`--busy Day standard Inspector --departures 0`. Substitute Night for Day,
largest for standard, Collapsed or "Full list" for Inspector, and 17 or 30
for the final argument. The number is the exact minute after 11 on 10 July
2026 in Rome. Run AndiamoUITests/testDepartureHeadland for the 36 combinations.
Repeat with Increase Contrast on in Accessibility settings, then with VoiceOver
and Reduce Motion. Keep screenshots with each test run. Check short and tall
phones. This is a scaled, synthetic headland for screen testing. Each half
takes one hour at the exercise speed. The portable distance test separately
uses 18 NM each way at 9 kn.

| Departure | Gate on return | Home | Spare minutes | Gate at limit |
| --- | --- | --- | --- | --- |
| 11:00 | 17:00, 15 min before closure | 18:00 | +120 | 19:00 blocked |
| 11:17 | 17:17 blocked | 18:17 | +103 | 19:00 blocked |
| 11:30 | 17:30 blocked | 18:30 | +90 | 19:00 blocked |

Keep the light and the return gate at the crosshair in view. This lets the
reader check that a new stop symbol belongs to the same stretch, without
having to find the headland again. Check that the line to the deadline shrinks
as the boat returns later. Check the label before interpreting the line.
A blocked return leads the margin. Switch to At limit to inspect its own
contacts. The exact return start at the limit is 18:00. The published interval
is 15:15–19:00 UTC. Check the notice text and source along with the crossing.

These are expected tap counts from the controls, pending observation on a phone.

- From an open timed passage, one tap opens Compare departures. One more advances
  from 11:00 to 11:30. One tap on a finding frames it and Back takes one tap.
- From Inspector, expand the editor and tap Departure, then set 11:17 in the
  system picker and dismiss it. One tap on Next departure reaches 11:30.
  The two taps to open the picker exclude system picker interactions.
- Full list takes one tap, then one tap chooses a row. Scroll as needed. Try
  the slider and repeat with Previous departure and Next departure. Compare
  Draft and Selected at the same time. Try Suggest and Suggest return.
- One tap on Use in draft saves a preview. Replacing draft work from history
  takes one additional confirmation. Undo takes one tap. Check a timing-only
  replacement takes one explicit confirmation. A blocked or past trip stays
  a draft even with spare minutes.

Verify VoiceOver reads direction, leg, feature, notice, crossing interval and
units, then the home readings. Confirm transition announcements occur once.
Check the chart alert edge, north, scale, credits and horizontal overflow at
each height. Inspect critical targets at 56 pt with 8 pt spacing and other
targets at 44 pt. Expect an opacity transition with Reduce Motion. Check the
stop octagons, question marks and dashed casing in both palettes against the
4.5:1 text and 3:1 large text and symbol thresholds. Record missed taps,
misreadings and time to identify the block before assessing usability.

## Refresh a saved comparison · Phase 20 portrait replay

Use the debug launch arguments `--busy Day standard "Full list" --refresh`
or run `AndiamoUITests.testRefreshCrossing`. Repeat on compact, current and
large iPhones, with Night and largest in place of Day and standard. Repeat
with increased contrast, Differentiate Without Color, VoiceOver and Reduce
Motion. The training chart needs no network. It opens a selected 11:00 trip
with 120 minutes spare and a 15 kn reference. Latest has 20 kn gusts.
Refresh injects the next result, 22 kn, once. The hypothetical return
crosses a closure even though the planned return still fits.

From the paired rows, tap the planned count, then the Home interval. Two
taps reach a change beyond the chart edge. One tap on Back to crossing
restores both the camera and inspection point. Repeat with Refresh between
the jump and Back. That adds one tap in the exercise. A real reconnect
requires no tap. These counts follow the controls and exclude scrolling.
Record actual taps, scrolls, lost focus, time to find the change and any
misread direction on device. Compare with manually stepping along the
whole track. The bracket under a row identifies the extent without
covering the wave direction or gap hatching. The list gives the time,
water and fields without requiring an accurate drag.

- Switch to Saved in one tap and verify 15 kn. Check the stop, both
  passes at the gate and the separate At limit count. Check that a
  blocked stretch opens from the stop symbol above the readings.
- On a real saved passage, switch Automatic refresh off, reopen offline
  and check date changes with the clock. Turn it on and reconnect while
  viewing Saved. Keep the same pass, view and time. A changed forecast
  should never announce a block or trigger a haptic. Confirm one spoken
  update, no focus jump, and the count regaining focus after Back.
- Inspect 44 pt ordinary and 56 pt critical frames with 8 pt separation,
  including the list, controls at largest type, and the stop timeline.
  Check ordered speech for units, direction and age, right and left steps
  versus taps, crossfades, alert edge, north, scale and attribution.
  Check line wrapping, camera restoration and VoiceOver on a moving chart.
- Confirm a mixed save once. Cancel another, then repeat while an update
  changes the readings. Check that the old confirmation cannot save new
  facts and that the previous reference still opens from history.

Portable checks exercise the comparison state, contrast, passage clock,
change targets and return point. SwiftUI layout, accessibility focus,
hit testing, dynamic type and actual transition timing require the iOS
simulator or a device. The scripted update exercises presentation only.
Use the injected transport replay for network sequencing and persistence.

## Fuel and boat review · Phase 20 portrait checks

From Plan, open a passage and tap Compare departures. Tap Inspect schedule if
collapsed. Open Departure, speed, fuel rate, stay and deadline if needed. Enter
9 kn and 24 L/h for all engines. Tap the fuel headline below the paired
conditions and home margin once to inspect outward, return and round trip.
Tap Add reserve, enter 40 L, then enter 2 per litre and EUR. One shared
summary gives both leg costs and one reserve calculation without repeating
the same information on every departure row. Scrub across a clock change.
Check that coverage and arrival times can change while the fuel stays fixed.

Use the debug launch arguments below on compact and large phones. The
headland fixture uses a short training course and a scaled speed for two
hours each way. Its twin engines share a single 24 L/h rate.

| Arguments | Inspect |
| --- | --- |
| `--busy Day standard Inspector --departures 0 --fuel` | 96 L burn, €192 running cost, 136 L with reserve. Only the limit is blocked. |
| `--busy Night largest Inspector --departures 30 --fuel` | The planned return block leads. Check hypothetical values and no instruction to bring fuel. |
| `--busy Night standard Inspector --departures 0 --fuel --choose-boat` | Choose Grecale, compare origins and units, keep the old rate as a trip entry, cancel, then repeat and apply to comparison. |
| `--busy Day largest Inspector --departures 0 --fuel --changed-rate` | Read €192.24 and 136.12 L below 137 L rounded up. Check that the library retains its own rate. |

Repeat at Collapsed and Full list, with VoiceOver, Differentiate Without
Color, Increase Contrast and Reduce Motion. Check that the chart stays in
place, with the alert edge, north, scale and credits unobstructed. Follow
tap order by swiping, including block details, both legs, reserve, price,
currency and Use in draft. Verify focus on the review heading and reserve
entry, single announcements, no animation under Reduce Motion, wrapping
at largest type and keyboard access to the last action. Measure 44 pt
ordinary and 56 pt critical targets with 8 pt spacing. Check 4.5:1 body
and 3:1 large text and symbols on both opaque surfaces.

For durable changes use a real reviewed local passage. Apply a boat with
Use in draft, undo once and reopen. On Selected, change only the rate,
tap Save fuel correction and confirm once. Compare the prior history entry
and Saved readings after relaunch, including with a separate draft.

## Phase 11 · Clearance and personal limits

Use a portrait Debug build in Phase 20. The headland and readings are
controlled training data. They have no navigation use. Run on a compact
and a large phone, repeating each row at `Collapsed`, `Inspector` and
`"Full list"` (one argument including the space).

| Launch arguments | Expected inspection |
| --- | --- |
| `--busy Day standard Inspector --clearance` | Outward. A sill spans the waypoint turn. One amber striped encounter shows 0 m after the margin. The opening farther east shows −0.1 m. |
| `--busy Night standard Inspector --clearance --return` | Return. The opening comes first. Check the independent pending decisions, forecast gap and hypothetical restriction at the travel-time limit. |
| `--busy Night largest "Full list" --clearance` | Check stacked calculations, visible chart, the keyboard and the last action at maximum type. Repeat in Day. |

1. Open the inspector and tap **Review estimate**. Repeat by tapping the
   stripe. The chart should fit both sides of the turn. Check the direction,
   legs, time, measurement, datum, uncertainty, draft and margin. The result
   stays **Reference only**. Back leaves the same water framed so the next
   unresolved crossing is easy to locate without panning back to the turn.
2. Tap **Acknowledge this estimate**. The stripe and calculation remain.
   **Next pending estimate** opens the other crossing. Back and general
   review cannot grant a decision. Review both directions separately.
3. In **Compare departures**, inspect Outward, Return and At limit. Check
   the planned result and the later restriction separately. Inspect a
   planned estimate and tap **Use in draft**. The same estimate should reopen.
   A suggestion, a history entry and At limit have no acknowledgement action.
4. In the weather disclosure (wind symbol), inspect the gust over 20 kn and
   waves at 1.1 m, then return to the paired position. Check Outward, Stop
   and Home on the chronological list. Compare the equal sign, greater-than
   sign, forecast changes and gaps against the striped clearance and solid
   stop symbols.
5. Repeat using VoiceOver in travel order. Check spoken units, single
   transition announcements and the same results by tap. With Increase
   Contrast, Differentiate Without Color and Reduce Motion enabled, verify
   opaque surfaces, pattern and symbol meaning, crossfades, and no chart
   movement on comparison changes. Measure at least 56 pt for critical
   actions, 44 pt for ordinary ones and 8 pt between controls. Inspect
   alert edge, north, scale and credits in every sheet position.

For persistence use a real reviewed local passage. On Selected open
**Edit passage limits**, change only wind from 25 to 20 kn, then
**Apply to comparison**. Check Saved and Latest and confirm **Save weather
limits** once. Reopen the previous version and the separate draft offline.
The training scene keeps edits in memory. Capture native screenshots and
measurements in Phase 20.

## Phase 12 · find a stop offline

Run `testBoatPointAndReturnToSearch` in portrait on a short phone and on the standard phone. Use airplane mode and a clean container. The debug arguments are `--busy Day standard Inspector --stops`. Repeat with Night, largest and each of Collapsed, Inspector and Full list. The test requests two attachments per combination. Review the native captures in Phase 20. No Apple render or VoiceOver run was made on Linux.

The fixture places La Dársena and a proposed boat point on opposite sides of a thin breakwater. An open navy square frames the place and a cased cobalt bow marks the aim. The gap between the marks stays clear so the wall remains readable. Compare both positions in the same frame. At night look for the light outlines. Keep Fanale, the pier, the numbered group of neighboring marinas, alert, north, scale and credits legible. Check the small sheet with the keyboard open. Larger text must scroll without hiding Back. The synthetic scene tests layout and interaction only.

1. Take a capture before confirming. Back goes to details and a second tap on Back to results returns to the same row and spelling. From details alone this takes one tap, even after scrolling through the limitations. From the ordinary chart, Search, a row and Back to results take three taps. Pan while inspecting. The original center still supplies the distances. Search this area takes one additional tap to recalculate them. These are expected action counts, excluding scrolling and text entry. Record observed counts with the captures.
2. From the result, choose the boat point, tap water and confirm. These three actions keep the original place in view without a trip back to the results. Repeat via crosshair, degrees and decimal minutes and a copied waypoint. Try the wall, the mapped pier and the southeast gap. Check the explanation and retained aim. Save a separate waypoint only on request. Repeat after expanding detail. Frame both marks after a long pan. Remember with gem, edit its private note, relaunch offline and search by a word unique to that note. Check that the row speaks only the reason. Move the gem and verify the association clears.
3. On a real saved rectangle, create a named outward draft. Verify its final point, then explicitly request Suggest. Inspect any blocks, review an eligible line and select a return independently. Open Search · Change destination directly within the passage. Compare Append with Replace. Cancel at the shared-start prompt, then repeat with both drafts and with disconnection. Check undo, restart, independent consent, reviewed selection and the label after a listing disappears.
4. Repeat using VoiceOver, Increase Contrast and Reduce Motion separately and together. Check one announcement per transition, local name and alias order, the distinct spoken Place and Boat point, and direction controls as alternatives to dragging. Hide labels, aids and private symbols in turn. Every group member remains searchable. Make sure note text is read only inside private details. Check both palettes against the actual chart and check that higher contrast thickens the outlines.

The portable palette test checks ink, track, uncertainty and danger against both solid surfaces. The lowest ratios are 5.64 to 1 by day and 4.99 to 1 by night, above the 4.5 to 1 body and 3 to 1 symbol and large text targets. Inspect overlays again on device. Measure critical buttons including Confirm and Back at 56 pt minimum with 8 pt spacing. Other targets must reach 44 pt. Check private file protection and backup exclusion on device. Measure indexing, scrolling, query cancellation and marker drawing with the dense download in Instruments.

## Phase 13 · compare stops

Run `testBayPortraitReturn` and the [comparison replay matrix](bay-comparison.md) in Phase 20. The debug argument `--bays` opens the list over the busy headland. Capture the pinned cancel control before returning to the previous list position. Include the out-of-limit preview and the separate place and boat marks.

## Phase 15 · MOB

The Signal red life ring on the left of the warning line creates a new local mark. The separate two-line reference strip opens or collapses the selected mark. Collapsing gives the lower instrument area back to the crew, restores the previous chart framing and keeps the number, elapsed time, capture quality and open count in view. The crew can inspect the chart or resume editing without losing the stale-position warning or accidentally creating another mark. No drift is assumed. This action sets no course, sends no distress message and makes no rescue guarantee.

### Phase 20 native verification

Run `testMOBPriority` and `testMOBOverPresentations` from AndiamoUITests. Use a clean test container in portrait on compact, current and large phones. Disable the simulator hardware keyboard. These checks and all native measurements are pending Apple execution.

Start with `--busy Day standard Inspector --mob live --warning-overlap`. Repeat with Night, largest, Collapsed and "Full list". Use one of the following variations on the same busy coast.

| Arguments after the strip height | What to inspect |
| --- | --- |
| `--mob waiting` | Mark twice before home. No pin or movement of the crosshair. Clear either one and cancel the wait. |
| `--mob live --distant` | Save a mark, pan and zoom, then tap again. Keep the chosen mark and framing. Collapse and compare the previous center and scale. Reopen from the strip with no additional mark. |
| `--mob finish` | Mark during Finish. Clear, cancel and try again. Require a new Finish decision. |
| `--mob live --stops` | Edit the boat coordinate with the software keyboard visible. Mark and return to the unfinished value. |
| `--mob live --departures 0 --choose-boat` | Inspect the boat chooser. The native sheet content appears inline while MOB is available. Preserve the proposal through a tap. |
| `--mob live --warning-overlap --mob-load` | Tap while the simulated alarm and load counter are visible. Check warning facts, repeat taps, Clear during a competing update and the single VoiceOver response. |
| `--mob cold` | Relaunch immediately after terminating a collapsed exercise. Keep the debug container. Expect selection, an expanded panel and an interruption. No live bearing from a pre-launch sample. |

The debug exercise writes a separate temporary journal. Each mode except cold resets it. The live exercise supplies one fix, so waiting more than ten seconds tests silent expiry. The load scene uses the download queue with local chart extractors and alternates two synthetic gust forecasts while rechecking the passage. Repeat with a real saved area download and forecast refresh on the baseline phone. In a normal trip, open each native destructive confirmation path for area replacement, passage removal, gem deletion and draft replacement. Check that the app presents it inline and a single MOB activation invalidates it. Repeat with a saved trip open, a track write pause, a stay, a gap and before Resume.

Record touch-up to the first visible Saving or committed frame using the event trace and a high-frame-rate recording. Require at most 250 ms under load. Separately time the SQLite commit and the first detail frame. Use a delayed write to check pending feedback and one short haptic before success. Do not record personal coordinates. Use synthetic evidence for captures.

Measure the fixed MOB and other critical targets at 56 × 56 pt minimum with at least 8 pt separation, and remaining actions at 44 pt minimum. Check the chart, north, scale, credits, wrapping, scroll reach and restored draft across the matrix. Inspect both palettes with Increase Contrast and Reduce Motion. Require 4.5 to 1 ordinary text contrast and 3 to 1 for large text and essential symbols. Check VoiceOver order, single activation, heading-free true bearing, metres, nautical miles, age at tap and silent timer updates. Check directional and zoom buttons without gestures. Verify backup exclusion and file protection on device.

## Phase 18 · Trip alarms

In the debug build launch each exercise in portrait. Keep the phone in the foreground. Both exercises use a synthetic clock and temporary trip journal. The warning ledger receives a drifting net at the boat, a closed dredging zone on the selected leg, a severe marine squall on the next leg and a district wind report. The district belongs in the area summary. The return exercise also has a deviation.

| Exercise | Launch arguments |
| --- | --- |
| Day crossing | `--busy Day standard Inspector --guided alarms` |
| Night return | `--busy Night largest "Full list" --guided alarm-return` |
| Day under load | `--busy Day largest Collapsed --guided alarms --mob-load` |
| Night under load | `--busy Night standard Inspector --guided alarm-return --mob-load` |

Repeat both trips at Collapsed, Inspector and "Full list" with standard and largest type. Repeat with Increase Contrast and Reduce Motion together. The load option runs a local download and forecast exercise concurrently. Use the fixed MOB button during inspection and while a confirmation is visible. Verify the selected mark, focus and camera survive arrivals. Collapse the panel and verify the prior inspection returns. Use the ongoing foreground trip with injected fixes for real-time expiry, GPS recovery, sound, haptics and VoiceOver delivery. The debug scenes freeze time and suppress device alarm delivery.

1. Pan away. Check the top count, **At boat**, mute state and one-tap MOB. Tap the banner once to read the lead report. The previous area list required opening the list and choosing a report, two taps. This saves one tap before reading and avoids moving the chart. These are expected action counts. Record measured taps and any scrolling separately.
2. Choose **Show affected water** and check the cased line or ring, stop symbol, north, scale, credits, turn and effective times. **Back** restores the prior work, camera and sheet height. Check a preview that became out of date during inspection. Inspect the second report, mute its class, and check that entry stays blocked. Review a local Replan, then cancel. Confirm the accepted route and recording continue unchanged.
3. Check leg, nearby feature, alert and instrument reading order. Activate the same buttons using VoiceOver. Verify a single enabled group announcement, no automatic replay on unmute, the muted visual leader and the expandable remainder. Confirm 56 pt square critical targets with 8 pt gaps and 44 pt minimum elsewhere. Measure body contrast at 4.5 to 1 and essential symbols and large text at 3 to 1 or better.
4. On device verify backup exclusion, file protection, physical feedback and system settings. Capture silent mode, Focus, interrupted foreground and explicit Resume separately. The portable checks cover decisions only. The enabled weather service supplies regional context. Offshore severe alarms in these exercises use labeled synthetic marine geometry.

## Phase 19 · Waiting at Punta

Use a Debug build in portrait. These scenes run on synthetic positions, a temporary local journal and a fixed clock. The small training coast uses a slower speed to put the headland one hour from the bay. The 18 NM passage at 9 kn runs separately in the portable tests.

| Scene | Launch arguments | First check |
| --- | --- | --- |
| Busy bay | `--busy Day standard Inspector --guided stay` | Confirmed arrival, 16:00 and 16:30 departures on the same return |
| Punta closure | `--busy Day largest Collapsed --guided stay-block` | Stay 30 min and the travel limit are blocked. The later arrival still has 90 minutes spare. |
| Night review | `--busy Night largest "Full list" --guided stay-review` | Review remains on the chart with a drifting net at the boat |
| Final approach | `--busy Night standard Inspector --guided stay-final` | Home is the next target. Recording and Finish and save remain available. |

Repeat each scene at Collapsed, Inspector and "Full list" with standard and largest type. Repeat with Increase Contrast and Reduce Motion together. Measure the visible chart and verify the MOB button, alarm, pause state, recenter, north, scale and attribution remain readable. Check 56 pt square critical actions, 8 pt gaps, 44 pt secondary actions and reach at maximum type. Check 4.5 to 1 body contrast and 3 to 1 essential symbols. Record leg, nearby feature, alert and instrument order with VoiceOver. Listen for the option, time, units, direction, data age and gap. Use the same controls through speech, touch and the adjustable crossing.

Expected taps below exclude scrolling. Record measured taps, time to identify the changed option and any misreadings separately.

1. Confirm arrival takes one tap from an active outward leg. Both departure estimates then require zero taps. Neither starts guidance. In the bay exercise, inspect Previous and Next with one tap each, then use Locate or scrub the two tracks. Check both readings line up with the cased ring. Open either report in one tap and choose a gap in one more.
2. Show block takes one tap from the closure heading. Check the octagon, exact stretch and published interval in Checks. The chart keeps its bearing and the boat remains at the measured position. Back to previous view takes one tap and restores scale, pan or following mode and the former crossing distance. Verify this after an alert inspection. Use the one-tap recenter separately.
3. Plan home, then Search now takes two taps. Check the draft label and via points. Review home from here takes one tap. Review each shortfall separately, acknowledge the route and unknowns once, then use Leave and follow home once. In the night exercise tap MOB once during review. Verify the incident takes priority and the arrival stays open. After clearing, require a new review. In a second run cancel review, then Leave unguided. Check Plan home remains available.
4. Finish and save takes two deliberate taps including confirmation. Cancel once and check that the target and recording remain active. Reopen the saved history and compare both sections with the untouched passage.

Use foreground location injection on device for advancing time, GPS loss, lock, relaunch, sound and haptics. Verify one announcement per transition and silence on ordinary ticks. Check backup exclusion and protection of the journal after a draft save. Simulator images, native compilation, VoiceOver and device measurements belong to Phase 20.
