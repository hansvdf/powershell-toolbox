<#
.SYNOPSIS
Sets the scheduled refresh of Power BI semantic models in a workspace.

.DESCRIPTION
Gives one or more semantic models (datasets) in a Power BI workspace the
same refresh schedule: the days, the times and the time zone you choose.
The schedule is enabled. The models are looked up by name, and every name
must match exactly one model in the workspace; otherwise nothing is
changed.

After updating a model, the script reads its schedule back from Power BI
to check that it was saved as requested. When a model fails, a warning
shows why, the other models are still updated, and the script ends with
an error that lists the failed models.

Outputs one row per model with its name, ID and result. Use -WhatIf to
see which models would be changed, without changing anything.

Requires PowerShell 7 and version 1.3.84 or later of the
MicrosoftPowerBIMgmt.Profile module:
    Install-Module MicrosoftPowerBIMgmt.Profile -Scope CurrentUser -Force
Older versions of the module can no longer sign in, and in Windows
PowerShell 5.1 sign-in fails with a 'window_handle_required' error.

You're asked to sign in once per PowerShell session. You need permission
to change the semantic models in the workspace. If an update fails with
403 Forbidden, ask the model's owner to run the script for it,
rather than taking the model over: taking over can require entering
its data source credentials again.

.PARAMETER WorkspaceId
The ID of the Power BI workspace: the GUID after /groups/ in the
workspace's URL in the Power BI service.

.PARAMETER SemanticModelName
The names of the semantic models to update, exactly as shown in the
workspace. Not case-sensitive. Pass several names separated by commas, or
as a variable holding a list, for example read from a text file with
Get-Content (see the examples). Every name gets the same schedule.

.PARAMETER Time
The times of day to refresh, as HH:mm on the hour or half hour (e.g.
'06:00', '18:30'). Power BI only allows these times.

.PARAMETER TimeZone
The time zone of -Time, as a Windows time zone ID, e.g. 'UTC', 'W. Europe
Standard Time' or 'US Mountain Standard Time' (Arizona, no daylight saving
time). Not case-sensitive.

You don't have to type the ID: after -TimeZone, press Ctrl+Space to see
all IDs, or type part of an ID or city (e.g. Brussels) and press Tab to
go through the matches. On Windows you can also leave -TimeZone out, and
a window lists all time zones to choose from.

.PARAMETER Day
The days of the week to refresh. Defaults to every day.

.EXAMPLE
PS> .\Set-SemanticModelRefreshSchedule.ps1 -WorkspaceId 11111111-2222-3333-4444-555555555555 -SemanticModelName 'Sales', 'Finance' -Time '06:00' -TimeZone 'US Mountain Standard Time'

Name    Id                                   Status
----    --                                   ------
Finance aaaaaaaa-0000-0000-0000-000000000001 Updated and verified
Sales   aaaaaaaa-0000-0000-0000-000000000002 Updated and verified

Refreshes the Sales and Finance models every day at 06:00 Arizona time.

.EXAMPLE
PS> .\Set-SemanticModelRefreshSchedule.ps1 -WorkspaceId 11111111-2222-3333-4444-555555555555 -SemanticModelName 'Sales' -Time '07:00', '13:00' -TimeZone 'W. Europe Standard Time' -Day Monday, Tuesday, Wednesday, Thursday, Friday

Refreshes the Sales model on weekdays at 07:00 and 13:00 Brussels time.

.EXAMPLE
PS> .\Set-SemanticModelRefreshSchedule.ps1 -WorkspaceId 11111111-2222-3333-4444-555555555555 -SemanticModelName 'Sales' -Time '06:00'

Without -TimeZone, a window lists all time zones (Windows only). Select
one and click OK; Cancel stops the script without changing anything.

.EXAMPLE
PS> $models = @(
    'Semantic model - Sales'
    'Semantic model - Finance'
    'Semantic model - Inventory'
)
PS> .\Set-SemanticModelRefreshSchedule.ps1 -WorkspaceId 11111111-2222-3333-4444-555555555555 -SemanticModelName $models -Time '06:00' -TimeZone 'US Mountain Standard Time'

Puts a longer list of models in a variable first, one name per line.
Within @( ) no commas are needed between the lines.

.EXAMPLE
PS> $models = Get-Content .\models.txt
PS> .\Set-SemanticModelRefreshSchedule.ps1 -WorkspaceId 11111111-2222-3333-4444-555555555555 -SemanticModelName $models -Time '06:00' -TimeZone 'UTC' -WhatIf

Reads the model names from a text file (one per line) and shows which
models would be updated, without changing anything.

.OUTPUTS
PSCustomObject with Name, Id and Status for each semantic model.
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
    [string[]]$SemanticModelName,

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
    # -eq is not case-sensitive; use the exact spelling, which Power BI may need
    # and which the check after each update compares against.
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

$schedule = @{
    days            = $days
    times           = $times
    localTimeZoneId = $TimeZone
    enabled         = $true
}
$body = @{ value = $schedule } | ConvertTo-Json -Depth 4

# The Power BI cmdlets pass MSAL's sign-in log messages on as warnings. They're
# noise, so -WarningAction SilentlyContinue hides them on every Power BI call;
# this script's own warnings about failed models still show.
$quiet = @{ WarningAction = 'SilentlyContinue' }

# Reuse an existing sign-in in this session; only ask to sign in when needed.
try { Get-PowerBIAccessToken @quiet | Out-Null }
catch { Connect-PowerBIServiceAccount @quiet | Out-Null }

$datasetsUrl = "groups/$WorkspaceId/datasets"
$datasets = @((Invoke-PowerBIRestMethod -Url $datasetsUrl -Method Get @quiet | ConvertFrom-Json).value)

# Resolve every name before changing anything, so a typo doesn't leave a half-done job.
$selectedModels = foreach ($name in ($SemanticModelName | Select-Object -Unique)) {
    $found = @($datasets | Where-Object { $_.name -eq $name })
    if ($found.Count -ne 1) {
        throw "Expected one semantic model named '$name' in the workspace. Found $($found.Count)."
    }
    $found[0]
}

$failed = @()
# Sort-Object -Unique on the ID drops names that differ only in case ('sales' and 'Sales').
foreach ($model in ($selectedModels | Sort-Object id -Unique | Sort-Object name)) {
    if (-not $PSCmdlet.ShouldProcess($model.name, "Set refresh schedule to $scheduleText")) { continue }

    $url = "$datasetsUrl/$($model.id)/refreshSchedule"
    try {
        Invoke-PowerBIRestMethod -Url $url -Method Patch -Body $body -ContentType 'application/json' @quiet | Out-Null

        # Read the schedule back to check that Power BI saved what was requested.
        $actual = Invoke-PowerBIRestMethod -Url $url -Method Get @quiet | ConvertFrom-Json
        $differences = @(
            if (-not $actual.enabled) { 'not enabled' }
            if ($actual.localTimeZoneId -ne $TimeZone) { "time zone is '$($actual.localTimeZoneId)'" }
            if (Compare-Object $times @($actual.times)) { "times are $(@($actual.times) -join ', ')" }
            if (Compare-Object $days @($actual.days)) { "days are $(@($actual.days) -join ', ')" }
        )
        if ($differences) {
            throw "Power BI saved a different schedule: $($differences -join '; ')."
        }
        $status = 'Updated and verified'
    }
    catch {
        $status = "Failed: $($_.Exception.Message)"
        $failed += $model.name
        Write-Warning "Could not update '$($model.name)': $($_.Exception.Message)"
    }

    [pscustomobject][ordered]@{
        Name   = $model.name
        Id     = $model.id
        Status = $status
    }
}

if ($failed) {
    # By default not a terminating error, so PowerShell still shows the table above;
    # with -ErrorAction Stop the caller gets a terminating error to catch.
    Write-Error "Updating the refresh schedule failed for: $($failed -join ', ')." -ErrorAction $callerErrorAction
}
