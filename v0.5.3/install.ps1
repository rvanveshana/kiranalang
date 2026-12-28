# KiranaLang Official Windows Installer (PowerShell)
# Usage: irm https://rvanveshana.github.io/kiranalang/install.ps1 | iex
# Optional: $env:KIRANA_VERSION = "v0.3.0"; irm https://rvanveshana.github.io/kiranalang/install.ps1 | iex

$ErrorActionPreference = "Stop"

$Repo = "rvanveshana/kiranalang"
$Archive = "kirana-windows-x86_64.zip"
$InstallDir = if ($env:KIRANA_INSTALL_DIR) { $env:KIRANA_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA "kirana" }

if ($env:KIRANA_VERSION) {
    $BaseUrl = "https://github.com/$Repo/releases/download/$($env:KIRANA_VERSION)"
    Write-Host "Installing KiranaLang $($env:KIRANA_VERSION) for Windows x86_64..." -ForegroundColor Cyan
} else {
    $BaseUrl = "https://github.com/$Repo/releases/latest/download"
    Write-Host "Installing latest KiranaLang release for Windows x86_64..." -ForegroundColor Cyan
}

$TmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("kirana-install-" + [System.Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $TmpDir -Force | Out-Null

try {
    $ZipPath = Join-Path $TmpDir $Archive
    $SumsPath = Join-Path $TmpDir "SHA256SUMS.txt"

    Write-Host "Downloading $Archive..."
    Invoke-WebRequest -Uri "$BaseUrl/$Archive" -OutFile $ZipPath -UseBasicParsing

    try {
        Invoke-WebRequest -Uri "$BaseUrl/SHA256SUMS.txt" -OutFile $SumsPath -UseBasicParsing
        $ExpectedLine = Get-Content $SumsPath | Where-Object { $_ -match [regex]::Escape($Archive) } | Select-Object -First 1
        if ($ExpectedLine) {
            $ExpectedHash = ($ExpectedLine -split '\s+')[0].ToLowerInvariant()
            $ActualHash = (Get-FileHash $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($ActualHash -ne $ExpectedHash) {
                throw "SHA-256 checksum mismatch! Expected $ExpectedHash, got $ActualHash"
            }
            Write-Host "SHA-256 checksum verified." -ForegroundColor Green
        }
    } catch {
        Write-Warning "Could not verify SHA256SUMS.txt: $_"
    }

    if (Test-Path $InstallDir) {
        Remove-Item -Recurse -Force $InstallDir
    }
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null

    $ExtractDir = Join-Path $TmpDir "extract"
    Expand-Archive -Path $ZipPath -DestinationPath $ExtractDir -Force

    # Flatten single top-level archive folder if present
    $TopItems = Get-ChildItem -Path $ExtractDir
    if ($TopItems.Count -eq 1 -and $TopItems[0].PSIsContainer) {
        Copy-Item -Path (Join-Path $TopItems[0].FullName "*") -Destination $InstallDir -Recurse -Force
    } else {
        Copy-Item -Path (Join-Path $ExtractDir "*") -Destination $InstallDir -Recurse -Force
    }

    # Add to User PATH (no administrator privileges required)
    $UserPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $PathParts = if ($UserPath) { $UserPath -split ";" | Where-Object { $_ -ne "" } } else { @() }
    if ($PathParts -notcontains $InstallDir) {
        $NewPath = (@($InstallDir) + $PathParts) -join ";"
        [Environment]::SetEnvironmentVariable("Path", $NewPath, "User")
        Write-Host "Added $InstallDir to your User PATH." -ForegroundColor Green
    }
    if (($env:PATH -split ";") -notcontains $InstallDir) {
        $env:PATH = "$InstallDir;$env:PATH"
    }

    $KiranaExe = Join-Path $InstallDir "kirana.exe"
    Write-Host ""
    Write-Host "KiranaLang installed successfully to $InstallDir" -ForegroundColor Green
    if (Test-Path $KiranaExe) {
        & $KiranaExe --version
    }
    Write-Host "Restart your terminal if 'kirana' is not recognized immediately." -ForegroundColor Yellow
} finally {
    Remove-Item -Recurse -Force $TmpDir -ErrorAction SilentlyContinue
}
