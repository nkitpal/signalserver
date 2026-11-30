"""Command line entry point: ``signalserver-gui <command>``."""

from __future__ import annotations

import argparse
import logging
import sys
from pathlib import Path

from .config import get_settings


def _alembic_config(url: str | None = None):
    from alembic.config import Config

    here = Path(__file__).parent / "migrations"
    cfg = Config(str(here / "alembic.ini"))
    cfg.set_main_option("script_location", str(here))
    if url:
        cfg.set_main_option("sqlalchemy.url", url.replace("%", "%%"))
    return cfg


def migrate(url: str | None = None) -> None:
    """Create the PostGIS extension (if allowed) and apply migrations."""
    from alembic import command
    from sqlalchemy import create_engine, text

    url = url or get_settings().database_url
    engine = create_engine(url)
    with engine.begin() as conn:
        conn.execute(text("CREATE EXTENSION IF NOT EXISTS postgis"))
    engine.dispose()
    command.upgrade(_alembic_config(url), "head")


def seed() -> None:
    """Install bundled antenna patterns/palettes and register the antennas."""
    from sqlalchemy import select

    from .db import session_scope
    from .engine.patterns import install_bundled
    from .models import Antenna

    s = get_settings()
    s.ensure_dirs()
    bundled = install_bundled(s.antenna_dir, s.color_dir)
    names = {"dipole": "Generic Dipole", "yagi": "Generic Yagi", "cardio": "Generic Cardioid",
             "ellipse": "Generic Ellipse", "corner": "Generic Corner Reflector"}
    from .api.antennas import _apply
    from .engine.antennas import PatternError, parse_any

    gains = {"dipole": 2.15}  # the only bundled pattern with a known gain
    with session_scope() as db:
        existing = {(a.category, a.pattern): a for a in db.scalars(select(Antenna))}
        for category, pattern in bundled:
            antenna = existing.get((category, pattern))
            if antenna is None:
                antenna = Antenna(name=names.get(pattern, pattern), category=category, pattern=pattern,
                                  description="Bundled pattern", gain_dbi=gains.get(pattern))
                db.add(antenna)
            if antenna.gain_dbi is None and pattern in gains:
                antenna.gain_dbi = gains[pattern]
            if antenna.pattern_data is None:  # fill metadata for bundled antennas (also after upgrades)
                src = s.antenna_dir / category / f"{pattern}.ant"
                try:
                    _apply(antenna, parse_any(src.read_bytes(), src.name))
                except (OSError, PatternError):
                    pass
    print(f"Bundled antennas available: {len(bundled)}")


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(prog="signalserver-gui")
    parser.add_argument("-v", "--verbose", action="store_true")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_serve = sub.add_parser("serve", help="run the web server")
    p_serve.add_argument("--host")
    p_serve.add_argument("--port", type=int)
    p_serve.add_argument("--with-worker", action="store_true",
                         help="also process jobs in this process (single-machine setups)")
    p_serve.add_argument("--reload", action="store_true")

    sub.add_parser("worker", help="process queued plot runs and elevation downloads")
    sub.add_parser("migrate", help="create/upgrade the database schema")
    sub.add_parser("seed", help="install bundled antennas and colour palettes")
    sub.add_parser("init", help="migrate + seed")

    p_off = sub.add_parser("offline-prepare",
                           help="download maps, imagery and elevation for an area (for offline bundles)")
    p_off.add_argument("west", type=float)
    p_off.add_argument("south", type=float)
    p_off.add_argument("east", type=float)
    p_off.add_argument("north", type=float)
    p_off.add_argument("--name", default="Offline area")
    p_off.add_argument("--street-zoom", type=int, default=14, help="0 = no street map")
    p_off.add_argument("--satellite-zoom", type=int, default=15, help="0 = no satellite imagery")
    p_off.add_argument("--elevation", default="dem3,cop30",
                       help="comma-separated models: dem3, cop30, cop30_buildings, or none")
    p_off.add_argument("--max-tiles", type=int, default=5_000_000, help="safety limit per map pack")

    p_el = sub.add_parser("elevation", help="elevation data tools")
    el = p_el.add_subparsers(dest="el_cmd", required=True)
    p_fetch = el.add_parser("fetch", help="download and convert tiles for a bounding box")
    p_fetch.add_argument("west", type=float)
    p_fetch.add_argument("south", type=float)
    p_fetch.add_argument("east", type=float)
    p_fetch.add_argument("north", type=float)
    p_idx = el.add_parser("refresh-index", help="re-read the Viewfinder coverage map")
    p_idx.add_argument("--output", type=Path, help="where to write the index (default: data dir)")
    p_imp = el.add_parser("import", help="import local .hgt files (e.g. from an offline copy)")
    p_imp.add_argument("paths", nargs="+", type=Path)

    args = parser.parse_args(argv)
    logging.basicConfig(level=logging.DEBUG if args.verbose else logging.INFO,
                        format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    settings = get_settings()

    if args.cmd == "serve":
        import uvicorn

        from .api.app import create_app

        if args.reload:
            uvicorn.run("signalserver_gui.api.asgi:app", host=args.host or settings.host,
                        port=args.port or settings.port, reload=True)
        else:
            uvicorn.run(create_app(settings, with_worker=args.with_worker),
                        host=args.host or settings.host, port=args.port or settings.port)
    elif args.cmd == "worker":
        from .worker import Worker

        Worker(settings).run_forever()
    elif args.cmd == "migrate":
        migrate()
    elif args.cmd == "seed":
        seed()
    elif args.cmd == "init":
        migrate()
        seed()
    elif args.cmd == "offline-prepare":
        offline_prepare(args, settings)
    elif args.cmd == "elevation":
        _elevation(args, settings)


def offline_prepare(args, settings) -> None:
    """Download everything needed to use an area without internet, synchronously."""
    from sqlalchemy import select

    from .basemap import build_pack, build_raster_pack, count_tiles
    from .db import session_scope
    from .elevation.provider import ElevationProvider
    from .elevation.tiles import tiles_for_bbox
    from .models import BasemapPack

    box = (args.west, args.south, args.east, args.north)
    if not (args.west < args.east and args.south < args.north):
        sys.exit("Area must satisfy west < east and south < north")
    settings.basemap_max_tiles = args.max_tiles
    settings.ensure_dirs()

    def bar(label):
        last = [-1]

        def show(frac, stage):
            pct = int(frac * 100)
            if pct != last[0]:
                last[0] = pct
                print(f"  {label}: {pct:3d}%  {stage[:60]}", flush=True)
        return show

    plan = []
    if args.street_zoom:
        plan.append(("vector", min(args.street_zoom, 15), f"{args.name} streets"))
    if args.satellite_zoom:
        plan.append(("raster", min(args.satellite_zoom, settings.satellite_pack_max_zoom), f"{args.name} satellite"))
    for kind, zoom, name in plan:
        print(f"{name}: {count_tiles(*box, zoom):,} tiles up to zoom {zoom}", flush=True)
        with session_scope() as db:
            pack = db.scalar(select(BasemapPack).where(BasemapPack.name == name))
            if pack is not None and pack.ready:
                print("  already downloaded, skipping")
                continue
            if pack is None:
                pack = BasemapPack(name=name, west=box[0], south=box[1], east=box[2], north=box[3],
                                   max_zoom=zoom, kind=kind, tile_format="mvt" if kind == "vector" else "jpg")
                db.add(pack)
                db.commit()
            (build_pack if kind == "vector" else build_raster_pack)(db, settings, pack.id, bar(name))
    models = [m.strip() for m in args.elevation.split(",") if m.strip() and m.strip() != "none"]
    tiles = tiles_for_bbox(*box)
    for model in models:
        print(f"Elevation {model}: {len(tiles)} tile(s)", flush=True)
        with session_scope() as db:
            ElevationProvider(settings, db, model=model).ensure_tiles(tiles, bar(model))
    print("Offline data ready.")


def _elevation(args, settings) -> None:
    from .db import session_scope
    from .elevation.provider import ElevationProvider
    from .elevation.tiles import TileId, tiles_for_bbox

    if args.el_cmd == "fetch":
        tiles = tiles_for_bbox(args.west, args.south, args.east, args.north)
        print(f"{len(tiles)} tile(s)")
        with session_scope() as db:
            ElevationProvider(settings, db).ensure_tiles(
                tiles, lambda f, s: print(f"  [{f:5.0%}] {s}", flush=True))
    elif args.el_cmd == "refresh-index":
        import httpx

        from .elevation.index import COVERAGE_PAGE_URL, parse_coverage_page, save_index

        html = httpx.get(COVERAGE_PAGE_URL, timeout=60, follow_redirects=True).text
        archives = parse_coverage_page(html)
        if len(archives) < 100:
            sys.exit(f"Only {len(archives)} archives found; page layout may have changed.")
        out = args.output or settings.elevation_dir / "viewfinder_dem3_index.json"
        out.parent.mkdir(parents=True, exist_ok=True)
        save_index(archives, out)
        print(f"Wrote {len(archives)} archives to {out}; set SSG_VIEWFINDER_INDEX_PATH={out}")
    elif args.el_cmd == "import":
        import shutil

        settings.ensure_dirs()
        n = 0
        imported = []
        for p in args.paths:
            for f in ([p] if p.is_file() else sorted(p.rglob("*.hgt"))):
                try:
                    tile = TileId.from_hgt_name(f.name)
                except ValueError:
                    continue
                shutil.copyfile(f, settings.hgt_dir / tile.hgt_name)
                imported.append(tile)
                n += 1
        # Force re-conversion of tiles that were prepared before (e.g. as sea level).
        from sqlalchemy import delete

        from .models import ElevationTile

        with session_scope() as db:
            for tile in imported:
                db.execute(delete(ElevationTile).where(ElevationTile.lat == tile.lat,
                                                       ElevationTile.lon == tile.lon))
                for name in tile.sdf_names():
                    (settings.sdf_dir / name).unlink(missing_ok=True)
        print(f"Imported {n} HGT tile(s); they are converted when first needed.")


if __name__ == "__main__":
    main()
