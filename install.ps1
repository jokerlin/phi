# Phi Coding Agent installer for Windows
# Usage (PowerShell):
#   irm https://raw.githubusercontent.com/jokerlin/phi/main/install.ps1 | iex
#   $env:PHI_VERSION="1.10.0"; irm https://raw.githubusercontent.com/jokerlin/phi/main/install.ps1 | iex

$ErrorActionPreference = "Stop"

$Repo = if ($env:PHI_GITHUB_REPO) { $env:PHI_GITHUB_REPO } else { "jokerlin/phi" }
$PhiHome = if ($env:PHI_CODING_AGENT_DIR) { $env:PHI_CODING_AGENT_DIR } else { Join-Path $HOME ".phi\agent" }
$InstallRoot = Join-Path $PhiHome "install"
$ReleasesDir = Join-Path $InstallRoot "releases"
$BinDir = Join-Path $PhiHome "bin"

$ArchRaw = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
$Arch = switch ($ArchRaw) {
    "Arm64" { "arm64" }
    "X64"   { "x64" }
    default { throw "Unsupported Windows architecture: $ArchRaw" }
}

$AssetName = "phi-windows-$Arch.zip"

if ($env:PHI_VERSION) {
    $Version = $env:PHI_VERSION.TrimStart("v")
    $Tag = "v$Version"
} else {
    Write-Host "==> Checking latest Phi release from $Repo..."
    $Release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -Headers @{ "User-Agent" = "phi-installer" }
    $Tag = $Release.tag_name
    if (-not $Tag) { throw "Could not determine latest release tag from GitHub API" }
    $Version = $Tag.TrimStart("v")
}

$BaseUrl = "https://github.com/$Repo/releases/download/$Tag"
$TmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("phi-install-" + [System.Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $TmpDir | Out-Null

try {
    $ZipPath = Join-Path $TmpDir $AssetName
    Write-Host "==> Downloading $AssetName ($Tag)..."
    Invoke-WebRequest -Uri "$BaseUrl/$AssetName" -OutFile $ZipPath

    $SumsPath = Join-Path $TmpDir "SHA256SUMS"
    try {
        Invoke-WebRequest -Uri "$BaseUrl/SHA256SUMS" -OutFile $SumsPath
        $ExpectedLine = Get-Content $SumsPath | Where-Object { $_ -match "\s+\*?$([regex]::Escape($AssetName))$" } | Select-Object -First 1
        if ($ExpectedLine) {
            $ExpectedHash = ($ExpectedLine -split "\s+")[0].ToLowerInvariant()
            $ActualHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $ZipPath).Hash.ToLowerInvariant()
            if ($ActualHash -ne $ExpectedHash) {
                throw "SHA256 checksum mismatch for $AssetName"
            }
        }
    } catch {
        if ($_.Exception.Message -like "*checksum mismatch*") { throw }
    }

    $TargetDir = Join-Path $ReleasesDir $Version
    $StageDir = Join-Path $TmpDir "extracted"
    New-Item -ItemType Directory -Force -Path $StageDir, $ReleasesDir, $BinDir | Out-Null

    Expand-Archive -LiteralPath $ZipPath -DestinationPath $StageDir -Force
    $ExeInStage = Join-Path $StageDir "phi.exe"
    if (-not (Test-Path $ExeInStage)) {
        throw "Archive $AssetName did not contain phi.exe"
    }

    if (Test-Path $TargetDir) {
        Remove-Item -Recurse -Force $TargetDir
    }
    Move-Item -Path $StageDir -Destination $TargetDir

    Set-Content -Path (Join-Path $InstallRoot "current-version") -Value $Version -Encoding UTF8
    $TargetExe = Join-Path $TargetDir "phi.exe"
    $CmdWrapper = "@echo off`r`n`"$TargetExe`" %*`r`n"
    Set-Content -Path (Join-Path $BinDir "phi.cmd") -Value $CmdWrapper -Encoding ASCII

    $UserPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $PathParts = if ($UserPath) { $UserPath -split ";" } else { @() }
    if ($PathParts -notcontains $BinDir) {
        $NewUserPath = if ($UserPath) { "$BinDir;$UserPath" } else { $BinDir }
        [Environment]::SetEnvironmentVariable("Path", $NewUserPath, "User")
        $env:Path = "$BinDir;$env:Path"
        Write-Host "==> Added $BinDir to User PATH."
    }

    Write-Host ""
    Write-Host "==> Phi v$Version installed!"
    Write-Host "    Launcher: $(Join-Path $BinDir 'phi.cmd')"
    Write-Host "    Config:   $PhiHome"
    Write-Host "    (Open a new terminal if 'phi' is not immediately recognized.)"
} finally {
    if (Test-Path $TmpDir) {
        Remove-Item -Recurse -Force $TmpDir -ErrorAction SilentlyContinue
    }
}
