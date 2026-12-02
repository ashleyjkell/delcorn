<#
.SYNOPSIS
  Checks that the __NAME__ pack arrived in SharePoint: compares every library, list and page in the tenant
  with the files in this pack. Read-only - changes nothing.

.EXAMPLE
  ./Test-Company.ps1 -TenantName contoso -ClientId <app-id>
#>
#Requires -Version 7.4
param(
    [Parameter(Mandatory)] [string]$TenantName,
    [Parameter(Mandatory)] [string]$ClientId,
    [string]$SitePrefix = '__PREFIX__',
    [string[]]$OnlySites
)
$ErrorActionPreference = 'Stop'
$TenantName = $TenantName.Trim() -replace '^https?://', '' -replace '\.sharepoint\.com.*$', '' -replace '-admin$', '' -replace '\.onmicrosoft\.com$', ''
$PackRoot = Split-Path -Parent $PSScriptRoot
$SpRoot   = Join-Path $PackRoot 'SharePoint'
$BaseUrl  = "https://$TenantName.sharepoint.com"

$Sites = @(
__SITES__
)
$Lists = @(
__LISTS__
)
$Pages = @(
__PAGES__
)

function Site-Url($alias) { "$BaseUrl/sites/$SitePrefix-$alias" }
$out = [Collections.Generic.List[object]]::new()
foreach ($s in $Sites) {
    if ($OnlySites -and $s.Key -notin $OnlySites) { continue }
    $url = Site-Url $s.Alias
    try { Connect-PnPOnline -Url $url -Interactive -ClientId $ClientId -WarningAction SilentlyContinue; $null = Get-PnPWeb -ErrorAction Stop }
    catch { $out.Add([pscustomobject]@{ Site = $s.Title; What = 'site'; Name = $url; Expected = 1; Found = 0; OK = 'MISSING' }); continue }
    foreach ($lib in $s.Libraries) {
        $local = Join-Path $SpRoot $s.Folder $lib.Title
        $want = if (Test-Path $local) { @(Get-ChildItem $local -File -Recurse).Count } else { 0 }
        $have = 0
        try {
            $l = Get-PnPList -Identity $lib.Url -ErrorAction Stop
            if (-not $l) { $l = Get-PnPList -Identity $lib.Title -ErrorAction Stop }
            $have = @(Get-PnPListItem -List $l -PageSize 2000 | Where-Object { $_.FileSystemObjectType -eq 'File' }).Count
        } catch { }
        $out.Add([pscustomobject]@{ Site = $s.Title; What = 'library'; Name = $lib.Title; Expected = $want; Found = $have; OK = $(if ($have -ge $want) { 'ok' } else { 'SHORT' }) })
    }
    foreach ($l in $Lists | Where-Object { $_.Site -eq $s.Alias }) {
        $have = 0
        try { $have = Get-PnPProperty -ClientObject (Get-PnPList -Identity $l.Url -ErrorAction Stop) -Property ItemCount } catch { }
        $out.Add([pscustomobject]@{ Site = $s.Title; What = 'list'; Name = $l.Title; Expected = '>0'; Found = $have; OK = $(if ($have -gt 0) { 'ok' } else { 'EMPTY' }) })
    }
    $pg = @($Pages | Where-Object { $_.Site -eq $s.Alias })
    if ($pg) {
        $names = @(Get-PnPListItem -List 'SitePages' -PageSize 500 | ForEach-Object { $_['FileLeafRef'] })
        $have = @($pg | Where-Object { "$($_.Name).aspx" -in $names }).Count
        $out.Add([pscustomobject]@{ Site = $s.Title; What = 'pages'; Name = 'Site Pages'; Expected = $pg.Count; Found = $have; OK = $(if ($have -ge $pg.Count) { 'ok' } else { 'SHORT' }) })
    }
    try {
        $v = Get-PnPGroup -AssociatedVisitorGroup; $m = Get-PnPGroup -AssociatedMemberGroup
        $who = @((Get-PnPGroupMember -Group $v) + (Get-PnPGroupMember -Group $m) | ForEach-Object { $_.Title }) -join ', '
        $out.Add([pscustomobject]@{ Site = $s.Title; What = 'access'; Name = 'visitors + members'; Expected = ''; Found = $who; OK = $(if ($who) { 'ok' } else { 'owners only' }) })
    } catch { }
}
$out | Format-Table -AutoSize | Out-Host
$bad = @($out | Where-Object { $_.OK -in 'MISSING', 'SHORT', 'EMPTY' })
if ($bad) { Write-Host "$($bad.Count) problem(s). Re-run Provision-SharePoint.ps1 (it only redoes what's missing) and check its log." -ForegroundColor Red }
else { Write-Host "Everything from the pack is in the tenant." -ForegroundColor Green }
