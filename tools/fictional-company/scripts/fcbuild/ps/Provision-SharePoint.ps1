<#
.SYNOPSIS
  Provisions the __NAME__ fictional training company into SharePoint Online.

.DESCRIPTION
  Creates one communication site per department (plus the intranet hub), registers the hub, creates the
  document libraries, uploads every file from the pack's SharePoint folder (keeping folders, dates and
  metadata), creates SharePoint pages and news posts, creates SharePoint lists from the CSV datasets and,
  optionally, grants learner groups access.

  Safe to re-run: existing sites, libraries and pages are reused or replaced, files are overwritten, and
  lists that already have items are left alone (use -ReloadLists to rebuild them).
  ALL CONTENT IS FICTIONAL TRAINING DATA. Use a training or developer tenant, not a production tenant.

  Every run writes a log next to this script (provision-<date>.log).

.REQUIREMENTS
  * PowerShell 7.4+ and  Install-Module PnP.PowerShell -Scope CurrentUser
  * An Entra ID app registration for PnP interactive sign-in (one-off, see README.md)
  * SharePoint Administrator rights (to create sites and register the hub)

.EXAMPLE
  # 1. See what would happen, change nothing
  ./Provision-SharePoint.ps1 -TenantName contoso -ClientId <app-id> -Plan

.EXAMPLE
  # 2. Provision everything and give a learner group read access to every site
  ./Provision-SharePoint.ps1 -TenantName contoso -ClientId <app-id> -LearnerGroup "__NAME__ Learners"

.EXAMPLE
  # 3. Finance and People sites only for named groups; everything else for all learners
  ./Provision-SharePoint.ps1 -TenantName contoso -ClientId <app-id> -LearnerGroup "__NAME__ Learners" `
      -SiteAccess @{ finance = '__NAME__ Finance Team'; people = '__NAME__ HR Team', '__NAME__ Trainers' }
#>
#Requires -Version 7.4
param(
    # Tenant name, e.g. 'contoso' (contoso.onmicrosoft.com and full SharePoint URLs are accepted too)
    [Parameter(Mandatory)] [string]$TenantName,
    # Client (application) id of the PnP app registration
    [Parameter(Mandatory)] [string]$ClientId,
    # URL prefix: sites are created at /sites/<SitePrefix>-<site>. Use a different prefix per cohort.
    [string]$SitePrefix = '__PREFIX__',
    # Owner of the new sites (defaults to you)
    [string]$OwnerEmail,
    # Show what would be created and stop. Changes nothing.
    [switch]$Plan,
    # Only these department sites (ids from the table in README.md, e.g. hr,finance)
    [string[]]$OnlySites,
    [switch]$SkipFiles,
    [switch]$SkipLists,
    [switch]$SkipPages,
    # Don't add the Document type / Classification / Owner / Review date / Summary columns to libraries
    [switch]$SkipMetadata,
    # Delete and recreate SharePoint lists that already exist (otherwise they are left as they are)
    [switch]$ReloadLists,
    [int]$MaxListRows = 300,
    # Entra security group given access to every site (created if missing)
    [string]$LearnerGroup,
    [ValidateSet('Read', 'Edit')] [string]$LearnerRole = 'Read',
    # Per-site access, overriding -LearnerGroup for those sites: @{ finance = 'Finance Team'; hr = 'HR Team','Trainers' }
    [hashtable]$SiteAccess = @{}
)
$ErrorActionPreference = 'Stop'
$TenantName = $TenantName.Trim() -replace '^https?://', '' -replace '\.sharepoint\.com.*$', '' -replace '-admin$', '' -replace '\.onmicrosoft\.com$', ''
$PackRoot  = Split-Path -Parent $PSScriptRoot
$SpRoot    = Join-Path $PackRoot 'SharePoint'
$DataRoot  = Join-Path $PackRoot 'Databases' 'csv'
$MetaCsv   = Join-Path $PSScriptRoot 'file-metadata.csv'
$BaseUrl   = "https://$TenantName.sharepoint.com"
$AdminUrl  = "https://$TenantName-admin.sharepoint.com"
$Company   = '__NAME__'

$Sites = @(
__SITES__
)

$Lists = @(
__LISTS__
)

$Pages = @(
__PAGES__
)

$MetaFields = @(
    @{ Internal = 'FCDocType';        Display = 'Document type';  Type = 'Text' },
    @{ Internal = 'FCClassification'; Display = 'Classification'; Type = 'Text' },
    @{ Internal = 'FCOwner';          Display = 'Document owner'; Type = 'Text' },
    @{ Internal = 'FCReviewDate';     Display = 'Review date';    Type = 'DateTime' },
    @{ Internal = 'FCSummary';        Display = 'Summary';        Type = 'Note' }
)

# ---- helpers ------------------------------------------------------------------------------
$Inv = [Globalization.CultureInfo]::InvariantCulture
$Failures = [Collections.Generic.List[string]]::new()
function Site-Url($alias) { "$BaseUrl/sites/$SitePrefix-$alias" }
function Selected($s) { -not $OnlySites -or $s.Key -in $OnlySites }
function Connect-Site($url) { Connect-PnPOnline -Url $url -Interactive -ClientId $ClientId -WarningAction SilentlyContinue }
function Get-SiteOrNull($url) { try { Get-PnPTenantSite -Identity $url -ErrorAction Stop } catch { $null } }
function Get-DeletedSiteOrNull($url) { try { Get-PnPTenantDeletedSite -Identity $url -ErrorAction Stop } catch { $null } }
function Find-List($url, $title) {
    foreach ($id in @($url, $title)) {
        if (-not $id) { continue }
        try { $l = Get-PnPList -Identity $id -ErrorAction Stop; if ($l) { return $l } } catch { }
    }
    $null
}
function Fail($what, $err) {
    $msg = "$what : $($err.Exception.Message)"
    $Failures.Add($msg)
    Write-Host "    ! $msg" -ForegroundColor Red
}
$GroupLogins = @{}
function Resolve-GroupLogin($name) {
    if ($GroupLogins.ContainsKey($name)) { return $GroupLogins[$name] }
    $g = $null
    try { $g = Get-PnPEntraIDGroup -Identity $name -ErrorAction Stop | Select-Object -First 1 } catch { }
    if (-not $g) {
        Write-Host "Creating Entra security group '$name'" -ForegroundColor Green
        $nick = ($name -replace '[^A-Za-z0-9]', '').ToLower()
        $g = New-PnPEntraIDGroup -DisplayName $name -MailNickname $nick -IsSecurityEnabled -Force `
            -Description "Access group for the $Company fictional training company"
    }
    $GroupLogins[$name] = "c:0t.c|tenant|$($g.Id)"
    $GroupLogins[$name]
}
function Local-Files($s) {
    $dir = Join-Path $SpRoot $s.Folder
    if (-not (Test-Path $dir)) { return @() }
    $libs = $s.Libraries | ForEach-Object { $_.Title }
    @(Get-ChildItem $dir -Directory | Where-Object { $_.Name -in $libs } | Get-ChildItem -File -Recurse)
}

# ---- 0. checks ------------------------------------------------------------------------------
$pnp = Get-Module -ListAvailable PnP.PowerShell | Sort-Object Version -Descending | Select-Object -First 1
if (-not $pnp) { throw "PnP.PowerShell is not installed. Run:  Install-Module PnP.PowerShell -Scope CurrentUser" }
if ($pnp.Version -lt [version]'2.12.0') { Write-Warning "PnP.PowerShell $($pnp.Version) is old; this script is tested against 2.12+ / 3.x. Run: Update-Module PnP.PowerShell" }
Import-Module PnP.PowerShell
if (-not (Test-Path $SpRoot)) { throw "Can't find the pack's SharePoint folder at $SpRoot. Run this script from inside the unzipped pack." }
foreach ($k in $SiteAccess.Keys) { if ($k -notin $Sites.Key) { throw "-SiteAccess key '$k' is not a site id. Valid ids: $($Sites.Key -join ', ')" } }
if ($OnlySites) { foreach ($k in $OnlySites) { if ($k -notin $Sites.Key) { throw "-OnlySites '$k' is not a site id. Valid ids: $($Sites.Key -join ', ')" } } }

$log = Join-Path $PSScriptRoot "provision-$(Get-Date -Format yyyyMMdd-HHmmss).log"
if (-not $Plan) { Start-Transcript -Path $log | Out-Null }
try {

Write-Host "Connecting to SharePoint admin ($AdminUrl)..." -ForegroundColor Cyan
Connect-Site $AdminUrl
if (-not $OwnerEmail) { $OwnerEmail = (Get-PnPProperty -ClientObject (Get-PnPWeb) -Property CurrentUser).Email }
if (-not $OwnerEmail) { throw "Couldn't work out your email address: pass -OwnerEmail you@yourtenant.onmicrosoft.com" }

# ---- 1. plan ------------------------------------------------------------------------------
$planRows = foreach ($s in $Sites | Where-Object { Selected $_ }) {
    $url = Site-Url $s.Alias
    $state = if (Get-SiteOrNull $url) { 'exists (reuse)' } elseif (Get-DeletedSiteOrNull $url) { 'BLOCKED: in recycle bin' } else { 'create' }
    $access = if ($SiteAccess.ContainsKey($s.Key)) { @($SiteAccess[$s.Key]) -join ', ' } elseif ($LearnerGroup) { $LearnerGroup } else { 'owners only' }
    [pscustomobject]@{ Id = $s.Key; Site = $s.Title; Url = $url; Action = $state; Libraries = $s.Libraries.Count
                       Files = (Local-Files $s).Count; Pages = @($Pages | Where-Object { $_.Site -eq $s.Alias }).Count; Access = $access }
}
$planRows | Format-Table -AutoSize | Out-Host
$listRows = $Lists | Where-Object { $a = $_.Site; Selected ($Sites | Where-Object { $_.Alias -eq $a }) }
Write-Host ("Lists: " + (($listRows | ForEach-Object { "$($_.Title) ($($_.Site))" }) -join ', '))
Write-Host "Owner: $OwnerEmail    Learner role: $LearnerRole"
if ($planRows | Where-Object Action -like 'BLOCKED*') {
    Write-Host "Some URLs are still held by deleted sites in the tenant recycle bin. Purge them first" -ForegroundColor Red
    Write-Host "(./Remove-Company.ps1 -Purge, or SharePoint admin centre > Sites > Deleted sites) or use another -SitePrefix." -ForegroundColor Red
    return
}
if ($Plan) { Write-Host "`nPlan only: nothing was changed." -ForegroundColor Yellow; return }

# ---- 2. sites -----------------------------------------------------------------------------
foreach ($s in $Sites | Where-Object { Selected $_ }) {
    $url = Site-Url $s.Alias
    if (Get-SiteOrNull $url) { Write-Host "Site exists: $url"; continue }
    Write-Host "Creating site $($s.Title) -> $url" -ForegroundColor Green
    try {
        New-PnPSite -Type CommunicationSite -Title $s.Title -Url $url -Description $s.Description -Owner $OwnerEmail -Wait | Out-Null
    } catch { Fail "create site $url" $_; continue }
    try {  # UK date format and London time zone
        Connect-Site $url
        $web = Get-PnPWeb -Includes RegionalSettings, RegionalSettings.TimeZones
        $web.RegionalSettings.LocaleId = 2057
        $tz = $web.RegionalSettings.TimeZones | Where-Object { $_.Id -eq 2 }
        if ($tz) { $web.RegionalSettings.TimeZone = $tz }
        $web.Update(); Invoke-PnPQuery
    } catch { Write-Host "    (regional settings left at default: $($_.Exception.Message))" -ForegroundColor DarkYellow }
    Connect-Site $AdminUrl
}

# ---- 3. hub -------------------------------------------------------------------------------
$hub = $Sites | Where-Object { $_.IsHub } | Select-Object -First 1
if ($hub) {
    Connect-Site $AdminUrl
    $hubUrl = Site-Url $hub.Alias
    if (Get-SiteOrNull $hubUrl) {
        try { Register-PnPHubSite -Site $hubUrl -ErrorAction Stop | Out-Null; Write-Host "Registered hub $hubUrl" }
        catch { Write-Host "Hub not registered (already a hub?): $($_.Exception.Message)" -ForegroundColor DarkYellow }
        foreach ($s in $Sites | Where-Object { -not $_.IsHub -and (Selected $_) }) {
            try { Add-PnPHubSiteAssociation -Site (Site-Url $s.Alias) -HubSite $hubUrl -ErrorAction Stop }
            catch { Write-Host "  hub association for $($s.Title): $($_.Exception.Message)" -ForegroundColor DarkYellow }
        }
    }
}

# ---- 4. libraries, metadata columns and files ----------------------------------------------
$Meta = @{}
if ((Test-Path $MetaCsv) -and -not $SkipMetadata) { Import-Csv $MetaCsv | ForEach-Object { $Meta[$_.Path.ToLower()] = $_ } }
foreach ($s in $Sites | Where-Object { Selected $_ }) {
    $url = Site-Url $s.Alias
    if (-not (Get-SiteOrNull $url)) { continue }
    Write-Host "Libraries on $($s.Title)" -ForegroundColor Cyan
    Connect-Site $url
    $webRel = (Get-PnPWeb).ServerRelativeUrl.TrimEnd('/')
    foreach ($lib in $s.Libraries) {
        $list = Find-List $lib.Url $lib.Title
        if (-not $list) {
            try {
                $list = New-PnPList -Title $lib.Title -Url $lib.Url -Template DocumentLibrary -OnQuickLaunch
                Write-Host "  + library $($lib.Title)"
            } catch { Fail "create library $($lib.Title) on $url" $_; continue }
        }
        if ($lib.Description) { try { Set-PnPList -Identity $list -Description $lib.Description | Out-Null } catch { } }
        if (-not $SkipMetadata) {
            $have = (Get-PnPField -List $list).InternalName
            foreach ($f in $MetaFields | Where-Object { $_.Internal -notin $have }) {
                try { Add-PnPField -List $list -DisplayName $f.Display -InternalName $f.Internal -Type $f.Type -AddToDefaultView | Out-Null }
                catch { Fail "add column $($f.Display) to $($lib.Title)" $_ }
            }
        }
        if ($SkipFiles) { continue }
        $root = (Get-PnPProperty -ClientObject $list -Property RootFolder).ServerRelativeUrl
        $libPath = $root.Substring($webRel.Length).TrimStart('/')
        $local = Join-Path $SpRoot $s.Folder $lib.Title
        if (-not (Test-Path $local)) { continue }
        $n = 0
        foreach ($file in Get-ChildItem $local -File -Recurse) {
            $relDir = [IO.Path]::GetRelativePath($local, $file.DirectoryName) -replace '\\', '/'
            $dest = if ($relDir -eq '.') { $libPath } else { "$libPath/$relDir" }
            $key = ([IO.Path]::GetRelativePath($SpRoot, $file.FullName) -replace '\\', '/').ToLower()
            $vals = @{ Modified = $file.LastWriteTime }
            $m = $Meta[$key]
            if ($m) {
                if ($m.Title) { $vals.Title = $m.Title }
                if ($m.Category) { $vals.FCDocType = $m.Category }
                if ($m.Classification) { $vals.FCClassification = $m.Classification }
                if ($m.Owner) { $vals.FCOwner = $m.Owner }
                if ($m.ReviewDate) { $vals.FCReviewDate = [datetime]::Parse($m.ReviewDate, $Inv) }
                if ($m.Summary) { $vals.FCSummary = $m.Summary }
            }
            try {
                Add-PnPFile -Path $file.FullName -Folder $dest -Values $vals -ErrorAction Stop | Out-Null
            } catch {
                $first = $_.Exception.Message
                try {
                    Add-PnPFile -Path $file.FullName -Folder $dest -ErrorAction Stop | Out-Null
                    Write-Host "    (uploaded without metadata: $($file.Name): $first)" -ForegroundColor DarkYellow
                } catch { Fail "upload $dest/$($file.Name)" $_; continue }
            }
            $n++
        }
        Write-Host "  ^ $n files -> $($lib.Title)"
    }
}

# ---- 5. pages and news posts ----------------------------------------------------------------
if (-not $SkipPages) {
    foreach ($pg in $Pages) {
        $s = $Sites | Where-Object { $_.Alias -eq $pg.Site }
        if (-not (Selected $s) -or -not (Get-SiteOrNull (Site-Url $pg.Site))) { continue }
        Connect-Site (Site-Url $pg.Site)
        $html = Get-Content -Raw -Encoding utf8 (Join-Path $PSScriptRoot $pg.File)
        $body = if ($html -match '(?s)<!--PAGE-BODY-->(.*)<!--/PAGE-BODY-->') { $Matches[1] } else { $html }
        try { Remove-PnPPage -Identity $pg.Name -Force -ErrorAction Stop } catch { }
        try {
            $promote = if ($pg.News) { 'NewsArticle' } else { 'None' }
            Add-PnPPage -Name $pg.Name -LayoutType Article -PromoteAs $promote -ErrorAction Stop | Out-Null
            Add-PnPPageTextPart -Page $pg.Name -Text $body -ErrorAction Stop | Out-Null
            Set-PnPPage -Identity $pg.Name -Title $pg.Title -Publish -ErrorAction Stop | Out-Null
            Write-Host "  + $(if ($pg.News) { 'news post' } else { 'page' }) $($pg.Title) ($($s.Title))"
        } catch { Fail "page $($pg.Name) on $($s.Title)" $_ }
    }
}

# ---- 6. lists from CSV ----------------------------------------------------------------------
if (-not $SkipLists) {
    foreach ($l in $Lists) {
        $s = $Sites | Where-Object { $_.Alias -eq $l.Site }
        if (-not (Selected $s) -or -not (Get-SiteOrNull (Site-Url $l.Site))) { continue }
        Connect-Site (Site-Url $l.Site)
        $list = Find-List $l.Url $l.Title
        if ($list -and $ReloadLists) {
            Remove-PnPList -Identity $list -Force; $list = $null
            Write-Host "  - removed list $($l.Title) to reload it"
        }
        if ($list) {
            $count = Get-PnPProperty -ClientObject $list -Property ItemCount
            if ($count -gt 0) { Write-Host "  list $($l.Title) already has $count items - skipped (use -ReloadLists to rebuild)"; continue }
        } else {
            try {
                $list = New-PnPList -Title $l.Title -Url $l.Url -Template GenericList -OnQuickLaunch
                Set-PnPField -List $list -Identity 'Title' -Values @{ Title = $l.Columns[0].Display } | Out-Null
                foreach ($c in $l.Columns | Select-Object -Skip 1) {
                    Add-PnPField -List $list -DisplayName $c.Display -InternalName $c.Internal -Type $c.Type -AddToDefaultView | Out-Null
                }
                Write-Host "  + list $($l.Title)"
            } catch { Fail "create list $($l.Title)" $_; continue }
        }
        $rows = @(Import-Csv (Join-Path $DataRoot $l.Csv) -Encoding utf8 | Select-Object -First $MaxListRows)
        $batch = New-PnPBatch
        foreach ($r in $rows) {
            $t = [string]$r.($l.Columns[0].Name)
            $vals = @{ Title = $t.Substring(0, [Math]::Min(255, $t.Length)) }
            foreach ($c in $l.Columns | Select-Object -Skip 1) {
                $v = $r.($c.Name)
                if ([string]::IsNullOrWhiteSpace($v)) { continue }
                switch ($c.Type) {
                    'Boolean'  { $v = $v -in @('1', 'true', 'True', 'Yes') }
                    'Number'   { $d = 0.0; if ([double]::TryParse($v, [Globalization.NumberStyles]::Float, $Inv, [ref]$d)) { $v = $d } else { continue } }
                    'DateTime' { $dt = [datetime]::MinValue; if ([datetime]::TryParse($v, $Inv, [Globalization.DateTimeStyles]::None, [ref]$dt)) { $v = $dt } else { continue } }
                    'Text'     { if ($v.Length -gt 255) { $v = $v.Substring(0, 252) + '...' } }
                }
                $vals[$c.Internal] = $v
            }
            try { Add-PnPListItem -List $list -Values $vals -Batch $batch | Out-Null }
            catch { Fail "queue row $($vals.Title) for $($l.Title)" $_ }
        }
        # Invoke-PnPBatch doesn't throw on failed rows: it returns one result per failure
        $bad = @(Invoke-PnPBatch -Batch $batch)
        if ($bad.Count) {
            $Failures.Add("$($bad.Count) of $($rows.Count) rows failed for list $($l.Title): $($bad[0].ErrorMessage)")
            Write-Host "    ! $($bad.Count) rows failed for $($l.Title): $($bad[0].ErrorMessage)" -ForegroundColor Red
        }
        Write-Host "    $($rows.Count - $bad.Count) rows -> $($l.Title)"
    }
}

# ---- 7. access ------------------------------------------------------------------------------
foreach ($s in $Sites | Where-Object { Selected $_ }) {
    $groups = if ($SiteAccess.ContainsKey($s.Key)) { @($SiteAccess[$s.Key]) } elseif ($LearnerGroup) { @($LearnerGroup) } else { @() }
    if (-not $groups -or -not (Get-SiteOrNull (Site-Url $s.Alias))) { continue }
    $logins = foreach ($g in $groups) { try { @{ Name = $g; Login = (Resolve-GroupLogin $g) } } catch { Fail "find/create group $g" $_ } }
    Connect-Site (Site-Url $s.Alias)
    $spGroup = if ($LearnerRole -eq 'Edit') { Get-PnPGroup -AssociatedMemberGroup } else { Get-PnPGroup -AssociatedVisitorGroup }
    foreach ($g in $logins | Where-Object { $_ }) {
        try { Add-PnPGroupMember -Group $spGroup -LoginName $g.Login -ErrorAction Stop; Write-Host "  $($g.Name) -> $($s.Title) ($($spGroup.Title))" }
        catch { Fail "add $($g.Name) to $($s.Title)" $_ }
    }
}

# ---- done -----------------------------------------------------------------------------------
$hubAlias = if ($hub) { $hub.Alias } else { $Sites[0].Alias }
Write-Host "`nDone. Hub: $(Site-Url $hubAlias)" -ForegroundColor Cyan
if ($Failures.Count) {
    Write-Host "$($Failures.Count) step(s) failed - see above or $log. Fix the cause and re-run; finished steps are skipped or overwritten." -ForegroundColor Red
    $Failures | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
} else { Write-Host "No failures. Check it with: ./Test-Company.ps1 -TenantName $TenantName -ClientId $ClientId -SitePrefix $SitePrefix" -ForegroundColor Green }
Write-Host "Microsoft 365 Copilot and search can take several hours (occasionally a day) to index new content." -ForegroundColor Yellow

} finally { if (-not $Plan) { try { Stop-Transcript | Out-Null } catch { } } }
