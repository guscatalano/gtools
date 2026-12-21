# gtools

One place to get my Windows tools. **Website:** https://guscatalano.github.io/gtools

## Install

**PowerShell** (any Windows 10/11 machine, no prerequisites):

```powershell
irm https://guscatalano.github.io/gtools/install.ps1 | iex
```

That opens a menu. To install specific tools directly:

```powershell
& ([scriptblock]::Create((irm https://guscatalano.github.io/gtools/install.ps1))) gterminal heisenberg
```

Either way you get a `gtools` command afterwards:

| Command | What it does |
|---|---|
| `gtools` | Pick tools from a menu |
| `gtools <id> ...` | Install or update those tools |
| `gtools update` | Update everything gtools installed |
| `gtools list` | Show every tool, its latest version and what you have |
| `gtools remove <id> ...` | Uninstall |

Installers (msi, setup.exe) install the normal way. Portable tools go to
`%LOCALAPPDATA%\Programs\gtools`, with command-line tools on your PATH and apps in the Start menu
under *gtools*. Every download is checked against the SHA256 that GitHub publishes for it.

**Launcher app:** `gtools launcher` (or download it from the website) installs a small Windows app
that lists every tool and installs, updates, uninstalls and opens them. It runs the same script as
the `gtools` command, so either one sees what the other installed.

**Scoop** (tools that don't need an installer):

```powershell
scoop bucket add gtools https://github.com/guscatalano/gtools
scoop install gtools/heisenberg
```

**winget:** `winget install -e --id GusCatalano.<Name>`, once a tool's manifest is accepted into
winget (see below). The website shows which ones are.

## How it works

[`tools.json`](tools.json) is the only file edited by hand. It lists each tool, its repo, its
category and which release asset to install (as a wildcard pattern, so it keeps working as
versions change).

[`scripts/Build-Catalog.ps1`](scripts/Build-Catalog.ps1) looks up each tool's latest GitHub release
and generates:

- `_site/catalog.json`: the resolved catalog (versions, download URLs, SHA256s) that the website,
  the install script and the launcher all read. Deployed to GitHub Pages with the rest of `site/`.
- `bucket/`: the Scoop bucket, for tools with a portable or zip build.
- `winget/manifests/`: winget manifests for every tool that has a single installer file.

[The workflow](.github/workflows/build.yml) runs this on every change, every 6 hours, and on
demand, so a new release of any tool shows up everywhere without touching this repo.

### Add a tool

1. Add an entry to `tools.json`. `windows.x64` (and optionally `arm64`) says which asset to install:
   - `msi` or `nsis`: an installer, run silently.
   - `portable`: one or more `.exe` files. `bin` lists command-line tools to put on PATH; `gui`
     names the app to add to the Start menu. Use `"as"` to rename a file.
   - `zip`: extracted as-is, with `bin` and `gui` working the same way.
2. Tools without a release yet get `"status": "soon"`. The build warns once they have a release.
3. Run the build locally to check it:

   ```powershell
   $env:GITHUB_TOKEN = gh auth token
   ./scripts/Build-Catalog.ps1 -Strict
   ```

### Get a tool into winget

The generated manifests pass `winget validate`, but getting into the public `winget install`
needs a pull request to [microsoft/winget-pkgs](https://github.com/microsoft/winget-pkgs), which
Microsoft reviews. For a first submission:

```powershell
wingetcreate submit winget/manifests/g/GusCatalano/<Name>/<version>
```

After that, new versions can be submitted the same way (or automated per tool repo with
`wingetcreate update` or Komac). The website switches that tool's winget command on as soon as
it's published.

### Release the launcher

The launcher's source is in [`launcher/`](launcher) (WinUI 3, unpackaged, self-contained). Push a
tag to release it:

```powershell
git tag launcher-v0.2.0; git push origin launcher-v0.2.0
```

[The release workflow](.github/workflows/launcher.yml) builds x64 and ARM64 zips, publishes the
release and rebuilds the catalog. To try it locally:
`dotnet run --project launcher -p:Platform=x64`.

### Faster updates

The schedule picks up new releases within 6 hours. To update immediately, a tool's release
workflow can send a dispatch (needs a token with access to this repo):

```bash
gh api repos/guscatalano/gtools/dispatches -f event_type=tool-released
```
