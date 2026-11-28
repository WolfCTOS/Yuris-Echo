# Restores the CnCNet client files the launcher needs to start a battle.
# They are not part of this repository (they come with the CnCNet YR client),
# but a bare game folder does not have them. Run this once after copying the
# repository into the game folder.
#
#   .\Tools\fetch-client-files.ps1
#
# Missing files are downloaded from the official CnCNet YR package:
# https://github.com/CnCNet/cncnet-yr-client-package

param([string]$GameRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)))

$ErrorActionPreference = 'Stop'
$branch = 'develop'
$raw = "https://raw.githubusercontent.com/CnCNet/cncnet-yr-client-package/$branch/package/"

$files = @(
    'Ares.dll',             # engine extension the mod rules are built on
    'ares.mix',
    'Phobos.dll',           # engine extension (AttachEffect etc.)
    'CnCNet-Spawner.dll',   # reads spawn.ini / spawnmap.ini inside the game
    'gamemd-spawn.exe'      # game executable patched for -SPAWN
)

foreach ($name in $files) {
    $target = Join-Path $GameRoot $name
    if (Test-Path -LiteralPath $target) {
        Write-Host "Already present: $name" -ForegroundColor DarkGray
        continue
    }
    $url = $raw + [uri]::EscapeDataString($name)
    Invoke-WebRequest -Uri $url -Headers @{ 'User-Agent' = 'YurisEcho-client-fetch' } -OutFile $target
    Write-Host "Downloaded: $name"
}

Write-Host "Client files ready in $GameRoot"
