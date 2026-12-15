# Builds Resources/Map (places.json, shapes.bin) from Natural Earth data (public domain, naturalearthdata.com).
# Download these GeoJSON files from github.com/nvkelso/natural-earth-vector (geojson/) into one folder:
#   ne_50m_admin_0_countries, ne_10m_populated_places_simple, ne_10m_geography_regions_points,
#   ne_10m_admin_1_states_provinces_lakes, ne_50m_geography_regions_polys, ne_50m_geography_marine_polys
# then:  python3 scripts/build_map.py path/to/folder/ Resources/Map      (needs shapely)
import json, struct, sys
from shapely.geometry import shape, MultiPolygon, Polygon
S = sys.argv[1]; OUT = sys.argv[2]

def polys(geom):
    g = shape(geom)
    return list(g.geoms) if isinstance(g, MultiPolygon) else [g]

def bbox_wrapped(ps):
    xs = [x for p in ps for x, y in p.exterior.coords]; ys = [y for p in ps for x, y in p.exterior.coords]
    a = [min(xs), min(ys), max(xs), max(ys)]
    sx = [x + 360 if x < 0 else x for x in xs]
    b = [min(sx), min(ys), max(sx), max(ys)]
    return b if (b[2] - b[0]) < (a[2] - a[0]) - 1e-6 else a

shapes = []           # list of list of rings (list of (x,y))
def add_shape(ps, tol, min_area):
    rings = []
    big = max(p.area for p in ps)
    for p in ps:
        if p.area < min_area and p.area < big: continue          # drop specks, never the main part
        q = p.simplify(tol, preserve_topology=True)
        if q.is_empty: q = p
        for part in (q.geoms if hasattr(q, "geoms") else [q]):
            pts = [(round(x * 100), round(y * 100)) for x, y in part.exterior.coords]
            dedup = [pts[0]] + [b for a, b in zip(pts, pts[1:]) if a != b]
            if len(dedup) >= 4: rings.append(dedup)
    shapes.append(rings)
    return len(shapes) - 1

def alts(p, keys):
    out = set()
    for k in keys:
        v = p.get(k)
        if isinstance(v, str) and v.strip():
            for part in v.split("|"): out.add(part.strip())
    return out

idx = {"countries": [], "states": [], "cities": [], "regions": []}
cf = json.load(open(S + "ne_50m_admin_0_countries.geojson"))["features"]
iso3_name = {}
for f in cf:
    p = f["properties"]; ps = polys(f["geometry"])
    names = alts(p, [k for k in p if k.startswith("NAME") and k not in ("NAME_LEN",)] + ["ADMIN", "FORMAL_EN", "SOVEREIGNT", "ABBREV"])
    names.discard(p["NAME"])
    iso = p["ISO_A2"] if p["ISO_A2"] != "-99" else p.get("ISO_A2_EH", "")
    iso3 = p["ADM0_A3"]
    iso3_name[iso3] = p["NAME"]
    for code in (iso, p["ISO_A3"]):
        if code and code != "-99": names.add(code)
    idx["countries"].append({"n": p["NAME"], "a": sorted(names), "iso": iso, "c": p["CONTINENT"], "s": p["SUBREGION"],
        "p": int(p["POP_EST"] or 0), "x": round(p["LABEL_X"], 3), "y": round(p["LABEL_Y"], 3),
        "b": [round(v, 2) for v in bbox_wrapped(ps)], "sh": add_shape(ps, 0.02, 0.002), "a3": iso3})

caps = {}
for f in json.load(open(S + "ne_10m_populated_places_simple.geojson"))["features"]:
    p = f["properties"]
    cap = 2 if p["adm0cap"] else (1 if p["featurecla"] and "Admin-1 capital" in p["featurecla"] else 0)
    a = alts(p, ["namealt", "nameascii", "namepar", "meganame", "ls_name"]); a.discard(p["name"])
    country = iso3_name.get(p["adm0_a3"], p["adm0name"])
    idx["cities"].append({"n": p["name"], "a": sorted(a), "cc": country, "r": p["adm1name"] or "", "x": round(p["longitude"], 3),
                          "y": round(p["latitude"], 3), "p": int(p["pop_max"] or 0), "cap": cap})
    if p["adm0cap"] and country not in caps or (p["adm0cap"] and p["pop_max"] > caps[country][1]):
        caps[country] = (p["name"], p["pop_max"])
for c in idx["countries"]:
    if c["n"] in caps: c["cap"] = caps[c["n"]][0]

for f in json.load(open(S + "ne_10m_geography_regions_points.geojson"))["features"]:
    p = f["properties"]
    a = alts(p, [k for k in p if k.startswith("name_")] + ["name_alt", "label"]); a.discard(p["name"])
    idx["regions"].append({"n": p["name"], "a": sorted(a), "k": p["featurecla"], "x": round(p["long_x"], 3), "y": round(p["lat_y"], 3),
                           "r": p.get("region") or ""})

for fname, low in (("ne_50m_geography_regions_polys", False), ("ne_50m_geography_marine_polys", True)):
    for f in json.load(open(S + fname + ".geojson"))["features"]:
        p = {k.lower(): v for k, v in f["properties"].items()}
        if not f["geometry"]: continue
        ps = polys(f["geometry"])
        name = (p.get("name_en") or p.get("name") or "").strip()
        if not name: continue
        if name.isupper(): name = name.title()
        a = alts(p, [k for k in p if k.startswith("name_")] + ["namealt", "name", "label"]); a.discard(name)
        rp = max(ps, key=lambda q: q.area).representative_point()
        idx["regions"].append({"n": name, "a": sorted(a), "k": (p.get("featurecla") or "").lower(), "x": round(rp.x, 3), "y": round(rp.y, 3),
            "r": p.get("region") or p.get("subregion") or "", "b": [round(v, 2) for v in bbox_wrapped(ps)], "sh": add_shape(ps, 0.05, 0.02)})

af = json.load(open(S + "ne_10m_admin_1_states_provinces_lakes.geojson"))["features"]
for f in af:
    p = f["properties"]
    if not f["geometry"]: continue
    ps = polys(f["geometry"])
    a = alts(p, ["name_en", "name_alt", "gn_name", "woe_name", "name_local", "postal"] ); a.discard(p.get("name") or "")
    a = {x for x in a if len(x) > 2}
    country = iso3_name.get(p.get("adm0_a3"), p.get("admin") or "")
    idx["states"].append({"n": p.get("name") or p.get("name_en") or "", "a": sorted(a), "cc": country, "t": p.get("type_en") or "",
        "x": round(p.get("longitude") or ps[0].representative_point().x, 3), "y": round(p.get("latitude") or ps[0].representative_point().y, 3),
        "b": [round(v, 2) for v in bbox_wrapped(ps)], "sh": add_shape(ps, 0.03, 0.01)})

with open(OUT + "/places.json", "w") as fo: json.dump(idx, fo, ensure_ascii=False, separators=(",", ":"))
with open(OUT + "/shapes.bin", "wb") as fo:
    fo.write(b"NLMP"); fo.write(struct.pack("<I", len(shapes)))
    for rings in shapes:
        fo.write(struct.pack("<H", len(rings)))
        for r in rings:
            fo.write(struct.pack("<I", len(r)))
            fo.write(struct.pack("<%dh" % (2 * len(r)), *[v for pt in r for v in pt]))
print({k: len(v) for k, v in idx.items()}, "shapes", len(shapes), "points", sum(len(r) for s in shapes for r in s))
