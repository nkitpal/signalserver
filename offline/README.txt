Signal Server GUI - offline bundle
==================================

Needs only Docker (Docker Desktop on Windows/macOS). No internet, no other installs.

Windows (PowerShell, in this folder):   .\load.ps1
Linux / macOS:                          ./load.sh

Then open http://localhost:8080. The base map defaults to "Offline satellite";
"Offline streets" is in the Map menu. Coverage plots work anywhere inside the area
the bundle was made for (its elevation is included).

Stop:    docker compose -f docker-compose.yml down
Start:   docker compose -f docker-compose.yml up -d
Replace your data with the bundle's again:  .\load.ps1 -Force   /   ./load.sh --force

Contents: images.tar.gz (app + database images), pgdata.tar.gz (database),
appdata.tar.gz (maps, imagery, elevation, antennas), manifest.txt (area and sizes).
Satellite imagery: Sentinel-2 cloudless by EOX IT Services GmbH (contains modified
Copernicus Sentinel data), CC BY-NC-SA 4.0 for years 2018+. Street map:
OpenStreetMap contributors (ODbL), via Protomaps.
