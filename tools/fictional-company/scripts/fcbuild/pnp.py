"""Generate the PnP.PowerShell scripts that provision, check, secure and remove a pack in a Microsoft 365 tenant."""
import csv
import re
from pathlib import Path

PS_DIR = Path(__file__).parent / "ps"
SCRIPTS = ("Provision-SharePoint.ps1", "Remove-Company.ps1", "Test-Company.ps1", "Set-Access.ps1")
# built-in list fields a custom column must not reuse as its internal name
RESERVED = {"title", "id", "created", "modified", "author", "editor", "attachments", "contenttype", "contenttypeid",
            "order", "guid", "version", "path", "name", "type", "edit", "linktitle", "docicon", "fileref", "fileleafref",
            "uniqueid", "scopeid", "owshiddenversion", "workflowversion", "itemchildcount", "folderchildcount"}


def _ps(s):
    return "'" + str(s).replace("'", "''") + "'"


def internal_name(col):
    parts = re.split(r"[^A-Za-z0-9]+", col)
    n = "".join(p[:1].upper() + p[1:] for p in parts if p)
    if not n or not n[0].isalpha():
        n = "F" + n
    if n.lower() in RESERVED:
        n += "Value"
    return n[:32]


def display_name(col):
    """learner_id -> Learner ID, est_value_gbp -> Est value (£)"""
    words = [w for w in re.split(r"[_\s]+", col) if w]
    gbp = bool(words) and words[-1].lower() == "gbp"
    if gbp:
        words = words[:-1]
    words = [w.upper() if w.lower() in ("id", "uprn", "sla", "nps", "rag", "vat", "epa", "kpi", "it", "hr", "uk", "otj")
             else w for w in words]
    s = " ".join(words)
    s = s[:1].upper() + s[1:]
    return (s + " (£)") if gbp else s or col


def write_pnp(sites, lists, out_dir, company, prefix, pages=(), file_meta=()):
    """sites: [{key, title, alias, folder, description, libraries:[{title, url, description}], hub}]
    lists: [{site_alias, title, url, csv, columns:[(name, display, internal, type)]}]
    pages: [{site_alias, name, title, news, file}]   file relative to out_dir
    file_meta: [{Path, Title, Category, Classification, Owner, ReviewDate, Summary}]  Path relative to SharePoint/"""
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    site_ps = []
    for s in sites:
        libs = ", ".join("@{Title=%s; Url=%s; Description=%s}" % (_ps(l["title"]), _ps(l["url"]), _ps(l.get("description", "")[:250]))
                         for l in s["libraries"] if not l.get("pages"))
        site_ps.append("    @{Key=%s; Title=%s; Alias=%s; Folder=%s; Description=%s; IsHub=$%s; Libraries=@(%s)}" % (
            _ps(s["key"]), _ps(s["title"]), _ps(s["alias"]), _ps(s["folder"]), _ps(s.get("description", "")[:240]),
            "true" if s.get("hub") else "false", libs))
    list_ps = []
    for l in lists:
        cols = ", ".join("@{Name=%s; Display=%s; Internal=%s; Type=%s}" % tuple(_ps(x) for x in c) for c in l["columns"])
        list_ps.append("    @{Site=%s; Title=%s; Url=%s; Csv=%s; Columns=@(%s)}" % (
            _ps(l["site_alias"]), _ps(l["title"]), _ps(l["url"]), _ps(l["csv"]), cols))
    page_ps = ["    @{Site=%s; Name=%s; Title=%s; News=$%s; File=%s}" % (
        _ps(p["site_alias"]), _ps(p["name"]), _ps(p["title"]), "true" if p.get("news") else "false", _ps(p["file"])) for p in pages]
    subs = {"__NAME__": company["fictional_name"].replace("'", "''"), "__PREFIX__": prefix,
            "__SITES__": "\n".join(site_ps), "__LISTS__": "\n".join(list_ps), "__PAGES__": "\n".join(page_ps)}
    for name in SCRIPTS:
        text = (PS_DIR / name).read_text(encoding="utf-8")
        for k, v in subs.items():
            text = text.replace(k, v)
        (out / name).write_text(text, encoding="utf-8-sig")
    if file_meta:
        with open(out / "file-metadata.csv", "w", newline="", encoding="utf-8") as f:
            w = csv.DictWriter(f, fieldnames=["Path", "Title", "Category", "Classification", "Owner", "ReviewDate", "Summary"])
            w.writeheader()
            w.writerows(file_meta)
    (out / "README.md").write_text(_readme(sites, lists, pages, company, prefix), encoding="utf-8")
    return out / "Provision-SharePoint.ps1"


def _readme(sites, lists, pages, company, prefix):
    name = company["fictional_name"]
    rows = "\n".join(f"| `{s['key']}` | {s['title']}{' (hub)' if s.get('hub') else ''} | /sites/{prefix}-{s['alias']} | "
                     f"{', '.join(l['title'] for l in s['libraries'] if not l.get('pages'))} |" for s in sites)
    return f"""# Putting {name} into Microsoft 365

Everything in this pack is **fictional** training data. Use a training or developer tenant, not a production tenant.
The full step-by-step guide (including a small smoke-test company to try first) is in the skill repo:
`references/tenant-guide.md`.

| Script | What it does |
|---|---|
| `Provision-SharePoint.ps1` | Creates the sites, hub, libraries, files, pages, lists and learner access. `-Plan` shows what it would do. Safe to re-run. |
| `Test-Company.ps1` | Read-only check that every library, list and page arrived. |
| `Set-Access.ps1` | Limits a site, library, folder, file or page to named groups or users (or resets it). |
| `Remove-Company.ps1` | Deletes this company's sites only. `-Plan` to preview, `-Purge` to free the URLs. |

## One-off setup (per tenant)

```powershell
# PowerShell 7.4 or later:  winget install Microsoft.PowerShell
Install-Module PnP.PowerShell -Scope CurrentUser
Register-PnPEntraIDAppForInteractiveLogin -ApplicationName "PnP Training Provisioning" -Tenant <tenant>.onmicrosoft.com
# Sign in as a Global Admin, consent, and note the Client ID it prints.
```

## Provision

```powershell
cd "M365 Provisioning"
./Provision-SharePoint.ps1 -TenantName <tenant> -ClientId <client-id> -Plan          # preview, changes nothing
./Provision-SharePoint.ps1 -TenantName <tenant> -ClientId <client-id> -LearnerGroup "{name} Learners"
./Test-Company.ps1 -TenantName <tenant> -ClientId <client-id>
```

Options: `-SitePrefix XYZ` (default `{prefix}`; use one per cohort), `-OnlySites hub,finance`, `-SkipFiles`, `-SkipLists`,
`-SkipPages`, `-SkipMetadata`, `-ReloadLists`, `-MaxListRows 300`, `-LearnerRole Read|Edit`,
`-SiteAccess @{{ finance = 'Finance Team'; people = 'HR Team','Trainers' }}` (those sites get only the named groups).
Each run writes `provision-<date>.log` here.

## Limit access

New communication sites are private to their owners until you add people. `-LearnerGroup` adds one group to every
site; `-SiteAccess` gives particular sites to particular groups instead. For finer control:

```powershell
./Set-Access.ps1 -TenantName <tenant> -ClientId <id> -Site finance -Group "Finance Team" -Exclusive
./Set-Access.ps1 -TenantName <tenant> -ClientId <id> -Site people -Library "Employee Records" -Folder "Disciplinary" -Group "HR Team" -Exclusive
./Set-Access.ps1 -TenantName <tenant> -ClientId <id> -Site hub -Page "<page-name>" -User someone@<tenant>.onmicrosoft.com -Exclusive
./Set-Access.ps1 -TenantName <tenant> -ClientId <id> -Site people -Library "Employee Records" -Folder "Disciplinary" -Reset
```
Copilot only uses content the signed-in person can open, so these controls also decide what Copilot can see.

## Remove

```powershell
./Remove-Company.ps1 -TenantName <tenant> -ClientId <client-id> -Plan
./Remove-Company.ps1 -TenantName <tenant> -ClientId <client-id> -Purge -RemoveGroup "{name} Learners"
```

## What gets created

| Id | Site | URL | Libraries |
|---|---|---|---|
{rows}

SharePoint lists: {", ".join(f"{l['title']} ({l['site_alias']})" for l in lists) or "none"}
Pages and news posts: {len(pages)}

## Not provisioned automatically
* **Emails** (`Communications/Email/*.eml`, `Communications/Shared Mailboxes/`): drag them into an Outlook folder or
  a shared mailbox. Every ordinary thread also has a Word copy in a *Communications Archive* library.
* **Teams chats**: Teams history can't be imported; each chat is uploaded as a Word transcript instead.
* **Calendar** (`Communications/Calendar/*.ics`): open or import into Outlook.
* **Databases**: the SQLite database, CSVs and Excel workbook are for Power BI, Dataverse, Copilot Studio or Excel.

New content can take a few hours (occasionally a day) to appear in Microsoft 365 Copilot and search.
"""


def _is_date(v):
    return isinstance(v, str) and re.match(r"^\d{4}-\d{2}-\d{2}([T ]\d{2}:\d{2}(:\d{2})?)?$", v) is not None


def list_columns(meta, conn=None):
    """(csv name, display name, internal name, SharePoint field type) per column. Types come from the values."""
    sample = {}
    if conn is not None:
        cur = conn.execute(f'SELECT * FROM "{meta["name"]}" LIMIT 500')
        names = [d[0] for d in cur.description]
        rows = cur.fetchall()
        sample = {c: [r[i] for r in rows if r[i] not in (None, "")] for i, c in enumerate(names)}
    cols, used = [], set()
    for c in meta["columns"]:
        t = meta["types"].get(c, "TEXT")
        vals = sample.get(c, [])
        if t in ("INTEGER", "REAL"):
            ptype = "Boolean" if vals and t == "INTEGER" and set(vals) <= {0, 1} and re.search(
                r"(^is_|^has_|_met$|_flag$|in_target|in_place|^overdue$|_yn$|^escalated|^vulnerab)", c) else "Number"
        elif vals and all(_is_date(v) for v in vals):
            ptype = "DateTime"
        elif vals and max(len(str(v)) for v in vals) > 200 or re.search(r"(notes|description|comment|summary)", c.lower()):
            ptype = "Note"
        else:
            ptype = "Text"
        inn = internal_name(c)
        base, k = inn, 2
        while inn.lower() in used:
            inn = f"{base[:30]}{k}"
            k += 1
        used.add(inn.lower())
        cols.append((c, display_name(c), inn, ptype))
    return cols


def lib_url(title):
    return re.sub(r"[^A-Za-z0-9]", "", title.title())[:50] or "Documents"
