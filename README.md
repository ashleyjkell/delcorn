# Delcorn training pack

Delcorn is an independent training provider delivering levy-funded apprenticeships and commercial programmes in AI, data, digital, leadership and people practice to large UK employers. Delivery is fully remote, built around expert skills coaches, live workshops and the Aptiva e-portfolio.

Delcorn is **fictional**: a practice environment for Microsoft 365 Copilot training. Every person,
client, supplier and figure is invented.

**Live site:** https://ashleyjkell.github.io/delcorn/ (dashboard plus a download of the full pack).

## How it's built
`spec/` holds the JSON world model, datasets and content. The builder in `tools/fictional-company` renders it into
the pack, and a GitHub Actions workflow rebuilds and publishes the site on every push.

```
pip install -r tools/fictional-company/requirements.txt
python tools/fictional-company/scripts/build_pack.py .
```

To load it into a Microsoft 365 tenant, see `M365 Provisioning/README.md` inside the pack.
