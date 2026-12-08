# MicroSIP Call Logger for Obsidian

A small Windows PowerShell integration that appends answered incoming calls and
outgoing call attempts from MicroSIP to one Markdown note per day in an Obsidian
vault. It records call metadata.

## Main features

- Incoming answer times and outgoing dial times in 24-hour `HH:mm` format
- End timestamps and human-readable hour/minute/second durations
- Numbered `# Call N` sections with room for notes after each separator
- Monthly folders named `yyyy-MM`, containing daily files named `dd-MM-yyyy.md`
- Caller and recipient names from call ID, MicroSIP contacts, or call history
- Caller-ID parsing for plain numbers, SIP addresses, and display-name formats
- Greek `+30`, `0030`, and national-number contact matching
- UTF-8 Markdown, safe appends, automatic folder/note creation
- Hidden, non-interactive PowerShell execution and private error diagnostics

## Requirements

- Windows with MicroSIP and Windows PowerShell 5.1
- A locally accessible Obsidian vault
- Permission to run PowerShell scripts
- Optional: Obsidian's **Copy Inline Code** community plugin

## Installation

1. Create `%USERPROFILE%\Scripts\MicroSIP`.
2. Copy `LogAnsweredCall.ps1`, `CompleteAnsweredCall.ps1`,
   `CallerLookup.ps1`, and `LaunchAnsweredCall.vbs` there.
3. Copy `config.example.json` there as `config.json`.
4. Edit `callsFolder` in `config.json` to an absolute path in your vault.
   The logger creates a `yyyy-MM` folder beneath it for each month, such as
   `Calls/2026-10/06-10-2026.md`. The logger does not move earlier notes
   automatically.
5. Close MicroSIP, then run `Install-MicroSIPHook.ps1`. It backs up the INI
   before setting the call hooks. When upgrading, replace the scripts from step
   2 and rerun the installer with your existing `config.json` in place.
6. Start MicroSIP again.

Example:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install-MicroSIPHook.ps1
```

## MicroSIP configuration

The installer edits `%APPDATA%\MicroSIP\MicroSIP.ini`. `cmdCallAnswer` starts
an incoming entry when the user answers, and `cmdOutgoingCall` starts an
outgoing entry when the user dials. `cmdCallEnd` and `cmdCallBusy` finish the
matching entry. The hooks pass the remote party's details through a Windows
Script Host bridge that starts PowerShell invisibly and non-interactively.
Portable installations can pass a different INI:

```powershell
.\Install-MicroSIPHook.ps1 -MicroSipIni 'D:\Apps\MicroSIP\MicroSIP.ini'
```

The official [MicroSIP documentation](https://www.microsip.org/help) states
that `cmdCallAnswer` runs when the user answers an incoming call and receives
caller ID as a parameter.

## Obsidian configuration

Set `callsFolder` in the private `config.json`, for example:

```json
{
  "callsFolder": "C:\\Users\\YOUR_WINDOWS_USER\\Documents\\YOUR_VAULT\\Calls",
  "contactsFile": "%APPDATA%\\MicroSIP\\Contacts.xml",
  "callLogFile": "%APPDATA%\\MicroSIP\\call_log.db"
}
```

For a copy button beside every name and number, open **Settings → Community plugins →
Browse**, find **Copy Inline Code**, install it, and enable it. The logger
writes names and numbers as separate inline-code values, so either can be copied
individually.

## Contact-name lookup

The logger prefers a usable name in MicroSIP's caller-ID argument. Otherwise,
it checks the `number`, `phone`, and `mobile` fields in `Contacts.xml`, followed
by the matching recent entry in MicroSIP's `call_log.db`. The call-history
lookup is read-only and is retried when the call ends, after MicroSIP has
finished updating the record.
International Greek `+30`/`0030` forms are matched to 10-digit national forms.
Short workplace extensions are compared exactly. With no name match, the entry
uses `Unknown caller` or `Unknown recipient`.

## Daily-note format

```markdown
# Call 1

**09:42 → 09:57 - 15 min 8 sec**

 **Caller:** `John Smith` · **Phone:** `+30 210 123 4567`

---

# Call 2

**11:17 → 11:20 - 3 min 19 sec**

 **Outgoing to:** `Unknown recipient` · **Phone:** `6941234567`

---
```

Names and numbers remain useful for copying, and entries are appended in
recording order without replacing unrelated note content. Text added after a
call's `---` separator is left untouched. While a call is active, its end time
and duration display as `in progress`. Outgoing duration measures elapsed time
from dialing to the end of the attempt, including ringing.
Private state files let the end event update only the matching call; internal
identifiers are never written to the Markdown note.

If MicroSIP omits the number from a completion hook, the logger can complete a
sole active entry. If several calls are active, it needs the number to find the
matching entry.

## Configuration options

`config.json` supports:

- `callsFolder` (required): absolute parent folder for monthly folders of daily notes
- `contactsFile` (optional): MicroSIP XML contacts path; environment variables
  such as `%APPDATA%` are expanded
- `callLogFile` (optional): MicroSIP call-history database path; defaults to
  `%APPDATA%\MicroSIP\call_log.db`

## Export one month of call history

1. Download and extract [MicroSIP Monthly Export for Windows](https://github.com/AnastasisDimou/microsip-obsidian-call-logger/releases/download/month-export-v1.1.0/MicroSIP-Monthly-Export.zip).
2. Double-click `Run-MicroSIPMonthExport.cmd` in the extracted folder.
3. Enter a month number and press Enter. For example, `11` selects November
   of the current year.
4. Open the `File` shown in the summary. It contains the month's exported
   calls in chronological order, with a date on each numbered entry.

The exporter reads `%APPDATA%\MicroSIP\call_log.db` by default. It writes one
`yyyy-MM.md` file beside the launcher. If the logger already has a configured
`callsFolder`, the exporter writes to its `Imported` folder instead. Existing
exports are preserved.

To run from PowerShell, open the extracted folder or the repository and run
the following command.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Import-MicroSIPMonth.ps1
```

Use `-Month` and `-Year` to select a month directly. Add `-WhatIf` to preview
the call count and destination without writing the file.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Import-MicroSIPMonth.ps1 -Month 11 -Year 2026 -WhatIf
```

For portable MicroSIP, put a `config.json` with the full `callLogFile` path
beside the script or pass its path via `-ConfigPath`. Use `-OutputFolder` to
choose another export location.

The export includes incoming calls answered on this MicroSIP installation and
outgoing attempts retained in MicroSIP's history for the selected local calendar
month. It skips missed calls, declined incoming calls, and calls answered
elsewhere. The file uses the same numbered call sections as the live logger.

The history stores one timestamp and connected duration. The exporter labels
the end time as `estimated` when it can add a positive duration to the stored
timestamp, and uses `unknown` when the stored duration is zero.

## Testing

Run the isolated test suite; it uses temporary files and does not touch your
vault or MicroSIP configuration:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Test-Logger.ps1
```

Then answer one controlled incoming call, hang up, and confirm today's entry
contains the answer time, end time, and duration.
Place an outgoing call and verify the `Outgoing to` entry after hanging up.
Let one incoming call go unanswered and confirm the note stays the same.
Real caller-ID formatting depends on the PBX/provider, so test number-only,
named, international, and contact-resolved calls relevant to your environment.

## Troubleshooting

- No note: confirm `config.json` is beside the logger and `callsFolder` exists
  or its parent is available (including OneDrive).
- No event: restart MicroSIP after changing its INI and confirm the active INI.
- Wrong/missing name: inspect the non-sensitive shape of caller ID and confirm
  the number appears in `Contacts.xml`.
- Write failure: inspect `%USERPROFILE%\Scripts\MicroSIP\logs\errors.log`.
- Script policy error: retain the installer's `-ExecutionPolicy Bypass` command.

## Privacy considerations

Daily notes contain names, numbers, and timestamps and may be sensitive.
Follow workplace privacy and retention rules. The project records no audio.
Never commit `config.json`, contact files, vault data, call logs, diagnostics,
SIP credentials, or a live `MicroSIP.ini`; the included `.gitignore` excludes
common local artifacts.

## Known limitations

- The logger is designed for one active call at a time when MicroSIP omits the
  number from its completion hooks.
- Provider/PBX-specific caller-ID formats may need parser adjustments.
- Greek national/international normalization is included; other national plans
  are not inferred.
- The logger relies on MicroSIP emitting each start hook once per call.
- Copy controls require the third-party Obsidian plugin.

## Uninstallation

Close MicroSIP. Restore the timestamped `MicroSIP.ini.backup-*` file created by
the installer, or clear `cmdCallAnswer`, `cmdOutgoingCall`, `cmdCallEnd`, and
`cmdCallBusy` in the active INI. Then remove
`%USERPROFILE%\Scripts\MicroSIP`. Existing Markdown notes are not deleted.

## License

[MIT](LICENSE)
