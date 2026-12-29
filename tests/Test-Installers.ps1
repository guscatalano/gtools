<#
.SYNOPSIS
  End-to-end test of every installer-based tool (msi, setup.exe) through gtools.

.DESCRIPTION
  RUN THIS ONLY ON A DISPOSABLE MACHINE (a SandboxMCP VM, Windows Sandbox). It really installs and
  uninstalls apps, machine-wide for per-machine msi packages.

  For each tool it runs `gtools <id>` and checks that installed.json has the catalog version, that
  Windows lists the app under installed apps, and that a Start menu shortcut exists (what the
  launcher's Open button uses). Then it runs `gtools remove <id>` and checks all three are gone.
  Portable and zip tools are skipped: they were tested separately and touch nothing outside
  %LOCALAPPDATA%\Programs\gtools.

  Run it elevated so msi installs don't stop at a UAC prompt:
    powershell -ExecutionPolicy Bypass -File Test-Installers.ps1 [-Tools gterminal,deskhand] [-Catalog <url>]

  Writes installer-results.json to -OutDir (default: next to the script) and exits 1 if anything failed.
#>
param(
    [string[]]$Tools,
    [string]$Catalog = 'https://guscatalano.github.io/gtools/catalog.json',
    [string]$OutDir = $PSScriptRoot,
    # Test a local install.ps1 instead of the published one.
    [string]$Script,
    # A step that runs longer than this is killed and recorded as hung (with a process list and screenshot).
    [int]$StepMinutes = 10,
    # Folder of already-downloaded installers (install.ps1's GTOOLS_CACHE); each file is hash-checked.
    [string]$Cache
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-Warning 'Not elevated: per-machine msi packages will stop at a UAC prompt.' }

$env:GTOOLS_CATALOG = $Catalog
$base = $Catalog.Substring(0, $Catalog.LastIndexOf('/'))
$underTest = Join-Path $env:TEMP 'gtools-under-test.ps1'
if ($Script) { Copy-Item $Script $underTest -Force } else { Invoke-WebRequest "$base/install.ps1" -OutFile $underTest -UseBasicParsing }
if ($Cache) { $env:GTOOLS_CACHE = $Cache }
$env:GTOOLS_MSILOG = Join-Path $OutDir 'msi-logs'
New-Item -ItemType Directory -Force $env:GTOOLS_MSILOG | Out-Null
Write-Host "Elevated: $isAdmin  User: $env:USERNAME  Script: $(if ($Script) { $Script } else { "$base/install.ps1" })"
$cat = Invoke-RestMethod $Catalog -UseBasicParsing
$state = Join-Path $env:LOCALAPPDATA 'Programs\gtools\installed.json'

$targets = @($cat.tools | Where-Object { $_.status -eq 'available' -and $_.windows.x64.kind -in 'msi', 'nsis' })
if ($Tools) { $targets = @($targets | Where-Object { $_.id -in $Tools }) }

function Squash([string]$s) { ($s -replace '[^A-Za-z0-9]', '').ToLowerInvariant() }

# Same matching as the launcher's AppLauncher.FindShortcut and install.ps1's Find-UninstallEntry.
function Find-Shortcut($t) {
    $roots = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs", "$env:ProgramData\Microsoft\Windows\Start Menu\Programs"
    $want = (Squash $t.name), (Squash $t.id)
    foreach ($r in $roots) {
        $links = Get-ChildItem $r -Filter *.lnk -Recurse -ErrorAction SilentlyContinue | Where-Object { (Squash $_.BaseName) -notmatch 'uninstall' }
        $hit = $links | Where-Object { (Squash $_.BaseName) -in $want } | Select-Object -First 1
        if (-not $hit) { $hit = $links | Where-Object { $n = Squash $_.BaseName; $want | Where-Object { $n.StartsWith($_) } } | Select-Object -First 1 }
        if ($hit) { return $hit.FullName }
    }
}

function Find-Arp($t) {
    $keys = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    $plain = Squash $t.name
    Get-ItemProperty $keys -ErrorAction SilentlyContinue |
        Where-Object { $_.PSObject.Properties.Name -contains 'DisplayName' -and $_.DisplayName -and (Squash $_.DisplayName).StartsWith($plain) } |
        Select-Object -First 1
}

function Get-StateVersion($id) {
    if (-not (Test-Path $state)) { return $null }
    $parsed = ConvertFrom-Json (Get-Content $state -Raw)
    ($parsed | ForEach-Object { $_ } | Where-Object { $_.id -eq $id }).version
}

function Save-Screenshot([string]$Path) {
    try {
        Add-Type -AssemblyName System.Windows.Forms, System.Drawing
        $b = [Windows.Forms.SystemInformation]::VirtualScreen
        $bmp = New-Object Drawing.Bitmap $b.Width, $b.Height
        $g = [Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $bmp.Size)
        $bmp.Save($Path, [Drawing.Imaging.ImageFormat]::Png)
        $g.Dispose(); $bmp.Dispose()
    } catch { Write-Host "   screenshot failed: $_" }
}

$step = 0
function Invoke-Gtools([string[]]$ArgList) {
    $script:step++
    $outFile = Join-Path $OutDir ("step{0:00}-out.txt" -f $step)
    $errFile = Join-Path $OutDir ("step{0:00}-err.txt" -f $step)
    $quoted = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$underTest`"") + $ArgList
    $p = Start-Process powershell.exe -ArgumentList $quoted -RedirectStandardOutput $outFile -RedirectStandardError $errFile -PassThru -WindowStyle Hidden
    if (-not $p.WaitForExit($StepMinutes * 60000)) {
        Write-Host "   HUNG after $StepMinutes min: gtools $ArgList" -ForegroundColor Red
        Save-Screenshot (Join-Path $OutDir ("step{0:00}-hung.png" -f $step))
        Get-CimInstance Win32_Process | Select-Object ProcessId, ParentProcessId, Name, CommandLine |
            Format-Table -AutoSize -Wrap | Out-String -Width 400 | Set-Content (Join-Path $OutDir ("step{0:00}-processes.txt" -f $step))
        # Kill the step's process tree, then any installer it left running.
        & taskkill.exe /PID $p.Id /T /F 2>&1 | Out-Null
        Get-Process msiexec -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -ne 0 } | Stop-Process -Force -ErrorAction SilentlyContinue
        $hung = "HUNG after $StepMinutes min`n"
    } else { $hung = '' }
    $log = $hung + ((Get-Content $outFile, $errFile -Raw -ErrorAction SilentlyContinue) -join "`n")
    return $log.Trim()
}

$results = foreach ($t in $targets) {
    Write-Host "== $($t.name) $($t.version) ($($t.windows.x64.kind))" -ForegroundColor Cyan
    $r = [ordered]@{ id = $t.id; name = $t.name; version = $t.version; kind = $t.windows.x64.kind }
    $sw = [Diagnostics.Stopwatch]::StartNew()

    $r.installLog = Invoke-Gtools @($t.id)
    $r.installSeconds = [int]$sw.Elapsed.TotalSeconds
    $r.stateVersion = Get-StateVersion $t.id
    $arp = Find-Arp $t
    $r.arpName = $arp.DisplayName
    $r.arpVersion = $arp.DisplayVersion
    $r.shortcut = Find-Shortcut $t
    $r.installed = $r.stateVersion -eq $t.version -and [bool]$arp
    # winget and gtools update compare versions: a mismatch here means endless "update available".
    $r.versionMatchesArp = $arp -and ($arp.DisplayVersion -replace '(\.0)+$', '') -eq ($t.version -replace '(\.0)+$', '')

    $r.removeLog = Invoke-Gtools @('remove', $t.id)
    Start-Sleep 2
    $r.removed = -not (Get-StateVersion $t.id) -and -not (Find-Arp $t)
    $r.shortcutLeftBehind = [bool](Find-Shortcut $t)

    $r.pass = $r.installed -and [bool]$r.shortcut -and $r.removed -and -not $r.shortcutLeftBehind
    $color = if ($r.pass) { 'Green' } else { 'Red' }
    Write-Host ("   installed={0} shortcut={1} arpVersion={2} removed={3} -> {4}" -f $r.installed, [bool]$r.shortcut, $r.arpVersion, $r.removed, $(if ($r.pass) { 'PASS' } else { 'FAIL' })) -ForegroundColor $color
    if (-not $r.pass) { Write-Host ($r.installLog -replace '(?m)^', '   | ') }
    ConvertTo-Json -InputObject ([pscustomobject]$r) -Depth 4 -Compress | Add-Content (Join-Path $OutDir 'partial-results.jsonl')
    [pscustomobject]$r
}

$out = Join-Path $OutDir 'installer-results.json'
ConvertTo-Json -InputObject @($results) -Depth 4 | Set-Content $out -Encoding UTF8
$failed = @($results | Where-Object { -not $_.pass })
Write-Host ''
Write-Host "$(@($results).Count - $failed.Count) passed, $($failed.Count) failed. Details: $out"
$mismatch = @($results | Where-Object { $_.installed -and -not $_.versionMatchesArp })
if ($mismatch.Count) {
    Write-Host 'Version differs between the release tag and what Windows reports (winget would keep offering an update):' -ForegroundColor Yellow
    $mismatch | ForEach-Object { Write-Host "  $($_.name): tag $($_.version), installed $($_.arpVersion)" }
}
if ($failed.Count) { exit 1 }
