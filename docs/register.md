# Enabled products and operations

Reviewed 18 December 2026 for this personal, free, offline client. No account, credentials, remote routing, public export or sharing. The two chart archive readers run only on explicit Download, without hotlinking, analytics or persistent HTTP caches. Do not infer permission to use online tile services from permission to read downloadable archives.

## Installed context

[Offline port clocks](port-zones.md) covers the bundled Timezone Boundary Builder database, ODbL terms, lookup limits and rebuild.

[Natural Earth 5.1.2](https://github.com/nvkelso/natural-earth-vector/tree/v5.1.2/geojson) 1:10 million land and ports. Both source files downloaded successfully over HTTPS. [Public domain terms](https://www.naturalearthdata.com/about/terms-of-use/) permit retrieval, editing, local retention, bundling and redistribution. Credit is optional. No charge, API account, numerical quota or uptime commitment identified for these build-only files. Rebuilds reuse locally hash-verified input. Disable by removing the relevant records from Scripts/overview.py and regenerating Basin.json before building. The source digest check prevents silent replacement.

Land is clipped to 13° W–43° E, 23–53° N for context beyond the download edge. The port point index covers 7° W–37° E and 29–47° N. Six editorial place labels preserve local scripts at basin scale. Coordinates use WGS84 longitude and latitude. Generalization, omissions and displaced points are expected. No berth, channel or routing use. Raster tiles, remote fonts and system map caches are unnecessary.

## On-demand data

- [Seabed overview register](seabed.md) covers EMODnet Bathymetry DTM 2022. This context layer is isolated from navigation.

- [Station data register](ticon.md) covers the free, pinned TICON-3 archive, checked on a new area download or explicit tide repair. [Prediction evidence](harmonics.md) covers the eight constituents and [station inspection](tides.md) describes spatial limits and replay.

- [Navigation service register](navigation.md) covers PING AVURNAV TOULON.
- [Regional weather register](weather.md) covers Météo-France Vigilance and the MeteoAlarm decision.

- [PMTiles register and measurements](pm.md) cover display polygons and supported zoom.
- [GeoParquet register and probe](raw.md) cover original OSM geometry, seam validation and shelter fields.
- [Original geometry and survey register](leg-evidence.md) covers the Rimini and Muro vector extracts, their independent verification, and restriction handling.
- Both products require the adjacent linked **© OpenStreetMap contributors** credit. The wording and [copyright destination](https://www.openstreetmap.org/copyright) are compiled into the chart. The footer remains readable offline. Opening its external link requires a browser connection.
- Source.registry is the allowlist. Remove an entry, set enabled to false or withdraw a required operation before building to disable the corresponding download. The original geometry profile requires zero additional simplification. The display profile allows grid spacing up to 2.2 m. Neither figure is a positional error bound. Validity defaults to unrestricted private retention where no expiry is specified. Issue time stays unknown. A disabled or unsuitable mandatory profile leaves a gap. No alternative is enabled without evidence. Archive data is excluded from the app bundle.
- Every range is capped at 16 MiB. Date and version alone are insufficient for the live readers, which require a strong validator. Persisted data includes revisions, date downloaded, requested extent and returned mask. Protected Application Support holds the SQLite transaction, immutable SHA-256 blocks and view state. A changed block fails validation. A complete crossing object can be referenced from several sections. A missing section is hatched and excluded from hit testing. Local labels never establish coverage.

## Software

Swift and swift-format 6.2 from the same Swift.org distribution are build tools under Apache 2.0 with Swift runtime exceptions. The sole SwiftPM dependency is [Zstandard 1.5.7](https://github.com/facebook/zstd/tree/v1.5.7), exact revision in Package.resolved. Use its BSD 3-Clause option. Its license is included in the Coast resources. Platform SQLite (public domain) and zlib (zlib license) use OS headers and libraries. Apple CryptoKit and SwiftUI are SDK frameworks. Linux uses OpenSSL 3 (Apache 2.0) for the same SHA-256 operation. The optional Debian libxml2 compatibility library (MIT) runs only the Linux build tool. Platform libraries follow the installed SDK or distribution security updates.

## Local suggestions · 18 December 2026

Private, on-device route derivation uses the same permissions and original
geometry as hand review. [OpenPlanetData v1](raw.md) supplies original OSM
paths under ODbL 1.0. Keep the linked © OpenStreetMap contributors chart
credit offline. The [navigation register](navigation.md) documents Etalab
Open Licence 2.0 derivation and retention for the PING service. Keep its
source and publication date with placed notices. Neither operation needs
an additional fetch. No export, redistribution or remote route service
is enabled. Withdrawal of original geometry or notice derivation rights
requires disabling the corresponding source as described in those registers.

Only eligible saved footprints establish base coverage. The overview,
display tiles, Explore grid, surveys, pins and pending downloads cannot
supply water connections. Generic dangers remain findings. Confirmed
navigation prohibitions, including future and uncertain-hour ones, apply
throughout the untimed search until expiry or trusted cancellation.

The search subdivides occupied coastal cells and adds local turns at
constrictions. It minimizes WGS84 distance on the resulting directed
graph. A finer search follows an unsuccessful pass. Each pass checks at
most 20,000 candidate links and limits the frontier to 500,000 links.
The finest pass uses 512 cells plus nearby vertices. An unresolved search
cannot establish that no physical passage exists. Every proposed leg
still needs the original geometry checks and explicit skipper review.

## Timed checks · 18 December 2026

Use [offline port clocks](port-zones.md) for home and stop labels. Trip
speed is a single average over ground. No current, weather, waiting time
or safety allowance enters the crossing clock. Time passes through turns
and required points at full distance precision. A return checked at the
travel-time limit is a separate calculation from the planned return.

The timed search uses the same bounded graph, retaining alternate arrivals
at a vertex when a scheduled restriction could change the result. It does
not insert waiting or claim to enumerate every physical course. Navigation
notices use the locally retained ledger, including effective updates and
cancellations. A contact includes both endpoints. A notice starts at its
published instant and expires at the end instant. Chart prohibitions can
be narrowed only by a valid pair of start_date and end_date timestamps
with explicit UTC or numeric offsets. Other hour formats and unrelated
opening hours cannot relax a prohibition. A missing crossing clock keeps
the conservative untimed behavior.

Selections live in the protected personal record. Each revision carries
its own geometry, turn origins, settings, schedule, review digests and
references. Notices remain in their separate ledger under its normal
retention rules. History never reconstructs vanished wording or restores
an old approval. A new comparison uses current local evidence and labels
lost detail. No departure, draft or revision is sent to a provider.

## Reproducing basin evidence

The access dates and revisions in each linked register describe its last
observation. Recheck each one separately before recording a new result.
[Weather and marine forecasts](forecasts.md) include the two Open-Meteo v1
products, allowed fields, disable controls, attribution and validity.
[Vigilance](weather.md) is regional. Offshore severe weather remains
incomplete. [Navigation notices](navigation.md) have their own service
area. Outside either service, preserve the gap even when the other source
responds. A place without documented shelter remains unknown.

Run these checks from the WSL checkout after bootstrap.

```sh
make build
python3 -B Scripts/benchmark_test.py
LD_LIBRARY_PATH=.tools/usr/lib/x86_64-linux-gnu python3 -B Scripts/benchmark_sweep.py .build/debug/Bench
make test FILTER=MeteoTests.dailyBudget
```

The offline sweep partitions the bundled Natural Earth land rings at
tenths of a degree and tests each intersected cell in the 7° W–37° E,
29–47° N envelope against selection and both registered archive profiles.
It checks an extra ring around the envelope for overreach and reports
failing southwest corners. The envelope includes inland waters and parts
of adjacent seas. This checks eligibility only. It cannot establish a sea
boundary, complete islands, live archive coverage or safe passage.

Check remaining free allowances including other clients before any live
probe. Use `LIVE_BASIN=1 BASIN_MAX_BYTES=250000000 make benchmark-coasts` to add five public base
cuts to the two independent cold profiles. Each cut needs both archives,
original coastline and display water, a complete saved mask, a successful
review of the specified segment, an overzoom label and a blocked extension
beyond saved detail. The approach tests exercise the edge of the selected
rectangle. They cannot establish onward coverage of the Atlantic, Marmara
or Suez. Kos to Bodrum uses explicit home and stop zones. These samples
exclude supplemental layers. Reuse is limited to 64 MiB of identical,
validator-pinned range reads during the five cuts. No source data belongs
in uploaded evidence.

For the Liguria and Cyrenaica profiles compare the installation body totals
by host, including retries, to the decimal 250 MB aim. Replacement has its
own totals. Record the area, window, missing cells and fields, revisions,
elapsed transfer and extraction, sampled peak storage, peak RSS and cold
read fingerprint. Report installed bundle size separately on the simulator.
A missing response, missing audit, failed cold read or unresolved layer
stays open. The forecast day and reconnect weights are a deterministic
replay, independent of the live transport measurements and shared quota.
Only public sample coordinates belong in these development tools. Keep
personal records and raw request URLs out of evidence. The enabled sources
need no keys. Verify backup exclusion and protection on Apple storage
separately from the portable SQLite tests.

A change to the estimate stops the sample by default. Set BASIN_MAX_BYTES
to an explicit decimal byte ceiling per independent base cut to accept
revised estimates up to that value during the live sweep. Each increase
is printed. This option has no effect on the app or either cold profile.

The optional BASIN_MAX_BYTES explicitly approves revised estimates up to that
many bytes per sample. Without it the benchmark stops at the first overrun.
On 19 December the Port Said approach required a wide-object page in the
OpenPlanetData v1 archive (ETag ae9afe046605af577bdd47397f1ef292-5570).
The two component bounds of relation 8890494 fall in the Pacific. Its
combined bounding box spans all longitudes. Full validation of the selected
page and separate component bounds allowed this revision to pass without
ignoring restrictions in the requested area. Missing survey depths, local
listings and unknown notice coverage still apply.
