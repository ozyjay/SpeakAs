#Requires -Version 7.0
[CmdletBinding()]
param(
    [switch]$Live,
    [ValidateRange(5, 300)]
    [int]$Seconds = 30,
    [switch]$UseSudo,
    [switch]$DevelopmentBuild
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$project = Split-Path -Parent $PSScriptRoot
$reportDirectory = Join-Path $project 'dist/diagnostics'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'

function Get-InsertionOutcome {
    param([string[]]$Lines)

    # Only assess the last capture started during this recording window.
    $start = -1
    for ($index = 0; $index -lt $Lines.Count; $index++) {
        if ($Lines[$index] -match ':capture\] Capture requested') { $start = $index }
    }
    if ($start -lt 0) {
        $shortcut = $Lines -match ':shortcut\] Hot key pressed'
        $message = if ($shortcut) { 'The hot key arrived, but no new capture started.' }
        else { 'No capture start was logged during the window.' }
        return @{ Code = 2; Message = $message }
    }

    $attempt = $Lines[$start..($Lines.Count - 1)]
    $failure = $attempt -match ':insertion\] Insertion stopped:|:capture\] (Capture blocked:|No usable microphone input|Audio engine failed|Speech recognition failed|Document revision failed)'
    if ($failure) {
        return @{ Code = 1; Message = "Capture or insertion failed. $(@($failure)[-1])" }
    }
    if ($attempt[0] -match 'live insertion: false') {
        return @{ Code = 1; Message = 'Live insertion was switched off when capture started.' }
    }
    if (($attempt -match ':insertion\] Target pinned') -and ($attempt -match ':insertion\] Replacement verified')) {
        return @{ Code = 0; Message = 'SpeakAs pinned the target and verified at least one replacement.' }
    }
    return @{ Code = 2; Message = 'Capture started, but no replacement was verified.' }
}

if (($UseSudo -or $DevelopmentBuild) -and -not $Live) {
    throw '-UseSudo and -DevelopmentBuild are only for live log collection.'
}

New-Item -ItemType Directory -Path $reportDirectory -Force | Out-Null
if (-not $Live) {
    $report = Join-Path $reportDirectory "insertion-tests-$stamp-$PID.log"
    Push-Location $project
    try {
        swift test --filter LiveInsertionTests 2>&1 | Tee-Object -FilePath $report
        $result = $LASTEXITCODE
    } finally {
        Pop-Location
    }
    Write-Host "Test report: $report"
    exit $result
}

$bundle = if ($DevelopmentBuild) { 'dist/development/SpeakAs.app' } else { 'dist/SpeakAs.app' }
$executable = Get-Item (Join-Path $project "$bundle/Contents/MacOS/SpeakAs")
$running = @(Get-Process -Name SpeakAs -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -eq $executable.FullName })
if ($running.Count -ne 1) {
    throw "Open one copy of $bundle and run this again."
}
if ($running[0].StartTime -lt $executable.LastWriteTime) {
    throw "The running SpeakAs is older than the build. Copy any draft you want to keep, quit SpeakAs, and reopen $bundle."
}

$startInfo = [System.Diagnostics.ProcessStartInfo]::new('/usr/bin/log')
if ($UseSudo) {
    sudo -v
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    $startInfo.FileName = '/usr/bin/sudo'
    $startInfo.ArgumentList.Add('-n')
    $startInfo.ArgumentList.Add('/usr/bin/log')
}
foreach ($argument in @(
    'stream', '--style', 'compact', '--level', 'info', '--timeout', [string]$Seconds,
    '--process', [string]$running[0].Id, '--predicate', 'subsystem == "com.ozyjay.speakas"'
)) {
    $startInfo.ArgumentList.Add($argument)
}
$startInfo.UseShellExecute = $false
$startInfo.RedirectStandardOutput = $true
$startInfo.RedirectStandardError = $true
$report = Join-Path $reportDirectory "insertion-live-$stamp-$PID.log"

$stream = [System.Diagnostics.Process]::Start($startInfo)
$output = $stream.StandardOutput.ReadToEndAsync()
$errors = $stream.StandardError.ReadToEndAsync()
$streamStatus = 2
try {
    Write-Host "Collecting SpeakAs logs for $Seconds seconds."
    Write-Host 'Focus a disposable TextEdit document, press Control–Shift–Command–Space, and speak a short phrase. Pause for the result, then stop capture.'
    if ($stream.WaitForExit(($Seconds + 5) * 1000)) {
        $streamStatus = $stream.ExitCode
    }
} finally {
    if (-not $stream.HasExited) {
        /bin/kill -INT $stream.Id 2>$null
        if (-not $stream.WaitForExit(3000)) { $stream.Kill($true) }
    }
    $stream.WaitForExit()
    $errorText = $errors.GetAwaiter().GetResult()
    $logText = $output.GetAwaiter().GetResult()
    [System.IO.File]::WriteAllText($report, $logText + $errorText)
    $stream.Dispose()
}

Write-Host "Live report: $report"
if ($streamStatus -ne 0) {
    Write-Host "The macOS log stream did not complete. $($errorText.Trim())"
    exit 2
}
$outcome = Get-InsertionOutcome -Lines ($logText -split '\r?\n')
Write-Host $outcome.Message
exit $outcome.Code
