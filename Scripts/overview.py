"""Clip the Natural Earth 5.1.2 build inputs to a buffered basin."""
import hashlib
import json
from pathlib import Path
from urllib.request import urlopen


def records(name, digest):
    source = Path(f".tools/ne_10m_{name}.json")
    if not source.exists():
        url = f"https://raw.githubusercontent.com/nvkelso/natural-earth-vector/v5.1.2/geojson/{source.stem}.geojson"
        source.write_bytes(urlopen(url, timeout=90).read())
    assert hashlib.sha256(source.read_bytes()).hexdigest() == digest
    return json.loads(source.read_bytes())["features"]


def clip(points):
    for axis, edge, sign in [(0, -13, 1), (0, 43, -1), (1, 23, 1), (1, 53, -1)]:
        result = []
        for a, b in zip(points[-1:] + points[:-1], points):
            if ((a[axis]-edge)*sign < 0) != ((b[axis]-edge)*sign < 0):
                fraction = (edge-a[axis])/(b[axis]-a[axis])
                result.append([x+(y-x)*fraction for x, y in zip(a,b)])
            if (b[axis]-edge)*sign >= 0:
                result.append(b)
        points = result
    if points and points[0] != points[-1]:
        points.append(points[0])
    return points


features = []


def add(kind, key, paths, name=None):
    features.append(dict(id=f"ne/{kind}/{key}", name=name, kind=kind, tags={},
                         paths=[[dict(lon=round(x,5), lat=round(y,5)) for x,y in line] for line in paths]))


for row in records("land", "1ac90796408bc6ad6911d69448485d3c4dbf2190370080368a09976e1c9f7416"):
    shape = row["geometry"]
    polygons = shape["coordinates"]
    for poly in polygons if shape["type"] == "MultiPolygon" else [polygons]:
        rings = [ring for line in poly if len(ring := clip(line)) >= 4]
        if rings:
            add("land", len(features), rings)
for row in records("ports", "c5a5028f5187a5e1b9fe7f0fab99804a8be7482099a2365d404fb7e9dd6b5457"):
    x,y = row["geometry"]["coordinates"]
    if -7 <= x <= 37 and 29 <= y <= 47:
        info = row["properties"]
        add("port", info["ne_id"], [[[x,y]]], info["name"])
for name, x, y in [("Genova",8.93,44.41),("Αθήνα",23.73,37.98),("تونس",10.18,36.81),
                   ("İzmir",27.14,38.42),("الإسكندرية",29.92,31.2),("Cádiz",-6.29,36.53)]:
    add("place",name,[[[x,y]]],name)
Path("Sources/Coast/Resources/Basin.json").write_text(json.dumps(features, ensure_ascii=False, separators=(",",":"))+"\n")
