#!/usr/bin/env python3
"""Roll builder improvements out to every company repo listed in companies.json.

For each company it: pulls the repo (cloning it next to the others if it isn't there), re-vendors the builder into
tools/ (same as --init-deploy, so the workflow, pins and VERSION are refreshed too), rebuilds the pack, refuses to
continue if the build has warnings, then commits. Nothing is pushed unless you pass --push.

Usage:
    python scripts/sync_companies.py                     # all companies: update, build, commit locally
    python scripts/sync_companies.py --only delcorn,tupa # some companies
    python scripts/sync_companies.py --push              # ... and push (each push redeploys that company's site)
    python scripts/sync_companies.py --status            # show which builder version each company is on
    python scripts/sync_companies.py --no-build          # skip the verification build (not recommended)

The same job runs in GitHub Actions (.github/workflows/sync-companies.yml), which opens a pull request on each
company repo instead of pushing to main.
"""
import json
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "scripts" / "build_pack.py"
sys.path.insert(0, str(ROOT / "scripts"))
from build_pack import builder_version  # noqa: E402

GIT_ID = ["-c", "user.name=" + os.environ.get("SYNC_GIT_NAME", ""), "-c", "user.email=" + os.environ.get("SYNC_GIT_EMAIL", "")]


def git(ws, *args, check=True):
    ident = GIT_ID if os.environ.get("SYNC_GIT_NAME") else []
    r = subprocess.run(["git", *ident, "-C", str(ws), *args], capture_output=True, text=True)
    if check and r.returncode:
        raise RuntimeError(f"git {' '.join(args)} failed in {ws}:\n{r.stderr.strip()}")
    return r.stdout.strip()


def workspace(c):
    p = Path(os.path.expanduser(c.get("path") or f"~/fictional-companies/{c['name']}"))
    if not (p / ".git").exists():
        print(f"  cloning {c['repo']} -> {p}")
        p.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["git", "clone", f"https://github.com/{c['repo']}.git", str(p)], check=True)
    return p


def vendored_version(ws):
    v = ws / "tools" / "fictional-company" / "VERSION"
    return v.read_text(encoding="utf-8").strip() if v.exists() else "(none)"


def sync(c, push, build):
    ws = workspace(c)
    print(f"\n== {c['name']} ({ws})")
    if git(ws, "status", "--porcelain", "--untracked-files=no"):
        print("  ! has uncommitted changes - commit or stash them first; skipped")
        return False
    git(ws, "pull", "--ff-only", check=False)
    before = vendored_version(ws)
    subprocess.run([sys.executable, str(BUILD), "--init-deploy", str(ws)], check=True, capture_output=True)
    if build:
        r = subprocess.run([sys.executable, str(BUILD), str(ws), "--no-zip"], capture_output=True, text=True)
        report = (ws / "build" / "build_report.txt")
        text = report.read_text(encoding="utf-8") if report.exists() else r.stdout + r.stderr
        if r.returncode or "Warnings (0)" not in text:
            print("  ! build failed or has warnings - not committed. Fix the spec (or the builder) and re-run:")
            print("    " + "\n    ".join(text.splitlines()[-12:]))
            return False
        print("  " + next((l for l in text.splitlines() if l.startswith("Documents in SharePoint")), "built"))
    paths = [x for x in ("tools", ".github", ".gitignore", ".gitattributes", ".cache", "README.md") if (ws / x).exists()]
    git(ws, "add", "-A", *paths)
    if not git(ws, "status", "--porcelain"):
        print(f"  already up to date ({before})")
        return True
    after = vendored_version(ws)
    git(ws, "commit", "-m", f"Update builder to {after}")
    print(f"  committed builder {before} -> {after}")
    if push:
        git(ws, "push")
        print("  pushed (the site redeploys in a few minutes)")
    return True


def main():
    args = sys.argv[1:]
    cfg = json.loads((ROOT / "companies.json").read_text(encoding="utf-8"))["companies"]
    only = next((a.split("=", 1)[1] if "=" in a else args[args.index(a) + 1] for a in args if a.startswith("--only")), None)
    if only:
        names = {n.strip() for n in only.split(",")}
        cfg = [c for c in cfg if c["name"] in names]
    if "--status" in args:
        print(f"company-gen builder: {builder_version()}")
        for c in cfg:
            p = Path(os.path.expanduser(c.get("path", "")))
            print(f"  {c['name']:<12} {vendored_version(p) if p.exists() else '(not cloned)'}")
        return
    if builder_version().endswith("-dirty"):
        print("! company-gen has uncommitted changes: commit them first so each company records a real builder version.")
    ok = [sync(c, "--push" in args, "--no-build" not in args) for c in cfg]
    print(f"\n{sum(ok)}/{len(ok)} companies up to date")
    sys.exit(0 if all(ok) else 1)


if __name__ == "__main__":
    main()
