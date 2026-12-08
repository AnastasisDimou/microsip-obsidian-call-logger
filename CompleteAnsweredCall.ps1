[CmdletBinding()]
param(
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)]
    [string[]] $CallerId
)

$ErrorActionPreference = 'Stop'
$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$configPath = Join-Path $scriptRoot 'config.json'
$stateDirectory = Join-Path $scriptRoot 'state'
$logDirectory = Join-Path $scriptRoot 'logs'
$errorLog = Join-Path $logDirectory 'errors.log'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-DiagnosticError {
    param([string] $Message)
    try {
        [System.IO.Directory]::CreateDirectory($logDirectory) | Out-Null
        $line = '{0:yyyy-MM-dd HH:mm:ss} {1}{2}' -f (Get-Date), $Message, [Environment]::NewLine
        [System.IO.File]::AppendAllText($errorLog, $line, $utf8NoBom)
    } catch {}
}

function Get-NumberKeys {
    param([string] $Number)
    $digits = $Number -replace '\D', ''
    if (-not $digits) { return @() }
    $keys = [System.Collections.Generic.List[string]]::new()
    $keys.Add($digits)
    if ($digits.StartsWith('0030') -and $digits.Length -eq 14) {
        $keys.Add($digits.Substring(4))
    } elseif ($digits.StartsWith('30') -and $digits.Length -eq 12) {
        $keys.Add($digits.Substring(2))
    } elseif ($digits.Length -eq 10) {
        $keys.Add('30' + $digits)
        $keys.Add('0030' + $digits)
    }
    return @($keys | Select-Object -Unique)
}

. (Join-Path $scriptRoot 'CallerLookup.ps1')

function Find-CallEndCandidates {
    param([string[]] $EndKeys)
    if (-not (Test-Path -LiteralPath $stateDirectory)) { return }
    foreach ($file in Get-ChildItem -LiteralPath $stateDirectory -Filter '*.json' -File) {
        try {
            $state = [System.IO.File]::ReadAllText($file.FullName, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            $matches = $EndKeys.Count -eq 0 -or
                @($state.numberKeys | Where-Object { $EndKeys -contains [string]$_ }).Count -gt 0
            if ($matches) {
                [pscustomobject]@{
                    File  = $file.FullName
                    State = $state
                    Start = [datetimeoffset]::Parse([string]$state.startedAt, [Globalization.CultureInfo]::InvariantCulture)
                }
            }
        } catch {
            Write-DiagnosticError "Could not read call state '$($file.Name)': $($_.Exception.Message)"
        }
    }
}

$noteLock = $null
try {
    $endedAt = [datetimeoffset]::Now
    $rawCallerId = ($CallerId -join ' ').Trim()
    if (-not $rawCallerId) {
        $rawCallerId = [Environment]::GetEnvironmentVariable('MICROSIP_CALLER_ID', 'Process')
    }
    $endKeys = @(Get-NumberKeys $rawCallerId)

    $deadline = $endedAt.AddSeconds(2)
    while ($true) {
        $noteLock = Lock-CallNotes
        $candidates = @(Find-CallEndCandidates $endKeys)
        if ($candidates.Count -gt 0) { break }
        if ($endKeys.Count -eq 0 -or [datetimeoffset]::Now -ge $deadline) { return }

        # A quick hang-up or busy response can launch this script before the
        # outgoing hook has persisted the entry. Let the start hook acquire the lock.
        $noteLock.ReleaseMutex()
        $noteLock.Dispose()
        $noteLock = $null
        Start-Sleep -Milliseconds 100
    }
    if ($candidates.Count -gt 1 -and $endKeys.Count -eq 0) {
        throw 'MicroSIP omitted the caller number and more than one active call state exists; refusing an ambiguous update.'
    }
    $match = $candidates | Sort-Object Start -Descending | Select-Object -First 1

    $seconds = [int][Math]::Max(0, [Math]::Floor(($endedAt - $match.Start).TotalSeconds))
    $duration = Format-CallDuration $seconds
    $endTime = $endedAt.ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture)
    $middleDot = [char]0x00B7
    $marker = "<!-- microsip-call:$($match.State.id) -->"
    $pendingLine = [string]$match.State.pendingLine
    $originalCallerLine = [string]$match.State.callerLine
    $callerLine = $originalCallerLine
    $callerName = [string]$match.State.callerName
    $resolvedName = ''
    if ($callerName -in @('Unknown caller', 'Unknown recipient')) {
        $config = $null
        if (Test-Path -LiteralPath $configPath) {
            $config = Get-Content -Raw -LiteralPath $configPath | ConvertFrom-Json
        }
        $resolvedName = Find-RecentCallLogName ([string]$match.State.number) (Get-MicroSipCallLogPath $config) $match.Start
        if ($resolvedName) { $callerName = $resolvedName }
    }
    if ($resolvedName -or -not $callerLine) {
        $partyLabel = if ($match.State.partyLabel) { $match.State.partyLabel } else { 'Caller' }
        $indent = if ([int]$match.State.formatVersion -ge 2) { ' ' } else { '  ' }
        $callerLine = Format-CallPartyLine $partyLabel $callerName $match.State.number $indent
    }
    if ([int]$match.State.formatVersion -ge 2) {
        $completed = Format-CallTimingLine $match.State.startTime $endTime $duration
    } else {
        $completed = "- **Answered:** $($match.State.startTime) $middleDot **Ended:** $endTime $middleDot **Duration:** $duration  "
    }

    $notePath = [string]$match.State.notePath
    if (-not [System.IO.File]::Exists($notePath)) { throw "Daily note is missing: $notePath" }
    $lines = [System.IO.File]::ReadAllLines($notePath, [System.Text.Encoding]::UTF8)
    $lineList = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $lines) { $lineList.Add($line) }
    $found = $false
    for ($i = $lineList.Count - 1; $i -ge 0; $i--) {
        # The heading distinguishes pending calls that began in the same minute.
        # Marker matching supports calls that began on an older script version.
        $matchesHeading = -not $match.State.callHeading -or
            ($i -ge 2 -and $lineList[$i - 2] -eq $match.State.callHeading)
        if (($matchesHeading -and $pendingLine -and $lineList[$i] -eq $pendingLine) -or $lineList[$i].Contains($marker)) {
            $lineList[$i] = $completed
            $callerIndex = -1
            $lastNearbyLine = [Math]::Min($lineList.Count - 1, $i + 4)
            for ($j = $i + 1; $j -le $lastNearbyLine; $j++) {
                if (($originalCallerLine -and $lineList[$j] -eq $originalCallerLine) -or $lineList[$j] -eq $callerLine) {
                    $callerIndex = $j
                    break
                }
            }
            if ($callerIndex -ge 0) {
                $lineList[$callerIndex] = $callerLine
            } elseif ([int]$match.State.formatVersion -lt 2) {
                # Compatibility for state created by the older list format.
                $lineList.Insert($i + 1, $callerLine)
            }
            $found = $true
            break
        }
    }
    if (-not $found) { throw "Pending call entry was not found in the daily note." }

    [System.IO.File]::WriteAllLines($notePath, $lineList.ToArray(), $utf8NoBom)
    Remove-Item -LiteralPath $match.File -Force
} catch {
    Write-DiagnosticError $_.Exception.Message
    exit 1
} finally {
    if ($noteLock) {
        $noteLock.ReleaseMutex()
        $noteLock.Dispose()
    }
}
