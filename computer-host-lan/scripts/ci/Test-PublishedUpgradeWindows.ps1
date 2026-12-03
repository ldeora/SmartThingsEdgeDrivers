# Disposable Windows runner only; no physical power action.
param([Parameter(Mandatory)][string]$Integration,[Parameter(Mandatory)][string]$AgentVersion,[Parameter(Mandatory)][ValidateSet('rc.3','rc.4')][string]$Baseline)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') { throw 'Disposable hosted runner required' }
$programs = Join-Path $env:ProgramFiles 'Computer Host Agent'
$state = Join-Path $env:ProgramData 'ComputerHostAgent'
$snapshot = "$programs.upgrade-rollback"
if ((Get-Service ComputerHostAgent -ErrorAction SilentlyContinue) -or (Test-Path $programs) -or (Test-Path $state) -or (Test-Path $snapshot)) { throw 'Runner is not clean' }
switch ($Baseline) {
  'rc.3' { $oldVersion = '0.2.8-rc.3'; $oldDigest = 'fdc7e183f12750a91b44fe80b7d14ac9bcb2344b8fccd5ecbfafddce0759c4e6' }
  'rc.4' { $oldVersion = '0.2.9-rc.4'; $oldDigest = '636b6d9e213866d9af9663c3fd9bcfbee9376a4baeb4c700ae96083362e06c16' }
  default { throw 'Unsupported historical baseline' }
}
$oldName = "computer-host-lan-v1.0.0-$Baseline-windows-x64-unsigned-setup.exe"
$old = Join-Path $env:RUNNER_TEMP $oldName
Invoke-WebRequest -Uri "https://github.com/ldeora/SmartThingsEdgeDrivers/releases/download/computer-host-lan-v1.0.0-$Baseline/$oldName" -OutFile $old
if ((Get-FileHash -LiteralPath $old).Hash -ine $oldDigest) { throw "Published $Baseline checksum mismatch" }
$dir = Join-Path $env:RUNNER_TEMP 'qualified-candidate'
$entries = @(Get-Content -LiteralPath (Join-Path $dir 'SHA256SUMS.txt'))
# The release target table is validated by release assembly. Independently
# require the exact candidate asset names here before exercising rollback.
$manifest = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../../release.json') -Raw | ConvertFrom-Json
if ($manifest.integration -cne $Integration) { throw 'Candidate version mismatch' }
$prefix = "computer-host-lan-v$Integration"
$expected = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($suffix in @('source.zip', 'documentation.zip', 'windows-x64-unsigned.zip', 'windows-x64-unsigned-setup.exe')) {
  [void]$expected.Add("$prefix-$suffix")
}
$targets = @($manifest.linux_installer.targets)
if ($targets.Count -eq 0) { throw 'Missing Linux release targets' }
foreach ($target in $targets) {
  $arch = switch -CaseSensitive ($target.runtime) {
    'linux-amd64' { 'x64' }
    'linux-arm64' { 'arm64' }
    default { throw 'Unknown Linux release target' }
  }
  if ($target.asset_arch -cne $arch) { throw 'Linux target asset architecture mismatch' }
  $installer = "$prefix-linux-$arch-unsigned-installer"
  foreach ($name in @($installer, "$installer.sha256", "$installer.build-info.json", "$prefix-linux-$arch-third-party-notices.txt")) {
    if (-not $expected.Add($name)) { throw 'Duplicate release target asset' }
  }
}
if (-not $expected.Contains("$prefix-linux-x64-unsigned-installer")) { throw 'Missing AMD64 release target' }
if ($entries.Count -ne $expected.Count) { throw 'Unexpected release manifest count' }
foreach ($line in $entries) {
  if ($line -cnotmatch '^([0-9a-f]{64})  ([A-Za-z0-9._-]+)$setup = Join-Path $dir "computer-host-lan-v$Integration-windows-x64-unsigned-setup.exe"
$zip = Join-Path $dir "computer-host-lan-v$Integration-windows-x64-unsigned.zip"
$fixture = Join-Path $env:RUNNER_TEMP 'rollback-fixture/rollback-fixture.exe'
$hub = '192.0.2.20'
$port = 18765
$config = Join-Path $programs 'appsettings.json'
$exe = Join-Path $programs 'ComputerHost.WindowsAgent.exe'
$id = Join-Path $state 'installation-id'
$key = Join-Path $state 'control-token'
function RunSetup([string]$Path,[string]$Extra,[int]$Expected,[string]$Label) {
  $log = Join-Path $env:RUNNER_TEMP "$Label.log"
  $p = Start-Process -FilePath $Path -ArgumentList ("/VERYSILENT /SUPPRESSMSGBOXES /NORESTART $Extra /LOG=" + '"' + $log + '"') -PassThru
  if (-not $p.WaitForExit(180000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue; throw "Setup timeout: $Label" }
  if ($p.ExitCode -ne $Expected) { throw "Unexpected Setup exit: $Label ($($p.ExitCode))" }
  if ($Expected -ne 0 -and (Get-Content -LiteralPath $log -Raw) -notmatch 'Agent health, version, or identity could not be confirmed') { throw 'Expected post-copy health gate failure not observed' }
}
function AssertRuntime([string]$Version,[int]$Port) {
  $ready = $false
  for ($i=0; $i -lt 30; $i++) {
    try {
      $info = Invoke-RestMethod "http://127.0.0.1:$Port/v2/info" -TimeoutSec 2
      $health = Invoke-RestMethod "http://127.0.0.1:$Port/v2/health" -TimeoutSec 2
      if ($info.agent_version -eq $Version -and $info.protocol -eq 'computer-host-agent' -and $info.api_version -eq 2 -and $info.platform -eq 'windows' -and $health.id -ceq $info.id -and $health.status -eq 'running' -and $info.id -ceq (Get-Content -LiteralPath $id -Raw).Trim()) { $ready=$true; break }
    } catch {}
    Start-Sleep -Seconds 1
  }
  if (-not $ready -or (Get-Service ComputerHostAgent).Status -ne 'Running') { throw 'Expected runtime/service unavailable' }
  $cfg = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json
  if ($cfg.HostAgent.EnablePowerControl -ne $true -or [int]$cfg.HostAgent.Port -ne $Port) { throw 'Power choice or configured port lost' }
  $actions = @($info.power_actions | Sort-Object)
  return ($actions -join ',')
}
function AssertFirewall([int]$Port) {
  $rule = @(Get-NetFirewallRule -PolicyStore PersistentStore -Name 'ComputerHostAgent-TCP8765')
  if ($rule.Count -ne 1 -or [string]$rule[0].Profile -ne 'Private' -or [string]$rule[0].Enabled -ne 'True' -or [string]$rule[0].Direction -ne 'Inbound' -or [string]$rule[0].Action -ne 'Allow') { throw 'Firewall rule mismatch' }
  $address = @($rule[0] | Get-NetFirewallAddressFilter)
  $ports = @($rule[0] | Get-NetFirewallPortFilter)
  $app = @($rule[0] | Get-NetFirewallApplicationFilter)
  if ($address.Count -ne 1 -or [string]$address[0].RemoteAddress -ne $hub -or $ports.Count -ne 1 -or [string]$ports[0].LocalPort -ne [string]$Port -or [string]$ports[0].Protocol -notin @('TCP','6') -or $app.Count -ne 1 -or $app[0].Program -ine $exe) { throw 'Firewall scope, port or application mismatch' }
}
function AssertContinuity {
  if ((Get-FileHash -LiteralPath $id).Hash -cne $idHash -or (Get-FileHash -LiteralPath $key).Hash -cne $keyHash) { throw 'Credential continuity failure' }
  if (Test-Path -LiteralPath $snapshot) { throw 'Rollback snapshot left behind' }
  AssertFirewall $port
}
RunSetup $old "/HUBIP=$hub /ENABLEPOWER=1" 0 "published-$Baseline"
$null = AssertRuntime $oldVersion 8765
# Setup has no custom port switch. Customize the installed historical configuration
# and its actual firewall rule, then prove it is working before the upgrade.
Stop-Service ComputerHostAgent
$cfg = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json
$cfg.HostAgent.Port = $port
[IO.File]::WriteAllText($config, ($cfg | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
Get-NetFirewallRule -PolicyStore PersistentStore -Name 'ComputerHostAgent-TCP8765' | Get-NetFirewallPortFilter | Set-NetFirewallPortFilter -LocalPort $port | Out-Null
Start-Service ComputerHostAgent
$baselineActions = AssertRuntime $oldVersion $port
if ($baselineActions -notin @('','reboot,shutdown,suspend')) { throw "Unexpected $Baseline power actions" }
if (-not $baselineActions) { Write-Warning 'Runner cannot advertise power; only opt-in preservation is qualified here' }
$idHash = (Get-FileHash -LiteralPath $id).Hash
$keyHash = (Get-FileHash -LiteralPath $key).Hash
$configHash = (Get-FileHash -LiteralPath $config).Hash
$exeHash = (Get-FileHash -LiteralPath $exe).Hash
AssertContinuity
# The separately built fixture changes only the expected version passed by
# Setup to the real post-copy health gate. It cannot be released.
RunSetup $fixture '' 17 'fault-only-setup'
if ((AssertRuntime $oldVersion $port) -cne $baselineActions) { throw 'Setup rollback lost power availability' }
AssertContinuity
if ((Get-FileHash -LiteralPath $exe).Hash -cne $exeHash -or (Get-FileHash -LiteralPath $config).Hash -cne $configHash) { throw 'Setup rollback did not restore original binary/config bytes' }
Write-Host "PASS post-copy Setup failure restored published $Baseline"
# Also exercise the actual candidate ZIP rollback path with its supported
# ExpectedVersion parameter; no mutation of the downloaded candidate.
$unpack = Join-Path $env:RUNNER_TEMP 'cross-version-zip'
Expand-Archive -LiteralPath $zip -DestinationPath $unpack
& powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $unpack 'scripts/Verify-Package.ps1')
if ($LASTEXITCODE -ne 0) { throw 'Candidate ZIP integrity failed' }
$diag = Join-Path $env:RUNNER_TEMP 'zip-health-failure.txt'
& powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $unpack 'scripts/Install-WindowsAgent.ps1') -ExpectedVersion '9.9.9' -DiagnosticPath $diag
if ($LASTEXITCODE -eq 0) { throw 'ZIP fault unexpectedly succeeded' }
# The expected native failure has been consumed; Start-Process does not reset LASTEXITCODE.
$global:LASTEXITCODE = 0
if ((Get-Content -LiteralPath $diag -Raw) -notmatch 'Agent health, version, or identity could not be confirmed' -or (Get-Content -LiteralPath $diag -Raw) -notmatch 'Previous application files, supported firewall configuration and service restored') { throw 'Expected ZIP health-gate rollback missing' }
if ((AssertRuntime $oldVersion $port) -cne $baselineActions) { throw 'ZIP rollback lost power availability' }
AssertContinuity
if ((Get-FileHash -LiteralPath $exe).Hash -cne $exeHash -or (Get-FileHash -LiteralPath $config).Hash -cne $configHash) { throw 'ZIP rollback did not restore original binary/config bytes' }
Write-Host "PASS candidate ZIP failure restored published $Baseline"
RunSetup $setup '' 0 'exact-candidate-setup'
if ((AssertRuntime $AgentVersion $port) -cne $baselineActions) { throw 'Upgrade changed power availability' }
AssertContinuity
Write-Host "PASS published $Baseline -> exact candidate Setup, preserved custom port, firewall, identity, key and power preference"
) { throw 'Invalid checksum manifest entry' }
  $digest = $Matches[1]
  $filename = $Matches[2]
  if (-not $expected.Remove($filename)) { throw 'Unexpected or duplicate candidate checksum entry' }
  if ((Get-FileHash -LiteralPath (Join-Path $dir $filename)).Hash -ine $digest) { throw 'Candidate checksum mismatch' }
}
if ($expected.Count -ne 0) { throw 'Missing candidate checksum entries' }
$setup = Join-Path $dir "computer-host-lan-v$Integration-windows-x64-unsigned-setup.exe"
$zip = Join-Path $dir "computer-host-lan-v$Integration-windows-x64-unsigned.zip"
$fixture = Join-Path $env:RUNNER_TEMP 'rollback-fixture/rollback-fixture.exe'
$hub = '192.0.2.20'
$port = 18765
$config = Join-Path $programs 'appsettings.json'
$exe = Join-Path $programs 'ComputerHost.WindowsAgent.exe'
$id = Join-Path $state 'installation-id'
$key = Join-Path $state 'control-token'
function RunSetup([string]$Path,[string]$Extra,[int]$Expected,[string]$Label) {
  $log = Join-Path $env:RUNNER_TEMP "$Label.log"
  $p = Start-Process -FilePath $Path -ArgumentList ("/VERYSILENT /SUPPRESSMSGBOXES /NORESTART $Extra /LOG=" + '"' + $log + '"') -PassThru
  if (-not $p.WaitForExit(180000)) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue; throw "Setup timeout: $Label" }
  if ($p.ExitCode -ne $Expected) { throw "Unexpected Setup exit: $Label ($($p.ExitCode))" }
  if ($Expected -ne 0 -and (Get-Content -LiteralPath $log -Raw) -notmatch 'Agent health, version, or identity could not be confirmed') { throw 'Expected post-copy health gate failure not observed' }
}
function AssertRuntime([string]$Version,[int]$Port) {
  $ready = $false
  for ($i=0; $i -lt 30; $i++) {
    try {
      $info = Invoke-RestMethod "http://127.0.0.1:$Port/v2/info" -TimeoutSec 2
      $health = Invoke-RestMethod "http://127.0.0.1:$Port/v2/health" -TimeoutSec 2
      if ($info.agent_version -eq $Version -and $info.protocol -eq 'computer-host-agent' -and $info.api_version -eq 2 -and $info.platform -eq 'windows' -and $health.id -ceq $info.id -and $health.status -eq 'running' -and $info.id -ceq (Get-Content -LiteralPath $id -Raw).Trim()) { $ready=$true; break }
    } catch {}
    Start-Sleep -Seconds 1
  }
  if (-not $ready -or (Get-Service ComputerHostAgent).Status -ne 'Running') { throw 'Expected runtime/service unavailable' }
  $cfg = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json
  if ($cfg.HostAgent.EnablePowerControl -ne $true -or [int]$cfg.HostAgent.Port -ne $Port) { throw 'Power choice or configured port lost' }
  $actions = @($info.power_actions | Sort-Object)
  return ($actions -join ',')
}
function AssertFirewall([int]$Port) {
  $rule = @(Get-NetFirewallRule -PolicyStore PersistentStore -Name 'ComputerHostAgent-TCP8765')
  if ($rule.Count -ne 1 -or [string]$rule[0].Profile -ne 'Private' -or [string]$rule[0].Enabled -ne 'True' -or [string]$rule[0].Direction -ne 'Inbound' -or [string]$rule[0].Action -ne 'Allow') { throw 'Firewall rule mismatch' }
  $address = @($rule[0] | Get-NetFirewallAddressFilter)
  $ports = @($rule[0] | Get-NetFirewallPortFilter)
  $app = @($rule[0] | Get-NetFirewallApplicationFilter)
  if ($address.Count -ne 1 -or [string]$address[0].RemoteAddress -ne $hub -or $ports.Count -ne 1 -or [string]$ports[0].LocalPort -ne [string]$Port -or [string]$ports[0].Protocol -notin @('TCP','6') -or $app.Count -ne 1 -or $app[0].Program -ine $exe) { throw 'Firewall scope, port or application mismatch' }
}
function AssertContinuity {
  if ((Get-FileHash -LiteralPath $id).Hash -cne $idHash -or (Get-FileHash -LiteralPath $key).Hash -cne $keyHash) { throw 'Credential continuity failure' }
  if (Test-Path -LiteralPath $snapshot) { throw 'Rollback snapshot left behind' }
  AssertFirewall $port
}
RunSetup $old "/HUBIP=$hub /ENABLEPOWER=1" 0 "published-$Baseline"
$null = AssertRuntime $oldVersion 8765
# Setup has no custom port switch. Customize the installed historical configuration
# and its actual firewall rule, then prove it is working before the upgrade.
Stop-Service ComputerHostAgent
$cfg = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json
$cfg.HostAgent.Port = $port
[IO.File]::WriteAllText($config, ($cfg | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
Get-NetFirewallRule -PolicyStore PersistentStore -Name 'ComputerHostAgent-TCP8765' | Get-NetFirewallPortFilter | Set-NetFirewallPortFilter -LocalPort $port | Out-Null
Start-Service ComputerHostAgent
$baselineActions = AssertRuntime $oldVersion $port
if ($baselineActions -notin @('','reboot,shutdown,suspend')) { throw "Unexpected $Baseline power actions" }
if (-not $baselineActions) { Write-Warning 'Runner cannot advertise power; only opt-in preservation is qualified here' }
$idHash = (Get-FileHash -LiteralPath $id).Hash
$keyHash = (Get-FileHash -LiteralPath $key).Hash
$configHash = (Get-FileHash -LiteralPath $config).Hash
$exeHash = (Get-FileHash -LiteralPath $exe).Hash
AssertContinuity
# The separately built fixture changes only the expected version passed by
# Setup to the real post-copy health gate. It cannot be released.
RunSetup $fixture '' 17 'fault-only-setup'
if ((AssertRuntime $oldVersion $port) -cne $baselineActions) { throw 'Setup rollback lost power availability' }
AssertContinuity
if ((Get-FileHash -LiteralPath $exe).Hash -cne $exeHash -or (Get-FileHash -LiteralPath $config).Hash -cne $configHash) { throw 'Setup rollback did not restore original binary/config bytes' }
Write-Host "PASS post-copy Setup failure restored published $Baseline"
# Also exercise the actual candidate ZIP rollback path with its supported
# ExpectedVersion parameter; no mutation of the downloaded candidate.
$unpack = Join-Path $env:RUNNER_TEMP 'cross-version-zip'
Expand-Archive -LiteralPath $zip -DestinationPath $unpack
& powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $unpack 'scripts/Verify-Package.ps1')
if ($LASTEXITCODE -ne 0) { throw 'Candidate ZIP integrity failed' }
$diag = Join-Path $env:RUNNER_TEMP 'zip-health-failure.txt'
& powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $unpack 'scripts/Install-WindowsAgent.ps1') -ExpectedVersion '9.9.9' -DiagnosticPath $diag
if ($LASTEXITCODE -eq 0) { throw 'ZIP fault unexpectedly succeeded' }
# The expected native failure has been consumed; Start-Process does not reset LASTEXITCODE.
$global:LASTEXITCODE = 0
if ((Get-Content -LiteralPath $diag -Raw) -notmatch 'Agent health, version, or identity could not be confirmed' -or (Get-Content -LiteralPath $diag -Raw) -notmatch 'Previous application files, supported firewall configuration and service restored') { throw 'Expected ZIP health-gate rollback missing' }
if ((AssertRuntime $oldVersion $port) -cne $baselineActions) { throw 'ZIP rollback lost power availability' }
AssertContinuity
if ((Get-FileHash -LiteralPath $exe).Hash -cne $exeHash -or (Get-FileHash -LiteralPath $config).Hash -cne $configHash) { throw 'ZIP rollback did not restore original binary/config bytes' }
Write-Host "PASS candidate ZIP failure restored published $Baseline"
RunSetup $setup '' 0 'exact-candidate-setup'
if ((AssertRuntime $AgentVersion $port) -cne $baselineActions) { throw 'Upgrade changed power availability' }
AssertContinuity
Write-Host "PASS published $Baseline -> exact candidate Setup, preserved custom port, firewall, identity, key and power preference"
