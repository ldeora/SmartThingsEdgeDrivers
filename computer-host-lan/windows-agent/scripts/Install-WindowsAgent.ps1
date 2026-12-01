# Experimental Windows Service installer. Run from elevated PowerShell on an isolated test PC.
# Power is strictly opt-in. Never changes sleep/fast-startup/WOL settings or firmware.
[CmdletBinding(SupportsShouldProcess=$true)]
param(
  [string]$PublishedDirectory = '',
  [switch]$SkipFirewall,
  [switch]$EnablePower,
  [switch]$DisablePower,
  [switch]$LocalSubnet,
  [switch]$InspectConfiguration,
  [switch]$ValidateOnly,
  [string]$ConfigurationPath = '',
  [string]$InstallResultPath = '',
  [switch]$UseExistingFiles,
  [string]$HubIPv4 = '',
  [string]$DiagnosticPath = '',
  [string]$ExpectedVersion = ''
)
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
$zipPrepared = $false
$zipCommitStarted = $false
$freshStarted = $false
$serviceAttempted = $false
$serviceCreated = $false
$firewallAttempted = $false
$firewallCreated = $false
try {
  $inspectionStage = 'initialization'
  $service = 'ComputerHostAgent'
  # Inno Setup invokes Windows PowerShell from a 32-bit bootstrapper on some
  # systems. ProgramFiles in that process may mean Program Files (x86).
  # ProgramW6432 always identifies the 64-bit installation root on x64.
  $programRoot = if ([Environment]::Is64BitOperatingSystem -and $env:ProgramW6432) {
    $env:ProgramW6432
  } else {
    $env:ProgramFiles
  }
  $programs = Join-Path $programRoot 'Computer Host Agent'
  $state = Join-Path $env:ProgramData 'ComputerHostAgent'
  $exe = Join-Path $programs 'ComputerHost.WindowsAgent.exe'
  function Test-HubIPv4([string]$Address) {
    $addr = $null
    return ([Net.IPAddress]::TryParse($Address, [ref]$addr) -and
      $addr.ToString() -ceq $Address -and
      $addr.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork -and
      $addr.GetAddressBytes()[0] -gt 0 -and $addr.GetAddressBytes()[0] -ne 127 -and
      $addr.GetAddressBytes()[0] -lt 224 -and
      -not ($addr.GetAddressBytes()[0] -eq 169 -and $addr.GetAddressBytes()[1] -eq 254))
  }
  if ($EnablePower -and $DisablePower) { throw 'Choose either -EnablePower or -DisablePower, not both.' }
  if (($PSBoundParameters.ContainsKey('HubIPv4') -and -not (Test-HubIPv4 $HubIPv4)) -or
      ($HubIPv4 -and $LocalSubnet) -or ($SkipFirewall -and ($HubIPv4 -or $LocalSubnet))) {
    throw 'Choose one valid firewall option: -HubIPv4, -LocalSubnet or -SkipFirewall.'
  }
  if (-not $InspectConfiguration -and -not $ValidateOnly) {
    # Windows PowerShell 5.1 -File can evaluate parameter defaults before
    # PSScriptRoot is populated. Resolve the ZIP default inside the body;
    # neither read-only operation needs a published executable.
    if (-not $PublishedDirectory) {
      $PublishedDirectory = Join-Path (Split-Path -Parent $PSScriptRoot) 'publish/win-x64'
    }
    $source = Join-Path $PublishedDirectory 'ComputerHost.WindowsAgent.exe'
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw "Published executable not found: $source" }
    if ($UseExistingFiles -and -not [string]::Equals(
        [IO.Path]::GetFullPath($PublishedDirectory).TrimEnd('\'),
        [IO.Path]::GetFullPath($programs).TrimEnd('\'),
        [StringComparison]::OrdinalIgnoreCase)) {
      throw '-UseExistingFiles requires PublishedDirectory to be the Program Files install directory.'
    }
    # Setup supplies its compiled-in version; ZIP/source installs use the
    # published executable's informational version (without build metadata).
    if (-not $ExpectedVersion) {
      $ExpectedVersion = ([Diagnostics.FileVersionInfo]::GetVersionInfo(
        [IO.Path]::GetFullPath($source)).ProductVersion -split '\+', 2)[0]
    }
    if ($ExpectedVersion -cnotmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:-(?:rc|beta)\.[0-9]+)?\z') {
      throw 'Cannot determine a valid expected agent version before installation.'
    }
    $healthScript = Join-Path $PSScriptRoot 'Check-WindowsAgentHealth.ps1'
    $prepareScript = Join-Path $PSScriptRoot 'Prepare-WindowsAgentUpgrade.ps1'
    $restoreScript = Join-Path $PSScriptRoot 'Restore-WindowsAgentUpgrade.ps1'
    if (-not (Test-Path -LiteralPath $healthScript -PathType Leaf)) { throw 'Matching agent health script missing.' }
    if (-not $UseExistingFiles -and
        (-not (Test-Path -LiteralPath $prepareScript -PathType Leaf) -or
         -not (Test-Path -LiteralPath $restoreScript -PathType Leaf))) {
      throw 'Matching upgrade recovery scripts missing.'
    }
  }
  $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
  if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run PowerShell as Administrator.' }
  $inspectionStage = 'service ownership'
  $existing = Get-Service -Name $service -ErrorAction SilentlyContinue
  if ($existing) {
    $installedService = Get-CimInstance Win32_Service -Filter "Name='$service'"
    if ($installedService.StartName -ne 'NT AUTHORITY\LocalService' -or
        -not [string]::Equals($installedService.PathName.Trim().Trim('"'), $exe,
          [StringComparison]::OrdinalIgnoreCase)) {
      throw 'Existing service has unexpected binary/account; refusing to replace it.'
    }
  }
  # Read only; never assume that absence, malformed configuration or a
  # foreign firewall rule is consent to widen access or enable power.
  $inspectionStage = 'existing configuration'
  $configPath = Join-Path $programs 'appsettings.json'
  # The same narrow port contract is used in the read-only health gate.
  # Absent is the documented default; an explicit null, invalid value or
  # non-integral JSON number is not permission to fall back to another port.
  function Get-ConfiguredPort($Config) {
    if ($Config.HostAgent -isnot [pscustomobject]) {
      throw 'Existing HostAgent configuration is invalid.'
    }
    $property = $Config.HostAgent.PSObject.Properties['Port']
    if ($null -eq $property) { return 8765 }
    $value = $property.Value
    $parsed = 0
    if (($value -isnot [int] -and $value -isnot [long] -and $value -isnot [string]) -or
        [string]$value -cnotmatch '^[0-9]+\z' -or
        -not [int]::TryParse([string]$value, [ref]$parsed) -or
        $parsed -lt 1024 -or $parsed -gt 65535) {
      throw 'HostAgent:Port must be a valid TCP port (1024-65535); remove the setting only to select the default.'
    }
    return $parsed
  }
  $previousPower = $false
  $retainedConfigPresent = Test-Path -LiteralPath $configPath
  if ($existing -or $retainedConfigPresent) {
    if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) { throw 'Existing agent configuration is missing.' }
    try { $previousConfig = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json }
    catch { throw 'Existing agent configuration cannot be read as JSON.' }
    $null = Get-ConfiguredPort $previousConfig
    $storedPower = $previousConfig.HostAgent.PSObject.Properties['EnablePowerControl']
    if ($null -ne $storedPower) {
      if ($storedPower.Value -isnot [bool]) { throw 'Existing power preference is not a JSON boolean.' }
      if ($existing) { $previousPower = $storedPower.Value }
    }
  }
  # A fresh ZIP install uses the published settings; a retained file is
  # validated above even if the service was previously unregistered.
  if (-not $retainedConfigPresent -and -not $InspectConfiguration -and -not $ValidateOnly) {
    try { $sourceConfig = Get-Content -LiteralPath (Join-Path $PublishedDirectory 'appsettings.json') -Raw | ConvertFrom-Json }
    catch { throw 'Published agent configuration cannot be read as JSON.' }
    $null = Get-ConfiguredPort $sourceConfig
  }
  function Get-PreviousFirewallScope {
    try {
      $rules = @(Get-NetFirewallRule -PolicyStore PersistentStore -Name 'ComputerHostAgent-TCP8765' -ErrorAction Stop)
      if ($rules.Count -ne 1) { return 'unknown' }
      $rule = $rules[0]
      if ([string]$rule.Enabled -ne 'True' -or [string]$rule.Profile -ne 'Private' -or
          [string]$rule.Direction -ne 'Inbound' -or [string]$rule.Action -ne 'Allow') { return 'unknown' }
      $app = @($rule | Get-NetFirewallApplicationFilter -ErrorAction Stop)
      $port = @($rule | Get-NetFirewallPortFilter -ErrorAction Stop)
      $address = @($rule | Get-NetFirewallAddressFilter -ErrorAction Stop)
      $serviceFilter = @($rule | Get-NetFirewallServiceFilter -ErrorAction Stop)
      if ($app.Count -ne 1 -or $port.Count -ne 1 -or $address.Count -ne 1 -or $serviceFilter.Count -ne 1 -or
          -not [string]::Equals($app[0].Program, $exe, [StringComparison]::OrdinalIgnoreCase) -or
          [string]$port[0].Protocol -notin @('TCP','6') -or
          @($port[0].LocalPort).Count -ne 1 -or [string]$port[0].LocalPort -notmatch '^\d+$' -or
          [string]$port[0].RemotePort -ne 'Any' -or [string]$address[0].LocalAddress -ne 'Any' -or
          [string]$serviceFilter[0].Service -ne 'Any') { return 'unknown' }
      $remote = @($address[0].RemoteAddress)
      if ($remote.Count -ne 1) { return 'unknown' }
      if ($remote[0] -eq 'LocalSubnet') { return 'LocalSubnet' }
      if (Test-HubIPv4 $remote[0]) { return [string]$remote[0] }
    } catch { }
    return 'unknown'
  }
  $inspectionStage = 'firewall scope'
  $previousScope = if ($existing -and ($InspectConfiguration -or (-not $SkipFirewall -and -not $HubIPv4 -and -not $LocalSubnet))) {
    Get-PreviousFirewallScope
  } else { 'unknown' }
  if ($InspectConfiguration) {
    if (-not $ConfigurationPath) { throw 'Inspection requires -ConfigurationPath.' }
    $kind = if ($existing) { 'upgrade' } else { 'fresh' }
    $power = if ($previousPower) { 'on' } else { 'off' }
    $inspectionStage = 'write inspection response'
    # One ASCII record, with no trailing line or BOM ambiguity in Setup.
    [IO.File]::WriteAllText($ConfigurationPath, "$kind|$power|$previousScope", [Text.Encoding]::ASCII)
    return
  }
  $effectivePower = if ($EnablePower) { $true } elseif ($DisablePower) { $false } else { $previousPower }
  $remoteScope = if ($HubIPv4) { $HubIPv4 } elseif ($LocalSubnet) { 'LocalSubnet' } else { $previousScope }
  if (-not $SkipFirewall -and $remoteScope -eq 'unknown') {
    throw 'No validated firewall scope. Specify -HubIPv4 or explicitly choose -LocalSubnet before installation.'
  }
  # ProgramData permits standard users to create subdirectories. The state
  # directory must therefore be created with its final protected DACL in the
  # CreateDirectory call; never create it first and tighten permissions later.
  $adminSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
  $systemSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
  $localServiceSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-19')
  # Match StateProtection's SERVICE policy, never its explicit-directory
  # development-console exception or membership in the local admin group.
  $trustedAdminSids = @($adminSid.Value, $systemSid.Value)

  # sc.exe computes the SID for a service name even before that service is
  # registered. Trust only this service's SID, never every S-1-5-80-* SID.
  $serviceSidOutput = (& sc.exe showsid $service 2>&1 | Out-String)
  if ($LASTEXITCODE -ne 0) {
    throw 'Unable to calculate the ComputerHostAgent service SID; refusing to handle persistent state.'
  }
  $serviceSidMatch = [regex]::Match($serviceSidOutput, 'S-1-5-80-(?:\d+-){4}\d+')
  if (-not $serviceSidMatch.Success) {
    throw 'Windows did not return a valid ComputerHostAgent service SID; refusing to handle persistent state.'
  }
  # StateProtection.cs pins this exact service SID. A disagreement must
  # fail closed instead of allowing a different service into private state.
  if ($serviceSidMatch.Value -cne 'S-1-5-80-3087533459-2037897677-1353449284-3397642928-3366244619') {
    throw 'ComputerHostAgent service SID does not match the runtime policy.'
  }
  $serviceSid = [Security.Principal.SecurityIdentifier]::new($serviceSidMatch.Value)
  $identitySids = @($systemSid, $adminSid)

  $stateRecovery = 'Do not delete the state folder. Preserve installation-id and control-token. Ask an administrator to inspect the original ownership, permissions and path before retrying. If an untrusted account could read or modify the key, treat it as compromised and arrange deliberate credential recovery and replacement; changing ownership alone cannot establish trust. See the Windows state troubleshooting instructions. The installer never deletes or rotates credentials automatically.'
  $ownerRecovery = 'If the only issue is ownership by a verified trusted individual administrator, and the original state and permissions have been checked, an administrator can set the owner of the affected entry to the built-in Administrators group and retry. Do not follow links or reset permissions recursively. ' + $stateRecovery
  # Keep the raw descriptor checks in lockstep with StateProtection.cs.
  # This is read-only service-policy validation in the installer identity,
  # not proof of effective access under a live LocalService service token.
  function Assert-ServiceStateDescriptor(
    [Security.AccessControl.RawSecurityDescriptor]$Descriptor,
    [ValidateSet('Directory','ControlToken','AgentFile')][string]$Kind,
    [string]$Path) {
    $ownerAllowed = $trustedAdminSids
    if ($Kind -eq 'AgentFile') {
      $ownerAllowed = @($trustedAdminSids + $localServiceSid.Value + $serviceSid.Value)
    }
    if ($null -eq $Descriptor.Owner -or $ownerAllowed -notcontains $Descriptor.Owner.Value) {
      throw "ComputerHostAgent state has an untrusted owner; refusing to read or replace retained credentials: $Path. $ownerRecovery"
    }
    if ($Kind -ne 'AgentFile' -and
        ($Descriptor.ControlFlags -band [Security.AccessControl.ControlFlags]::DiscretionaryAclProtected) -eq 0) {
      throw "Existing ComputerHostAgent state has an unprotected access list; refusing installation: $Path. $stateRecovery"
    }
    $dacl = $Descriptor.DiscretionaryAcl
    if ($null -eq $dacl) {
      throw "ComputerHostAgent state has a null access list; refusing installation: $Path. $stateRecovery"
    }
    $readMask = [int]([Security.AccessControl.FileSystemRights]::Read -bor [Security.AccessControl.FileSystemRights]::Synchronize)
    foreach ($ace in $dacl) {
      if ($ace -isnot [Security.AccessControl.CommonAce] -or $ace.IsCallback -or
          $ace.AceQualifier -notin @([Security.AccessControl.AceQualifier]::AccessAllowed,
                                     [Security.AccessControl.AceQualifier]::AccessDenied)) {
        throw "ComputerHostAgent state contains an unsupported access entry; refusing installation: $Path. $stateRecovery"
      }
      if ($ace.AceQualifier -eq [Security.AccessControl.AceQualifier]::AccessDenied) { continue }
      $subject = $ace.SecurityIdentifier.Value
      if ($trustedAdminSids -notcontains $subject -and $subject -ne $serviceSid.Value) {
        throw "ComputerHostAgent state grants access to an untrusted principal; refusing installation: $Path. $stateRecovery"
      }
      if ($Kind -eq 'ControlToken' -and $subject -eq $serviceSid.Value -and
          ($ace.AccessMask -band (-bnot $readMask)) -ne 0) {
        throw "ComputerHostAgent service has excessive control-token permissions; refusing installation: $Path. $stateRecovery"
      }
    }
  }

  function Test-StateEntryPresent([string]$Path) {
    # Unlike a provider existence check, inspect the entry itself. Missing
    # paths are allowed; access errors and reparse points are not absence.
    try { $null = [IO.File]::GetAttributes($Path); return $true }
    catch [IO.FileNotFoundException] { return $false }
    catch [IO.DirectoryNotFoundException] { return $false }
  }

  function Assert-TrustedStateEntry([string]$Path,
    [ValidateSet('Directory','ControlToken','AgentFile')][string]$Kind) {
    $entry = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    $isDirectory = $Kind -eq 'Directory'
    if ($isDirectory -and -not $entry.PSIsContainer) {
      throw "ComputerHostAgent state path is not a directory; refusing installation: $Path"
    }
    if (-not $isDirectory -and $entry.PSIsContainer) {
      throw "ComputerHostAgent state file is a directory; refusing installation: $Path"
    }
    if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
      throw "ComputerHostAgent state contains a reparse point; refusing to follow it: $Path. $stateRecovery"
    }
    # Inno Setup may launch Windows PowerShell 5.1 with restricted module
    # auto-loading, so use .NET access-control APIs on 5.1.
    if ($PSVersionTable.PSVersion.Major -le 5) {
      if ($isDirectory) {
        $security = ([IO.DirectoryInfo]::new($Path)).GetAccessControl()
      } else {
        $security = ([IO.FileInfo]::new($Path)).GetAccessControl()
      }
    } else {
      # .NET (PowerShell 7) exposes the equivalent extension methods.
      if ($isDirectory) {
        $security = [System.IO.FileSystemAclExtensions]::GetAccessControl([IO.DirectoryInfo]::new($Path))
      } else {
        $security = [System.IO.FileSystemAclExtensions]::GetAccessControl([IO.FileInfo]::new($Path))
      }
    }
    $descriptor = [Security.AccessControl.RawSecurityDescriptor]::new(
      $security.GetSecurityDescriptorBinaryForm(), 0)
    Assert-ServiceStateDescriptor $descriptor $Kind $Path
  }
  function Set-StateDirectoryAcl([string]$Path, $Acl) {
    if ($PSVersionTable.PSVersion.Major -le 5) {
      ([IO.DirectoryInfo]::new($Path)).SetAccessControl($Acl)
    } else {
      Set-Acl -LiteralPath $Path -AclObject $Acl
    }
  }
  function Set-StateFileAcl([string]$Path, $Acl) {
    if ($PSVersionTable.PSVersion.Major -le 5) {
      ([IO.FileInfo]::new($Path)).SetAccessControl($Acl)
    } else {
      Set-Acl -LiteralPath $Path -AclObject $Acl
    }
  }
  function Assert-ExistingStateFiles {
    foreach ($name in @('control-token', 'installation-id', 'boot-session.json')) {
      $existingFile = Join-Path $state $name
      if (Test-StateEntryPresent $existingFile) {
        $kind = if ($name -eq 'control-token') { 'ControlToken' } else { 'AgentFile' }
        Assert-TrustedStateEntry $existingFile $kind
      }
    }
  }

  $stateDirectoryAcl = New-Object System.Security.AccessControl.DirectorySecurity
  $stateDirectoryAcl.SetAccessRuleProtection($true, $false)
  $stateDirectoryAcl.SetOwner($adminSid)
  foreach ($sid in @($systemSid, $adminSid, $serviceSid)) {
    $stateDirectoryAcl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
      $sid, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow'))
  }

  if (Test-StateEntryPresent $state) {
    Assert-TrustedStateEntry $state 'Directory'
    Assert-ExistingStateFiles
  }
  # Validate the same bounded credential format as the service before any
  # stop, copy or ACL change. Never echo the retained secret or its hash.
  $tokenPath = Join-Path $state 'control-token'
  $identityPath = Join-Path $state 'installation-id'
  function Assert-RetainedPowerKey {
    Assert-TrustedStateEntry $tokenPath 'ControlToken'
    $stream = [IO.File]::Open($tokenPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try {
      if ($stream.Length -gt 256) { throw 'Existing control-token invalid or oversized; refusing to rotate automatically.' }
      $reader = [IO.StreamReader]::new($stream)
      try {
        if ($reader.ReadToEnd().Trim() -cnotmatch '^[a-fA-F0-9]{64}\z') {
          throw 'Existing control-token invalid or oversized; refusing to rotate automatically.'
        }
      } finally { $reader.Dispose() }
    } finally { $stream.Dispose() }
  }
  $retainedKeyHash = $null
  $retainedIdentityHash = $null
  if (Test-StateEntryPresent $tokenPath) {
    if ($effectivePower) { Assert-RetainedPowerKey }
    # Record continuity of bounded, ACL-validated material even on opt-out.
    # An oversized disabled token is neither consumed nor rewritten.
    if ((Get-Item -LiteralPath $tokenPath -Force).Length -le 256) {
      $retainedKeyHash = (Get-FileSha256 $tokenPath)
    }
  } elseif ($effectivePower -and $existing -and $previousPower) {
    throw 'Previously enabled control-token is missing. Preserve identity; disable power explicitly or recover the original key before retrying.'
  }
  if (Test-StateEntryPresent $identityPath) {
    $id = [IO.File]::ReadAllText($identityPath, [Text.Encoding]::ASCII).Trim()
    $guid = [Guid]::Empty
    if (-not [Guid]::TryParseExact($id, 'D', [ref]$guid) -or $guid.ToString('D') -cne $id) {
      throw 'Existing installation identity is invalid; refusing to regenerate it.'
    }
    $retainedIdentityHash = (Get-FileSha256 $identityPath)
  } elseif ($existing) {
    throw 'Existing service has no retained installation identity; preserve state and recover the original identity before retrying.'
  }
  # A fresh operation has no previous service snapshot. Do not overwrite
  # an existing firewall rule that could not be attributed to this attempt.
  if (-not $existing -and -not $SkipFirewall) {
    $priorRules = @(Get-NetFirewallRule -PolicyStore PersistentStore -ErrorAction Stop |
      Where-Object Name -eq 'ComputerHostAgent-TCP8765')
    if ($priorRules.Count -ne 0) { throw 'Existing firewall rule without an installed service; inspect it before reinstalling.' }
  }
  # Setup's final read-only validation uses the actual chosen settings.
  if ($ValidateOnly) { return }
  if ($PSCmdlet.ShouldProcess($service, ('Install service; power enabled: ' + $effectivePower))) {
    # Setup already owns its pre-copy snapshot. ZIP upgrades must use the
    # same preparation/restore pair, never stop and overwrite directly.
    if (-not $UseExistingFiles) {
      & $prepareScript -SkipFirewallSnapshot:$SkipFirewall
      $zipPrepared = [bool]$existing
    } elseif ($existing -and (Get-Service -Name $service).Status -ne 'Stopped') {
      throw 'Setup did not stop the existing service before copying files.'
    }
    $freshStarted = -not $existing
    # This API creates the directory with its final DACL atomically. If an
    # attacker wins the path-creation race, an existing directory is returned
    # unchanged and the immediate owner/ACL/reparse check below rejects it.
    if ($PSVersionTable.PSVersion.Major -le 5) {
      [void][IO.Directory]::CreateDirectory($state, $stateDirectoryAcl)
    } else {
      [System.IO.FileSystemAclExtensions]::Create(
        [IO.DirectoryInfo]::new($state), $stateDirectoryAcl)
    }
    Assert-TrustedStateEntry $state 'Directory'
    # Canonicalize an already-existing, previously validated state directory.
    Set-StateDirectoryAcl $state $stateDirectoryAcl
    Assert-TrustedStateEntry $state 'Directory'
    Assert-ExistingStateFiles
    $configPath = Join-Path $programs 'appsettings.json'
    $preservedConfig = $null
    if (-not $UseExistingFiles -and (Test-Path -LiteralPath $configPath)) {
      # Keep customized settings across legacy PowerShell/ZIP upgrades.
      $preservedConfig = [IO.File]::ReadAllBytes($configPath)
    }
    if ($UseExistingFiles) {
      # Inno Setup owns the payload files and stops the service before
      # installing them. Never copy files over themselves.
      if (-not [string]::Equals(
          [IO.Path]::GetFullPath($PublishedDirectory).TrimEnd('\'),
          [IO.Path]::GetFullPath($programs).TrimEnd('\'),
          [StringComparison]::OrdinalIgnoreCase)) {
        throw '-UseExistingFiles requires PublishedDirectory to be the Program Files install directory.'
      }
    } else {
      New-Item -ItemType Directory -Path $programs -Force | Out-Null
      Copy-Item -Path (Join-Path $PublishedDirectory '*') -Destination $programs -Force -ErrorAction Stop
      if ($null -ne $preservedConfig) {
        [IO.File]::WriteAllBytes($configPath, $preservedConfig)
      }
    }
    # Preserve the valid previous preference unless explicitly changed.
    if (-not (Test-Path -LiteralPath $configPath)) { throw "Missing $configPath" }
    $config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
    $listenPort = Get-ConfiguredPort $config
    $config.HostAgent | Add-Member -NotePropertyName EnablePowerControl -NotePropertyValue $effectivePower -Force
    # Windows PowerShell 5.1's Set-Content -Encoding utf8 adds a BOM.
  # Write BOM-less UTF-8 consistently from either 32- or 64-bit PowerShell.
  $json = $config | ConvertTo-Json -Depth 10
  [System.IO.File]::WriteAllText($configPath, $json + "`n",
    (New-Object System.Text.UTF8Encoding($false)))
    # Revalidate the directory and every retained state file after ACL lockdown,
    # immediately before any existing control key can be read.
    Assert-TrustedStateEntry $state 'Directory'
    Assert-ExistingStateFiles
    $retainedPowerKey = $false
    if ($effectivePower) {
      $tokenPath = Join-Path $state 'control-token'
      $retainedPowerKey = [bool]($existing -and $previousPower -and (Test-Path -LiteralPath $tokenPath -PathType Leaf))
      if (-not (Test-Path -LiteralPath $tokenPath)) {
        # Publish the complete secret atomically. The state directory is
        # already protected, so no standard user can plant the destination.
        $temporaryToken = Join-Path $state ('control-token.' + [Guid]::NewGuid().ToString('N') + '.tmp')
        try {
          $keyBytes = New-Object byte[] 32
          $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
          try { $rng.GetBytes($keyBytes) } finally { $rng.Dispose() }
          $keyHex = ([BitConverter]::ToString($keyBytes)).Replace('-', '').ToLowerInvariant()
          [System.IO.File]::WriteAllText($temporaryToken, $keyHex + [Environment]::NewLine, [System.Text.Encoding]::ASCII)
          try { [System.IO.File]::Move($temporaryToken, $tokenPath) }
          catch [System.IO.IOException] {
            if (-not (Test-Path -LiteralPath $tokenPath)) { throw }
            # A concurrent elevated installer may have published the key first.
          }
        } finally {
          if (Test-Path -LiteralPath $temporaryToken) {
            Remove-Item -LiteralPath $temporaryToken -Force -ErrorAction SilentlyContinue
          }
        }
      }
      $keyAcl = New-Object System.Security.AccessControl.FileSecurity
      $keyAcl.SetAccessRuleProtection($true, $false)
      $keyAcl.SetOwner($adminSid)
      foreach ($who in $identitySids) {
        $keyAcl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
          $who, 'FullControl', 'Allow'))
      }
      $keyAcl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
        $serviceSid, 'Read', 'Allow'))
      Set-StateFileAcl $tokenPath $keyAcl
      Assert-TrustedStateEntry $tokenPath 'ControlToken'
      Assert-RetainedPowerKey
    }
    if (-not $existing) {
      # sc.exe requires the unusual spaces after its "name=" arguments.
      $binPath = '"' + $exe + '"'
      $serviceAttempted = $true
      & sc.exe create $service 'binPath=' $binPath 'start=' 'auto' 'obj=' 'NT AUTHORITY\LocalService' 'DisplayName=' 'Computer Host Agent (monitoring)' | Out-Host
      if ($LASTEXITCODE -ne 0) { throw 'Unable to register ComputerHostAgent Windows Service' }
      $serviceCreated = $true
      & sc.exe failure $service 'reset=' '3600' 'actions=' 'restart/5000/restart/10000/none/0' | Out-Host
      if ($LASTEXITCODE -ne 0) { throw 'Unable to set service recovery' }
    }
    # Add a unique service SID to the LocalService token before restricting
    # state permissions. Other unrelated LocalService processes must not read keys.
    & sc.exe sidtype $service unrestricted | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'Unable to configure per-service SID' }
    # Service metadata shown in services.msc; no effect on runtime configuration.
    # Apply it on both new installs and upgrades without making it a release blocker.
    $serviceDescription = 'Provides local computer status and system monitoring to Samsung SmartThings, with optional remote power management.'
    try {
      & sc.exe description $service $serviceDescription | Out-Host
      if ($LASTEXITCODE -ne 0) {
        Write-Warning 'Unable to update ComputerHostAgent service description; continuing installation.'
      }
    } catch {
      Write-Warning 'Unable to update ComputerHostAgent service description; continuing installation.'
    }
    # The firewall must match the actual HTTP listener, not just its default.
    if (-not $SkipFirewall) {
      if ($existing) {
        Get-NetFirewallRule -PolicyStore PersistentStore -Name 'ComputerHostAgent-TCP8765' -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction Stop
      } else {
        $priorRules = @(Get-NetFirewallRule -PolicyStore PersistentStore -ErrorAction Stop |
          Where-Object Name -eq 'ComputerHostAgent-TCP8765')
        if ($priorRules.Count -ne 0) { throw 'Firewall rule appeared during fresh installation; refusing to overwrite it.' }
      }
      $firewallAttempted = $true
      New-NetFirewallRule -Name 'ComputerHostAgent-TCP8765' -DisplayName 'Computer Host Agent (trusted LAN)' `
        -Direction Inbound -Action Allow -Protocol TCP -LocalPort $listenPort -Program $exe -Profile Private `
        -RemoteAddress $remoteScope -ErrorAction Stop | Out-Null
      $firewallCreated = $true
      Write-Warning "Firewall allows TCP $listenPort only from $remoteScope on PRIVATE networks. UDP/5353 mDNS remains subject to Windows network discovery policy."
      # Loopback /v2/health cannot detect a hub blocked by a Public profile.
      # This check only warns; never silently switch the Windows network to
      # Private or widen the firewall rule to Public.
      try {
        $networkProfiles = @(Get-NetConnectionProfile -ErrorAction Stop)
        $publicProfiles = @($networkProfiles | Where-Object {
          $_.NetworkCategory -eq 'Public' -and
          $_.IPv4Connectivity -ne 'Disconnected'
        })
        if ($publicProfiles.Count -gt 0) {
          Write-Warning 'An active Windows network profile is PUBLIC. The Computer Host firewall rule is PRIVATE-only, so SmartThings hub connections over that interface may be blocked even when localhost health checks pass. If this is a trusted home network, review its profile in Windows Settings > Network & internet; do not disable the firewall.'
        }
      } catch {
        # The native Inno PowerShell host can restrict module auto-loading.
        # Firewall installation must not fail due to optional diagnostics.
        Write-Warning 'Unable to inspect the Windows network profile. Verify that the hub-facing interface is PRIVATE; this installer does not open PUBLIC inbound access.'
      }
    }
    Start-Service -Name $service
    # PersistentIdentity creates this file as LocalService on first startup.
    # Its retained value is immutable, but ownership must not remain with a
    # generic service account: set Administrators as owner, while keeping the
    # per-service SID authorized to read/write the same file.
    $identityPath = Join-Path $state 'installation-id'
    for ($attempt = 0; $attempt -lt 20 -and -not (Test-Path -LiteralPath $identityPath); $attempt++) {
      Start-Sleep -Milliseconds 150
    }
    if (Test-Path -LiteralPath $identityPath -PathType Leaf) {
      $identityAcl = New-Object System.Security.AccessControl.FileSecurity
      $identityAcl.SetAccessRuleProtection($true, $false)
      $identityAcl.SetOwner($adminSid)
      foreach ($who in ($identitySids + @($serviceSid))) {
        $identityAcl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
          $who, 'FullControl', 'Allow'))
      }
      if ($PSVersionTable.PSVersion.Major -le 5) {
        ([IO.FileInfo]::new($identityPath)).SetAccessControl($identityAcl)
      } else { Set-Acl -LiteralPath $identityPath -AclObject $identityAcl }
    }
    if (Test-Path -LiteralPath $identityPath) {
      Assert-TrustedStateEntry $identityPath 'AgentFile'
    }
    $bootSessionPath = Join-Path $state 'boot-session.json'
    if (Test-Path -LiteralPath $bootSessionPath) {
      Assert-TrustedStateEntry $bootSessionPath 'AgentFile'
    }
    # Mandatory gate is inside the operation, so a failed fresh health
    # check can clean up its own service/rule rather than restore nothing.
    & $healthScript -ExpectedVersion $ExpectedVersion
    if ((Get-Service -Name $service -ErrorAction Stop).Status -ne 'Running') {
      throw 'Agent service did not remain running after the health gate.'
    }
    if ($retainedIdentityHash -and (Get-FileSha256 $identityPath) -cne $retainedIdentityHash) {
      throw 'Retained installation identity changed during installation.'
    }
    if ($retainedKeyHash -and (Get-FileSha256 $tokenPath) -cne $retainedKeyHash) {
      throw 'Retained power key changed during installation.'
    }
    if ($zipPrepared) {
      # A failed deletion may leave a partial snapshot. Never try to
      # roll back from it after successful runtime qualification.
      $zipCommitStarted = $true
      & $restoreScript -Mode Commit -RequireSnapshot
      $zipPrepared = $false
    }
    Get-Service -Name $service | Format-Table Name,Status,StartType
    Write-Host "Identity/state kept in $state. Power commands enabled: $effectivePower"
    if ($effectivePower) { Write-Warning 'Privileged commands are enabled. Keep control-token secret; put it in SmartThings device preferences only over a trusted channel. Never share it in logs.' }
    Write-Warning 'Unsigned development build: use only on a test PC and do not distribute as a trusted public installer.'
    # Advisory UI result only. Never include a key, key hash or host identity.
    # The actual health/version/identity gate remains mandatory in Setup.
    if ($InstallResultPath) {
      try {
        $kind = if ($existing) { 'upgrade' } else { 'fresh' }
        $keyStatus = if ($retainedPowerKey) { 'key-retained' } else { 'key-not-retained' }
        [IO.File]::WriteAllText($InstallResultPath, "$kind|$keyStatus", [Text.Encoding]::ASCII)
      } catch { Write-Warning 'Unable to write installation UI result; Setup will show standard onboarding.' }
    }
  }
  
} catch {
  $originalFailure = $_.Exception.Message
  $originalFailureType = $_.Exception.GetType().Name
  $recoveryMessage = ''
  if ($zipPrepared -and $zipCommitStarted) {
    $recoveryMessage = ' New agent passed its health gate but snapshot cleanup could not be confirmed. Preserve remaining rollback material and seek assistance; do not restore a partial snapshot.'
  } elseif ($zipPrepared) {
    try {
      & $restoreScript -Mode Restore -RequireSnapshot -KeepSnapshot
      if ($retainedIdentityHash -and (Get-FileSha256 $identityPath) -cne $retainedIdentityHash) {
        throw 'Retained identity continuity could not be confirmed.'
      }
      if ($retainedKeyHash -and (Get-FileSha256 $tokenPath) -cne $retainedKeyHash) {
        throw 'Retained key continuity could not be confirmed.'
      }
      & $restoreScript -Mode Commit -RequireSnapshot
      $recoveryMessage = ' Previous application files, supported firewall configuration and service restored; retained state was not deleted.'
    } catch {
      $recoveryMessage = ' Upgrade recovery incomplete: ' + $_.Exception.Message + ' Preserve rollback material and state; consult recovery instructions.'
    }
  } elseif ($freshStarted) {
    # Never invoke the normal uninstaller here: it can remove a rule or
    # application directory that existed before this failed attempt.
    $cleanupFailures = @()
    if ($serviceAttempted) {
      try {
        $created = Get-CimInstance Win32_Service -Filter "Name='$service'" -ErrorAction Stop
        if ($created) {
          if (-not $serviceCreated -or $created.StartName -ne 'NT AUTHORITY\LocalService' -or
              -not [string]::Equals($created.PathName.Trim().Trim('"'), $exe, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'Service creation/ownership could not be confirmed; left unchanged.'
          }
          if ((Get-Service -Name $service -ErrorAction Stop).Status -ne 'Stopped') {
            Stop-Service -Name $service -ErrorAction Stop
            $controller = Get-Service -Name $service -ErrorAction Stop
            try {
              $controller.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(40))
            } finally { $controller.Dispose() }
          }
          & sc.exe delete $service | Out-Host
          if ($LASTEXITCODE -ne 0) { throw 'Service deletion failed.' }
          for ($i = 0; $i -lt 40; $i++) {
            if (-not (Get-CimInstance Win32_Service -Filter "Name='$service'" -ErrorAction Stop)) { break }
            Start-Sleep -Milliseconds 250
          }
          if (Get-CimInstance Win32_Service -Filter "Name='$service'" -ErrorAction Stop) {
            throw 'Service deletion could not be confirmed.'
          }
        }
      } catch { $cleanupFailures += $_.Exception.Message }
    }
    if ($firewallAttempted) {
      try {
        $rules = @(Get-NetFirewallRule -PolicyStore PersistentStore -ErrorAction Stop |
          Where-Object Name -eq 'ComputerHostAgent-TCP8765')
        if ($rules.Count -gt 0) {
          if (-not $firewallCreated -or $rules.Count -ne 1) { throw 'Firewall creation/ownership could not be confirmed; left unchanged.' }
          $rule = $rules[0]
          $app = @($rule | Get-NetFirewallApplicationFilter -ErrorAction Stop)
          $ports = @($rule | Get-NetFirewallPortFilter -ErrorAction Stop)
          $addresses = @($rule | Get-NetFirewallAddressFilter -ErrorAction Stop)
          if ($app.Count -ne 1 -or $ports.Count -ne 1 -or $addresses.Count -ne 1 -or
              -not [string]::Equals($app[0].Program, $exe, [StringComparison]::OrdinalIgnoreCase) -or
              [string]$rule.Profile -ne 'Private' -or [string]$rule.Direction -ne 'Inbound' -or
              [string]$rule.Action -ne 'Allow' -or [string]$ports[0].Protocol -notin @('TCP','6') -or
              [string]$ports[0].LocalPort -ne [string]$listenPort -or
              [string]$addresses[0].RemoteAddress -ne $remoteScope) {
            throw 'Firewall rule differs from the attempted installation; left unchanged.'
          }
          $rule | Remove-NetFirewallRule -ErrorAction Stop
          if (@(Get-NetFirewallRule -PolicyStore PersistentStore -ErrorAction Stop |
              Where-Object Name -eq 'ComputerHostAgent-TCP8765').Count -ne 0) {
            throw 'Firewall rule deletion could not be confirmed.'
          }
        }
      } catch { $cleanupFailures += $_.Exception.Message }
    }
    if ($cleanupFailures.Count -gt 0) {
      $recoveryMessage = ' Fresh-install cleanup incomplete: ' + ($cleanupFailures -join '; ') + ' Inspect service and firewall before retrying.'
    } else {
      $recoveryMessage = ' Fresh-install service/firewall cleanup completed for this attempt.'
    }
    $recoveryMessage += ' Application files, possible Setup registration, and private state may remain; use normal uninstall/reinstall if needed. Do not purge state.'
  }
  $failureMessage = $originalFailure + $recoveryMessage
  if ($DiagnosticPath) {
    try {
      # The diagnostic captures the exception type and message, not token contents.
      $operation = if ($InspectConfiguration) { "configuration inspection ($inspectionStage)" } else { 'service installation' }
      $message = "ComputerHostAgent $operation failed: " +
        $originalFailureType + ': ' + $failureMessage
      [System.IO.File]::WriteAllText(
        [System.IO.Path]::GetFullPath($DiagnosticPath), $message,
        (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
  }
  throw $failureMessage
}
