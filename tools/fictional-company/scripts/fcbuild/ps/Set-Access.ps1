<#
.SYNOPSIS
  Limits who can open a __NAME__ site, library, folder, file or page.

.DESCRIPTION
  Grants Entra security groups (or individual users) a role on one target. With -Exclusive, the target stops
  inheriting permissions from its parent, so ONLY the site owners plus the people you name can see it. Copilot
  and search only ever show people what they can open, so this is also how you hide content from Copilot.
  -Reset puts the target back to inheriting its parent's permissions.

  Targets (pick one; -Site is always needed):
    -Site finance                                      the whole site
    -Site finance -Library 'Management Accounts'        a document library or list
    -Site finance -Library 'Management Accounts' -Folder 'FY26/Board'
    -Site finance -Library 'Management Accounts' -File 'FY26/Board/Board pack.docx'
    -Site hub -Page 'ceo-update-november'                a site page or news post (name without .aspx)

.EXAMPLE
  # Only the Finance Team (plus site owners) can see the Finance site
  ./Set-Access.ps1 -TenantName contoso -ClientId <id> -Site finance -Group '__NAME__ Finance Team' -Exclusive

.EXAMPLE
  # Lock one confidential folder down to HR
  ./Set-Access.ps1 -TenantName contoso -ClientId <id> -Site people -Library 'Employee Records' -Folder 'Disciplinary' -Group 'HR Team' -Exclusive

.EXAMPLE
  # Undo
  ./Set-Access.ps1 -TenantName contoso -ClientId <id> -Site people -Library 'Employee Records' -Folder 'Disciplinary' -Reset
#>
#Requires -Version 7.4
param(
    [Parameter(Mandatory)] [string]$TenantName,
    [Parameter(Mandatory)] [string]$ClientId,
    [Parameter(Mandatory)] [string]$Site,
    [string]$SitePrefix = '__PREFIX__',
    [string]$Library,
    [string]$Folder,
    [string]$File,
    [string]$Page,
    # Entra security group display names (created if missing)
    [string[]]$Group,
    # Individual users by email
    [string[]]$User,
    [ValidateSet('Read', 'Edit', 'Contribute', 'Full Control')] [string]$Role = 'Read',
    # Remove everyone else (except site owners) from this target
    [switch]$Exclusive,
    # Go back to inheriting permissions from the parent
    [switch]$Reset
)
$ErrorActionPreference = 'Stop'
$TenantName = $TenantName.Trim() -replace '^https?://', '' -replace '\.sharepoint\.com.*$', '' -replace '-admin$', '' -replace '\.onmicrosoft\.com$', ''
$Sites = @(
__SITES__
)
$s = $Sites | Where-Object { $_.Key -eq $Site -or $_.Alias -eq $Site } | Select-Object -First 1
if (-not $s) { throw "Unknown site '$Site'. Valid ids: $($Sites.Key -join ', ')" }
if (-not $Reset -and -not $Group -and -not $User) { throw "Give -Group and/or -User (or -Reset)." }
$url = "https://$TenantName.sharepoint.com/sites/$SitePrefix-$($s.Alias)"
Connect-PnPOnline -Url $url -Interactive -ClientId $ClientId -WarningAction SilentlyContinue

$principals = @()
foreach ($g in $Group) {
    $eg = $null
    try { $eg = Get-PnPEntraIDGroup -Identity $g -ErrorAction Stop | Select-Object -First 1 } catch { }
    if (-not $eg) {
        Write-Host "Creating Entra security group '$g'" -ForegroundColor Green
        $eg = New-PnPEntraIDGroup -DisplayName $g -MailNickname (($g -replace '[^A-Za-z0-9]', '').ToLower()) -IsSecurityEnabled -Force `
            -Description "Access group for the __NAME__ fictional training company"
    }
    $principals += @{ Name = $g; Login = "c:0t.c|tenant|$($eg.Id)" }
}
foreach ($u in $User) { $principals += @{ Name = $u; Login = "i:0#.f|membership|$u" } }
$owners = Get-PnPGroup -AssociatedOwnerGroup

function Find-List($name) {
    $lib = $s.Libraries | Where-Object { $_.Title -eq $name } | Select-Object -First 1
    foreach ($id in @($(if ($lib) { $lib.Url }), $name, "Lists/$name")) {
        if (-not $id) { continue }
        try { $l = Get-PnPList -Identity $id -ErrorAction Stop; if ($l) { return $l } } catch { }
    }
    throw "Library or list '$name' not found on $url"
}
function Item-Id($list, $leafPath) {
    # list item id for a file or page given its path inside the library
    $root = (Get-PnPProperty -ClientObject $list -Property RootFolder).ServerRelativeUrl
    $f = Get-PnPFile -Url "$root/$leafPath" -AsListItem -ErrorAction Stop
    $f.Id
}

if (-not $Library -and -not $Page) {
    # ---- whole site: add to the site's Visitors / Members / Owners group ----
    if ($Reset) { throw "-Reset applies to libraries, folders, files and pages. For a site, remove people from its groups in Site settings > Site permissions." }
    $target = switch ($Role) { 'Read' { Get-PnPGroup -AssociatedVisitorGroup } 'Full Control' { $owners } default { Get-PnPGroup -AssociatedMemberGroup } }
    if ($Exclusive) {
        foreach ($sg in @((Get-PnPGroup -AssociatedVisitorGroup), (Get-PnPGroup -AssociatedMemberGroup))) {
            foreach ($m in Get-PnPGroupMember -Group $sg) {
                if ($m.LoginName -notin $principals.Login -and $m.LoginName -notlike '*\SHAREPOINT\system') {
                    Remove-PnPGroupMember -Group $sg -LoginName $m.LoginName; Write-Host "  removed $($m.Title) from $($sg.Title)"
                }
            }
        }
    }
    foreach ($p in $principals) { Add-PnPGroupMember -Group $target -LoginName $p.Login; Write-Host "$($p.Name) -> $($target.Title)" -ForegroundColor Green }
    return
}

if ($Page) {
    $list = Get-PnPList -Identity 'SitePages'
    $id = Item-Id $list "$($Page -replace '\.aspx$', '').aspx"
    if ($Reset) { Set-PnPListItemPermission -List $list -Identity $id -InheritPermissions; Write-Host "Page $Page inherits again"; return }
    $first = $true
    foreach ($p in $principals) {
        Set-PnPListItemPermission -List $list -Identity $id -User $p.Login -AddRole $Role -ClearExisting:($Exclusive -and $first); $first = $false
        Write-Host "$($p.Name) -> page $Page ($Role)" -ForegroundColor Green
    }
    if ($Exclusive) { Set-PnPListItemPermission -List $list -Identity $id -Group $owners -AddRole 'Full Control' }
    return
}

$list = Find-List $Library
if ($File) {
    $id = Item-Id $list ($File -replace '\\', '/')
    if ($Reset) { Set-PnPListItemPermission -List $list -Identity $id -InheritPermissions; Write-Host "File inherits again"; return }
    $first = $true
    foreach ($p in $principals) {
        Set-PnPListItemPermission -List $list -Identity $id -User $p.Login -AddRole $Role -ClearExisting:($Exclusive -and $first); $first = $false
        Write-Host "$($p.Name) -> $File ($Role)" -ForegroundColor Green
    }
    if ($Exclusive) { Set-PnPListItemPermission -List $list -Identity $id -Group $owners -AddRole 'Full Control' }
} elseif ($Folder) {
    $root = (Get-PnPProperty -ClientObject $list -Property RootFolder).ServerRelativeUrl
    $web = (Get-PnPWeb).ServerRelativeUrl.TrimEnd('/')
    $fid = ($root.Substring($web.Length).TrimStart('/') + '/' + ($Folder -replace '\\', '/').Trim('/'))
    if ($Reset) { Set-PnPFolderPermission -List $list -Identity $fid -InheritPermissions; Write-Host "Folder inherits again"; return }
    $first = $true
    foreach ($p in $principals) {
        Set-PnPFolderPermission -List $list -Identity $fid -User $p.Login -AddRole $Role -ClearExisting:($Exclusive -and $first); $first = $false
        Write-Host "$($p.Name) -> $Folder ($Role)" -ForegroundColor Green
    }
    if ($Exclusive) { Set-PnPFolderPermission -List $list -Identity $fid -Group $owners -AddRole 'Full Control' }
} else {
    if ($Reset) { Set-PnPList -Identity $list -ResetRoleInheritance | Out-Null; Write-Host "$Library inherits again"; return }
    Set-PnPList -Identity $list -BreakRoleInheritance -CopyRoleAssignments:(-not $Exclusive) | Out-Null
    if ($Exclusive) { Set-PnPListPermission -Identity $list -Group $owners -AddRole 'Full Control' }
    foreach ($p in $principals) { Set-PnPListPermission -Identity $list -User $p.Login -AddRole $Role; Write-Host "$($p.Name) -> $Library ($Role)" -ForegroundColor Green }
}
Write-Host "Done. Copilot and search pick up permission changes within minutes to a few hours." -ForegroundColor Cyan
