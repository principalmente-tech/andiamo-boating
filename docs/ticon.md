# Station data register

Reviewed 18 December 2026 for a personal offline client. Revision
`PANGAEA.951610/6680aaa9a9bf/gesla3-1` is a single allowlist of stations,
metadata and harmonic series. A different archive, series, name mapping or
reference needs a new revision and independent numerical comparison.

## Data and permissions

Hart-Davis, Michael G; Dettmering, Denise; Seitz, Florian (2022): TICON-3: Tidal Constants based on GESLA-3 sea-level records from globally distributed tide gauges including gauge type information (data) [dataset]. PANGAEA, https://doi.org/10.1594/PANGAEA.951610

The [publisher](https://doi.pangaea.de/10.1594/PANGAEA.951610) requires the citation above.
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) allows copying, storage,
adaptation, display and redistribution with attribution, a license link and
indication of changes. The portable reference cases in harmonics.json and the
client's readings are selected, unit-converted and calculated derivatives.
The Tide sheet includes the full citation, license, changes and identity credits
as offline text, including URLs. The app has no archive export, sharing or
redistribution operation. No account, purchase, retention expiry or numerical
quota was identified. Network charges may apply.

The [public archive](https://download.pangaea.de/dataset/951610/files/TICON_3.zip)
returned one HTTPS 206 response for bytes 0–2836542 on review. Only the
archive URL is transmitted. The client requires an exact content range,
length, identity encoding and application/zip. The SHA-256 pin
`6680aaa9a9bfbfc1e124554f03f6ea0e97c21ef320b4ed9973aa9c193e9dcabd`
covers all 2,836,543 bytes including names, directories, lengths and CRCs.
Changes fail before inflation. The first member TICON_3.txt begins after
41 bytes and consumes 1,941,428 compressed bytes. Raw DEFLATE must terminate
at exactly 14,548,217 output bytes. A 64 KiB scratch buffer keeps only six
reviewed extents (25,208 bytes total). The PDF is never inflated by the app.

For emergency withdrawal remove the operation in Ticon.permitted. Access,
derivation, retention and display are separate checks. Disable the entire
layer with the queue's tidesEnabled flag. Withdraw retention to purge the
stored archive. Disable individual stations by removing their records and
bumping the revision. Never enable an unverified update by changing the hash
alone.

## What constitutes an identified gauge

The [manual](https://download.pangaea.de/reference/116264/attachments/TICON_3_UserManual.pdf)
enumerates **14** fields despite its introductory count. The file has 138,840
CRLF records in 3,471 blocks of 40 tab-delimited rows. R2 is right-padded.
Each accepted block requires the complete ordered code set, invariant
coordinates, quality fields, dates, source and Coastal type. Wrapped longitude
is normalized to signed degrees at the original 0.001° resolution. Amplitude
is converted from centimetres to metres. Greenwich lag remains in degrees.

TICON column 13 conflicts with source labels in the original records, for
example gesla.rws at Napoli. It is checked for consistency within the block
and never used to name a station. Identity was checked independently using
[Haigh et al., GESLA-3](https://doi.org/10.1002/gdj3.174), via the
[geslaR](https://eireextremes.github.io/geslaR/) public Parquet mirror.
The original station code, name, position within one last published digit,
first and last usable UTC dates and **exact** accepted observation count must
agree. A place search cannot qualify a gauge.

| GESLA-3 file stem | Site | First to last usable date | Count | Latitude, longitude in TICON |
|---|---|---|---:|---|
| algeciras-alg-esp-cmems | Algeciras | 2009-07-16 to 2021-01-31 | 99527 | 36.177, −5.398 |
| algeciras-alge-esp-ieo | Algeciras | 1943-07-01 to 2015-12-31 | 1357464 | 36.117, −5.433 |
| genova-gen-ita-cmems | Genova | 2017-08-03 to 2020-02-29 | 1305957 | 44.410, 8.925 |
| genova-gen-ita-ispra | Genova | 1998-12-11 to 2021-05-10 | 970177 | 44.410, 8.925 |
| laspezia-las-ita-ispra | LaSpezia | 2010-01-01 to 2021-05-10 | 319318 | 44.097, 9.858 |
| napoli-nap-ita-ispra | Napoli | 1986-10-10 to 2021-05-10 | 969718 | 40.841, 14.269 |

To reproduce the identity checks, append each stem and `.parquet` to
`https://gesla-dataset.s3.eu-west-1.amazonaws.com/parquet_files/` and
run the following locally with DuckDB 2.0.1 over those six files.

```sql
select file_name, site_name, lat, lon, min(date_time), max(date_time), count(*)
from '*.parquet' where use_flag = 1 group by all order by file_name
```

[GESLA licensing](https://gesla787883612.wordpress.com/license/) permits
research with provider-specific restrictions, including limits on consultancy
for CMEMS. The build uses six isolated site identity checks from the 5,119
record inventory. The app contains factual identifiers and the TICON quality
fields. It never accesses, derives predictions from, retains, displays or
redistributes GESLA observation series. No cost for the research checks.
No claim of a common observation datum or commercial rights. The original
providers ISPRA, CMEMS and IEO are acknowledged in the Tide sheet.

## Screening and coverage

The review limits are conservative eligibility filters for this pinned dataset,
not statistical confidence bounds. Reject series with any negative or invalid
amplitude, lag or uncertainty, amplitudes above 10 m, lags above 360°, reported
amplitude standard deviation above 0.02 cm or lag standard deviation above
5° on any constituent. Zero reported uncertainties may reflect rounding.
Require at least 730 days after deducting the longest gap and downweighting
the remainder by the available percentage. This ranks sustained records
above short high-frequency ones without treating the score as actual uptime.

The two Genova records have the same code GEN and position at published
precision. Both support only Greenwich phases relative to harmonic zero.
Require M2 amplitude agreement within 1 cm and circular lag agreement within
10° (about 21 min), coarse checks against incompatible records. Their actual
differences are 0.186 cm and 1.347°. Choose the longer effective record
(about 7,130 vs 935 days) intact. Ties and conflicting references stay out.
Algeciras has two distinct locations about 4 NM apart and different codes.
Append the original codes ALG and ALGE to distinguish the stations.
No other location has passed this version's full review. Even at a named
station a calculation cannot establish actual water depth or gauge accuracy.

The two mainland Spanish locations use Europe/Madrid and the Italian
locations Europe/Rome per [IANA tzdb](https://www.iana.org/time-zones)
zone1970.tab, checked against local tzdata 2026f. The zone identifiers and
public-domain time rules are free to consult, use, retain, display and share.
The app uses installed OS rules, with UTC alone for unknown zones. Remove
the zone mapping if its jurisdiction becomes uncertain. Future legal time
changes depend on OS updates.

Basin matching reuses local chart water and barrier geometry under the
existing [display](pm.md) and [original geometry](raw.md) profiles and
their saved revisions. The [chart register](register.md) covers access,
derivation, private retention, display and disable controls. No extra network
access, charge or public redistribution. Keep the adjacent linked © OpenStreetMap
contributors credit. Incomplete geometry, uncertain connections and unreviewed
stations can leave local gaps anywhere in the supported region.
