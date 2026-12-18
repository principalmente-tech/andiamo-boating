# Cold archive downloads on WSL

On 18 December 2026 the optimized Swift executable ran one process per rectangle with an ephemeral URLSession and an empty SQLite directory. Each new reader then ran in another process with transport denied. The recorded inputs are public test areas. No skipper coordinates are logged by the app.

| Measure | Genoa | Cyrenaica |
| --- | ---: | ---: |
| Centre, longitude and latitude | 8.95, 44.30 | 22.00, 32.85 |
| Requested W, S, E, N | 8.484251, 43.966667, 9.415749, 44.633333 | 21.603219, 32.516667, 22.396781, 33.183333 |
| Public W, S, E, N | 8.4, 43.9, 9.5, 44.7 | 21.6, 32.5, 22.4, 33.2 |
| Verified cells, both masks | 88 of 88 | 56 of 56 |
| Piers / coastline objects overlapping request by bounds | 285 / 62 | 8 / 17 |
| Display requests / bytes | 21 / 3,766,931 | 13 / 756,806 |
| Original requests / bytes | 42 / 178,538,196 | 14 / 45,060,843 |
| Total requests / bytes | 63 / 182,305,127 | 27 / 45,817,649 |
| Remaining to 250 MB | 67,694,873 | 204,182,351 |
| Download and extraction seconds | 50.76 | 15.65 |
| Peak process RSS, KiB | 308,056 | 116,944 |
| Peak chart storage, bytes | 2,237,960 | 528,928 |
| Reopened pier ID | osm/node/2456623679 | osm/way/667368461 |

The 40 × 40 NM convention uses 60 NM per latitude degree and longitude scaled by cosine at the centre. Snap outwards to tenths of a degree. [Display tiles](pm.md) and [raw row groups](raw.md) extend beyond the public cells. Only their common verified mask within the requested outline is shown as saved detail. The raw probe counts include margins. The table counts features retained after the bounding-box filter.

The installation data cost was 938,624 bytes for the overview and port seed, separately from the 1,549-byte Zstandard notice. Full signed app size remains unmeasured. The 250 MB comparison uses decimal response-body bytes including directory reads, the 12,627,641-byte footer and all other metadata. All requests returned 206 with matching lengths. No retries or redirects occurred. Protocol framing and TLS overhead are excluded. The display build was 20261216, version 4.15.2, application/octet-stream. The raw file was v1, application/vnd.apache.parquet. Exact validators and per-request ranges are in iteration-01/live.log. Peak RSS is wait4 for the individual writer process. Chart storage samples include SQLite journals at 5 ms intervals and can miss shorter peaks.

The independent reader verified the full source shape of pier 300277617 and the pier crossing 8.8° E, 119395248. The display reader extracts earth and water only. It cannot recover these pier objects or their names. All 388 independent source comparisons and the negative shelter probe are described in the raw register. No base gaps were observed in these two cuts. This does not establish real-world completeness. The cold comparison hashes the snapshot with sorted keys plus the overview and credit text. A separate synthetic replay covers holes, removed identity, unavailable optional facts and changed validators.

## Decision

Keep the small installation and download both archives directly on demand. Tag and bounding-box pruning before geometry decoding brought both runs under the new-area aim. A larger installed extract was unnecessary. Raw original coordinates survive separately from simplified display polygons. No intermediary or personal server is required. Both daily sources can change or retire. New cuts revalidate them. Oversize or incompatible pages can leave explicit gaps or invalidate an archive.

These are chart costs only. The 48-hour weather and other layers are future work. The aim is a comparison, never a rectangle limit. Larger areas can require significantly more memory, storage and time. In particular, decoded geometry and the cell index currently accumulate in memory for the selection. Test memory pressure, energy use, cancellation, file protection and native rendering on iPhone before relying on the result. WSL timings cannot establish phone performance or navigational accuracy.

## Repeat on the same day

The second complete run in live-repeat.log reproduced all 90 ranges, byte totals, revisions, coverage, sampled storage peaks and offline pier identities. Genoa took 73.92 seconds with 215,848 KiB peak RSS. Cyrenaica took 17.82 seconds with 118,224 KiB peak RSS. The benchmark also compared WKB reconstructed from the retained geometry against the independent SHA-256 references for ways 119395248, 300277617 and 667369797. All three matched. None of their 3, 32 and 12 vertices respectively appeared at the exact same coordinates in the display layer. Quantization alone can shift vertices, so this comparison cannot establish whether a pier is visible at a particular zoom.

## Phase 2 · checkpointed downloads and replacement

The first full staged run on 18 December 2026 used the same two 40 × 40 NM rectangles and archive revisions as above. Each writer created a new area, selected a pier and updated the same area through the foreground queue. The benchmark required the prior revision to remain available for recovery. A separate reader denied network access and checked a digest of the entire chart, camera, highlight, credits and overview.

| Measure | Genoa | Cyrenaica |
| --- | ---: | ---: |
| Transfer preview per pass, MB | 48.2–236.2 | 35.4–159.4 |
| Estimated requests and cost units | 98 | 66 |
| Observed requests per pass | 63 | 27 |
| Observed body bytes per pass | 182,305,127 | 45,817,649 |
| New download through verification, seconds | 54.97 | 21.52 |
| Replacement through verification, seconds | 59.99 | 19.00 |
| Peak preview for replacement, bytes | 294,561,856 | 210,888,768 |
| Observed peak disk, bytes | 186,887,626 | 46,976,625 |
| Observed peak RSS, KiB | 367,624 | 236,576 |
| Verified cells on each pass | 88 of 88 | 56 of 56 |
| Recovery-only payload, bytes | 11,766 | 8,088 |
| Cold read highlight | osm/node/2456623679 | osm/way/667368461 |

Disk sampling recurses into the staging directory every 5 ms. The peak includes compressed archive checkpoints and the old SQLite chart. Memory is the process peak across both passes. The first run printed cumulative requests at the end of the replacement. Subtracting the first pass gives the per-pass results above. The runner now resets the counters between passes. Recovery uses shared geometry when the same build is downloaded twice. A different build can require more space.

Both transfers fit their preview ranges. A 250 MB new-area goal applies to one download. This comparison counts response bodies including metadata, excluding transport framing. The preview is deliberately conservative and shows the cost of both archives. A measured overrun requires consent before the next piece. No numeric free request quota was assumed.

Installation assets remain 938,624 bytes of overview and seed plus the 1,549-byte Zstandard notice. Signed application size and iPhone resource use require the Apple build. These numbers cover the static map only. Phase 8 measures the full 48-hour pack. Batching bounds archive work to 128 public cells, with 16 MiB maximum individual reads. Decoded chart geometry and lookup tables still scale with the saved content. The two cuts do not establish a safe maximum device footprint.

### Repeat with final storage and accounting

The repeat reproduced both per-pass request counts, response bytes, complete masks and offline pier identities. Genoa took 52.79 seconds to save and 66.21 seconds to replace. Its peak was 186,899,918 bytes on disk and 453,060 KiB RSS. Cyrenaica took 17.92 and 20.15 seconds respectively, with 46,972,529 bytes on disk and 186,528 KiB RSS. The replacement peak previews were 294,561,856 and 210,892,864 bytes. The difference in Genoa memory peaks between runs warrants device profiling.
