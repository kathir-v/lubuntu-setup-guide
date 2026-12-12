# Lubuntu 26.04 Post-Install Guide

A static documentation page (HTML + CSS + a little JS) with copy-ready commands and downloadable setup scripts, hosted on GitHub Pages. Targets **Lubuntu 26.04 LTS (LXQt)**.

> The local folder is still named `xubuntu-setup-guide`. You can rename it (and the GitHub repo) to `lubuntu-setup-guide` — nothing in the code depends on the folder name.

## Structure

```
lubuntu-setup-guide/
├── .github/workflows/pages.yml   # lint scripts, generate checksums, deploy
├── site/                         # everything in here is published
│   ├── index.html                # the guide (edit this)
│   ├── remote.html               # remote-site page (tinyurl): USB files, install, bootstrap
│   ├── assets/style.css
│   ├── assets/app.js             # TOC, numbering, copy buttons
│   ├── usb/                      # goes into the "site" folder on the USB stick (ADR-0010)
│   │   ├── install.sh            # guided install from the stick (asks Wi-Fi name + passwords)
│   │   ├── site.conf             # per-site settings, NO secrets (public: Wi-Fi name left blank)
│   │   └── SHA256SUMS            # regenerated on every deploy
│   └── scripts/
│       ├── bootstrap-remote.sh   # run first after install, at the machine's keyboard
│       └── SHA256SUMS            # regenerated on every deploy
└── README.md
```

## Editing the guide

- Each step is one `<section class="step" id="...">` block in `site/index.html`.
- **To reorder**, move the whole block. Section numbers and the sidebar are generated automatically.
- **To add a code block**, use `<pre><code>your commands</code></pre>`. A Copy button is added automatically. Escape `&` as `&amp;`, `<` as `&lt;` and `>` as `&gt;`.
- **To add a script**, put the `.sh` file in `site/scripts/` and copy a `<li>` in the Downloads section.
- `__SITE__` inside a code block is replaced with the live site URL.

## Preview locally (Windows)

```powershell
cd site
python -m http.server 8000
# open http://localhost:8000
```

## Publish (one-time setup)

1. Create a **public** GitHub repo, e.g. `lubuntu-setup-guide`, and push this folder to it.
2. Repo **Settings → Pages → Build and deployment → Source: GitHub Actions**.
3. Push to `main`. The site appears at `https://<your-user>.github.io/lubuntu-setup-guide/`.
4. Recommended: **Settings → Branches →** add protection for `main` (require PRs), because other machines download these scripts.

## Security notes

- The repo and site are public. Never put secrets, tokens, internal hostnames, emails or IP addresses in scripts.
- Scripts are linted with ShellCheck on every deploy. If ShellCheck fails, the site isn't updated.
- Users can verify downloads with `sha256sum --check --ignore-missing SHA256SUMS`.
