"""Rebuild with pyproj 3.8 and pyshp 3.2. Independent verify uses stdlib only."""
import datetime
import gzip
import hashlib
import io
import json
import math
from pathlib import Path
import struct
import sys
import urllib.request
import zipfile


RESOURCE = Path("Sources/Coast/Resources/Surveys.json.gz")
CONTOURS = "15816282/files/Depth_MSL_contour3D."
POINTS = "20379067/files/muro_2023_2024_bathy.zip"
FILES = {
    CONTOURS + "shp": (2232388, "be8b0b65dd9b8f442f811268dfa96cbcad484778d65259ed6d76acfd5adc9e00"),
    CONTOURS + "dbf": (86558, "531f14b699065b14825d9edb756d865004fdbcece9fde133a9e46166b2c5f16d"),
    CONTOURS + "shx": (21060, "1898ce8e4b3c46624df1aac40ae56fd6c3d480add0997378c432faf8e80d3439"),
    POINTS: (76313136, "1087f114ea23ffcf25c90f8dbdfa867dd422c4e3e6cb919248a442563012ef9c"),
}


def source(item):
    length, digest = FILES[item]
    request = urllib.request.Request(f"https://zenodo.org/records/{item}?download=1", headers={"User-Agent": "Andiamo Survey Verification 1.0"})
    with urllib.request.urlopen(request, timeout=180) as r:
        data = r.read(length + 1)
    if len(data) != length or hashlib.sha256(data).hexdigest() != digest:
        raise ValueError("Unrecognized survey revision")
    print("CC BY 4.0", item, length, "bytes", digest)
    return io.BytesIO(data)


def extract(item):
    archive = zipfile.ZipFile(item)
    name = "muro_20240605_bathy"
    survey = zipfile.ZipFile(io.BytesIO(archive.read(name + ".zip")))
    return {ext: io.BytesIO(survey.read(name + "/" + name + "." + ext))
            for ext in ["shp", "dbf", "shx", "json"]}


def generate(rimini, muro):
    import pyproj
    import shapefile

    transform = pyproj.Transformer.from_crs(32633, 4326, always_xy=True)
    contours = []
    for i, row in enumerate(shapefile.Reader(**rimini).iterShapeRecords()):
        depth = row.record["ELEV"]
        if not depth.is_integer():
            continue
        assert len(row.shape.parts) == 1 and all(depth == z for z in row.shape.z)
        contours.append([i, depth, list(transform.itransform(row.shape.points))])
    points = {}
    survey = shapefile.Reader(**{k: v for k, v in muro.items() if k != "json"})
    assert len(survey) == 1 and survey.record(0)["ALT_QC"] == 1
    shape = survey.shape(0)
    for i, ((lon, lat), height) in enumerate(zip(shape.points, shape.z, strict=True)):
        if -12 <= height < 0:
            # Thin without averaging or inventing a value between measured points.
            points.setdefault((int(lon * 2000), int(lat * 2000)), [i, -height, [[lon, lat]]])
    data = json.dumps({"rimini": contours, "muro": list(points.values())}, separators=(",", ":"))
    RESOURCE.write_bytes(gzip.compress(data.encode(), mtime=0))


def forward(lon, lat):
    # Independent forward Transverse Mercator (Snyder, USGS PP 1395).
    a, e2 = 6378137, 0.0066943799901413165
    p = math.radians(lat)
    n = a / math.sqrt(1 - e2 * math.sin(p)**2)
    d = math.radians(lon - 15) * math.cos(p)
    t = math.tan(p)**2
    c = e2 / (1-e2) * math.cos(p)**2
    m = a * ((1-e2/4-3*e2**2/64-5*e2**3/256)*p
             - (3*e2/8+3*e2**2/32+45*e2**3/1024)*math.sin(2*p)
             + (15*e2**2/256+45*e2**3/1024)*math.sin(4*p)
             - 35*e2**3/3072*math.sin(6*p))
    x = 500000 + 0.9996*n*(d+(1-t+c)*d**3/6+(5-18*t+t*t+72*c-58*e2/(1-e2))*d**5/120)
    y = 0.9996*(m+n*math.tan(p)*(d*d/2+(5-t+9*c+4*c*c)*d**4/24
                                 +(61-58*t+t*t+600*c-330*e2/(1-e2))*d**6/720))
    return x, y


def verify(rimini, muro):
    data = json.loads(gzip.decompress(RESOURCE.read_bytes()))
    shp = rimini["shp"].getbuffer()
    offsets = rimini["shx"].getbuffer()
    for i, depth, points in data["rimini"]:
        start = struct.unpack_from(">i", offsets, 100 + 8*i)[0]*2 + 8
        parts, count = struct.unpack_from("<ii", shp, start+36)
        assert parts == 1 and count == len(points)
        for j, (lon, lat) in enumerate(points):
            xy = struct.unpack_from("<dd", shp, start+48+j*16)
            z = struct.unpack_from("<d", shp, start+48+count*16+16+j*8)[0]
            assert z == depth and math.dist(forward(lon, lat), xy) < 0.01
    xyz = muro["shp"].getbuffer()
    metadata = json.load(muro["json"])
    assert metadata["globalAttributes"]["geospatial_vertical_positive"] == "up"
    assert metadata["variables"]["ALT"]["standard_name"] == "altitude"
    count = struct.unpack_from("<i", xyz, 144)[0]
    for i, depth, (position,) in data["muro"]:
        assert list(struct.unpack_from("<dd", xyz, 148+i*16)) == position
        assert struct.unpack_from("<d", xyz, 148+count*16+16+i*8)[0] == -depth
    print(datetime.datetime.now(datetime.UTC).isoformat(), "Rimini · MSL", len(data["rimini"]),
          "whole-metre contours · Muro · geoid", len(data["muro"]), "isolated samples",
          "· other areas lack these surveys")


if __name__ == "__main__":
    if sys.argv[1:] not in (["--verify"], ["--build"]) or not __debug__:
        raise SystemExit("Use python3 Scripts/surveys.py --build or --verify")
    rimini = {ext: source(CONTOURS + ext) for ext in ["shp", "dbf", "shx"]}
    muro = extract(source(POINTS))
    if sys.argv[1] == "--build":
        generate(rimini, muro)
    verify(rimini, muro)
