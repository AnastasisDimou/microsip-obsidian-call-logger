[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidateRange(1, 12)]
    [int] $Month,
    [ValidateRange(1970, 9998)]
    [int] $Year = (Get-Date).Year,
    [string] $ConfigPath,
    [string] $OutputFolder
)

$ErrorActionPreference = 'Stop'
if (-not $PSBoundParameters.ContainsKey('Month')) {
    $value = Read-Host "Month to export for $Year (1-12, e.g. 11 for November)"
    $selectedMonth = 0
    if (-not [int]::TryParse($value, [ref]$selectedMonth) -or $selectedMonth -lt 1 -or $selectedMonth -gt 12) {
        throw 'Enter a month number from 1 to 12.'
    }
    $Month = $selectedMonth
}

. (Join-Path $PSScriptRoot 'CallerLookup.ps1')
if (-not $ConfigPath) {
    $ConfigPath = Join-Path $PSScriptRoot 'config.json'
    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        $ConfigPath = Join-Path $env:USERPROFILE 'Scripts\MicroSIP\config.json'
    }
}
$config = Get-Content -Raw -LiteralPath $ConfigPath | ConvertFrom-Json
if (-not $OutputFolder) {
    if (-not [IO.Path]::IsPathRooted([string]$config.callsFolder)) {
        throw 'Set callsFolder to an absolute path in config.json, or pass -OutputFolder.'
    }
    $OutputFolder = Join-Path $config.callsFolder 'Imported'
}
$outputRoot = [IO.Path]::GetFullPath($OutputFolder)
$historyPath = Get-MicroSipCallLogPath $config
if (-not [IO.File]::Exists($historyPath)) { throw "Call history database was not found: $historyPath" }

$culture = [Globalization.CultureInfo]::InvariantCulture
$start = [datetime]::new($Year, $Month, 1, 0, 0, 0, [DateTimeKind]::Local)
$firstSecond = ([datetimeoffset]$start).ToUnixTimeSeconds()
$nextMonthSecond = ([datetimeoffset]$start.AddMonths(1)).ToUnixTimeSeconds()
$monthName = $start.ToString('yyyy-MM', $culture)
$targetPath = Join-Path $outputRoot $monthName
$calls = [MicroSipSqliteReader]::ReadMonth([IO.Path]::GetFullPath($historyPath), $firstSecond, $nextMonthSecond)
$days = @($calls | Group-Object { [datetimeoffset]::FromUnixTimeSeconds($_.Time).ToLocalTime().ToString('dd-MM-yyyy', $culture) })
$summary = [pscustomobject]@{
    Month     = $monthName
    Calls     = $calls.Count
    Days      = $days.Count
    Folder    = $targetPath
    Exported  = $false
}

if ($calls.Count -gt 0 -and $PSCmdlet.ShouldProcess($targetPath, "Export $($calls.Count) calls to daily Markdown notes")) {
    if (Test-Path -LiteralPath $targetPath) {
        throw "The month is already present at '$targetPath'. Choose another -OutputFolder for a fresh export."
    }
    $encoding = [Text.UTF8Encoding]::new($false)
    $stagingPath = Join-Path $outputRoot ('.microsip-export-' + [guid]::NewGuid().ToString('N'))
    $staging = [IO.Directory]::CreateDirectory($stagingPath)
    try {
        foreach ($day in $days) {
            $number = 0
            $entries = foreach ($call in $day.Group) {
                $number++
                $started = [datetimeoffset]::FromUnixTimeSeconds($call.Time)
                $startTime = $started.ToLocalTime().ToString('HH:mm', $culture)
                $seconds = [Math]::Max(0L, $call.Duration)
                $duration = Format-CallDuration $seconds
                $endTime = if ($seconds -gt 0) {
                    'estimated ' + $started.AddSeconds($seconds).ToLocalTime().ToString('HH:mm', $culture)
                } else { 'unknown' }
                $label = switch ($call.Type) {
                    0 { 'Outgoing to' }
                    2 { 'Unanswered caller' }
                    3 { 'Answered elsewhere' }
                    default { 'Caller' }
                }
                $fallbackName = if ($call.Type -eq 0) { 'Unknown recipient' } else { 'Unknown caller' }
                $name = Clean-MarkdownText $call.Name $fallbackName
                $phone = Clean-MarkdownText $call.Number 'Unknown number'
                $status = Clean-MarkdownText $call.Info ''
                $lines = @(
                    "# Call $number"
                    Format-CallTimingLine $startTime $endTime $duration
                    Format-CallPartyLine $label $name $phone
                    if ($status -and $status -ne 'Call Ended') { " **Status:** ``$status``" }
                    '---'
                )
                ($lines -join "`r`n`r`n") + "`r`n`r`n"
            }
            [IO.File]::WriteAllText((Join-Path $stagingPath ($day.Name + '.md')), ($entries -join ''), $encoding)
        }
        [IO.Directory]::Move($stagingPath, $targetPath)
        $summary.Exported = $true
    } finally {
        if ($staging.Exists -and $staging.FullName -eq $stagingPath -and
            $staging.Parent.FullName.TrimEnd('\', '/') -eq $outputRoot.TrimEnd('\', '/')) {
            $staging.Delete($true)
        }
    }
}
$summary
