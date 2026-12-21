#Requires -Version 7
<#
.SYNOPSIS
  Resolves every tool in tools.json against its latest GitHub release and generates:
    _site/            the website (site/* plus catalog.json), ready for GitHub Pages
    bucket/           the Scoop bucket (one manifest per tool that has a portable or zip build)
    winget/manifests/ winget manifests, ready to submit to microsoft/winget-pkgs

.DESCRIPTION
  Uses GITHUB_TOKEN or GH_TOKEN when set (60 requests an hour without one, which is not enough).
  A tool whose release or assets can't be resolved is reported and left out of that run; the
  build only fails when -Strict is passed.
#>
[CmdletBinding()]
param(
    [string]$Root = (Split-Path $PSScriptRoot -Parent),
    [switch]$Strict
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 1  # optional keys in tools.json read as $null

$config = Get-Content (Join-Path $Root 'tools.json') -Raw | ConvertFrom-Json -AsHashtable
$token = $env:GITHUB_TOKEN ?? $env:GH_TOKEN
$headers = @{ 'Accept' = 'application/vnd.github+json'; 'X-GitHub-Api-Version' = '2022-11-28'; 'User-Agent' = 'gtools-catalog' }
if ($token) { $headers.Authorization = "Bearer $token" }
$problems = [System.Collections.Generic.List[string]]::new()

function Invoke-GitHub([string]$Path, [switch]$AllowMissing) {
    try {
        return Invoke-RestMethod -Uri "https://api.github.com/$Path" -Headers $headers
    } catch {
        $status = $_.Exception.Response.StatusCode.value__
        if ($AllowMissing -and $status -eq 404) { return $null }
        throw "GitHub API $Path failed ($status): $($_.Exception.Message)"
    }
}

function Write-Problem([string]$Message) {
    $problems.Add($Message)
    if ($env:GITHUB_ACTIONS) { Write-Host "::warning::$Message" } else { Write-Warning $Message }
}

function ConvertTo-YamlString([string]$Value) { "'" + $Value.Replace("'", "''") + "'" }

function Get-ArchSpec($Spec, $Assets) {
    # Turns { kind, files:[{asset, as}], bin, gui } into resolved files with url + sha256, or $null.
    $files = foreach ($f in $Spec.files) {
        $found = @($Assets | Where-Object { $_.name -like $f.asset })
        if ($found.Count -ne 1) {
            throw "asset pattern '$($f.asset)' matched $($found.Count) files"
        }
        $a = $found[0]
        if (-not $a.digest -or $a.digest -notlike 'sha256:*') { throw "asset '$($a.name)' has no sha256 digest" }
        [ordered]@{
            name   = $a.name
            as     = $f.as ?? $a.name
            url    = $a.browser_download_url
            sha256 = $a.digest.Substring(7).ToUpperInvariant()
            size   = $a.size
        }
    }
    [ordered]@{
        kind  = $Spec.kind
        files = @($files)
        bin   = @($Spec.bin ?? @())
        gui   = $Spec.gui
    }
}

# --- Resolve ------------------------------------------------------------------------------------

$resolved = foreach ($t in $config.tools) {
    $entry = [ordered]@{
        id        = $t.id
        name      = $t.name
        repo      = $t.repo
        repoUrl   = "https://github.com/$($t.repo)"
        category  = $t.category
        summary   = $t.summary
        platforms = @($t.platforms ?? @('windows'))
        status    = $t.status ?? 'available'
    }
    if ($entry.status -eq 'soon') {
        $rel = Invoke-GitHub "repos/$($t.repo)/releases/latest" -AllowMissing
        if ($rel) { Write-Problem "$($t.id) is marked 'soon' but has release $($rel.tag_name): add its assets to tools.json" }
        $entry
        continue
    }

    Write-Host "Resolving $($t.id) ($($t.repo))"
    try {
        $rel = Invoke-GitHub "repos/$($t.repo)/releases/latest" -AllowMissing
        if (-not $rel) { throw 'no published release' }
        $repoInfo = Invoke-GitHub "repos/$($t.repo)"

        # "v1.2.3" and prefixed tags like "launcher-v1.2.3" both become "1.2.3".
        $entry.version = $rel.tag_name -replace '^(.*-)?[vV](?=\d)', ''
        $entry.tag = $rel.tag_name
        $entry.published = $rel.published_at
        $entry.releaseUrl = $rel.html_url
        $lic = $repoInfo.license
        $entry.license = if ($lic -and $lic.spdx_id -and $lic.spdx_id -ne 'NOASSERTION') { $lic.spdx_id } else { $null }

        $entry.windows = [ordered]@{}
        foreach ($arch in $t.windows.Keys) { $entry.windows[$arch] = Get-ArchSpec $t.windows[$arch] $rel.assets }

        # Scoop installs portable and zip builds only. A tool can give a separate scoop spec.
        $scoopSrc = $t.scoop ?? $t.windows
        $scoop = [ordered]@{}
        foreach ($arch in $scoopSrc.Keys) {
            if ($scoopSrc[$arch].kind -in 'portable', 'zip') { $scoop[$arch] = Get-ArchSpec $scoopSrc[$arch] $rel.assets }
        }
        $entry.scoop = $scoop.Count -gt 0
        $entry._scoop = $scoop

        $entry.wingetId = $t.wingetId ?? ("$($config.wingetPrefix)." + ($t.name -replace '[^A-Za-z0-9]', ''))
        $pkgPath = "manifests/$($config.wingetPrefix.Substring(0,1).ToLowerInvariant())/$($entry.wingetId -replace '\.', '/')"
        $entry.winget = $null -ne (Invoke-GitHub "repos/microsoft/winget-pkgs/contents/$pkgPath" -AllowMissing)
        $entry
    } catch {
        Write-Problem "$($t.id): $($_.Exception.Message); left out of this build"
    }
}
$resolved = @($resolved)

# --- Website ------------------------------------------------------------------------------------

$site = Join-Path $Root '_site'
if (Test-Path $site) { Remove-Item $site -Recurse -Force }
Copy-Item (Join-Path $Root 'site') $site -Recurse

$catalog = [ordered]@{
    generated  = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    siteUrl    = $config.siteUrl
    repo       = $config.repo
    categories = $config.categories
    tools      = @($resolved | ForEach-Object {
            $c = [ordered]@{}
            foreach ($k in $_.Keys) { if (-not $k.StartsWith('_')) { $c[$k] = $_[$k] } }
            $c
        })
}
$catalog | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $site 'catalog.json') -Encoding utf8NoBOM

# --- Scoop bucket -------------------------------------------------------------------------------

$bucket = Join-Path $Root 'bucket'
if (Test-Path $bucket) { Remove-Item $bucket -Recurse -Force }
New-Item $bucket -ItemType Directory | Out-Null
$scoopArch = @{ x64 = '64bit'; arm64 = 'arm64' }

foreach ($t in $resolved | Where-Object { $_.status -eq 'available' -and $_.scoop }) {
    $archBlock = [ordered]@{}
    $bin = @(); $gui = $null
    foreach ($arch in $t._scoop.Keys) {
        $spec = $t._scoop[$arch]
        $urls = @($spec.files | ForEach-Object { if ($_.as -ne $_.name) { "$($_.url)#/$($_.as)" } else { $_.url } })
        $hashes = @($spec.files | ForEach-Object { $_.sha256.ToLowerInvariant() })
        $archBlock[$scoopArch[$arch]] = [ordered]@{
            url  = if ($urls.Count -eq 1) { $urls[0] } else { $urls }
            hash = if ($hashes.Count -eq 1) { $hashes[0] } else { $hashes }
        }
        $bin = $spec.bin; $gui = $spec.gui
    }
    $manifest = [ordered]@{
        version      = $t.version
        description  = $t.summary
        homepage     = $t.repoUrl
        license      = $t.license ?? 'Unknown'
        architecture = $archBlock
    }
    if ($bin.Count) { $manifest.bin = if ($bin.Count -eq 1) { $bin[0] } else { $bin } }
    if ($gui) { $manifest.shortcuts = @(, @($gui, $t.name)) }
    $manifest | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $bucket "$($t.id).json") -Encoding utf8NoBOM
}

# --- winget manifests ---------------------------------------------------------------------------

$wingetRoot = Join-Path $Root 'winget'
if (Test-Path $wingetRoot) { Remove-Item $wingetRoot -Recurse -Force }
$manifestVersion = '1.6.0'
$wingetType = @{ msi = 'msi'; nsis = 'nullsoft'; portable = 'portable'; zip = 'zip' }
$wingetCount = 0

foreach ($t in $resolved | Where-Object { $_.status -eq 'available' }) {
    $installers = [System.Text.StringBuilder]::new()
    $skip = $null
    foreach ($arch in $t.windows.Keys) {
        $spec = $t.windows[$arch]
        if ($spec.files.Count -ne 1) { $skip = 'winget takes one file per installer'; break }
        $f = $spec.files[0]
        [void]$installers.AppendLine("- Architecture: $arch")
        [void]$installers.AppendLine("  InstallerType: $($wingetType[$spec.kind])")
        [void]$installers.AppendLine("  InstallerUrl: $($f.url)")
        [void]$installers.AppendLine("  InstallerSha256: $($f.sha256)")
        if ($spec.kind -eq 'portable') {
            $alias = [IO.Path]::GetFileNameWithoutExtension($f.as).ToLowerInvariant()
            [void]$installers.AppendLine('  Commands:')
            [void]$installers.AppendLine("  - $alias")
        }
        if ($spec.kind -eq 'zip') {
            [void]$installers.AppendLine('  NestedInstallerType: portable')
            [void]$installers.AppendLine('  NestedInstallerFiles:')
            # winget links every listed exe: command-line tools and the GUI app alike.
            foreach ($b in @(@($spec.bin) + @($spec.gui) | Where-Object { $_ } | Select-Object -Unique)) {
                [void]$installers.AppendLine("  - RelativeFilePath: $b")
                [void]$installers.AppendLine("    PortableCommandAlias: $([IO.Path]::GetFileNameWithoutExtension($b))")
            }
        }
    }
    if ($skip) { Write-Host "winget: skipping $($t.id) ($skip)"; continue }

    $id = $t.wingetId
    $wingetCount++
    $dir = Join-Path $wingetRoot "manifests/$($id.Substring(0,1).ToLowerInvariant())/$($id -replace '\.', '/')/$($t.version)"
    New-Item $dir -ItemType Directory -Force | Out-Null
    $schema = "# yaml-language-server: `$schema=https://aka.ms/winget-manifest"
    $common = "PackageIdentifier: $id`nPackageVersion: $($t.version)"

    @"
$schema.version.$manifestVersion.schema.json
$common
DefaultLocale: en-US
ManifestType: version
ManifestVersion: $manifestVersion
"@ | Set-Content (Join-Path $dir "$id.yaml") -Encoding utf8NoBOM

    @"
$schema.installer.$manifestVersion.schema.json
$common
ReleaseDate: $(([datetime]$t.published).ToString('yyyy-MM-dd'))
Installers:
$($installers.ToString().TrimEnd())
ManifestType: installer
ManifestVersion: $manifestVersion
"@ | Set-Content (Join-Path $dir "$id.installer.yaml") -Encoding utf8NoBOM

    @"
$schema.defaultLocale.$manifestVersion.schema.json
$common
PackageLocale: en-US
Publisher: $(ConvertTo-YamlString $config.publisher)
PublisherUrl: https://github.com/$($t.repo.Split('/')[0])
PackageName: $(ConvertTo-YamlString $t.name)
PackageUrl: $($t.repoUrl)
License: $(ConvertTo-YamlString ($t.license ?? 'See repository'))
ShortDescription: $(ConvertTo-YamlString $t.summary)
ReleaseNotesUrl: $($t.releaseUrl)
ManifestType: defaultLocale
ManifestVersion: $manifestVersion
"@ | Set-Content (Join-Path $dir "$id.locale.en-US.yaml") -Encoding utf8NoBOM
}

# --- Summary ------------------------------------------------------------------------------------

$available = @($resolved | Where-Object { $_.status -eq 'available' })
Write-Host ''
Write-Host "Catalog: $($available.Count) available, $(@($resolved | Where-Object status -eq 'soon').Count) coming soon"
Write-Host "Scoop:   $(@(Get-ChildItem $bucket -Filter *.json).Count) manifests"
Write-Host "winget:  $wingetCount packages"
if ($problems.Count) {
    Write-Host "$($problems.Count) problem(s):"
    $problems | ForEach-Object { Write-Host "  - $_" }
    if ($Strict) { exit 1 }
}
