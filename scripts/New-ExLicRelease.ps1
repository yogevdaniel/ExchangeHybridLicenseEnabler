param(
    # Must match webapp/package.json, the only place the version is kept; the web app reports the same number.
    [ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version,
    # Packages without running the tests and the web build. For checking the package itself, not for publishing.
    [switch]$SkipChecks
)
# Builds the release ZIP that customers deploy from (no build step needed there), with its SHA-256.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$webapp = Join-Path $root 'webapp'
$current = (Get-Content (Join-Path $webapp 'package.json') -Raw | ConvertFrom-Json).version
if (-not $Version) { $Version = $current }
if ($Version -ne $current) { throw "webapp/package.json has version $current. Run 'npm version $Version --no-git-tag-version' in webapp, build and commit first." }

if (-not $SkipChecks) {
    $tests = Invoke-Pester (Join-Path $root 'tests') -PassThru -Output Normal
    if ($tests.Result -ne 'Passed') { throw 'The PowerShell tests failed.' }
    Push-Location $webapp
    try {
        foreach ($step in @('ci'), @('test'), @('run', 'typecheck'), @('run', 'build')) {
            npm @step
            if ($LASTEXITCODE) { throw "npm $step failed." }
        }
        $changed = @(git diff --ignore-space-at-eol --name-only -- dist) + @(git ls-files --others --exclude-standard -- dist)
        if ($changed.Count) { throw "webapp/dist was not up to date; commit the new build first: $($changed -join ', ')" }
    } finally { Pop-Location }
}
$built = (Get-Content (Join-Path $webapp 'dist/package.json') -Raw | ConvertFrom-Json).version
if ($built -ne $Version) { throw "webapp/dist was built as version $built, not $Version. Run 'npm run build' and commit it." }

$name = "ExchangeHybridLicenseEnabler-$Version"
$stage = Join-Path ([IO.Path]::GetTempPath()) "exlic-release-$([guid]::NewGuid().ToString('N'))/$name"
$items = 'Deploy-ExLicEnabler.ps1', 'Remove-ExLicEnabler.ps1', 'ExLic.config.json', 'README.md', 'LICENSE', 'docs',
'infra', 'runbooks', 'scripts/ExLic.Deploy.psm1', 'scripts/ExLic.Setup.psm1', 'scripts/ExLic.Window.psm1',
'scripts/ExLic.Window.xaml', 'scripts/ExLic.Window.Strings.psd1', 'scripts/Set-ExLicExchange.ps1', 'webapp/dist'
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
# Stable name for the README download link; attach all four files to the GitHub release.
Copy-Item $zip (Join-Path $release 'ExchangeHybridLicenseEnabler.zip') -Force
$hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant()
foreach ($file in "$name.zip", 'ExchangeHybridLicenseEnabler.zip') { Set-Content (Join-Path $release "$file.sha256") "$hash  $file" }
$zip
