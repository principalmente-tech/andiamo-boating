# Reading a warning on the chart

The top instrument counts located marine notices in **whole saved rectangles** touching the view. A closure takes precedence. An off-screen row can therefore be the most important report. The count says nothing about distance from the boat. Expand the instrument to read reports, coverage dates and the separate Map notices disclosure. Open **Saved areas** to check one rectangle or use **Refresh warnings**. The latter checks public bulletins independently of chart transfers.

Current notices use an octagon and solid strokes. A horizontal bar inside the octagon marks a prohibition. Upcoming marks use a diamond with a plus and broken strokes. A blue casing emphasizes the inspected extent. The inspector gives original dates in UTC, scope, check history and official wording. Regional weather has its own section and contributes no offshore marks. Reports with uncertain placement remain readable. Dots flag potentially unchecked navigation coverage and short bars flag potentially unchecked marine weather. These patterns cover the requested rectangles when the exact gap is unknown. The diagonal stripes still identify missing map detail.

## Back and orientation

A chart tap and **Inspect at crosshair** use the same 44 pt warning hit box. When reports overlap marks, choose a warning or feature from the shared list. Choosing an off-screen warning frames its extent in the chart above the inspector. The original area IDs stay fixed so a move to another harbor cannot silently substitute a different list. Changing sheet height refits a located warning. **Back** restores the original chart center, longitude span, sheet height and any still-available prior mark. The previous map pixels and warning data are never restored. The latest valid facts stay in force, including an intervening cancellation.

## Phase 20 device pass

Use the [chart handoff](ui-handoff.md) for simulator setup. Run AndiamoUITests.testWarningMatrix and testWarningOverlapAndReturn in a debug build. For a single synthetic scene use these scheme arguments.

    --busy Night largest "Full list" --warnings

Repeat with Day and Night, standard and largest, and Collapsed, Inspector and Full list. The inspector exercise starts on the closure. The matrix attaches twelve screenshots when run. Use `--warning-overlap` in place of `--warnings` to start at the harbor crosshair with the list closed.

- Expect one closure now, three upcoming, one unplaced report, one district alert and incomplete coverage. Compare the tap list with the crosshair list. Follow the off-screen report, resize the sheet and use Back. Confirm the center returns to 44.407° N, 8.924° E and the original 0.022° span.
- Check the status, map notices, north, scale and credits at every height. Verify 56 pt critical targets, 8 pt spacing and 44 pt other controls. Check glyphs against both land and water in Increase Contrast. Target body contrast of 4.5 to 1 and essential symbols of 3 to 1.
- With VoiceOver, check the leg, nearby features, alerts and instruments in order. Select, frame, change height and return by touch and VoiceOver. Confirm each transition speaks once. Exercise Reduce Motion and largest type. Read the entire wording, long district names and required credits.
- On a real saved area, compare map and check dates before and after **Refresh warnings**. Turn off service mid-refresh. Check that an unexpired retained incident remains readable and that a selected incident losing permission no longer displays restricted details.

Portable tests cover the camera, selection, scope, overlap, cancellation boundary, announcement decisions, reading priorities and palette. Native compilation, screenshots, assistive technology and target measurements are reserved for Phase 20.
