#requires -Version 5.1
<#
.SYNOPSIS
Builds and packages BetterAura (Windows x64, NVIDIA) from this checkout.

.DESCRIPTION
Builds the runtime (target\release\aura.exe, staged as engine\betteraura.exe) with the
same flags the upstream release uses (-C target-cpu=x86-64-v3), stages the compiled
shader replacements (target\shader-replace), and layers the BetterAura profile from
distro\BetterAura on top of the third-party runtimes of an official AURA v1.1.5 package.

The official AURA package is used only for third-party runtime binaries (D3D12 Agility SDK,
FSR, XeSS, DLSS/Streamline, MFG, OptiScaler, SDL3, licenses) and its GPL LICENSE; the
engine binary is the one built from this source tree. Aura Launcher.exe (closed source,
not GPL) is not copied.

.EXAMPLE
.\scripts\build-betteraura.ps1 -BaseAuraDir C:\Users\me\Downloads\AURA-v1.1.5-windows\AURA

.EXAMPLE
.\scripts\build-betteraura.ps1 -BaseAuraDir C:\AURA -SkipBuild
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$BaseAuraDir,
    [string]$OutDir = '',
    [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'
$repo = (Split-Path -Parent $PSScriptRoot)
if (-not $OutDir) { $OutDir = Join-Path $repo 'dist' }
if (-not [IO.Path]::IsPathRooted($OutDir)) { $OutDir = Join-Path $repo $OutDir }
$version = '1.0.0'
$targetCpu = 'x86-64-v3'
$exeName = 'betteraura.exe'

if (-not (Test-Path -LiteralPath (Join-Path $BaseAuraDir 'engine\fsr'))) {
    throw "BaseAuraDir must be the AURA folder of an official AURA v1.1.5 package (engine\fsr not found): $BaseAuraDir"
}

$buildTime = (Get-Date).ToUniversalTime().ToString('yyyyMMddHHmmss')
$git = (Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if (-not $git) { $git = 'git' }
$commit = ''
try { $commit = (& $git -C $repo rev-parse HEAD 2>$null | Select-Object -First 1).Trim() } catch { }
if ($commit.Length -lt 12) { $commit = 'unknown' }
$buildId = "$($commit.Substring(0, [Math]::Min(12, $commit.Length)))-ba$version-$buildTime"

if (-not $SkipBuild) {
    $cargo = (Get-Command cargo -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if (-not $cargo) { $cargo = Join-Path $env:USERPROFILE '.cargo\bin\cargo.exe' }
    if (-not (Test-Path -LiteralPath $cargo)) { throw 'cargo not found' }
    $dxc = $env:DXC
    if (-not $dxc) {
        $kitBins = @(${env:ProgramFiles(x86)}, $env:ProgramFiles, 'C:\Program Files (x86)', 'C:\Program Files') |
            Where-Object { $_ } | ForEach-Object { Join-Path $_ 'Windows Kits\10\bin' } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -Unique
        foreach ($kitBin in $kitBins) {
            $found = Get-ChildItem -Path $kitBin -Filter dxc.exe -Recurse -ErrorAction SilentlyContinue |
                Where-Object { $_.FullName -match '\\x64\\dxc\.exe$' } | Sort-Object FullName -Descending | Select-Object -First 1
            if ($found) { $dxc = $found.FullName; break }
        }
    }
    if (-not $dxc) { throw 'dxc.exe not found; install the Windows SDK or set DXC' }
    $oldRustFlags = $env:RUSTFLAGS; $oldDxc = $env:DXC; $oldBuildId = $env:AURA_BUILD_ID
    try {
        $env:RUSTFLAGS = "-C target-cpu=$targetCpu"
        $env:DXC = $dxc
        $env:AURA_BUILD_ID = $buildId
        Push-Location -LiteralPath $repo
        try {
            & $cargo build --release --locked -p larp
            if ($LASTEXITCODE -ne 0) { throw "cargo build failed with exit code $LASTEXITCODE" }
        } finally { Pop-Location }
    } finally {
        $env:RUSTFLAGS = $oldRustFlags
        $env:DXC = $oldDxc
        $env:AURA_BUILD_ID = $oldBuildId
    }
}

$exe = Join-Path $repo 'target\release\aura.exe'
if (-not (Test-Path -LiteralPath $exe)) { throw "built runtime not found: $exe" }
$shaderOut = Join-Path $repo 'target\shader-replace'
if (-not (Test-Path -LiteralPath $shaderOut)) { throw "compiled shader replacements not found: $shaderOut" }
$distro = Join-Path $repo 'distro\BetterAura'
if (-not (Test-Path -LiteralPath (Join-Path $distro 'BetterAura.cmd'))) { throw "distro folder missing: $distro" }

New-Item -ItemType Directory -Force $OutDir | Out-Null
$payload = Join-Path $OutDir 'BetterAura'
if (Test-Path -LiteralPath $payload) { Remove-Item -LiteralPath $payload -Recurse -Force }
New-Item -ItemType Directory -Force (Join-Path $payload 'engine'), (Join-Path $payload 'bin'), (Join-Path $payload 'data\7952987A') | Out-Null

# Engine binary built from this tree.
Copy-Item -LiteralPath $exe -Destination (Join-Path $payload "engine\$exeName")
# Compiled replacement shaders from this build. The checkout also compiles 14
# retired replacements the official release omits; ship the official set,
# checking that our compilation matches it byte for byte.
$shaderDest = Join-Path $payload 'engine\shader-replace'
$baseShaderDir = Join-Path $BaseAuraDir 'engine\shader-replace'
if (-not (Test-Path -LiteralPath $baseShaderDir)) { throw "shader-replace not found in BaseAuraDir: $baseShaderDir" }
$shaderCount = 0
foreach ($f in Get-ChildItem -LiteralPath $baseShaderDir -Recurse -File -Force) {
    $rel = $f.FullName.Substring($baseShaderDir.Length + 1)
    $built = Join-Path $shaderOut $rel
    if (-not (Test-Path -LiteralPath $built)) { throw "compiled shader missing from this build: $rel" }
    $dest = Join-Path $shaderDest $rel
    New-Item -ItemType Directory -Force (Split-Path -Parent $dest) | Out-Null
    Copy-Item -LiteralPath $built -Destination $dest
    if ((Get-FileHash -LiteralPath $built -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash) {
        Write-Warning "compiled shader differs from the official build: $rel"
    }
    $shaderCount++
}
Write-Host "shader replacements staged: $shaderCount"

# Third-party runtimes and notices from the official AURA v1.1.5 package (no Aura Launcher.exe).
$runtimeDirs = @('D3D12', 'dlss', 'dlss-int8', 'fsr', 'licenses', 'mfg', 'optiscaler', 'streamline', 'xess')
foreach ($dir in $runtimeDirs) {
    $src = Join-Path $BaseAuraDir "engine\$dir"
    if (Test-Path -LiteralPath $src) {
        Copy-Item -LiteralPath $src -Destination (Join-Path $payload "engine\$dir") -Recurse
    } else {
        Write-Warning "runtime folder missing in BaseAuraDir: $dir"
    }
}
foreach ($file in @('SDL3.dll', 'SDL3-LICENSE.txt', 'bindings.ini', 'LICENSE')) {
    $src = Join-Path $BaseAuraDir "engine\$file"
    if (Test-Path -LiteralPath $src) { Copy-Item -LiteralPath $src -Destination (Join-Path $payload "engine\$file") }
    else { Write-Warning "engine file missing in BaseAuraDir: $file" }
}

# BetterAura profile: launcher, options, default F10 settings, README and license.
Copy-Item -LiteralPath (Join-Path $distro 'BetterAura.cmd') -Destination $payload
Copy-Item -LiteralPath (Join-Path $distro 'README.md') -Destination $payload
Copy-Item -LiteralPath (Join-Path $distro 'options.ini') -Destination $payload
Copy-Item -LiteralPath (Join-Path $distro 'LICENSE') -Destination $payload
Copy-Item -Path (Join-Path $distro 'bin\*') -Destination (Join-Path $payload 'bin') -Recurse -Force
Copy-Item -LiteralPath (Join-Path $distro 'data\7952987A\settings.ini') -Destination (Join-Path $payload 'data\7952987A\settings.ini')
# Make sure no personal data or launcher files ride along.
foreach ($junk in @('logs', 'cache-betteraura', 'cache-aura', 'mods', 'game-dir.txt', 'Aura Launcher.exe')) {
    $p = Join-Path $payload $junk
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force }
}

# Release build record.
$exeHash = (Get-FileHash -LiteralPath (Join-Path $payload "engine\$exeName") -Algorithm SHA256).Hash
$buildInfo = @(
    "BetterAura v$version - Windows NVIDIA"
    "Base: AURA v1.1.5 (aura-1.1.5, commit b6a6f64f17b9ac76d2dca226e6db5950964ca304) / VODKA 0.8.0"
    "Source: https://github.com/GaelSchenone/BetterAura commit $commit"
    "Build ID: $buildId (RUSTFLAGS=-C target-cpu=$targetCpu)"
    "engine\$exeName SHA-256: $exeHash"
)
$buildInfo | Set-Content -LiteralPath (Join-Path $payload 'BUILD.txt') -Encoding utf8

$zipName = "BetterAura-v$version-windows.zip"
$zip = Join-Path $OutDir $zipName
if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
$tar = Join-Path $env:SystemRoot 'System32\tar.exe'
if (Test-Path -LiteralPath $tar) {
    & $tar -a -c -f $zip -C $OutDir 'BetterAura'
    if ($LASTEXITCODE -ne 0) { throw "tar failed to create $zip ($LASTEXITCODE)" }
} else {
    Compress-Archive -Path $payload -DestinationPath $zip -CompressionLevel Optimal
}
$hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  $zipName" | Set-Content -LiteralPath (Join-Path $OutDir 'SHA256SUMS.txt') -Encoding ascii
Write-Host "BetterAura v${version}: $zip"
Write-Host "SHA256: $hash"
