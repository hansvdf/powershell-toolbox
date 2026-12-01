# Requires the MicrosoftPowerBIMgmt.Profile module.
[CmdletBinding(SupportsShouldProcess)]
param()

$ErrorActionPreference = 'Stop'

# Copy the workspace GUID from the Power BI URL after /groups/.
$workspaceId = '<workspace GUID>'
$semanticModelNames = @(
    'Semantic model 1',
    'Semantic model 2'
)

$parsedWorkspaceId = [guid]::Empty
if (-not [guid]::TryParse($workspaceId, [ref]$parsedWorkspaceId) -or
    $parsedWorkspaceId -eq [guid]::Empty) {
    throw 'Set $workspaceId to your Power BI workspace GUID before running this script.'
}
if ($semanticModelNames.Count -eq 0) {
    throw 'Enter at least one semantic model name in $semanticModelNames.'
}

$schedule = @{
    days = @('Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday')
    times = @('06:00')
    localTimeZoneId = 'US Mountain Standard Time'
    enabled = $true
}
$body = @{ value = $schedule } | ConvertTo-Json -Depth 4

Connect-PowerBIServiceAccount | Out-Null
$datasetsUrl = "groups/$parsedWorkspaceId/datasets"
$datasets = (Invoke-PowerBIRestMethod -Url $datasetsUrl -Method Get | ConvertFrom-Json).value

# Resolve every name before changing any schedules.
$selectedModels = foreach ($name in ($semanticModelNames | Select-Object -Unique)) {
    $matchesForName = @($datasets | Where-Object { $_.name -eq $name })
    if ($matchesForName.Count -ne 1) {
        throw "Expected one semantic model named '$name' in the workspace. Found $($matchesForName.Count)."
    }
    $matchesForName[0]
}

$failedModels = foreach ($model in $selectedModels) {
    $url = "$datasetsUrl/$($model.id)/refreshSchedule"
    if ($PSCmdlet.ShouldProcess($model.name, 'Set daily refresh to 06:00 Arizona time')) {
        try {
            Invoke-PowerBIRestMethod -Url $url -Method Patch -Body $body | Out-Null
            $actual = Invoke-PowerBIRestMethod -Url $url -Method Get | ConvertFrom-Json
            $dayDifferences = Compare-Object -ReferenceObject $schedule.days -DifferenceObject @($actual.days)
            if (-not $actual.enabled -or $actual.localTimeZoneId -ne $schedule.localTimeZoneId -or
                ($actual.times -join ',') -ne '06:00' -or $dayDifferences) {
                throw 'Power BI returned a schedule that differs from the requested schedule.'
            }
            Write-Host "Verified daily 06:00 Arizona refresh for '$($model.name)'."
        }
        catch {
            Write-Warning "Could not update or verify '$($model.name)'. $($_.Exception.Message)"
            $model.name
        }
    }
}
if ($failedModels) {
    throw "Update or verification failed for: $($failedModels -join ', ')."
}
