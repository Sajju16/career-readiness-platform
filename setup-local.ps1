<#
.SYNOPSIS
    One-time local environment setup for CareerVelocity (Windows).
.DESCRIPTION
    - Resolves all paths relative to the project root (supports spaces in paths).
    - Securely prompts for the local PostgreSQL password for 'career_user' without echoing or logging it.
    - Generates persistent cryptographically secure 256-bit Base64 secrets for local JWT and local signed URLs.
    - Writes ignored backend\.env.local and frontend\.env.local files while preserving any production .env files.
    - Verifies Git exclusion and checks required local runtime binaries and directories.
#>

[CmdletBinding()]
param(
    [switch]$RotateSecrets
)

$ErrorActionPreference = 'Stop'

$ProjectRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$BackendDir = Join-Path $ProjectRoot 'backend'
$FrontendDir = Join-Path $ProjectRoot 'frontend'
$AiDir = Join-Path $ProjectRoot 'ai-service'

$BackendEnvLocal = Join-Path $BackendDir '.env.local'
$FrontendEnvLocal = Join-Path $FrontendDir '.env.local'
$StorageDir = Join-Path $BackendDir 'local-storage\resumes'

$PgCtlExe = 'C:\Program Files\PostgreSQL\18\bin\pg_ctl.exe'
$PgDataDir = 'D:\CareerVelocity_DB'
$BackendJar = Join-Path $BackendDir 'target\career-ready-backend-0.0.1-SNAPSHOT.jar'
$AiPython = Join-Path $AiDir '.venv\Scripts\python.exe'

function New-Base64Secret256 {
    $bytes = New-Object byte[] 32
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($bytes)
    } finally {
        $rng.Dispose()
    }
    return [Convert]::ToBase64String($bytes)
}

function Read-PlainSecretFromSecureInput([string]$PromptMessage) {
    $secure = Read-Host -Prompt $PromptMessage -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    } finally {
        if ($bstr -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
        }
        $secure.Dispose()
    }
}

Write-Host '=== CareerVelocity Local Setup ===' -ForegroundColor Cyan
Write-Host "Project Root: $ProjectRoot"

# 1. Prerequisite checks
$warnings = @()
if (-not (Test-Path -LiteralPath $PgCtlExe)) { $warnings += "PostgreSQL pg_ctl.exe not found at: $PgCtlExe" }
if (-not (Test-Path -LiteralPath $PgDataDir)) { $warnings += "PostgreSQL data directory not found at: $PgDataDir" }
if (-not (Test-Path -LiteralPath $BackendJar)) { $warnings += "Backend JAR not found at: $BackendJar (build with mvnw.cmd clean package)" }
if (-not (Test-Path -LiteralPath $AiPython)) { $warnings += "AI service Python venv not found at: $AiPython" }
if (-not (Get-Command java -ErrorAction SilentlyContinue)) { $warnings += 'Java (java.exe) not found on PATH.' }
if (-not (Get-Command npm.cmd -ErrorAction SilentlyContinue)) { $warnings += 'npm (npm.cmd) not found on PATH.' }

if ($warnings.Count -gt 0) {
    Write-Host ''
    Write-Host 'Prerequisite notices:' -ForegroundColor Yellow
    foreach ($w in $warnings) {
        Write-Host "  - $w" -ForegroundColor Yellow
    }
}

# 2. Ensure dedicated local resume storage directory exists
if (-not (Test-Path -LiteralPath $StorageDir)) {
    New-Item -ItemType Directory -Path $StorageDir -Force | Out-Null
    Write-Host "Created local resume storage directory: $StorageDir"
}

# 3. Check existing backend\.env.local and preserve existing secrets by default
$preserveSecrets = $true
$promptForPassword = $true
$existingDbPassword = $null
$existingJwtSecret = $null
$existingSigningSecret = $null

if (Test-Path -LiteralPath $BackendEnvLocal) {
    foreach ($line in Get-Content -LiteralPath $BackendEnvLocal) {
        if ($line -match '^LOCAL_DB_PASSWORD=(.+)$') { $existingDbPassword = $Matches[1].Trim() }
        if ($line -match '^LOCAL_JWT_SECRET=(.+)$') { $existingJwtSecret = $Matches[1].Trim() }
        if ($line -match '^LOCAL_STORAGE_SIGNING_SECRET=(.+)$') { $existingSigningSecret = $Matches[1].Trim() }
    }

    if ($RotateSecrets) {
        $preserveSecrets = $false
        $promptForPassword = [string]::IsNullOrWhiteSpace($existingDbPassword) -or ($existingDbPassword -like '<*>')
        Write-Host ''
        Write-Host 'Rotating local JWT and storage signing secrets as explicitly requested.' -ForegroundColor Yellow
    } else {
        Write-Host ''
        Write-Host "Existing local configuration detected: $BackendEnvLocal" -ForegroundColor Yellow
        $choice = Read-Host 'Secrets: [K]eep all existing (default) / [P]assword update only / [R]otate JWT & signing secrets / [C]ancel'
        switch ($choice.Trim().ToUpperInvariant()) {
            'C' {
                Write-Host 'Setup cancelled. Existing configuration left unchanged.'
                exit 0
            }
            'R' {
                $preserveSecrets = $false
                $promptForPassword = [string]::IsNullOrWhiteSpace($existingDbPassword) -or ($existingDbPassword -like '<*>')
            }
            'P' {
                $preserveSecrets = $true
                $promptForPassword = $true
            }
            default {
                $preserveSecrets = $true
                $promptForPassword = [string]::IsNullOrWhiteSpace($existingDbPassword) -or ($existingDbPassword -like '<*>')
            }
        }
    }
}

# 4. Resolve database password and cryptographic secrets (never echoed or logged)
if ($promptForPassword) {
    Write-Host ''
    $dbPassword = Read-PlainSecretFromSecureInput 'Enter PostgreSQL password for user career_user (input hidden)'
    if ([string]::IsNullOrWhiteSpace($dbPassword)) {
        Write-Error 'Database password cannot be empty.'
        exit 1
    }
} else {
    $dbPassword = $existingDbPassword
}
$existingDbPassword = $null

$jwtSecret = if ($preserveSecrets -and -not [string]::IsNullOrWhiteSpace($existingJwtSecret) -and -not ($existingJwtSecret -like '<*>')) {
    $existingJwtSecret
} else {
    New-Base64Secret256
}

$storageSigningSecret = if ($preserveSecrets -and -not [string]::IsNullOrWhiteSpace($existingSigningSecret) -and -not ($existingSigningSecret -like '<*>')) {
    $existingSigningSecret
} else {
    New-Base64Secret256
}

# 5. Write backend\.env.local (UTF-8 without BOM; preserves any existing backend\.env)
$backendContent = @"
# ============================================================
# CareerVelocity Local-Only Environment Configuration
# Generated by setup-local.ps1 - EXCLUDED FROM GIT
# ============================================================
SPRING_PROFILES_ACTIVE=local
LOCAL_PORT=8080

# Local PostgreSQL 18.6 (127.0.0.1:5434)
LOCAL_DB_URL=jdbc:postgresql://127.0.0.1:5434/career_ready
LOCAL_DB_USERNAME=career_user
LOCAL_DB_PASSWORD=$dbPassword

# Persistent Cryptographic Secrets (256-bit Base64)
LOCAL_JWT_SECRET=$jwtSecret
LOCAL_STORAGE_SIGNING_SECRET=$storageSigningSecret

# Local Resume Storage
LOCAL_STORAGE_DIR=./local-storage/resumes
LOCAL_STORAGE_BASE_URL=http://127.0.0.1:8080
LOCAL_STORAGE_SIGNED_URL_TTL_SECONDS=300

# Local Downstream Services
LOCAL_AI_SERVICE_URL=http://127.0.0.1:8000
LOCAL_FRONTEND_URL=http://localhost:5173
"@

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($BackendEnvLocal, $backendContent, $utf8NoBom)

# Clear sensitive variables from script memory immediately
$dbPassword = $null
$jwtSecret = $null
$storageSigningSecret = $null
$backendContent = $null
[GC]::Collect()

Write-Host "Wrote local backend configuration: $BackendEnvLocal" -ForegroundColor Green

# 6. Write frontend\.env.local (only affects local Vite runs; production deployment untouched)
$frontendContent = @"
# CareerVelocity Local-Only Frontend Configuration - EXCLUDED FROM GIT
VITE_API_BASE_URL=http://127.0.0.1:8080
VITE_APP_NAME=CareerVelocity
VITE_APP_VERSION=1.0.0
"@
[System.IO.File]::WriteAllText($FrontendEnvLocal, $frontendContent, $utf8NoBom)
Write-Host "Wrote local frontend configuration: $FrontendEnvLocal" -ForegroundColor Green

# 7. Verify Git exclusion
if (Get-Command git -ErrorAction SilentlyContinue) {
    $gitIgnoredBackend = $false
    $gitIgnoredFrontend = $false
    try {
        & git -C $ProjectRoot check-ignore -q 'backend/.env.local'
        $gitIgnoredBackend = ($LASTEXITCODE -eq 0)
        & git -C $ProjectRoot check-ignore -q 'frontend/.env.local'
        $gitIgnoredFrontend = ($LASTEXITCODE -eq 0)
    } catch { }

    if ($gitIgnoredBackend -and $gitIgnoredFrontend) {
        Write-Host 'Verified: backend/.env.local and frontend/.env.local are excluded from Git.' -ForegroundColor Green
    } else {
        Write-Host 'WARNING: Could not confirm Git ignore status for local .env.local files. Check .gitignore before committing!' -ForegroundColor Red
    }
}

# 8. Check whether frontend still has external Google Fonts URLs
$indexHtmlPath = Join-Path $FrontendDir 'index.html'
$indexCssPath = Join-Path $FrontendDir 'src\index.css'
$hasExternalFonts = $false
if ((Test-Path -LiteralPath $indexHtmlPath) -and ((Get-Content -LiteralPath $indexHtmlPath -Raw) -match 'fonts\.googleapis\.com')) {
    $hasExternalFonts = $true
}
if ((Test-Path -LiteralPath $indexCssPath) -and ((Get-Content -LiteralPath $indexCssPath -Raw) -match 'fonts\.googleapis\.com')) {
    $hasExternalFonts = $true
}
if ($hasExternalFonts) {
    Write-Host ''
    Write-Host 'Notice: frontend/index.html or frontend/src/index.css still references fonts.googleapis.com.' -ForegroundColor Yellow
    Write-Host 'See LOCAL_SETUP.md ("Offline Font Bundling") before disconnecting from the internet.' -ForegroundColor Yellow
}

Write-Host ''
Write-Host 'Setup complete. Run start-project.bat (or .\start-project.ps1) to launch CareerVelocity locally.' -ForegroundColor Cyan
