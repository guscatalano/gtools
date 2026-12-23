<#
.SYNOPSIS
  Runs Test-Installers.ps1 inside a fresh Windows Sandbox and brings the results back.

.DESCRIPTION
  Needs the Windows Sandbox feature (Containers-DisposableClientVM). The sandbox gets this folder
  read-only and a results folder read-write; it runs the test at logon (the sandbox account is an
  administrator, so msi installs don't prompt), and everything in it is discarded when it closes.

    .\tests\Run-InSandbox.ps1 [-Tools gterminal,deskhand] [-TimeoutMinutes 60] [-KeepOpen]
#>
param(
    [string[]]$Tools,
    [int]$TimeoutMinutes = 60,
    [switch]$KeepOpen
)

$ErrorActionPreference = 'Stop'
$sandboxExe = Join-Path $env:windir 'System32\WindowsSandbox.exe'
if (-not (Test-Path $sandboxExe)) {
    throw 'Windows Sandbox is not available. Enable the "Windows Sandbox" feature and restart Windows.'
}

$results = Join-Path $PSScriptRoot "sandbox-results\$(Get-Date -Format yyyyMMdd-HHmmss)"
New-Item $results -ItemType Directory -Force | Out-Null
$toolsArg = if ($Tools) { "-Tools $($Tools -join ',')" } else { '' }

# Inside the sandbox: run the test, keep its full console output, then leave a marker so we know it ended.
$inner = "powershell.exe -NoProfile -ExecutionPolicy Bypass -Command `"& C:\gtools-tests\Test-Installers.ps1 $toolsArg -OutDir C:\gtools-results *> C:\gtools-results\console.log; Set-Content C:\gtools-results\done.txt `$LASTEXITCODE`""

$wsb = Join-Path $results 'run.wsb'
@"
<Configuration>
  <Networking>Enable</Networking>
  <MappedFolders>
    <MappedFolder>
      <HostFolder>$PSScriptRoot</HostFolder>
      <SandboxFolder>C:\gtools-tests</SandboxFolder>
      <ReadOnly>true</ReadOnly>
    </MappedFolder>
    <MappedFolder>
      <HostFolder>$results</HostFolder>
      <SandboxFolder>C:\gtools-results</SandboxFolder>
      <ReadOnly>false</ReadOnly>
    </MappedFolder>
  </MappedFolders>
  <LogonCommand>
    <Command>$([Security.SecurityElement]::Escape($inner))</Command>
  </LogonCommand>
</Configuration>
"@ | Set-Content $wsb -Encoding UTF8

$before = @(Get-Process WindowsSandbox* -ErrorAction SilentlyContinue | ForEach-Object Id)
Write-Host "Starting Windows Sandbox. Results go to $results"
Start-Process $wsb

$done = Join-Path $results 'done.txt'
$deadline = (Get-Date).AddMinutes($TimeoutMinutes)
while (-not (Test-Path $done) -and (Get-Date) -lt $deadline) { Start-Sleep 10 }

if (-not $KeepOpen) {
    # Close only the sandbox this run started.
    Get-Process WindowsSandbox* -ErrorAction SilentlyContinue | Where-Object { $_.Id -notin $before } | Stop-Process -Force
}

if (-not (Test-Path $done)) { Write-Warning "Timed out after $TimeoutMinutes minutes. Partial output: $results"; exit 2 }
Get-Content (Join-Path $results 'console.log') | Select-Object -Last 40
exit [int](Get-Content $done -Raw)
