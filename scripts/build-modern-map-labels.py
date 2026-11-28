#!/usr/bin/env python3
"""Build ReadingBook's reference label catalog from Natural Earth archives."""

import argparse
import json
import math
import struct
import zipfile
from pathlib import Path


def read_rows(path):
    with zipfile.ZipFile(path) as archive:
        data = archive.read(next(name for name in archive.namelist() if name.endswith(".dbf")))
    count, header_length, record_length = struct.unpack_from("<IHH", data, 4)
    columns, start = {}, 1
    for i in range(32, header_length - 1, 32):
        descriptor = data[i : i + 32]
        name = descriptor[:11].split(b"\x00")[0].decode("ascii").lower()
        length = descriptor[16]
        columns[name] = slice(start, start + length)
        start += length
    fields = ("ne_id", "name_zh", "name_en", "name", "latitude", "longitude", "scalerank",
              "labelrank", "min_zoom", "pop_max", "featurecla", "type_en")
    for i in range(count):
        start = header_length + i * record_length
        record = data[start : start + record_length]
        if record[0] != ord("*"):
            yield {field: record[columns[field]].decode("utf-8").strip(" \x00") for field in fields if field in columns}


def build_places(path, city):
    for row in read_rows(path):
        try:
            identifier = int(row["ne_id"])
            latitude, longitude = float(row["latitude"]), float(row["longitude"])
            rank, zoom = int(row["scalerank"]), float(row["min_zoom"])
            population = int(row["pop_max"]) if city else 0
            label_rank = int(row["labelrank"])
        except ValueError:
            continue
        if identifier <= 0 or not -85 <= latitude <= 85 or not -180 <= longitude <= 180 or not math.isfinite(zoom):
            continue
        if city:
            capital = row["featurecla"] in {"Admin-0 capital", "Admin-1 capital", "Admin-0 capital alt"}
            if not capital and population < 150_000 and rank > 3:
                continue
            priority = rank * 10 + (0 if capital else 5)
        else:
            # The capital in the city data already represents a municipality.
            if not row["type_en"] or row["type_en"] == "Municipality" or label_rank >= 20:
                continue
            priority = rank * 10 + 2
        name = row["name_zh"] or row["name_en"] or row["name"]
        if not name or len(name) > 64:
            continue
        yield {"id": identifier, "name": name, "type": "city" if city else "region",
               "latitude": round(latitude, 5), "longitude": round(longitude, 5),
               "rank": priority, "minimumZoom": max(0, min(9, zoom))}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cities", type=Path)
    parser.add_argument("regions", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    records = sorted([*build_places(args.cities, city=True), *build_places(args.regions, city=False)],
                     key=lambda record: (record["rank"], record["id"]))
    if not records or len({item["id"] for item in records}) != len(records):
        raise ValueError("Invalid Natural Earth place identifiers")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("w", encoding="utf-8") as destination:
        destination.write("[\n")
        destination.write(",\n".join(json.dumps(item, ensure_ascii=False, separators=(",", ":")) for item in records))
        destination.write("\n]\n")
    print(len(records), args.output.stat().st_size)


if __name__ == "__main__":
    main()
