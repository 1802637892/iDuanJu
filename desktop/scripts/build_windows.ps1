param(
  [string]$OutDir = "",
  [string]$VersionLabel = ""
)

$ErrorActionPreference = "Stop"

$Root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
if ([string]::IsNullOrWhiteSpace($OutDir)) {
  $OutDir = Join-Path $Root "dist"
}
if ([string]::IsNullOrWhiteSpace($VersionLabel)) {
  $pubspec = Get-Content (Join-Path $Root "pubspec.yaml")
  $verLine = $pubspec | Where-Object { $_ -match '^version:\s*(.+)$' } | Select-Object -First 1
  if ($verLine -match '^version:\s*([^+\s]+)') {
    $VersionLabel = $Matches[1]
  } else {
    $VersionLabel = "1.0.0"
  }
}
$VersionLabel = $VersionLabel.TrimStart('v')

Write-Host "==> [1/4] Building Rust idj_core.dll (release)..."
Push-Location (Join-Path $Root "rust")
try {
  cargo test --locked
  if ($LASTEXITCODE -ne 0) { throw "cargo test failed" }
  cargo build --locked --release
  if ($LASTEXITCODE -ne 0) { throw "cargo build --release failed" }
} finally {
  Pop-Location
}

$DllSrc = Join-Path $Root "rust\target\release\idj_core.dll"
if (-not (Test-Path $DllSrc)) {
  throw "Expected Rust library not found at $DllSrc"
}

Write-Host "==> [2/4] Building Flutter Windows x64 release app..."
Push-Location $Root
try {
  flutter pub get
  if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed" }
  $BuiltOk = $false
  for ($attempt = 1; $attempt -le 3; $attempt++) {
    flutter build windows --release
    if ($LASTEXITCODE -eq 0) {
      $BuiltOk = $true
      break
    }
    Write-Warning "flutter build windows --release failed (attempt $attempt/3); cleaning cached media_kit archives before retry..."
    Get-ChildItem -Path (Join-Path $Root "build\windows\x64") -Include "*.7z","*.zip" -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    if ($attempt -lt 3) {
      Start-Sleep -Seconds ($attempt * 10)
    }
  }
  if (-not $BuiltOk) { throw "flutter build windows --release failed after 3 attempts" }
} finally {
  Pop-Location
}

$ReleaseDir = Join-Path $Root "build\windows\x64\runner\Release"
$ExePath = Join-Path $ReleaseDir "iduanju_desktop.exe"
if (-not (Test-Path $ExePath)) {
  throw "Expected executable not found at $ExePath"
}

Write-Host "==> [3/4] Staging idj_core.dll alongside iduanju_desktop.exe..."
Copy-Item -Path $DllSrc -Destination (Join-Path $ReleaseDir "idj_core.dll") -Force

# A successful build on a developer/CI machine can hide missing runtime files.
# Reject incomplete portable bundles before publishing them to clean Windows PCs.
$RequiredFiles = @(
  "iduanju_desktop.exe",
  "idj_core.dll",
  "flutter_windows.dll",
  "libmpv-2.dll",
  "msvcp140.dll",
  "vcruntime140.dll",
  "vcruntime140_1.dll",
  "data\icudtl.dat",
  "data\app.so",
  "data\flutter_assets\AssetManifest.bin"
)
foreach ($RequiredFile in $RequiredFiles) {
  if (-not (Test-Path -LiteralPath (Join-Path $ReleaseDir $RequiredFile) -PathType Leaf)) {
    throw "Portable Windows bundle is missing required file: $RequiredFile"
  }
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$ZipName = "iDuanJu-$VersionLabel-windows-x64.zip"
$ZipPath = Join-Path $OutDir $ZipName
if (Test-Path $ZipPath) {
  Remove-Item $ZipPath -Force
}

Write-Host "==> [4/4] Packaging portable ZIP: $ZipPath ..."
$StageRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("idj_win_stage_" + [System.Guid]::NewGuid().ToString("N"))
$AppFolder = Join-Path $StageRoot "iDuanJu-$VersionLabel-windows-x64"
New-Item -ItemType Directory -Force -Path $AppFolder | Out-Null
try {
  Copy-Item -Path (Join-Path $ReleaseDir "*") -Destination $AppFolder -Recurse -Force
  Compress-Archive -Path $AppFolder -DestinationPath $ZipPath -CompressionLevel Optimal
} finally {
  if (Test-Path $StageRoot) {
    Remove-Item $StageRoot -Recurse -Force
  }
}

$Hash = (Get-FileHash -Path $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
Set-Content -Path "$ZipPath.sha256" -Value "$Hash  $ZipName" -Encoding Ascii
Write-Host "==> Created Windows portable package: $ZipPath (SHA256: $Hash)"
