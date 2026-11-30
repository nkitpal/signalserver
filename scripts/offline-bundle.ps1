# Build a self-contained offline bundle on Windows (needs internet and Docker Desktop).
#
#   .\scripts\offline-bundle.ps1 -West 8.9 -South 47.1 -East 9.9 -North 47.6 -Name stgallen
#   Optional: -StreetZoom 14 -SatelliteZoom 15 -Elevation "dem3,cop30" -MaxTiles 5000000 -SkipBuild
#
# Output: offline-bundles\<Name>\ - copy that folder to the offline PC and run load.ps1 there.
param(
  [Parameter(Mandatory)][double]$West, [Parameter(Mandatory)][double]$South,
  [Parameter(Mandatory)][double]$East, [Parameter(Mandatory)][double]$North,
  [Parameter(Mandatory)][string]$Name,
  [int]$StreetZoom = 14, [int]$SatelliteZoom = 15, [string]$Elevation = "dem3,cop30",
  [int]$MaxTiles = 5000000, [switch]$SkipBuild
)
$ErrorActionPreference = "Stop"
Set-Location (Join-Path $PSScriptRoot "..")
$project = "ssgbundle"
$out = Join-Path (Get-Location).Path "offline-bundles\$Name"
$app = "signalserver-gui:latest"; $db = "postgis/postgis:16-3.4"
function Step($t) { Write-Host "`n==> $t" -ForegroundColor Cyan }
function Check($what) { if ($LASTEXITCODE -ne 0) { throw "$what failed" } }
$inv = [Globalization.CultureInfo]::InvariantCulture

if (-not $SkipBuild) { Step "Building the application image"; docker compose -p $project build; Check "build" }
docker image inspect $db *> $null; if ($LASTEXITCODE -ne 0) { docker pull $db; Check "pull" }

Step "Preparing the database (separate '$project' volumes; your normal data is untouched)"
docker compose -p $project run --rm migrate; Check "migrate"

Step "Downloading maps, imagery and elevation"
docker compose -p $project run --rm --no-deps api signalserver-gui offline-prepare `
  $West.ToString($inv) $South.ToString($inv) $East.ToString($inv) $North.ToString($inv) `
  --name $Name --street-zoom $StreetZoom --satellite-zoom $SatelliteZoom --elevation $Elevation --max-tiles $MaxTiles
Check "download"

Step "Stopping the database for a consistent copy"
docker compose -p $project stop; Check "stop"

New-Item -ItemType Directory -Force $out | Out-Null
Step "Saving Docker images"
docker save -o (Join-Path $out "images.tar") $app $db; Check "docker save"
docker run --rm --user 0 --entrypoint gzip -v "${out}:/b" $app -f /b/images.tar; Check "compress"

foreach ($vol in "pgdata", "appdata") {
  Step "Archiving $vol"
  docker run --rm --user 0 --entrypoint tar -v "${project}_${vol}:/v:ro" -v "${out}:/b" $app czf "/b/$vol.tar.gz" -C /v .
  Check "archive $vol"
}
Copy-Item offline\docker-compose.yml, offline\load.sh, offline\load.ps1, offline\README.txt $out
@(
  "Signal Server GUI offline bundle: $Name",
  "Area (W S E N): $West $South $East $North",
  "Options: street-zoom $StreetZoom, satellite-zoom $SatelliteZoom, elevation $Elevation",
  "Created: $((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mmZ'))"
) + (Get-ChildItem $out -Filter *.tar.gz | ForEach-Object { "{0}  {1:N0} MB" -f $_.Name, ($_.Length / 1MB) }) |
  Set-Content (Join-Path $out "manifest.txt")
docker compose -p $project down *> $null

Step "Done"
Write-Host "Copy '$out' to the offline PC and run .\load.ps1 there."
