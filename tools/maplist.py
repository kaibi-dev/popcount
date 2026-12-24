#!/usr/bin/env python3
"""Fetch BTD6 Maplist & custom maps directly from Ninja Kiwi's static CDN
and compile them into standalone playable .pcat catalogs using popcount-tools.

Usage:
  python3 tools/maplist.py list [--limit 25] [--search TEXT]
  python3 tools/maplist.py fetch CODE [CODE ...] [--base runs/Cubism.pcat] [--out-dir runs] [--tools zig-out/popcount-tools]
"""
from __future__ import annotations

import argparse
import base64
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.request
import zlib
from pathlib import Path

MAPLIST_API = "https://api.sarto.dev/btd6maplist/api/maps"
NK_META_URL = "https://data.ninjakiwi.com/btd6/maps/map/{code}"
NK_DATA_URL = "https://static-api.nkstatic.com/appdocs/11/es/maps/{code}"
UA = {"User-Agent": "popcount-maplist/1.0"}


def fetch_json(url: str, timeout: int = 15) -> dict | list:
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read())


def fetch_custom_map(code: str) -> tuple[dict, str]:
    code = code.strip().upper()
    name = ""
    try:
        meta = fetch_json(NK_META_URL.format(code=code))
        if isinstance(meta, dict) and isinstance(meta.get("body"), dict):
            name = meta["body"].get("name") or ""
    except Exception:
        pass
    req = urllib.request.Request(NK_DATA_URL.format(code=code), headers=UA)
    with urllib.request.urlopen(req, timeout=20) as r:
        raw = r.read()
    doc = json.loads(zlib.decompress(base64.b64decode(raw)))
    if not name:
        name = doc.get("name") or f"Custom-{code}"
    return doc, name


def slug(text: str) -> str:
    s = re.sub(r"[^A-Za-z0-9]+", "-", text).strip("-")
    return s or "CustomMap"


def default_base_pcat(out_dir: Path) -> Path:
    candidates = [
        out_dir / "play-cubism-chimps.pcat",
        out_dir / "Cubism-CHIMPS-Quincy.pcat",
        out_dir / "MonkeyMeadow-CHIMPS-Sauda.pcat",
    ]
    for c in candidates:
        if c.is_file():
            return c
    for c in sorted(out_dir.glob("*.pcat")):
        return c
    raise SystemExit(f"No donor .pcat catalog found in {out_dir}. Pass --base <file.pcat>.")


def default_tools_bin() -> Path:
    for p in [Path("zig-out/popcount-tools"), Path("zig-out/popcount-tools.exe")]:
        if p.is_file():
            return p
    raise SystemExit("popcount-tools binary not found. Pass --tools <path>.")


def cmd_list(args: argparse.Namespace) -> None:
    url = f"{MAPLIST_API}?format_id={args.format}&per_page={args.limit}"
    data = fetch_json(url)
    rows = data if isinstance(data, list) else data.get("data", [])
    q = (args.search or "").lower()
    print(f"{'#':>3}  {'CODE':<10}  {'MAP NAME'}")
    print("-" * 56)
    shown = 0
    for m in rows:
        code = m.get("code") or ""
        name = m.get("name") or ""
        rank = m.get("placement_curver") or m.get("placement_allver") or "-"
        if q and q not in name.lower() and q not in code.lower():
            continue
        print(f"{str(rank):>3}  {code:<10}  {name}")
        shown += 1
    if shown == 0:
        print("(no matching maps)")


def cmd_fetch(args: argparse.Namespace) -> None:
    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    base = Path(args.base) if args.base else default_base_pcat(out_dir)
    tools = Path(args.tools) if args.tools else default_tools_bin()

    for raw_code in args.codes:
        code = raw_code.strip().upper()
        print(f"Downloading {code} from Ninja Kiwi CDN...", file=sys.stderr)
        doc, name = fetch_custom_map(code)
        out_file = out_dir / f"Maplist-{slug(name)}-{code}.pcat"
        if out_file.exists():
            if args.force:
                out_file.unlink()
            else:
                print(f"Already exists: {out_file} (pass --force to overwrite)")
                continue
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as tf:
            json.dump(doc, tf)
            tmp_json = tf.name
        try:
            cmd = [
                str(tools),
                "custom-map",
                str(base),
                tmp_json,
                str(out_file),
                "--code",
                code,
                "--name",
                name,
            ]
            if args.base_terrain:
                cmd.extend(["--base-terrain", args.base_terrain])
            res = subprocess.run(cmd, check=True, capture_output=True, text=True)
            print(res.stdout.strip())
        finally:
            try:
                os.unlink(tmp_json)
            except OSError:
                pass


def main() -> None:
    p = argparse.ArgumentParser(description="BTD6 Maplist & custom map importer for Popcount")
    sub = p.add_subparsers(dest="cmd", required=True)

    p_list = sub.add_parser("list", help="Browse maps from the BTD6 Maplist API")
    p_list.add_argument("--format", type=int, default=1, help="Maplist format_id (default 1 = Main List)")
    p_list.add_argument("--limit", type=int, default=30, help="Number of maps to fetch")
    p_list.add_argument("--search", default="", help="Filter by name or code")
    p_list.set_defaults(func=cmd_list)

    p_fetch = sub.add_parser("fetch", help="Download custom map code(s) and compile playable .pcat catalogs")
    p_fetch.add_argument("codes", nargs="+", help="One or more BTD6 custom map share codes (e.g. ZFGLPDU)")
    p_fetch.add_argument("--base", help="Donor .pcat catalog supplying towers/rounds/mode/hero/MK")
    p_fetch.add_argument("--out-dir", default="runs", help="Output directory for .pcat files (default: runs)")
    p_fetch.add_argument("--tools", help="Path to popcount-tools binary")
    p_fetch.add_argument("--base-terrain", choices=["land", "water"], help="Override base terrain type")
    p_fetch.add_argument("--force", action="store_true", help="Overwrite existing .pcat")
    p_fetch.set_defaults(func=cmd_fetch)

    args = p.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
