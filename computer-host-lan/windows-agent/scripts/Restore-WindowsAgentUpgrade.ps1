# Recover a pre-upgrade Windows agent after a failed Setup or ZIP installation.
# The snapshot is admin-protected in Program Files; persistent keys/UUIDs are
# never copied, logged, or deleted. A successful upgrade commits the snapshot.
[CmdletBinding()]
param([ValidateSet('Restore','Commit')][string]$Mode = 'Restore', [switch]$RequireSnapshot, [switch]$KeepSnapshot)
$ErrorActionPreference = 'Stop'

# Inno can run Windows PowerShell 5.1 with restricted module auto-loading.
# Stream file bytes through the .NET hash implementation; never emit the
# digest into diagnostics. The caller compares or stores it in memory only.
function Get-FileSha256([string]$Path) {
  $sha256 = [Security.Cryptography.SHA256]::Create()
  try {
    $stream = [IO.File]::OpenRead($Path)
    try {
      return ([BitConverter]::ToString($sha256.ComputeHash($stream))).Replace('-', '')
    } finally { $stream.Dispose() }
  } finally { $sha256.Dispose() }
}
$programRoot = if ([Environment]::Is64BitOperatingSystem -and $env:ProgramW6432) {
  $env:ProgramW6432
} else { $env:ProgramFiles }
$programs = Join-Path $programRoot 'Computer Host Agent'
$backup = $programs + '.upgrade-rollback'
if (-not (Test-Path -LiteralPath $backup)) {
  if ($RequireSnapshot) { throw 'Required upgrade snapshot is missing; recovery cannot be confirmed.' }
  Write-Host 'No upgrade snapshot exists; no restoration performed.'
  return
}
$entry = Get-Item -LiteralPath $backup -Force -ErrorAction Stop
if (-not $entry.PSIsContainer -or ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
  throw 'Upgrade snapshot path is not a trusted directory.'
}
$service = 'ComputerHostAgent'
$exe = Join-Path $programs 'ComputerHost.WindowsAgent.exe'
$svc = Get-CimInstance Win32_Service -Filter "Name='$service'" -ErrorAction Stop
if (-not $svc -or $svc.StartName -ne 'NT AUTHORITY\LocalService' -or
    -not [string]::Equals($svc.PathName.Trim().Trim('"'), $exe,
      [StringComparison]::OrdinalIgnoreCase)) {
  throw 'Upgrade recovery refused: service account or executable path differs.'
}
if ($Mode -eq 'Commit') {
  Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction Stop
  return
}
$firewallSnapshot = Join-Path $backup 'firewall-rollback.json'
if (-not (Test-Path -LiteralPath $firewallSnapshot -PathType Leaf)) {
  throw 'Upgrade snapshot metadata missing; preserve snapshot for manual recovery.'
}
$saved = Get-Content -LiteralPath $firewallSnapshot -Raw | ConvertFrom-Json
# Old snapshots did not record service state or SkipFirewall. Preserve the
# original historical default of restarting and restoring the firewall.
$wasRunning = if ($null -eq $saved.PSObject.Properties['WasRunning']) { $true } else { $saved.WasRunning }
$skipFirewall = if ($null -eq $saved.PSObject.Properties['SkipFirewall']) { $false } else { $saved.SkipFirewall }
if ($wasRunning -isnot [bool] -or $skipFirewall -isnot [bool] -or $saved.Present -isnot [bool]) {
  throw 'Upgrade snapshot metadata invalid; preserve snapshot for manual recovery.'
}
if ($saved.Present -and (-not $saved.RemoteAddress -or -not $saved.LocalPort -or -not $saved.Profile)) {
  throw 'Upgrade snapshot firewall metadata incomplete; preserve snapshot for manual recovery.'
}
if (-not (Test-Path -LiteralPath (Join-Path $backup 'ComputerHost.WindowsAgent.exe') -PathType Leaf) -or
    -not (Test-Path -LiteralPath (Join-Path $backup 'appsettings.json') -PathType Leaf)) {
  throw 'Original agent binary or configuration missing from upgrade snapshot.'
}
$running = Get-Service -Name $service -ErrorAction Stop
if ($running.Status -ne 'Stopped') {
  Stop-Service -Name $service -ErrorAction Stop
  (Get-Service -Name $service).WaitForStatus(
    [System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(40))
}
# Copy original agent/configuration back; avoid deleting unrelated files in
# the Inno-managed application directory.
Get-ChildItem -LiteralPath $backup -Force | Where-Object {
  $_.Name -ne 'firewall-rollback.json'
} | Copy-Item -Destination $programs -Recurse -Force -ErrorAction Stop
# Verify every original application file, without deleting unknown files
# added by the failed copy or unrelated Setup-managed entries.
foreach ($file in Get-ChildItem -LiteralPath $backup -File -Recurse -Force) {
  if ($file.FullName -eq $firewallSnapshot) { continue }
  $relative = $file.FullName.Substring($backup.Length + 1)
  $target = Join-Path $programs $relative
  if ((Get-FileSha256 $file.FullName) -cne
      (Get-FileSha256 $target)) {
    throw 'Restored application file verification failed; preserve snapshot.'
  }
}
if (-not $skipFirewall) {
  Get-NetFirewallRule -PolicyStore PersistentStore -Name 'ComputerHostAgent-TCP8765' -ErrorAction SilentlyContinue |
    Remove-NetFirewallRule -ErrorAction Stop
  if ($saved.Present) {
    New-NetFirewallRule -Name 'ComputerHostAgent-TCP8765' -DisplayName 'Computer Host Agent (trusted LAN)' `
      -Direction Inbound -Action Allow -Protocol TCP -LocalPort @($saved.LocalPort) `
      -Program $exe -Profile $saved.Profile -RemoteAddress @($saved.RemoteAddress) -ErrorAction Stop | Out-Null
  }
  $rules = @(Get-NetFirewallRule -PolicyStore PersistentStore -ErrorAction Stop |
    Where-Object Name -eq 'ComputerHostAgent-TCP8765')
  if ($rules.Count -ne [int]$saved.Present) { throw 'Firewall restoration could not be confirmed; preserve snapshot.' }
  if ($saved.Present) {
    $address = @($rules[0] | Get-NetFirewallAddressFilter -ErrorAction Stop)
    $port = @($rules[0] | Get-NetFirewallPortFilter -ErrorAction Stop)
    $app = @($rules[0] | Get-NetFirewallApplicationFilter -ErrorAction Stop)
    if ($address.Count -ne 1 -or $port.Count -ne 1 -or $app.Count -ne 1 -or
        -not [string]::Equals($app[0].Program, $exe, [StringComparison]::OrdinalIgnoreCase) -or
        [string]$rules[0].Profile -ne $saved.Profile -or
        [string]$rules[0].Enabled -ne 'True' -or [string]$rules[0].Direction -ne 'Inbound' -or
        [string]$rules[0].Action -ne 'Allow' -or [string]$port[0].Protocol -notin @('TCP','6') -or
        (@($address[0].RemoteAddress | Sort-Object) -join ',') -ne (@($saved.RemoteAddress | Sort-Object) -join ',') -or
        (@($port[0].LocalPort | Sort-Object) -join ',') -ne (@($saved.LocalPort | Sort-Object) -join ',')) {
      throw 'Firewall restoration differs from snapshot; preserve snapshot.'
    }
  }
}
if ($wasRunning) {
  Start-Service -Name $service -ErrorAction Stop
  (Get-Service -Name $service).WaitForStatus(
    [System.ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds(30))
  $version = ([Diagnostics.FileVersionInfo]::GetVersionInfo($exe).ProductVersion -split '\+', 2)[0]
  if (-not $version) { throw 'Cannot determine restored agent version; preserve snapshot.' }
  & (Join-Path $PSScriptRoot 'Check-WindowsAgentHealth.ps1') -ExpectedVersion $version
  if ((Get-Service -Name $service).Status -ne 'Running') { throw 'Restored service did not remain running; preserve snapshot.' }
} elseif ((Get-Service -Name $service).Status -ne 'Stopped') {
  throw 'Original stopped service state could not be restored; preserve snapshot.'
}
if (-not $KeepSnapshot) {
  Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction Stop
}
Write-Host 'Previous Computer Host Agent files, firewall and service restored.'
