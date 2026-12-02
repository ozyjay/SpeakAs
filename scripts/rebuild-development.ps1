#Requires -Version 7.0
[CmdletBinding()]
param(
    [ValidateSet('debug', 'release')]
    [string]$Configuration = 'debug',
    [string]$SigningIdentity,
    [switch]$LogDictation,
    [switch]$NoLaunch
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$project = Split-Path -Parent $PSScriptRoot
$bundle = Join-Path $project 'dist/development/SpeakAs.app'

function Find-DevelopmentSigningIdentity {
    $identities = @(
        & security find-identity -v -p codesigning |
            ForEach-Object {
                if ($_ -match '^\s*\d+\)\s+([0-9A-F]{40})\s+"(Apple Development:[^"]+)"') {
                    [PSCustomObject]@{ Hash = $Matches[1]; Name = $Matches[2] }
                }
            }
    )
    if ($LASTEXITCODE -ne 0) { throw 'Could not read code-signing identities from the Keychain.' }
    if ($identities.Count -eq 1) { return $identities[0].Hash }
    if ($identities.Count -eq 0) {
        throw 'No valid Apple Development signing identity was found in the Keychain.'
    }
    $names = $identities | ForEach-Object { "  $($_.Hash)  $($_.Name)" }
    throw "Multiple Apple Development identities were found. Run again with -SigningIdentity:`n$($names -join "`n")"
}

if ([string]::IsNullOrWhiteSpace($SigningIdentity)) {
    $SigningIdentity = $env:SPEAKAS_SIGN_IDENTITY
}
if ([string]::IsNullOrWhiteSpace($SigningIdentity)) {
    $SigningIdentity = Find-DevelopmentSigningIdentity
}

$previousIdentity = $env:SPEAKAS_SIGN_IDENTITY
$previousLogSetting = $env:SPEAKAS_LOG_DICTATION
Push-Location $project
try {
    $env:SPEAKAS_SIGN_IDENTITY = $SigningIdentity
    $env:SPEAKAS_LOG_DICTATION = if ($LogDictation) { '1' } else { '0' }
    & bash ./scripts/build.sh $Configuration
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} finally {
    if ($null -eq $previousIdentity) {
        Remove-Item Env:SPEAKAS_SIGN_IDENTITY -ErrorAction SilentlyContinue
    } else {
        $env:SPEAKAS_SIGN_IDENTITY = $previousIdentity
    }
    $env:SPEAKAS_LOG_DICTATION = $previousLogSetting
    Pop-Location
}

& codesign --verify --deep --strict $bundle
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$knownExecutables = @(
    (Join-Path $project 'dist/SpeakAs.app/Contents/MacOS/SpeakAs'),
    (Join-Path $project 'dist/development/SpeakAs.app/Contents/MacOS/SpeakAs')
) | ForEach-Object { [System.IO.Path]::GetFullPath($_) }
$running = @(Get-Process -Name SpeakAs -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -in $knownExecutables })
foreach ($process in $running) {
    & /bin/kill -TERM $process.Id
    if ($LASTEXITCODE -ne 0) { throw "Could not stop SpeakAs process $($process.Id)." }
}

$deadline = [DateTime]::UtcNow.AddSeconds(5)
$remaining = @($running | Where-Object { Get-Process -Id $_.Id -ErrorAction SilentlyContinue })
while ($remaining.Count -gt 0 -and [DateTime]::UtcNow -lt $deadline) {
    Start-Sleep -Milliseconds 100
    $remaining = @($running | Where-Object { Get-Process -Id $_.Id -ErrorAction SilentlyContinue })
}
if ($remaining.Count -gt 0) {
    throw 'SpeakAs did not quit within five seconds. The new build is ready but was not opened.'
}

if (-not $NoLaunch) {
    & open $bundle
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    Write-Host "Rebuilt and opened $bundle"
} else {
    Write-Host "Rebuilt $bundle"
}
