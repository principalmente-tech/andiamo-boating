# Original geometry and survey inspection · 18 December 2026

## Coastal evidence

[OpenPlanetData v1](raw.md) remains the original OSM source. The rights,
range and strong validator restrictions in that register still apply.
The extraction retains WKB path grouping including polygon holes, component
boundaries and closed lines. This metadata is optional on pre-existing
records. OSM tags and contributor accuracy vary. Shoreline orientation is
used only on original geometry. Display tiles, an empty extraction or
standalone piers never establish usable passage coverage. Original WGS84
geometry is used without smoothing. No vertical or epoch transformations
are applied to data with unknown references.

The same ranking is used for inspection and passage assessment. Invalid
dates and unsupported horizontal references cannot establish coverage.
Prefer finer applicable geometry and smaller documented uncertainty.
Comparable correction sequences can retire old constraints only within
their overlap, with matching reference epoch and vertical reference.
The OSM validator identifies a snapshot and cannot order corrections.
If the editions disagree, inspect the other version under Layers at the
crosshair. A replaced download retains unresolved navigation prohibitions
in the new local edition. Removal deletes those area records too.
Interpret only explicit navigation limits as prohibitions. Generic
access, rock and wreck records are supplemental evidence.

## Local chart enrichment

The following two research surveys permit offline inspection of their
vector data. The [CC BY 4.0 license](https://creativecommons.org/licenses/by/4.0/)
permits retrieval, adaptation, retention, bundling and redistribution
with attribution, source, license and change notices. The credits are
readable offline in Layers and the object inspector. No user registration
or payment. No service guarantee. The phone performs zero extra requests.
Build and verification use four fixed public Zenodo files, serially, with
length and SHA-256 checks. Stop on any error, including rate limiting.
No protected chart, raster bathymetry, tide product or reconstructed depth
is used for this enrichment.

- [Massimo Ponti and Eva Turicchia, Bathymetric map of the Rimini outport (2024)](https://doi.org/10.5281/zenodo.15816282),
  published 6 July 2025. The 19 June 2024 single-beam survey corrects
  for astronomical tide and refers depths to mean sea level. The provider
  interpolated contours by kriging. Selected 526 complete whole-metre
  contour records, preserving all 17,508 vertices including the zero line.
  Converted WGS84 UTM zone 33N to longitude/latitude with PROJ. The
  source provides no reliable clearance or line accuracy estimate.
- [Criado-Sudau, Sánchez-García, González-Pérez, Soriano-González, Fernàndez-Mora and SOCIB, High-resolution coastal topobathymetries](https://doi.org/10.5281/zenodo.20379067),
  v1.0.0 published 25 May 2026. Uses the 5 June 2024 Muro beach WGS84
  multipoint survey. In-situ RTK and multibeam observations underwent
  density reduction and quality control. Kept QC 1 submerged points,
  first point in each occupied 0.0005° bin. The 395 points are actual
  source positions, with no interpolation. Negated source altitude to
  give positive depth in metres below the survey geoid. The metadata
  specifies 0.05 m horizontal and vertical positional accuracy and does
  not name the geoid model. Never equate this surface to chart datum.

Both extracts are isolated historical information. Gaps between points,
other depth references, limits, clearance and later seabed changes
remain unknown. Neither a point nor a contour validates water along
a leg. There is no connection to the Explore grid. Remove a key from
SurveyCatalog.limits to disable ingestion and omit that dataset when
rebuilding the resource to withdraw bundling. If retention rights change,
remove affected local areas before using a new build.

## Reproduction

Use Python with pyproj 3.8.0 and pyshp 3.2.0 for
`python3 Scripts/surveys.py --build`. Only the compressed derived data
is packaged. The standalone `--verify` path uses standard Python struct
and zip readers to check the independent original Z and geometry of
every selected record. It projects all Rimini vertices back to UTM by
the forward series and rejects errors of 1 cm or more.

The opt-in `make live-leg` uses the public 0.1° cells containing Rimini
and Muro. Compare OSM against an independent GeoParquet reader using
the 18 December 2026 ETag in the original register. With PyArrow 26.0.1,
read row groups 5806 and 5931, filter by way ID and decode the WKB
little-endian line count and first and last coordinate pairs. Way
857881338 has 139 vertices, with the last beyond the rectangle.
Way 75487308 has 10 vertices. The live check verifies those references,
reopens the two editions from protected local storage, and hits both
original coastline and a referenced value. A changed record needs
another independent comparison before updating the expectation.
The offline `[Ee]vidence` tests use no network. Synthetic ring,
restriction, rollback and conflict cases are separate from real survey
decoding.

## Live results · 18 December 2026 13:17–13:18 UTC

The chart portion of `make live-leg` passed with Protomaps 4.15.2
20261216 z12 and OpenPlanetData v1 ETag
`"af9df5f9608efe44bf3c5c96f3e9d29a-5570"`. All requests were bounded
archive ranges. Only public rectangle selections were supplied. Both
cells reopened offline with zero missing base cells. Supplemental depth
coverage remains partial at both sites. The survey verification separately
downloaded 78,653,142 bytes. The independent Explore service test is
reported separately.

| Public rectangle | Ranges | Body bytes | Reopened features | Spot check |
| --- | ---: | ---: | ---: | --- |
| Rimini 12.5–12.6 E, 44.0–44.1 N | 32 | 69,082,928 | 659 | 8.0 m below MSL |
| Muro 3.1–3.2 E, 39.8–39.9 N | 23 | 42,757,549 | 531 | 0.05 m below survey geoid |

## Phase 6 · offline route replay

Use a fresh temporary directory for each live capture. The first command
downloads the Rimini cell via the same bounded public archive readers as
the survey check. The second process uses denied transport and opens only
the saved files. Keep the local chart outside the repository.

```bash
coast=$(mktemp -d)
LIVE_LEG=1 SUGGEST_COAST="$coast" make test FILTER=suggestionCoastalReplay
SUGGEST_COAST="$coast" make test FILTER=suggestionCoastalReplay
```

The 18 December 2026 run used the same two archive revisions as the
chart check above. It completed 32 ranges totaling 69,082,928 body bytes.
The 659 reopened features included 26 piers or breakwaters. The base
cell was intact. Survey gaps remain, and positional accuracy, clearance
and local notice completeness are unverified. No depth was inferred.

The offline pass checked the outward and return sketches, then drew a
second passage across OSM groyne 485581422 twice. Repairing the first
leg left the second blocked. Reopening and undoing restored the original
line. The whole-direction suggestion, an adjusted turn, recalculation
and an independent return passed. This is a geometry regression on a
particular edition. Recheck changes to the mapped structure before
changing the fixture. The benchmark timings and controlled one-way,
closure, width and corruption cases use synthetic data.

## Phase 11 · vertical clearance qualification · 18 December 2026

Reproduce with `make live-leg` from the repository root. The survey
verification checks original geometry and Z values independently. The
opt-in Swift replay downloads only the two public cells above, promotes
each to a local area and evaluates the reopened features without another
request. It reports excluded records by reason. A count of zero
qualifying records describes those downloads only. It gives no assurance
that a route has no shallows, bridges or overhead cables.

| Original source | Supported measurement | Clearance coverage |
| --- | --- | --- |
| Rimini survey 15816282 | Interpolated contours in metres below MSL | No measured least depth for an area, no documented opening, no current water adjustment |
| Muro survey 20379067 | Isolated submerged points relative to an unspecified geoid | No least depth between or around points, no opening, no tie to a water level |
| [OpenPlanetData v1](raw.md) | WKB geometry, raw maritime object tags and archive validator | No verified guarantee of a least depth or usable opening over an exact footprint for a published interval. A height can describe the structure itself |
| [TICON-3](harmonics.md) | Relative harmonic sum at the selected gauge | No relationship from harmonic zero to either survey or a local opening. A gauge choice or proximity cannot establish one |

The existing rights, credits, local withdrawal procedure and source
controls above and in the linked registers apply unchanged. There is no
new feed or network operation. Generalized PMTiles and the [Explore
grid](seabed.md) have no route measurement role. In particular, the
availability of regional model values, currents or surge supplies no
vertical tie. Elsewhere in the Mediterranean the two bundled extracts
supply no observations at all.

### Live replay · 15:22–15:24 UTC

All four source SHA-256 values matched. The chart revisions, range
counts and byte totals matched the earlier run above. Both cells had
zero missing base cells and zero supported vertical clearances. Of 659
features reopened at Rimini, 526 were contours and 21 were display
features. Of 531 reopened at Muro, 395 were isolated survey points and
17 were display features. No opening candidates were identified in
either local extract. Other original objects did not supply usable
measurements. The separate Naples and Málaga Explore samples each
reopened one 37,248-byte response and remained outside clearance review.

### Controlled evidence

`make test FILTER=clearanceRecord` uses the original layer input to
`ChartEngine.prepare` to exercise a synthetic least-depth area and an
available opening line. It promotes both to protected storage and checks
them after a cold read with newer, overlapping chart geometry. These
controlled features do not describe the real sites. Display layers cannot
supply measurements. A qualified original importer must establish rights
for the operation, an applicable chart edition, unchanged geometry with
explicit part boundaries, documented coverage, measurement semantics,
reference, revision and quality before attaching a record. A record is
valid only within its edition and its own support. A comparable
correction may retire it. Older records without that contract remain
unqualified. The stored objects retain their original source geometry,
tags, edition and cell masks. Rejection reasons can be recomputed locally
from them without recording the skipper's route.

The signed level for a controlled interval must already be referred to
the measurement datum, with a documented relationship specific to that
constraint. Both keys must match and the adjustment carries its own
revision and uncertainty. An unrelated adjustment leaves the reference
comparison intact. No station observation or modeled forecast is
converted by the chart reader.
