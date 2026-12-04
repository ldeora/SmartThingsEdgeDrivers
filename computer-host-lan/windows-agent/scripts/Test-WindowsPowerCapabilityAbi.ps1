# CI-only native ABI qualification. Compile with the installed SDK; no
# executable or compiler dependency is shipped in the runtime package.
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted') {
    throw 'Native ABI qualification is restricted to GitHub-hosted CI'
}
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if ($LASTEXITCODE -ne 0 -or -not $vs) { throw 'MSVC installation not found' }
$dev = Join-Path $vs 'Common7/Tools/VsDevCmd.bat'
if (-not (Test-Path -LiteralPath $dev)) { throw 'Visual Studio environment not found' }
$source = Join-Path (Split-Path $PSScriptRoot -Parent) 'ComputerHost.WindowsAgent.Tests/NativePowerCapabilityAbi.cpp'
$work = Join-Path $env:RUNNER_TEMP ('chlan-power-abi-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
try {
    Copy-Item -LiteralPath $source -Destination (Join-Path $work 'abi.cpp')
    $batch = Join-Path $work 'build.cmd'
    @(
        '@echo off'
        ('call "' + $dev + '" -arch=x64 -host_arch=x64 >nul')
        'if errorlevel 1 exit /b 1'
        'cl.exe /nologo /W4 /WX /EHsc abi.cpp /Fe:abi.exe /link PowrProf.lib'
        'if errorlevel 1 exit /b 1'
        'abi.exe'
        'exit /b %errorlevel%'
    ) | Set-Content -LiteralPath $batch -Encoding Ascii
    Push-Location $work
    try {
        & cmd.exe /d /c build.cmd
        if ($LASTEXITCODE -ne 0) { throw 'Native SDK ABI qualification failed' }
    } finally { Pop-Location }
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
