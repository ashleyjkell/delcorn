"""SharePoint site pages and news posts -> standalone branded HTML (the PnP script turns them into real pages)."""
import html

from .common import uk_date
from .preview import blocks_html


def page_name(item, ctx):
    from .common import slugify
    return item.get("page_name") or slugify(ctx.fill(item["title"]))[:80]


def render_page(item, ctx, path):
    b = ctx.brand
    title = ctx.fill(item["title"])
    author = ctx.person(item.get("author")) if item.get("author") else {}
    when = uk_date(item.get("created") or item.get("modified") or ctx.company["as_of"])
    byline = f"{html.escape(author.get('name', ''))}{', ' + html.escape(author.get('title', '')) if author.get('title') else ''} · {when}"
    lead = f"<p><em>{html.escape(ctx.fill(item['summary']))}</em></p>" if item.get("summary") else ""
    body = lead + blocks_html(item.get("blocks", []), ctx)
    kind = "News" if item.get("news") else "Page"
    doc = f"""<!DOCTYPE html>
<html lang="en-GB"><head><meta charset="utf-8"><title>{html.escape(title)}</title>
<meta name="description" content="{html.escape(ctx.fill(item.get('summary', '')))}">
<style>
body{{font-family:'Segoe UI',Arial,sans-serif;margin:0;color:#242424;background:#faf9f8}}
header{{background:{b['primary']};color:#fff;padding:28px 40px}}
header small{{opacity:.85;text-transform:uppercase;letter-spacing:.08em}}
header h1{{margin:6px 0 4px;font-size:30px}}
main{{max-width:860px;margin:24px auto;background:#fff;padding:28px 40px;box-shadow:0 1px 3px rgba(0,0,0,.1)}}
table{{border-collapse:collapse;width:100%;margin:12px 0}} th,td{{border:1px solid #ddd;padding:6px 8px;text-align:left;font-size:14px}}
th{{background:{b.get('light', '#f3f2f1')}}} blockquote{{border-left:4px solid {b['accent']};margin:12px 0;padding:4px 14px;color:#444}}
.pv-callout{{background:{b.get('light', '#f3f2f1')};padding:12px 16px;border-left:4px solid {b['secondary']}}}
footer{{text-align:center;color:#777;font-size:12px;padding:20px}}
</style></head><body>
<header><small>{html.escape(ctx.company['fictional_name'])} · {kind}</small><h1>{html.escape(title)}</h1><div>{byline}</div></header>
<main><!--PAGE-BODY-->{body}<!--/PAGE-BODY--></main>
<footer>Fictional training data. {html.escape(ctx.company['legal_name'])} is not a real organisation.</footer>
</body></html>"""
    path.write_text(doc, encoding="utf-8")
