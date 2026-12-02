<#
.SYNOPSIS
  Removes the __NAME__ fictional training sites from a SharePoint tenant.

.DESCRIPTION
  Deletes only the sites this pack created (/sites/<SitePrefix>-<site>), so other fictional companies in the
  same tenant are untouched. Deleted sites go to the tenant recycle bin (restorable for 93 days) unless you
  pass -Purge, which also frees the URLs so you can provision the same prefix again straight away.

.EXAMPLE
  ./Remove-Company.ps1 -TenantName contoso -ClientId <app-id> -Plan        # list what would be deleted
  ./Remove-Company.ps1 -TenantName contoso -ClientId <app-id>              # delete (asks you to type the prefix)
  ./Remove-Company.ps1 -TenantName contoso -ClientId <app-id> -Purge -RemoveGroup "__NAME__ Learners"
#>
#Requires -Version 7.4
param(
    [Parameter(Mandatory)] [string]$TenantName,
    [Parameter(Mandatory)] [string]$ClientId,
    [string]$SitePrefix = '__PREFIX__',
    # Show what would be deleted and stop
    [switch]$Plan,
    # Also empty the sites out of the recycle bin (cannot be undone)
    [switch]$Purge,
    # Entra groups to delete as well (e.g. the learner group the provisioning script created)
    [string[]]$RemoveGroup,
    # Don't ask for confirmation
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
$TenantName = $TenantName.Trim() -replace '^https?://', '' -replace '\.sharepoint\.com.*$', '' -replace '-admin$', '' -replace '\.onmicrosoft\.com$', ''
$BaseUrl  = "https://$TenantName.sharepoint.com"
$AdminUrl = "https://$TenantName-admin.sharepoint.com"

$Sites = @(
__SITES__
)

function Site-Url($alias) { "$BaseUrl/sites/$SitePrefix-$alias" }
function Get-SiteOrNull($url) { try { Get-PnPTenantSite -Identity $url -ErrorAction Stop } catch { $null } }
function Get-DeletedSiteOrNull($url) { try { Get-PnPTenantDeletedSite -Identity $url -ErrorAction Stop } catch { $null } }

if (-not (Get-Module -ListAvailable PnP.PowerShell)) { throw "PnP.PowerShell is not installed. Run:  Install-Module PnP.PowerShell -Scope CurrentUser" }
Connect-PnPOnline -Url $AdminUrl -Interactive -ClientId $ClientId -WarningAction SilentlyContinue

$rows = foreach ($s in $Sites) {
    $url = Site-Url $s.Alias
    $state = if (Get-SiteOrNull $url) { 'delete' + $(if ($Purge) { ' + purge' } else { '' }) }
             elseif ($Purge -and (Get-DeletedSiteOrNull $url)) { 'purge from recycle bin' } else { 'not found' }
    [pscustomobject]@{ Site = $s.Title; Url = $url; Action = $state }
}
$rows | Format-Table -AutoSize | Out-Host
if ($RemoveGroup) { Write-Host "Groups to delete: $($RemoveGroup -join ', ')" }
$todo = @($rows | Where-Object { $_.Action -ne 'not found' })
if (-not $todo -and -not $RemoveGroup) { Write-Host "Nothing to remove for prefix '$SitePrefix'." -ForegroundColor Yellow; return }
if ($Plan) { Write-Host "Plan only: nothing was changed." -ForegroundColor Yellow; return }
if (-not $Force) {
    $answer = Read-Host "Type the prefix '$SitePrefix' to confirm"
    if ($answer -ne $SitePrefix) { Write-Host "Cancelled."; return }
}

$hub = $Sites | Where-Object { $_.IsHub } | Select-Object -First 1
if ($hub -and (Get-SiteOrNull (Site-Url $hub.Alias))) {
    try { Unregister-PnPHubSite -Site (Site-Url $hub.Alias) -ErrorAction Stop; Write-Host "Unregistered hub" }
    catch { Write-Host "Hub not registered: $($_.Exception.Message)" -ForegroundColor DarkYellow }
}
foreach ($r in $todo) {
    if ($r.Action -like 'delete*') {
        try { Remove-PnPTenantSite -Url $r.Url -Force -ErrorAction Stop; Write-Host "Deleted $($r.Url)" -ForegroundColor Green }
        catch { Write-Host "Could not delete $($r.Url): $($_.Exception.Message)" -ForegroundColor Red; continue }
    }
    if ($Purge) {
        # a deleted site can take a minute to reach the recycle bin
        $done = $false
        for ($i = 0; $i -lt 18 -and -not $done; $i++) {
            try { Remove-PnPTenantDeletedSite -Identity $r.Url -Force -ErrorAction Stop; $done = $true; Write-Host "  purged" }
            catch { Start-Sleep -Seconds 10 }
        }
        if (-not $done) { Write-Host "  not purged yet - run again in a few minutes, or purge it in SharePoint admin centre > Deleted sites" -ForegroundColor DarkYellow }
    }
}
foreach ($g in $RemoveGroup) {
    try { Remove-PnPEntraIDGroup -Identity $g -ErrorAction Stop; Write-Host "Removed group $g" }
    catch { Write-Host "Could not remove group $($g): $($_.Exception.Message)" -ForegroundColor DarkYellow }
}
Write-Host "Done." -ForegroundColor Cyan
