# Bounded display extracts

## Evidence register · 18 December 2026

The enabled operation is a user-initiated offline cutout, analogous to a
single-zoom regional [pmtiles extract](https://docs.protomaps.com/pmtiles/cli#extract).
[Protomaps documents partial downloads](https://docs.protomaps.com/basemaps/downloads)
including a remote source. Its warning about hotlinking matters. No map view
loads remote tiles, the daily URL is never handed to a renderer, and a failed
download never triggers traffic during browsing. The operation reads an archive
directory and copies grouped byte ranges into local geometry. This is for the
personal app. No general-purpose tile endpoint, background polling or hosted
service is authorized here.

- Product is the [daily Protomaps Basemap](https://maps.protomaps.com/builds/),
  version 4, tested against 4.15.2. A cutout takes the UTC date two days back
  to avoid an in-progress daily build, within the documented week of retention.
  The downloaded metadata gives the actual version. A strong ETag protects the
  entire read. Future availability and stable URLs are not guaranteed. If
  retired, the operation fails closed and a later explicit download can use a
  newer date. A daily filename is not evidence of observation or issue time.
- The publisher identifies this as an ODbL Produced Work. [OSM
  copyright](https://www.openstreetmap.org/copyright) and [attribution
  guidance](https://osmfoundation.org/wiki/Licence/Attribution_Guidelines)
  apply. Retain locally and derive private display paths. Keep “© OpenStreetMap
  contributors” linked to the copyright page next to the chart, readable
  offline. No bundling of this archive, public database distribution, map
  export or sharing is enabled. Reassess attribution and ODbL database
  obligations before enabling any of those operations.
- No account or payment required. No numeric quota found on the download page.
  Group contiguous ranges, deduplicate shared tile payloads and stop on a rate
  limit. No availability or data quality guarantee. Disable the display source
  through the eligibility registry.
- [Layer definitions](https://docs.protomaps.com/basemaps/layers) cover global
  Web Mercator data. Use z12 earth and water polygons in the Mediterranean.
  At extent 4096 one grid step is roughly 1.7 m at 44° N, 2.0 m at 33° N.
  These are quantization steps, **not** horizontal accuracy. Simplification,
  stale or missing features, shoreline processing, tidal variation and tile
  clipping matter. This layer is display context only. Its mask says which
  cells have decoded polygons in each intersecting display tile. This neither
  establishes full-resolution coastline nor authorizes navigation, infers
  clear water or proves any maritime feature is absent.
- Binary profiles follow [PMTiles
  v3](https://github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md) and
  [Mapbox Vector Tile
  2.1](https://github.com/mapbox/vector-tile-spec/tree/master/2.1). Restrict
  to the observed clustered gzip MVT profile, a root and at most one leaf level.
  The shipped code uses system zlib.

## Live display-only checks · 18 December 2026 UTC

Two separate cold processes per rectangle used the Swift reader with ephemeral
HTTP sessions. Build `20261216.pmtiles` reported 140,444,880,723 bytes,
ETag `"46c6e52615d5cc74440dba8d976f1d82-524"`, metadata version 4.15.2.
Every response was 206 application/octet-stream. Counts include the header,
metadata, root, one leaf, and grouped tile bodies. There were no retries. Byte
counts are HTTP payloads and exclude framing. Each repeat returned the same
counts and coverage. Use the combined benchmark for total costs and gaps.

| Sample | Requests | Bytes | Seconds | z12 tiles | Land polygons* | Water polygons* | Cells with display |
| --- | ---: | ---: | --- | ---: | ---: | ---: | ---: |
| Genoa | 21 | 3,766,931 | 5.70, 4.95 | 182 | 98 | 271 | 88/88 |
| Cyrenaica | 13 | 756,806 | 3.07, 2.85 | 100 | 66 | 55 | 56/56 |

\* Counts are decoded MVT polygon features including multi-part shapes, not
counts of distinct real-world objects. The live logs are
`pm-genoa{,2}.log` and `pm-sparse{,2}.log` in the phase evidence directory.
No archive data is required by `make test FILTER=PM`, which uses synthetic bytes.

- Genoa requested west/south/east/north 8.484251, 43.966667, 9.415749,
  44.633333. Public cells span 8.4, 43.9, 9.5, 44.7. Inclusive tile
  coordinates are x 2143–2156 and y 1478–1490.
- Cyrenaica requested 21.603219, 32.516667, 22.396781, 33.183333.
  Public cells span 21.6, 32.5, 22.4, 33.2. Inclusive tile coordinates are
  x 2293–2302 and y 1647–1656.

The grouping here retrieves adjacent requested bytes only. Shared compressed
tile bytes can occur anywhere in a clustered file. This accounts for some
small reads far from the principal z12 ranges. The archive imposes no
dependence on viewport zoom or browsing order.

## Foreground display edition check · 18 December 2026

Run `LIVE_RELEASE=1 make test FILTER=liveReleaseIndex` from the bootstrapped
checkout. This makes one bounded GET to the public [build
index](https://build-metadata.protomaps.dev/builds.json) used by the
[publisher's build list](https://maps.protomaps.com/builds/). The [daily
build documentation](https://docs.protomaps.com/basemaps/downloads)
describes the version 4 channel. The index contains publication metadata
for the whole planet. No coordinates, device state, route or archive bytes
are required. Use it for private edition discovery with the same source
eligibility and chart credits as the cutout. No paid account, published
numerical request allowance or uptime guarantee was identified. Disable
through the display registry if access terms change.

Observed at 14:43 UTC, HTTP 200 application/json, 11,808 bytes, one free
request, max-age and s-maxage 600 seconds, no ETag or Last-Modified. A
128 KiB decoded cap applies even on chunked responses. The list included
builds through 18 December. The eligible release was 20261216, version
4.15.2, uploaded 16 December 09:03 UTC, matching the explicit cutout's
two-day lag. Only a single matching, recently uploaded build can establish
availability. Failed, stale, incompatible, non-storable or ambiguous indexes
cannot advance the successful date. Foreground discovery runs daily or by
manual request. It never follows URLs from JSON or accesses the archive.
The private receipt stores the eligible build key, check dates and outcome.
An offer for a newer eligible build leaves the installed chart untouched.
The check does not certify survey age, maritime detail or continued
availability of an original-geometry archive. The explicit replacement
still verifies both archives independently.
