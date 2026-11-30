# Signal Server GUI

A web app for planning RF coverage with [Signal-Server](https://github.com/W3AXL/Signal-Server). You
organise stations and coverage plots in projects and folders, run them in the background, and
explore the results on a 3D globe: compare several transmitters pixel by pixel, measure
distances and areas, import KML, and work offline. Elevation data (terrain, or a 30 m surface
model with buildings) is downloaded automatically.

![architecture](https://img.shields.io/badge/stack-FastAPI%20%7C%20PostGIS%20%7C%20CesiumJS-4da3ff)

## Features

- **Projects and folders**: each project holds a folder tree (like a file explorer) of stations,
  plots and imported layers. Tick folders or items to show or hide them on the globe, drag items
  between folders, and export a whole project as one KMZ for Google Earth.
- **3D globe (CesiumJS)**: terrain, street and satellite base maps, fly-to navigation, click to
  place stations. Coverage overlays have adjustable opacity and a legend. Point-to-point runs
  add the path line, obstruction points and a terrain/Fresnel profile chart.
- **Compare several plots** (Analyze tab): hover anywhere to see every visible plot's value at
  that point, strongest first. Composite views:
  - *Best server*: each pixel takes the colour of the plot with the strongest signal.
  - *Overlap count*: how many plots cover a pixel, optionally above a threshold.
  - *Combined coverage*: the strongest signal of any plot, drawn in one palette.
- **Real values per pixel**: Signal-Server only writes a coloured image, so each run uses a
  128-band measurement palette (1 dB steps, 2 dB for path loss) and the image is decoded back
  into values. Each run stores them as `values.tif` (Int16 GeoTIFF for GIS) and `values.png`
  (for the browser). The display image is then coloured with your palette.
- **Three elevation models**, chosen per plot:
  - *DEM3*: Viewfinder Panoramas, 3″ (~90 m), mostly bare terrain.
  - *Copernicus GLO-30*: 1″ (~30 m) surface model that partly includes forests and buildings.
    This model also enables the 3600 ppd (HD) resolution.
  - *Copernicus + OpenStreetMap buildings*: OSM building footprints with their height (or
    levels × 3 m) are added on top of GLO-30.

  Tiles are downloaded, converted to Signal-Server's SDF format and cached when a plot first
  needs them. Ocean tiles become sea-level tiles, and Signal-Server's tile names near the 0°
  meridian are handled. The globe's terrain is drawn from the same tiles.
- **Antenna library** (Data → Antennas):
  - **Import** manufacturer pattern files in MSI/Planet (`.msi`, `.pln`, `.txt`), NSMA
    TIA/EIA-804-B (`.adf`) and Radio Mobile `.ant` (V1, V2, V3) formats.
  - **Preview** the horizontal and vertical cuts as polar charts before saving, together with the
    gain, beamwidths, front-to-back ratio and downtilt read from the file.
  - **Generate** omni or sector patterns from beamwidths, downtilt and front-to-back ratio.
  - **ERP from transmitter power**: a plot can take transmitter power and cable loss instead of
    ERP, and the antenna's gain is applied for you.

  See [Antenna patterns](#antenna-patterns).
- **Locate a transmitter** (Analyze tab): enter received power (dBm) at 3 or more places, typed,
  pasted or clicked on the globe. *Terrain-aware* mode tries candidate transmitter positions on a
  grid around the measurements, runs Signal-Server from each (in parallel) and refines around the
  best fits. It reports the most likely position, a fit heat map, the likely area and the
  estimated EIRP. *Distance only* fits a log-distance model instead, which is fast but ignores
  terrain. In a synthetic Alpine test with 8 measurements and ±2 dB noise, the terrain-aware
  estimate was 0.8 km from the true transmitter and the EIRP was within 1 dB. Both modes assume
  an omnidirectional transmitter. Signal-Server's ITM is not reciprocal over rough terrain (one
  test path differed by 50 dB depending on direction), which is why predictions always run from
  the candidate outwards.
- **Measuring tools**: geodesic distance (with segments and bearing), area, and a terrain
  profile between two points.
- **Import KML/KMZ** as layers (styles kept). Placemark points can optionally become stations.
- **Google Earth**: *Open in Google Earth* downloads a plot's KMZ and opens Google Earth Web at
  the plot's location. To load it there, use Projects → New project → Import KML file. Google
  Earth can't load a KMZ from a URL.
- **Offline maps**: download a region of the OpenStreetMap street map (Protomaps vector tiles,
  stored as PMTiles) or **satellite imagery** (Sentinel-2 cloudless by EOX, 10 m), plus
  elevation, then choose *Offline streets* or *Offline satellite*. You can also import your own
  imagery as raster `.mbtiles` (drone or licensed aerial imagery). EOX imagery from 2018 onwards
  is CC BY-NC-SA 4.0 (non-commercial use). Set `SSG_SATELLITE_PACK_URL` to the 2016 layer
  `s2cloudless_3857` (CC BY 4.0) or to another tile source you are licensed to use.
- **PostgreSQL + PostGIS**: stations, coverage footprints and elevation tiles are spatial
  columns with GiST indexes. Each run stores a snapshot of its inputs, so results stay
  reproducible after the plot is edited.
- **Background jobs**: a job queue stored in PostgreSQL (`FOR UPDATE SKIP LOCKED`), with no
  Redis needed. Run as many workers as you like.
- **Outputs per run**: transparent PNG, Cloud-Optimized GeoTIFF (EPSG:4326), Google Earth KMZ,
  a path report as JSON and text, and a zip of everything.
- **All Signal-Server propagation models**: ITM/Longley-Rice, ITWOM, Hata, COST231, ECC33,
  SUI, Ericsson, Egli, FSPL, plane earth and others, with terrain, climate and clutter options.

## Architecture

```
 Browser (Vite + TypeScript + CesiumJS)
        │  REST /api/*, coverage PNGs, terrain heightmaps
        ▼
 FastAPI app ──────────────┐            PostgreSQL + PostGIS
   signalserver-gui serve  │──────────▶ stations, antennas, plots, plot_runs,
        │ enqueue job      │            jobs, elevation_tiles, elevation_archives
        ▼                  │
 Worker(s) ────────────────┘
   signalserver-gui worker
        │ 1. ensure DEM tiles ──▶ viewfinderpanoramas.org (DEM3 zips) → HGT → SDF cache
        │ 2. run signalserver   ──▶ PPM + bounds (+ P2P report)
        └ 3. write PNG / COG / KMZ / JSON into data/runs/<id>/
```

Data directory layout (`SSG_DATA_DIR`, default `./data`):

| Path | Contents |
| --- | --- |
| `elevation/hgt/` | unpacked Viewfinder HGT tiles (also used for globe terrain) |
| `elevation/hgt1/`, `hgt1b/` | Copernicus GLO-30 tiles as 3601×3601 grids (without / with OSM buildings) |
| `elevation/osm/` | cached Overpass building responses |
| `elevation/sdf/`, `sdf-cop30/`, `sdf-cop30b/` | Signal-Server SDF tiles per elevation model |
| `basemaps/` | offline street-map packs (`pack_<id>.pmtiles`) |
| `layers/` | imported KML/KMZ files |
| `elevation/archives/` | downloaded zips (deleted after unpacking unless `SSG_ELEVATION_KEEP_ARCHIVES=true`) |
| `antennas/<category>/` | `.ant` patterns and their `.az`/`.el` conversions |
| `color_profiles/` | `.dcf/.scf/.lcf` palettes |
| `runs/<run id>/` | outputs of each run |

## Quick start with Docker

```bash
docker compose up -d --build
```

Then open <http://localhost:8080>. Compose starts PostGIS, a one-off `migrate` job, the web/API
service and one worker. To run several plots in parallel:

```bash
docker compose up -d --scale worker=3
```

The image builds Signal-Server from source (W3AXL fork, pinned commit), so no separate install
is needed. Optional settings go in a `.env` file next to `docker-compose.yml`:

```
POSTGRES_PASSWORD=change-me
PORT=8080
CESIUM_ION_TOKEN=            # optional: Cesium World Terrain instead of the local DEM terrain
ELEVATION_AUTO_DOWNLOAD=true
```

## Offline bundle (one folder, only Docker needed)

On a PC **with** internet and Docker, build a folder that contains the app and
database images plus the maps, satellite imagery and elevation for an area
(west south east north, in degrees):

```bash
scripts/offline-bundle.sh 9.0 47.2 9.8 47.6 stgallen
```

```powershell
.\scripts\offline-bundle.ps1 -West 9.0 -South 47.2 -East 9.8 -North 47.6 -Name stgallen
```

Options: `--street-zoom N` (default 14, 0 = none), `--satellite-zoom N` (default 15,
max 15, 0 = none), `--elevation dem3,cop30` (add `cop30_buildings` if wanted),
`--max-tiles N`. Size grows about 4x per extra zoom level, so keep areas small at
zoom 15. The result is `offline-bundles/<name>/` (compressed images, data and
load scripts). Copy it to the other PC, which only needs Docker, and run
`load.ps1` (Windows) or `./load.sh`; then open http://localhost:8080. The
offline satellite pack is the default base map there. Plots inside the area work
with no internet; areas outside it have no elevation.

Different detail per region (e.g. low detail for a whole country, high detail for a
few regions): download each area with `-DownloadOnly` and its own `-Area` label, then
write the bundle once with `-ExportOnly`. Where areas overlap, the more detailed
imagery is shown on top.

```powershell
.\scripts\offline-bundle.ps1 -Name india -Area "India" -West 68 -South 6 -East 98 -North 37 -SatelliteZoom 12 -Elevation dem3 -DownloadOnly
.\scripts\offline-bundle.ps1 -Name india -Area "Ladakh" -West 73 -South 32 -East 80 -North 37 -SatelliteZoom 14 -DownloadOnly
.\scripts\offline-bundle.ps1 -Name india -ExportOnly
```

(Linux/macOS: `AREA=... DOWNLOAD_ONLY=1 scripts/offline-bundle.sh ...`, then
`EXPORT_ONLY=1 scripts/offline-bundle.sh 0 0 0 0 india`.)

EOX Sentinel-2 imagery (2018+) is CC BY-NC-SA 4.0 (non-commercial use only).

## Native install (Debian/Ubuntu)

```bash
scripts/install-native.sh --with-system-packages --create-db
```

```bash
.venv/bin/signalserver-gui serve --with-worker
```

The script installs the build tools, PostgreSQL/PostGIS and Node packages, and builds
Signal-Server into `./.engine`. It also creates the Python venv, builds the frontend, writes
`.env` and applies the database migrations. Drop the flags you don't need, for example
`--with-system-packages` if the tools are already installed or `--create-db` if you already
have a PostGIS database.

For larger setups, run the web server and the workers as separate processes:

```bash
.venv/bin/signalserver-gui serve
```

```bash
.venv/bin/signalserver-gui worker
```

## Configuration

Settings come from environment variables or `.env` (prefix `SSG_`):

| Variable | Default | Purpose |
| --- | --- | --- |
| `SSG_DATABASE_URL` | `postgresql+psycopg://signalserver:signalserver@localhost:5432/signalserver` | PostGIS database |
| `SSG_DATA_DIR` | `data` | elevation cache, antennas, palettes, run outputs |
| `SSG_SIGNALSERVER_PATH` | `signalserver` | engine binary; `signalserverHD` and `signalserverLIDAR` must sit next to it |
| `SSG_ELEVATION_AUTO_DOWNLOAD` | `true` | fetch missing DEM tiles from Viewfinder Panoramas |
| `SSG_ELEVATION_KEEP_ARCHIVES` | `false` | keep downloaded zips |
| `SSG_VIEWFINDER_INDEX_PATH` | bundled | archive index override (see `elevation refresh-index`) |
| `SSG_COPERNICUS_URL` | AWS open data bucket | Copernicus GLO-30 source (mirror it for air-gapped setups) |
| `SSG_OVERPASS_URL` | `https://overpass-api.de/api/interpreter` | OpenStreetMap buildings source |
| `SSG_BUILDING_DEFAULT_HEIGHT_M` | `6` | height for OSM buildings without height/levels tags |
| `SSG_BASEMAP_SOURCE_URL`, `SSG_BASEMAP_BUILDS_URL` | Protomaps daily builds | offline map source |
| `SSG_BASEMAP_MAX_TILES` | `400000` | size limit for one offline map pack |
| `SSG_CESIUM_ION_TOKEN` | empty | use Cesium World Terrain on the globe |
| `SSG_IMAGERY_URL`, `SSG_SATELLITE_URL` | OSM, Esri World Imagery | base map tile templates (`{z}/{x}/{y}`) |
| `SSG_HOST`, `SSG_PORT` | `127.0.0.1`, `8080` | web server bind address |

## Command line

```
signalserver-gui serve [--with-worker]          web UI + API
signalserver-gui worker                         process queued runs and downloads
signalserver-gui init                           migrate + install bundled antennas/palettes
signalserver-gui elevation fetch W S E N        pre-download a region (e.g. 5 45 11 48 for the Alps)
signalserver-gui elevation import PATH...       import local .hgt files (offline installs)
signalserver-gui elevation refresh-index        re-read the Viewfinder coverage map
```

You can also pre-download elevation for the current globe view from the **Elevation** tab.

## API

Interactive docs are served at `/docs`. Main endpoints:

- `GET/POST /api/projects`, `PUT/DELETE /api/projects/{id}`, `GET /api/projects/{id}/tree`,
  `GET /api/projects/{id}/export.kmz`
- `POST /api/projects/{id}/folders`, `PUT/DELETE /api/folders/{id}`, and
  `PATCH /api/{stations|plots|layers}/{id}/move` to move items between folders.
- `POST /api/projects/{id}/layers` (KML/KMZ upload, `create_stations=true` to turn points into
  stations), `GET /api/layers/{id}/file`, `DELETE /api/layers/{id}`
- `GET /api/analysis/point?lat=&lon=&run_ids=1,2` returns several runs' values at a point,
  strongest first. `GET /api/elevation/profile?path=lon,lat;lon,lat` returns a terrain profile.
- `GET/POST /api/basemaps` (offline map packs), `GET /api/basemaps/estimate`,
  `GET /api/basemaps/{id}.pmtiles` (supports HTTP Range requests)
- `GET/POST /api/antennas` (multipart upload of `.msi`/`.pln`/`.txt`/`.adf`/`.ant`; optional
  `gain_dbi`, `flip_vertical`), `POST /api/antennas/preview` (parse without saving),
  `POST /api/antennas/generate[?preview=true]`, `GET /api/antennas/{id}/pattern`,
  `PATCH/DELETE /api/antennas/{id}`
- `GET/POST /api/stations`, `GET/PUT/DELETE /api/stations/{id}`, `GET /api/stations.geojson`
- `GET/POST /api/plots`, `GET/PUT/DELETE /api/plots/{id}`
- `POST /api/plots/{id}/runs` queues a run. `GET /api/runs?west=&south=&east=&north=` does a
  spatial search on footprints, `GET /api/runs/{id}` returns a run and
  `GET /api/runs/{id}/files/{name}` serves its files.
- `GET /api/elevation/summary`, `tiles.geojson`, `archives`, `height?lat=&lon=`,
  `POST /api/elevation/prefetch`
- `GET /api/elevation/terrain/{level}/{x}/{y}.f32` serves the globe's heightmaps.

## Development

```bash
pip install -e ".[dev]"
```

```bash
cd frontend && npm ci
```

Run the API (auto-reload), a worker and the Vite dev server (which proxies `/api` to
`127.0.0.1:8080`) in three terminals. `--reload` doesn't start the in-process worker:

```bash
signalserver-gui serve --reload
```

```bash
signalserver-gui worker
```

```bash
cd frontend && npm run dev
```

Run the unit tests. Unit tests that need no database run anywhere; the API and worker tests
run when `SSG_TEST_DATABASE_URL` is set and wipe that database:

```bash
pytest
```

```bash
SSG_TEST_DATABASE_URL=postgresql+psycopg://postgres@localhost/signalserver_test pytest
```

For the end-to-end test, start a server with a worker and real engine, then run:

```bash
cd frontend && SSG_E2E_URL=http://127.0.0.1:8080 npx playwright test
```

## Antenna patterns

Signal-Server only uses the *shape* of an antenna pattern (`.az`/`.el` files). The antenna's gain
must be included in the ERP. The app converts imported files to those formats and keeps the
original file next to them.

| Format | Extensions | Notes |
| --- | --- | --- |
| MSI / Planet | `.msi`, `.pln`, `.txt` | The most common vendor format. It holds non-negative loss values and a `GAIN` line, in dBd unless marked dBi. Vertical angle 0 is the horizon and 90 is straight down. |
| NSMA TIA/EIA-804-B | `.adf` | CloudRF's library format. Uses `KEY:,value` headers and `PATCUT` H/V cuts. The V cut is read as elevation with positive values *above* the horizon. Vendors differ on this, so check the preview and use *Flip vertical* if up and down look swapped. |
| Radio Mobile | `.ant` | V1 has 360 horizontal values. V2 adds 181 vertical values from +90° (up) to −90°, the format of the bundled patterns; the back half of the vertical cut is mirrored. V3 adds 360 vertical values starting at +90°. |

Where to get files:
- **Ubiquiti**: airMAX/airFiber `.msi` and `.ant` files in the UISP help centre ("ISP Wireless
  Antenna Data").
- **CloudRF**: a free antenna database with patterns downloadable as `.adf`.
- **Manufacturer sites** (Ericsson/Kathrein, CommScope, RFS, Cambium, Mimosa): `.msi`/`.pln`
  downloads on product pages.

*ERP from transmitter power* computes `ERP (W) = P_tx × 10^((G_dBi − 2.15 − cable loss) / 10)`
(ERP is dipole-referenced). It needs the antenna's gain, which comes from the file or the
generator, or can be entered on the antenna. Plots recompute ERP with the antenna's current gain
when they run. Of the bundled patterns, only the generic dipole has a known gain (2.15 dBi).

Generated patterns use the 3GPP TR 36.814 parabolic main lobe:
`A(φ) = min(12 (φ / HPBW)², FtB)` horizontally and `min(12 ((θ − tilt) / VPBW)², SLA)`
vertically. Unless you enter a gain, it is estimated with Kraus' approximation for sectors
(`32400 / (HPBW × VPBW)`) and McDonald's for omnis (`101 / (VPBW − 0.0027 VPBW²)`).

## Outgoing network access

The server (not the browser) needs these hosts. When they're unreachable, use only cached data,
offline packs and `elevation import`.

| Host | Used for |
| --- | --- |
| `viewfinderpanoramas.org` | DEM3 elevation |
| `copernicus-dem-30m.s3.amazonaws.com` | Copernicus GLO-30 elevation |
| `overpass-api.de` | OpenStreetMap buildings |
| `build.protomaps.com`, `build-metadata.protomaps.dev` | offline street maps |
| `tiles.maps.eox.at` | offline satellite imagery |

The browser loads base-map tiles from OpenStreetMap and Esri unless you use *Offline streets*.

## Notes and limits

- The 3600 ppd (HD, 30 m) resolution needs a Copernicus model. It is marked *experimental*:
  upstream `signalserverHD` can crash when multithreaded (it always runs single-threaded here),
  and it sometimes draws wedge-shaped artefacts that the 1200 ppd run of the same data doesn't.
  HD plots can use at most 32 1°×1° tiles; standard plots can use 100.
- Value rasters are exact to the engine's 1 dB (2 dB for path loss). Signal stronger than
  −30 dBm (130 dBµV/m) is reported as that cap.
- Building heights are only as good as OpenStreetMap's tags. Buildings without `height` or
  `building:levels` get `SSG_BUILDING_DEFAULT_HEIGHT_M`. Large cities take a few minutes the
  first time (16 Overpass requests per 1°×1° tile; the responses are cached).
- Signal-Server supports transmitter latitudes up to ±70°.
- Please respect Viewfinder Panoramas' terms. The data is free, but each archive is only
  downloaded once and then cached.

## License

GPL-3.0. Signal-Server itself is GPL-2.0. Elevation data © Jonathan de Ferranti, Viewfinder
Panoramas.
