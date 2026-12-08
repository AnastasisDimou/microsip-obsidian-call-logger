[CmdletBinding()]
param([string] $ScriptPath)

$ErrorActionPreference = 'Stop'
if (-not $ScriptPath) { $ScriptPath = Join-Path $PSScriptRoot 'LogAnsweredCall.ps1' }
$sandbox = Join-Path ([System.IO.Path]::GetTempPath()) ('microsip-call-logger-' + [guid]::NewGuid())
$statePath = Join-Path $sandbox 'state'

function Wait-CallState {
    param([string] $Number)
    $deadline = (Get-Date).AddSeconds(5)
    do {
        foreach ($file in Get-ChildItem -LiteralPath $statePath -Filter '*.json' -File) {
            $state = Get-Content -Raw -LiteralPath $file.FullName | ConvertFrom-Json -ErrorAction SilentlyContinue
            if ($state.number -eq $Number) { return $file }
        }
        Start-Sleep -Milliseconds 50
    } while ((Get-Date) -lt $deadline)
    throw "The launcher did not create state for $Number."
}

New-Item -ItemType Directory -Path $sandbox | Out-Null
try {
    Copy-Item -LiteralPath $ScriptPath -Destination $sandbox
    Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $ScriptPath) 'LaunchAnsweredCall.vbs') -Destination $sandbox
    Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $ScriptPath) 'CompleteAnsweredCall.ps1') -Destination $sandbox
    Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $ScriptPath) 'CallerLookup.ps1') -Destination $sandbox
    $launcher = Join-Path $sandbox 'LaunchAnsweredCall.vbs'
    $wscript = "$env:SystemRoot\System32\wscript.exe"
    $ini = Join-Path $sandbox 'MicroSIP.ini'
    $originalIni = @('[Settings]', 'cmdCallAnswer="old hook"', '[Account1]', 'label=Test')
    [System.IO.File]::WriteAllLines($ini, $originalIni)
    & (Join-Path $PSScriptRoot 'Install-MicroSIPHook.ps1') -MicroSipIni $ini `
        -ScriptPath (Join-Path $sandbox 'LogAnsweredCall.ps1') -LauncherPath $launcher | Out-Null
    $expectedIni = @(
        '[Settings]'
        "cmdCallAnswer=`"$wscript //B //NoLogo `"$launcher`" answer`""
        "cmdOutgoingCall=`"$wscript //B //NoLogo `"$launcher`" outgoing`""
        "cmdCallEnd=`"$wscript //B //NoLogo `"$launcher`" end`""
        "cmdCallBusy=`"$wscript //B //NoLogo `"$launcher`" end`""
        '[Account1]'
        'label=Test'
    )
    if ((Get-Content -Raw -LiteralPath $ini).TrimEnd() -ne ($expectedIni -join [Environment]::NewLine)) {
        throw 'Installer did not configure the call hooks under [Settings].'
    }
    @"
{
  "callsFolder": "$($sandbox.Replace('\','\\'))\\Calls",
  "contactsFile": "$($sandbox.Replace('\','\\'))\\Contacts.xml",
  "callLogFile": "$($sandbox.Replace('\','\\'))\\call_log.db"
}
"@ | Set-Content -LiteralPath (Join-Path $sandbox 'config.json') -Encoding utf8
    $greekName = -join (@(0x039C,0x03B1,0x03C1,0x03AF,0x03B1,0x20,0x0393,0x03B5,0x03C9,0x03C1,0x03B3,0x03AF,0x03BF,0x03C5) | ForEach-Object { [char]$_ })
    ('<?xml version="1.0" encoding="UTF-8"?><contacts><contact name="' + $greekName + '" number="+30 210 123 4567"/></contacts>') |
        Set-Content -LiteralPath (Join-Path $sandbox 'Contacts.xml') -Encoding utf8

    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class TestSqliteWriter
{
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_open_v2(IntPtr filename, out IntPtr db, int flags, IntPtr vfs);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_exec(IntPtr db, IntPtr sql, IntPtr callback, IntPtr argument, IntPtr error);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_close(IntPtr db);

    private static IntPtr Utf8(string value)
    {
        byte[] bytes = Encoding.UTF8.GetBytes(value + "\0");
        IntPtr pointer = Marshal.AllocHGlobal(bytes.Length);
        Marshal.Copy(bytes, 0, pointer, bytes.Length);
        return pointer;
    }

    public static void Execute(string path, string sql)
    {
        IntPtr db = IntPtr.Zero;
        IntPtr pathPointer = Utf8(path);
        IntPtr sqlPointer = IntPtr.Zero;
        try {
            if (sqlite3_open_v2(pathPointer, out db, 6, IntPtr.Zero) != 0)
                throw new InvalidOperationException("Could not create the SQLite test fixture.");
            sqlPointer = Utf8(sql);
            if (sqlite3_exec(db, sqlPointer, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero) != 0)
                throw new InvalidOperationException("Could not populate the SQLite test fixture.");
        }
        finally {
            if (db != IntPtr.Zero) sqlite3_close(db);
            if (sqlPointer != IntPtr.Zero) Marshal.FreeHGlobal(sqlPointer);
            Marshal.FreeHGlobal(pathPointer);
        }
    }
}
'@
    $callLogPath = Join-Path $sandbox 'call_log.db'
    $nowEpoch = [datetimeoffset]::Now.ToUnixTimeSeconds()
    [TestSqliteWriter]::Execute($callLogPath, @"
CREATE TABLE call_log (id INTEGER PRIMARY KEY AUTOINCREMENT, callId TEXT NOT NULL, number TEXT NOT NULL, name TEXT NOT NULL, type INTEGER, time INTEGER, duration INTEGER, info TEXT NOT NULL);
INSERT INTO call_log (callId, number, name, type, time, duration, info) VALUES ('test-1', '6941234567', 'Call Log Person', 1, $nowEpoch, 0, 'Call Ended');
"@)

    & (Join-Path $sandbox 'LogAnsweredCall.ps1') '"John Smith" <sip:+302101112222@example.invalid>'
    & (Join-Path $sandbox 'LogAnsweredCall.ps1') '+30 210 123 4567'
    & (Join-Path $sandbox 'LogAnsweredCall.ps1') 'sip:6941234567@example.invalid'
    # Keep the wrapper test as the sole active call so it exercises the
    # caller-number-omitted cmdCallEnd fallback without ambiguity.
    Get-ChildItem -LiteralPath $statePath -Filter '*.json' -File | Remove-Item -Force
    & $wscript //B //NoLogo $launcher answer '+302109998888'
    $wrapperStateFile = Wait-CallState '+302109998888'

    $month = (Get-Date).ToString('yyyy-MM', [Globalization.CultureInfo]::InvariantCulture)
    $date = (Get-Date).ToString('dd-MM-yyyy', [Globalization.CultureInfo]::InvariantCulture)
    $monthPath = Join-Path (Join-Path $sandbox 'Calls') $month
    $notePath = Join-Path $monthPath ($date + '.md')
    if (-not [System.IO.File]::Exists($notePath)) {
        throw "Daily note was not created in the monthly folder: $notePath"
    }
    $note = Get-Item -LiteralPath $notePath
    $wrapperState = [System.IO.File]::ReadAllText($wrapperStateFile.FullName, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    $wrapperState.startedAt = [datetimeoffset]::Now.AddSeconds(-3666).ToString('o')
    [System.IO.File]::WriteAllText(
        $wrapperStateFile.FullName,
        ($wrapperState | ConvertTo-Json -Depth 3),
        [System.Text.UTF8Encoding]::new($false)
    )
    $wrapperEpoch = ([datetimeoffset]::Parse([string]$wrapperState.startedAt)).ToUnixTimeSeconds()
    [TestSqliteWriter]::Execute($callLogPath, "INSERT INTO call_log (callId, number, name, type, time, duration, info) VALUES ('test-2', '+302109998888', 'Wrapper Person', 1, $wrapperEpoch, 0, 'Call Ended');")
    # MicroSIP 3.22.12 may omit the caller number from cmdCallEnd. With one
    # active answered call, the completion script must still finish it.
    & $wscript //B //NoLogo $launcher end
    $deadline = (Get-Date).AddSeconds(5)
    do {
        $text = [System.IO.File]::ReadAllText($note.FullName, [System.Text.Encoding]::UTF8)
        if ($text -match ' - 1 hr 1 min \d+ sec\*\*') { break }
        Start-Sleep -Milliseconds 50
    } while ((Get-Date) -lt $deadline)
    $arrow = [char]0x2192
    $middleDot = [char]0x00B7
    foreach ($pattern in @(
        "# Call 1",
        "# Call 2",
        "# Call 3",
        "# Call 4",
        " **Caller:** ``John Smith`` $middleDot **Phone:** ``+302101112222``",
        " **Caller:** ``$greekName`` $middleDot **Phone:** ``+30 210 123 4567``",
        " **Caller:** ``Call Log Person`` $middleDot **Phone:** ``6941234567``",
        " **Caller:** ``Wrapper Person`` $middleDot **Phone:** ``+302109998888``"
    )) {
        if (-not $text.Contains($pattern)) { throw "Expected output not found: $pattern" }
    }
    if ($text -match '(?m)^## Call \d+\s*$') {
        throw 'A call heading used two hash characters instead of one.'
    }
    $completedPattern = '(?s)# Call 4\r?\n\r?\n\*\*\d{2}:\d{2} ' +
        [regex]::Escape([string]$arrow) +
        ' \d{2}:\d{2} - 1 hr 1 min \d+ sec\*\*\r?\n\r?\n \*\*Caller:\*\* `Wrapper Person` ' +
        [regex]::Escape([string]$middleDot) +
        ' \*\*Phone:\*\* `\+302109998888`\r?\n\r?\n---'
    if ($text -notmatch $completedPattern) {
        throw 'Completed call did not use the requested numbered-section layout and human-readable duration.'
    }
    if ($text -match 'Transferred:') {
        throw 'Transfer logging was not removed.'
    }
    if ($text -match '<!-- microsip-call:') {
        throw 'An internal call-matching marker leaked into Markdown.'
    }
    [System.IO.File]::AppendAllText(
        $note.FullName,
        'User note with no final line break',
        [System.Text.UTF8Encoding]::new($false)
    )
    & (Join-Path $sandbox 'LogAnsweredCall.ps1') '2105550123'
    $text = [System.IO.File]::ReadAllText($note.FullName, [System.Text.Encoding]::UTF8)
    if ($text -notmatch 'User note with no final line break\r?\n\r?\n# Call 5(?:\r?\n)') {
        throw 'A new call was not separated from user-written text by a blank line.'
    }
    $callerLines = @($text -split '\r?\n' | Where-Object { $_ -match '^ \*\*Caller:\*\*' })
    foreach ($callerLine in $callerLines) {
        if (-not $text.Contains($callerLine + [Environment]::NewLine + [Environment]::NewLine)) {
            throw 'A call entry was not followed by a blank line.'
        }
    }

    & $wscript //B //NoLogo $launcher outgoing '+302108880123'
    $outgoingStateFile = Wait-CallState '+302108880123'

    $complete = Join-Path $sandbox 'CompleteAnsweredCall.ps1'
    $before = [System.IO.File]::ReadAllText($note.FullName)
    & $complete '2108885555'
    if ([System.IO.File]::ReadAllText($note.FullName) -ne $before) {
        throw 'An unmatched end event modified the daily note.'
    }
    & $complete '2105550123'
    $text = [System.IO.File]::ReadAllText($note.FullName)
    if ($text -notmatch '(?s)# Call 5\r?\n\r?\n\*\*\d{2}:\d{2} . \d{2}:\d{2} - .*?# Call 6\r?\n\r?\n\*\*\d{2}:\d{2} . in progress - in progress\*\*') {
        throw 'Ending the incoming call did not leave the outgoing call pending.'
    }

    $outgoingState = Get-Content -Raw -LiteralPath $outgoingStateFile.FullName | ConvertFrom-Json
    $outgoingEpoch = ([datetimeoffset]::Parse([string]$outgoingState.startedAt)).ToUnixTimeSeconds()
    [TestSqliteWriter]::Execute($callLogPath, "INSERT INTO call_log (callId, number, name, type, time, duration, info) VALUES ('test-3', '+302108880123', 'Outgoing Person', 0, $outgoingEpoch, 0, 'Busy');")
    & $complete '2108880123'
    $text = [System.IO.File]::ReadAllText($note.FullName)
    if ($text -notmatch '(?s)# Call 6\r?\n\r?\n\*\*\d{2}:\d{2} . \d{2}:\d{2} - \d+ sec\*\*' -or
        -not $text.Contains(" **Outgoing to:** ``Outgoing Person`` $middleDot **Phone:** ``+302108880123``") -or
        (Test-Path -LiteralPath $outgoingStateFile.FullName)) {
        throw 'The outgoing attempt did not finish with its recipient name and duration.'
    }

    # Simulate the completion hook reaching the logger before the outgoing hook.
    & $wscript //B //NoLogo $launcher end '4107'
    & $wscript //B //NoLogo $launcher outgoing '4107'
    $deadline = (Get-Date).AddSeconds(5)
    do {
        $text = [System.IO.File]::ReadAllText($note.FullName)
        if ($text -match '(?s)# Call 7\r?\n\r?\n\*\*\d{2}:\d{2} . \d{2}:\d{2} - \d+ sec\*\*') { break }
        Start-Sleep -Milliseconds 50
    } while ((Get-Date) -lt $deadline)
    if ($text -notmatch '(?s)# Call 7\r?\n\r?\n\*\*\d{2}:\d{2} . \d{2}:\d{2} - \d+ sec\*\*') {
        throw 'A fast end event left an outgoing attempt pending.'
    }

    $monthStart = [datetimeoffset]([datetime]::new(2024, 11, 1, 0, 0, 0, [DateTimeKind]::Local))
    $first = $monthStart.ToUnixTimeSeconds()
    $last = $monthStart.AddMonths(1).ToUnixTimeSeconds()
    [TestSqliteWriter]::Execute($callLogPath, @"
INSERT INTO call_log (callId, number, name, type, time, duration, info) VALUES
    ('before', '100', 'Before month', 1, $($first - 1), 0, 'Call Ended'),
    ('first', '101', 'First caller', 1, $first, 125, 'Call Ended'),
    ('outgoing', '102', '$greekName', 0, $($first + 60), 0, 'Busy'),
    ('cross-midnight', '107', 'Late call', 0, $($last - 10), 15, 'Call Ended'),
    ('missed', '103', 'Missed call', 2, $($last - 1), 0, 'Missed Call'),
    ('declined', '108', 'Declined caller', 2, $($last - 1), 0, 'Declined'),
    ('elsewhere', '104', 'Elsewhere', 3, $($last - 1), 0, 'Answered Elsewhere'),
    ('after', '105', 'After month', 0, $last, 0, 'Call Ended');
WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 100)
INSERT INTO call_log (callId, number, name, type, time, duration, info)
    SELECT 'repeat' || i, '106', 'Repeated caller', 1, $first + 120 + i, 0, 'Call Ended' FROM n;
"@)
    $exportScript = Join-Path $PSScriptRoot 'Import-MicroSIPMonth.ps1'
    $exportOptions = @{ Month = 11; Year = 2024; ConfigPath = (Join-Path $sandbox 'config.json') }
    $preview = & $exportScript @exportOptions -WhatIf
    if ($preview.Calls -ne 103 -or $preview.Days -ne 2 -or (Test-Path -LiteralPath $preview.File)) {
        throw 'Month preview did not count the answered and outgoing calls without writing.'
    }
    $export = & $exportScript @exportOptions
    $files = @(Get-ChildItem -LiteralPath (Split-Path -Parent $export.File))
    $report = [IO.File]::ReadAllText($export.File)
    if (-not $export.Exported -or $files.Count -ne 1 -or $files[0].Name -ne '2024-11.md' -or
        [regex]::Matches($report, '(?m)^# Call \d+\r?$').Count -ne 103 -or
        $report -notmatch '(?m)^# Call 103\r?$' -or
        -not $report.Contains("**01-11-2024 00:00 $arrow estimated 00:02 - 2 min 5 sec**") -or
        -not $report.Contains("**Outgoing to:** ``$greekName``") -or
        $report.Contains('`Missed call`') -or $report.Contains('`Declined caller`') -or $report.Contains('`Elsewhere`') -or
        -not $report.Contains("**30-11-2024 23:59 $arrow estimated 01-12-2024 00:00 - 15 sec**") -or
        -not $report.Contains("**01-11-2024 00:01 $arrow unknown - 0 sec**")) {
        throw 'The monthly export did not keep only answered incoming calls and outgoing calls.'
    }
    try {
        & $exportScript @exportOptions | Out-Null
        throw 'The exporter should reject an existing month file.'
    } catch {
        if ($_.Exception.Message -notlike 'The month is already present at*') { throw }
    }

    $standalone = Join-Path $sandbox 'Standalone Export'
    $profilePath = $env:USERPROFILE
    $appDataPath = $env:APPDATA
    try {
        $env:USERPROFILE = $sandbox
        $env:APPDATA = Join-Path $sandbox 'AppData'
        $defaultHistoryFolder = Join-Path $env:APPDATA 'MicroSIP'
        [IO.Directory]::CreateDirectory($defaultHistoryFolder) | Out-Null
        [IO.Directory]::CreateDirectory($standalone) | Out-Null
        Copy-Item -LiteralPath $callLogPath -Destination $defaultHistoryFolder
        Copy-Item -LiteralPath $exportScript, (Join-Path $PSScriptRoot 'CallerLookup.ps1'),
            (Join-Path $PSScriptRoot 'Run-MicroSIPMonthExport.cmd') -Destination $standalone
        '' | & (Join-Path $standalone 'Run-MicroSIPMonthExport.cmd') -Month 11 -Year 2024 | Out-Null
        if ($LASTEXITCODE -ne 0 -or [IO.File]::ReadAllText((Join-Path $standalone '2024-11.md')) -ne $report) {
            throw 'The standalone launcher did not export the month without a logger configuration.'
        }
    } finally {
        $env:USERPROFILE = $profilePath
        $env:APPDATA = $appDataPath
    }
    Write-Output 'All logger tests passed.'
} finally {
    Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue
}
