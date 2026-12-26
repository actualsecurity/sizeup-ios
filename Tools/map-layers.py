#!/usr/bin/env python3
"""Builds the map layers that ship inside the app: highway exits and mileposts, and the railroad with its numbered tracks
and mileposts, for all of New York, New Jersey and Connecticut.

Source: OpenStreetMap through the Overpass API. (c) OpenStreetMap contributors, Open Database License 1.0; the file
this writes is a derived database and is under the same license.

    python3 -I Tools/map-layers.py            fetch and write
    python3 -I Tools/map-layers.py DIR        keep the fetched answers in DIR, and use them if they are there

The file (little-endian; read by SizeUpKit/Sources/SizeUpKit/MapLayers.swift):
    "SZML", u8 format (1), text credit, text date (of OpenStreetMap's data)
    u32 lines, each: u8 kind (0 highway, 1 railroad), text label (track number), u16 points,
                     i32 latitude, i32 longitude (1e-5 degrees), then i16 i16 steps from the point before
    u32 marks, each: u8 kind (0 exit, 1 highway milepost, 2 railroad milepost), i32 latitude, i32 longitude,
                     text label, text route
where text is u8 length and UTF-8.
"""

import json
import math
import re
import struct
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "SizeUpKit/Sources/SizeUpKit/Resources/maplayers.bin"
OVERPASS = "https://overpass-api.de/api/interpreter"
CREDIT = "(c) OpenStreetMap contributors, ODbL 1.0"
# (whole states: the file must not be cut around any one place)
AREA = 'area["ISO3166-2"~"^US-(NY|NJ|CT)$"]->.a;'
QUERIES = {
    "points": "(node[highway=motorway_junction](area.a);node[highway=milestone](area.a);node[railway=milestone](area.a););out body;",
    "highways": "way[highway=motorway](area.a);out tags geom;",
    "rail": "way[railway=rail][!service](area.a);out tags geom;",
}
THIN_M = 5.0
USAGE = {None, "main", "branch"}


def fetch(name, keep):
    cached = keep / f"{name}.json" if keep else None
    if cached and cached.is_file():
        return json.loads(cached.read_bytes())
    query = f"[out:json][timeout:300];{AREA}{QUERIES[name]}"
    request = urllib.request.Request(OVERPASS, urllib.parse.urlencode({"data": query}).encode(),
                                     {"User-Agent": "sizeup-tools"})
    with urllib.request.urlopen(request, timeout=600) as answer:
        body = answer.read()
    data = json.loads(body)
    # (a query that ran out of time or memory still answers 200, with part of the data and a remark)
    if data.get("remark") or not data.get("elements"):
        raise SystemExit(f"{name}: {data.get('remark') or 'nothing came back'}")
    if cached:
        cached.write_bytes(body)
    time.sleep(5)
    return data


def thin(points):
    """Douglas-Peucker: what strays less than THIN_M from the line is left out."""
    if len(points) < 3:
        return points
    scale = math.cos(math.radians(points[0][0]))
    xy = [(lon * 111_320 * scale, lat * 111_320) for lat, lon in points]
    kept, spans = {0, len(points) - 1}, [(0, len(points) - 1)]
    while spans:
        a, b = spans.pop()
        (ax, ay), (bx, by) = xy[a], xy[b]
        dx, dy = bx - ax, by - ay
        length, worst, at = dx * dx + dy * dy, THIN_M, None
        for i in range(a + 1, b):
            px, py = xy[i]
            t = max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / length)) if length else 0
            off = math.hypot(px - ax - t * dx, py - ay - t * dy)
            if off > worst:
                worst, at = off, i
        if at is not None:
            kept.add(at)
            spans += [(a, at), (at, b)]
    return [points[i] for i in sorted(kept)]


def unit(degrees):
    return round(degrees * 100_000)


def text(value):
    raw = value.encode()[:255]
    return struct.pack("<B", len(raw)) + raw


def line(kind, label, points):
    """One line, cut where a step is too long for two bytes or it has too many points."""
    units = [(unit(a), unit(b)) for a, b in points]
    runs, run = [], [units[0]]
    for at in units[1:]:
        steps = max(1, math.ceil(max(abs(at[0] - run[-1][0]), abs(at[1] - run[-1][1])) / 30_000))
        start = run[-1]
        for n in range(1, steps + 1):
            if len(run) == 60_000:
                runs.append(run)
                run = [run[-1]]
            run.append((start[0] + (at[0] - start[0]) * n // steps, start[1] + (at[1] - start[1]) * n // steps))
    runs.append(run)
    out = []
    for run in runs:
        data = struct.pack("<B", kind) + text(label) + struct.pack("<Hii", len(run), *run[0])
        data += b"".join(struct.pack("<hh", b[0] - a[0], b[1] - a[1]) for a, b in zip(run, run[1:]))
        out.append(data)
    return out


def route(ref):
    """'I 95;US 1' as 'I-95'."""
    first = (ref or "").split(";")[0].strip()
    return re.sub(r"^([A-Z]{1,3}) (\d)", r"\1-\2", first)


def miles(value):
    found = re.fullmatch(r"(\d{1,3}(?:\.\d{1,2})?)", value)
    return f"{float(found[1]):g}" if found else None


def main():
    keep = Path(sys.argv[1]) if len(sys.argv) > 1 else None
    points, highways, rail = (fetch(name, keep) for name in ("points", "highways", "rail"))
    date = min(d["osm3s"]["timestamp_osm_base"] for d in (points, highways, rail))[:10]

    lines, routes = [], {}
    for kind, data in ((0, highways), (1, rail)):
        for way in sorted(data["elements"], key=lambda w: w["id"]):
            tags = way.get("tags") or {}
            if kind == 1 and tags.get("usage") not in USAGE:
                continue
            shape = [(g["lat"], g["lon"]) for g in way.get("geometry") or []]
            if len(shape) < 2:
                continue
            if kind == 0:
                for at in shape:
                    routes.setdefault((unit(at[0]), unit(at[1])), route(tags.get("ref")))
            track = tags.get("railway:track_ref", "") if kind == 1 else ""
            lines += line(kind, track if re.fullmatch(r"[1-9]\d?", track) else "", thin(shape))

    marks = set()
    for node in points["elements"]:
        tags = node.get("tags") or {}
        at = (unit(node["lat"]), unit(node["lon"]))
        if tags.get("highway") == "motorway_junction":
            label = tags.get("ref", "").split(";")[0].strip()
            if label and len(label) <= 6:
                marks.add((0, *at, label, routes.get(at, "")))
        elif tags.get("highway") == "milestone":
            # (only those that say miles: a bare number may be kilometres)
            found = re.fullmatch(r"([\d.]+) ?(?:mi|[Mm]iles?)", tags.get("distance", ""))
            if found and miles(found[1]):
                marks.add((1, *at, miles(found[1]), ""))
        elif tags.get("railway") == "milestone":
            position = tags.get("railway:position", "")
            if position.startswith("mi:") and miles(position[3:]):
                marks.add((2, *at, miles(position[3:]), ""))

    out = bytearray(b"SZML\x01" + text(CREDIT) + text(date))
    out += struct.pack("<I", len(lines)) + b"".join(lines)
    out += struct.pack("<I", len(marks))
    for kind, lat, lon, label, road in sorted(marks):
        out += struct.pack("<Bii", kind, lat, lon) + text(label) + text(road)
    OUT.write_bytes(out)
    kinds = [sum(m[0] == k for m in marks) for k in range(3)]
    print(f"{OUT.name}: {len(out):,} bytes, {date}, {len(lines):,} lines, exits {kinds[0]:,}, "
          f"highway mileposts {kinds[1]:,}, railroad mileposts {kinds[2]:,}")


if __name__ == "__main__":
    main()
