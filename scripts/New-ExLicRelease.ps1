param([Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version)
# Builds the release ZIP that customers deploy from (no build step needed there).
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$name = "ExchangeHybridLicenseEnabler-$Version"
$stage = Join-Path ([IO.Path]::GetTempPath()) "exlic-release-$([guid]::NewGuid().ToString('N'))\$name"
$items = 'Deploy-ExLicEnabler.ps1', 'Remove-ExLicEnabler.ps1', 'ExLic.config.json', 'README.md', 'LICENSE', 'docs',
'infra', 'runbooks', 'scripts\ExLic.Deploy.psm1', 'scripts\ExLic.Setup.psm1', 'scripts\Set-ExLicExchange.ps1', 'webapp\dist'
foreach ($item in $items) {
    $target = Join-Path $stage $item
    New-Item -ItemType Directory -Force (Split-Path $target) | Out-Null
    Copy-Item (Join-Path $root $item) $target -Recurse
}
$release = Join-Path $root 'release'
New-Item -ItemType Directory -Force $release | Out-Null
$zip = Join-Path $release "$name.zip"
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path $stage -DestinationPath $zip
Remove-Item (Split-Path $stage) -Recurse -Force
# Stable name for the README download link; attach both files to the GitHub release.
Copy-Item $zip (Join-Path $release 'ExchangeHybridLicenseEnabler.zip') -Force
$zip
