# Offline port clocks · reviewed 18 December 2026

## Installed data and rights

The port index uses [Timezone Boundary Builder 2026f](https://github.com/evansiroky/timezone-boundary-builder/releases/tag/2026f), **[© OpenStreetMap contributors](https://www.openstreetmap.org/copyright)**. The [upstream license](https://github.com/evansiroky/timezone-boundary-builder/blob/2026f/DATA_LICENSE) and [bundled copy](../Sources/Coast/Resources/PortZones-LICENSE.txt) apply to the [modified database](../Sources/Coast/Resources/PortZones.json.gz) under [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/).

The license allows downloading, local retention, adaptation and redistribution with attribution and share-alike obligations. Keep the visible source credit and copyright address at point of use. For public use or distribution retain notices and offer the derivative database in machine-readable form under the same terms without added restrictions. The gzip JSON and generation script here supply the database and transformation. Keep this database separate from personal plans. The build uses one public archive, without credentials, fees or an uptime guarantee. The app makes no requests for boundaries or clocks. Removing the resource disables inference while manual system-zone lookup remains available.

## Reproduction

Use the full identifier set without ocean fills. Merging zones that currently observe the same offset would discard local identities. The script checks the upstream SHA-256 digest before conversion. Run from the repository root with Python 3.14 and uv.

```sh
curl -fLsS https://github.com/evansiroky/timezone-boundary-builder/releases/download/2026f/timezones.geojson.zip -o /tmp/zones-2026f.zip
uv run --no-project --with shapely==2.1.2 --with ijson==3.4.0.post0 python Scripts/port_zones.py /tmp/zones-2026f.zip
make test FILTER=PortZoneTests
```

The extract has 101 polygons for 47 identifiers. Coordinates are WGS84 longitude and latitude. The first ring is the exterior and subsequent rings are holes. The generator clips the data one degree beyond the chart's 7° W–37° E, 29–47° N extent, simplifies each shape with topology preservation at 0.001° tolerance and rounds to six decimal places.

## Interpretation

The index supplies a suggested IANA identifier only. Foundation applies the device's installed time-zone rules at the requested instant. Identifiers and civil rules may change between OS versions. Boundaries approximate current practice, may be disputed or incomplete and are unsuitable for navigation, legal boundaries or reconstructing historical borders.

The lookup checks polygon interiors and a roughly 500 m band around edges. This band allows for simplification and close border crossings and makes no claim about source accuracy. Overlap or proximity to more than one zone requires a choice. A lone outer edge in the band, unsupported identifier, missing resource, open sea outside covered polygons or point outside the chart gives no automatic answer. The system zone list remains searchable by identifier. A saved plan retains its chosen clock even if a later extract suggests another zone.
