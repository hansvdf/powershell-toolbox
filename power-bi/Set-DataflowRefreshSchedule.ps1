<#
.SYNOPSIS
Sets the scheduled refresh of Power BI dataflows in a workspace.

.DESCRIPTION
Gives one or more dataflows in a Power BI workspace the same refresh
schedule: the days, the times and the time zone you choose. The schedule
is enabled. The dataflows are looked up by name, and every name must
match exactly one dataflow in the workspace; otherwise nothing is
changed.

When a dataflow fails, a warning shows why, the other dataflows are
still updated, and the script ends with an error that lists the failed
dataflows. Unlike semantic models,
the Power BI API can't read a dataflow's schedule back, so the result is
not verified; check it in the Power BI service if needed.

Outputs one row per dataflow with its name, ID and result. Use -WhatIf to
see which dataflows would be changed, without changing anything.

Requires PowerShell 7 and version 1.3.84 or later of the
MicrosoftPowerBIMgmt.Profile module:
    Install-Module MicrosoftPowerBIMgmt.Profile -Scope CurrentUser -Force
Older versions of the module can no longer sign in, and in Windows
PowerShell 5.1 sign-in fails with a 'window_handle_required' error.

You're asked to sign in once per PowerShell session. You need permission
to change the dataflows in the workspace. If an update fails with
403 Forbidden, ask the dataflow's owner to run the script for it,
rather than taking the dataflow over: taking over can require entering
its data source credentials again.

.PARAMETER WorkspaceId
The ID of the Power BI workspace: the GUID after /groups/ in the
workspace's URL in the Power BI service.

.PARAMETER DataflowName
The names of the dataflows to update, exactly as shown in the workspace.
Not case-sensitive. Pass several names separated by commas, or as a
variable holding a list, for example read from a text file with
Get-Content (see the examples). Every name gets the same schedule.

.PARAMETER Time
The times of day to refresh, as HH:mm on the hour or half hour (e.g.
'02:00', '14:30'). Power BI only allows these times.

.PARAMETER TimeZone
The time zone of -Time, as a Windows time zone ID, e.g. 'UTC', 'W. Europe
Standard Time' or 'US Mountain Standard Time' (Arizona, no daylight saving
time). Not case-sensitive.

You don't have to type the ID: after -TimeZone, press Ctrl+Space to see
all IDs, or type part of an ID or city (e.g. Brussels) and press Tab to
go through the matches. On Windows you can also leave -TimeZone out, and a window
lists all time zones to choose from.

.PARAMETER Day
The days of the week to refresh. Defaults to every day.

.EXAMPLE
PS> .\Set-DataflowRefreshSchedule.ps1 -WorkspaceId 11111111-2222-3333-4444-555555555555 -DataflowName 'Customers', 'Orders' -Time '02:00' -TimeZone 'US Mountain Standard Time'

Name      Id                                   Status
----      --                                   ------
Customers bbbbbbbb-0000-0000-0000-000000000001 Updated
Orders    bbbbbbbb-0000-0000-0000-000000000002 Updated

Refreshes the Customers and Orders dataflows every day at 02:00 Arizona
time.

.EXAMPLE
PS> .\Set-DataflowRefreshSchedule.ps1 -WorkspaceId 11111111-2222-3333-4444-555555555555 -DataflowName 'Orders' -Time '05:00' -TimeZone 'W. Europe Standard Time' -Day Monday, Tuesday, Wednesday, Thursday, Friday

Refreshes the Orders dataflow on weekdays at 05:00 Brussels time.

.EXAMPLE
PS> .\Set-DataflowRefreshSchedule.ps1 -WorkspaceId 11111111-2222-3333-4444-555555555555 -DataflowName 'Customers' -Time '02:00' -TimeZone 'UTC' -WhatIf

Shows which dataflows would be updated, without changing anything.

.EXAMPLE
PS> .\Set-DataflowRefreshSchedule.ps1 -WorkspaceId 11111111-2222-3333-4444-555555555555 -DataflowName 'Orders' -Time '02:00'

Without -TimeZone, a window lists all time zones (Windows only). Select
one and click OK; Cancel stops the script without changing anything.

.EXAMPLE
PS> $dataflows = @(
    'Data Flow - Customers'
    'Data Flow - Orders'
    'Data Flow - Invoices'
)
PS> .\Set-DataflowRefreshSchedule.ps1 -WorkspaceId 11111111-2222-3333-4444-555555555555 -DataflowName $dataflows -Time '02:00' -TimeZone 'US Mountain Standard Time'

Puts a longer list of dataflows in a variable first, one name per line.
Within @( ) no commas are needed between the lines.

.EXAMPLE
PS> $dataflows = Get-Content .\dataflows.txt
PS> .\Set-DataflowRefreshSchedule.ps1 -WorkspaceId 11111111-2222-3333-4444-555555555555 -DataflowName $dataflows -Time '02:00' -TimeZone 'UTC' -WhatIf

Reads the dataflow names from a text file (one per line) and shows which
dataflows would be updated, without changing anything.

.OUTPUTS
PSCustomObject with Name, Id and Status for each dataflow.
#>
# PowerShell 7: in Windows PowerShell 5.1 the Power BI sign-in fails (window_handle_required).
#Requires -Version 7

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ $_ -ne [guid]::Empty })]
    [guid]$WorkspaceId,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string[]]$DataflowName,

    [Parameter(Mandatory)]
    [ValidatePattern('^([01]\d|2[0-3]):(00|30)$')]
    [string[]]$Time,

    [ValidateNotNullOrEmpty()]
    [ArgumentCompleter({
        param($commandName, $parameterName, $wordToComplete)
        # Offer the Windows time zone IDs (the ones Power BI accepts) whose ID or
        # display name contains what was typed, so 'Brussels' finds 'Romance
        # Standard Time'. Ordered by UTC offset, with the display name as tooltip.
        $typed = $wordToComplete.Trim('''', '"')
        $seen = [System.Collections.Generic.HashSet[string]]::new()
        foreach ($tz in [TimeZoneInfo]::GetSystemTimeZones()) {
            $id = $null
            if ($IsWindows) { $id = $tz.Id }
            elseif (-not [TimeZoneInfo]::TryConvertIanaIdToWindowsId($tz.Id, [ref]$id)) { continue }
            $isMatch = $id.IndexOf($typed, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                $tz.DisplayName.IndexOf($typed, [StringComparison]::OrdinalIgnoreCase) -ge 0
            if ($isMatch -and $seen.Add($id)) {
                [System.Management.Automation.CompletionResult]::new("'$id'", $id, 'ParameterValue', $tz.DisplayName)
            }
        }
    })]
    [string]$TimeZone,

    [ValidateSet('Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday')]
    [string[]]$Day = @('Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday')
)

# Remember how the caller wants errors handled (e.g. -ErrorAction Stop) before
# making every error inside this script stop it.
$callerErrorAction = $ErrorActionPreference
$ErrorActionPreference = 'Stop'

# Versions before 1.3.84 can no longer sign in to Power BI.
$minimumModuleVersion = [version]'1.3.84'
$module = Get-Module -ListAvailable MicrosoftPowerBIMgmt.Profile | Sort-Object Version -Descending | Select-Object -First 1
if (-not $module) {
    throw 'The MicrosoftPowerBIMgmt.Profile module is not installed. Install it with: Install-Module MicrosoftPowerBIMgmt.Profile -Scope CurrentUser -Force'
}
if ($module.Version -lt $minimumModuleVersion) {
    throw "MicrosoftPowerBIMgmt.Profile $($module.Version) is too old to sign in; $minimumModuleVersion or later is needed. Update it with: Install-Module MicrosoftPowerBIMgmt.Profile -Scope CurrentUser -Force, then open a new PowerShell window."
}

# Power BI only accepts Windows time zone IDs. On other systems .NET lists IANA
# IDs ('Europe/Brussels'), so those are converted.
$timeZones = @(foreach ($tz in [TimeZoneInfo]::GetSystemTimeZones()) {
    $id = $null
    if ($IsWindows) { $id = $tz.Id }
    elseif (-not [TimeZoneInfo]::TryConvertIanaIdToWindowsId($tz.Id, [ref]$id)) { continue }
    [pscustomobject]@{ Id = $id; DisplayName = $tz.DisplayName }
})

if (-not $TimeZone) {
    if (-not $IsWindows) {
        throw 'Pass -TimeZone with a Windows time zone ID, e.g. ''UTC''. After -TimeZone, press Ctrl+Space to see all IDs.'
    }
    $picked = $timeZones | Out-GridView -Title 'Choose the time zone of the refresh times' -OutputMode Single
    if (-not $picked) { throw 'No time zone chosen. Nothing was changed.' }
    $TimeZone = $picked.Id
}
else {
    # -eq is not case-sensitive; use the exact spelling, which Power BI may need.
    $match = @($timeZones | Where-Object Id -eq $TimeZone | Select-Object -First 1)
    if (-not $match) {
        throw "'$TimeZone' is not a Windows time zone ID. After -TimeZone, press Ctrl+Space to see all IDs, or leave -TimeZone out to choose from a list."
    }
    $TimeZone = $match[0].Id
}

# Power BI expects capitalized day names; ValidateSet also accepts 'monday'.
$days = @($Day | ForEach-Object { $_.Substring(0, 1).ToUpper() + $_.Substring(1).ToLower() } | Select-Object -Unique)
$times = @($Time | Sort-Object -Unique)
$dayText = if ($days.Count -eq 7) { 'every day' } else { $days -join ', ' }
$scheduleText = "$dayText at $($times -join ', ') ($TimeZone)"

$body = @{
    value = @{
        days            = $days
        times           = $times
        localTimeZoneId = $TimeZone
        enabled         = $true
    }
} | ConvertTo-Json -Depth 4

# The Power BI cmdlets pass MSAL's sign-in log messages on as warnings. They're
# noise, so -WarningAction SilentlyContinue hides them on every Power BI call;
# this script's own warnings about failed dataflows still show.
$quiet = @{ WarningAction = 'SilentlyContinue' }

# Reuse an existing sign-in in this session; only ask to sign in when needed.
try { Get-PowerBIAccessToken @quiet | Out-Null }
catch { Connect-PowerBIServiceAccount @quiet | Out-Null }

$dataflowsUrl = "groups/$WorkspaceId/dataflows"
$dataflows = @((Invoke-PowerBIRestMethod -Url $dataflowsUrl -Method Get @quiet | ConvertFrom-Json).value)

# Resolve every name before changing anything, so a typo doesn't leave a half-done job.
$selectedDataflows = foreach ($name in ($DataflowName | Select-Object -Unique)) {
    $found = @($dataflows | Where-Object { $_.name -eq $name })
    if ($found.Count -ne 1) {
        throw "Expected one dataflow named '$name' in the workspace. Found $($found.Count)."
    }
    $found[0]
}

$failed = @()
# Sort-Object -Unique on the ID drops names that differ only in case ('orders' and 'Orders').
foreach ($dataflow in ($selectedDataflows | Sort-Object objectId -Unique | Sort-Object name)) {
    if (-not $PSCmdlet.ShouldProcess($dataflow.name, "Set refresh schedule to $scheduleText")) { continue }

    try {
        Invoke-PowerBIRestMethod -Url "$dataflowsUrl/$($dataflow.objectId)/refreshSchedule" `
            -Method Patch -Body $body -ContentType 'application/json' @quiet | Out-Null
        $status = 'Updated'
    }
    catch {
        $status = "Failed: $($_.Exception.Message)"
        $failed += $dataflow.name
        Write-Warning "Could not update '$($dataflow.name)': $($_.Exception.Message)"
    }

    [pscustomobject][ordered]@{
        Name   = $dataflow.name
        Id     = $dataflow.objectId
        Status = $status
    }
}

if ($failed) {
    # By default not a terminating error, so PowerShell still shows the table above;
    # with -ErrorAction Stop the caller gets a terminating error to catch.
    Write-Error "Updating the refresh schedule failed for: $($failed -join ', ')." -ErrorAction $callerErrorAction
}
