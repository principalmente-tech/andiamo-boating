# Relative tide at a gauge

The number is the sum of eight astronomical constituents at a particular station. Zero is the zero of this harmonic sum, with no constant term, trend or vertical offset added. A negative value means the sum is below that reference. No offset to mean sea level, gauge zero or chart datum is established. No depth or clearance calculation can use it.

## Input contract

Hart-Davis, Michael G, Dettmering, Denise and Seitz, Florian (2022). [TICON-3: Tidal Constants based on GESLA-3 sea-level records from globally distributed tide gauges including gauge type information (data)](https://doi.pangaea.de/10.1594/PANGAEA.951610). PANGAEA. [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The adapted test vectors in [harmonics.json](harmonics.json) contain one 40-row block per gauge, with longitude normalised, amplitudes converted to metres and the corresponding predictions. The [manual, §2](https://download.pangaea.de/reference/116264/attachments/TICON_3_UserManual.pdf) specifies centimetres and degrees of Greenwich lag. We subtract lag and never add a longitude or local-time adjustment.

Only the eight identified lines below enter the model. This deliberately limits the calculation to principal diurnal and semidiurnal tides whose identities and satellite corrections were checked independently. Other tidal constituents, seasonal variation, weather and changes at the gauge can affect both water level and timing. The output cannot represent a complete tide table or a water level measurement.

## Calculation

Use continuous civil UTC days of 86,400 seconds, with no separate leap-second resolution. Follow the UTide astronomical time convention, using UTC in the polynomials as well as in the rotation angle. The polynomial origin is 1899-12-31 12:00 UTC, or Unix seconds divided by 86,400 plus 25,567.5 days. This convention includes the half turn at noon. The polynomials in Harmonics.swift use the Explanatory Supplement (1961, pp. 98 and 107) elements as tabulated by [UTide](https://github.com/wesleybowman/UTide/blob/master/utide/astronomy.py). The argument variable is elapsed days divided by 10,000. With lunar longitude s, solar longitude h and lunar perigee p, T equals Greenwich solar time in degrees plus h minus s.

| Code | Identity | Greenwich argument V in degrees | Nominal cycles/hour |
|---|---|---|---:|
| M2 | principal lunar | 2T | 0.0805114007 |
| K1 | luni-solar diurnal | T+s+90 | 0.0417807462 |
| N2 | larger lunar elliptic | 2T−s+p | 0.0789992488 |
| O1 | principal lunar diurnal | T−s−90 | 0.0387306544 |
| P1 | principal solar diurnal | T+s−2h−90 | 0.0415525871 |
| Q1 | larger lunar elliptic diurnal | T−2s+p−90 | 0.0372185026 |
| K2 | luni-solar semidiurnal | 2T+2s | 0.0835614924 |
| S2 | principal solar | 2T+2s−2h | 0.0833333333 |

Actual frequencies are the polynomial derivatives. The tests compare both ends of the model interval against the UTide nominal frequencies within 1e−8 cycles/hour to allow for secular changes. The interval is 2020-01-01 through 2030-12-31 UTC inclusive. This is a computational validation window bounded by the first and last reference days. It spans both sides of the lunar node's wrap near 2025, crosses leap days, and limits extrapolation of static constants. The observations' span does not establish this horizon. Extending it requires new comparisons and reassessment of the source.

For each wave of amplitude A and lag g, Swift evaluates A cos(V−g) plus its satellite lines A r cos(V−g+δ). Each δ combines lunar perigee, negative ascending-node longitude, solar perihelion and the tabulated offset. The ratio r includes the latitude factor in Harmonics.swift. This expansion incorporates both nodal amplitude and phase continuously. Equivalently, f and u are the magnitude and argument of 1 + Σ r exp(iδ), giving A f cos(V+u−g). There is no frozen annual correction.

The solver differentiates all 63 terms, including the satellites. It bisects fixed UTC hours, discarding a subinterval only when the midpoint slope exceeds the maximum possible change to either edge. A bound of 170 times the sum of absolute amplitudes in metres per day squared covers angular rates below 13 radians/day and their small drift. Sign changes in brackets at most 0.02 seconds wide yield events. Half-open queries share the same hour grid. The solver limits one request to four days and 20,000 search nodes, returning no turns on cancellation or exhaustion. It preserves a turn's height but withholds timing if the supported curve does not fall or rise by at least half a display increment on both sides within one hour. This is a flatness screen, with no claim of a measured confidence interval.

## Reproduction and numerical comparison

From the repository root with Python 3.12, use the original pinned ZIP. The generator requires UTide 0.4.0, NumPy 2.5.5 and SciPy 1.18.1. It writes both the comparison data and the satellite constants. Keep the generated satellite table and reference vectors under review when updating versions.

```sh
OPENBLAS_NUM_THREADS=1 python3 Scripts/tide_reference.py /path/to/TICON_3.zip
make test FILTER=Harmonics
```

The [independent Python computation](https://github.com/wesleybowman/UTide/blob/master/utide/harmonics.py) uses UTide's exact astronomical and nodal complex basis, multiplied by A exp(−ig) with zero offset. It shares astronomy conventions and satellite data with Swift. It uses separate implementations of the argument, correction, height and turn calculations. A one-minute raster with a sample beyond both day edges and quadratic vertex refinement supplies the comparison events. Each UTC day also contributes eight three-hourly comparisons starting at midnight. Dates in the JSON are Unix seconds. A turn triple contains type (+1 high or −1 low), seconds from UTC midnight and metres.

Validation on 2026-12-18 used 2020-01-01, 2022-03-20, 2025-06-21, 2026-12-18, 2028-02-29 and 2030-12-31, with mean ascending-node longitudes about 98°, 55°, 352°, 324°, 300° and 246°. Each row below reports the source observation count identifying the series, then the signed minima and maxima of Swift minus Python, rounded for this report. The height columns include both sampled readings and turn heights.

| Station | Observations | Heights | Δheight (m) | Turns | Δtime (s) |
|---|---:|---:|---:|---:|---:|
| Genova | 970177 | 72 | −4.99e−10 to +6.79e−10 | 24 | −0.0161 to +0.0191 |
| Napoli | 969718 | 71 | −3.23e−10 to +4.96e−10 | 23 | −0.0198 to +0.0160 |
| LaSpezia | 319318 | 72 | −3.71e−10 to +1.99e−10 | 24 | −0.0392 to +0.0244 |
| Algeciras (ALG) | 99527 | 71 | −5.86e−10 to +3.13e−10 | 23 | −0.0080 to +0.0105 |
| Algeciras (ALGE) | 1357464 | 71 | −5.93e−10 to +6.76e−10 | 23 | −0.0085 to +0.0086 |

All 117 turns matched in order and type, with zero missing or extra. Maximum absolute differences were below 7e−10 metres and 0.040 seconds. Gates require errors below 0.0001 m and 1 second, respectively one hundredth of a centimetre display step and one sixtieth of a minute display step. These allow for floating-point differences and the independent raster's finite step, while rejecting the tested phase, scale and epoch mistakes. Separate tests cover a level curve, scaled weak tides and two synthetic pairs of turns straddling midnight between quarter-hour samples.

Agreement tests the eight-wave calculation alone. The centimetre and minute are model display increments. There is no measured accuracy claim or observation comparison because a licensed, independent observation series with a compatible zero has not been established.

## UTide satellite data notice

The MIT License (MIT)

Copyright (c) 2014 Wesley Bowman

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
