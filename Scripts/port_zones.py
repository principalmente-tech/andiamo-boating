"""Build the ODbL 1.0 port zone extract from Timezone Boundary Builder 2026f."""
import gzip
import hashlib
import json
from pathlib import Path
import sys
import zipfile

import ijson
from shapely.geometry import box, shape


SHA256 = "2d160501c844d382233f30b0cd0db2533fe17f93a118a3d38959fe73e3ac20c3"
RESOURCE = Path("Sources/Coast/Resources/PortZones.json.gz")
# Leave a degree beyond the supported extent to keep clip edges out of lookups.
WINDOW = box(-8, 28, 38, 48)


def extract(source):
    for feature in ijson.items(source, "features.item", use_float=True):
        zone = feature["properties"]["tzid"]
        geometry = shape(feature["geometry"])
        if not geometry.intersects(WINDOW):
            continue
        clipped = geometry.intersection(WINDOW).simplify(0.001, preserve_topology=True)
        for polygon in getattr(clipped, "geoms", [clipped]):
            if polygon.geom_type != "Polygon":
                raise ValueError(f"Unexpected geometry in {zone}")
            paths = [
                [{"lon": round(x, 6), "lat": round(y, 6)} for x, y in ring.coords]
                for ring in [polygon.exterior, *polygon.interiors]
            ]
            yield {"id": zone, "kind": "zone", "paths": paths, "tags": {}}


def generate(path):
    with path.open("rb") as archive:
        if hashlib.file_digest(archive, "sha256").hexdigest() != SHA256:
            raise ValueError("Expected 2026f timezones.geojson.zip")
    with zipfile.ZipFile(path) as archive, archive.open("combined.json") as source:
        zones = list(extract(source))
    data = json.dumps(zones, separators=(",", ":")).encode()
    RESOURCE.write_bytes(gzip.compress(data, compresslevel=9, mtime=0))
    print(len(zones), "polygons,", len(data), "uncompressed bytes")
    print(sorted({row["id"] for row in zones}))


if __name__ == "__main__":
    generate(Path(sys.argv[1]))
