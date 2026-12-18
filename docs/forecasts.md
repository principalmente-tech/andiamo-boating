# Local weather and marine forecasts

## Evidence reviewed 2026-12-18

Both endpoints are enabled only for Andiamo's private noncommercial use. The [terms](https://open-meteo.com/en/terms) allow this purpose on the free service. The [licence](https://open-meteo.com/en/licence) allows retention, adaptation and display with attribution. Keep the adjacent **Open-Meteo · adapted** [provider link](https://open-meteo.com/) and [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) link, including when viewing local copies. Andiamo selects, validates and resamples data, derives relative angles, and summarizes coverage and extremes. No endorsement or service guarantee is implied.

Each product has separate permissions in `MeteoProduct.rights`. Acquisition, derivation, retention and display must all remain approved. Removing any of those rights disables that product, including local use. No redistribution operation is enabled. Recheck before commercial use, new field interpretations, new endpoint versions or licence changes.

The [pricing rules](https://open-meteo.com/en/pricing) weight requests by locations, variables beyond ten and periods beyond fourteen days. We round up the product of those factors for each dispatch and charge before transport, including resumed attempts. The local ledger reserves less than 600 per rolling minute, 5,000 per hour, 10,000 per day and 300,000 per 31 days. Other clients on the same network may consume shared allowance. No paid fallback.

## Product contract

| Product | Hourly readings | Expected coverage |
| --- | --- | --- |
| [Weather v1](https://open-meteo.com/en/docs) | Wind and gusts at 10 m in knots, wind direction, precipitation in mm, visibility in m, pressure at mean sea level in hPa | Best match, variable regional and global resolution, roughly 1–25 km, up to 16 UTC dates |
| [Marine v1](https://open-meteo.com/en/docs/marine-weather-api) | Significant wave and swell heights in m, mean directions and periods in s, sea surface temperature in °C, regional current velocity in knots and direction | Best match. European waves around 5 km and global Météo-France waves, current and temperature around 8 km. Up to ten UTC dates for the combined requested products |

These are expected windows. Returned coverage can end earlier by field, especially for marine models. Each row stores the returned WGS84 grid location and public request cell, retrieval time and SHA-256 response revision with the evidence date. Best match does not identify the underlying model for each value, so the spatial resolution label is a range. Issue time stays unknown. Only supported values survive validation. A series expires at its last populated timestamp. A null never extends validity.

The [provider's wind components](https://github.com/open-meteo/open-meteo/blob/564ec0ceede6563d4faa8bae96673f9267e04c6f/Sources/App/Helper/Meteorology.swift#L87-L95) use the opposite of the velocity vector. Wind, waves and swell come **from** their true bearing. The marine hourly definitions explicitly give current **toward** its bearing. All angles increase clockwise from true north. Gust is the maximum and precipitation the total for the preceding hour. Other values are instantaneous on the provider's hourly time axis. Native model steps can be longer. Regional currents are unsuitable for coastal navigation.

## Spatial support and reproducibility

Only outward-rounded 0.1° public cells are sent, in a fixed geographic order unrelated to either route. Each request contains 2–32 locations, padded with a neighboring public cell when needed. Dates use common whole UTC hours. Best-match support is conservatively clipped to the intersection of the requested cell and ±0.05° of the returned center. The connector to that center must remain on classified water throughout, checked against original coast and barrier evidence. Sites near land or with large grid displacements are coarse context for the stop. This test cannot establish shelter. Missing local detail, a barrier or an unsupported footprint leaves a gap.

Run `make test FILTER=Meteo` for deterministic cases. Run `LIVE_METEO=1 make test FILTER=Meteo` separately for the two-cell public Ligurian Sea probe. It reports product, HTTP status, media, payload bytes, weighted debit, populated field names and UTC range.

## Reading the crossing

The two chart ticks meet only at the same projected WGS84 position. The numerical tolerance is 10 micrometres, equal to the projector termination threshold. The circle on the outward rail and square on the Home rail move left to right in travel order. Slashes mark missing fields. Stop octagons and the dashed unchecked casing stay on the geographic tracks. A short line in the header relates the planned Home dot to the vertical deadline. The signed minutes are authoritative when the graphic reaches the edge of its scale.

Relative angles are bearing minus true course, wrapped to ±180°. Positive is starboard. Absolute angles below 22.5° are head seas. The following sectors begin at 22.5° for bow, 67.5° for beam, 112.5° for quartering and 157.5° for following. For wind from and current toward, below 45° is ahead or with, 45° to less than 135° is across, and 135° or greater is astern or against. Direction interpolation follows the shorter arc. Opposite endpoints have no unique shorter arc.

Sampling partitions each leg at turns, hourly UTC boundaries, public cell edges and returned footprint edges. Each interval also has an interior sample. Its elapsed seconds count once per supported field. This approximates changes in coastline connectivity within an interval. It cannot prove uninterrupted water coverage. Rain stays grouped by source grid and original hour. The visit excludes nearby coarse water from local summaries. No modeled value changes route review, alarms or travel time.

## Phase 20 portrait replay

Use the existing Andiamo scheme on compact, current and large portrait phones. Run AndiamoUITests.testDepartureHeadland and testPairedPasses. For manual repetition launch the debug app with `--busy Day standard Collapsed --departures 0`. Substitute Night, largest, Inspector or "Full list" and 17 or 30 minutes. Append `--diverging` for a return south of the landmark. Repeat with Increase Contrast, Differentiate Without Color, VoiceOver and Reduce Motion in system settings. Keep the alert edge and scale, north and chart credits visible. Check for overlaps, clipped dates, unreadable gaps and accidental chart movement. Measure frames for 56 pt critical targets separated by 8 pt and at least 44 pt for other controls.

From the open comparison, the expected action counts below exclude scrolling.

- The initial shared crossing needs zero taps. Expect 12:00 outward and 17:00 Home, 1.1 m head then following seas, a gust gap on the outward rail, +120 min and a blocked limit.
- Next departure takes one tap. Expect the same chart point and 17:30 Home, +90 min and Return blocked. The fixed landmark isolates changes in passage time and course from differences between locations.
- At limit takes one tap. Expect a hypothetical 19:00 return crossing and a labeled planned margin. Restore Home takes one tap. Check that the three-hour stay remains intact.
- Open either row in one tap. A jump to a peak, turn or gap takes one more. Back takes one tap. Compare dragging with Next, Previous and VoiceOver adjustments. Check position, time, missing fields, age and announcements. Check that chart inspection and Back restore camera and focus.
- At the stop opens in one tap. Check Earlier and Later without moving either passage mark. Back to crossing takes one tap.
- In the diverging scene, compare the independent distances and labeled marks. Pan one off-screen and use Frame both marks. At largest type scroll all rows and verify the opaque chart strip and alert remain operable.

## Refresh evidence from 18 December 2026

The opt-in two-cell probe above returned HTTP 200 JSON for 14:00 UTC on 18 December through 15:00 UTC on 20 December. Weather returned 5,437 bytes covering all six requested fields and marine returned 6,465 bytes covering all nine. Each request cost two weighted units under the pricing formula above. Neither response included ETag, Last-Modified or Cache-Control. These samples establish field availability at two sites only. They give no per-field model cycle or issue time. The same private-use permissions and adjacent attribution requirements apply to refreshes and retained comparisons. Neither endpoint is a substitute for the other.

The deterministic MeteoTests.dailyBudget replay uses the two benchmark rectangles, one explicit 48-hour download, 24 hourly refreshes along five public positions across the central parallel, then a forced reconnect at the final poll. These are locally calculated weights using the field counts and location charges from the probe. They exclude other network clients. The rolling ledger checks before each dispatch and reserves one unit of headroom at each threshold.

| Benchmark | Download | 24 polls | Reconnect | Combined | 31 repetitions |
| --- | ---: | ---: | ---: | ---: | ---: |
| Ligurian coast | 176 | 288 | 12 | 476 | 14,756 |
| Sparse coast | 112 | 240 | 10 | 362 | 11,222 |

Refresh sends a common UTC date window for the planned passages, stop and return at the limit. The window clips to available forecast hours. An open area without a crossing checks up to eight central public cells. Only explicit downloads request wider coverage. Low Data Mode allows trip batches bounded to 128,000 response bytes each and defers wider checks. A trip check can supply hours beyond the area dates without extending the saved rectangle's requested window.

A matched 304 renews the successful check while preserving retrieval time, issue and validity. Without a usable validator and cached representation, checks require a new response. A no-store response cannot populate the local archive. Synthetic tests cover these paths because neither live response offered a validator. On a missing field the previous eligible run can supply that field, with its own dates and an update gap. Each interpolation still uses a single run. Directions require a compatible magnitude from the same revision and grid.
