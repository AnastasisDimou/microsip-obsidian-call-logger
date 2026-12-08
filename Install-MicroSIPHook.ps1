[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $MicroSipIni = "$env:APPDATA\MicroSIP\MicroSIP.ini",
    [string] $ScriptPath = "$env:USERPROFILE\Scripts\MicroSIP\LogAnsweredCall.ps1",
    [string] $LauncherPath = "$env:USERPROFILE\Scripts\MicroSIP\LaunchAnsweredCall.vbs"
)

$ErrorActionPreference = 'Stop'
$MicroSipIni = [System.IO.Path]::GetFullPath($MicroSipIni)
$ScriptPath = [System.IO.Path]::GetFullPath($ScriptPath)
$LauncherPath = [System.IO.Path]::GetFullPath($LauncherPath)
if (-not (Test-Path -LiteralPath $MicroSipIni)) { throw "MicroSIP INI not found: $MicroSipIni" }
if (-not (Test-Path -LiteralPath $ScriptPath)) { throw "Logger script not found: $ScriptPath" }
if (-not (Test-Path -LiteralPath $LauncherPath)) { throw "Launcher not found: $LauncherPath" }
$completionScript = Join-Path (Split-Path -Parent $ScriptPath) 'CompleteAnsweredCall.ps1'
if (-not (Test-Path -LiteralPath $completionScript)) { throw "Completion script not found: $completionScript" }
$lookupScript = Join-Path (Split-Path -Parent $ScriptPath) 'CallerLookup.ps1'
if (-not (Test-Path -LiteralPath $lookupScript)) { throw "Caller lookup script not found: $lookupScript" }

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$backup = "$MicroSipIni.backup-$stamp"
$wscript = "$env:SystemRoot\System32\wscript.exe"
$command = "$wscript //B //NoLogo `"$LauncherPath`""
$hooks = [ordered]@{
    cmdCallAnswer   = "$command answer"
    cmdOutgoingCall = "$command outgoing"
    cmdCallEnd      = "$command end"
    cmdCallBusy     = "$command end"
}

if ($PSCmdlet.ShouldProcess($MicroSipIni, "Back up to $backup and configure incoming and outgoing call hooks")) {
    Copy-Item -LiteralPath $MicroSipIni -Destination $backup
    $bytes = [System.IO.File]::ReadAllBytes($MicroSipIni)
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        $iniEncoding = [System.Text.Encoding]::Unicode
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) {
        $iniEncoding = [System.Text.Encoding]::BigEndianUnicode
    } elseif ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $iniEncoding = [System.Text.UTF8Encoding]::new($true)
    } else {
        $iniEncoding = [System.Text.Encoding]::Default
    }
    $lines = [System.Collections.Generic.List[string]]::new([System.IO.File]::ReadAllLines($MicroSipIni))
    $settingsStart = $lines.FindIndex({ param($line) $line -match '^\s*\[Settings\]\s*$' })
    if ($settingsStart -lt 0) {
        $settingsStart = $lines.Count
        $lines.Add('[Settings]')
    }
    $seen = @{}
    for ($i = $settingsStart + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*\[') { break }
        if ($lines[$i] -match '^\s*(?<key>\w+)\s*=' -and $hooks.Contains($Matches.key)) {
            $key = $Matches.key
            $lines[$i] = $key + '="' + $hooks[$key] + '"'
            $seen[$key] = $true
        }
    }
    foreach ($key in $hooks.Keys) {
        if (-not $seen.ContainsKey($key)) {
            $lines.Insert($i, $key + '="' + $hooks[$key] + '"')
            $i++
        }
    }
    [System.IO.File]::WriteAllLines($MicroSipIni, $lines.ToArray(), $iniEncoding)
    Write-Output "Configured: $MicroSipIni"
    Write-Output "Backup: $backup"
}
