<#
  gtools: install and update Gus Catalano's Windows tools.

  First run (any of these):
    irm https://guscatalano.github.io/gtools/install.ps1 | iex
    & ([scriptblock]::Create((irm https://guscatalano.github.io/gtools/install.ps1))) gterminal heisenberg

  Afterwards the `gtools` command is on your PATH:
    gtools                    pick tools from a menu
    gtools <id> [<id> ...]    install or update those tools
    gtools update             update everything gtools installed
    gtools list               show every tool, its latest version and what you have
    gtools remove <id> ...    uninstall

  Works in Windows PowerShell 5.1 and PowerShell 7. Portable tools go to
  %LOCALAPPDATA%\Programs\gtools; installers (msi, setup.exe) install the usual way.
#>
param(
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)]
    [string[]]$Arguments
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is many times slower with the progress bar on 5.1
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$CatalogUrl = if ($env:GTOOLS_CATALOG) { $env:GTOOLS_CATALOG } else { 'https://guscatalano.github.io/gtools/catalog.json' }
$BaseUrl    = $CatalogUrl.Substring(0, $CatalogUrl.LastIndexOf('/'))
$Root       = Join-Path $env:LOCALAPPDATA 'Programs\gtools'
$BinDir     = Join-Path $Root 'bin'
$StatePath  = Join-Path $Root 'installed.json'
$StartMenu  = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\gtools'

function Write-Step([string]$Text) { Write-Host "  $Text" -ForegroundColor DarkGray }
function Write-Ok([string]$Text)   { Write-Host "  $Text" -ForegroundColor Green }
function Write-Bad([string]$Text)  { Write-Host "  $Text" -ForegroundColor Red }

# --- state ----------------------------------------------------------------------------------------

function Get-State {
    if (-not (Test-Path $StatePath)) { return @() }
    $raw = Get-Content $StatePath -Raw
    if (-not $raw.Trim()) { return @() }
    # Assign first: Windows PowerShell 5.1 emits a JSON array as one object down the pipeline.
    $parsed = ConvertFrom-Json $raw
    return @($parsed | ForEach-Object { $_ } | Where-Object { $_ -and $_.id })
}

function Save-State($Entries) {
    New-Item $Root -ItemType Directory -Force | Out-Null
    ConvertTo-Json -InputObject @($Entries) -Depth 5 | Set-Content $StatePath -Encoding UTF8
}

function Set-StateEntry($Entry) {
    $rest = @(Get-State | Where-Object { $_.id -ne $Entry.id })
    Save-State (@($rest) + $Entry)
}

function Remove-StateEntry([string]$Id) { Save-State @(Get-State | Where-Object { $_.id -ne $Id }) }

# --- helpers --------------------------------------------------------------------------------------

function Get-Arch {
    try {
        $a = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
        if ($a -eq 'Arm64') { return 'arm64' }
    } catch { }
    return 'x64'
}

function Get-Spec($Tool) {
    # Prefer a native build; x64 builds run under emulation on ARM64 Windows.
    $arch = Get-Arch
    if ($Tool.windows.PSObject.Properties.Name -contains $arch) { return $Tool.windows.$arch }
    return $Tool.windows.x64
}

function Add-UserPath([string]$Dir) {
    $user = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @(); if ($user) { $parts = $user.Split(';') | Where-Object { $_ } }
    if ($parts -notcontains $Dir) {
        [Environment]::SetEnvironmentVariable('Path', ((@($parts) + $Dir) -join ';'), 'User')
        Write-Step "Added $Dir to your PATH. Open a new terminal to use it."
    }
    if (($env:Path.Split(';')) -notcontains $Dir) { $env:Path = "$env:Path;$Dir" }
}

function Get-Sha256([string]$Path) {
    # .NET directly rather than Get-FileHash: when Windows PowerShell inherits PowerShell 7's
    # PSModulePath, the Utility module fails to load and Get-FileHash doesn't exist.
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $stream = [System.IO.File]::OpenRead($Path)
    try { return -join ($sha.ComputeHash($stream) | ForEach-Object { $_.ToString('X2') }) }
    finally { $stream.Dispose(); $sha.Dispose() }
}

function Save-Url([string]$Url, [string]$Path) {
    # curl.exe ships with Windows 10 1803+; it streams to disk and gives up on a stalled connection
    # (under 10 KB/s for a minute). Invoke-WebRequest on 5.1 buffers everything and never times out.
    $curl = Get-Command curl.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            if ($curl) {
                & $curl.Source -fsSL --connect-timeout 30 --speed-limit 10240 --speed-time 60 -o $Path $Url
                if ($LASTEXITCODE -ne 0) { throw "curl exited with code $LASTEXITCODE" }
            } else {
                Invoke-WebRequest -Uri $Url -OutFile $Path -UseBasicParsing -TimeoutSec 600
            }
            return
        } catch {
            Remove-Item $Path -Force -ErrorAction SilentlyContinue
            if ($attempt -eq 3) { throw "Download failed after 3 attempts: $Url ($_)" }
            Write-Step "Download interrupted ($_), retrying"
            Start-Sleep -Seconds (5 * $attempt)
        }
    }
}

function Get-File($File, [string]$Dir) {
    New-Item $Dir -ItemType Directory -Force | Out-Null
    $path = Join-Path $Dir $File.name
    # GTOOLS_CACHE=<folder> reuses files already downloaded there (checked against the catalog hash).
    $cached = if ($env:GTOOLS_CACHE) { Join-Path $env:GTOOLS_CACHE $File.name }
    if ($cached -and (Test-Path $cached) -and (Get-Sha256 $cached) -eq $File.sha256) {
        Write-Step "Using cached $($File.name)"
        Copy-Item $cached $path -Force
    } else {
        $mb = [math]::Round($File.size / 1MB, 1)
        Write-Step "Downloading $($File.name) ($mb MB)"
        Save-Url $File.url $path
    }
    $hash = Get-Sha256 $path
    if ($hash -ne $File.sha256) {
        Remove-Item $path -Force
        throw "$($File.name) failed its checksum (expected $($File.sha256), got $hash). Nothing was installed."
    }
    return $path
}

function Get-MsiProductCode([string]$Path) {
    try {
        $wi = New-Object -ComObject WindowsInstaller.Installer
        $db = $wi.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $wi, @($Path, 0))
        $view = $db.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $db, @("SELECT Value FROM Property WHERE Property='ProductCode'"))
        $view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null) | Out-Null
        $rec = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)
        return $rec.GetType().InvokeMember('StringData', 'GetProperty', $null, $rec, 1)
    } catch { return $null }
}

function Invoke-Msiexec([string[]]$ArgList) {
    # GTOOLS_MSILOG=<folder> keeps a verbose msiexec log per run (used by the installer tests).
    if ($env:GTOOLS_MSILOG) {
        $ArgList += '/l*v', ('"{0}"' -f (Join-Path $env:GTOOLS_MSILOG ("msi-{0:yyyyMMdd-HHmmss-fff}.log" -f (Get-Date))))
    }
    $p = Start-Process msiexec.exe -ArgumentList $ArgList -Wait -PassThru
    return $p.ExitCode
}

function Find-UninstallEntry([string]$Name) {
    $keys = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    $plain = $Name -replace '\s', ''
    foreach ($k in $keys) {
        $hit = Get-ItemProperty $k -ErrorAction SilentlyContinue |
            Where-Object { $_.PSObject.Properties.Name -contains 'DisplayName' -and $_.DisplayName -and (($_.DisplayName -replace '\s', '') -like "$plain*") } |
            Select-Object -First 1
        if ($hit) { return $hit }
    }
    return $null
}

function New-Shim([string]$ToolId, [string]$Exe) {
    New-Item $BinDir -ItemType Directory -Force | Out-Null
    $name = [IO.Path]::GetFileNameWithoutExtension($Exe)
    Set-Content (Join-Path $BinDir "$name.cmd") "@`"%~dp0..\$ToolId\$Exe`" %*" -Encoding ASCII
    return "$name.cmd"
}

function New-Shortcut([string]$Name, [string]$Target) {
    New-Item $StartMenu -ItemType Directory -Force | Out-Null
    $shell = New-Object -ComObject WScript.Shell
    $lnk = $shell.CreateShortcut((Join-Path $StartMenu "$Name.lnk"))
    $lnk.TargetPath = $Target
    $lnk.WorkingDirectory = Split-Path $Target
    $lnk.Save()
}

function Install-GtoolsCommand {
    # Keep a copy of this script so `gtools update` works later, refreshed on every run.
    try {
        New-Item $BinDir -ItemType Directory -Force | Out-Null
        $script = Join-Path $Root 'gtools.ps1'
        Invoke-WebRequest -Uri "$BaseUrl/install.ps1" -OutFile $script -UseBasicParsing -TimeoutSec 60
        $shim = "@powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"%~dp0..\gtools.ps1`" %*"
        Set-Content (Join-Path $BinDir 'gtools.cmd') $shim -Encoding ASCII
        Add-UserPath $BinDir
    } catch {
        Write-Bad "Couldn't set up the gtools command: $($_.Exception.Message)"
    }
}

# --- install / remove -----------------------------------------------------------------------------

function Install-Tool($Tool) {
    $spec = Get-Spec $Tool
    $current = Get-State | Where-Object { $_.id -eq $Tool.id }
    $verb = if ($current) { "Updating $($Tool.name) $($current.version) to $($Tool.version)" } else { "Installing $($Tool.name) $($Tool.version)" }
    Write-Host ""
    Write-Host $verb -ForegroundColor Cyan

    $tmp = Join-Path $env:TEMP "gtools\$($Tool.id)"
    $entry = [ordered]@{ id = $Tool.id; version = $Tool.version; kind = $spec.kind; installed = (Get-Date).ToString('s') }

    try {
        switch ($spec.kind) {
            'msi' {
                $msi = Get-File $spec.files[0] $tmp
                $code = Get-MsiProductCode $msi
                Write-Step 'Running the installer (Windows may ask for permission)'
                $exit = Invoke-Msiexec @('/i', "`"$msi`"", '/passive', '/norestart')
                if ($exit -eq 1638 -and $current -and $current.productCode) {
                    # Same product, different version, and the msi has no upgrade rule: remove the old one first.
                    Write-Step 'Removing the previous version first'
                    Invoke-Msiexec @('/x', $current.productCode, '/passive', '/norestart') | Out-Null
                    $exit = Invoke-Msiexec @('/i', "`"$msi`"", '/passive', '/norestart')
                }
                if ($exit -eq 1602) { throw 'The installer was cancelled.' }
                if ($exit -notin 0, 3010, 1641) { throw "The installer failed with exit code $exit." }
                if ($exit -ne 0) { Write-Step 'Restart Windows to finish.' }
                $entry.productCode = $code
            }
            'nsis' {
                $exe = Get-File $spec.files[0] $tmp
                Write-Step 'Running the installer'
                $p = Start-Process $exe -ArgumentList '/S' -Wait -PassThru
                if ($p.ExitCode -ne 0) { throw "The installer failed with exit code $($p.ExitCode)." }
            }
            { $_ -in 'portable', 'zip' } {
                $dir = Join-Path $Root $Tool.id
                $staged = Join-Path $tmp 'staged'
                if (Test-Path $staged) { Remove-Item $staged -Recurse -Force }
                New-Item $staged -ItemType Directory -Force | Out-Null
                foreach ($f in $spec.files) {
                    $path = Get-File $f $tmp
                    if ($spec.kind -eq 'zip') { Expand-Archive $path -DestinationPath $staged -Force }
                    else { Copy-Item $path (Join-Path $staged $f.as) -Force }
                }
                try {
                    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
                } catch {
                    throw "Close $($Tool.name) and try again: its files are in use."
                }
                New-Item $Root -ItemType Directory -Force | Out-Null
                Move-Item $staged $dir
                $shims = @()
                foreach ($b in @($spec.bin)) { if ($b) { $shims += New-Shim $Tool.id $b } }
                if ($shims.Count) { Add-UserPath $BinDir; Write-Step "Commands: $((@($spec.bin) | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) }) -join ', ')" }
                if ($spec.gui) { New-Shortcut $Tool.name (Join-Path $dir $spec.gui); Write-Step "Added $($Tool.name) to the Start menu" }
                $entry.shims = $shims
            }
            default { throw "gtools doesn't know how to install a '$($spec.kind)' package. Update gtools and try again." }
        }
        Set-StateEntry ([pscustomobject]$entry)
        Write-Ok "$($Tool.name) $($Tool.version) is installed."
        return $true
    } catch {
        Write-Bad "$($Tool.name) wasn't installed: $($_.Exception.Message)"
        return $false
    } finally {
        if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Uninstall-Tool($Tool, $Entry) {
    Write-Host ""
    Write-Host "Removing $($Tool.name)" -ForegroundColor Cyan
    switch ($Entry.kind) {
        'msi' {
            $target = $Entry.productCode
            if (-not $target) { $u = Find-UninstallEntry $Tool.name; if ($u) { $target = $u.PSChildName } }
            if (-not $target) { Write-Bad "Couldn't find $($Tool.name) in installed apps. Remove it from Settings > Apps."; return }
            $exit = Invoke-Msiexec @('/x', $target, '/passive', '/norestart')
            if ($exit -notin 0, 3010, 1605) { Write-Bad "The uninstaller failed with exit code $exit."; return }
        }
        'nsis' {
            $u = Find-UninstallEntry $Tool.name
            if (-not $u) { Write-Bad "Couldn't find $($Tool.name) in installed apps. Remove it from Settings > Apps."; return }
            # UninstallString is a command line, e.g. "C:\...\Uninstall PixelPet.exe" /currentuser.
            $line = if ($u.PSObject.Properties.Name -contains 'QuietUninstallString' -and $u.QuietUninstallString) { $u.QuietUninstallString } else { "$($u.UninstallString) /S" }
            if ($line -match '^\s*"([^"]+)"\s*(.*)$' -or $line -match '^\s*(\S+\.exe)\s*(.*)$') { $exe, $rest = $Matches[1], $Matches[2] }
            else { Write-Bad "Couldn't read the uninstall command for $($Tool.name). Remove it from Settings > Apps."; return }
            if ($rest -notmatch '(^|\s)/S(\s|$)') { $rest = "$rest /S".Trim() }
            $p = Start-Process $exe -ArgumentList $rest -Wait -PassThru
            if ($p.ExitCode -ne 0) { Write-Bad "The uninstaller failed with exit code $($p.ExitCode)."; return }
            # NSIS uninstallers copy themselves to %TEMP% and return at once, so wait for the entry to go.
            $deadline = (Get-Date).AddMinutes(2)
            while ((Find-UninstallEntry $Tool.name) -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 2 }
            if (Find-UninstallEntry $Tool.name) { Write-Bad "$($Tool.name) is still installed. Remove it from Settings > Apps."; return }
        }
        default {
            $dir = Join-Path $Root $Tool.id
            try { if (Test-Path $dir) { Remove-Item $dir -Recurse -Force } }
            catch { Write-Bad "Close $($Tool.name) and try again: its files are in use."; return }
            foreach ($s in @($Entry.shims)) { if ($s) { Remove-Item (Join-Path $BinDir $s) -Force -ErrorAction SilentlyContinue } }
            Remove-Item (Join-Path $StartMenu "$($Tool.name).lnk") -Force -ErrorAction SilentlyContinue
        }
    }
    Remove-StateEntry $Tool.id
    Write-Ok "$($Tool.name) is removed."
}

# --- commands -------------------------------------------------------------------------------------

function Show-List($Catalog) {
    $state = Get-State
    $rows = foreach ($t in $Catalog.tools) {
        $have = $state | Where-Object { $_.id -eq $t.id }
        [pscustomobject]@{
            Id        = $t.id
            Name      = $t.name
            Latest    = if ($t.status -eq 'available') { $t.version } else { 'coming soon' }
            Installed = if ($have) { if ($have.version -ne $t.version) { "$($have.version) (update available)" } else { $have.version } } else { '' }
        }
    }
    $rows | Format-Table -AutoSize | Out-Host
}

function Show-Menu($Catalog) {
    $available = @($Catalog.tools | Where-Object { $_.status -eq 'available' })
    $state = Get-State
    Write-Host ""
    Write-Host "gtools" -ForegroundColor Cyan -NoNewline
    Write-Host "  Pick the tools to install."
    $i = 0; $index = @{}
    foreach ($cat in $Catalog.categories) {
        $inCat = @($available | Where-Object { $_.category -eq $cat.id })
        if (-not $inCat.Count) { continue }
        Write-Host ""
        Write-Host "  $($cat.name)" -ForegroundColor Yellow
        foreach ($t in $inCat) {
            $i++; $index[$i] = $t
            $have = $state | Where-Object { $_.id -eq $t.id }
            $mark = if (-not $have) { '' } elseif ($have.version -eq $t.version) { ' (installed)' } else { " (update: $($have.version) to $($t.version))" }
            Write-Host ("  {0,3}  " -f $i) -NoNewline
            Write-Host $t.name -NoNewline -ForegroundColor White
            Write-Host "$mark  " -NoNewline -ForegroundColor Green
            Write-Host $t.summary -ForegroundColor DarkGray
        }
    }
    Write-Host ""
    $answer = Read-Host "Numbers separated by spaces, 'a' for all, or Enter to quit"
    if (-not $answer.Trim()) { return @() }
    if ($answer.Trim() -eq 'a') { return $available }
    $picked = foreach ($n in ($answer -split '[\s,]+' | Where-Object { $_ })) {
        $num = 0
        if ([int]::TryParse($n, [ref]$num) -and $index.ContainsKey($num)) { $index[$num] }
        else { Write-Bad "Skipping '$n': not a number from the list." }
    }
    return @($picked)
}

function Resolve-Ids($Catalog, [string[]]$Ids) {
    foreach ($id in $Ids) {
        $t = $Catalog.tools | Where-Object { $_.id -eq $id.ToLowerInvariant() }
        if (-not $t) { Write-Bad "There's no tool called '$id'. Run 'gtools list' to see them."; continue }
        if ($t.status -ne 'available') { Write-Bad "$($t.name) isn't released yet. Follow $($t.repoUrl) for news."; continue }
        $t
    }
}

# --- main -----------------------------------------------------------------------------------------

try {
    $catalog = Invoke-RestMethod -Uri $CatalogUrl -UseBasicParsing -TimeoutSec 60
} catch {
    Write-Bad "Couldn't download the tool list from $CatalogUrl : $($_.Exception.Message)"
    return
}

$argv = @($Arguments | Where-Object { $_ })
$command = if ($argv.Count) { $argv[0].ToLowerInvariant() } else { 'menu' }
$rest = if ($argv.Count -gt 1) { $argv[1..($argv.Count - 1)] } else { @() }

switch ($command) {
    'list' { Show-List $catalog; return }
    { $_ -in 'remove', 'uninstall' } {
        $state = Get-State
        foreach ($id in $rest) {
            $t = $catalog.tools | Where-Object { $_.id -eq $id.ToLowerInvariant() }
            $e = $state | Where-Object { $_.id -eq $id.ToLowerInvariant() }
            if (-not $t -or -not $e) { Write-Bad "'$id' isn't installed through gtools."; continue }
            Uninstall-Tool $t $e
        }
        return
    }
    'update' {
        $state = Get-State
        $todo = @(foreach ($e in $state) {
            $t = $catalog.tools | Where-Object { $_.id -eq $e.id -and $_.status -eq 'available' }
            if ($t -and $t.version -ne $e.version) { $t }
        })
        if (-not $todo.Count) { Write-Ok 'Everything is up to date.'; Install-GtoolsCommand | Out-Null; return }
        $tools = $todo
    }
    'menu' { $tools = Show-Menu $catalog }
    { $_ -in 'help', '-h', '--help', '/?' } {
        Write-Host 'gtools                    pick tools from a menu'
        Write-Host 'gtools <id> [<id> ...]    install or update those tools'
        Write-Host 'gtools update             update everything gtools installed'
        Write-Host 'gtools list               show every tool and what you have'
        Write-Host 'gtools remove <id> ...    uninstall'
        return
    }
    default {
        $ids = if ($command -eq 'install') { $rest } else { $argv }
        $tools = @(Resolve-Ids $catalog $ids)
    }
}

if (-not @($tools).Count) { return }
$ok = 0
foreach ($t in $tools) { if (Install-Tool $t) { $ok++ } }
Install-GtoolsCommand
Write-Host ""
$failed = @($tools).Count - $ok
if ($failed) { Write-Bad "$ok installed, $failed failed." } else { Write-Ok "Done. Run 'gtools update' any time to get new versions." }
