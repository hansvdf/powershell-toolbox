# If needed: Install-Module MicrosoftPowerBIMgmt.Profile -Scope CurrentUser
$workspaceId = '<workspace GUID>'
$dataflowNames = @(
    'Data Flow 1',
    'Data Flow 2'
)
$apply = $true

Connect-PowerBIServiceAccount -ErrorAction Stop | Out-Null

$url = "groups/$workspaceId/dataflows"
$response = Invoke-PowerBIRestMethod -Url $url -Method Get -ErrorAction Stop |
    ConvertFrom-Json

$selected = foreach ($name in $dataflowNames) {
    $matchingDataflows = @($response.value | Where-Object { $_.name -eq $name })
    if ($matchingDataflows.Count -ne 1) {
        throw "Expected exactly one dataflow named '$name'. Found $($matchingDataflows.Count)."
    }
    $matchingDataflows[0]
}

$selected | Select-Object name, objectId | Format-Table

if ($apply) {
    $body = @{
        value = @{
            enabled         = $true
            localTimeZoneId = 'US Mountain Standard Time'
            days            = @(
                'Sunday', 'Monday', 'Tuesday', 'Wednesday',
                'Thursday', 'Friday', 'Saturday'
            )
            times           = @('02:00')
        }
    } | ConvertTo-Json -Depth 3

    foreach ($dataflow in $selected) {
        Invoke-PowerBIRestMethod `
            -Url "$url/$($dataflow.objectId)/refreshSchedule" `
            -Method Patch -Body $body -ContentType 'application/json' `
            -ErrorAction Stop | Out-Null
        Write-Host "Updated $($dataflow.name)"
    }
}