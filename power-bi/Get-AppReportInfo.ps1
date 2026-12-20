<#
.SYNOPSIS
Shows which reports in a Power BI workspace are published in its app.

.DESCRIPTION
Compares the reports in a Power BI workspace with the reports in the app
published from that workspace. Shows a table with one row per workspace
report and whether it is published in the app.

AppReportName is the name of the report's copy in the app: the name the
report had in the workspace when the app was last updated. It is not the
name shown in the app's navigation. A publisher can rename a report
there (e.g. 'AWC - Unbilled revenue' shown as 'Unbilled revenue'), but
no Power BI API returns those navigation names.

Each app report is matched to the workspace report it was published from,
in this order. The MatchedBy column shows which was used:
- Id: Power BI returned the ID of the app report's original report.
  Power BI often leaves that ID out.
- Name: the names are the same (not case-sensitive).
- SemanticModel: for a report renamed in the workspace after the app was
  last updated. It uses the same semantic model as exactly one workspace
  report that isn't matched yet, and no other unmatched app report uses
  that model.
A report whose semantic model is shared with other unmatched workspace
reports can't be matched safely, so it isn't matched.

Reports in the app that match no workspace report (for example because
the original was deleted after the app was last updated) are listed with
'(not in workspace)' as the workspace report name. When none of the
app's reports match, a warning says that -WorkspaceId is probably not
the workspace the app was published from.

Requires PowerShell 7 and version 1.3.84 or later of the
MicrosoftPowerBIMgmt.Profile module:
    Install-Module MicrosoftPowerBIMgmt.Profile -Scope CurrentUser -Force
Older versions of the module can no longer sign in, and in Windows
PowerShell 5.1 sign-in fails with a 'window_handle_required' error.

You're asked to sign in once per PowerShell session. You need access to
the workspace, and the app must be installed for you.

.PARAMETER WorkspaceId
The ID of the Power BI workspace the app was published from: the GUID
after /groups/ in the workspace's URL in the Power BI service.

.PARAMETER AppId
The ID of the app: the GUID after /apps/ in the app's URL in the Power BI
service.

.PARAMETER PassThru
Output the result objects instead of a formatted table, so they can be
filtered, sorted or exported (see the examples).

.EXAMPLE
PS> .\Get-AppReportInfo.ps1 -WorkspaceId 11111111-2222-3333-4444-555555555555 -AppId 66666666-7777-8888-9999-000000000000

WorkspaceReport AppReportName  PublishedInApp MatchedBy     ReportId
--------------- -------------  -------------- ---------     --------
Finance         Finance                  True Name          aaaaaaaa-0000-0000-0000-000000000001
Sales           Sales overview           True SemanticModel aaaaaaaa-0000-0000-0000-000000000002
Sales (draft)                           False               aaaaaaaa-0000-0000-0000-000000000003

Shows that 'Sales (draft)' is not in the app, and that 'Sales' was still
called 'Sales overview' when the app was last updated.

.EXAMPLE
PS> .\Get-AppReportInfo.ps1 -WorkspaceId 11111111-2222-3333-4444-555555555555 -AppId 66666666-7777-8888-9999-000000000000 -PassThru | Where-Object { -not $_.PublishedInApp }

Shows only the workspace reports that are not published in the app.

.EXAMPLE
PS> .\Get-AppReportInfo.ps1 -WorkspaceId 11111111-2222-3333-4444-555555555555 -AppId 66666666-7777-8888-9999-000000000000 -PassThru | Export-Csv .\app-reports.csv -NoTypeInformation

Saves the comparison to a CSV file, e.g. to open in Excel.

.OUTPUTS
A formatted table by default. With -PassThru, a PSCustomObject with
WorkspaceReport, AppReportName, PublishedInApp, MatchedBy and ReportId
for each report.
#>
# PowerShell 7: in Windows PowerShell 5.1 the Power BI sign-in fails (window_handle_required).
#Requires -Version 7

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ $_ -ne [guid]::Empty })]
    [guid]$WorkspaceId,

    [Parameter(Mandatory)]
    [ValidateScript({ $_ -ne [guid]::Empty })]
    [guid]$AppId,

    [switch]$PassThru
)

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

# The Power BI cmdlets pass MSAL's sign-in log messages on as warnings. They're
# noise, so -WarningAction SilentlyContinue hides them on every Power BI call;
# this script's own warnings still show.
$quiet = @{ WarningAction = 'SilentlyContinue' }

# Reuse an existing sign-in in this session; only ask to sign in when needed.
try { Get-PowerBIAccessToken @quiet | Out-Null }
catch { Connect-PowerBIServiceAccount @quiet | Out-Null }

try {
    $workspaceReports = @((Invoke-PowerBIRestMethod -Url "groups/$WorkspaceId/reports" -Method Get @quiet | ConvertFrom-Json).value)
}
catch {
    throw "Could not read the reports in workspace $WorkspaceId. Check the workspace ID and that you have access to the workspace. $($_.Exception.Message)"
}

try {
    $appReports = @((Invoke-PowerBIRestMethod -Url "apps/$AppId/reports" -Method Get @quiet | ConvertFrom-Json).value)
}
catch {
    throw "Could not read the reports in app $AppId. Check the app ID and that the app is installed for you. $($_.Exception.Message)"
}

# Match each app report to the workspace report it was published from.
# $links: workspace report ID -> the app reports matched to it, with how.
$links = @{}
$unmatched = [System.Collections.Generic.List[object]]::new($appReports)
function Add-Link($AppReport, $WorkspaceReport, $How) {
    if (-not $links.ContainsKey($WorkspaceReport.id)) {
        $links[$WorkspaceReport.id] = [System.Collections.Generic.List[object]]::new()
    }
    $links[$WorkspaceReport.id].Add([pscustomobject]@{ Report = $AppReport; How = $How })
    [void]$unmatched.Remove($AppReport)
}

# 1. By the ID of the original report, when Power BI returns it.
foreach ($appReport in @($unmatched)) {
    if (-not $appReport.originalReportId) { continue }
    $original = $workspaceReports | Where-Object id -eq $appReport.originalReportId | Select-Object -First 1
    if ($original) { Add-Link $appReport $original 'Id' }
}

# 2. By name (-eq is not case-sensitive).
foreach ($appReport in @($unmatched)) {
    if ($appReport.originalReportId) { continue }   # its original is known to be elsewhere
    $original = $workspaceReports | Where-Object name -eq $appReport.name | Select-Object -First 1
    if ($original) { Add-Link $appReport $original 'Name' }
}

# 3. By semantic model, for reports renamed in the app: an app report uses the
# same semantic model as its original. Only when the pair is unambiguous: one
# unmatched app report and one unmatched workspace report with that model.
foreach ($appReport in @($unmatched)) {
    if ($appReport.originalReportId -or -not $appReport.datasetId) { continue }
    $sameModelApp = @($unmatched | Where-Object datasetId -eq $appReport.datasetId)
    $sameModelWorkspace = @($workspaceReports | Where-Object { $_.datasetId -eq $appReport.datasetId -and -not $links.ContainsKey($_.id) })
    if ($sameModelApp.Count -eq 1 -and $sameModelWorkspace.Count -eq 1) {
        Add-Link $appReport $sameModelWorkspace[0] 'SemanticModel'
    }
}

$workspaceRows = foreach ($report in $workspaceReports) {
    $matched = if ($links.ContainsKey($report.id)) { @($links[$report.id]) } else { @() }
    [pscustomobject][ordered]@{
        WorkspaceReport = $report.name
        AppReportName   = ($matched.Report.name -join '; ')
        PublishedInApp  = $matched.Count -gt 0
        MatchedBy       = ($matched.How | Select-Object -Unique) -join '; '
        ReportId        = $report.id
    }
}

# App reports that match no workspace report.
$appOnlyRows = foreach ($appReport in $unmatched) {
    [pscustomobject][ordered]@{
        WorkspaceReport = '(not in workspace)'
        AppReportName   = $appReport.name
        PublishedInApp  = $true
        MatchedBy       = ''
        ReportId        = $appReport.originalReportId
    }
}

if ($appReports.Count -gt 0 -and $unmatched.Count -eq $appReports.Count) {
    Write-Warning "None of the app's reports come from workspace $WorkspaceId. Check that -WorkspaceId is the workspace the app was published from."
}

$results = @($workspaceRows | Sort-Object WorkspaceReport) + @($appOnlyRows | Sort-Object AppReportName)
if ($PassThru) {
    $results
}
else {
    $results | Format-Table -AutoSize
}
