#!/usr/bin/env python3
"""Build mac-app/Resources/cities.tsv from GeoNames cities15000 (CC BY 4.0).

Downloads (once, at dev time) the three dump files, joins them, and writes a
compact TSV the Clock search index parses lazily:

    name <TAB> admin1 <TAB> country <TAB> tzid <TAB> lat <TAB> lon <TAB> population

Run:  python3 scripts/build-cities.py
"""
import io
import os
import sys
import urllib.request
import zipfile

BASE = "https://download.geonames.org/export/dump"
OUT = os.path.join(os.path.dirname(__file__), "..", "Resources", "cities.tsv")


def fetch(url):
    req = urllib.request.Request(url, headers={"User-Agent": "link-clock-cities/1.0"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read()


def main():
    print("Downloading cities15000.zip ...")
    zdata = fetch(f"{BASE}/cities15000.zip")
    zf = zipfile.ZipFile(io.BytesIO(zdata))
    cities_raw = zf.read(zf.namelist()[0]).decode("utf-8", "replace")

    print("Downloading admin1CodesASCII.txt ...")
    admin1_raw = fetch(f"{BASE}/admin1CodesASCII.txt").decode("utf-8", "replace")
    print("Downloading countryInfo.txt ...")
    country_raw = fetch(f"{BASE}/countryInfo.txt").decode("utf-8", "replace")

    # admin1: "US.CA\tCalifornia\tCalifornia\t..." -> key "US.CA" -> name
    admin1 = {}
    for line in admin1_raw.splitlines():
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) >= 2:
            admin1[parts[0]] = parts[1]

    # countryInfo: ISO,ISO3,ISO-N, fips, Country, ... -> key ISO -> name
    country = {}
    for line in country_raw.splitlines():
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) >= 5:
            country[parts[0]] = parts[4]

    rows = []
    seen = set()
    for line in cities_raw.splitlines():
        c = line.split("\t")
        # geonameid,name,asciiname,alt,lat,lon,fc,fcode,cc,cc2,admin1,...,pop,...,tz,...
        if len(c) < 19:
            continue
        name = c[1].strip()
        if not name:
            continue
        lat, lon = c[4], c[5]
        cc = c[8]
        a1 = c[10] if len(c) > 10 else ""
        pop = c[14] if len(c) > 14 else "0"
        tz = c[17] if len(c) > 17 else ""
        try:
            pop_i = int(pop)
            float(lat); float(lon)
        except ValueError:
            continue
        if not tz or pop_i <= 0:
            continue
        # Dedupe by (name, tz): keep the most populous.
        key = (name.lower(), tz)
        if key in seen and pop_i <= 0:
            continue
        seen.add(key)
        rows.append((name, admin1.get(f"{cc}.{a1}", a1), country.get(cc, cc),
                     tz, lat, lon, pop_i))

    # Keep it compact: sort by population desc isn't needed for search (ranking
    # handles it), but drop the very smallest tail beyond ~40k cities.
    rows.sort(key=lambda r: -r[6])
    rows = rows[:29000]

    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="utf-8") as f:
        f.write("name\tadmin1\tcountry\ttzid\tlat\tlon\tpopulation\n")
        for r in rows:
            f.write("\t".join(str(x) for x in r) + "\n")
    size = os.path.getsize(OUT)
    print(f"Wrote {len(rows)} cities -> {OUT} ({size/1024/1024:.2f} MB)")


if __name__ == "__main__":
    main()
