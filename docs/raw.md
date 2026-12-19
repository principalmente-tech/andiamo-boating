# Original maritime geometry and Phase 13 shelter probe

## Register · checked 18 December 2026

[OpenPlanetData's daily OSM planet](https://openplanetdata.com/datasets/openstreetmap/planet/)
is global. The app restricts use to its Mediterranean envelope. The direct
[v1 GeoParquet file](https://download.openplanetdata.com/osm/planet/geoparquet/v1/planet-latest.osm.parquet)
changes in place. The first range supplies a strong ETag. Every following
range requires that same tag and file length, including during a daily
rollover. A new explicit download can take the next revision.

[Terms of use](https://openplanetdata.com/terms/) and
[OSM copyright](https://www.openstreetmap.org/copyright) support free
retrieval, local extraction, transformation and offline retention under
[ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/). Keep “©
OpenStreetMap contributors” linked to the copyright page at the chart
edge, even offline. Public database adaptations carry credit and
share-alike obligations. No redistribution, export or bundling of this
layer is enabled. Disable by removing the original geometry entry from
`Source.registry` or setting its enabled flag to false. No key, payment
or published rate limit. Use considerate range requests only. Availability,
accuracy and timeliness vary with the host and community contributions.

The v1 schema uses WKB in longitude, latitude order and the GeoParquet
[default CRS](https://geoparquet.org/releases/v1.0.0/) (OGC CRS84).
The resolution setting of zero means no added simplification. It gives
no accuracy guarantee. The record preserves all source tags, including
local names, unit strings and quality or date annotations when present.
No explicit per-feature revision, vertical datum, horizontal accuracy,
validity interval or issue time is assumed. The OSM object type and ID
identify the record within the stored layer revision. Water clearance,
depths and safe passage remain unknown.

## Independent live sample

On 18 December 2026 the v1 file returned HTTP 206,
`application/vnd.apache.parquet`, 186,867,902,326 bytes total, ETag
`"af9df5f9608efe44bf3c5c96f3e9d29a-5570"`. The footer advertised
1,531,698,693 rows across 12,493 groups. A separate PyArrow 26.0.1
reader inspected ranges for the public blocks below. The Swift reader
also ran against those recorded ranges. These are decoding checks.
Use the cold benchmark logs for actual end-to-end costs and timing.

| Public bounds, longitude then latitude | Candidate groups | Geometry groups read by Swift | Coastlines | Piers | Marinas | Anchorages |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 8.4–9.5 E, 43.9–44.7 N | 30 | 8 | 74 | 289 | 41 | 15 |
| 21.6–22.4 E, 32.5–33.2 N | 9 | 2 | 17 | 8 | 1 | 0 |

The independent comparison selected the same public boxes using row
group minima for xmin and ymin, maxima for xmax and ymax, then individual
bbox overlap. For each pier and coastline in the geometry groups, the
Swift vertices encoded back to the original little-endian Point,
LineString or Polygon WKB byte-for-byte. All 388 IDs matched once,
including nine piers straddling a public block seam. For a repeat check
within this revision, select `osm_type = 'way'` in row group 5856 and
inspect pier 119395248. Its three longitudes span 8.8008677, 8.8000708
and 8.7990263 E across the 8.8° edge. WKB SHA-256 is
`32090b2e6cf263034f8f8776affcfa9b1cdb386a129c0b145cacaaa88084bc0b`.
Pier 300277617 retained its 32-point outline, SHA-256
`e47f9a32c34342caadc7774ac1d484622b419b6afe3a83f382cabae14600b90f`.
This comparison checks encoding fidelity to OSM. It cannot verify
real-world positions or detect an unmapped obstruction.

The initial row-group filter alone implied about 2,017 MB and 896 MB
of compressed geometry respectively. Reading type, ID, tags and
bounding boxes first allowed skipping those geometry columns with no
matching coastal features. The recorded Swift requests totalled
178,538,196 and 45,060,843 body bytes including the footer. The parser
supports the observed single-page, Zstd-compressed layout with optional
dictionaries, delta encoding and split doubles. New encodings or
inconsistent metadata invalidate the extraction. A group index over
16 MiB or 200,000 rows, or a required geometry block over 40 MiB,
leaves affected cells unverified. Ordinary pages expand to at most 64 MiB. For
required features whose bounding boxes span at least 180 degrees,
an oversized column can instead be checked for false intersection
across the date line. The reader walks at most 32 page headers in
192 MiB, streaming selected pages (320 MiB expanded per page, 16 MiB
Zstd window, 16 MiB selected WKB in total). It checks every selected
frame and the total row count. A feature is excluded only if all its
component paths have unambiguous bounds disjoint from the request.
Unresolved intersections still leave gaps. Normal transfer approval
and storage checks apply to every range.
Ferry routes and submarine cables are outside this extraction. The
reader never closes a gap or uses the absence of records as evidence
for safe water. Complete scans with no matches describe the indexed
data only. The display layer has a separate coverage check.

## Local shelter unknown

The sample counted `leisure=marina` and `seamark:type=anchorage`
objects, without merging nearby points and polygons. These are object
counts, not counts of distinct destinations. Node 4684455178 had
only its anchorage type. Way 238790496, Marina Molo Vecchio, had a
marina category and harbour type. Way 788022105 was an unnamed marina
in the sparse sample. None of the 57 objects exposed a directional
wind, swell, shelter or exposure field. Way 696077996 included a
seasonal date range in free text without sufficient context to establish
what it governs. No directional convention, protected sector, seasonal
access or shelter score can be assigned. Preserve the original tags under
the same offline rights. Keep Phase 13 shelter unknown until independently
documented fields distinguish direction from or toward, wind from waves,
and protection from exposure.

## Reproducible tests

`make test FILTER=raw` uses a synthetic four-row file generated by
`Scripts/raw/seam.sql` with DuckDB 2.0.1. This optional generator and
the independent PyArrow check are separate from the app and bootstrap.
The runtime uses [Zstandard 1.5.7](https://github.com/facebook/zstd/tree/v1.5.7)
under the [BSD license](raw-zstd-LICENSE.txt). Include the notice with
binary distributions.

## Offline listings · 18 December 2026

The Places v1 tag selection uses the same original data product and
permissions as the chart above. The revision includes the archive validator.
No additional provider, location permission, key, server search or per-name
request is involved. The existing original-layer disable control and
mandatory chart-edge credit apply. The additional bundle cost for listing
data is zero bytes. Only user-initiated area downloads read these records.
Type, object ID, original geometry and tag map survive the local extraction.

A single object may carry both a chart symbol and several stop categories.
A restaurant on a pier remains a pier. Private site access alone supplies
no navigation ban. The marine fuel label requires marine-specific tags,
and does not establish access or verified service. An unspecified mooring
has no buoy classification without a supporting category. A general store,
tap or fuel pump nearby supplies no evidence about facilities at a marina.
No completeness, accuracy or currency of listings is guaranteed.

Edition schema 3 commits a digest of the name, alias and role index with
the geometry manifest. Schema 2 editions are checked against their own
original name keys. Searches rebuild from current verified records only.
Legacy downloads lack the Places v1 marker and can still supply partial
results. Listing-only geometry pages are read last and subject to the same
transfer approvals. Missing optional pages and bad optional shapes leave
a listings gap. The tag scan and original barrier geometry remain mandatory.
Rollover or a changed validator still invalidates the combined download.

### Independent controls

For the recorded ETag above, read the intersecting row groups with
PyArrow 26 and filter the bbox columns against the requested rectangles,
without rounding the rectangle out to download cells. Use the point at
8.95 E, 44.3 N or 22 E, 32.85 N with half-height 1/3 degree and
half-width 1/(3 cos(latitude)) degrees. Count exact source tags before
combining identities. The archived ranges gave the following controls.

| Tag | Liguria | Cyrenaica |
| --- | ---: | ---: |
| amenity=restaurant | 1530 | 34 |
| amenity=fuel | 258 | 42 |
| natural=beach | 269 | 8 |
| leisure=marina | 34 | 1 |
| seamark:type=anchorage | 11 | 0 |
| leisure=slipway | 52 | 0 |
| seamark:type=mooring | 2 | 0 |

Neither mooring node (4604130957, 4604130958) specified a buoy.
Record 3257385215 named a fuel station in the small craft facility
category. Record 2258131296 had shop=chandler. The benchmark checks
sample IDs, exact names including unnamed records, and roles on both
installation and a fresh transport-denied reopen. A different archive
requires fresh independent observations. The existing pier WKB checks
apply unchanged. Counts from these archived ranges are separate from
live availability and from the synthetic input in Scripts/raw/stops.sql.

The independent block scan identified two omitted large geographic
references in each public footprint. Liguria intersects the bboxes for
Penisola italiana and Golfo di Genova in group 12478 (130,496,846
compressed geometry bytes). Cyrenaica intersects البحر الليبي and
المغرب العربي in group 12477 (137,763,415 bytes). Both geometry columns
exceed the 40 MiB limit. Smaller representations may coexist, including
a separate Golfo di Genova node in group 5853. No centroid was fabricated
for the unavailable records. This explains the partial listing warnings
even when all base cells pass. The sample counts cannot rule out other
gaps or omissions in OSM.

### Live run · 18 December 2026, 15:50–15:57 UTC

`make benchmark-coasts` ran the two nominal 40 × 40 NM, 48-hour
downloads and replacements. Both used the OpenPlanetData ETag above,
Places v1, the 15816282/20379067 survey catalog and display 4.15.2
20261216 z12 (ETag `46c6e52615d5cc74440dba8d976f1d82-524`).
The bundled overview and seed occupied 938,624 bytes separately.

| Measurement | Liguria | Cyrenaica |
| --- | ---: | ---: |
| Requested longitude E | 8.484251–9.415749 | 21.603219–22.396781 |
| Requested latitude N | 43.966667–44.633333 | 32.516667–33.183333 |
| Verified public base cells | 88/88 | 56/56 |
| Installed place records | 2,190 | 85 |
| Chart requests / bytes per download | 70 / 256,627,291 | 27 / 45,817,649 |
| All install requests / response bytes | 81 / 260,096,523 | 88 / 51,073,490 |
| All replacement requests / response bytes | 136 / 259,032,091 | 85 / 48,010,165 |
| Install high estimate in bytes | 278,073,743 | 184,502,031 |
| Installation / replacement seconds | 122.60 / 139.49 | 79.39 / 52.52 |
| Peak resident KiB | 524,844 | 272,528 |
| Peak storage bytes, sampled every 5 ms | 274,422,602 | 54,481,622 |
| Cold index / restaurant query milliseconds | 603 / 22 | 174 / 1 |

The dense installation exceeded the decimal 250 MB aim by 10,096,523
bytes, within the displayed allowance. A separate process denied network
before opening and reproduced the fingerprints, seven and four public
place samples respectively, and 1,530 and 34 restaurant results. All three
historical pier WKB digests matched. Dense fuel roles counted 262 where
the narrower amenity check counted 258. Marine-specific evidence included
Erg Casaccia with listed seasonal hours. No explicit buoy match appeared
in either sample.

Both areas had partial listings as above, partial marine forecasts,
no local survey extract and unavailable weather warnings. Navigation
warnings were partial in Liguria and unavailable in Cyrenaica. Liguria
hit a 502 on the optional seabed service and retained 2/88 grid sections
initially and 44/88 after replacement. Cyrenaica retained 29/56 both
times. These measurements describe the WSL benchmark and observed
responses only.

### Directional evidence review · 18 December 2026

The 57 original objects above remain the independent historical sample.
The extended `make benchmark-coasts` probe compares every retained stop,
berth, mooring and sounding feature to its decoded OpenPlanetData v1
record before chart clipping. Counts can fall between the public cells
and the selected extent. The probe checks full tags and geometry, prints
candidate key frequencies for each stage, and compares the replacement
fingerprint with a separate offline read. A key name alone cannot qualify a
measurement. For example, capacity gives no vessel dimension.

The probe samples a three-hour visit at up to four exact public water pins
in stable ID order. A short timing baseline sets arrival only. A zero pin
count leaves this test unavailable for that coast. The forecast is the
existing [Open-Meteo area download](forecasts.md), with its own per-product
rights, version, age, expiry, credits and disable controls. Disconnected
water, an unsupported cell or an absent hour leaves a forecast gap. A
nearshore coarse reading gives regional context. Comparisons reuse the
same archived tags and forecasts, with no new endpoints, transfer or stored
results. A pack without typed sectors encodes no new field.

Two additional free public catalogs were checked for applicability.

- The [NGA World Port Index field definitions, page 4](https://msi.nga.mil/api/publications/download?key=16920959%2FSFH00000%2FWPI_Explanation_of_Data_Fields.pdf&type=view#page=4)
  describe a combined rating over the working port area. The heavy swell
  entrance flag has no sector either. Neither supplies independently
  bounded wind and swell evidence at a confirmed stop.
- [EMODnet Physics](https://emodnet.ec.europa.eu/en/physical-parameters)
  catalogs observations and model products including wind direction and
  wave measurements. The published parameter list provides no documented
  directional shelter sectors for Mediterranean anchorages.

Neither catalog enters the app. No access, derivative, storage, display
or redistribution operation is enabled for those sources. Existing OSM
tags remain under the register above and no OSM directional adapter is
enabled. Qualifying directional coverage remains unresolved. Keep
**Local shelter unknown** even when the forecast is complete.

Controlled tests exercise a separate typed, point-specific record carried
in the original feature. It supplies a credit, revision, validity window,
wind or swell, protection or exposure, and clockwise true-from bounds.
Intervals split at validity changes and crossings of either bound on the
shorter forecast arc. The opening bound is inclusive, the closing bound
exclusive. Opposing meanings give an unknown. The denied-network stop
replay reopens this record and then replaces it with an unqualified tag.
The 359° to 1° crossing and later change at 75 minutes verify the
calculation only. They provide no evidence of real directional coverage.

### Comparison measurements · 18 December 2026

The extended live run reused the bounds and sources from the earlier
download check. Counts below include relevant mooring and sounding
records in addition to place listings. The two populations overlap.

| Observed in the public download | Liguria | Cyrenaica |
| --- | ---: | ---: |
| Relevant original records | 2,702 | 85 |
| Installed and reopened records | 2,192 | 85 |
| Original marinas or anchorages | 57 | 1 |
| Reopened marinas or anchorages | 45 | 1 |
| Capacity keys before clipping / reopened | 25 / 19 | 0 / 0 |
| Exact water pins available for the visit probe | 9 | 0 |
| Forecast storage in bytes | 611,372 | 311,018 |
| Install requests / response bytes | 166 / 263,299,364 | 88 / 51,073,604 |
| Replacement requests / response bytes | 162 / 260,037,784 | 85 / 48,010,169 |
| Peak storage bytes sampled every 5 ms | 276,443,333 | 54,475,229 |

All retained public records matched the decoded originals on installation
and replacement. Both cold reads reproduced the chart and forecast
fingerprint with transport denied. Both packs reported partial listings
and limited depth information. None of these records supplied depth,
berth dimensions or directional sectors. The dense installation exceeded
the 250 MB aim by 13,299,364 bytes. Comparing stops added zero requests
and no new stored payload to either download.

Four Ligurian public pins were sampled from 18:00:23 to 21:00:23 UTC.
Three had coarse wind context at the opening interval, with estimated
midpoints of 6.4 kn from 028° true and twice 4.6 kn from 076° true.
The fourth lacked wind. All four showed a swell gap and unknown local
shelter on replacement and reopen. Cyrenaica had no eligible exact pin
for this live visit check. Neither modeled directions nor the separate
controlled-sector replay establish shelter at these sites.
