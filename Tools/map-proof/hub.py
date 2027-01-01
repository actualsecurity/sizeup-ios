"""The map's reads from the hub's own code, on 127.0.0.1, over invented data: for Tools/map-proof.sh.

    <sizeup>/.venv/bin/python Tools/map-proof/hub.py <sizeup checkout> <folder of its own>

Its CAD, people, buildings and streets are the ones of sizeup's tests. It reads no config, fetches nothing and opens no
radio. `control.json` in the folder says what is switched on, and `change` moves the data on. Prints its address."""
from __future__ import annotations

import hashlib
import json
import sys
import threading
import time
from pathlib import Path
from types import SimpleNamespace

REPO, HOME = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
sys.path.insert(0, str(REPO))

from sizeup.api.v1.principal import Principal, Refusal          # noqa: E402
from sizeup.api.v1.switches import Switches                     # noqa: E402
from sizeup.cad.api import CadApi                               # noqa: E402
from sizeup.cad.automode import AutoDispatch                    # noqa: E402
from sizeup.gis import DEFAULT_LAYERS, Gis                      # noqa: E402
from sizeup.web.server import WebServer                         # noqa: E402
from tests import test_footprints as town                       # noqa: E402
from tests.test_api_v1_reads import LAT, LON, TOKENS, Clock, seed  # noqa: E402
from tests.test_api_v1_size_up import point, put                # noqa: E402
from tests.test_settings import post                           # noqa: E402

CONTROL = HOME / "control.json"
ALL = {"reads": True, "site_info": True, "map_objects": True, "map_outlines": True, "map_base": True}


def control() -> dict:
    try:
        return json.loads(CONTROL.read_text())
    except (OSError, ValueError):
        return {}


def resolver(headers):
    said = headers.get("Authorization") or ""
    if said == "Bearer dev-revoked":
        return Refusal("device_revoked", "signed out")
    if said == "Bearer dev-inactive":
        return Refusal("user_inactive", "gone")
    if said == "Bearer dev-local":
        who = "casey"
    elif said == "Bearer dev-gone":
        who = "jordan"                          # turned off in Settings: a 403
    else:
        who = None
    return Principal("dev-" + who, next(e for e in TOKENS.values() if e.startswith(who))) if who else None


def building(i, x, y, *more):
    """A footprint of its own id; with `more`, one building of several parts."""
    shapes = [town.rect(x, y, 10, 10)] + [town.rect(a, b, 8, 8) for a, b in more]
    geometry = shapes[0] if len(shapes) == 1 else {"type": "MultiPolygon", "coordinates": [s["coordinates"] for s in shapes]}
    return {"type": "Feature", "id": i, "properties": {"ACTUAL_HEIGHT": 30}, "geometry": geometry}


def outlines_data(g, changed: bool) -> None:
    buildings = [json.loads(json.dumps(f)) for f in town.BUILDINGS.values()]
    buildings.append(building(900001, 60, 60, (90, 60)))
    buildings.append(building(900002, 2000, 2000))                     # a tile of its own
    if changed:
        buildings = [f for f in buildings if f.get("id") != 900002] + [building(900003, -2000, -2000)]
    put(g, "buildings", buildings)


def roads(clock) -> SimpleNamespace:
    """A work-zone feed with each kind of shape and each word of closure."""
    now = clock()
    line = [[LON, LAT], [LON + 0.001, LAT]]
    ring = [[LON, LAT], [LON + 0.001, LAT], [LON + 0.001, LAT + 0.001], [LON, LAT]]
    shapes = {"line": {"type": "LineString", "coordinates": line},
              "lines": {"type": "MultiLineString", "coordinates": [line, [[LON, LAT + 0.002], [LON + 0.001, LAT + 0.002]]]},
              "area": {"type": "Polygon", "coordinates": [ring]},
              "areas": {"type": "MultiPolygon", "coordinates": [[ring], [ring]]},
              "point": {"type": "Point", "coordinates": [LON, LAT]},
              "nowhere": None}

    def item(name, closure, shape, **more):
        return {"id": f"wzdx:{name}", "source": "WZDx", "kind": "roadwork", "closure": closure,
                "road": f"Example {name.title()} St", "start": now - 60, "end": now + 3600, "geometry": shapes[shape], **more}
    items = [item("line", "full", "line", cross_from="Sample Rd", cross_to="Model St"), item("lines", "lanes", "lines"),
             item("area", "ramp", "area"), item("areas", "detour", "areas"), item("point", "full", "point"),
             item("nowhere", "full", "nowhere"), item("slow", "lanes", "nowhere"), item("edge", "shoulder", "line"),
             item("open", "full", "line", end=None), item("over", "full", "line", end=now - 1)]
    feed = SimpleNamespace(name="wzdx", short="WZDx", kind="wzdx", on=True, status={"at": now}, notices=[])
    return SimpleNamespace(items=lambda: list(items), feeds=[feed], ask=lambda: None)


def base_map() -> SimpleNamespace:
    """A file in the place of the base map: the download is what is proven, not the drawing."""
    path = HOME / "base.pmtiles"
    path.write_bytes(bytes(i % 251 for i in range(1_500_000)))
    sha = hashlib.sha256(path.read_bytes()).hexdigest()
    info = {"version": sha[:16], "sha256": sha, "bytes": path.stat().st_size, "date": "2030-01-05", "min_zoom": 0, "max_zoom": 14}
    return SimpleNamespace(path=path, info=lambda: info)


def main() -> None:
    HOME.mkdir(parents=True, exist_ok=True)
    clock = Clock(time.time())
    AutoDispatch.hand_dispatch = lambda self: None          # (as sizeup's tests do: the call is sent by hand)
    cad, ids = seed(HOME, calls=2, clock=clock)
    g = Gis(layers=tuple(l for l in DEFAULT_LAYERS if l.key in ("buildings", "parcels", "driveways", "parking", "walls",
                                                               "hydrants")), load=False)
    g.cache_loaded = True
    g.overlays["hydrants"] = cad.hydrants
    put(g, "parcels", [json.loads(json.dumps(f)) for f in town.PARCELS_])
    outlines_data(g, False)
    put(g, "driveways", [building(40, 12, 40)])
    put(g, "parking", [building(41, 120, 40)])
    wall = [[town.ll(x, 50)[1], town.ll(x, 50)[0]] for x in (0, 30)]
    put(g, "walls", [{"type": "Feature", "id": 42, "properties": {}, "geometry": {"type": "LineString", "coordinates": wall}}])
    put(g, "hydrants", [point(*town.ll(20 * i, 30), id=i, HYD_NUMBER=f"{9000 + i}") for i in range(1, 6)])
    clock.t = time.time()                   # (seeding moved it on: "ended" is by the real clock)
    cad.gis = g
    cad.base_map = base_map()
    jordan = cad.store.one("SELECT id FROM operators WHERE email LIKE 'jordan%'")["id"]
    post(cad, "users", action="edit", id=jordan, active=False)
    cad.footprints.gaz = town.Gaz()
    # a call in one of the town's buildings, so that the hub can say which outline is its
    at = town.ll(0, 20)
    cad.create({"type": "STRU", "address": "42 Example St", "lat": at[0], "lon": at[1], "operator": "Casey <casey@example.org>"})
    for i, status in ((2, "oos"), (3, "dry"), (4, "restricted")):
        cad.hydrants.edit(f"c{i}", {"status": status, "operator": "Casey"})
    cad.firehouses = [{"id": "f1", "name": "Example Firehouse", "short": "EX", "address": "100 Example Ave",
                       "ll": [town.LON0, town.LAT0]}]
    cad.around.roadwork, cad.around.roads = roads(clock), None
    cad.notices.in_force = lambda: [
        {"incident_id": ids[i], "what": "Road closure", "title": f"Road closure, Sample Rd {i}", "until_at": clock() + 3600,
         "open_ended": False, "from_at": clock(), "code": "ROAD", "address": "Sample Rd", "lat": LAT if i == 0 else None,
         "lon": LON if i == 0 else None, "spot": i == 0} for i in range(2)]
    now = clock()
    with cad.store.tx() as db:
        from sizeup.cad.preplan import cell_of
        db.execute("INSERT INTO preplan_points (kind, lat, lon, cell, created_at, updated_at) VALUES "
                   "('gate_access', ?, ?, ?, ?, ?)", (town.LAT0, town.LON0, cell_of(town.LAT0, town.LON0), now, now))
    cad.preplan.gen += 1

    switches = Switches(lambda: True, lambda: control().get("features", ALL))
    server = WebServer("127.0.0.1", 0, {}, lambda: {}, lambda _: None, cad=CadApi(cad), mobile=switches,
                       mobile_resolver=resolver)

    def follow() -> None:
        changed = 0
        while True:
            clock.t = time.time()
            if control().get("change", 0) != changed:
                changed = control().get("change", 0)
                outlines_data(g, True)
                cad.hydrants.edit("c1", {"status": "oos", "operator": "Casey"})
            time.sleep(0.2)
    threading.Thread(target=follow, daemon=True).start()
    threading.Thread(target=server.httpd.serve_forever, daemon=True).start()
    print(f"http://127.0.0.1:{server.httpd.server_address[1]}", flush=True)
    while True:
        time.sleep(3600)


if __name__ == "__main__":
    main()
