# Navigation service register

Reviewed 18 December 2026. Only the English CECMED coastal series AVURNAV TOULON (production agency FR03) is enabled. The [PING data services](https://portail.ping-info-nautique.fr/static/data-services) page and [REST v2 documentation §1.2](https://services.ping-info-nautique.fr/api/static-file/documentation-api-rest-an-version2) specify a pull of in-force messages. The [series directory](https://portail.ping-info-nautique.fr/static/an-api-rest-v2) explicitly offers official English for this series.

## Rights and operations

The [29 April 2026 terms](https://services.ping-info-nautique.fr/api/static-pages/cgu) §§3, 5.1, 8.3 and 9.1 identify the French authorities, continuously updated series and API integration. Service content uses [Etalab Open Licence 2.0](https://www.etalab.gouv.fr/wp-content/uploads/2017/04/ETALAB-Licence-Ouverte-v2.0.pdf). Automatic requests, display, derived marks, reproduction and private offline retention are allowed with source and date. No retention deadline was found. Display **[PING](https://portail.ping-info-nautique.fr/)** with publication date where possible. Keep original wording, instructions, category, details and locality. Redistribution with attribution is licensed but the client has no export operation. No Shom background maps, cookies or HTTP representations are saved. Do not infer an endorsement or rely on PING to replace required maritime safety broadcasts. Availability and interpretation carry no warranty.

Review those mutable terms and the documented series before release. In NavigationFeed independently turn off automatedAccess to stop checks, display to remove live and stored display, deriveGeometry to stop shape interpretation and invalidate stored shapes, or retain to force online-only use and reject older persistent copies. The shared reader calls permits to enforce those decisions. Disabling one service leaves weather independent.

## Wire profile and limits

One free unauthenticated [GET](https://services.ping-info-nautique.fr/nw/v2/Get_NW_Messages?nameOfSeries=AVURNAV%20TOULON&lang=en) per applicable check. Only public series and language travel. No detail calls, published numerical allowance or uptime commitment found in the reviewed service documentation. Honor Retry-After. The client caps the decoded response at 1 MiB, 256 datasets, XML depth 23, 23,999 elements and 256 positions per path. No redirects, DTDs or external entities. HTTP caches disabled per no-store. Date and Age gate transport currency. Issue time belongs to each notice. No independent bulletin issue time, pagination proof, coverage boundary or future publication guarantee is present. A successful check remains partial and cannot show an all-clear. An omission cannot cancel a saved notice.

Accept application/xml, S-124 2.0.0, S100 GML 5.0 and GML 3.2 with the exact published namespace bindings, English base update 0, matching header, year, number and dataset identifiers. Exclude the earlier v1 cs0/0.1 profile observed with EPSG:3857, local and AVINAV series, test, administration and in-force lists, structured replacements outside this profile and unsupported hazard codes. Only the code and wording pairs in NavigationFeed are enabled. No inferred translation. A restricted activity or dangerous exercise alone does not close navigation. Explicit affirmative navigation prohibitions only. Free prose about replacement prompts review and has no automatic retraction authority.

Use publication UTC unless a fixed start is present. Limit this profile to issues younger than 31 days at ingestion with explicit future cancellation, clipping activity at the earlier fixed end when present. Preserve both dates when they differ. This conservative ingestion limit is an app choice. Existing notices remain dated until their own end. Checks become stale after 20 minutes.

The 0–12° E, 37–44.5° N rectangle is a broad request filter for the French Mediterranean and approaches. It makes no assertion about national limits. Only EPSG:4326 latitude then longitude in degrees is enabled. Retain unsimplified points, linear paths and simple exterior rings whose ordered vertices also match official degrees and decimal minutes within 0.0001° per axis. Text commonly resolves to 0.01 minute. This is no guarantee of survey accuracy. Retain wording for review without placing unsupported curves, holes, units, malformed paths or conflicting positions. No inferred buffer.

## Live evidence

On 18 December at 12:31 UTC the English v2 pull returned 200 application/xml, 33,590 bytes for the entire series. A separate live parse through NavigationFeed accepted eight incidents, six located. Port-la-Nouvelle 931/2026 had a GML point at 43.01235° N, 3.0698167° E matching the independent printed decimal-minute position. Its UTC interval ran from 8 December 07:20:07 to 8 January 2027 10:00. The Ligure and Provence polygon 983/2026 was scheduled for 21 December 06:00–10:59 UTC. The 838/2026 English position disagreed with the encoded longitude by over four degrees. It stays unplaced along with the unsupported circles in 837/2026. The in-force bulletin was excluded. The opt-in live target traces the local download and manual check separately from the synthetic parser and lifecycle fixtures.

## Foreground recheck · 18 December 2026

At 14:44 UTC `make live-warnings` exercised an explicit local download and
a refresh over the public sample from 4.6–6° E and 43–43.4° N. Each
navigation check requested the complete enabled English coastal series
once, HTTP 200 application/xml, 32,554 bytes. The no-store policy precludes
caching the HTTP representation or sending a conditional validator for
this series. Independently licensed incident records retain their original
dates and credit under the Etalab terms above. Four notices were relevant
to the sample, two unplaced including a closure. Neither a geographic block
nor a claim of clear water can be inferred from an unplaced notice. The
series supplies no bulletin-level issue or horizon. Both checks remained
partial. The control east of 12° E sent zero requests.

The client shares simultaneous public bulletin requests and stores service
cooldowns across launches. A 401 or 403 delays further access for at least a
day unless a longer server limit applies. A transient failure backs off from
30 seconds with jitter to an hour. The next due or explicit check observes
that limit. There is no background retry. Existing effects survive failed
checks and omissions subject to the retention and expiry rules above.
