# Load and start an offline Signal Server GUI bundle on Windows. Needs only Docker Desktop.
#   .\load.ps1          first run: load images, restore data, start
#   .\load.ps1 -Force   replace existing Signal Server data with the bundle's
param([switch]$Force)
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
$here = (Get-Location).Path

Write-Host "==> Loading Docker images (a few minutes)"
docker load -i images.tar.gz
if ($LASTEXITCODE -ne 0) { throw "docker load failed - is Docker Desktop running?" }

function Restore-Volume($vol, $archive) {
  docker volume create $vol | Out-Null
  $used = docker run --rm --user 0 --entrypoint sh -v "${vol}:/v" signalserver-gui:latest -c "ls -A /v | wc -l"
  if ($used.Trim() -ne "0" -and -not $Force) {
    Write-Host "    $vol already has data: kept (use -Force to replace it with the bundle)"
    return
  }
  Write-Host "==> Restoring $vol"
  docker run --rm --user 0 --entrypoint sh -v "${vol}:/v" -v "${here}:/b" signalserver-gui:latest `
    -c "find /v -mindepth 1 -delete && tar xzf /b/$archive -C /v"
  if ($LASTEXITCODE -ne 0) { throw "restoring $vol failed" }
}
docker compose -f docker-compose.yml down 2>$null | Out-Null
Restore-Volume "signalserver_pgdata" "pgdata.tar.gz"
Restore-Volume "signalserver_appdata" "appdata.tar.gz"

Write-Host "==> Starting"
docker compose -f docker-compose.yml up -d
if ($LASTEXITCODE -ne 0) { throw "docker compose up failed" }
$port = if ($env:PORT) { $env:PORT } else { "8080" }
Write-Host "Open http://localhost:$port  (stop: docker compose -f docker-compose.yml down)"
