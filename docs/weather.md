# Regional severe weather register

Verified 18 December 2026. The app checks the nine Mediterranean departments of mainland France and Corsica and their coastal fringes. The offshore check remains incomplete throughout. A coastal flooding or wave warning applies to the named coast. It gives no sea area or vessel position.

## Selected public series

[Météo-France, Vigilance Métropole](https://www.data.gouv.fr/datasets/vigilance-meteorologique-archivee) publishes the public Vigilance V6 products in an open archive. The [catalogue record](https://www.data.gouv.fr/api/1/datasets/69cb8c3efb376113fa42881a/) identifies the archive, its machine-readable tree and the [JSON technical specification](https://static.data.gouv.fr/resources/vigilance-meteorologique-archivee/20260402-152640/donnees-expertisees-descriptif-technique-vigilance-metropole-20230911.pdf). The app uses the current public issue in that archive only while sufficiently recent. It never reports a complete live watch.

| Product | Verified contract and enabled uses |
|---|---|
| [Hexagone tree](https://files.data.gouv.fr/meteofrance/data/vigilance/vigilance-hexagone-tree.json) | Unversioned UTC year/month/day/transmission directory JSON. Automated discovery only. No display, saved copy, or redistribution. Choose latest transmission from today or yesterday. Never follow arbitrary URLs in data or roll back after a missing detail. |
| CDP_CARTE_EXTERNE, V6, CDP 1.0.0 | Authoritative national public forecast with departmental hazard timelines, risk levels and optional comments. Retrieve, extract, display and save the applicable intervals. A green period contributes no alert. Flood chronology (code 4) is absent by design, so is not enabled. |
| CDP_TEXTES_VIGILANCE, V6, CDP 1.0.0 | French follow-up bulletins. Retrieve, associate by matching product time, issue, snapshot UUID and department, display and save original wording for the period, including applicable southern zone and national sections. Required for orange/red, optional for yellow. Never combine editions. A failed supplement leaves a gap and permits independently verified yellow timelines with a warning about missing text. |

### Permissions and controls

The [Licence Ouverte 2.0](https://www.data.gouv.fr/pages/legal/licences/etalab-2-0) permits free copying, extraction, transformation, application use, redistribution and unlimited retention. The publisher supplies the machine-readable tree for retrieving archive objects. Direct HTTPS GETs use its public storage destination at meteofrance.s3.sbg.io.cloud.ovh.net/data/vigilance/. No API key or user data is needed. Include Météo-France and the original update date with each notice, including offline. Preserve the original French text. No mandatory logo or external link. No endorsement. The app has no export or onward redistribution path.

WeatherFeed has internal retrieval, display, derivation and retention controls. Derivation is needed for local filtering. Disabling it or display suppresses affected records on read. With retention off, permitted display is online only. No spatial drawing, marine inference, cancellation or translation operation is enabled for this format.

### Scope, time and reliability

Only the fixed public production product family, FRA scope, versions above, UTC timestamps, recognized domain and phenomenon identifiers, consistent levels and contiguous intervals are accepted. The production channel and product identify issuer and public status. There are no CAP status, language, sender or cancellation-reference fields. This is a French-only series. Departments use two-character IDs. A suffix of 10 denotes the corresponding coastline and is required for wave submersion. Coarse search rectangles deliberately include neighbors and offshore locations for regional review. They are neither display geometry nor authoritative boundaries. No CRS or axis conversion is involved.

Each distinct coded interval uses department or coast, phenomenon, level and exact start and end. An identical interval in a later edition refreshes the wording. A changed interval can coexist until expiry because the series supplies no incident crosswalk or cancellation authority. Its explicit risk periods are shown separately even across midnight. Timing uses update_time for issue and the detailed timeline for effective times. Filename time only selects an edition. Reject transmission and generation times more than about two minutes apart. Reject an index that predates the most recent nominal 06:00 or 16:00 Paris edition after a 20-minute publication allowance. The independent 20-minute local check deadline still applies. Published periods cover the rest of today and sometimes tomorrow. Earlier expiry wins.

A single check uses two or three GETs and a 3,000,000 byte aggregate cap with no known published request allowance, no service guarantee and no provider charge. Observe HTTP limits and retry instructions. At most 96 intervals, 64 KiB of text per scope, 200 areas per period and two periods are processed for display. A skipped area, unsupported hazard, cap, missing product, service failure or archive lag never supports an all-clear.

### Public evidence

On 18 December 2026 direct HTTPS GETs returned 200 application/json for the tree (1,030,061 bytes), 090005 transmission chronology (216,808 bytes) and wording (25,826 bytes). All had current HTTP Date and no Age. Issue was 09:00:07 UTC. The two validity periods covered 18 December 09:00 UTC through 19 December 23:00 UTC. Checking the entire service window retrieved the same national objects as a check near Toulon. The Var coast (8310) showed yellow wave submersion on 19 December 17:00–23:00 UTC. Corse-du-Sud (2A) showed yellow rain on 18 December from 17:00 UTC. These are regional findings. Orange and red handling uses the same documented level table. The orange scenario in WeatherFeedTests is synthetic.

## Disabled candidate

[MeteoAlarm Italy Atom](https://feeds.meteoalarm.org/feeds/meteoalarm-legacy-atom-italy) and linked CAP 1.2 XML returned HTTP 200 on 18 December 2026, including an Actual/Public Italian Air Force update for Sardegna (EMMA_ID IT019). The listing used application/atom+xml and linked messages used text/xml. The [redistribution guide](https://meteoalarm.org/en/live/page/redistribution-hub#list) describes machine access and explains that cancellations disappear from the listing. These regional messages cannot prove offshore coverage or cancellation. No credential was needed or charge observed. No quantitative quota was established.

[Terms §5](https://meteoalarm.org/en/live/page/terms-and-conditions#list) condition CC BY 4.0-equivalent reuse on attribution, issue time, linked source, the exact time-delay disclaimer and original information alongside modifications. A single-country redistribution needs the national participant name, multiple countries require EUMETNET – MeteoAlarm. Operational redistribution requires an average publication delay under five minutes with a ten-minute ceiling. Manual checks and offline reading cannot guarantee that timing. No production retrieval, display, derivation, saving or redistribution is enabled. The authenticated EDR API is also disabled.

## Foreground revalidation · 18 December 2026

The 14:44 UTC `make live-warnings` run near the French Mediterranean
returned the public directory, national chronology and official text as
three HTTP 200 JSON responses, respectively 1,030,061, 216,808 and
25,826 bytes. A manual refresh made three more free requests. The
discovery-only tree returned 200 with the same byte count and no saved
representation. Conditional requests for the chronology and text both
returned HTTP 304 with zero payload bytes. Only matching URLs with a
usable in-memory representation and a validator qualify. The client
prefers ETag and otherwise sends Last-Modified. No-store excludes a
representation from this cache. The open licence above permits local use
of the selected product facts, including required original wording,
independent of HTTP cache lifetime.

The second check preserved the 09:00 UTC issue, retrieval age and validity
through 19 December at 23:00 UTC. Both checks found two relevant regional
intervals and incomplete marine coverage. Neither the national request
nor its validator identifies a voyage, chosen departure or exact sampling
point. This probe used the public example rectangle in the navigation
register. No live polling simulation was run.
