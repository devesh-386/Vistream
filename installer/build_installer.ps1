# Builds a signed ViStream installer end to end.
#
#   1. Signs the release vistream.exe with the code-signing cert.
#   2. Compiles installer\vistream.iss into output\ViStream-Setup-<ver>.exe.
#   3. Signs that setup.exe too.
#
# Prereqs (all already present on the dev machine):
#   - Release build at build\windows\x64\runner\Release  (flutter build windows --release)
#   - signtool.exe from the Windows SDK
#   - ISCC.exe from Inno Setup 6
#   - installer\vistream-selfsign.pfx  (see make_cert.ps1)
#
# For a PUBLIC release, replace the self-signed PFX below with your CA-issued
# code-signing certificate — that's the only change needed to remove the
# SmartScreen "unknown publisher" warning on other people's machines.

$ErrorActionPreference = "Stop"
$here      = Split-Path -Parent $MyInvocation.MyCommand.Path
$repo      = Split-Path -Parent $here
$release   = Join-Path $repo "build\windows\x64\runner\Release"
$appExe    = Join-Path $release "vistream.exe"
$iss       = Join-Path $here "vistream.iss"
$pfx       = Join-Path $here "vistream-selfsign.pfx"
$pfxPass   = "vistream-dev"
$timestamp = "http://timestamp.digicert.com"

$signtool = Get-ChildItem "C:\Program Files (x86)\Windows Kits\10\bin\*\x64\signtool.exe" |
    Sort-Object FullName | Select-Object -Last 1 -ExpandProperty FullName
$iscc = @(
    "C:\Program Files (x86)\Inno Setup 6\ISCC.exe",
    "C:\Program Files\Inno Setup 6\ISCC.exe",
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1

if (-not (Test-Path $appExe)) { throw "Release build not found at $appExe. Run: flutter build windows --release" }
if (-not $signtool)           { throw "signtool.exe not found (install the Windows SDK)." }
if (-not $iscc)               { throw "ISCC.exe not found (install Inno Setup 6)." }

function Sign([string]$path) {
    Write-Host "Signing $path"
    & $signtool sign /f $pfx /p $pfxPass /fd SHA256 /tr $timestamp /td SHA256 $path
    if ($LASTEXITCODE -ne 0) { throw "signtool failed on $path" }
}

# 1. Stage the Visual C++ runtime DLLs for app-local deployment, so the app
#    launches on a clean PC that has never had Visual Studio / the VC++
#    redistributable installed (Flutter's runner links MSVCP140 / VCRUNTIME140).
#    Copied fresh from the newest VS redist folder each build so the version
#    tracks the toolchain and the .iss stays path-stable.
$crtStage = Join-Path $here "vcredist"
$crtSrc = Get-ChildItem "C:\Program Files*\Microsoft Visual Studio\*\*\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" -Directory -ErrorAction SilentlyContinue |
    Sort-Object FullName | Select-Object -Last 1
if (-not $crtSrc) { throw "VC++ redist CRT folder not found (needed for app-local runtime)." }
Write-Host "Staging VC++ runtime from $($crtSrc.FullName)"
Remove-Item $crtStage -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Path $crtStage | Out-Null
Copy-Item (Join-Path $crtSrc.FullName "*.dll") $crtStage

# 2. Sign the app executable.
Sign $appExe

# 3. Compile the installer.
Write-Host "Compiling installer with ISCC..."
& $iscc $iss
if ($LASTEXITCODE -ne 0) { throw "ISCC failed" }

# 4. Sign the produced setup.exe.
$setup = Get-ChildItem (Join-Path $here "output\ViStream-Setup-*.exe") |
    Sort-Object LastWriteTime | Select-Object -Last 1
if (-not $setup) { throw "Installer output not found" }
Sign $setup.FullName

Write-Host ""
Write-Host "DONE. Installer: $($setup.FullName)"
