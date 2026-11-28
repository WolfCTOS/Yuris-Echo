# Downloads the official CnCNet preview images for the retail skirmish maps
# (*.mmx / *.yro) that live next to the launcher. The launcher already looks
# for <map name>.png beside each map, so no code changes are needed.
#
#   .\fetch-map-previews.ps1
#
# Source: CnCNet's official Yuri's Revenge client package. The repository
# stores each map together with a generated .png preview; the map packs we
# use here only carry the packed .map, so we copy the matching previews in.
# https://github.com/CnCNet/cncnet-yr-client-package

param([string]$GameRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)))

$ErrorActionPreference = 'Stop'
$branch = 'develop'
$api = "https://api.github.com/repos/CnCNet/cncnet-yr-client-package/git/trees/$branch`?recursive=1"
$raw = "https://raw.githubusercontent.com/CnCNet/cncnet-yr-client-package/$branch/"

$tree = Invoke-RestMethod -Uri $api -Headers @{ 'User-Agent' = 'YurisEcho-preview-fetch' }
$pngs = @{}
foreach ($item in $tree.tree) {
    if ($item.path -match '\.png$') {
        $base = [System.IO.Path]::GetFileNameWithoutExtension($item.path).ToLowerInvariant()
        $pngs[$base] = $item.path
    }
}

# Two retail map-pack names differ from the names used by the CnCNet package.
$aliases = @{
    'amazon'  = @('xamazon01')
    'crctbrd' = @('2_circuit_board')
}

$maps = Get-ChildItem -LiteralPath $GameRoot -File |
    Where-Object { $_.Extension -in '.mmx', '.yro' }

$downloads = 0
$missing = @()
foreach ($map in $maps) {
    $key = $map.BaseName.ToLowerInvariant()
    $candidates = @($key, "x$key", "2_$key") + @($aliases[$key])
    $path = $null
    foreach ($candidate in $candidates) {
        if ($pngs.ContainsKey($candidate)) { $path = $pngs[$candidate]; break }
    }
    if (-not $path) { $missing += $map.BaseName; continue }

    $escaped = $path.Replace("'", '%27').Replace(' ', '%20')
    $url = $raw + $escaped
    $target = Join-Path $GameRoot ($map.BaseName + '.png')
    Invoke-WebRequest -Uri $url -Headers @{ 'User-Agent' = 'YurisEcho-preview-fetch' } -OutFile $target
    $downloads++
}

Write-Host "Downloaded $downloads preview(s) into $GameRoot"
if ($missing.Count) { Write-Warning ("No preview for: " + ($missing -join ', ')) }
